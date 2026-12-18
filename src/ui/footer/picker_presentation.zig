const std = @import("std");
const auth_runtime = @import("../../core/auth/auth_runtime.zig");
const credentials = @import("../../core/auth/credentials.zig");
const login_flow = @import("../../core/auth/login_flow.zig");
const picker_state = @import("../../core/input/picker_state.zig");
const command_specs = @import("../../core/slash_commands/command_specs.zig");
const display_width = @import("../../core/shared/display_width.zig");
const testing_allocator = @import("../../core/shared/testing_allocator.zig");
const list_window = @import("../../core/shared/list_window.zig");
const text_utils = @import("../../core/shared/text_utils.zig");
const skill_runtime = @import("../../core/skills/skill_runtime.zig");
const file_index = @import("../../core/workspace/file_index.zig");
const ui_render = @import("../render.zig");
const input_presentation = @import("input_presentation.zig");
const menu_frame = @import("menu_frame.zig");
const row_text = @import("row_text.zig");
const usage_presentation = @import("usage_presentation.zig");

const Allocator = std.mem.Allocator;
pub const inline_picker_column_gap_width: usize = 4;
const team_query_prefix = "Search: ";
const compact_team_query_prefix = "Search: ";

const TeamQueryProjection = struct {
    prefix: []const u8,
    query: []const u8,

    fn cursorColumn(self: TeamQueryProjection, width: u16) u16 {
        const content_end = display_width.visibleWidth(self.prefix) +
            display_width.visibleWidth(self.query) + 1;
        return @intCast(@min(content_end, width));
    }
};

pub fn authPickerQueryCursorColumn(view: auth_runtime.PickerView, width: u16) ?u16 {
    if (view.stage != .change_team or width == 0) return null;
    return teamQueryProjection(view.team_query, width).cursorColumn(width);
}

fn teamQueryProjection(query: []const u8, width: u16) TeamQueryProjection {
    const available: usize = width;
    if (query.len == 0) return .{
        .prefix = display_width.prefixByWidth(team_query_prefix, available),
        .query = "",
    };

    const prefix = if (display_width.visibleWidth(team_query_prefix) < available)
        team_query_prefix
    else if (display_width.visibleWidth(compact_team_query_prefix) < available)
        compact_team_query_prefix
    else
        "";
    const query_width = available - display_width.visibleWidth(prefix);
    return .{
        .prefix = prefix,
        .query = display_width.suffixByWidth(query, query_width),
    };
}

pub fn authPickerRowCount(view: auth_runtime.PickerView) u16 {
    if (view.stage == .sign_in) {
        return switch (view.sign_in_source) {
            .chatgpt_subscription => 4,
            .grok_subscription, .google_subscription => if (view.sign_in_code_visible) 7 else 5,
            else => 7,
        };
    }
    if (view.stage == .api_key) return 4;
    if (view.stage == .root and view.include_skip) return 20;
    if (isSetupListStage(view.stage)) {
        const detail_count = view.selectedDetailLines().len;
        return @intCast(2 + @max(view.choiceCount(), 1) + if (detail_count > 0) 1 + detail_count else 0);
    }
    return @intCast(1 + @max(view.choiceCount(), 1));
}

fn isSetupListStage(stage: auth_runtime.PickerStage) bool {
    return switch (stage) {
        .root, .connections, .provider, .change_team, .switch_credential => true,
        .sign_in, .api_key => false,
    };
}

fn setupChoiceLabel(view: auth_runtime.PickerView, choice: auth_runtime.Choice) []const u8 {
    return switch (view.stage) {
        .root => switch (choice) {
            .action => |action| switch (action) {
                .connections => "Connections",
                .switch_provider => "Model provider",
                .change_team => "Connection",
                .switch_credential => "Credential source",
                .login, .chatgpt_login, .grok_login, .google_login, .gemini_api_key, .setup, .automatic => "",
            },
            .provider, .source, .team => "",
        },
        .connections => switch (choice) {
            .action => |action| switch (action) {
                .login => "Account",
                .chatgpt_login => "Subscription",
                .grok_login => "Subscription",
                .google_login => view.googlePlanLabel(),
                .gemini_api_key => "API key",
                .setup => "Configured credential",
                .connections, .change_team, .switch_credential, .switch_provider, .automatic => "",
            },
            .provider, .source, .team => "",
        },
        .provider, .change_team, .switch_credential => view.choiceLabel(choice),
        .sign_in, .api_key => "",
    };
}

fn setupChoiceValue(view: auth_runtime.PickerView, choice: auth_runtime.Choice) []const u8 {
    return switch (view.stage) {
        .root => switch (choice) {
            .action => |action| switch (action) {
                .connections => if (view.available_sources.count() > 0) "connected" else "not connected",
                .switch_provider => view.choiceLabel(.{ .provider = view.active_provider }),
                .change_team => changeTeamSetupValue(view),
                .switch_credential => if (view.active_source != null)
                    view.activeSourceLabel()
                else
                    "not connected",
                .login, .chatgpt_login, .grok_login, .google_login, .gemini_api_key, .setup, .automatic => "",
            },
            .provider, .source, .team => "",
        },
        .connections => switch (choice) {
            .action => |action| switch (action) {
                .login => "not configured",
                .chatgpt_login => "not configured",
                .grok_login => "not configured",
                .google_login => "not configured",
                .gemini_api_key => "not configured",
                .setup => if (view.available_sources.contains(.stored_key))
                    "stored"
                else if (view.available_sources.contains(.ai_gateway_api_key))
                    "environment"
                else
                    "not configured",
                .connections, .change_team, .switch_credential, .switch_provider, .automatic => "",
            },
            .provider, .source, .team => "",
        },
        .provider, .change_team, .switch_credential => view.choiceDescription(choice),
        .sign_in, .api_key => "",
    };
}

fn changeTeamSetupValue(view: auth_runtime.PickerView) []const u8 {
    if (view.team_list_loading) return auth_runtime.team_list_loading_label;
    if (!view.fx_login_session_available) return "sign in to manage";
    return if (view.current_team != null) "selected" else "choose a team";
}

fn detailValueColumn(width: u16) usize {
    const width_usize: usize = width;
    const minimum = display_width.visibleWidth("  Configured credential" ) + 2;
    return @min(width_usize, @max(width_usize * 2 / 3, minimum));
}

fn composeSetupChoiceRow(
    alloc: Allocator,
    view: auth_runtime.PickerView,
    choice: auth_runtime.Choice,
    width: u16,
) !std.ArrayList(u8) {
    var row: std.ArrayList(u8) = .empty;
    errdefer row.deinit(alloc);
    if (width == 0) return row;

    const selected = view.choiceIsSelected(choice);
    const enabled = view.choiceEnabled(choice);
    const style = if (selected and enabled) ui_render.selected_completion_style else ui_render.dim_style;
    try row.appendSlice(alloc, style);
    try row.appendSlice(alloc, if (selected and enabled) "› " else "  ");

    const value_col = detailValueColumn(width);
    const label_width = value_col -| 2;
    try row_text.appendSingleLineEllipsized(
        alloc,
        &row,
        setupChoiceLabel(view, choice),
        label_width,
    );
    try row.appendSlice(alloc, ui_render.reset_style);

    if (value_col < width) {
        try row_text.appendSpacesToColumn(alloc, &row, value_col);
        try row.appendSlice(alloc, style);
        try row_text.appendSingleLineEllipsized(
            alloc,
            &row,
            setupChoiceValue(view, choice),
            @as(usize, width) - value_col,
        );
        try row.appendSlice(alloc, ui_render.reset_style);
    }
    return row;
}

fn composeSetupHeaderRow(
    alloc: Allocator,
    view: auth_runtime.PickerView,
    width: u16,
) !std.ArrayList(u8) {
    var row: std.ArrayList(u8) = .empty;
    errdefer row.deinit(alloc);
    try row.appendSlice(alloc, ui_render.dim_style);
    if (view.stage == .change_team) {
        const projection = teamQueryProjection(view.team_query, width);
        try row_text.appendClipped(alloc, &row, projection.prefix, width);
        const remaining: u16 = width -| @as(u16, @intCast(display_width.visibleWidth(projection.prefix)));
        const query = try text_utils.dupeWithoutControls(alloc, projection.query);
        defer alloc.free(query);
        try row_text.appendClipped(alloc, &row, query, remaining);
    } else {
        const heading = switch (view.stage) {
            .root => "Setup",
            .connections => "Connections",
            .provider => "Model provider",
            .switch_credential => "Credential source",
            .sign_in, .api_key, .change_team => unreachable,
        };
        try row_text.appendClipped(alloc, &row, heading, width);
    }
    try row.appendSlice(alloc, ui_render.reset_style);
    return row;
}

fn composeSetupEmptyRow(
    alloc: Allocator,
    view: auth_runtime.PickerView,
    width: u16,
) !std.ArrayList(u8) {
    var row: std.ArrayList(u8) = .empty;
    errdefer row.deinit(alloc);
    try row.appendSlice(alloc, ui_render.dim_style);
    try row_text.appendClipped(alloc, &row, switch (view.stage) {
        .provider => "  No providers available",
        .change_team => "  No connections available"
        ,
        .switch_credential => "  No credentials available",
        .root, .connections, .sign_in, .api_key => "",
    }, width);
    try row.appendSlice(alloc, ui_render.reset_style);
    return row;
}

fn composeSetupPickerRow(
    alloc: Allocator,
    view: auth_runtime.PickerView,
    row_index: u16,
    row_count: u16,
    width: u16,
) !std.ArrayList(u8) {
    if (width == 0 or row_index >= row_count) return .empty;
    if (row_count == 1) {
        if (view.stage == .change_team) return composeSetupHeaderRow(alloc, view, width);
        const selected = view.selected_choice orelse return composeSetupEmptyRow(alloc, view, width);
        return composeSetupChoiceRow(alloc, view, selected, width);
    }
    if (row_index == 0) return composeSetupHeaderRow(alloc, view, width);

    const choice_start: u16 = if (row_count >= 3) 2 else 1;
    if (row_index < choice_start) return .empty;
    if (view.choiceCount() == 0) return composeSetupEmptyRow(alloc, view, width);

    const detail_lines = view.selectedDetailLines();
    const detail_reserved: u16 = if (detail_lines.len > 0 and row_count >= choice_start + 2 + detail_lines.len)
        @intCast(1 + detail_lines.len)
    else
        0;
    if (detail_reserved > 0 and row_index >= row_count - detail_reserved) {
        const detail_offset = row_index - (row_count - detail_reserved);
        if (detail_offset == 0) return .empty;
        return composeSetupDetailRow(alloc, detail_lines[detail_offset - 1], width);
    }

    const window = pickerWindow(
        view.choiceCount(),
        view.selectedIndex(),
        row_count - choice_start - detail_reserved,
    );
    const choice_index = window.start + row_index - choice_start;
    if (choice_index >= window.end) return .empty;
    const choice = view.choiceAt(choice_index) orelse return .empty;
    return composeSetupChoiceRow(alloc, view, choice, width);
}

fn composeSetupDetailRow(
    alloc: Allocator,
    detail: []const u8,
    width: u16,
) !std.ArrayList(u8) {
    var row: std.ArrayList(u8) = .empty;
    errdefer row.deinit(alloc);
    if (width <= 2) return row;
    try row.appendSlice(alloc, ui_render.dim_style);
    try row.appendSlice(alloc, "  ");
    try row_text.appendTerminalSafeSingleLine(alloc, &row, detail, @as(usize, width) - 2);
    try row.appendSlice(alloc, ui_render.reset_style);
    return row;
}

pub noinline fn composeAuthPickerRow(
    alloc: Allocator,
    view: auth_runtime.PickerView,
    row_index: u16,
    row_count: u16,
    width: u16,
) !std.ArrayList(u8) {
    if (view.stage == .sign_in) {
        const source_row_index = signInProjectedRowIndex(
            view.sign_in,
            view.sign_in_source,
            view.sign_in_code_visible,
            row_index,
            row_count,
        );
        return composeSignInPickerRow(
            alloc,
            view.sign_in,
            view.sign_in_source,
            view.sign_in_code_visible,
            view.sign_in_code_mask_count,
            source_row_index,
            width,
        );
    }
    if (view.stage == .api_key) {
        return composeApiKeyPickerRow(alloc, view, row_index, width);
    }
    if (view.stage == .root and view.include_skip) {
        return composeOnboardingPickerRow(alloc, view, row_index, row_count, width);
    }
    if (isSetupListStage(view.stage)) {
        return composeSetupPickerRow(alloc, view, row_index, row_count, width);
    }
    unreachable;
}

