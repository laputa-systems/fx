//! The provider and model an ACP session runs and saves, and the speeds a
//! new session runs at: the rule's one owner, for `session/new`,
//! `session/load` and `session/resume`, and for the model `initialize`
//! puts the launch workspace on. `choose` runs first and may refuse, before
//! the request changes anything; `runSpeeds` gives the speeds. Both are
//! pure: the server reads the flags, the environment, the saved pair and the
//! settings, and passes them in (`server.planSessionPair`,
//! `server.speedInputs`).
//!
//! The rule follows `fx ask` and the terminal, where a run in workspace W
//! takes, first that applies: the provider from `--provider`, FX_PROVIDER,
//! the saved pair, W's settings; the model from `--model`, FX_MODEL, the saved
//! pair, W's `models`; the speeds from the settings, then `--fast` or
//! `--no-fast` and `--ultrafast` or `--no-ultrafast` (`cli_ask.zig`). ACP
//! differs on purpose in three places, each named below: a load runs the
//! flags but saves nothing (row A), a new session keeps the provider
//! `initialize` picked (row B), and a new session in the launch workspace
//! keeps the pair `initialize` picked (row D).
const std = @import("std");
const model_provider = @import("../core/config/model_provider.zig");
const model_preferences = @import("../core/config/model_preferences.zig");
const config_runtime = @import("../core/config/config_runtime.zig");
const session_codec = @import("../core/session/session_codec.zig");

pub const ProviderId = model_provider.ProviderId;

/// Where a value the run chose came from: a flag of `fx acp`, which a new
/// session saves, or the environment, which no session saves.
pub const Origin = enum { flag, env };

pub const RunProvider = struct { id: ProviderId, origin: Origin };

/// What a new session in the launch workspace keeps from `initialize`
/// (row D, open): the model it picked, the model a new session saves before
/// the flags, and the model the settings name for a `--provider` flag's
/// provider.
pub const Initialize = struct {
    model: []const u8,
    seed_model: []const u8,
    flag_provider_model: ?[]const u8,
};

/// The settings a session's pair reads: `initialize`'s pick for a new
/// session in the launch workspace (row D), else the session workspace's
/// merged models.
pub const Workspace = union(enum) {
    launch: Initialize,
    models: *const model_preferences.Preferences,
};

pub const Inputs = struct {
    /// `--provider` or FX_PROVIDER, bound to its connection; null for neither.
    run_provider: ?RunProvider,
    /// `--model` or FX_MODEL; null for neither.
    run_model: ?[]const u8,
    /// A loaded session's own pair; null for a new session.
    saved: ?session_codec.ProviderModel,
    workspace: Workspace,
    /// The provider `initialize` picked, which a new session keeps (row B).
    initialize_provider: ProviderId,
    /// The settings' provider a new session saves before the flags.
    seed_provider: ProviderId,
    /// fx's own default model, which `settingsModelFor` takes as its first argument.
    builtin_default: []const u8,
};

/// The pair a session runs, and for a new session what it saves. Every slice
/// borrows from the inputs.
pub const Choice = struct {
    provider: ProviderId,
    model: []const u8,
    /// A new session's saved model before the flags; null for a load, which
    /// saves nothing (row A).
    seed_model: ?[]const u8,
    /// The settings' model for a `--provider` flag's provider, which a new
    /// session saves with it; null when the flag is not given or the
    /// settings name none.
    flag_provider_model: ?[]const u8,
};

