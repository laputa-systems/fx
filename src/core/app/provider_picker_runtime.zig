//! Behavior for the columnar `/provider` picker.
//!
//! The picker walks left to right: provider, then the sign-in method for the
//! gateway (`oauth`/`api-key`), then either the Vercel team (oauth with a live
//! session), the which-key column (`env`/`saved`/`new`), or the masked key
//! entry field. Each list column writes its choice into the composer, and the
//! text alone says which column shows (`Runtime.columnQuery`), the way
//! `/model` does, so every edit shows the column its text names.
//!
//! Terminal actions are not reimplemented here. Every commit is expressed as an
//! `auth_runtime.Choice` and handed to the auth runtime, which already owns
//! provider switching, OAuth, API key entry, and team selection.

const std = @import("std");
const team_readiness = @import("../team_readiness/team_readiness.zig");
const agents = @import("../agents/agents.zig");
const auth_runtime = @import("../auth/auth_runtime.zig");
const configured_provider = @import("../config/configured_provider.zig");
const credentials = @import("../auth/credentials.zig");
const mod_manifest = @import("../mods/manifest.zig");
const provider_catalog = @import("../auth/provider_catalog.zig");
const provider_picker_catalog = @import("../auth/provider_picker_catalog.zig");
const model_provider = @import("../config/model_provider.zig");
const picker_state = @import("../input/picker_state.zig");
const picker_columns = @import("../input/picker_columns.zig");
const list_window = @import("../shared/list_window.zig");
const runtime_profile = @import("../hosts/runtime_profile.zig");
const app_auth_runtime = @import("app_auth_runtime.zig");
const debug_trace = @import("../shared/debug_trace.zig");
const provider_runtime = @import("provider_runtime.zig");
const app_commands = @import("app_commands.zig");
const composer_menu = @import("composer_menu.zig");

/// What `Runtime.lateComposerWrite` decides for a write.
pub const LateComposerWrite = enum { lands, entry_holds_composer, entry_opened_since };

const ProviderPickerStage = picker_state.ProviderPickerStage;
const max_options = provider_picker_catalog.max_column_options;
const max_configured_annotation_bytes = "mod ".len + mod_manifest.max_name_bytes + " · current".len;

/// What a provider-stage row is. A connection named like a built-in (`vercel`,
/// `ai-gateway`) is still a connection, so the row kind decides what Enter does.
const ProviderRow = union(enum) {
    builtin: model_provider.ProviderId,
    /// Index into `provider_selection.definitions.definitions`.
    configured: usize,
};

/// Scratch for one column: stack-local in key handlers, container-retained in
/// the render path. Team labels borrow from the auth runtime's team list, so
/// no slice may be kept past the frame or key press that filled the buffer.
pub const ColumnBuffer = struct {
    labels: [max_options][]const u8 = undefined,
    annotations: [max_options][]const u8 = undefined,
    /// Parallel to `labels` in the provider stage only, and empty while the
    /// column shows a `ColumnStatus` line instead of options.
    provider_rows: [max_options]ProviderRow = undefined,
    count: usize = 0,
    /// Backing bytes for the API key column, whose single row is composed per
    /// frame rather than picked from a list.
    field: [provider_picker_catalog.max_key_field_bytes]u8 = undefined,
    /// Backing bytes for configured connection annotations (`mod <name>`).
    configured_annotations: [configured_provider.max_providers][max_configured_annotation_bytes]u8 = undefined,
};

/// Hosts without a composer, an auth runtime, a provider selection, or native
/// auth have no `/provider` picker; every entry point below is inert for them.
/// The native-auth gate matters because the picker triggers on typed text: the
/// command handlers refuse politely on WASM, but the composer would otherwise
/// still open columns whose leaves (key entry, OAuth) cannot run there.
pub fn supported(comptime App: type) bool {
    return runtime_profile.allows(App, .native_auth) and
        @hasField(App, "input_runtime") and
        @hasField(App, "auth") and
        provider_runtime.supported(App);
}

/// The line a column shows in place of its options while the credentials are
/// checked or the team list loads. It is not a row: no key acts on it, and
/// `ColumnBuffer.provider_rows` holds nothing for it.
const ColumnStatus = enum {
    checking_credentials,
    loading_teams,

    fn label(self: ColumnStatus) []const u8 {
        return switch (self) {
            .checking_credentials => "checking credentials...",
            .loading_teams => auth_runtime.team_list_loading_label,
        };
    }
};

/// The `/provider` column the composer text is in. Borrows the composer text,
/// so copy what you need before you replace the text.
pub const Query = struct {
    stage: ProviderPickerStage,
    /// The `/provider ` or `/login ` the person typed.
    prefix: []const u8,
    query: []const u8,
    token_start: usize,
    /// The provider the text picked, in every column after the first.
    provider: model_provider.ProviderId = .gateway,
    /// The method the text picked, in every column after the method column.
    method: ?provider_picker_catalog.Method = null,
};

/// The built-in provider `word` names, ignoring case as Enter does, when it
/// has sign-in methods to show in the next column. A connection has none.
fn providerWithMethodsNamed(word: []const u8) ?model_provider.ProviderId {
    for (provider_picker_catalog.visible_providers) |id| {
        if (provider_picker_catalog.providerMethods(id).len == 0) continue;
        if (typedLabelMatches(word, provider_catalog.find(id).slug)) return id;
    }
    return null;
}

/// The method of `provider` that `word` names, ignoring case as Enter does.
fn methodNamed(provider: model_provider.ProviderId, word: []const u8) ?provider_picker_catalog.Method {
    for (provider_picker_catalog.providerMethods(provider)) |method| {
        if (typedLabelMatches(word, provider_picker_catalog.methodSlug(method))) return method;
    }
    return null;
}

/// Whether `query` is the method column of `provider`. A null provider names
/// no column.
fn showsMethodsOf(query: Query, provider: ?model_provider.ProviderId) bool {
    const wanted = provider orelse return false;
    return query.stage == .method and query.provider.eql(wanted);
}