fn signInProjectedRowIndex(
    snapshot: login_flow.SignInSnapshot,
    source: credentials.Source,
    manual_code_visible: bool,
    row_index: u16,
    row_count: u16,
) u16 {
    const codex_priority = [_]u16{ 2, 0, 3, 1 };
    if (source == .chatgpt_subscription) {
        return prioritizedRowIndex(4, &codex_priority, row_index, row_count);
    }
    const browser_priority = [_]u16{ 2, 3, 0, 4, 1 };
    if ((source == .grok_subscription or source == .google_subscription) and !manual_code_visible) {
        return prioritizedRowIndex(5, &browser_priority, row_index, row_count);
    }

    const manual_code_priority = [_]u16{ 5, 4, 2, 0, 6, 3, 1 };
    const device_code_priority = [_]u16{ 2, 3, 6, 0, 5, 1, 4 };
    const priority = if (snapshot.accepts_manual_code)
        &manual_code_priority
    else
        &device_code_priority;
    return prioritizedRowIndex(7, priority, row_index, row_count);
}

fn prioritizedRowIndex(
    source_row_count: u16,
    priority: []const u16,
    row_index: u16,
    row_count: u16,
) u16 {
    if (row_count >= source_row_count) return row_index;
    var projected_index: u16 = 0;
    for (0..source_row_count) |source_row| {
        for (priority[0..@min(row_count, priority.len)]) |included_row| {
            if (source_row != included_row) continue;
            if (projected_index == row_index) return @intCast(source_row);
            projected_index += 1;
            break;
        }
    }
    return source_row_count -| 1;
}

const onboarding_note = "   ⚠︎ Note: fx is experimental and defaults to auto mode.";
const onboarding_note_link = onboarding_note ++ " \x1b]8;id=fx-onboarding;https://fx.sh/docs/stability\x1b\\\x1b[4mLearn more\x1b[24m\x1b]8;;\x1b\\";

fn onboardingProjectedRowIndex(view: auth_runtime.PickerView, row_index: u16, row_count: u16) u16 {
    if (row_count >= 20) return row_index;

    const selected_row: u16 = 8 + @as(u16, @intCast(view.selectedIndex()));
    const priority = [_]u16{ selected_row, 13, 9, 10, 11, 12, 8, 17, 7, 14, 5, 0, 2, 3, 6, 15, 16, 1, 4, 18, 19 };

    var projected_index: u16 = 0;
    for (0..20) |source_row| {
        for (priority[0..@min(row_count, priority.len)]) |included_row| {
            if (source_row != included_row) continue;
            if (projected_index == row_index) return @intCast(source_row);
            projected_index += 1;
            break;
        }
    }
    return 19;
}

fn composeOnboardingPickerRow(
    alloc: Allocator,
    view: auth_runtime.PickerView,
    row_index: u16,
    row_count: u16,
    width: u16,
) !std.ArrayList(u8) {
    var row: std.ArrayList(u8) = .empty;
    errdefer row.deinit(alloc);
    if (width == 0) return row;

    const source_row_index = onboardingProjectedRowIndex(view, row_index, row_count);
    const maybe_choice_index: ?usize = switch (source_row_index) {
        8 => 0,
        9 => 1,
        10 => 2,
        11 => 3,
        12 => 4,
        13 => 5,
        else => null,
    };
    if (maybe_choice_index) |choice_index| {
        const choice = view.choiceAt(choice_index) orelse return row;
        const selected = view.choiceIsSelected(choice);
        try row.appendSlice(alloc, if (selected) ui_render.selected_completion_style else ui_render.dim_style);
        var label_buf: [96]u8 = undefined;
        const label = std.mem.print(
            &label_buf,
            "{s}{s}",
            .{ if (selected) "   › " else "     ", view.choiceLabel(choice) },
        ) catch view.choiceLabel(choice);
        try row_text.appendClipped(alloc, &row, label, width);
        try row.appendSlice(alloc, ui_render.reset_style);
        return row;
    }

    try row.appendSlice(alloc, ui_render.hint_style);
    const label = switch (source_row_index) {
        0 => "   Welcome to fx",
        1 => "",
        2 => "   fx can access AI models with an account, subscription, or API key.",
        3 => "   Choose a sign-in option below, or add your own API key.",
        4 => "",
        5 => "   You can change this anytime with /provider.",
        6 => "",
        7 => "   Get started",
        14 => if (display_width.visibleWidthIgnoringAnsi(onboarding_note_link) <= width) onboarding_note_link else onboarding_note,
        15, 16 => "",
        17 => "   esc to set up later · explore all commands with /help",
        18, 19 => "",
        else => "",
    };
    try row_text.appendClipped(alloc, &row, label, width);
    try row.appendSlice(alloc, ui_render.reset_style);
    return row;
}

fn composeSignInPickerRow(
    _: Allocator,
    _: login_flow.SignInSnapshot,
    _: credentials.Source,
    _: bool,
    _: usize,
    _: u16,
    _: u16,
) !std.ArrayList(u8) {
    return .empty;
}

fn composeApiKeyPickerRow(
    _: Allocator,
    _: auth_runtime.PickerView,
    _: u16,
    _: u16,
) !std.ArrayList(u8) {
    return .empty;
}

pub fn activeListPickerReservedRows(terminal_rows: u16, input_extra: u16, banner_rows: u16) u16 {
    const fixed_rows: u16 = 5 +| input_extra +| banner_rows;
    const available_rows = terminal_rows -| fixed_rows;
    if (available_rows == 0) return 1;
    return @min(input_presentation.max_model_picker_rows, available_rows);
}

/// The @ file picker grows past the list picker's six rows when the terminal
/// has room, because the file a user wants is often just below row 6.
const max_file_picker_rows: u16 = 10;

/// The @ file picker keeps the list picker's height, and grows up to
/// `max_file_picker_rows` while at least five transcript rows stay visible
/// above it.
pub fn filePickerReservedRows(terminal_rows: u16, input_extra: u16, banner_rows: u16) u16 {
    const fixed_rows: u16 = 5 +| input_extra +| banner_rows;
    const minimum_transcript_rows: u16 = 5;
    const grown = @min(max_file_picker_rows, (terminal_rows -| fixed_rows) -| minimum_transcript_rows);
    return @max(activeListPickerReservedRows(terminal_rows, input_extra, banner_rows), grown);
}

/// File rows in a file picker of `picker_rows` rows; a status line, when
/// shown, takes the first row.
pub fn filePickerItemRows(picker_rows: u16, has_status: bool) u16 {
    return picker_rows -| @intFromBool(has_status and picker_rows > 1);
}

pub fn authPickerReservedRows(view: auth_runtime.PickerView, terminal_rows: u16, input_extra: u16, banner_rows: u16) u16 {
    if (view.stage == .sign_in or (view.stage == .root and view.include_skip)) {
        const available_rows = terminal_rows -| (5 +| input_extra +| banner_rows);
        return @min(authPickerRowCount(view), @max(available_rows, 1));
    }
    const list_budget = activeListPickerReservedRows(terminal_rows, input_extra, banner_rows);
    const detail_len = view.selectedDetailLines().len;
    if (detail_len > 0) {
        const available_rows = terminal_rows -| (5 +| input_extra +| banner_rows);
        const desired_budget = list_budget +| @as(u16, @intCast(1 + detail_len));
        return @min(authPickerRowCount(view), @max(@min(desired_budget, available_rows), 1));
    }
    return @min(authPickerRowCount(view), list_budget);
}

pub const PickerWindow = list_window.Window;

pub fn pickerWindow(count: usize, selected: usize, max_rows: u16) PickerWindow {
    return list_window.centered(count, selected, max_rows);
}

pub fn edgeScrollPickerWindow(count: usize, selected: usize, max_rows: u16) PickerWindow {
    return list_window.edgeFromSelection(count, selected, max_rows);
}

pub fn edgeScrollPickerWindowFromStart(count: usize, start: usize, max_rows: u16) PickerWindow {
    return list_window.edgeFromStart(count, start, max_rows);
}

pub fn updateEdgeScrollPickerWindowStart(current_start: usize, count: usize, selected: usize, max_rows: u16) usize {
    return list_window.updateEdgeStart(current_start, count, selected, max_rows);
}

pub const SlashMenuLayout = struct {
    row_count: u16,
    /// Rows under the header, including the `↓ N more` row.
    list_rows: u16,
    /// Rows that show items.
    selectable_rows: u16,
    show_header: bool,
    selected: usize,
    command_count: usize,
    result_count: usize,
    window: PickerWindow,
};

pub fn slashMenuLayout(
    registry: command_specs.SlashRegistry,
    prefix: []const u8,
    skills: []const skill_runtime.Skill,
    selection_index: usize,
    current_window_start: usize,
    terminal_rows: u16,
    input_extra: u16,
    banner_rows: u16,
) ?SlashMenuLayout {
    if (command_specs.argCompletionAnchor(prefix) != 0) return null;
    const command_count = command_specs.slashCompletionCount(registry, prefix);
    const result_count = mixedSlashCompletionCount(registry, prefix, skills);
    return slashMenuLayoutForCounts(
        command_count,
        result_count,
        selection_index,
        current_window_start,
        terminal_rows,
        input_extra,
        banner_rows,
    );
}

pub fn preparedSlashMenuLayout(
    prepared: *const PreparedSlashMenu,
    selection_index: usize,
    current_window_start: usize,
    terminal_rows: u16,
    input_extra: u16,
    banner_rows: u16,
) ?SlashMenuLayout {
    if (command_specs.argCompletionAnchor(prepared.prefix) != 0) return null;
    return slashMenuLayoutForCounts(
        prepared.commandCount(),
        prepared.resultCount(),
        selection_index,
        current_window_start,
        terminal_rows,
        input_extra,
        banner_rows,
    );
}

/// Rows that show slash completions, as the footer draws them: the menu
/// frame for commands and skills, or the plain list for argument
/// completions. Each gives a row to `↓ N more` when its list overflows.
pub fn slashCompletionVisibleRows(prefix: []const u8, result_count: usize, terminal_rows: u16, input_extra: u16, banner_rows: u16) u16 {
    if (command_specs.argCompletionAnchor(prefix) != 0) {
        return list_window.visibleRowsWithMore(result_count, activeListPickerReservedRows(terminal_rows, input_extra, banner_rows));
    }
    const layout = slashMenuLayoutForCounts(result_count, result_count, 0, 0, terminal_rows, input_extra, banner_rows) orelse return 0;
    return layout.selectable_rows;
}

fn slashMenuLayoutForCounts(
    command_count: usize,
    result_count: usize,
    selection_index: usize,
    current_window_start: usize,
    terminal_rows: u16,
    input_extra: u16,
    banner_rows: u16,
) ?SlashMenuLayout {
    if (result_count == 0) return null;

    const row_budget = inlinePickerRowBudget(terminal_rows, input_extra, banner_rows);
    const list_cap = if (row_budget > 2) row_budget - 2 else row_budget;
    const selected = selection_index % result_count;
    const frame = menu_frame.listLayout(result_count, selected, current_window_start, list_cap, row_budget);

    return .{
        .row_count = frame.row_count,
        .list_rows = frame.list_rows,
        .selectable_rows = frame.visible_items,
        .show_header = frame.show_header,
        .selected = selected,
        .command_count = command_count,
        .result_count = result_count,
        .window = .{ .start = frame.window_start, .end = frame.window_start + frame.visible_items },
    };
}

pub fn inlinePickerRowBudget(terminal_rows: u16, input_extra: u16, banner_rows: u16) u16 {
    return inlinePickerRowBudgetCapped(
        terminal_rows,
        input_extra,
        banner_rows,
        input_presentation.max_model_picker_rows + 2,
    );
}

pub fn inlinePickerRowBudgetCapped(
    terminal_rows: u16,
    input_extra: u16,
    banner_rows: u16,
    max_picker_rows: u16,
) u16 {
    const fixed_rows: u16 = 5 +| input_extra +| banner_rows;
    const minimum_transcript_rows: u16 = 5;
    const available_picker_rows = (terminal_rows -| fixed_rows) -| minimum_transcript_rows;
    return @min(max_picker_rows, @max(available_picker_rows, 1));
}