/// Chooses the pair, or refuses with the not-selected error when the
/// session's provider has no model, and with `error.FleetProviderUnavailable`
/// when it is not a configured connection, whoever named it.
pub fn choose(in: Inputs) config_runtime.ModelSelectionError!Choice {
    const run_provider: ?ProviderId = if (in.run_provider) |value| value.id else null;
    const provider = run_provider orelse if (in.saved) |pair| pair.provider else in.initialize_provider;
    if (!provider.admitted()) return error.FleetProviderUnavailable;
    const model = try chooseModel(in, provider, run_provider);
    if (in.saved != null) return .{ .provider = provider, .model = model, .seed_model = null, .flag_provider_model = null };
    const flag_provider: ?ProviderId = if (in.run_provider) |value| (if (value.origin == .flag) value.id else null) else null;
    return switch (in.workspace) {
        .launch => |initialize| .{
            .provider = provider,
            .model = model,
            .seed_model = initialize.seed_model,
            .flag_provider_model = if (flag_provider != null) initialize.flag_provider_model else null,
        },
        .models => |models| .{
            .provider = provider,
            .model = model,
            .seed_model = config_runtime.settingsModelFor(in.builtin_default, models, in.seed_provider, null) catch model_provider.no_model,
            .flag_provider_model = if (flag_provider) |id| config_runtime.settingsModelFor(in.builtin_default, models, id, null) catch null else null,
        },
    };
}

fn chooseModel(in: Inputs, provider: ProviderId, run_provider: ?ProviderId) config_runtime.ModelSelectionError![]const u8 {
    if (in.run_model) |model| return model;
    if (run_provider == null) if (in.saved) |pair| {
        if (!session_codec.isNoModel(pair.model)) return pair.model;
    };
    switch (in.workspace) {
        .launch => |initialize| return initialize.model,
        .models => |models| return models.get(provider) orelse try config_runtime.settingsModelFor(in.builtin_default, models, provider, null),
    }
}

pub const Speeds = struct { fast_mode: bool, ultrafast_mode: bool };

/// What a new session's speeds come from: the settings', with the
/// environment's ultrafast mode, and the launch's speed flags over them.
pub const SpeedInputs = struct {
    settings: Speeds,
    /// `--fast` (true) or `--no-fast` (false); null for neither.
    fast_flag: ?bool = null,
    /// `--ultrafast` (true) or `--no-ultrafast` (false); null for neither.
    ultrafast_flag: ?bool = null,
};

/// The speeds a new session runs at, by the rule `fx ask` applies
/// (`cli_ask.zig`): the settings', then each flag, and turning one speed on
/// turns the other off. Fast and ultrafast never run together: when both are
/// on, ultrafast wins, as a fresh launch has it
/// (`StartupState.applyLaunchTurnOverrides`).
pub fn runSpeeds(in: SpeedInputs) Speeds {
    var speeds = in.settings;
    if (in.fast_flag) |on| {
        speeds.fast_mode = on;
        if (on) speeds.ultrafast_mode = false;
    }
    if (in.ultrafast_flag) |on| {
        speeds.ultrafast_mode = on;
        if (on) speeds.fast_mode = false;
    }
    if (speeds.ultrafast_mode) speeds.fast_mode = false;
    return speeds;
}

const testing = std.testing;

/// One row of the rule table, as `choose` sees it. Rows carry the PR table's
/// IDs; X rows test edges the table does not list. N7 and L5 are N5 and L4
/// here, since FX_MODEL and `--model` reach `choose` alike, and N12 is N11,
/// since the launch workspace's settings never reach another's. S rows walk
/// the speed flags.
const Row = struct {
    name: []const u8,
    run_provider: ?RunProvider = null,
    run_model: ?[]const u8 = null,
    saved: ?session_codec.ProviderModel = null,
    launch: ?Initialize = null,
    models: []const struct { ProviderId, []const u8 } = &.{},
    /// The omlx model the workspace names, for the rows that walk the speeds.
    own_model: ?[]const u8 = null,
    initialize_provider: ProviderId,
    profile: Speeds = fast,
    speed_flag: SpeedFlag = .none,
    expect: union(enum) {
        /// `speeds`: the speeds the session runs at; null for the profile's.
        pair: struct { provider: ProviderId, model: []const u8, seed: ?[]const u8 = null, flag: ?[]const u8 = null, speeds: ?Speeds = null },
        refused: config_runtime.ModelSelectionError,
    },
};

const fast: Speeds = .{ .fast_mode = true, .ultrafast_mode = false };
const ultrafast: Speeds = .{ .fast_mode = false, .ultrafast_mode = true };
const standard: Speeds = .{ .fast_mode = false, .ultrafast_mode = false };
/// Settings that name both speeds, such as `fast_mode` with FX_ULTRAFAST.
const both: Speeds = .{ .fast_mode = true, .ultrafast_mode = true };

