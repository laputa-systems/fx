const provider_set = @import("../core/gateway/provider_set.zig");
const configured_provider = @import("../core/config/configured_provider.zig");
const fleet_profile = @import("../core/config/fleet_profile.zig");
const provider_catalog = @import("../core/auth/provider_catalog.zig");
const chat_completions = @import("../gateway/chat_completions.zig");

const DisabledProviders = struct {
    const gateway = struct {};
};

const upstream_gateway = if (fleet_profile.enabled) DisabledProviders else @import("gateway.zig");
const upstream_openai_codex = if (fleet_profile.enabled) DisabledProviders else @import("../gateway/openai_codex.zig");
const upstream_openai_codex_models = if (fleet_profile.enabled) DisabledProviders else @import("../gateway/openai_codex_models.zig");
const upstream_openai_codex_permission_reviewer = if (fleet_profile.enabled) DisabledProviders else @import("../gateway/openai_codex_permission_reviewer.zig");
const upstream_xai_grok = if (fleet_profile.enabled) DisabledProviders else @import("../gateway/xai_grok.zig");
const upstream_xai_grok_models = if (fleet_profile.enabled) DisabledProviders else @import("../gateway/xai_grok_models.zig");
const upstream_xai_grok_permission_reviewer = if (fleet_profile.enabled) DisabledProviders else @import("../gateway/xai_grok_permission_reviewer.zig");
const upstream_google_gemini = if (fleet_profile.enabled) DisabledProviders else @import("../gateway/google_gemini.zig");
const upstream_google_gemini_models = if (fleet_profile.enabled) DisabledProviders else @import("../gateway/google_gemini_models.zig");
const upstream_google_gemini_permission_reviewer = if (fleet_profile.enabled) DisabledProviders else @import("../gateway/google_gemini_permission_reviewer.zig");

fn configuredBundle(_: ?*anyopaque, definition: *const configured_provider.Definition) provider_set.Bundle {
    return chat_completions.bundle(definition);
}

pub const native = if (fleet_profile.enabled) provider_set.Set{
    .configured_fn = configuredBundle,
} else provider_set.Set{
    .configured_fn = configuredBundle,
    .gateway = upstream_gateway.provider_bundle,
    .codex = .{
        .capabilities = upstream_openai_codex.bundle_capabilities,
        .presentation = provider_catalog.find(.codex),
        .auth_strategy = .chatgpt,
        .title_model = upstream_openai_codex_models.title_model,
        .agent_stream = upstream_openai_codex.agent_stream_provider,
        .cli_model_catalog = upstream_openai_codex_models.cli_model_catalog_provider,
        .model_catalog = upstream_openai_codex_models.model_catalog_provider,
        .permission_reviewer = upstream_openai_codex_permission_reviewer.provider,
    },
    .grok = .{
        .presentation = provider_catalog.find(.grok),
        .auth_strategy = .grok,
        .title_model = upstream_xai_grok_models.title_model,
        .agent_stream = upstream_xai_grok.agent_stream_provider,
        .cli_model_catalog = upstream_xai_grok_models.cli_model_catalog_provider,
        .model_catalog = upstream_xai_grok_models.model_catalog_provider,
        .permission_reviewer = upstream_xai_grok_permission_reviewer.provider,
    },
    .google = .{
        .capabilities = upstream_google_gemini.bundle_capabilities,
        .presentation = provider_catalog.find(.google),
        .title_model = upstream_google_gemini_models.title_model,
        .agent_stream = upstream_google_gemini.agent_stream_provider,
        .cli_model_catalog = upstream_google_gemini_models.cli_model_catalog_provider,
        .model_catalog = upstream_google_gemini_models.model_catalog_provider,
        .permission_reviewer = upstream_google_gemini_permission_reviewer.provider,
    },
};

test "only the gateway and Codex catalogs are authoritative for subagent overrides" {
    if (comptime fleet_profile.enabled) return error.SkipZigTest;
    const std = @import("std");
    try std.testing.expect(native.gateway.capabilities.authoritative_model_catalog);
    try std.testing.expect(native.codex.capabilities.authoritative_model_catalog);
    try std.testing.expect(!native.grok.capabilities.authoritative_model_catalog);
}
