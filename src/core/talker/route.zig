//! The route one steer takes on the active connection: the active
//! provider's own `fast_talker` entry, resolved against what fx knows now of
//! the Talker model's levels (`src/core/config/fast_talker.zig` `resolve`).
//! Another provider's entry never applies, and nothing here waits for a
//! catalog.
//!
//! On Google the levels are the ones its adapter fixes in code
//! (`google_gemini_models.fixedEfforts`), known before any catalog answers:
//! by default low on Hydrogen, minimal on Flash-Lite, and none on a model
//! outside its table, and a named level the model does not take gives way to
//! that default, so no steer fails on the level fx chose.
//!
//! On a custom connection the levels are the ones its settings declare for
//! the model, known at once in the same way: the lowest one on the effort
//! ladder by default, and none when no declared level is on it, since the
//! order the settings name them in is no rank; a level the model does not
//! declare gives way to that default, since the connection has no fields to
//! send for it (`tests/tla/talker/TalkerCustom.tla` LowestAtOnce,
//! UnrankedOmits, NoEffortRefusal).
//!
//! An entry model that the account cannot use, absent from a catalog that
//! lists every model the account can use, such as Codex's, gets no request:
//! the steer falls back to the main agent. The main model always stands. A
//! model the catalog does not list, such as a Grok model on another backend,
//! reads as unread, so the default sends no effort and only a named one is
//! sent (`tests/tla/talker/TalkerConnection.tla` UnlistedSendsNothing,
//! EffortListed). No I/O, clock, or allocation.

const std = @import("std");
const model_catalog = @import("../gateway/model_catalog.zig");
const model_capabilities = @import("../config/model_capabilities.zig");
const fast_talker = @import("../config/fast_talker.zig");
const Connection = @import("talker.zig").Connection;

/// What the active provider's model catalog says now. Borrowed.
pub const Catalog = struct {
    /// Its entries, or null while it has not answered
    /// (`CapabilityResolver.catalogEntriesFor` the active provider).
    entries: ?[]const model_catalog.ModelCatalogEntry = null,
    /// The catalog lists every model the account can use
    /// (`provider_set.Bundle.Capabilities.authoritative_model_catalog`).
    authoritative: bool = false,

    /// The levels the catalog lists for `model`.
    pub fn levels(self: Catalog, model: []const u8) fast_talker.Levels {
        const entries = self.entries orelse return .unread;
        const entry = model_catalog.findEntry(entries, model) orelse return .unread;
        return .{ .listed = entry.reasoning_efforts.items };
    }

    fn lacks(self: Catalog, model: []const u8) bool {
        const entries = self.entries orelse return false;
        return self.authoritative and model_catalog.findEntry(entries, model) == null;
    }
};

/// What fx knows now of a model's levels on one connection, as
/// `fast_talker.resolve` asks: the levels the provider fixes when it does,
/// in its adapter's code, such as Google's, or in the connection's settings,
/// as a custom connection does, since it sends no other and they need no
/// catalog; otherwise the catalog's (`tests/tla/talker/TalkerGoogle.tla`,
/// `tests/tla/talker/TalkerCustom.tla` LowestAtOnce, NoEffortRefusal).
const Known = struct {
    connection: Connection,
    catalog: Catalog,
    /// Holds the fixed levels `levels` lists, for as long as the route.
    fixed_levels: *model_capabilities.ReasoningEffortOptions,

    pub fn levels(self: Known, model: []const u8) fast_talker.Levels {
        if (self.connection.provider.fixedEfforts(model)) |fixed| {
            self.fixed_levels.* = fixed;
            return .{ .listed = self.fixed_levels.slice() };
        }
        return self.catalog.levels(model);
    }
};