/// A speed flag of `fx acp`, as its parser sets the two flags
/// (`cli_surface.zig`): `--fast` also sets `--no-ultrafast`, and
/// `--ultrafast` also sets `--no-fast`.
const SpeedFlag = enum {
    none,
    fast,
    no_fast,
    ultrafast,
    no_ultrafast,

    fn inputs(flag: SpeedFlag, settings: Speeds) SpeedInputs {
        return switch (flag) {
            .none => .{ .settings = settings },
            .fast => .{ .settings = settings, .fast_flag = true, .ultrafast_flag = false },
            .no_fast => .{ .settings = settings, .fast_flag = false },
            .ultrafast => .{ .settings = settings, .fast_flag = false, .ultrafast_flag = true },
            .no_ultrafast => .{ .settings = settings, .ultrafast_flag = false },
        };
    }

    /// The profile speed each flag changes, so every row shows the flag win.
    fn profile(flag: SpeedFlag) Speeds {
        return switch (flag) {
            .none, .no_fast, .ultrafast => fast,
            .fast => standard,
            .no_ultrafast => ultrafast,
        };
    }
};

/// Where a speed row's new session starts: in the launch workspace, which
/// keeps `initialize`'s model, or in another workspace that names its own.
const Place = enum { launch, other };

fn speedRow(name: []const u8, flag: SpeedFlag, place: Place, speeds: Speeds) Row {
    return .{
        .name = name,
        .initialize_provider = omlx(),
        .speed_flag = flag,
        .profile = flag.profile(),
        .launch = if (place == .launch) .{ .model = "launch-model", .seed_model = "launch-model", .flag_provider_model = null } else null,
        .own_model = if (place == .other) "w-omlx" else null,
        .expect = .{ .pair = .{
            .provider = omlx(),
            .model = if (place == .other) "w-omlx" else "launch-model",
            .seed = if (place == .other) "w-omlx" else "launch-model",
            .speeds = speeds,
        } },
    };
}

fn omlx() ProviderId {
    return model_provider.parse("omlx").?;
}

fn decoded(comptime json: []const u8) ProviderId {
    const parsed = std.json.parseFromSlice(ProviderId, testing.allocator, json, .{}) catch unreachable;
    defer parsed.deinit();
    return parsed.value;
}

fn remote() ProviderId {
    return model_provider.parse("openrouter").?;
}

fn local() ProviderId {
    return model_provider.parse("opencode-go").?;
}