pub fn Runtime(comptime App: type) type {
    return struct {
        const AppAgent = if (@hasField(App, "main_agent")) @FieldType(App, "main_agent") else struct {};
        /// The auth runtime that acts on what the picker hands off: a switch,
        /// a sign-in, a team list, a team pick. A test app names a fake of
        /// its own with `ProviderPickerAuth`.
        const AuthRuntime = if (@hasDecl(App, "ProviderPickerAuth")) App.ProviderPickerAuth else app_auth_runtime.Runtime(App);

        /// The `/provider` column the composer text is in, read from the text
        /// alone: a provider or method counts as picked when it names an
        /// option and a space follows it (`picker_columns.providerPlace`).
        /// A host without the picker has no column, so the footer draws none.
        pub fn columnQuery(app: *App) ?Query {
            if (comptime !supported(App)) return null;
            const editor = &app.input_runtime.edit_state;
            const command = app.input_runtime.picker.activeProviderCommand(editor) orelse return null;
            return queryOf(app, command);
        }

        /// The column `command`, the composer's `/provider` command, is in,
        /// whether its list shows or Esc hid it.
        fn queryOf(app: *App, command: picker_state.ProviderCommand) Query {
            const text = app.input_runtime.edit_state.input.items;
            var words: [picker_columns.provider_word_count]picker_columns.Word = undefined;
            const word_count = picker_columns.leadingWords(text, command.args_start, &words);
            var facts: picker_columns.ProviderWordFacts = .{};
            var provider: model_provider.ProviderId = .gateway;
            var method: ?provider_picker_catalog.Method = null;
            if (words[0].closed) {
                if (providerWithMethodsNamed(text[words[0].start..words[0].end])) |id| {
                    provider = id;
                    facts.provider_known = true;
                    if (word_count > 1 and words[1].closed) {
                        if (methodNamed(id, text[words[1].start..words[1].end])) |named| {
                            method = named;
                            facts.method_known = true;
                            facts.next_stage = columnAfterMethod(app, id, named);
                        }
                    }
                }
            }
            const place = picker_columns.providerPlace(command.args_start, words[0..word_count], facts);
            return .{
                .stage = place.stage,
                .prefix = command.prefix,
                .query = text[place.query_start..],
                .token_start = place.query_start,
                .provider = provider,
                .method = switch (place.stage) {
                    .provider, .method => null,
                    .team, .key_source, .api_key => method,
                },
            };
        }

        /// The column `method` opens that can show now, or null when Enter on
        /// it must act first: sign in, load the teams, or open the key field.
        fn columnAfterMethod(
            app: *App,
            provider: model_provider.ProviderId,
            method: provider_picker_catalog.Method,
        ) ?ProviderPickerStage {
            switch (method) {
                .plan => return null,
                .oauth => return if (app.auth.loadedTeamSelection() != null) .team else null,
                .api_key => {
                    if (app.input_runtime.picker.key_field_open) return .api_key;
                    if (provider != .gateway) return null;
                    const view = app.auth.pickerView();
                    const has_detected_key = view.available_sources.contains(.ai_gateway_api_key) or
                        view.available_sources.contains(.stored_key);
                    return if (has_detected_key) .key_source else null;
                },
            }
        }

        /// What the column shows in place of its options, or null when it
        /// lists options. `columnOptions` and every key handler read this one
        /// rule, so a key never acts on a status line.
        fn columnStatus(app: *App) ?ColumnStatus {
            if (app.auth.sourceInventoryRefreshActive()) return .checking_credentials;
            if (comptime @hasDecl(@TypeOf(app.auth), "teamListLoading")) {
                if (app.auth.teamListLoading()) return .loading_teams;
            }
            return null;
        }
        /// Fills one column with its options and their `current` annotations,
        /// then narrows both to what the typed query matches.
        pub fn columnOptions(
            app: *App,
            query: Query,
            column: *ColumnBuffer,
        ) usize {
            // Emptied up front so early returns leave no stale slice count in
            // a caller-retained buffer.
            column.count = 0;
            if (comptime !supported(App)) return 0;
            if (columnStatus(app)) |status| {
                column.labels[0] = status.label();
                column.annotations[0] = "";
                column.count = 1;
                return column.count;
            }
            const active_provider = provider_runtime.provider(app);
            var count: usize = 0;
            switch (query.stage) {
                .provider => {
                    var slugs: [provider_picker_catalog.max_provider_options][]const u8 = undefined;
                    count = provider_picker_catalog.providerOptions(&slugs);
                    for (slugs[0..count], 0..) |slug, i| {
                        column.labels[i] = slug;
                        const id = provider_catalog.parse(slug) orelse .gateway;
                        column.provider_rows[i] = .{ .builtin = id };
                        const is_current = id.eql(active_provider) and
                            model_provider.authorizesCredential(id, app.auth.credentialSource());
                        column.annotations[i] = providerAnnotation(id, is_current, app.auth.credentialSource());
                    }
                    if (comptime @hasField(App, "provider_selection")) {
                        for (app.provider_selection.definitions.definitions, 0..) |definition, def_index| {
                            if (count >= max_options or def_index >= column.configured_annotations.len) break;
                            column.labels[count] = definition.id;
                            column.provider_rows[count] = .{ .configured = def_index };
                            const is_current = active_provider == .configured and
                                std.mem.eql(u8, active_provider.label(), definition.id);
                            column.annotations[count] = configuredProviderAnnotation(
                                &column.configured_annotations[def_index],
                                definition.mod_name,
                                is_current,
                            );
                            count += 1;
                        }
                    }
                },
                .method => {
                    const provider = query.provider;
                    const active_source = app.auth.credentialSource();
                    const view = app.auth.pickerView();
                    const methods = provider_picker_catalog.providerMethods(provider);
                    for (methods, 0..) |method, i| {
                        column.labels[i] = provider_picker_catalog.methodSlug(method);
                        const in_use = provider.eql(active_provider) and
                            if (active_source) |source| provider_picker_catalog.methodMatchesSource(method, source) else false;
                        column.annotations[i] = methodAnnotation(provider, method, in_use, view);
                    }
                    count = methods.len;
                },
                .key_source => {
                    const view = app.auth.pickerView();
                    // `current` always means "used for inference right now",
                    // so a key is only current while the gateway is active.
                    const active = if (active_provider == .gateway) app.auth.credentialSource() else null;
                    inline for (@typeInfo(provider_picker_catalog.KeySource).@"enum".field_names) |field_name| {
                        const key_source = @field(provider_picker_catalog.KeySource, field_name);
                        const credential = provider_picker_catalog.keySourceCredential(key_source);
                        const detected = if (credential) |value| view.available_sources.contains(value) else true;
                        if (detected) {
                            column.labels[count] = provider_picker_catalog.keySourceSlug(key_source);
                            column.annotations[count] = provider_picker_catalog.keySourceAnnotation(
                                key_source,
                                credential != null and credential == active,
                            );
                            count += 1;
                        }
                    }
                },
                .api_key => {
                    // The column outlives the entry while the save thread
                    // works; an empty ready-looking field there would invite
                    // pasting the key again, into the composer this time.
                    column.labels[0] = if (app.auth.apiKeySaveInFlight())
                        "saving the key..."
                    else
                        provider_picker_catalog.writeKeyField(&column.field, app.auth.apiKeyMaskCount());
                    column.annotations[0] = "";
                    column.count = 1;
                    return 1;
                },
                .team => {
                    const selection = app.auth.loadedTeamSelection() orelse return 0;
                    // `current` always means "used for inference right now".
                    // The login session remembers a team even while a
                    // subscription provider or an API key is doing the actual
                    // inference; that remembered team earns no marker then.
                    const oauth_inference_active = active_provider == .gateway and
                        app.auth.credentialSource() == .fx_login;
                    const current = if (oauth_inference_active) selection.currentTeam() else null;
                    for (selection.teams.items) |team| {
                        if (count >= provider_picker_catalog.max_team_options) break;
                        column.labels[count] = team.slug;
                        const is_current = if (current) |slug|
                            std.mem.eql(u8, slug, team.slug) or std.mem.eql(u8, slug, team.id)
                        else
                            false;
                        // A team fx cannot use as it is shows why; that
                        // mark wins over `current`.
                        const mark = team_readiness.rowMark(team.state);
                        column.annotations[count] = if (mark.len > 0) mark else if (is_current) "current" else "";
                        count += 1;
                    }
                },
            }
            column.count = if (query.stage == .provider)
                picker_state.filterAnnotatedLabelRows(
                    ProviderRow,
                    query.query,
                    &column.labels,
                    &column.annotations,
                    &column.provider_rows,
                    count,
                )
            else
                picker_state.filterAnnotatedLabels(
                    query.query,
                    &column.labels,
                    &column.annotations,
                    count,
                );
            return column.count;
        }

        pub fn selectedDetailLines(
            app: *App,
            query: Query,
            column: *const ColumnBuffer,
            selected_index: usize,
        ) []const []const u8 {
            if (comptime !supported(App)) return &.{};
            if (query.stage != .method or column.count == 0) return &.{};
            const selected_label = column.labels[selected_index % column.count];
            return app.auth.pickerView().methodDetailLines(query.provider, selected_label);
        }

        pub fn hasQuery(app: *App) bool {
            return columnQuery(app) != null;
        }

        /// Moves the selection in the active column, a list `rows` rows tall.
        pub fn navigate(app: *App, delta: i32, rows: u16) void {
            if (comptime !supported(App)) return;
            if (!hasQuery(app)) return;
            if (columnStatus(app)) |status| {
                debug_trace.logf("provider", "provider picker ignored navigate reason={t}", .{status});
                return;
            }
            const query = columnQuery(app) orelse return;
            var column: ColumnBuffer = .{};
            const count = columnOptions(app, query, &column);
            const picker = &app.input_runtime.picker;
            switch (query.stage) {
                .provider => list_window.advanceSelectionWithin(&picker.draft.provider_column_index, &picker.draft.provider_column_window_start, count, delta, rows),
                .method => list_window.advanceSelectionWithin(&picker.draft.method_column_index, &picker.draft.method_column_window_start, count, delta, rows),
                .team => list_window.advanceSelectionWithin(&picker.draft.team_column_index, &picker.draft.team_column_window_start, count, delta, rows),
                .key_source => list_window.advanceSelectionWithin(&picker.draft.key_source_column_index, &picker.draft.key_source_column_window_start, count, delta, rows),
                .api_key => {},
            }
        }

        /// Tab: write the highlighted option into the composer without moving
        /// to the next column. No space follows it, so the text still names
        /// this column.
        pub fn autocomplete(app: *App) !void {
            if (comptime !supported(App)) return;
            if (!hasQuery(app)) return;
            if (columnStatus(app)) |status| {
                debug_trace.logf("provider", "provider picker ignored tab reason={t}", .{status});
                return;
            }
            const query = columnQuery(app) orelse return;
            const stage = query.stage;
            if (stage == .api_key) return;
            var column: ColumnBuffer = .{};
            _ = columnOptions(app, query, &column);
            const picked = selectedIndex(app, query, &column) orelse return;
            const selected = column.labels[picked];

            const prefix = try app.alloc.dupe(u8, query.prefix);
            defer app.alloc.free(prefix);
            const provider_slug = provider_catalog.find(query.provider).slug;
            const method_slug = if (query.method) |method| provider_picker_catalog.methodSlug(method) else "";

            switch (stage) {
                .provider => {
                    try setComposerText(app, "{s}{s}", .{ prefix, selected });
                    // The rewrite clears the highlight, and the built-in row
                    // now comes first for the same text. Keep a connection
                    // highlighted, so Enter still switches to it.
                    const row = column.provider_rows[picked];
                    switch (row) {
                        .builtin => {},
                        .configured => highlightProviderRow(app, row),
                    }
                },
                .method => try setComposerText(app, "{s}{s} {s}", .{ prefix, provider_slug, selected }),
                .team, .key_source => try setComposerText(app, "{s}{s} {s} {s}", .{ prefix, provider_slug, method_slug, selected }),
                .api_key => unreachable,
            }
            app.shell.render_requests.request(.footer);
        }

        /// What Space does in the picker: type a space, consume it, or submit the row.
        const SpaceAction = enum { types, consumed, submits };

        /// Space advances only when the exact typed token opens another column
        /// with no side effects: a provider that has a method column, or the
        /// `api-key` method (its next column is local). A highlighted connection
        /// takes the space and changes nothing, so the text keeps its name.
        /// Everything that acts (switching, OAuth, saving) stays on Enter, so a
        /// reflexive space never commits and never touches the network.
        fn spaceAction(app: *App) SpaceAction {
            if (comptime !supported(App)) return .types;
            if (columnStatus(app) != null) return .types;
            if (!hasQuery(app)) return .types;
            const query = columnQuery(app) orelse return .types;
            if (app.input_runtime.edit_state.cursor != app.input_runtime.edit_state.input.items.len) return .types;
            if (std.mem.trim(u8, query.query, " \t").len == 0) return .types;

            var column: ColumnBuffer = .{};
            _ = columnOptions(app, query, &column);
            const index = typedIndex(app, query, &column) orelse return .types;
            switch (query.stage) {
                .provider => switch (column.provider_rows[index]) {
                    .configured => {
                        debug_trace.logf("provider", "provider picker ignored space reason=connection_row", .{});
                        return .consumed;
                    },
                    .builtin => if (!providerRowOpensMethods(column.provider_rows[index])) return .types,
                },
                .method => {
                    if (provider_picker_catalog.parseMethod(column.labels[index]) != .api_key) return .types;
                },
                .team, .key_source, .api_key => return .types,
            }
            return .submits;
        }

        pub fn advanceOnSpace(app: *App) !bool {
            return switch (spaceAction(app)) {
                .types => false,
                .consumed => true,
                .submits => try submit(app),
            };
        }

        /// Enter: open the next column, or hand the completed choice to the
        /// auth runtime. Right at the end of the text and a Space that
        /// advances act through here too, so active or queued work refuses
        /// all three alike.
        pub fn submit(app: *App) !bool {
            if (comptime !supported(App)) return false;
            if (!hasQuery(app)) return false;
            if (try AuthRuntime.reject_provider_picker_if_busy(app, agents.screenAgentOf(app))) return true;
            if (columnStatus(app)) |status| {
                debug_trace.logf("provider", "provider picker ignored enter reason={t}", .{status});
                return true;
            }
            const query = columnQuery(app) orelse return false;
            var column: ColumnBuffer = .{};
            _ = columnOptions(app, query, &column);
            // No matching option: let Enter fall through so the router reports
            // the unknown text instead of silently eating the key.
            const picked = selectedIndex(app, query, &column) orelse return false;
            if (try openNextColumn(app, query, &column, picked)) return true;
            const selected = column.labels[picked];

            switch (query.stage) {
                .provider => switch (column.provider_rows[picked]) {
                    .builtin => |provider| {
                        try commit(app, .{ .provider = provider });
                        return true;
                    },
                    .configured => |definition_index| return try submitConfiguredProvider(app, definition_index),
                },
                .method => {
                    const method = provider_picker_catalog.parseMethod(selected) orelse return false;
                    try app.auth.refreshSourceInventory(app.alloc);
                    const provider = query.provider;
                    if (method == .plan) {
                        const view = app.auth.pickerView();
                        if (view.available_sources.contains(.google_subscription)) {
                            if (try commitGooglePlanSource(app, agents.screenAgentOf(app)) == .done) return true;
                        }
                        app.input_runtime.inputResetState().clearCurrent(app.alloc);
                        try AuthRuntime.beginGoogleSignInForProviderPicker(app, agents.screenAgentOf(app));
                        app.shell.render_requests.request(.footer);
                        return true;
                    }
                    // A team list from an earlier visit would show as the team
                    // column while the new one loads (`columnAfterMethod`).
                    app.auth.releaseLoadedTeamSelection(app.alloc);
                    // A first sign-in picks the team as part of the OAuth flow,
                    // so the team column only earns a place once a session
                    // exists to list teams for. Listing talks to the network,
                    // so it may finish in `collectProviderPickerTeams`.
                    const teams = (try AuthRuntime.beginTeamsForProviderPicker(app)) orelse {
                        app.input_runtime.picker.team_list_provider = provider;
                        app.shell.render_requests.request(.footer);
                        return true;
                    };
                    try continueOauthChoice(app, query.prefix, provider, teams);
                    return true;
                },
                .key_source => {
                    const key_source = provider_picker_catalog.parseKeySource(selected) orelse return false;
                    const credential = provider_picker_catalog.keySourceCredential(key_source) orelse return false;
                    try commitSource(app, agents.screenAgentOf(app), credential, query.provider);
                    return true;
                },
                // Enter is consumed by the key field itself, which the auth
                // runtime routes before the composer ever sees the byte.
                .api_key => return false,
                .team => {
                    const index = teamIndex(app, selected) orelse return false;
                    try commitTeam(app, agents.screenAgentOf(app), index, query.provider);
                    return true;
                },
            }
        }

        /// Enter on a row whose next column the picker opens by itself: a
        /// provider with methods, `api-key`, or `new`. Nothing is applied
        /// yet. Returns false for a row the auth runtime must act on.
        fn openNextColumn(app: *App, query: Query, column: *const ColumnBuffer, picked: usize) !bool {
            switch (query.stage) {
                .provider => {
                    const provider = switch (column.provider_rows[picked]) {
                        .builtin => |id| id,
                        .configured => return false,
                    };
                    // The provider is only a heading until the method, and
                    // then the team, are chosen too.
                    if (provider_picker_catalog.providerMethods(provider).len == 0) return false;
                    try setComposerText(app, "{s}{s} ", .{ query.prefix, provider_catalog.find(provider).slug });
                    app.shell.render_requests.request(.footer);
                    return true;
                },
                .method => {
                    if (provider_picker_catalog.parseMethod(column.labels[picked]) != .api_key) return false;
                    // The inventory is what says whether this method already
                    // has a credential to switch to; it goes stale the moment
                    // a key lands in the environment or the keychain.
                    try app.auth.refreshSourceInventory(app.alloc);
                    if (query.provider == .google) {
                        try openKeyStageForProvider(app, query.prefix, .google, .api_key, .google);
                        return true;
                    }
                    // With detected keys the next column asks which to use
                    // (or `new` to paste one); with none there is nothing
                    // to ask, so the paste field opens directly.
                    const view = app.auth.pickerView();
                    if (view.available_sources.contains(.ai_gateway_api_key) or
                        view.available_sources.contains(.stored_key))
                    {
                        try openKeyStage(app, query.prefix, .key_source);
                        return true;
                    }
                    try openKeyStage(app, query.prefix, .api_key);
                    return true;
                },
                .key_source => {
                    const key_source = provider_picker_catalog.parseKeySource(column.labels[picked]) orelse return false;
                    if (provider_picker_catalog.keySourceCredential(key_source) != null) return false;
                    try openKeyStage(app, query.prefix, .api_key);
                    return true;
                },
                .team, .api_key => return false,
            }
        }

        /// Opens `/provider google api-key` directly on the masked key field,
        /// for a worker. The line borrows the composer, so the person's draft
        /// waits aside until the prompt closes, saved or not
        /// (`closeKeyColumn`).
        pub fn openGoogleApiKeyPrompt(_: *App) !void {
            return;
        }

        /// Writes the key prompt's `/provider google api-key` line over the
        /// composer. A line that fails to write closes the key column, which
        /// gives the draft back (`closeKeyColumn`).
        fn writeGoogleApiKeyLine(_: *App) !void {
            return;
        }

        /// Whether the composer holds the key column's line as the column
        /// wrote it, `/provider <provider> api-key `, its list shown or hidden
        /// by Esc. An edit to the line makes the text the person's.
        fn keyLineHoldsComposer(app: *App) bool {
            if (!app.input_runtime.picker.key_field_open) return false;
            const command = picker_state.rawProviderCommand(&app.input_runtime.edit_state) orelse return false;
            const query = queryOf(app, command);
            return query.stage == .api_key and query.query.len == 0;
        }

        /// Closes the key column: its masked field, its line in the composer,
        /// and the draft a worker's Gemini key prompt set aside, which comes
        /// back in the line's place. Every way the column ends comes here, so
        /// the line goes when the field goes: an ended entry, a saved or
        /// failed key, or an edit to the line while the key saves
        /// (`settleKeyColumn`), another surface that takes the composer or
        /// sets it aside, such as the agent list, a model picker, or a query
        /// menu (`app_commands.closeComposerMenus`), the sign-in picker's
        /// close (`input_completion_runtime.closeAuthPicker`), Ctrl+X over a
        /// prompt that covers the field, Esc on the `/provider` list, every
        /// agent switch, and an error as a prompt opens. The line never
        /// rides in a draft set aside, so nothing has to find it there later.
        /// A save in flight goes on, and its end finds the column closed and
        /// touches no composer, which may be another agent's by then. Text
        /// that replaced the line stays. True when the column was open or a
        /// draft came back.
        pub fn closeKeyColumn(app: *App) bool {
            if (comptime !supported(App)) return false;
            const line_held = keyLineHoldsComposer(app);
            const picker = &app.input_runtime.picker;
            const was_open = picker.key_field_open;
            if (was_open) {
                app.auth.cancelInlineApiKeyEntry(app.alloc);
                picker.key_field_open = false;
                app.shell.render_requests.request(.footer);
            }
            if (app.input_runtime.modelPickerHoldingDraft() == .google_api_key) {
                const borrowed_bytes = app.input_runtime.edit_state.input.items.len;
                if (!line_held and borrowed_bytes > 0) {
                    debug_trace.logf("input", "key column closed; discarding borrowed composer bytes={d} to restore the draft", .{borrowed_bytes});
                }
                return app_commands.Handlers(App).giveBackModelPickerDraftOf(app, .google_api_key) or was_open;
            }
            if (line_held) app.input_runtime.inputResetState().clearCurrent(app.alloc);
            return was_open;
        }

        /// Closes the key column once its field takes no more keys, as while
        /// its key saves, for a surface that takes the composer
        /// (`app_commands.closeComposerMenus`). A field that still takes keys
        /// is the sign-in picker's, and closes with it
        /// (`input_completion_runtime.closeAuthPicker`), which also drops a
        /// prompt that waited for the sign-in. True when the column closed.
        pub fn closeKeyColumnPastEntry(app: *App) bool {
            if (comptime !supported(App)) return false;
            if (keyFieldTakesKeys(app)) return false;
            return closeKeyColumn(app);
        }

        /// Whether the key column's masked field still takes keys, so its
        /// line holds the composer and nothing else may write there until
        /// the field closes.
        pub fn keyFieldTakesKeys(app: *App) bool {
            if (comptime !supported(App)) return false;
            return app.auth.apiKeyInlineActive();
        }

        /// Whether a secret entry holds the composer now: the inline key
        /// field, whose line holds it until its key saves, or, while the
        /// sign-in picker shows, its staged key field or its sign-in code
        /// entry. A picker that a running turn hides waits unseen, and the
        /// composer takes the person's own keys and pastes then
        /// (`composer_menu.SignInPicker.place`).
        pub fn keyEntryHoldsComposer(app: *App) bool {
            if (comptime supported(App)) {
                if (app.input_runtime.picker.key_field_open) return true;
            }
            if (comptime !@hasField(App, "auth") or !@hasDecl(@TypeOf(app.auth), "apiKeyEntryActive")) return false;
            const code_entry_open = if (comptime @hasDecl(@TypeOf(app.auth), "signInCodeEntryActive"))
                app.auth.signInCodeEntryActive()
            else
                false;
            if (!app.auth.apiKeyEntryActive() and !code_entry_open) return false;
            return composer_menu.Menus(App).signInPlace(app, agents.screenAgentOf(app)) != .hidden;
        }

        /// How many key fields, and sign-in code entries, have opened so
        /// far. The act that starts a write, such as a paste, Ctrl+V, or a
        /// paste event, keeps the count so its result can learn that one
        /// opened since.
        pub fn keyEntriesOpened(app: *App) u32 {
            if (comptime !@hasField(App, "auth") or !@hasDecl(@TypeOf(app.auth), "secretEntriesOpened")) return 0;
            return app.auth.secretEntriesOpened();
        }

        pub fn keyFieldOpenedSince(app: *App, opened_at_start: u32) bool {
            return keyEntriesOpened(app) != opened_at_start;
        }

        /// The one rule for a write that reaches the composer after the act
        /// that asked for it: a paste's end, a terminal's reply, or a
        /// clipboard read (`RULES.md` R1.8, R4.8). It lands only when no key
        /// entry holds the composer now and no key field opened since the
        /// act began. A paste or Ctrl+V the person makes while a turn hides
        /// a staged key field so lands in the composer they see, as typed
        /// keys do, and a result whose act began before a key field opened
        /// never lands: the clipboard may hold the key the person copied for
        /// it (`tests/tla/clipboard_read/ClipboardRead.tla` KeyFieldUntouched,
        /// NoWriteAfterKeyFieldOpened).
        pub fn lateComposerWrite(app: *App, key_field_opened_since: bool) LateComposerWrite {
            if (keyEntryHoldsComposer(app)) return .entry_holds_composer;
            if (key_field_opened_since) return .entry_opened_since;
            return .lands;
        }

        /// Closes the key column once nothing holds it open: the field took
        /// its last key (Enter, Esc, Ctrl+C, or Ctrl+D) and no save runs, or
        /// its line left the composer. While a key saves, the line stays to
        /// say so. Runs after every key, so text read with Ctrl+C lands in the
        /// draft that comes back, and on every tick, so a save's end retires it.
        pub fn settleKeyColumn(app: *App) void {
            if (comptime !supported(App)) return;
            if (!app.input_runtime.picker.key_field_open) return;
            const in_use = app.auth.apiKeyInlineActive() or app.auth.apiKeySaveInFlight();
            if (in_use and keyLineHoldsComposer(app)) return;
            _ = closeKeyColumn(app);
        }

        /// Opens one of the api-key stages under the `api-key` argument: the
        /// which-key list, or the masked entry field (whose bytes the auth
        /// runtime owns; the composer only carries the breadcrumb).
        fn openKeyStage(app: *App, prefix: []const u8, stage: ProviderPickerStage) !void {
            try openKeyStageForProvider(app, prefix, .gateway, stage, .gateway);
        }

        fn openKeyStageForProvider(
            app: *App,
            prefix: []const u8,
            provider: model_provider.ProviderId,
            stage: ProviderPickerStage,
            _: auth_runtime.ApiKeyTarget,
        ) !void {
            const provider_slug = provider_catalog.find(provider).slug;
            const method_slug = provider_picker_catalog.methodSlug(.api_key);
            const stable_prefix = try app.alloc.dupe(u8, prefix);
            defer app.alloc.free(stable_prefix);

            if (stage == .api_key) {
                // First: opening the field closes the surfaces that hold the
                // composer, with any key column open before (`auth.picker_opening`),
                // which would take this column's line too.
                app.auth.openApiKeyPickerInline(app.alloc);}
            errdefer if (stage == .api_key) app.auth.cancelInlineApiKeyEntry(app.alloc);
            try setComposerText(app, "{s}{s} {s} ", .{ stable_prefix, provider_slug, method_slug });
            app.input_runtime.picker.key_field_open = stage == .api_key;
            app.shell.render_requests.request(.footer);
        }

        /// Left arrow at the start of a column: reopen the column to its left.
        pub fn stepBack(app: *App) !bool {
            if (comptime !supported(App)) return false;
            if (!hasQuery(app)) return false;
            const query = columnQuery(app) orelse return false;
            if (query.stage == .provider) return false;

            const prefix = try app.alloc.dupe(u8, query.prefix);
            defer app.alloc.free(prefix);
            const provider_slug = provider_catalog.find(query.provider).slug;

            switch (query.stage) {
                .provider => return false,
                // Arrow keys never reach here while the key field is active;
                // its entry routing consumes them. Esc is the way out.
                .api_key => return false,
                .method => {
                    // Back to the full provider column, not to the committed
                    // token as a filter: the point of stepping back is seeing
                    // the alternatives again, with the old choice preselected.
                    try setComposerText(app, "{s}", .{prefix});
                    syncProviderSelection(app, provider_slug);
                },
                .team, .key_source => {
                    try setComposerText(app, "{s}{s} ", .{ prefix, provider_slug });
                    if (query.method) |method| syncMethodSelection(app, query.provider, method);
                },
            }
            app.shell.render_requests.request(.footer);
            return true;
        }

        /// Lets go of the picker's state outside the draft: the team list it
        /// loaded and the key column.
        pub fn abandon(app: *App) void {
            if (comptime !supported(App)) return;
            app.auth.releaseLoadedTeamSelection(app.alloc);
            _ = closeKeyColumn(app);
        }

        /// A configured connection commits like a built-in provider. The auth
        /// runtime owns the settings load, the credential, the model, and the
        /// persistence, so a configured switch refuses busy work and resumes a
        /// held prompt exactly as a built-in one does.
        fn submitConfiguredProvider(app: *App, definition_index: usize) !bool {
            if (comptime !@hasField(App, "provider_selection")) return false;
            const definitions = app.provider_selection.definitions;
            if (definition_index >= definitions.definitions.len) return false;
            const definition = definitions.definitions[definition_index];
            const raw_id = model_provider.parse(definition.id) orelse return false;
            const bound = raw_id.bind(definitions) catch return false;
            try commit(app, .{ .provider = bound });
            return true;
        }

        fn commit(app: *App, choice: auth_runtime.Choice) !void {
            // Clear first: the choice may open the device-code or API key
            // screen, and a leftover `/provider ...` line under it reads as if the
            // picker were still waiting for input.
            app.input_runtime.inputResetState().clearCurrent(app.alloc);
            try AuthRuntime.applyPickerChoice(app, agents.screenAgentOf(app), choice);
            app.shell.render_requests.request(.footer);
        }

        /// An ambient OIDC token satisfies the oauth method without a browser
        /// round trip. It is the only source worth switching to here: a stored
        /// fx login session that reached this point was already judged dead by
        /// the team load, so offering it back would switch to a corpse.
        /// Resumes the Vercel account choice once its team list loads, if the
        /// picker still shows the method column of the provider it loaded for.
        pub fn collectProviderPickerTeams(app: *App) !void {
            if (comptime !supported(App)) return;
            if (comptime !@hasDecl(@TypeOf(app.auth), "takeTeamList")) return;
            const loaded = app.auth.takeTeamList(.provider_picker) orelse return;
            const loaded_for = app.input_runtime.picker.team_list_provider;
            app.input_runtime.picker.team_list_provider = null;
            const active = columnQuery(app);
            const query = if (active) |value| if (showsMethodsOf(value, loaded_for)) value else null else null;
            if (query == null) {
                debug_trace.logf("provider", "team list dropped reason=picker_moved", .{});
                var dropped = loaded;
                if (dropped) |*selection| selection.deinit(app.alloc) else |_| {}
                // An open picker still shows the loading line until a redraw;
                // the list is gone now, so draw its rows without another key.
                if (active != null) app.shell.render_requests.request(.footer);
                return;
            }
            const teams = try AuthRuntime.finishTeamsForProviderPicker(app, loaded);
            try continueOauthChoice(app, query.?.prefix, query.?.provider, teams);
        }

        /// Finishes choosing a Vercel account once the team column is known.
        fn continueOauthChoice(
            app: *App,
            query_prefix: []const u8,
            provider: model_provider.ProviderId,
            teams: AuthRuntime.TeamColumn,
        ) !void {
            // Rewriting the composer replaces the text these borrow.
            const prefix = try app.alloc.dupe(u8, query_prefix);
            defer app.alloc.free(prefix);

            switch (teams) {
                .ready => {},
                .needs_sign_in, .blocked => {
                    // An ambient OIDC token satisfies oauth without a browser
                    // round trip; switch to it instead of forcing a sign-in it
                    // does not need.
                    if (ambientOauthSource(app)) |source| {
                        try commitSource(app, agents.screenAgentOf(app), source, provider);
                        return;
                    }
                    if (teams == .blocked) return;
                    app.input_runtime.inputResetState().clearCurrent(app.alloc);
                    try AuthRuntime.beginSignInForProviderPicker(app, agents.screenAgentOf(app));
                    app.shell.render_requests.request(.footer);
                    return;
                },
                // Teams refine the account rather than gate it, so this is the
                // last column the choice has: the login is still the
                // credential the user asked for, teams or not.
                .unavailable => {
                    try commitSource(app, agents.screenAgentOf(app), .fx_login, provider);
                    return;
                },
            }
            try openTeamColumn(app, prefix, provider);
        }

        /// Writes the oauth choice and shows the loaded team list as the
        /// last column, on the saved team.
        fn openTeamColumn(app: *App, prefix: []const u8, provider: model_provider.ProviderId) !void {
            const provider_slug = provider_catalog.find(provider).slug;
            const method_slug = provider_picker_catalog.methodSlug(.oauth);
            try setComposerText(app, "{s}{s} {s} ", .{ prefix, provider_slug, method_slug });
            selectCurrentTeam(app);
            app.shell.render_requests.request(.footer);
        }

        fn ambientOauthSource(app: *App) ?credentials.Source {
            const view = app.auth.pickerView();
            if (!view.available_sources.contains(.vercel_oidc_token)) return null;
            if (app.auth.credentialSource() == .vercel_oidc_token) return null;
            return .vercel_oidc_token;
        }

        /// What the Google plan method does after the saved plan was tried:
        /// `sign_in` when there is none to use, so the picker signs in.
        const GooglePlanChoice = enum { done, sign_in };

        fn commitGooglePlanSource(_: *App, _: *AppAgent) !GooglePlanChoice {
            return .done;
        }

        /// Switching to a detected credential is a complete leaf: apply the
        /// source, then the provider it authenticates.
        fn commitSource(app: *App, agent: *AppAgent, source: credentials.Source, provider: model_provider.ProviderId) !void {
            app.input_runtime.inputResetState().clearCurrent(app.alloc);
            // The provider only follows a credential that actually applied;
            // switching after a failed selection would strand the provider
            // without the credential the user just asked it to use.
            if (try AuthRuntime.applySourceChoice(app, agent, source) == .switched) {
                if (!provider_runtime.providerOf(app, agent).eql(provider)) {
                    try AuthRuntime.applyPickerChoice(app, agent, .{ .provider = provider });
                }
            }
            app.shell.render_requests.request(.footer);
        }

        /// The team is the last column, so this is where the whole path
        /// (provider, method, team) finally takes effect.
        fn commitTeam(app: *App, agent: *AppAgent, index: usize, provider: model_provider.ProviderId) !void {
            // A refusal keeps the list open, so the person can pick another
            // team; every other pick leaves the list.
            if (AuthRuntime.teamPickPlan(app, index) != .show_refusal) {
                app.input_runtime.inputResetState().clearCurrent(app.alloc);
            }
            if (try AuthRuntime.chooseTeam(app, agent, index) == .switched) {
                if (!provider_runtime.providerOf(app, agent).eql(provider)) {
                    try AuthRuntime.applyPickerChoice(app, agent, .{ .provider = provider });
                }
            }
            app.shell.render_requests.request(.footer);
        }

        /// Puts the provider highlight on `row` in the column that the
        /// composer's new text lists. A row the new text no longer lists keeps
        /// the reset highlight.
        fn highlightProviderRow(app: *App, row: ProviderRow) void {
            const query = columnQuery(app) orelse return;
            if (query.stage != .provider) return;
            var column: ColumnBuffer = .{};
            const count = columnOptions(app, query, &column);
            for (column.provider_rows[0..count], 0..) |candidate, index| {
                if (!std.meta.eql(candidate, row)) continue;
                pinProviderHighlight(app, index, count);
                return;
            }
        }

        fn pinProviderHighlight(app: *App, index: usize, count: usize) void {
            const picker = &app.input_runtime.picker;
            picker.draft.provider_column_index = index;
            picker.draft.provider_column_window_start = list_window.updateEdgeStart(
                0,
                count,
                index,
                list_window.default_max_picker_rows,
            );
        }

        /// The row Enter acts on: the row the typed text names, else the
        /// highlighted row.
        fn selectedIndex(
            app: *App,
            query: Query,
            column: *const ColumnBuffer,
        ) ?usize {
            if (column.count == 0) return null;
            return typedIndex(app, query, column) orelse currentIndex(app, query.stage) % column.count;
        }

        /// The row the typed text names, which Space and Enter both act on: the
        /// highlighted row when its label is the typed text, else the first
        /// exact match.
        fn typedIndex(
            app: *App,
            query: Query,
            column: *const ColumnBuffer,
        ) ?usize {
            if (column.count == 0) return null;
            const highlighted = currentIndex(app, query.stage) % column.count;
            if (typedLabelMatches(query.query, column.labels[highlighted])) return highlighted;
            return exactIndex(query.query, column);
        }

        fn currentIndex(app: *App, stage: ProviderPickerStage) usize {
            const picker = &app.input_runtime.picker;
            return switch (stage) {
                .provider => picker.draft.provider_column_index,
                .method => picker.draft.method_column_index,
                .team => picker.draft.team_column_index,
                .key_source => picker.draft.key_source_column_index,
                .api_key => 0,
            };
        }

        fn teamIndex(app: *App, slug: []const u8) ?usize {
            const selection = app.auth.loadedTeamSelection() orelse return null;
            for (selection.teams.items, 0..) |team, index| {
                if (std.mem.eql(u8, team.slug, slug)) return index;
            }
            return null;
        }

        fn selectCurrentTeam(app: *App) void {
            const picker = &app.input_runtime.picker;
            picker.draft.team_column_index = 0;
            picker.draft.team_column_window_start = 0;

            const selection = app.auth.loadedTeamSelection() orelse return;
            // Only the rows the column shows can be the default, so the
            // cursor never wraps past the column (`columnOptions`).
            const shown = selection.teams.items[0..@min(selection.teams.items.len, provider_picker_catalog.max_team_options)];
            const saved = if (savedTeamIndex(selection)) |found| (if (found < shown.len) found else null) else null;
            // The saved team when fx can use it, else the first team it can
            // use (`tests/tla/team_readiness/TeamPick.tla` NeverDefaultKnownRefused).
            const index = team_readiness.defaultIndex(shown, saved);
            if (index >= shown.len) return;
            picker.draft.team_column_index = index;
            picker.draft.team_column_window_start = list_window.updateEdgeStart(
                0,
                shown.len,
                index,
                list_window.default_max_picker_rows,
            );
        }

        fn savedTeamIndex(selection: anytype) ?usize {
            const current = selection.currentTeam() orelse return null;
            for (selection.teams.items, 0..) |team, index| {
                if (std.mem.eql(u8, current, team.slug) or std.mem.eql(u8, current, team.id)) return index;
            }
            return null;
        }

        fn syncMethodSelection(app: *App, provider: model_provider.ProviderId, method: provider_picker_catalog.Method) void {
            for (provider_picker_catalog.providerMethods(provider), 0..) |candidate, index| {
                if (candidate != method) continue;
                app.input_runtime.picker.draft.method_column_index = index;
                return;
            }
        }

        fn syncProviderSelection(app: *App, slug: []const u8) void {
            var slugs: [provider_picker_catalog.max_provider_options][]const u8 = undefined;
            const count = provider_picker_catalog.providerOptions(&slugs);
            for (slugs[0..count], 0..) |candidate, index| {
                if (!std.mem.eql(u8, candidate, slug)) continue;
                pinProviderHighlight(app, index, count);
                return;
            }
        }

        fn setComposerText(app: *App, comptime fmt: []const u8, args: anytype) !void {
            const text = try app.alloc.print(fmt, args);
            defer app.alloc.free(text);
            try app.input_runtime.textReplacementState().replace(app.alloc, text);
        }
    };
}