pub noinline fn composePickerOptionRow(
    alloc: Allocator,
    kind: input_presentation.PickerKind,
    start_col: u16,
    item: []const u8,
    selected: bool,
    width: u16,
) !std.ArrayList(u8) {
    return composePickerOptionRowAnnotated(alloc, kind, start_col, item, "", 0, selected, width);
}

const picker_annotation_separator = " · ";

/// The widest visible label among the rows that have an annotation. The caller
/// passes it to every annotated row, so their separators share one column.
pub fn annotatedLabelColumnWidth(items: []const []const u8, annotations: []const []const u8) usize {
    var widest: usize = 0;
    for (items, 0..) |item, i| {
        if (i >= annotations.len or annotations[i].len == 0) continue;
        widest = @max(widest, row_text.terminalSafeSingleLineWidth(item));
    }
    return widest;
}

/// `label_column_width` pads the label before the separator. When the padded
/// label and annotation do not fit, the annotation is dropped and the label clips.
pub noinline fn composePickerOptionRowAnnotated(
    alloc: Allocator,
    kind: input_presentation.PickerKind,
    start_col: u16,
    item: []const u8,
    annotation: []const u8,
    label_column_width: usize,
    selected: bool,
    width: u16,
) !std.ArrayList(u8) {
    var row: std.ArrayList(u8) = .empty;
    errdefer row.deinit(alloc);
    const width_usize: usize = width;
    if (width_usize == 0 or start_col == 0 or start_col > width) return row;

    if (start_col > 1) try row_text.appendAbsoluteColumn(alloc, &row, start_col);
    // Model, provider, model-catalog, and effort pickers signal selection by
    // brightness alone, like the question panel; other pickers keep the filled row.
    // Exhaustive over PickerKind; `.usage` draws through composeAndPushUsageMenuRows.
    const selected_style = switch (kind) {
        .model_stage, .copy_stage, .provider_stage, .models, .effort, .usage => ui_render.selected_completion_style,
        .file, .slash, .skills, .help, .settings, .sessions, .fork, .agents, .mcp, .monitors, .auth => ui_render.approval_button_inactive_style,
    };
    const base_style = if (selected) selected_style else ui_render.dim_style;
    const available = width_usize - @as(usize, start_col - 1);
    // An item can be outside text, such as a catalog's model id, so it is
    // measured and drawn with its escapes shown as text (R4.6).
    const item_width = row_text.terminalSafeSingleLineWidth(item);
    const annotation_width = if (annotation.len == 0)
        0
    else
        display_width.visibleWidth(picker_annotation_separator) + display_width.visibleWidth(annotation);
    const padded_label_width = @max(item_width, label_column_width);
    const show_annotation = annotation_width > 0 and
        available >= padded_label_width + annotation_width;
    const label_clip_width = if (show_annotation) item_width else available;

    try row.appendSlice(alloc, base_style);
    try row_text.appendTerminalSafeClipped(alloc, &row, item, @intCast(label_clip_width));
    if (show_annotation) {
        try row.appendNTimes(alloc, ' ', padded_label_width - item_width);
        try row.appendSlice(alloc, ui_render.reset_style);
        try row.appendSlice(alloc, ui_render.dim_style);
        try row.appendSlice(alloc, picker_annotation_separator);
        try row.appendSlice(alloc, annotation);
    }
    try row.appendSlice(alloc, ui_render.reset_style);
    return row;
}

pub noinline fn composePickerDetailRow(
    alloc: Allocator,
    start_col: u16,
    detail: []const u8,
    width: u16,
) !std.ArrayList(u8) {
    var row: std.ArrayList(u8) = .empty;
    errdefer row.deinit(alloc);
    const width_usize: usize = width;
    if (width_usize == 0 or start_col == 0 or start_col > width) return row;

    if (start_col > 1) try row_text.appendAbsoluteColumn(alloc, &row, start_col);
    try row.appendSlice(alloc, ui_render.dim_style);
    try row_text.appendTerminalSafeSingleLine(alloc, &row, detail, width_usize - @as(usize, start_col - 1));
    try row.appendSlice(alloc, ui_render.reset_style);
    return row;
}

fn filePickerLabelWidth(item: file_index.SearchResult) usize {
    return display_width.visibleWidth(item.path) +| @intFromBool(item.kind == .directory);
}

pub fn filePickerStartColumn(anchor: u16, items: []const file_index.SearchResult, status: ?[]const u8, width: u16) u16 {
    var widest: usize = if (status) |text| row_text.terminalSafeSingleLineWidth(text) else 0;
    for (items) |item| widest = @max(widest, filePickerLabelWidth(item));
    if (widest >= width) return 1;
    return @intCast(@min(anchor, width - widest + 1));
}

pub fn filePickerStatusLabel(loading: bool, failed: bool) []const u8 {
    return if (loading)
        "indexing files..."
    else if (failed)
        "unable to index files"
    else
        "no matching files";
}

pub fn composeFilePickerOptionRow(
    alloc: Allocator,
    start_col: u16,
    item: file_index.SearchResult,
    selected: bool,
    width: u16,
) !std.ArrayList(u8) {
    var row: std.ArrayList(u8) = .empty;
    errdefer row.deinit(alloc);
    const width_usize: usize = width;
    if (width_usize == 0 or start_col == 0 or start_col > width) return row;

    if (start_col > 1) try row_text.appendAbsoluteColumn(alloc, &row, start_col);
    const base_style = if (selected) ui_render.approval_button_inactive_style else ui_render.dim_style;
    try row.appendSlice(alloc, base_style);
    try appendFilePickerLabel(
        alloc,
        &row,
        item,
        @intCast(width_usize - @as(usize, start_col - 1)),
        base_style,
    );
    try row.appendSlice(alloc, ui_render.reset_style);
    return row;
}

pub fn composePickerStatusRow(
    alloc: Allocator,
    kind: input_presentation.PickerKind,
    model_stage: picker_state.ModelPickerStage,
    loading: bool,
    failed: bool,
    start_col: u16,
    width: u16,
) !std.ArrayList(u8) {
    return composePickerStatusRowWithProvider(alloc, kind, model_stage, .provider, loading, failed, start_col, width);
}

pub fn composePickerStatusRowWithProvider(
    alloc: Allocator,
    kind: input_presentation.PickerKind,
    model_stage: picker_state.ModelPickerStage,
    provider_stage: picker_state.ProviderPickerStage,
    loading: bool,
    failed: bool,
    start_col: u16,
    width: u16,
) !std.ArrayList(u8) {
    var row: std.ArrayList(u8) = .empty;
    errdefer row.deinit(alloc);
    const width_usize: usize = width;
    if (width_usize == 0 or start_col == 0 or start_col > width) return row;

    if (start_col > 1) try row_text.appendAbsoluteColumn(alloc, &row, start_col);
    try row.appendSlice(alloc, ui_render.dim_style);

    const label = switch (kind) {
        .model_stage => switch (model_stage) {
            .model => if (loading)
                "loading models..."
            else if (failed)
                "unable to load models"
            else
                "no matching models",
            .effort => "no matching effort",
            .fast => "no matching mode",
        },
        .copy_stage => if (failed) "copy targets changed or unavailable; edit to refresh" else "no matching copy targets",
        .provider_stage => switch (provider_stage) {
            .provider => "no matching providers",
            .method => "no matching sign-in methods",
            .team => if (loading) auth_runtime.team_list_loading_label else if (failed) "unable to load teams" else "no matching teams",
            .key_source => "no matching key sources",
            .api_key => "",
        },
        .models => "no models available",
        .effort => "no reasoning effort levels",
        .file => filePickerStatusLabel(loading, failed),
        .slash => unreachable,
        .skills => "no matching skills",
        .help => "no matching commands",
        .settings => "no matching settings",
        .sessions => "no matching sessions",
        .fork => "nothing to fork yet",
        .agents => "no fx instances open",
        .mcp => "no MCP items available",
        .monitors => "No monitors are running.",
        .usage => usage_presentation.no_matching_models_text,
        .auth => "authentication actions unavailable",
    };

    try row_text.appendClipped(alloc, &row, label, @intCast(width_usize - @as(usize, start_col - 1)));
    try row.appendSlice(alloc, ui_render.reset_style);
    return row;
}

fn appendFilePickerLabel(
    alloc: Allocator,
    row: *std.ArrayList(u8),
    item: file_index.SearchResult,
    width: u16,
    base_style: []const u8,
) !void {
    const path = item.path;
    const width_usize: usize = width;
    const slash_width: usize = @intFromBool(item.kind == .directory);
    if (filePickerLabelWidth(item) <= width_usize) {
        try appendStyledPathRange(alloc, row, item, 0, path.len, base_style);
        if (item.kind == .directory) try row.append(alloc, '/');
        return;
    }

    const basename = std.Io.Dir.path.basename(path);
    const basename_start = @intFromPtr(basename.ptr) - @intFromPtr(path.ptr);
    const dirname = std.Io.Dir.path.dirname(path) orelse {
        try appendBasenameProjection(alloc, row, item, basename_start, width_usize, base_style);
        return;
    };
    const separator = "/";
    const separator_width = display_width.visibleWidth(separator);
    const minimum_segmented_width = 8;
    if (width_usize < minimum_segmented_width) {
        try appendBasenameProjection(alloc, row, item, basename_start, width_usize, base_style);
        return;
    }

    const directory_budget = @min(display_width.visibleWidth(dirname), @min(@max(width_usize / 3, 3), 12));
    const basename_budget = width_usize - directory_budget - separator_width - slash_width;

    try appendStyledEllipsizedRange(alloc, row, item, 0, dirname.len, directory_budget, .middle, base_style);
    try appendStyledPathRange(alloc, row, item, dirname.len, basename_start, base_style);
    try appendStyledEllipsizedRange(alloc, row, item, basename_start, path.len, basename_budget, .prefix_biased, base_style);
    if (item.kind == .directory) try row.append(alloc, '/');
}

const FileEllipsisPlacement = enum { middle, prefix_biased };

fn appendBasenameProjection(
    alloc: Allocator,
    row: *std.ArrayList(u8),
    item: file_index.SearchResult,
    basename_start: usize,
    width: usize,
    base_style: []const u8,
) !void {
    if (item.kind == .directory) {
        if (width == 0) return;
        if (width > 1) {
            try appendStyledEllipsizedRange(alloc, row, item, basename_start, item.path.len, width - 1, .prefix_biased, base_style);
        }
        try row.append(alloc, '/');
        return;
    }
    try appendStyledEllipsizedRange(alloc, row, item, basename_start, item.path.len, width, .prefix_biased, base_style);
}

fn appendStyledEllipsizedRange(
    alloc: Allocator,
    row: *std.ArrayList(u8),
    item: file_index.SearchResult,
    source_start: usize,
    source_end: usize,
    width: usize,
    placement: FileEllipsisPlacement,
    base_style: []const u8,
) !void {
    if (width == 0 or source_start >= source_end) return;
    const source = item.path[source_start..source_end];
    if (display_width.visibleWidth(source) <= width) {
        try appendStyledPathRange(alloc, row, item, source_start, source_end, base_style);
        return;
    }
    if (width == 1) {
        try row.appendSlice(alloc, "…");
        return;
    }

    const content_width = width - 1;
    const prefix_width, const suffix_width = switch (placement) {
        .middle => .{ (content_width + 1) / 2, content_width / 2 },
        .prefix_biased => .{ content_width - content_width / 4, content_width / 4 },
    };
    const prefix = display_width.prefixByWidth(source, prefix_width);
    const suffix = display_width.suffixByWidth(source, suffix_width);
    try appendStyledPathRange(alloc, row, item, source_start, source_start + prefix.len, base_style);
    try row.appendSlice(alloc, "…");
    try appendStyledPathRange(alloc, row, item, source_end - suffix.len, source_end, base_style);
}