test "the session pair rule, row by row" {
    const no_model = model_provider.no_model;
    const rows = [_]Row{
        // New sessions in another workspace (`.models`).
        .{ .name = "N2 the workspace's model", .initialize_provider = remote(), .models = &.{.{ remote(), "w-remote" }}, .expect = .{ .pair = .{ .provider = remote(), .model = "w-remote", .seed = "w-remote" } } },
        .{ .name = "N4 --provider takes the workspace's model and saves it", .initialize_provider = omlx(), .run_provider = .{ .id = remote(), .origin = .flag }, .models = &.{.{ remote(), "w-remote" }}, .expect = .{ .pair = .{ .provider = remote(), .model = "w-remote", .seed = no_model, .flag = "w-remote" } } },
        .{ .name = "N5 --model wins", .initialize_provider = omlx(), .run_model = "flag-model", .models = &.{.{ omlx(), "w-omlx" }}, .expect = .{ .pair = .{ .provider = omlx(), .model = "flag-model", .seed = "w-omlx" } } },
        .{ .name = "N6 FX_PROVIDER runs and is not saved", .initialize_provider = omlx(), .run_provider = .{ .id = remote(), .origin = .env }, .models = &.{.{ remote(), "w-remote" }}, .expect = .{ .pair = .{ .provider = remote(), .model = "w-remote", .seed = no_model } } },
        .{ .name = "N8 --provider with FX_MODEL saves the workspace's model", .initialize_provider = omlx(), .run_provider = .{ .id = remote(), .origin = .flag }, .run_model = "env-model", .models = &.{.{ remote(), "w-remote" }}, .expect = .{ .pair = .{ .provider = remote(), .model = "env-model", .seed = no_model, .flag = "w-remote" } } },
        .{ .name = "N9 (row B, open) a new session keeps initialize's provider", .initialize_provider = omlx(), .models = &.{ .{ remote(), "w-remote" }, .{ omlx(), "w-omlx" } }, .expect = .{ .pair = .{ .provider = omlx(), .model = "w-omlx", .seed = "w-omlx" } } },
        .{ .name = "N14 a workspace with no model for initialize's provider refuses", .initialize_provider = omlx(), .models = &.{.{ remote(), "w-remote" }}, .expect = .{ .refused = error.ConfiguredModelNotSelected } },
        .{ .name = "N7 FX_MODEL is chosen", .initialize_provider = omlx(), .run_model = "env-model", .expect = .{ .pair = .{ .provider = omlx(), .model = "env-model", .seed = no_model } } },
        // New sessions in the launch workspace keep initialize's pair (row D, open).
        .{ .name = "N1 the launch workspace keeps initialize's model", .initialize_provider = omlx(), .launch = .{ .model = "launch-model", .seed_model = "launch-model", .flag_provider_model = null }, .expect = .{ .pair = .{ .provider = omlx(), .model = "launch-model", .seed = "launch-model" } } },
        .{ .name = "N3 --provider in the launch workspace saves initialize's model for it", .initialize_provider = omlx(), .run_provider = .{ .id = remote(), .origin = .flag }, .launch = .{ .model = "remote-model", .seed_model = "local-model", .flag_provider_model = "remote-model" }, .expect = .{ .pair = .{ .provider = remote(), .model = "remote-model", .seed = "local-model", .flag = "remote-model" } } },
        // Loads keep the saved pair and run the flags over it (row A).
        .{ .name = "L1 a saved model", .initialize_provider = omlx(), .saved = .{ .provider = remote(), .model = "saved-model" }, .models = &.{.{ remote(), "w-remote" }}, .expect = .{ .pair = .{ .provider = remote(), .model = "saved-model" } } },
        .{ .name = "L2 a saved no model takes the workspace's model", .initialize_provider = omlx(), .saved = .{ .provider = remote(), .model = no_model }, .models = &.{.{ remote(), "w-remote" }}, .expect = .{ .pair = .{ .provider = remote(), .model = "w-remote" } } },
        .{ .name = "L3 (row A) --provider runs its workspace model", .initialize_provider = omlx(), .saved = .{ .provider = local(), .model = "saved-model" }, .run_provider = .{ .id = remote(), .origin = .flag }, .models = &.{.{ remote(), "w-remote" }}, .expect = .{ .pair = .{ .provider = remote(), .model = "w-remote" } } },
        .{ .name = "L4 (row A) --model runs", .initialize_provider = omlx(), .saved = .{ .provider = remote(), .model = "saved-model" }, .run_model = "flag-model", .expect = .{ .pair = .{ .provider = remote(), .model = "flag-model" } } },
        .{ .name = "L6 FX_PROVIDER runs its workspace model over a saved no model", .initialize_provider = omlx(), .saved = .{ .provider = remote(), .model = no_model }, .run_provider = .{ .id = local(), .origin = .env }, .models = &.{ .{ remote(), "w-remote" }, .{ local(), "w-local" } }, .expect = .{ .pair = .{ .provider = local(), .model = "w-local" } } },
        // Refusals.
        .{ .name = "R2 --provider names a connection the workspace has no model for", .initialize_provider = omlx(), .run_provider = .{ .id = remote(), .origin = .flag }, .expect = .{ .refused = error.ConfiguredModelNotSelected } },
        .{ .name = "X4 a saved no model with none for its provider", .initialize_provider = omlx(), .saved = .{ .provider = local(), .model = no_model }, .expect = .{ .refused = error.ConfiguredModelNotSelected } },
        // A retired provider is refused whoever names it, before anything runs.
        .{ .name = "X5 a saved session on a retired provider", .initialize_provider = omlx(), .saved = .{ .provider = decoded("\"gateway\""), .model = "saved-model" }, .expect = .{ .refused = error.FleetProviderUnavailable } },
        .{ .name = "X5b a saved bound session on a retired provider", .initialize_provider = omlx(), .saved = .{ .provider = decoded("{\"name\":\"gateway\",\"binding\":\"0000000000000000000000000000000000000000000000000000000000000000\"}"), .model = "saved-model" }, .expect = .{ .refused = error.FleetProviderUnavailable } },
        .{ .name = "X6 --provider names a retired provider", .initialize_provider = omlx(), .run_provider = .{ .id = decoded("\"codex\""), .origin = .flag }, .models = &.{.{ omlx(), "w-omlx" }}, .expect = .{ .refused = error.FleetProviderUnavailable } },
        .{ .name = "X7 initialize's provider is a retired one", .initialize_provider = decoded("\"grok\""), .expect = .{ .refused = error.FleetProviderUnavailable } },
        .{ .name = "X8 a saved session on an unapproved connection", .initialize_provider = omlx(), .saved = .{ .provider = decoded("\"local\""), .model = "saved-model" }, .expect = .{ .refused = error.FleetProviderUnavailable } },
        // Speed flags: each sets the speed of every new session.
        speedRow("S1 --no-fast, launch workspace", .no_fast, .launch, standard),
        speedRow("S2 --no-fast, other workspace's own model", .no_fast, .other, standard),
        speedRow("S3 --fast, launch workspace", .fast, .launch, fast),
        speedRow("S4 --fast, other workspace's own model", .fast, .other, fast),
        speedRow("S5 --ultrafast, launch workspace", .ultrafast, .launch, ultrafast),
        speedRow("S6 --ultrafast, other workspace's own model", .ultrafast, .other, ultrafast),
        speedRow("S7 --no-ultrafast, launch workspace", .no_ultrafast, .launch, standard),
        speedRow("S8 --no-ultrafast, other workspace's own model", .no_ultrafast, .other, standard),
        // No flag: the profile's speeds.
        speedRow("S9 no flag, launch workspace", .none, .launch, fast),
        speedRow("S10 no flag, other workspace's own model", .none, .other, fast),
        // Fast and ultrafast never run together: ultrafast wins.
        .{ .name = "S32 fast and ultrafast in the settings, chosen model", .initialize_provider = omlx(), .profile = both, .models = &.{.{ omlx(), "w-omlx" }}, .expect = .{ .pair = .{ .provider = omlx(), .model = "w-omlx", .seed = "w-omlx", .speeds = ultrafast } } },
    };
    for (rows) |row| {
        var models: model_preferences.Preferences = .{};
        defer models.deinit(testing.allocator);
        for (row.models) |entry| try models.putCopy(testing.allocator, entry[0], entry[1]);
        if (row.own_model) |own| try models.putCopy(testing.allocator, omlx(), own);
        const in: Inputs = .{
            .run_provider = row.run_provider,
            .run_model = row.run_model,
            .saved = row.saved,
            .workspace = if (row.launch) |initialize| .{ .launch = initialize } else .{ .models = &models },
            .initialize_provider = row.initialize_provider,
            .seed_provider = row.initialize_provider,
            .builtin_default = "fx/built-in",
        };
        const chosen = choose(in);
        switch (row.expect) {
            .refused => |expected| testing.expectError(expected, chosen) catch |err| {
                std.debug.print("row {s}\n", .{row.name});
                return err;
            },
            .pair => |expected| {
                const choice = chosen catch |err| {
                    std.debug.print("row {s}: refused {t}\n", .{ row.name, err });
                    return err;
                };
                errdefer std.debug.print("row {s}: {s} {s} seed={?s} flag={?s}\n", .{ row.name, choice.provider.label(), choice.model, choice.seed_model, choice.flag_provider_model });
                try testing.expect(choice.provider.eql(expected.provider));
                try testing.expectEqualStrings(expected.model, choice.model);
                try testing.expectEqualDeep(expected.seed, choice.seed_model);
                try testing.expectEqualDeep(expected.flag, choice.flag_provider_model);
                try testing.expectEqual(expected.speeds orelse row.profile, runSpeeds(row.speed_flag.inputs(row.profile)));
            },
        }
    }
}