fn providerAnnotation(
    _: model_provider.ProviderId,
    is_current: bool,
    _: ?credentials.Source,
) []const u8 {
    if (!is_current) return "";
    return "current";
}

fn configuredProviderAnnotation(
    buf: *[max_configured_annotation_bytes]u8,
    mod_name: ?[]const u8,
    is_current: bool,
) []const u8 {
    if (mod_name) |name| {
        var writer = std.Io.Writer.fixed(buf);
        const printed = if (is_current)
            writer.print("mod {s} · current", .{name})
        else
            writer.print("mod {s}", .{name});
        printed catch return if (is_current) "mod · current" else "mod";
        return writer.buffered();
    }
    return if (is_current) "settings · current" else "settings";
}

fn methodAnnotation(
    _: model_provider.ProviderId,
    _: provider_picker_catalog.Method,
    in_use: bool,
    _: auth_runtime.PickerView,
) []const u8 {
    return if (in_use) "current" else "";
}

/// Whether a label is the typed text, ignoring case and the surrounding spaces.
fn typedLabelMatches(raw_query: []const u8, label: []const u8) bool {
    const query = std.mem.trim(u8, raw_query, " \t");
    return query.len > 0 and std.ascii.eqlIgnoreCase(label, query);
}

/// The first row whose label is the typed text. A built-in row comes first, so
/// typed `vercel` picks it, and a Down onto a connection of that name picks the
/// connection (see `typedIndex`).
fn exactIndex(raw_query: []const u8, column: *const ColumnBuffer) ?usize {
    for (column.labels[0..column.count], 0..) |candidate, index| {
        if (typedLabelMatches(raw_query, candidate)) return index;
    }
    return null;
}