fn appendStyledPathRange(
    alloc: Allocator,
    row: *std.ArrayList(u8),
    item: file_index.SearchResult,
    source_start: usize,
    source_end: usize,
    base_style: []const u8,
) !void {
    var cursor = source_start;
    for (item.matched_spans) |span| {
        const match_start: usize = span.byte_start;
        const match_end: usize = span.byte_end;
        if (match_end <= source_start) continue;
        if (match_start >= source_end) break;

        const visible_start = @max(match_start, source_start);
        const visible_end = @min(match_end, source_end);
        if (cursor < visible_start) try row.appendSlice(alloc, item.path[cursor..visible_start]);
        try row.appendSlice(alloc, ui_render.bold_style);
        try row.appendSlice(alloc, item.path[visible_start..visible_end]);
        try row.appendSlice(alloc, ui_render.reset_style);
        try row.appendSlice(alloc, base_style);
        cursor = visible_end;
    }
    if (cursor < source_end) try row.appendSlice(alloc, item.path[cursor..source_end]);
}

pub fn slashCompletionCommandColumnWidth(
    registry: command_specs.SlashRegistry,
    prefix: []const u8,
    window: PickerWindow,
) usize {
    var width: usize = 0;
    var match_idx = window.start;
    while (match_idx < window.end) : (match_idx += 1) {
        const label = command_specs.nthSlashCompletionLabel(registry, prefix, match_idx) orelse continue;
        width = @max(width, display_width.visibleWidth(label));
    }
    return width + 2;
}

const MixedSlashCompletionEntry = union(enum) {
    command: usize,
    skill: skill_runtime.Skill,
};

const PreparedSlashMenuEntry = union(enum) {
    command: usize,
    skill: *const skill_runtime.Skill,
};

pub const PreparedSlashMenu = struct {
    registry: command_specs.SlashRegistry = .{},
    prefix: []const u8 = "",
    command_count: usize = 0,
    skill_matches: std.ArrayList(*const skill_runtime.Skill) = .empty,

    pub fn deinit(self: *PreparedSlashMenu, alloc: Allocator) void {
        self.skill_matches.deinit(alloc);
        self.* = .{};
    }

    pub fn commandCount(self: *const PreparedSlashMenu) usize {
        return self.command_count;
    }

    pub fn resultCount(self: *const PreparedSlashMenu) usize {
        return self.command_count + self.skill_matches.items.len;
    }

    fn entryAt(self: *const PreparedSlashMenu, index: usize) ?PreparedSlashMenuEntry {
        if (index < self.command_count) return .{ .command = index };
        const skill_index = index - self.command_count;
        if (skill_index >= self.skill_matches.items.len) return null;
        return .{ .skill = self.skill_matches.items[skill_index] };
    }
};

pub fn prepareSlashMenu(
    alloc: Allocator,
    registry: command_specs.SlashRegistry,
    prefix: []const u8,
    skills: []const skill_runtime.Skill,
) !PreparedSlashMenu {
    var prepared = PreparedSlashMenu{
        .registry = registry,
        .prefix = prefix,
        .command_count = command_specs.slashCompletionCount(registry, prefix),
    };
    errdefer prepared.deinit(alloc);

    if (!slashMenuListsSkills(registry, prefix) or skills.len == 0) return prepared;

    try prepared.skill_matches.resize(alloc, skills.len);
    const written = skill_runtime.fillSkillMenuRangeAtQuery(
        skills,
        .all,
        prefix[1..],
        0,
        prepared.skill_matches.items,
    );
    prepared.skill_matches.shrinkRetainingCapacity(written);
    return prepared;
}

pub fn mixedSlashCompletionCount(registry: command_specs.SlashRegistry, prefix: []const u8, skills: []const skill_runtime.Skill) usize {
    const command_count = command_specs.slashCompletionCount(registry, prefix);
    if (!slashMenuListsSkills(registry, prefix)) return command_count;
    return command_count + skill_runtime.skillMenuFilterQueryCount(skills, .all, prefix[1..]);
}

/// Skills join the slash menu only while the text can still name one: not
/// under a command's own argument completion, and not once a known command
/// and whitespace are typed, since the rest is that command's argument.
fn slashMenuListsSkills(registry: command_specs.SlashRegistry, prefix: []const u8) bool {
    if (prefix.len == 0 or prefix[0] != '/') return false;
    if (command_specs.argCompletionAnchor(prefix) != 0) return false;
    const command_end = std.mem.findAny(u8, prefix, " \t\r\n") orelse return true;
    return registry.lookup(prefix[0..command_end]) == null;
}

pub fn mixedSlashCompletionIsSkill(registry: command_specs.SlashRegistry, prefix: []const u8, skills: []const skill_runtime.Skill, n: usize) bool {
    return switch (mixedSlashCompletionEntry(registry, prefix, skills, n) orelse return false) {
        .command => false,
        .skill => true,
    };
}

pub fn nthMixedSlashCompletionSkill(registry: command_specs.SlashRegistry, prefix: []const u8, skills: []const skill_runtime.Skill, n: usize) ?skill_runtime.Skill {
    return switch (mixedSlashCompletionEntry(registry, prefix, skills, n) orelse return null) {
        .command => null,
        .skill => |skill| skill,
    };
}

pub fn nthMixedSlashCompletionText(registry: command_specs.SlashRegistry, prefix: []const u8, skills: []const skill_runtime.Skill, n: usize) ?[]const u8 {
    return switch (mixedSlashCompletionEntry(registry, prefix, skills, n) orelse return null) {
        .command => |match_idx| command_specs.nthSlashCompletion(registry, prefix, match_idx),
        .skill => |skill| skill.name,
    };
}

pub fn mixedSlashCompletionCommandColumnWidth(
    registry: command_specs.SlashRegistry,
    prefix: []const u8,
    skills: []const skill_runtime.Skill,
    window: PickerWindow,
) usize {
    var width: usize = 0;
    var match_idx = window.start;
    while (match_idx < window.end) : (match_idx += 1) {
        const label = mixedSlashCompletionLabel(registry, prefix, skills, match_idx) orelse continue;
        width = @max(width, display_width.visibleWidth(label));
    }
    return width + 2;
}

fn mixedSlashCompletionEntry(registry: command_specs.SlashRegistry, prefix: []const u8, skills: []const skill_runtime.Skill, n: usize) ?MixedSlashCompletionEntry {
    const command_count = command_specs.slashCompletionCount(registry, prefix);
    if (n < command_count) return .{ .command = n };
    if (!slashMenuListsSkills(registry, prefix)) return null;
    const skill = skill_runtime.skillMenuSkillAtQuery(skills, .all, prefix[1..], n - command_count) orelse return null;
    return .{ .skill = skill };
}

fn mixedSlashCompletionLabel(registry: command_specs.SlashRegistry, prefix: []const u8, skills: []const skill_runtime.Skill, n: usize) ?[]const u8 {
    return switch (mixedSlashCompletionEntry(registry, prefix, skills, n) orelse return null) {
        .command => |match_idx| command_specs.nthSlashCompletionLabel(registry, prefix, match_idx),
        .skill => |skill| skill.name,
    };
}

/// Column `column` of a command's row: 0 its name, 1 its description, and
/// 2 its category when categories are on.
fn slashCommandCell(registry: command_specs.SlashRegistry, prefix: []const u8, command_idx: usize, column: usize, include_metadata: bool) []const u8 {
    return switch (column) {
        0 => command_specs.nthSlashCompletionLabel(registry, prefix, command_idx) orelse "",
        1 => command_specs.nthSlashCompletionDescription(registry, prefix, command_idx) orelse "",
        else => if (!include_metadata)
            ""
        else if (command_specs.nthSlashCompletionCategory(registry, prefix, command_idx)) |category|
            category.label()
        else
            "",
    };
}

/// Column `column` of a skill's row: 0 its name, 1 its description, and 2
/// its source when categories are on.
fn slashSkillCell(skill: skill_runtime.Skill, column: usize, include_metadata: bool) []const u8 {
    return switch (column) {
        0 => skill.name,
        1 => skill.description,
        else => if (include_metadata) skill_runtime.skillShortLabel(skill) else "",
    };
}

/// The slash menu's cells for the shared menu frame: the command or skill,
/// its description, and, when categories are on, its category or source.
pub const SlashMenuFrame = struct {
    prepared: ?*const PreparedSlashMenu = null,
    registry: command_specs.SlashRegistry = .{},
    prefix: []const u8 = "",
    skills: []const skill_runtime.Skill = &.{},
    include_metadata: bool,

    /// The frame asks for every cell of every item on each paint, so a cell
    /// looks up only its own column's text.
    fn cell(ctx: *const anyopaque, item: usize, column: usize, _: []u8) []const u8 {
        const self: *const SlashMenuFrame = @ptrCast(@alignCast(ctx));
        if (self.prepared) |prepared| {
            return switch (prepared.entryAt(item) orelse return "") {
                .command => |command_idx| slashCommandCell(prepared.registry, prepared.prefix, command_idx, column, self.include_metadata),
                .skill => |skill| slashSkillCell(skill.*, column, self.include_metadata),
            };
        }
        return switch (mixedSlashCompletionEntry(self.registry, self.prefix, self.skills, item) orelse return "") {
            .command => |command_idx| slashCommandCell(self.registry, self.prefix, command_idx, column, self.include_metadata),
            .skill => |skill| slashSkillCell(skill, column, self.include_metadata),
        };
    }

    pub fn spec(self: *const SlashMenuFrame, layout: SlashMenuLayout) menu_frame.Spec {
        return .{
            .title = if (layout.command_count == layout.result_count) "commands" else "results",
            .ctx = self,
            .item_count = layout.result_count,
            .column_count = if (self.include_metadata) 3 else 2,
            .cell = cell,
            .flex_column = 1,
            .selected = layout.selected,
            .window_start = layout.window.start,
            .list_cap = layout.list_rows,
        };
    }
};

pub fn composeSlashCompletionOptionRow(
    alloc: Allocator,
    registry: command_specs.SlashRegistry,
    prefix: []const u8,
    match_idx: usize,
    selected: bool,
    start_col: u16,
    command_width: usize,
    width: u16,
) !std.ArrayList(u8) {
    var row: std.ArrayList(u8) = .empty;
    errdefer row.deinit(alloc);
    const width_usize: usize = width;
    if (width_usize == 0) return row;

    const label = command_specs.nthSlashCompletionLabel(registry, prefix, match_idx) orelse return row;
    const description = command_specs.nthSlashCompletionDescription(registry, prefix, match_idx) orelse "";
    const label_col: u16 = if (start_col > 1) start_col else 3;
    if (label_col > 1) try row_text.appendAbsoluteColumn(alloc, &row, label_col);

    const before_label_width: usize = label_col - 1;
    if (before_label_width >= width_usize) return row;
    const remaining: u16 = @intCast(width_usize - before_label_width);

    try row.appendSlice(alloc, if (selected) ui_render.selected_completion_style else ui_render.dim_style);
    try row_text.appendClipped(alloc, &row, label, remaining);
    try row.appendSlice(alloc, ui_render.reset_style);

    var visible = display_width.visibleWidth(label);
    while (visible < command_width and before_label_width + visible < width_usize) : (visible += 1) {
        try row.append(alloc, ' ');
    }

    if (description.len > 0 and before_label_width + visible < width_usize) {
        const select_description = selected and command_specs.nthSlashCompletionSelectsDescription(registry, prefix, match_idx);
        try row.appendSlice(alloc, if (select_description) ui_render.selected_completion_style else ui_render.dim_style);
        const desc_remaining: u16 = @intCast(width_usize - before_label_width - visible);
        try row_text.appendClipped(alloc, &row, description, desc_remaining);
        try row.appendSlice(alloc, ui_render.reset_style);
    }

    return row;
}

/// The plain list's last row when items follow the window: how many, in
/// the column the items start in.
pub fn composeListMoreRow(alloc: Allocator, start_col: u16, hidden_below: usize, width: u16) !std.ArrayList(u8) {
    var row: std.ArrayList(u8) = .empty;
    errdefer row.deinit(alloc);
    if (width == 0 or hidden_below == 0) return row;
    const label_col: u16 = if (start_col > 1) start_col else 3;
    const before_label_width: usize = label_col - 1;
    if (before_label_width >= width) return row;
    try row_text.appendAbsoluteColumn(alloc, &row, label_col);
    var buf: [48]u8 = undefined;
    const more = std.mem.print(&buf, "↓ {d} more", .{hidden_below}) catch "↓ more";
    try row.appendSlice(alloc, ui_render.dim_style);
    try row_text.appendClipped(alloc, &row, more, @intCast(@as(usize, width) - before_label_width));
    try row.appendSlice(alloc, ui_render.reset_style);
    return row;
}