/// The route a steer on `connection` takes. The result borrows `settings`,
/// `main_model`, and the catalog's entries.
pub fn forConnection(
    settings: *const fast_talker.Settings,
    connection: Connection,
    main_model: []const u8,
    catalog: Catalog,
) fast_talker.Route {
    const entry = settings.entryFor(connection.provider_id);
    switch (entry.model) {
        .id => |id| if (catalog.lacks(id)) return .fallback,
        .main, .invalid => {},
    }
    var fixed_levels: model_capabilities.ReasoningEffortOptions = .{};
    return fast_talker.resolve(entry, main_model, Known{ .connection = connection, .catalog = catalog, .fixed_levels = &fixed_levels });
}

const testing = std.testing;

/// A parsed catalog the test frees.
const TestCatalog = struct {
    entries: std.ArrayList(model_catalog.ModelCatalogEntry),

    fn catalogOf(result: model_catalog.ProviderResult) !std.ArrayList(model_catalog.ModelCatalogEntry) {
        return switch (result) {
            .catalog => |catalog| catalog,
            .failure => error.TestCatalogRefused,
        };
    }

    fn deinit(self: *TestCatalog) void {
        model_catalog.freeModelCatalog(testing.allocator, &self.entries);
    }
};

fn parseSettings(text: []const u8) !fast_talker.Settings {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    return fast_talker.parse(testing.allocator, parsed.value);
}

fn expectRoute(route: fast_talker.Route, model: []const u8, effort: ?[]const u8) !void {
    try testing.expect(route == .ready);
    try testing.expectEqualStrings(model, route.ready.model);
    if (effort) |name| {
        try testing.expect(route.ready.effort != null);
        try testing.expectEqualStrings(name, route.ready.effort.?.label());
    } else try testing.expectEqual(null, route.ready.effort);
}

const configured_provider = @import("../config/configured_provider.zig");
const model_provider = @import("../config/model_provider.zig");
const chat_completions = @import("../../gateway/chat_completions.zig");

/// A custom connection `omlx` whose `main` model declares high before low,
/// `unranked` fast and deep, which no ladder ranks, and `plain` no level.
const custom_providers =
    \\{"omlx":{"protocol":"openai-chat-completions","base_url":"http://127.0.0.1:8000/v1","auth":{"type":"none"},"model_metadata":{
    \\"main":{"reasoning_efforts":{"high":{"x_level":"high"},"low":{"x_level":"low"}}},
    \\"unranked":{"reasoning_efforts":{"fast":{"x_level":"fast"},"deep":{"x_level":"deep"}}},
    \\"plain":{"reasoning_efforts":{}}}}}
;

/// A connection on `registry`'s `omlx`, bound as a session binds it.
fn onCustom(registry: configured_provider.Registry) !Connection {
    return .{
        .provider = chat_completions.bundle(registry.get("omlx").?).agent_stream.?,
        .provider_id = try model_provider.parse("omlx").?.bind(registry),
        .credential = .{ .direct = .{ .secret_bytes = "", .source = .configured, .account_id = "omlx" } },
    };
}

/// The connection's own catalog: its declared models.
fn customCatalog(registry: configured_provider.Registry) !TestCatalog {
    const provider = chat_completions.bundle(registry.get("omlx").?).model_catalog.?;
    return .{ .entries = try TestCatalog.catalogOf(try provider.fetch(testing.allocator, .{ .endpoint = "" })) };
}