/// Whether Space may open the row's method column: only a built-in provider
/// with methods has one. A connection never does.
fn providerRowOpensMethods(row: ProviderRow) bool {
    return switch (row) {
        .builtin => |id| provider_picker_catalog.providerMethods(id).len > 0,
        .configured => false,
    };
}

test "exact label matching ignores case and surrounding spaces" {
    var column: ColumnBuffer = .{};
    column.labels[0] = "vercel";
    column.labels[1] = "codex";
    column.count = 2;

    try std.testing.expectEqual(@as(?usize, 1), exactIndex(" CODEX ", &column));
    try std.testing.expect(exactIndex("cod", &column) == null);
    try std.testing.expect(exactIndex("", &column) == null);
}

test "model provider identity stays aligned with the catalog slugs" {
    var slugs: [provider_picker_catalog.max_provider_options][]const u8 = undefined;
    const count = provider_picker_catalog.providerOptions(&slugs);
    for (slugs[0..count]) |slug| {
        const id: model_provider.ProviderId = provider_catalog.parse(slug).?;
        try std.testing.expectEqualStrings(slug, provider_catalog.find(id).slug);
    }
}

const core_input_runtime = @import("../input/runtime.zig");
const login_flow = @import("../auth/login_flow.zig");
const input_completion_runtime = @import("input_completion_runtime.zig");
const ColumnTestApp = struct {
    alloc: std.mem.Allocator,
    input_runtime: core_input_runtime.Runtime = .{},
    provider_selection: provider_runtime.Runtime,
    auth: TestAuth = .{},
    main_agent: TestAgent = .{},
    shell: struct {
        render_requests: struct {
            pub fn request(_: *@This(), _: enum { footer }) void {}
        } = .{},
    } = .{},

    pub const ProviderPickerAuth = FakeAuthRuntime;

    const TestAgent = struct { id: u8 = 0 };

    pub fn agent(self: *ColumnTestApp) *TestAgent {
        return &self.main_agent;
    }

    const TestAuth = struct {
        source: ?credentials.Source = null,
        mask_count: usize = 0,
        save_in_flight: bool = false,
        inventory_refresh_active: bool = false,
        team_list_loading: bool = false,
        available: auth_runtime.SourceSet = .empty,
        google_plan_label: []const u8 = "",
        google_plan_current_label: []const u8 = "",
        key_entry_active: bool = true,
        teams: ?login_flow.TeamSelection = null,
        /// What the auth runtime answers to Enter on oauth (`FakeAuthRuntime`).
        team_outcome: TeamOutcome = .ready,
        /// A team list that finished loading, for `takeTeamList`.
        arrived_teams: ?anyerror!login_flow.TeamSelection = null,
        /// How often Enter on oauth got each `TeamOutcome`.
        team_outcomes_seen: [@typeInfo(TeamOutcome).@"enum".field_names.len]usize = @splat(0),
        /// What the auth runtime answers when the person picks the Google plan (`FakeAuthRuntime`).
        plan_answer: PlanAnswer = .switched,
        /// How often the Google plan got each `PlanAnswer`, and how often a Google sign-in began.
        plan_answers_seen: [@typeInfo(PlanAnswer).@"enum".field_names.len]usize = @splat(0),
        google_sign_ins: usize = 0,
        vercel_sign_ins: usize = 0,
        oidc_switches: usize = 0,
        fx_login_switches: usize = 0,
        /// Team lists the picker took that could not load, so
        /// `finishTeamsForProviderPicker` answered `unavailable`.
        team_list_failures: usize = 0,
        /// How often the source inventory was refreshed: Enter on a method.
        inventory_refreshes: usize = 0,
        /// The choices handed to the auth runtime: switches, sign-ins, picks.
        handoffs: usize = 0,

        fn sourceInventoryRefreshActive(self: *const TestAuth) bool {
            return self.inventory_refresh_active;
        }

        pub fn teamListLoading(self: *const TestAuth) bool {
            return self.team_list_loading;
        }

        fn credentialSource(self: *const TestAuth) ?credentials.Source {
            return self.source;
        }

        fn pickerView(self: *const TestAuth) auth_runtime.PickerView {
            return .{
                .active = false,
                .available_sources = self.available,
                .selected_choice = null,
                .active_source = self.source,
                .include_skip = false,
                .google_plan_label = self.google_plan_label,
                .google_plan_current_label = self.google_plan_current_label,
            };
        }

        fn apiKeyMaskCount(self: *const TestAuth) usize {
            return self.mask_count;
        }

        fn apiKeyInlineActive(self: *const TestAuth) bool {
            return self.key_entry_active;
        }

        fn apiKeySaveInFlight(self: *const TestAuth) bool {
            return self.save_in_flight;
        }

        fn loadedTeamSelection(self: *TestAuth) ?*login_flow.TeamSelection {
            if (self.teams == null) return null;
            return &self.teams.?;
        }

        fn releaseLoadedTeamSelection(self: *TestAuth, alloc: std.mem.Allocator) void {
            if (self.teams) |*selection| selection.deinit(alloc);
            self.teams = null;
        }

        pub fn takeTeamList(self: *TestAuth, _: anytype) ?anyerror!login_flow.TeamSelection {
            const arrived = self.arrived_teams orelse return null;
            self.arrived_teams = null;
            return arrived;
        }

        fn refreshSourceInventory(self: *TestAuth, _: std.mem.Allocator) !void {
            self.inventory_refreshes += 1;
        }

        fn openApiKeyPickerInline(self: *TestAuth, _: std.mem.Allocator) void {
            self.key_entry_active = true;
        }

        fn openGoogleApiKeyPickerInline(self: *TestAuth, _: std.mem.Allocator) void {
            self.key_entry_active = true;
        }

        fn cancelInlineApiKeyEntry(self: *TestAuth, _: std.mem.Allocator) void {
            self.key_entry_active = false;
        }
    };

    fn init(alloc: std.mem.Allocator) ColumnTestApp {
        return .{ .alloc = alloc, .provider_selection = .{ .alloc = alloc } };
    }

    fn deinit(self: *ColumnTestApp) void {
        self.auth.releaseLoadedTeamSelection(self.alloc);
        if (self.auth.arrived_teams) |arrived| {
            var selection = arrived catch login_flow.TeamSelection{};
            selection.deinit(self.alloc);
        }
        self.input_runtime.deinit(self.alloc);
        self.provider_selection.deinit();
    }
};

