const std = @import("std");
const configured_provider = @import("../config/configured_provider.zig");
const model_provider = @import("../config/model_provider.zig");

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
