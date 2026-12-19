const api_key_validator_contract = @import("../core/auth/api_key_validator.zig");
const oauth_transport_contract = @import("../core/auth/oauth_transport.zig");
const gateway_provider = @import("../core/gateway/gateway_provider.zig");
const provider_set = @import("../core/gateway/provider_set.zig");
const permission_auto_classifier = @import("../core/permissions/auto_classifier.zig");
const gateway = @import("gateway.zig");

pub const default_model: []const u8 = gateway.default_model;
pub const title_model: []const u8 = gateway.title_model;
pub const default_chat_url: []const u8 = gateway.default_chat_url;
pub const models_path: []const u8 = gateway.models_path;
pub const retry_count: usize = 1;

pub const defaultChatUrl = gateway.defaultChatUrl;
pub const agentChatUrl = gateway.agentChatUrl;

pub const api_key_validator = api_key_validator_contract.unavailable_provider;
pub const oauth_transport_provider = oauth_transport_contract.unavailable_provider;
pub const provider_bundle: provider_set.Bundle = gateway.provider_bundle;

pub const provider = gateway_provider.Provider{
    .oauth_transport = oauth_transport_provider,
    .chat_url = gateway.provider.chat_url,
};

pub const permission_reviewer_provider: ?permission_auto_classifier.Provider = gateway.permission_reviewer.provider;