/// How the team list answers Enter on oauth, as `continueOauthChoice`
/// handles each answer. `loading` answers later, through `takeTeamList`.
const TeamOutcome = enum { ready, loading, needs_sign_in, blocked, unavailable };

/// How the auth runtime answers the Google plan (`applySourceChoice`): it
/// switched, it refused while work runs (`busy`), the plan can't be used
/// now, or there is no saved plan (`error.GoogleSignInRequired`).
const PlanAnswer = enum { switched, busy, unavailable, sign_in_required };

/// One team the fake Vercel login lists. Caller owns the result.
fn fakeTeamsForTest(alloc: std.mem.Allocator) !login_flow.TeamSelection {
    var selection: login_flow.TeamSelection = .{};
    errdefer selection.deinit(alloc);
    try selection.teams.ensureTotalCapacity(alloc, 1);
    const id = try alloc.dupe(u8, "team_1");
    errdefer alloc.free(id);
    const slug = try alloc.dupe(u8, "acme");
    errdefer alloc.free(slug);
    const name = try alloc.dupe(u8, "Acme");
    selection.teams.appendAssumeCapacity(.{ .id = id, .slug = slug, .name = name });
    return selection;
}

/// Stands in for `app_auth_runtime.Runtime` behind `Runtime.submit`: it
/// records what the picker hands off and gives the answer the real one gives,
/// with no sign-in, network, or credential store.
const FakeAuthRuntime = struct {
    pub const TeamColumn = enum { ready, needs_sign_in, unavailable, blocked };
    pub const TeamPickOutcome = enum { switched, not_switched, refusal_shown };
    const Agent = ColumnTestApp.TestAgent;

    pub fn applyPickerChoice(app: *ColumnTestApp, _: *Agent, _: auth_runtime.Choice) !void {
        app.auth.handoffs += 1;
    }

    /// No work runs in these tests, so nothing refuses a key.
    pub fn reject_provider_picker_if_busy(_: *ColumnTestApp, _: *Agent) !bool {
        return false;
    }

    /// The same three answers as the real `applySourceChoice`.
    pub const SourceChoice = enum { switched, busy, unavailable };

    /// A switch makes `source` the credential in use, as the real one does.
    pub fn applySourceChoice(app: *ColumnTestApp, _: *Agent, source: credentials.Source) error{ GoogleSignInRequired, OutOfMemory }!SourceChoice {
        app.auth.handoffs += 1;
        const choice: SourceChoice = if (source != .google_subscription) .switched else choice: {
            app.auth.plan_answers_seen[@backingInt(app.auth.plan_answer)] += 1;
            break :choice switch (app.auth.plan_answer) {
                .switched => .switched,
                .busy => .busy,
                .unavailable => .unavailable,
                .sign_in_required => return error.GoogleSignInRequired,
            };
        };
        if (choice != .switched) return choice;
        app.auth.source = source;
        switch (source) {
            .vercel_oidc_token => app.auth.oidc_switches += 1,
            .fx_login => app.auth.fx_login_switches += 1,
            else => {},
        }
        return choice;
    }

    pub fn beginGoogleSignInForProviderPicker(app: *ColumnTestApp, _: *Agent) !void {
        app.auth.handoffs += 1;
        app.auth.google_sign_ins += 1;
    }

    pub fn beginSignInForProviderPicker(app: *ColumnTestApp, _: *Agent) !void {
        app.auth.handoffs += 1;
        app.auth.vercel_sign_ins += 1;
    }

    pub fn beginTeamsForProviderPicker(app: *ColumnTestApp) !?TeamColumn {
        app.auth.team_outcomes_seen[@backingInt(app.auth.team_outcome)] += 1;
        return switch (app.auth.team_outcome) {
            .ready => try finishTeamsForProviderPicker(app, fakeTeamsForTest(app.alloc)),
            .loading => {
                app.auth.team_list_loading = true;
                return null;
            },
            .needs_sign_in => .needs_sign_in,
            .blocked => .blocked,
            .unavailable => .unavailable,
        };
    }

    /// Adopts a list that loaded, as the real one does, or answers
    /// `needs_sign_in` for no session and `unavailable` for a list that
    /// could not load.
    pub fn finishTeamsForProviderPicker(app: *ColumnTestApp, loaded: anyerror!login_flow.TeamSelection) !TeamColumn {
        var selection = loaded catch |err| {
            if (err == error.NoSession) return .needs_sign_in;
            app.auth.team_list_failures += 1;
            return .unavailable;
        };
        app.auth.releaseLoadedTeamSelection(app.alloc);
        app.auth.teams = selection.take();
        return .ready;
    }

    pub fn teamPickPlan(_: *ColumnTestApp, _: usize) ?team_readiness.PickPlan {
        return null;
    }

    pub fn chooseTeam(app: *ColumnTestApp, _: *Agent, _: usize) !TeamPickOutcome {
        app.auth.handoffs += 1;
        return .switched;
    }
};

