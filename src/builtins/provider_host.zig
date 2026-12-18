const std = @import("std");
const api_key_validator_contract = @import("../core/auth/api_key_validator.zig");
const oauth_transport_contract = @import("../core/auth/oauth_transport.zig");
const gateway_provider = @import("../core/gateway/gateway_provider.zig");
const provider_set = @import("../core/gateway/provider_set.zig");
const permission_auto_classifier = @import("../core/permissions/auto_classifier.zig");

fn unavailableChatUrl(_: ?*anyopaque, _: []const u8) []const u8 {
    return "";
}

pub const default_model: []const u8 = "";
pub const title_model: []const u8 = "";
pub const default_chat_url: []const u8 = "";
pub const models_path: []const u8 = "/models";
pub const retry_count: usize = 1;

pub fn defaultChatUrl() []const u8 {
    return "";
}

pub fn agentChatUrl() []const u8 {
    return "";
}

pub const api_key_validator = api_key_validator_contract.unavailable_provider
;

pub const oauth_transport_provider = oauth_transport_contract.unavailable_provider
;

pub const provider_bundle: provider_set.Bundle = .{}
;

pub const provider = gateway_provider.Provider{
    .oauth_transport = oauth_transport_provider,
    .chat_url = .{ .resolve_fn = unavailableChatUrl }
    ,
};

pub const permission_reviewer_provider: ?permission_auto_classifier.Provider = null
;
