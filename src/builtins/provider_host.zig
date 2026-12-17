const std = @import("std");
const fleet_profile = @import("../core/config/fleet_profile.zig");
const api_key_validator_contract = @import("../core/auth/api_key_validator.zig");
const oauth_transport_contract = @import("../core/auth/oauth_transport.zig");
const gateway_provider = @import("../core/gateway/gateway_provider.zig");
const provider_set = @import("../core/gateway/provider_set.zig");
const permission_auto_classifier = @import("../core/permissions/auto_classifier.zig");

const gateway = if (fleet_profile.enabled) struct {} else @import("gateway.zig");

fn unavailableChatUrl(_: ?*anyopaque, _: []const u8) []const u8 {
    return "";
}

pub const default_model: []const u8 = if (fleet_profile.enabled) "" else gateway.default_model;
pub const title_model: []const u8 = if (fleet_profile.enabled) "" else gateway.title_model;
pub const default_chat_url: []const u8 = if (fleet_profile.enabled) "" else gateway.default_chat_url;
pub const models_path: []const u8 = if (fleet_profile.enabled) "/models" else gateway.models_path;
pub const retry_count: usize = if (fleet_profile.enabled) 1 else gateway.retry_count;

pub fn defaultChatUrl() []const u8 {
    if (comptime fleet_profile.enabled) return "";
    return gateway.defaultChatUrl();
}

pub fn agentChatUrl() []const u8 {
    if (comptime fleet_profile.enabled) return "";
    return gateway.agentChatUrl();
}

pub const api_key_validator = if (fleet_profile.enabled)
    api_key_validator_contract.unavailable_provider
else
    gateway.api_key_validator;

pub const oauth_transport_provider = if (fleet_profile.enabled)
    oauth_transport_contract.unavailable_provider
else
    gateway.oauth_transport_provider;

pub const provider_bundle: provider_set.Bundle = if (fleet_profile.enabled)
    .{}
else
    gateway.provider_bundle;

pub const provider = gateway_provider.Provider{
    .oauth_transport = oauth_transport_provider,
    .chat_url = if (fleet_profile.enabled)
        .{ .resolve_fn = unavailableChatUrl }
    else
        gateway.provider.chat_url,
};

pub const permission_reviewer_provider: ?permission_auto_classifier.Provider = if (fleet_profile.enabled)
    null
else
    gateway.permission_reviewer.provider;