fn fillColumn(app: *ColumnTestApp, stage: ProviderPickerStage, query: []const u8, column: *ColumnBuffer) void {
    column.* = .{};
    _ = Runtime(ColumnTestApp).columnOptions(app, .{
        .stage = stage,
        .prefix = "/provider ",
        .query = query,
        .token_start = 0,
    }, column);
}

fn methodColumnFor(app: *ColumnTestApp, provider: model_provider.ProviderId) ColumnBuffer {
    var column: ColumnBuffer = .{};
    _ = Runtime(ColumnTestApp).columnOptions(app, .{
        .stage = .method,
        .prefix = "/provider ",
        .query = "",
        .token_start = 0,
        .provider = provider,
    }, &column);
    return column;
}


test "a subscription provider has no method column to open" {
    const alloc = std.testing.allocator;
    var app = ColumnTestApp.init(alloc);
    defer app.deinit();
    try std.testing.expectEqual(@as(usize, 0), methodColumnFor(&app, .codex).count);
}

test "key column is a masked field, not a list of options" {
    const alloc = std.testing.allocator;
    var app = ColumnTestApp.init(alloc);
    defer app.deinit();

    var empty: ColumnBuffer = undefined;
    fillColumn(&app, .api_key, "", &empty);
    try std.testing.expectEqual(@as(usize, 1), empty.count);
    try std.testing.expect(std.mem.endsWith(u8, empty.labels[0], provider_picker_catalog.key_field_placeholder));

    app.auth.mask_count = 4;
    var typed: ColumnBuffer = undefined;
    fillColumn(&app, .api_key, "", &typed);
    try std.testing.expectEqual(@as(usize, 1), typed.count);
    try std.testing.expect(std.mem.find(u8, typed.labels[0], provider_picker_catalog.key_field_placeholder) == null);

    // While the save thread works the row says so instead of rendering an
    // empty ready-looking field.
    app.auth.save_in_flight = true;
    var saving: ColumnBuffer = undefined;
    fillColumn(&app, .api_key, "", &saving);
    try std.testing.expectEqual(@as(usize, 1), saving.count);
    try std.testing.expectEqualStrings("saving the key...", saving.labels[0]);
}