test "on a custom connection the Talker takes the lowest ranked level the connection declares, at once, and never ranks by key order" {
    var registry = try configured_provider.Registry.parse_json(testing.allocator, custom_providers);
    defer registry.deinit(testing.allocator);
    var declared = try customCatalog(registry);
    defer declared.deinit();
    const Case = struct { settings: []const u8, model: []const u8, effort: ?[]const u8 };
    const cases = [_]Case{
        // High comes first in the settings; low is the lowest rank.
        .{ .settings = "{}", .model = "main", .effort = "low" },
        // Fast and deep have no rank, so no effort is sent.
        .{ .settings = "{\"omlx\":{\"model\":\"unranked\"}}", .model = "unranked", .effort = null },
        .{ .settings = "{\"omlx\":{\"model\":\"plain\"}}", .model = "plain", .effort = null },
        // A model the settings do not declare has no level to send.
        .{ .settings = "{\"omlx\":{\"model\":\"other\"}}", .model = "other", .effort = null },
    };
    for (cases) |case| {
        errdefer std.debug.print("failed case: {s}\n", .{case.settings});
        var settings = try parseSettings(case.settings);
        defer settings.deinit(testing.allocator);
        // Before and after the catalog answers, the route is the same.
        for ([_]Catalog{ .{}, .{ .entries = declared.entries.items } }) |catalog| {
            try expectRoute(forConnection(&settings, try onCustom(registry), "main", catalog), case.model, case.effort);
        }
    }
}

test "custom provider cases: explicit fast uses its declared level, auto sends none, and a level the model does not declare warns" {
    var registry = try configured_provider.Registry.parse_json(testing.allocator, custom_providers);
    defer registry.deinit(testing.allocator);
    const Case = struct { settings: []const u8, model: []const u8, effort: ?[]const u8, warning: fast_talker.Warning = .none };
    const cases = [_]Case{
        .{ .settings = "{\"omlx\":{\"model\":\"unranked\",\"effort\":\"fast\"}}", .model = "unranked", .effort = "fast" },
        .{ .settings = "{\"omlx\":{\"effort\":\"high\"}}", .model = "main", .effort = "high" },
        .{ .settings = "{\"omlx\":{\"effort\":\"auto\"}}", .model = "main", .effort = null },
        // The adapter sends a level only through its declared fields, so an
        // undeclared one would fail the steer: the default, with a warning.
        .{ .settings = "{\"omlx\":{\"effort\":\"xhigh\"}}", .model = "main", .effort = "low", .warning = .unsupported_effort },
        .{ .settings = "{\"omlx\":{\"model\":\"unranked\",\"effort\":\"low\"}}", .model = "unranked", .effort = null, .warning = .unsupported_effort },
        .{ .settings = "{\"omlx\":{\"model\":\"other\",\"effort\":\"high\"}}", .model = "other", .effort = null, .warning = .unsupported_effort },
    };
    for (cases) |case| {
        errdefer std.debug.print("failed case: {s}\n", .{case.settings});
        var settings = try parseSettings(case.settings);
        defer settings.deinit(testing.allocator);
        // No catalog has answered: the declared levels are known all the same.
        const route = forConnection(&settings, try onCustom(registry), "main", .{});
        try expectRoute(route, case.model, case.effort);
        try testing.expectEqual(case.warning, route.ready.warning);
    }
}

test "a custom connection's undeclared model takes the levels of its model defaults" {
    var registry = try configured_provider.Registry.parse_json(testing.allocator,
        \\{"omlx":{"protocol":"openai-chat-completions","base_url":"http://127.0.0.1:8000/v1","auth":{"type":"none"},
        \\"model_defaults":{"reasoning_efforts":{"medium":{"x_level":"medium"},"minimal":{"x_level":"minimal"}}}}}
    );
    defer registry.deinit(testing.allocator);
    var settings = try parseSettings("{\"omlx\":{\"model\":\"served/model\"}}");
    defer settings.deinit(testing.allocator);
    try expectRoute(forConnection(&settings, try onCustom(registry), "main", .{}), "served/model", "minimal");
}

test "a custom connection's steer reads only its own entry" {
    var registry = try configured_provider.Registry.parse_json(testing.allocator, custom_providers);
    defer registry.deinit(testing.allocator);
    var settings = try parseSettings("{\"opencode-go\":{\"model\":\"other\",\"effort\":\"xhigh\"},\"openrouter\":{\"model\":\"plain\"},\"omlx\":{\"effort\":\"high\"}}");
    defer settings.deinit(testing.allocator);
    try expectRoute(forConnection(&settings, try onCustom(registry), "main", .{}), "main", "high");
}