pub fn composeMixedSlashCompletionOptionRow(
    alloc: Allocator,
    registry: command_specs.SlashRegistry,
    prefix: []const u8,
    skills: []const skill_runtime.Skill,
    match_idx: usize,
    selected: bool,
    start_col: u16,
    command_width: usize,
    width: u16,
) !std.ArrayList(u8) {
    return switch (mixedSlashCompletionEntry(registry, prefix, skills, match_idx) orelse return .empty) {
        .command => |command_idx| composeSlashCompletionOptionRow(alloc, registry, prefix, command_idx, selected, start_col, command_width, width),
        .skill => |skill| composeSkillCompletionOptionRow(alloc, skill, selected, start_col, command_width, width),
    };
}

fn composeSkillCompletionOptionRow(
    alloc: Allocator,
    skill: skill_runtime.Skill,
    selected: bool,
    start_col: u16,
    command_width: usize,
    width: u16,
) !std.ArrayList(u8) {
    var row: std.ArrayList(u8) = .empty;
    errdefer row.deinit(alloc);
    const width_usize: usize = width;
    if (width_usize == 0) return row;

    const label_col: u16 = if (start_col > 1) start_col else 3;
    if (label_col > 1) try row_text.appendAbsoluteColumn(alloc, &row, label_col);

    const before_label_width: usize = label_col - 1;
    if (before_label_width >= width_usize) return row;
    const remaining: u16 = @intCast(width_usize - before_label_width);

    try row.appendSlice(alloc, if (selected) ui_render.selected_completion_style else ui_render.dim_style);
    try row_text.appendClipped(alloc, &row, skill.name, remaining);
    try row.appendSlice(alloc, ui_render.reset_style);

    var visible = display_width.visibleWidth(skill.name);
    while (visible < command_width and before_label_width + visible < width_usize) : (visible += 1) {
        try row.append(alloc, ' ');
    }

    const source = skill_runtime.skillShortLabel(skill);
    if (before_label_width + visible < width_usize) {
        try row.appendSlice(alloc, ui_render.dim_style);
        const desc_remaining: u16 = @intCast(width_usize - before_label_width - visible);
        try row_text.appendClipped(alloc, &row, source, desc_remaining);
        try row.appendSlice(alloc, ui_render.reset_style);
    }

    return row;
}

const picker_test_slash_specs = [_]command_specs.SlashSpec{
    .{ .kind = .help, .command = "/help", .help_entry = "/help", .completion_description = "show available slash commands", .presentation_category = .general },
    .{ .kind = .clear_screen, .command = "/clear", .help_entry = "/clear", .completion_description = "clear the terminal transcript", .presentation_category = .general },
    .{ .kind = .model, .command = "/model", .help_entry = "/model <id-or-query>", .completion_description = "choose what model and reasoning effort to use", .presentation_category = .model, .has_args = true },
    .{ .kind = .mcp, .command = "/mcp", .help_entry = "/mcp [list|resource|prompt|add|remove]", .completion_description = "manage MCP servers, resources, and prompts", .presentation_category = .extensions, .has_args = true },
    .{ .kind = .permissions, .command = "/permissions", .help_entry = "/permissions [ask|auto|remember|revoke|full-access|reset]", .completion_description = "choose permission behavior", .presentation_category = .security, .has_args = true },
    .{ .kind = .copy, .command = "/copy", .aliases = &.{"/clip"}, .help_entry = "/copy (/clip)", .completion_description = "copy the last reply", .presentation_category = .general },
    .{ .kind = .settings, .command = "/settings", .help_entry = "/settings", .completion_description = "configure fx", .presentation_category = .general },
};
const picker_test_slash_registry = command_specs.SlashRegistry.fromSpecs(picker_test_slash_specs[0..]);

test "a team search draws no control codepoint" {
    const alloc = std.testing.allocator;
    const view = auth_runtime.PickerView{
        .active = true,
        .available_sources = .empty,
        .selected_choice = null,
        .active_source = null,
        .include_skip = false,
        .stage = .change_team,
        .team_query = "te\u{85}am\u{9b}31m",
    };
    var row = try composeSetupHeaderRow(alloc, view, 60);
    defer row.deinit(alloc);
    for ([_][]const u8{ "\u{85}", "\u{9b}" }) |control| {
        try std.testing.expect(std.mem.find(u8, row.items, control) == null);
    }
    try std.testing.expect(std.mem.find(u8, row.items, "team31m") != null);
}

test "a team search cut to its end never starts with the mark of a character it left out" {
    // Too narrow for either prefix: the query's end takes the row.
    const narrow = teamQueryProjection("漢\u{301}abc", 3);
    try std.testing.expectEqualStrings("", narrow.prefix);
    try std.testing.expectEqualStrings("abc", narrow.query);
    const wide = teamQueryProjection("漢\u{301}abc", @intCast(display_width.visibleWidth(compact_team_query_prefix) + 4));
    try std.testing.expectEqualStrings(compact_team_query_prefix, wide.prefix);
    try std.testing.expectEqualStrings("abc", wide.query);
}

test "an argument list that overflows shows one row fewer and says how many follow" {
    const alloc = std.testing.allocator;
    try std.testing.expectEqual(@as(u16, 5), slashCompletionVisibleRows("/theme ", 11, 40, 0, 0));
    try std.testing.expectEqual(@as(u16, 4), slashCompletionVisibleRows("/theme ", 4, 40, 0, 0));
    var row = try composeListMoreRow(alloc, 8, 6, 80);
    defer row.deinit(alloc);
    try std.testing.expect(std.mem.find(u8, row.items, "↓ 6 more") != null);
    var none = try composeListMoreRow(alloc, 8, 0, 80);
    defer none.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 0), none.items.len);
}

test "an argument list's more row fits a narrow terminal" {
    const alloc = std.testing.allocator;
    for ([_]u16{ 14, 10, 8 }) |width| {
        var row = try composeListMoreRow(alloc, 8, 9, width);
        defer row.deinit(alloc);
        // The row starts in column 8, so it has the rest of the width.
        try std.testing.expect(display_width.visibleWidthIgnoringAnsi(row.items) <= width - 7);
    }
    var none = try composeListMoreRow(alloc, 8, 9, 7);
    defer none.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 0), none.items.len);
}

test "footer composes slash completions as vertical described rows" {
    const alloc = std.testing.allocator;
    const prefix = "/mo";
    const selected: usize = 0;
    const window = edgeScrollPickerWindow(command_specs.slashCompletionCount(picker_test_slash_registry, prefix), selected, 6);
    const command_width = slashCompletionCommandColumnWidth(picker_test_slash_registry, prefix, window);

    var saw_model_row = false;
    var match_idx = window.start;
    while (match_idx < window.end) : (match_idx += 1) {
        var row = try composeSlashCompletionOptionRow(alloc, picker_test_slash_registry, prefix, match_idx, match_idx == selected, 1, command_width, 80);
        defer row.deinit(alloc);

        saw_model_row = saw_model_row or
            (std.mem.find(u8, row.items, "/model") != null and
                std.mem.find(u8, row.items, "choose what model and reasoning effort to use") != null);
    }
    try std.testing.expect(saw_model_row);
}

test "slash menu layout reserves a more row under its header" {
    const first = slashMenuLayout(picker_test_slash_registry, "/", &.{}, 0, 0, 24, 0, 0).?;
    try std.testing.expect(first.show_header);
    try std.testing.expectEqual(@as(u16, 8), first.row_count);
    try std.testing.expectEqual(@as(u16, 6), first.list_rows);
    try std.testing.expectEqual(@as(u16, 5), first.selectable_rows);
    try std.testing.expectEqual(@as(usize, 0), first.window.start);
    try std.testing.expectEqual(@as(usize, 5), first.window.end);

    const scrolled = slashMenuLayout(picker_test_slash_registry, "/", &.{}, 6, 0, 24, 0, 0).?;
    try std.testing.expectEqual(@as(usize, 2), scrolled.window.start);
    try std.testing.expectEqual(@as(usize, 7), scrolled.window.end);
}

test "file picker grows to ten rows while five transcript rows stay visible" {
    try std.testing.expectEqual(@as(u16, 10), filePickerReservedRows(40, 0, 0));
    try std.testing.expectEqual(@as(u16, 10), filePickerReservedRows(24, 0, 0));
    try std.testing.expectEqual(@as(u16, 8), filePickerReservedRows(18, 0, 0));
    // Short terminals keep the list picker's height.
    try std.testing.expectEqual(@as(u16, 6), filePickerReservedRows(16, 0, 0));
    try std.testing.expectEqual(@as(u16, 6), filePickerReservedRows(12, 0, 0));
    try std.testing.expectEqual(@as(u16, 1), filePickerReservedRows(6, 0, 0));
    try std.testing.expectEqual(@as(u16, 6), filePickerReservedRows(20, 2, 4));
}

test "inline picker row budget preserves six roomy choices and shrinks with height" {
    try std.testing.expectEqual(@as(u16, 8), inlinePickerRowBudget(24, 0, 0));
    try std.testing.expectEqual(@as(u16, 6), inlinePickerRowBudget(16, 0, 0));
    try std.testing.expectEqual(@as(u16, 2), inlinePickerRowBudget(16, 0, 4));
    try std.testing.expectEqual(@as(u16, 1), inlinePickerRowBudget(6, 0, 0));
}

test "slash menu layout prioritizes selection at short heights and excludes arguments" {
    const compact = slashMenuLayout(picker_test_slash_registry, "/", &.{}, 5, 0, 16, 0, 0).?;
    try std.testing.expect(compact.show_header);
    try std.testing.expectEqual(@as(u16, 6), compact.row_count);
    try std.testing.expectEqual(@as(u16, 3), compact.selectable_rows);
    try std.testing.expectEqual(@as(usize, 3), compact.window.start);
    try std.testing.expectEqual(@as(usize, 6), compact.window.end);

    const short = slashMenuLayout(picker_test_slash_registry, "/", &.{}, 4, 0, 6, 0, 0).?;
    try std.testing.expect(!short.show_header);
    try std.testing.expectEqual(@as(u16, 1), short.row_count);
    try std.testing.expectEqual(@as(u16, 1), short.selectable_rows);
    try std.testing.expectEqual(@as(usize, 4), short.window.start);
    try std.testing.expectEqual(@as(usize, 5), short.window.end);
    try std.testing.expect(slashMenuLayout(picker_test_slash_registry, "/permissions ", &.{}, 0, 0, 24, 0, 0) == null);
}

fn testSlashMenuRow(source: *const SlashMenuFrame, layout: SlashMenuLayout, index: u16, width: u16) !std.ArrayList(u8) {
    return menu_frame.composeRow(std.testing.allocator, source.spec(layout), index, width, layout.row_count);
}

test "slash menu shows a plain title and counts hidden commands below" {
    const layout = slashMenuLayout(picker_test_slash_registry, "/", &.{}, 0, 0, 24, 0, 0).?;
    const source: SlashMenuFrame = .{ .registry = picker_test_slash_registry, .prefix = "/", .include_metadata = true };

    var title = try testSlashMenuRow(&source, layout, 0, 80);
    defer title.deinit(std.testing.allocator);
    try std.testing.expect(std.mem.find(u8, title.items, "commands") != null);
    try std.testing.expect(std.mem.find(u8, title.items, "7") == null);
    try std.testing.expect(std.mem.find(u8, title.items, "type to filter") == null);

    var more = try testSlashMenuRow(&source, layout, layout.row_count - 1, 80);
    defer more.deinit(std.testing.allocator);
    try std.testing.expect(std.mem.find(u8, more.items, "↓ 2 more") != null);
}