test "provider column lists configured connections with source and current state" {
    const alloc = std.testing.allocator;
    var app = ColumnTestApp.init(alloc);
    defer app.deinit();

    const arena = try alloc.create(std.heap.ArenaAllocator);
    arena.* = .init(alloc);
    const owned = arena.allocator();
    const defs = try owned.alloc(configured_provider.Definition, 2);
    defs[0] = .{
        .id = "omlx",
        .protocol = .@"openai-chat-completions",
        .base_url = "http://127.0.0.1:8000/v1",
        .auth = .none,
        .mod_name = null,
    };
    defs[1] = .{
        .id = "opencode-go",
        .protocol = .@"openai-chat-completions",
        .base_url = "https://opencode.ai/inference/go/openai/v1",
        .auth = .none,
        .mod_name = "demo-kit",
    };
    app.provider_selection.definitions = .{ .definitions = defs, .arena = arena };

    var column: ColumnBuffer = .{};
    fillColumn(&app, .provider, "", &column);
    try std.testing.expectEqual(@as(usize, 2), column.count);
    try std.testing.expectEqualStrings("omlx", column.labels[0]);
    try std.testing.expectEqualStrings("settings", column.annotations[0]);
    try std.testing.expectEqualStrings("opencode-go", column.labels[1]);
    try std.testing.expectEqualStrings("mod demo-kit", column.annotations[1]);

    const demo_id = try model_provider.parse("opencode-go").?.bind(app.provider_selection.definitions);
    try app.provider_selection.replaceSelection(demo_id, "openai/gpt-4.1-mini");
    fillColumn(&app, .provider, "", &column);
    try std.testing.expectEqualStrings("settings", column.annotations[0]);
    try std.testing.expectEqualStrings("mod demo-kit \u{00b7} current", column.annotations[1]);

    const local_id = try model_provider.parse("omlx").?.bind(app.provider_selection.definitions);
    try app.provider_selection.replaceSelection(local_id, "local-model");
    fillColumn(&app, .provider, "", &column);
    try std.testing.expectEqualStrings("settings \u{00b7} current", column.annotations[0]);
    try std.testing.expectEqualStrings("mod demo-kit", column.annotations[1]);

    fillColumn(&app, .provider, "open", &column);
    try std.testing.expectEqual(@as(usize, 1), column.count);
    try std.testing.expectEqualStrings("opencode-go", column.labels[0]);
    try std.testing.expectEqualStrings("mod demo-kit", column.annotations[0]);
}

