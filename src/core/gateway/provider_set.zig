const std = @import("std");
const stream_provider = @import("../agent/stream_provider.zig");
const model_provider = @import("../config/model_provider.zig");
const model_capabilities = @import("../config/model_capabilities.zig");
const fleet_profile = @import("../config/fleet_profile.zig");
const provider_catalog = @import("../auth/provider_catalog.zig");
const gateway_provider = @import("gateway_provider.zig");
const web_search_provider = @import("../tooling/web_search_provider.zig");
const auto_classifier = @import("../permissions/auto_classifier.zig");
const model_catalog = @import("model_catalog.zig");
const http_pool = @import("../shared/http_pool.zig");

const Allocator = std.mem.Allocator;

pub const Bundle = struct {
    pub const AuthStrategy = enum {
        vercel,
        chatgpt,
        grok,
    };
    pub const Capabilities = struct {
        gateway_prompt_caching: bool = false,
        fx_search: bool = false,
        vision_fallback: bool = false,
        /// The model the image fallback asks, borrowed from the provider's
        /// definition. Null: fx's own vision model, which the gateway serves.
        vision_model: ?[]const u8 = null,
        /// Whether a request carries fx's output limit. ChatGPT's Codex
        /// endpoint chooses its own and rejects the parameter.
        sends_output_limit: bool = true,
        /// Whether the provider's model catalog lists every model it accepts.
        /// Only then is a subagent model override checked against the catalog
        /// before the child starts; otherwise the override passes through.
        authoritative_model_catalog: bool = false,
    };

    capabilities: Capabilities = .{},
    presentation: ?*const provider_catalog.Entry = null,
    auth_strategy: ?AuthStrategy = null,
    /// Fixed low-cost model used for session title generation side calls.
    /// Null disables generated titles for the provider.
    title_model: ?[]const u8 = null,
    fallback_model_capabilities_fn: *const fn ([]const u8) model_capabilities.Capabilities = emptyModelCapabilities,
    agent_stream: ?stream_provider.Provider = null,
    cli_model_catalog: ?gateway_provider.CliModelCatalogProvider = null,
    model_catalog: ?model_catalog.Provider = null,
    permission_reviewer: ?auto_classifier.Provider = null,
    credits: ?gateway_provider.CreditsProvider = null,
    fx_search: ?web_search_provider.Provider = null,

    pub fn agent_stream_or_unavailable(self: Bundle) stream_provider.Provider {
        return self.agent_stream orelse stream_provider.unavailable_provider;
    }

    pub fn fallbackModelCapabilities(self: Bundle, model: []const u8) model_capabilities.Capabilities {
        return self.fallback_model_capabilities_fn(model);
    }
};

fn emptyModelCapabilities(_: []const u8) model_capabilities.Capabilities {
    return .{};
}

pub const Set = struct {
    gateway: Bundle = .{},
    codex: Bundle = .{},
    grok: Bundle = .{},
    google: Bundle = .{},
    definitions: []const @import("../config/configured_provider.zig").Definition = &.{},
    /// Builds a configured provider's bundle; `configured_context` is passed through.
    configured_fn: ?*const fn (?*anyopaque, *const @import("../config/configured_provider.zig").Definition) Bundle = null,
    configured_context: ?*anyopaque = null,

    pub fn select(self: Set, provider: model_provider.ProviderId) Bundle {
        if (!fleet_profile.permitsProvider(provider.label())) return .{};
        if (provider == .gateway) return named(self.gateway, "gateway");
        if (provider != .configured) return .{};
        const factory = self.configured_fn orelse return .{};
        const registry = @import("../config/configured_provider.zig").Registry{ .definitions = self.definitions };
        const bound = provider.bind(registry) catch return .{};
        const definition = registry.get(bound.label()).?;
        fleet_profile.approvedConnection(definition.id, @tagName(definition.protocol), definition.base_url) catch return .{};
        return named(factory(self.configured_context, definition), definition.id);
    }

    /// Sends the gateway's chat stream through `pool`, a process-long pool of
    /// keep-alive connections, which the stream reads back from its context
    /// (`src/builtins/gateway.zig` streamAgentCompletion). The pool must
    /// outlive every request made with this set.
    pub fn useGatewayHttpPool(self: *Set, pool: *http_pool.HttpPool) void {
        if (self.gateway.agent_stream) |*stream| stream.context = pool;
    }
};

fn named(bundle: Bundle, trace_name: []const u8) Bundle {
    var out = bundle;
    if (out.agent_stream) |*stream| stream.trace_name = trace_name;
    return out;
}

pub fn gateway_only(gateway: Bundle) Set {
    return .{
        .gateway = gateway,
        .codex = .{},
        .grok = .{},
        .google = .{},
    };
}

test "a custom connection's stream carries its id for the trace" {
    const configured_provider = @import("../config/configured_provider.zig");
    const Fake = struct {
        fn bundle(_: ?*anyopaque, _: *const configured_provider.Definition) Bundle {
            return .{ .agent_stream = stream_provider.unavailable_provider };
        }
    };
    const definitions = [_]configured_provider.Definition{.{
        .id = "omlx",
        .protocol = .@"openai-chat-completions",
        .base_url = "http://127.0.0.1:8000/v1",
        .auth = .none,
    }};
    var providers = gateway_only(.{});
    providers.definitions = &definitions;
    providers.configured_fn = Fake.bundle;

    const selected = providers.select(model_provider.parse("omlx").?);
    try std.testing.expectEqualStrings("omlx", selected.agent_stream.?.trace_name);
    // The name borrows the definition, not the caller's provider value.
    try std.testing.expect(selected.agent_stream.?.trace_name.ptr == definitions[0].id.ptr);
}

test "fleet profile resolves only approved configured bundles and fails closed otherwise" {
    const configured_provider = @import("../config/configured_provider.zig");
    const empty = Set{};
    for ([_]model_provider.ProviderId{ .gateway, .codex, .grok, .google }) |id| {
        const bundle = empty.select(id);
        try std.testing.expect(bundle.agent_stream == null);
        try std.testing.expect(bundle.permission_reviewer == null);
    }
    const unapproved = empty.select(model_provider.parse("local").?);
    try std.testing.expect(unapproved.agent_stream == null);
    try std.testing.expect(unapproved.permission_reviewer == null);

    const Fake = struct {
        fn bundle(_: ?*anyopaque, _: *const configured_provider.Definition) Bundle {
            return .{ .capabilities = .{ .fx_search = true } };
        }
    };
    const definitions = [_]configured_provider.Definition{.{
        .id = "openrouter",
        .protocol = .@"openai-chat-completions",
        .base_url = "https://openrouter.ai/api/v1",
        .auth = .none,
        .mod_name = null,
    }};
    const set = Set{ .definitions = &definitions, .configured_fn = Fake.bundle };
    const approved = try model_provider.parse("openrouter").?.bind(.{ .definitions = &definitions });
    try std.testing.expect(set.select(approved).capabilities.fx_search);
    const omlx_definitions = [_]configured_provider.Definition{.{
        .id = "omlx",
        .protocol = .@"openai-chat-completions",
        .base_url = "http://127.0.0.1:8000/v1",
        .auth = .none,
        .mod_name = null,
    }};
    const omlx_set = Set{ .definitions = &omlx_definitions, .configured_fn = Fake.bundle };
    const omlx = try model_provider.parse("omlx").?.bind(.{ .definitions = &omlx_definitions });
    try std.testing.expect(omlx_set.select(omlx).capabilities.fx_search);
}