test "slash menu rows align label, description, and category columns" {
    const layout = slashMenuLayout(picker_test_slash_registry, "/m", &.{}, 0, 0, 24, 0, 0).?;
    const source: SlashMenuFrame = .{ .registry = picker_test_slash_registry, .prefix = "/m", .include_metadata = true };

    var wide = try testSlashMenuRow(&source, layout, 2, 100);
    defer wide.deinit(std.testing.allocator);
    try std.testing.expect(std.mem.startsWith(u8, wide.items, ui_render.selected_completion_style));
    try std.testing.expect(std.mem.find(u8, wide.items, ui_render.dim_style) == null);
    try std.testing.expect(std.mem.find(u8, wide.items, "❯") == null);
    try std.testing.expect(std.mem.find(u8, wide.items, "/model") != null);
    try std.testing.expect(std.mem.find(u8, wide.items, "Model") != null);
    try std.testing.expect(display_width.visibleWidthIgnoringAnsi(wide.items) < 100);

    var extensions = try testSlashMenuRow(&source, layout, 3, 100);
    defer extensions.deinit(std.testing.allocator);
    try std.testing.expect(std.mem.startsWith(u8, extensions.items, ui_render.dim_style));
    const model_offset = std.mem.find(u8, wide.items, "Model") orelse return error.TestExpectedMetadata;
    const extensions_offset = std.mem.find(u8, extensions.items, "Extensions") orelse return error.TestExpectedMetadata;
    try std.testing.expectEqual(
        display_width.visibleWidthIgnoringAnsi(wide.items[0..model_offset]),
        display_width.visibleWidthIgnoringAnsi(extensions.items[0..extensions_offset]),
    );

    // Narrow: the category drops so the description stays readable.
    var narrow = try testSlashMenuRow(&source, layout, 2, 42);
    defer narrow.deinit(std.testing.allocator);
    try std.testing.expect(std.mem.find(u8, narrow.items, "/model") != null);
    try std.testing.expect(std.mem.find(u8, narrow.items, "Model") == null);
    try std.testing.expect(std.mem.find(u8, narrow.items, "…") != null);
    try std.testing.expect(display_width.visibleWidthIgnoringAnsi(narrow.items) < 42);
    try std.testing.expect(std.mem.findScalar(u8, narrow.items, '\n') == null);
}

test "slash menu hides metadata for commands and skills" {
    const command_layout = slashMenuLayout(picker_test_slash_registry, "/m", &.{}, 0, 0, 24, 0, 0).?;
    const commands: SlashMenuFrame = .{ .registry = picker_test_slash_registry, .prefix = "/m", .include_metadata = false };
    var command = try testSlashMenuRow(&commands, command_layout, 2, 60);
    defer command.deinit(std.testing.allocator);
    try std.testing.expect(std.mem.find(u8, command.items, "/model") != null);
    try std.testing.expect(std.mem.find(u8, command.items, "choose what model") != null);
    try std.testing.expect(std.mem.find(u8, command.items, "Model") == null);

    const skills = [_]skill_runtime.Skill{.{
        .name = "fx-test-strategy",
        .description = "choose focused regression coverage",
        .path = "/tmp/.agents/skills/fx-test-strategy",
        .source = .global_agents,
    }};
    const skill_layout = slashMenuLayout(picker_test_slash_registry, "/fx-test", &skills, 0, 0, 24, 0, 0).?;
    const skill_source: SlashMenuFrame = .{ .registry = picker_test_slash_registry, .prefix = "/fx-test", .skills = &skills, .include_metadata = false };
    var skill = try testSlashMenuRow(&skill_source, skill_layout, 2, 64);
    defer skill.deinit(std.testing.allocator);
    try std.testing.expect(std.mem.find(u8, skill.items, "choose focused regression coverage") != null);
    try std.testing.expect(std.mem.find(u8, skill.items, "agents") == null);
}

test "slash menu keeps matching skill source labels" {
    const skills = [_]skill_runtime.Skill{.{
        .name = "fx-test-strategy",
        .description = "choose focused regression coverage for the affected fx behavior",
        .path = "/tmp/.agents/skills/fx-test-strategy",
        .source = .global_agents,
    }};
    const layout = slashMenuLayout(picker_test_slash_registry, "/fx-test", &skills, 0, 0, 24, 0, 0).?;
    try std.testing.expectEqual(@as(usize, 0), layout.command_count);
    try std.testing.expectEqual(@as(usize, 1), layout.result_count);

    const source: SlashMenuFrame = .{ .registry = picker_test_slash_registry, .prefix = "/fx-test", .skills = &skills, .include_metadata = true };
    var title = try testSlashMenuRow(&source, layout, 0, 80);
    defer title.deinit(std.testing.allocator);
    try std.testing.expect(std.mem.find(u8, title.items, "results") != null);

    var row = try testSlashMenuRow(&source, layout, 2, 64);
    defer row.deinit(std.testing.allocator);
    try std.testing.expect(std.mem.find(u8, row.items, "fx-test-strategy") != null);
    try std.testing.expect(std.mem.find(u8, row.items, "choose focused") != null);
    try std.testing.expect(std.mem.find(u8, row.items, "…") != null);
    try std.testing.expect(std.mem.find(u8, row.items, "agents") != null);
    try std.testing.expect(display_width.visibleWidthIgnoringAnsi(row.items) <= 63);
    try std.testing.expect(std.mem.findScalar(u8, row.items, '\n') == null);
}

test "slash completion option row clips styled descriptions safely" {
    const alloc = std.testing.allocator;
    var row = try composeSlashCompletionOptionRow(alloc, picker_test_slash_registry, "/mo", 0, true, 1, 8, 30);
    defer row.deinit(alloc);

    try std.testing.expect(std.mem.find(u8, row.items, ui_render.selected_completion_style) != null);
    try std.testing.expect(std.mem.find(u8, row.items, ui_render.reset_style) != null);
    try std.testing.expect(display_width.visibleWidthIgnoringAnsi(row.items) <= 30);
    try std.testing.expect(std.mem.findScalar(u8, row.items, '\n') == null);
}

test "slash completion option row aligns argument labels without command prefix" {
    const alloc = std.testing.allocator;
    var row = try composeSlashCompletionOptionRow(alloc, picker_test_slash_registry, "/permissions ", 0, false, 12, 8, 40);
    defer row.deinit(alloc);

    try std.testing.expect(std.mem.startsWith(u8, row.items, "\x1b[12G"));
    try std.testing.expect(std.mem.find(u8, row.items, "ask") != null);
    try std.testing.expect(std.mem.find(u8, row.items, "/permissions") == null);
    try std.testing.expect(display_width.visibleWidthIgnoringAnsi(row.items) <= 40);
}

test "mixed slash completion includes matching skills with source labels" {
    const alloc = std.testing.allocator;
    const skills = [_]skill_runtime.Skill{.{
        .name = "fx-test-strategy",
        .description = "coverage help",
        .path = "/tmp/.agents/skills/fx-test-strategy",
        .source = .global_agents,
    }};

    try std.testing.expect(mixedSlashCompletionCount(picker_test_slash_registry, "/fx-test", &skills) > 0);
    const skill = nthMixedSlashCompletionSkill(picker_test_slash_registry, "/fx-test", &skills, 0) orelse return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("fx-test-strategy", skill.name);

    var row = try composeMixedSlashCompletionOptionRow(alloc, picker_test_slash_registry, "/fx-test", &skills, 0, true, 1, 8, 50);
    defer row.deinit(alloc);
    try std.testing.expect(std.mem.find(u8, row.items, "fx-test-strategy") != null);
    try std.testing.expect(std.mem.find(u8, row.items, "agents") != null);
    try std.testing.expect(display_width.visibleWidthIgnoringAnsi(row.items) <= 50);
}

test "mixed slash completion uses skill relevance order" {
    const skills = [_]skill_runtime.Skill{
        .{
            .name = "metadata-first",
            .description = "zig workflow",
            .path = "/tmp/.fx/skills/metadata-first",
            .source = .global_fx,
        },
        .{
            .name = "zig-best-practices",
            .description = "Zig guidance",
            .path = "/tmp/.agents/skills/zig-best-practices",
            .source = .global_agents,
        },
    };

    try std.testing.expectEqual(@as(usize, 2), mixedSlashCompletionCount(picker_test_slash_registry, "/zig", &skills));
    try std.testing.expectEqualStrings(
        "zig-best-practices",
        nthMixedSlashCompletionSkill(picker_test_slash_registry, "/zig", &skills, 0).?.name,
    );
    try std.testing.expectEqualStrings(
        "metadata-first",
        nthMixedSlashCompletionSkill(picker_test_slash_registry, "/zig", &skills, 1).?.name,
    );
}

test "mixed slash completion ranks substring commands before skill metadata" {
    const specs = [_]command_specs.SlashSpec{
        .{ .kind = .rename_session, .command = "/rename", .help_entry = "/rename <title>", .completion_description = "rename session", .presentation_category = .session },
    };
    const registry = command_specs.SlashRegistry.fromSpecs(specs[0..]);
    const skills = [_]skill_runtime.Skill{.{
        .name = "workflow-helper",
        .description = "manage named workflows",
        .path = "/tmp/.agents/skills/workflow-helper",
        .source = .global_agents,
    }};

    try std.testing.expectEqual(@as(usize, 2), mixedSlashCompletionCount(registry, "/name", &skills));
    try std.testing.expectEqualStrings("/rename", nthMixedSlashCompletionText(registry, "/name", &skills, 0).?);
    try std.testing.expect(nthMixedSlashCompletionSkill(registry, "/name", &skills, 0) == null);
    try std.testing.expectEqualStrings(
        "workflow-helper",
        nthMixedSlashCompletionSkill(registry, "/name", &skills, 1).?.name,
    );
}

test "prepared slash menu preserves command-first relevance order" {
    const specs = [_]command_specs.SlashSpec{
        .{ .kind = .rename_session, .command = "/rename", .help_entry = "/rename <title>", .completion_description = "rename session", .presentation_category = .session },
    };
    const registry = command_specs.SlashRegistry.fromSpecs(specs[0..]);
    const skills = [_]skill_runtime.Skill{.{
        .name = "workflow-helper",
        .description = "manage named workflows",
        .path = "/tmp/.agents/skills/workflow-helper",
        .source = .global_agents,
    }};

    var prepared = try prepareSlashMenu(std.testing.allocator, registry, "/name", &skills);
    defer prepared.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 1), prepared.commandCount());
    try std.testing.expectEqual(@as(usize, 2), prepared.resultCount());
    const layout = preparedSlashMenuLayout(&prepared, 0, 0, 24, 0, 0).?;
    const source: SlashMenuFrame = .{ .prepared = &prepared, .include_metadata = true };
    var command_row = try testSlashMenuRow(&source, layout, 2, 80);
    defer command_row.deinit(std.testing.allocator);
    var skill_row = try testSlashMenuRow(&source, layout, 3, 80);
    defer skill_row.deinit(std.testing.allocator);
    try std.testing.expect(std.mem.find(u8, command_row.items, "/rename") != null);
    try std.testing.expect(std.mem.find(u8, skill_row.items, "workflow-helper") != null);
}

test "prepared slash menu keeps skills out of argument completions" {
    const skills = [_]skill_runtime.Skill{.{
        .name = "permissions-helper",
        .description = "permissions help",
        .path = "/tmp/.agents/skills/permissions-helper",
        .source = .global_agents,
    }};

    var prepared = try prepareSlashMenu(std.testing.allocator, picker_test_slash_registry, "/permissions ", &skills);
    defer prepared.deinit(std.testing.allocator);

    const command_count = command_specs.slashCompletionCount(picker_test_slash_registry, "/permissions ");
    try std.testing.expectEqual(command_count, prepared.commandCount());
    try std.testing.expectEqual(command_count, prepared.resultCount());
}

test "registry-aware mixed slash completion maps skills after injected commands" {
    const specs = [_]command_specs.SlashSpec{
        .{ .kind = .help, .command = "/alpha", .help_entry = "/alpha" },
    };
    const registry = command_specs.SlashRegistry.fromSpecs(specs[0..]);
    const skills = [_]skill_runtime.Skill{.{
        .name = "alpha-skill",
        .description = "injected registry coverage",
        .path = "/tmp/.agents/skills/alpha-skill",
        .source = .global_agents,
    }};

    try std.testing.expectEqual(
        @as(usize, 2),
        mixedSlashCompletionCount(registry, "/a", &skills),
    );
    try std.testing.expect(
        nthMixedSlashCompletionSkill(registry, "/a", &skills, 0) == null,
    );
    const skill = nthMixedSlashCompletionSkill(registry, "/a", &skills, 1) orelse
        return error.TestExpectedEqual;
    try std.testing.expectEqualStrings("alpha-skill", skill.name);
}