test "provider column fits max configured connections" {
    const alloc = std.testing.allocator;
    var app = ColumnTestApp.init(alloc);
    defer app.deinit();

    const arena = try alloc.create(std.heap.ArenaAllocator);
    arena.* = .init(alloc);
    const owned = arena.allocator();
    const defs = try owned.alloc(configured_provider.Definition, configured_provider.max_providers);
    for (defs, 0..) |*def, i| {
        def.* = .{
            .id = try owned.print("conn-{d}", .{i}),
            .protocol = .@"openai-chat-completions",
            .base_url = "http://127.0.0.1:11434/v1",
            .auth = .none,
            .mod_name = "pack",
        };
    }
    app.provider_selection.definitions = .{ .definitions = defs, .arena = arena };

    var column: ColumnBuffer = .{};
    fillColumn(&app, .provider, "", &column);
    try std.testing.expectEqual(@as(usize, configured_provider.max_providers), column.count);
    try std.testing.expectEqualStrings("conn-31", column.labels[column.count - 1]);
    try std.testing.expectEqualStrings("mod pack", column.annotations[column.count - 1]);
}

test "Enter takes the highlighted row, and Space only a row the typed text names" {
    const alloc = std.testing.allocator;
    var app = ColumnTestApp.init(alloc);
    defer app.deinit();

    const arena = try alloc.create(std.heap.ArenaAllocator);
    arena.* = .init(alloc);
    const owned = arena.allocator();
    const defs = try owned.alloc(configured_provider.Definition, 3);
    defs[0] = .{
        .id = "omlx",
        .protocol = .@"openai-chat-completions",
        .base_url = "http://127.0.0.1:8000/v1",
        .auth = .none,
        .mod_name = null,
    };
    defs[1] = .{
        .id = "opencode-go",
        .protocol = .@"openai-chat-completions",
        .base_url = "https://opencode.ai/inference/go/openai/v1",
        .auth = .none,
        .mod_name = null,
    };
    defs[2] = .{
        .id = "openrouter",
        .protocol = .@"openai-chat-completions",
        .base_url = "https://openrouter.ai/api/v1",
        .auth = .none,
        .mod_name = null,
    };
    app.provider_selection.definitions = .{ .definitions = defs, .arena = arena };

    const rt = Runtime(ColumnTestApp);
    var column: ColumnBuffer = .{};
    const exact = Query{
        .stage = .provider,
        .prefix = "/provider ",
        .query = "openrouter",
        .token_start = 0,
    };
    fillColumn(&app, .provider, "openrouter", &column);
    try std.testing.expectEqual(@as(usize, 1), column.count);
    app.input_runtime.picker.draft.provider_column_index = 0;
    try std.testing.expectEqual(@as(?usize, 0), rt.selectedIndex(&app, exact, &column));
    try std.testing.expectEqual(@as(?usize, 0), rt.typedIndex(&app, exact, &column));

    // With no exact match, Space names no row and Enter takes the highlighted one.
    const partial = Query{
        .stage = .provider,
        .prefix = "/provider ",
        .query = "open",
        .token_start = 0,
    };
    fillColumn(&app, .provider, "open", &column);
    try std.testing.expectEqual(@as(usize, 2), column.count);
    app.input_runtime.picker.draft.provider_column_index = 1;
    try std.testing.expectEqual(@as(?usize, null), rt.typedIndex(&app, partial, &column));
    try std.testing.expectEqual(@as(?usize, 1), rt.selectedIndex(&app, partial, &column));
}

test "Tab and the arrows act on no row while the column shows a loading status" {
    const alloc = std.testing.allocator;
    var app = ColumnTestApp.init(alloc);
    defer app.deinit();
    const rt = Runtime(ColumnTestApp);

    // The team list loads, then the credentials are checked: both show one
    // status line in place of the options. With both flags set, the credential
    // check owns the line.
    const Case = struct { teams_loading: bool, inventory_refresh: bool, label: []const u8 };
    const cases = [_]Case{
        .{ .teams_loading = true, .inventory_refresh = false, .label = auth_runtime.team_list_loading_label },
        .{ .teams_loading = false, .inventory_refresh = true, .label = "checking credentials..." },
        .{ .teams_loading = true, .inventory_refresh = true, .label = "checking credentials..." },
    };
    for (cases) |case| {
        app.auth.team_list_loading = case.teams_loading;
        app.auth.inventory_refresh_active = case.inventory_refresh;
        try app.input_runtime.textReplacementState().replace(alloc, "/provider ");
        app.input_runtime.picker.draft.provider_column_index = 0;

        var column: ColumnBuffer = .{};
        fillColumn(&app, .provider, "", &column);
        try std.testing.expectEqual(@as(usize, 1), column.count);
        try std.testing.expectEqualStrings(case.label, column.labels[0]);

        try rt.autocomplete(&app);
        try std.testing.expectEqualStrings("/provider ", app.input_runtime.edit_state.input.items);
        rt.navigate(&app, 1, list_window.default_max_picker_rows);
        try std.testing.expectEqual(@as(usize, 0), app.input_runtime.picker.draft.provider_column_index);
    }
}

test "Space on a highlighted connection named vercel is consumed and keeps the text and the highlight" {
    const alloc = std.testing.allocator;
    var app = ColumnTestApp.init(alloc);
    defer app.deinit();
    const rt = Runtime(ColumnTestApp);

    const arena = try alloc.create(std.heap.ArenaAllocator);
    arena.* = .init(alloc);
    const owned = arena.allocator();
    const defs = try owned.alloc(configured_provider.Definition, 1);
    defs[0] = .{
        .id = "vercel",
        .protocol = .@"openai-chat-completions",
        .base_url = "http://127.0.0.1:11434/v1",
        .auth = .none,
        .mod_name = null,
    };
    app.provider_selection.definitions = .{ .definitions = defs, .arena = arena };

    try app.input_runtime.textReplacementState().replace(alloc, "/provider vercel");
    const picker = &app.input_runtime.picker;
    picker.draft.provider_column_index = 1;

    try std.testing.expectEqual(rt.SpaceAction.consumed, rt.spaceAction(&app));
    try std.testing.expectEqualStrings("/provider vercel", app.input_runtime.edit_state.input.items);
    try std.testing.expectEqual(@as(usize, 1), picker.draft.provider_column_index);
}

/// `ColumnTestApp` on the libfx terminal's host profile, where the picker is
/// unsupported only because the host has no native sign-in.
const WasmColumnTestApp = struct {
    alloc: std.mem.Allocator,
    input_runtime: core_input_runtime.Runtime = .{},
    provider_selection: provider_runtime.Runtime,
    auth: ColumnTestApp.TestAuth = .{},
    main_agent: ColumnTestApp.TestAgent = .{},

    pub const host_profile = runtime_profile.wasm;
};

test "a host without native sign-in shows no provider column for typed text" {
    const alloc = std.testing.allocator;
    comptime std.debug.assert(supported(ColumnTestApp));
    comptime std.debug.assert(!supported(WasmColumnTestApp));
    var native_app = ColumnTestApp.init(alloc);
    defer native_app.deinit();
    var wasm_app: WasmColumnTestApp = .{ .alloc = alloc, .provider_selection = .{ .alloc = alloc } };
    defer {
        wasm_app.input_runtime.deinit(alloc);
        wasm_app.provider_selection.deinit();
    }

    for ([_][]const u8{ "/provider ", "/provider gat", "/provider vercel ", "/login " }) |text| {
        try native_app.input_runtime.textReplacementState().replace(alloc, text);
        try std.testing.expect(Runtime(ColumnTestApp).columnQuery(&native_app) != null);
        try wasm_app.input_runtime.textReplacementState().replace(alloc, text);
        try std.testing.expect(Runtime(WasmColumnTestApp).columnQuery(&wasm_app) == null);
    }
}
