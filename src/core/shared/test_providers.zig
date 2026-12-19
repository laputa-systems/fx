const std = @import("std");
const configured_provider = @import("../config/configured_provider.zig");
const model_provider = @import("../config/model_provider.zig");
const provider_set = @import("../gateway/provider_set.zig");
const io_mod = @import("io.zig");

pub const omlx: model_provider.ProviderId = model_provider.parse("omlx").?;
pub const opencode_go: model_provider.ProviderId = model_provider.parse("opencode-go").?;
pub const openrouter: model_provider.ProviderId = model_provider.parse("openrouter").?;

pub const omlx_url = "http://127.0.0.1:8000/v1";
pub const opencode_go_url = "https://opencode.ai/inference/go/openai/v1";
pub const openrouter_url = "https://openrouter.ai/api/v1";

/// The registry that binds `omlx`, whose replays and credentials only a bound connection owns.
pub fn omlxRegistry(alloc: std.mem.Allocator) !configured_provider.Registry {
    return configured_provider.Registry.parse_json(alloc, "{\"omlx\":{\"protocol\":\"openai-chat-completions\",\"base_url\":\"" ++ omlx_url ++ "\",\"auth\":{\"type\":\"none\"}}}");
}

/// Sends every connection of `registry`, parsed under admission with its approved endpoint, to
/// `base_url`, the loopback server of a transport test.
pub fn redirect(registry: *configured_provider.Registry, base_url: []const u8) !void {
    const url = try registry.arena.?.allocator().dupe(u8, base_url);
    for (@constCast(registry.definitions)) |*definition| definition.base_url = url;
}

pub const omlx_definitions = [_]configured_provider.Definition{.{
    .id = "omlx",
    .protocol = .@"openai-chat-completions",
    .base_url = omlx_url,
    .auth = .none,
}};

/// A home's settings that choose the omlx connection, with `model` for it.
pub fn omlxSettings(comptime model: []const u8) []const u8 {
    return "{\"provider\":\"omlx\",\"providers\":{\"omlx\":{\"protocol\":\"openai-chat-completions\",\"base_url\":\"http://127.0.0.1:8000/v1\",\"auth\":{\"type\":\"none\"}}},\"models\":{\"omlx\":\"" ++ model ++ "\"}}";
}

pub const omlx_settings = omlxSettings("test-model");

/// The approved loopback connection, bound to its definition.
pub fn omlxBound() !model_provider.ProviderId {
    return omlx.bind(.{ .definitions = &omlx_definitions });
}

pub const openrouter_definitions = [_]configured_provider.Definition{.{
    .id = "openrouter",
    .protocol = .@"openai-chat-completions",
    .base_url = openrouter_url,
    .auth = .none,
}};

/// The approved OpenRouter connection, bound to its definition.
pub fn openrouterBound() !model_provider.ProviderId {
    return openrouter.bind(.{ .definitions = &openrouter_definitions });
}

fn serveBundle(context: ?*anyopaque, _: *const configured_provider.Definition) provider_set.Bundle {
    const bundle: *const provider_set.Bundle = @ptrCast(@alignCast(context.?));
    var served = bundle.*;
    if (served.model_catalog) |*catalog| catalog.provider_id = omlxBound() catch unreachable;
    return served;
}

/// A provider set whose omlx connection is served by `bundle`, which must
/// outlive the set.
pub fn omlxSet(bundle: *const provider_set.Bundle) provider_set.Set {
    return .{
        .definitions = &omlx_definitions,
        .configured_fn = serveBundle,
        .configured_context = @constCast(bundle),
    };
}

/// A home directory whose settings choose the omlx connection, installed as
/// the process's HOME, where the credential code reads the connections. The
/// value stays where `install` put it until `deinit`.
pub const OmlxHome = struct {
    alloc: std.mem.Allocator,
    tmp: std.testing.TmpDir,
    env: std.process.Environ.Map,
    path: []u8,

    pub fn install(self: *OmlxHome, alloc: std.mem.Allocator) !void {
        self.* = .{ .alloc = alloc, .tmp = std.testing.tmpDir(.{}), .env = std.process.Environ.Map.init(alloc), .path = &.{} };
        errdefer self.tmp.cleanup();
        errdefer self.env.deinit();
        self.path = try io_mod.dirRealpathAlloc(alloc, self.tmp.dir, "");
        errdefer alloc.free(self.path);
        try self.tmp.dir.createDirPath(io_mod.getIo(), ".fx");
        try self.tmp.dir.writeFile(io_mod.getIo(), .{ .sub_path = ".fx/settings.json", .data = omlx_settings });
        try self.env.put("HOME", self.path);
        io_mod.setEnvironMap(&self.env);
    }

    pub fn deinit(self: *OmlxHome) void {
        io_mod.resetEnvironForTest();
        self.env.deinit();
        self.alloc.free(self.path);
        self.tmp.cleanup();
    }
};

const retired_provider = "\"provider\":\"gateway\"";
const retired_credential = "\"credential_source\":\"ai_gateway_api_key\"";

/// A saved file on the retired gateway provider, as the same file saved on the
/// bound omlx connection, its gateway credential source a configured one.
/// Caller owns the result.
pub fn onOmlx(alloc: std.mem.Allocator, saved_json: []const u8) ![]u8 {
    const at = std.mem.find(u8, saved_json, retired_provider) orelse return error.TestUnexpectedResult;
    const provider = try omlxBound();
    var saved: std.Io.Writer.Allocating = .init(alloc);
    errdefer saved.deinit();
    try saved.writer.writeAll(saved_json[0..at]);
    try saved.writer.writeAll("\"provider\":");
    try std.json.Stringify.value(provider, .{}, &saved.writer);
    try saved.writer.writeAll(saved_json[at + retired_provider.len ..]);
    const swapped = try std.mem.replaceOwned(u8, alloc, saved.written(), retired_credential, "\"credential_source\":\"configured\"");
    saved.deinit();
    return swapped;
}

test "a session saved on a retired provider reads as the same session on omlx" {
    const alloc = std.testing.allocator;
    const out = try onOmlx(alloc, "{\"id\":\"a\",\"provider\":\"gateway\",\"model\":\"m\"}");
    defer alloc.free(out);
    var parsed = try std.json.parseFromSlice(struct { id: []const u8, provider: model_provider.ProviderId, model: []const u8 }, alloc, out, .{});
    defer parsed.deinit();
    try std.testing.expect(parsed.value.provider.same_authority(try omlxBound()));
    try std.testing.expectError(error.TestUnexpectedResult, onOmlx(alloc, "{\"provider\":\"omlx\"}"));
}