test "registry-aware slash presentation preserves aliases" {
    try std.testing.expectEqual(
        @as(usize, 1),
        mixedSlashCompletionCount(picker_test_slash_registry, "/cli", &.{}),
    );
    try std.testing.expectEqualStrings(
        "/clip",
        nthMixedSlashCompletionText(picker_test_slash_registry, "/cli", &.{}, 0).?,
    );
}

test "mixed slash completion keeps skills out of argument completions" {
    const skills = [_]skill_runtime.Skill{.{
        .name = "permissions-helper",
        .description = "permissions help",
        .path = "/tmp/.agents/skills/permissions-helper",
        .source = .global_agents,
    }};

    const command_count = command_specs.slashCompletionCount(picker_test_slash_registry, "/permissions ");
    try std.testing.expect(command_count > 0);
    try std.testing.expectEqual(command_count, mixedSlashCompletionCount(picker_test_slash_registry, "/permissions ", &skills));
    try std.testing.expect(!mixedSlashCompletionIsSkill(picker_test_slash_registry, "/permissions ", &skills, command_count));
    try std.testing.expect(nthMixedSlashCompletionSkill(picker_test_slash_registry, "/permissions ", &skills, command_count) == null);
    try std.testing.expectEqualStrings("/permissions ask", nthMixedSlashCompletionText(picker_test_slash_registry, "/permissions ", &skills, 0).?);
}

test "edge-scroll picker window lets selection reach bottom before scrolling" {
    const first = edgeScrollPickerWindow(20, 0, 6);
    try std.testing.expectEqual(@as(usize, 0), first.start);
    try std.testing.expectEqual(@as(usize, 6), first.end);

    const bottom = edgeScrollPickerWindow(20, 5, 6);
    try std.testing.expectEqual(@as(usize, 0), bottom.start);
    try std.testing.expectEqual(@as(usize, 6), bottom.end);

    const scrolled = edgeScrollPickerWindow(20, 6, 6);
    try std.testing.expectEqual(@as(usize, 1), scrolled.start);
    try std.testing.expectEqual(@as(usize, 7), scrolled.end);
}

test "compose model picker option row aligns bare effort values" {
    var row = try composePickerOptionRow(std.testing.allocator, .model_stage, 23, "high", true, 48);
    defer row.deinit(std.testing.allocator);

    try std.testing.expect(std.mem.find(u8, row.items, "\x1b[23G") != null);
    try std.testing.expect(std.mem.find(u8, row.items, "high") != null);
    try std.testing.expect(std.mem.find(u8, row.items, "[high]") == null);
}

test "file picker start column stays under the anchor until the widest row would be cut off" {
    const items = [_]file_index.SearchResult{
        .{ .path = "src", .kind = .directory, .matched_spans = &.{} },
        .{ .path = "src/main.zig", .kind = .file, .matched_spans = &.{} },
    };
    try std.testing.expectEqual(@as(u16, 30), filePickerStartColumn(30, &items, null, 80));
    try std.testing.expectEqual(@as(u16, 30), filePickerStartColumn(30, &items, null, 41));
    try std.testing.expectEqual(@as(u16, 29), filePickerStartColumn(30, &items, null, 40));
    try std.testing.expectEqual(@as(u16, 1), filePickerStartColumn(30, &items, null, 12));
    try std.testing.expectEqual(@as(u16, 1), filePickerStartColumn(30, &items, null, 5));
    try std.testing.expectEqual(@as(u16, 1), filePickerStartColumn(30, &items, null, 0));
    try std.testing.expectEqual(@as(u16, 30), filePickerStartColumn(30, &.{}, null, 80));
    try std.testing.expectEqual(@as(u16, 1), filePickerStartColumn(30, &.{}, null, 0));
}

test "file picker start column counts the status row as wide as it is drawn" {
    const items = [_]file_index.SearchResult{.{ .path = "a.zig", .kind = .file, .matched_spans = &.{} }};
    try std.testing.expectEqual(@as(u16, 30), filePickerStartColumn(30, &items, "indexing", 80));
    try std.testing.expectEqual(@as(u16, 21), filePickerStartColumn(30, &items, "indexing files...", 37));
    try std.testing.expectEqual(@as(u16, 21), filePickerStartColumn(30, &.{}, "indexing files...", 37));
    try std.testing.expectEqual(@as(u16, 1), filePickerStartColumn(30, &items, "indexing files...", 17));
    try std.testing.expectEqual(@as(u16, 13), filePickerStartColumn(30, &.{}, "索引失败", 20));
}

test "file picker rows keep distinguishing basename text when narrow" {
    const alloc = std.testing.allocator;
    const prefix = "deeply-nested-source-directory/";

    var first = try composeFilePickerOptionRow(
        alloc,
        3,
        .{ .path = prefix ++ "alpha-component-15-with-a-very-long-descriptive-name.zig", .kind = .file, .matched_spans = &.{} },
        true,
        40,
    );
    defer first.deinit(alloc);
    try std.testing.expect(std.mem.find(u8, first.items, "alpha-component-15") != null);
    try std.testing.expect(std.mem.find(u8, first.items, prefix) == null);
    try std.testing.expect(display_width.visibleWidthIgnoringAnsi(first.items) <= 40);

    var second = try composeFilePickerOptionRow(
        alloc,
        3,
        .{ .path = prefix ++ "alpha-component-16-with-a-very-long-descriptive-name.zig", .kind = .file, .matched_spans = &.{} },
        false,
        40,
    );
    defer second.deinit(alloc);
    try std.testing.expect(std.mem.find(u8, second.items, "alpha-component-16") != null);
    try std.testing.expect(display_width.visibleWidthIgnoringAnsi(second.items) <= 40);
}

test "file picker rows retain directory identity for duplicate basenames when narrow" {
    const alloc = std.testing.allocator;
    const basename = "shared-component-id-with-a-very-long-name.zig";

    var first: std.ArrayList(u8) = .empty;
    defer first.deinit(alloc);
    try appendFilePickerLabel(
        alloc,
        &first,
        .{ .path = "first-distinguishing-parent-with-long-name/" ++ basename, .kind = .file, .matched_spans = &.{} },
        38,
        "",
    );

    var second: std.ArrayList(u8) = .empty;
    defer second.deinit(alloc);
    try appendFilePickerLabel(
        alloc,
        &second,
        .{ .path = "second-distinguishing-parent-with-long-name/" ++ basename, .kind = .file, .matched_spans = &.{} },
        38,
        "",
    );

    try std.testing.expectEqualStrings("first-…-name/shared-component-i…me.zig", first.items);
    try std.testing.expectEqualStrings("second…-name/shared-component-i…me.zig", second.items);
}

test "file picker tiny rows keep basename context" {
    const alloc = std.testing.allocator;
    var row: std.ArrayList(u8) = .empty;
    defer row.deinit(alloc);

    try appendFilePickerLabel(
        alloc,
        &row,
        .{ .path = "first-distinguishing-parent/shared-component.zig", .kind = .file, .matched_spans = &.{} },
        4,
        "",
    );

    try std.testing.expectEqualStrings("sha…", row.items);
}

fn expectOrderedSubstrings(haystack: []const u8, needles: []const []const u8) !void {
    var offset: usize = 0;
    for (needles) |needle| {
        const relative = std.mem.find(u8, haystack[offset..], needle) orelse return error.TestUnexpectedResult;
        offset += relative + needle.len;
    }
}

test "typed file picker rows render directory slash and restore base styles around spans" {
    const alloc = std.testing.allocator;
    const spans = [_]file_index.MatchSpan{
        .{ .byte_start = 4, .byte_end = 5 },
        .{ .byte_start = 6, .byte_end = 7 },
    };
    const item: file_index.SearchResult = .{
        .path = "src/main",
        .kind = .directory,
        .matched_spans = &spans,
    };

    var unselected = try composeFilePickerOptionRow(alloc, 1, item, false, 40);
    defer unselected.deinit(alloc);
    try std.testing.expect(std.mem.endsWith(u8, unselected.items, "/" ++ ui_render.reset_style));
    try expectOrderedSubstrings(unselected.items, &.{ ui_render.bold_style, "m", ui_render.reset_style, ui_render.dim_style });
    const first_restore = std.mem.find(u8, unselected.items, ui_render.reset_style ++ "") orelse return error.TestUnexpectedResult;
    try expectOrderedSubstrings(unselected.items[first_restore + ui_render.reset_style.len ..], &.{ ui_render.bold_style, "i", ui_render.reset_style, ui_render.dim_style });
    try std.testing.expectEqual(display_width.visibleWidth(item.path) + 1, display_width.visibleWidthIgnoringAnsi(unselected.items));

    var selected = try composeFilePickerOptionRow(alloc, 1, item, true, 40);
    defer selected.deinit(alloc);
    try expectOrderedSubstrings(selected.items, &.{ ui_render.bold_style, "m", ui_render.reset_style, ui_render.approval_button_inactive_style });
    try std.testing.expectEqual(display_width.visibleWidth(item.path) + 1, display_width.visibleWidthIgnoringAnsi(selected.items));
}

test "typed file picker clipping maps spans to retained source segments" {
    const alloc = std.testing.allocator;
    const path = "first-distinguishing-parent/target-component-with-long-name.zig";
    const target_start = std.mem.find(u8, path, "target").?;
    const parent_span = [_]file_index.MatchSpan{.{ .byte_start = 0, .byte_end = 1 }};
    const basename_span = [_]file_index.MatchSpan{.{
        .byte_start = @intCast(target_start),
        .byte_end = @intCast(target_start + 1),
    }};

    var parent = try composeFilePickerOptionRow(alloc, 1, .{
        .path = path,
        .kind = .file,
        .matched_spans = &parent_span,
    }, false, 38);
    defer parent.deinit(alloc);
    try expectOrderedSubstrings(parent.items, &.{ ui_render.bold_style, "f" });
    try std.testing.expect(display_width.visibleWidthIgnoringAnsi(parent.items) <= 38);

    var basename = try composeFilePickerOptionRow(alloc, 1, .{
        .path = path,
        .kind = .file,
        .matched_spans = &basename_span,
    }, false, 38);
    defer basename.deinit(alloc);
    try expectOrderedSubstrings(basename.items, &.{ ui_render.bold_style, "t" });
    try std.testing.expect(display_width.visibleWidthIgnoringAnsi(basename.items) <= 38);
}

test "typed file picker highlighting preserves Unicode display clusters" {
    const alloc = std.testing.allocator;
    const path = "docs/Cafe\u{0301}.txt";
    const cluster_start = std.mem.find(u8, path, "e").?;
    const spans = [_]file_index.MatchSpan{.{
        .byte_start = @intCast(cluster_start),
        .byte_end = @intCast(cluster_start + "e\u{0301}".len),
    }};
    var row = try composeFilePickerOptionRow(alloc, 1, .{
        .path = path,
        .kind = .file,
        .matched_spans = &spans,
    }, false, 40);
    defer row.deinit(alloc);

    try expectOrderedSubstrings(row.items, &.{ ui_render.bold_style, "e\u{0301}", ui_render.reset_style, ui_render.dim_style });
    try std.testing.expect(std.unicode.utf8ValidateSlice(row.items));
    try std.testing.expectEqual(display_width.visibleWidth(path), display_width.visibleWidthIgnoringAnsi(row.items));
}

test "typed file picker basename clipping does not detach combining continuations" {
    const alloc = std.testing.allocator;

    var clipped: std.ArrayList(u8) = .empty;
    defer clipped.deinit(alloc);
    try appendFilePickerLabel(
        alloc,
        &clipped,
        .{ .path = "zzabcd\u{0301}e", .kind = .file, .matched_spans = &.{} },
        6,
        "",
    );

    try std.testing.expectEqualStrings("zzab…e", clipped.items);
    try std.testing.expect(std.mem.find(u8, clipped.items, "…\u{0301}") == null);
    try std.testing.expect(std.unicode.utf8ValidateSlice(clipped.items));
    try std.testing.expect(display_width.visibleWidthIgnoringAnsi(clipped.items) <= 6);

    const highlighted_path = "xlongabcd\u{0301}e";
    const cluster_start = std.mem.find(u8, highlighted_path, "d").?;
    const spans = [_]file_index.MatchSpan{.{
        .byte_start = @intCast(cluster_start),
        .byte_end = @intCast(cluster_start + "d\u{0301}".len),
    }};
    var highlighted: std.ArrayList(u8) = .empty;
    defer highlighted.deinit(alloc);
    try appendFilePickerLabel(
        alloc,
        &highlighted,
        .{ .path = highlighted_path, .kind = .file, .matched_spans = &spans },
        9,
        ui_render.dim_style,
    );

    try expectOrderedSubstrings(highlighted.items, &.{
        "xlonga…",
        ui_render.bold_style,
        "d\u{0301}",
        ui_render.reset_style,
        ui_render.dim_style,
        "e",
    });
    try std.testing.expect(std.unicode.utf8ValidateSlice(highlighted.items));
    try std.testing.expectEqual(@as(usize, 9), display_width.visibleWidthIgnoringAnsi(highlighted.items));
}

test "typed file picker parent directory clipping does not detach combining continuations" {
    const alloc = std.testing.allocator;
    var row: std.ArrayList(u8) = .empty;
    defer row.deinit(alloc);

    try appendFilePickerLabel(
        alloc,
        &row,
        .{ .path = "abcd\u{0301}e/target", .kind = .directory, .matched_spans = &.{} },
        8,
        "",
    );

    try std.testing.expectEqualStrings("a…e/ta…/", row.items);
    try std.testing.expect(std.mem.find(u8, row.items, "…\u{0301}") == null);
    try std.testing.expect(std.unicode.utf8ValidateSlice(row.items));
    try std.testing.expectEqual(@as(usize, 8), display_width.visibleWidthIgnoringAnsi(row.items));
}

test "typed file picker tiny directory row retains kind identity" {
    var row = try composeFilePickerOptionRow(std.testing.allocator, 1, .{
        .path = "deeply/nested",
        .kind = .directory,
        .matched_spans = &.{},
    }, false, 1);
    defer row.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 1), display_width.visibleWidthIgnoringAnsi(row.items));
    try std.testing.expect(std.mem.find(u8, row.items, "/") != null);
}

fn stripEscapesForTest(alloc: Allocator, text: []const u8) !std.ArrayList(u8) {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == 0x1b) {
            i = display_width.ansiSequenceEnd(text, i);
            continue;
        }
        try out.append(alloc, text[i]);
        i += 1;
    }
    return out;
}

fn separatorColumnForTest(text: []const u8) ?usize {
    const index = std.mem.find(u8, text, picker_annotation_separator) orelse return null;
    return display_width.visibleWidth(text[0..index]);
}

test "annotated picker rows align their separators to the widest labeled row" {
    const alloc = std.testing.allocator;
    const items = [_][]const u8{ "plan", "api-key" };
    const annotations = [_][]const u8{ "Sign in with Google (AI Ultra)", "Gemini API key" };
    const label_column = annotatedLabelColumnWidth(&items, &annotations);
    try std.testing.expectEqual(@as(usize, 7), label_column);

    var plan_row = try composePickerOptionRowAnnotated(alloc, .provider_stage, 1, items[0], annotations[0], label_column, false, 80);
    defer plan_row.deinit(alloc);
    var api_key_row = try composePickerOptionRowAnnotated(alloc, .provider_stage, 1, items[1], annotations[1], label_column, false, 80);
    defer api_key_row.deinit(alloc);

    var plan_text = try stripEscapesForTest(alloc, plan_row.items);
    defer plan_text.deinit(alloc);
    var api_key_text = try stripEscapesForTest(alloc, api_key_row.items);
    defer api_key_text.deinit(alloc);

    try std.testing.expectEqualStrings("plan    · Sign in with Google (AI Ultra)", plan_text.items);
    try std.testing.expectEqualStrings("api-key · Gemini API key", api_key_text.items);
    try std.testing.expectEqual(@as(?usize, 7), separatorColumnForTest(plan_text.items));
    try std.testing.expectEqual(separatorColumnForTest(plan_text.items), separatorColumnForTest(api_key_text.items));
}

test "annotated picker separators align by visible width for wide labels" {
    const alloc = std.testing.allocator;
    const items = [_][]const u8{ "設定", "api-key" };
    const annotations = [_][]const u8{ "Sign in", "Gemini API key" };
    const label_column = annotatedLabelColumnWidth(&items, &annotations);
    try std.testing.expectEqual(@as(usize, 7), label_column);

    var wide_row = try composePickerOptionRowAnnotated(alloc, .provider_stage, 1, items[0], annotations[0], label_column, false, 80);
    defer wide_row.deinit(alloc);
    var ascii_row = try composePickerOptionRowAnnotated(alloc, .provider_stage, 1, items[1], annotations[1], label_column, false, 80);
    defer ascii_row.deinit(alloc);

    var wide_text = try stripEscapesForTest(alloc, wide_row.items);
    defer wide_text.deinit(alloc);
    var ascii_text = try stripEscapesForTest(alloc, ascii_row.items);
    defer ascii_text.deinit(alloc);

    try std.testing.expectEqualStrings("設定    · Sign in", wide_text.items);
    try std.testing.expectEqualStrings("api-key · Gemini API key", ascii_text.items);
    try std.testing.expectEqual(@as(?usize, 7), separatorColumnForTest(wide_text.items));
    try std.testing.expectEqual(separatorColumnForTest(wide_text.items), separatorColumnForTest(ascii_text.items));
}

test "annotated picker row clips its label and drops the annotation when narrow" {
    const alloc = std.testing.allocator;
    const items = [_][]const u8{ "plan", "api-key" };
    const annotations = [_][]const u8{ "Sign in with Google (AI Ultra)", "Gemini API key" };
    const label_column = annotatedLabelColumnWidth(&items, &annotations);

    var plan_row = try composePickerOptionRowAnnotated(alloc, .provider_stage, 1, items[0], annotations[0], label_column, false, 5);
    defer plan_row.deinit(alloc);
    var api_key_row = try composePickerOptionRowAnnotated(alloc, .provider_stage, 1, items[1], annotations[1], label_column, false, 5);
    defer api_key_row.deinit(alloc);

    var plan_text = try stripEscapesForTest(alloc, plan_row.items);
    defer plan_text.deinit(alloc);
    var api_key_text = try stripEscapesForTest(alloc, api_key_row.items);
    defer api_key_text.deinit(alloc);

    try std.testing.expectEqualStrings("plan", plan_text.items);
    try std.testing.expectEqualStrings("api-k", api_key_text.items);
    try std.testing.expectEqual(@as(?usize, null), separatorColumnForTest(api_key_text.items));
}

test "annotated picker label column ignores rows without an annotation" {
    const items = [_][]const u8{ "a-very-long-unannotated-label", "plan", "api-key" };
    const annotations = [_][]const u8{ "", "Sign in with Google (AI Ultra)", "" };
    try std.testing.expectEqual(@as(usize, 4), annotatedLabelColumnWidth(&items, &annotations));
}

test "compose model picker rows render raw catalog model ids" {
    var codex = try composePickerOptionRow(std.testing.allocator, .model_stage, 1, "gpt-5.4", true, 80);
    defer codex.deinit(std.testing.allocator);
    try std.testing.expect(std.mem.find(u8, codex.items, "gpt-5.4") != null);

    var gateway = try composePickerOptionRow(std.testing.allocator, .model_stage, 1, "anthropic/claude-sonnet-4.6", false, 80);
    defer gateway.deinit(std.testing.allocator);
    try std.testing.expect(std.mem.find(u8, gateway.items, "anthropic/claude-sonnet-4.6") != null);
}

test "the model picker draws escapes in a catalog model id as text" {
    const alloc = std.testing.allocator;
    const id = "acme/\x1b[31mred\x1b]0;owned\x07";
    var row = try composePickerOptionRow(alloc, .model_stage, 1, id, true, 80);
    defer row.deinit(alloc);
    try std.testing.expect(std.mem.find(u8, row.items, "acme/\\x1b[31mred\\x1b]0;owned\\x07") != null);
    try std.testing.expect(std.mem.find(u8, row.items, "\x1b[31mred") == null);
    try std.testing.expect(std.mem.find(u8, row.items, "\x1b]0;") == null);
    try std.testing.expect(std.mem.findScalar(u8, row.items, 0x07) == null);

    // The label column holds the id as drawn, so its annotation lines up.
    const items = [_][]const u8{ id, "plain" };
    const annotations = [_][]const u8{ "a", "b" };
    try std.testing.expectEqual(row_text.terminalSafeSingleLineWidth(id), annotatedLabelColumnWidth(&items, &annotations));
    var annotated = try composePickerOptionRowAnnotated(alloc, .provider_stage, 1, id, "a", annotatedLabelColumnWidth(&items, &annotations), false, 80);
    defer annotated.deinit(alloc);
    try std.testing.expect(std.mem.find(u8, annotated.items, "acme/\\x1b[31mred\\x1b]0;owned\\x07") != null);
    try std.testing.expect(std.mem.findScalar(u8, annotated.items, 0x07) == null);
}

test "compose model picker status row aligns to active token" {
    var row = try composePickerStatusRow(std.testing.allocator, .model_stage, .fast, false, false, 23, 48);
    defer row.deinit(std.testing.allocator);

    try std.testing.expect(std.mem.find(u8, row.items, "\x1b[23G") != null);
    try std.testing.expect(std.mem.find(u8, row.items, "no matching mode") != null);
}

test "model picker status row says loading over a failure while a retry runs" {
    var loading = try composePickerStatusRow(std.testing.allocator, .model_stage, .model, true, true, 1, 60);
    defer loading.deinit(std.testing.allocator);
    try std.testing.expect(std.mem.find(u8, loading.items, "loading models...") != null);
    try std.testing.expect(std.mem.find(u8, loading.items, "unable to load models") == null);

    var failed = try composePickerStatusRow(std.testing.allocator, .model_stage, .model, false, true, 1, 60);
    defer failed.deinit(std.testing.allocator);
    try std.testing.expect(std.mem.find(u8, failed.items, "unable to load models") != null);
}

test "compact auth picker keeps the selected hub action visible" {
    const alloc = std.testing.allocator;
    const view = auth_runtime.PickerView{
        .active = true,
        .available_sources = auth_runtime.SourceSet.initMany(&.{ .ai_gateway_api_key, .fx_login }),
        .selected_choice = .{ .action = .switch_credential },
        .active_source = .ai_gateway_api_key,
        .include_skip = false,
    };

    var row = try composeAuthPickerRow(alloc, view, 0, 1, 80);
    defer row.deinit(alloc);

    try std.testing.expect(std.mem.find(u8, row.items, "Credential source") != null);
}

fn composePickerRowsAndFree(alloc: Allocator, item: file_index.SearchResult, skills: []const skill_runtime.Skill) !void {
    var file_row = try composeFilePickerOptionRow(alloc, 3, item, true, 300);
    file_row.deinit(alloc);
    var status_row = try composePickerStatusRowWithProvider(alloc, .copy_stage, .model, .provider, false, true, 3, 300);
    status_row.deinit(alloc);
    var slash_row = try composeSlashCompletionOptionRow(alloc, picker_test_slash_registry, "/mo", 0, true, 3, 120, 300);
    slash_row.deinit(alloc);
    var skill_row = try composeMixedSlashCompletionOptionRow(alloc, picker_test_slash_registry, "/fx-test", skills, 0, true, 3, 120, 300);
    skill_row.deinit(alloc);
}

test "picker rows that run out of memory while they grow are freed" {
    // Rows long enough to grow more than once, so a later growth can fail
    // after an earlier one.
    const spans = [_]file_index.MatchSpan{ .{ .byte_start = 4, .byte_end = 5 }, .{ .byte_start = 40, .byte_end = 44 } };
    const item: file_index.SearchResult = .{ .path = "src/" ++ text_utils.repeat("deep/", 40) ++ "main", .kind = .directory, .matched_spans = &spans };
    const skills = [_]skill_runtime.Skill{.{
        .name = "fx-test-strategy",
        .description = text_utils.repeat("coverage help ", 12),
        .path = "/tmp/.agents/skills/fx-test-strategy",
        .source = .global_agents,
    }};
    try std.testing.checkAllAllocationFailures(testing_allocator.no_resize, composePickerRowsAndFree, .{ item, @as([]const skill_runtime.Skill, &skills) });
}
