const std = @import("std");
const fleet_profile = @import("../config/fleet_profile.zig");
const types = @import("../shared/types.zig");

const Sha256 = std.crypto.hash.sha2.Sha256;

pub const Identity = struct {
    bytes: [Sha256.digest_length]u8,

    pub fn eql(self: Identity, other: Identity) bool {
        return std.mem.eql(u8, &self.bytes, &other.bytes);
    }
};

/// Derives a persistable, non-secret identity. A configured credential is
/// identified by the connection it was resolved for, so one connection's
/// checkpoint never matches another's; a stored key uses its slot.
pub fn derive(
    source: types.CredentialSource,
    account_id: ?[]const u8,
) ?Identity {
    var hash = Sha256.init(.{});
    hash.update("fx-credential-authority-v1\x00");
    hash.update(fleet_profile.tagName(source));
    switch (source) {
        .vercel_oidc_token,
        .ai_gateway_api_key,
        .fx_login,
        .stored_key,
        .gemini_api_key,
        .host_managed,
        => hash.update("\x00slot\x00"),
        .configured,
        .chatgpt_subscription,
        .grok_subscription,
        .google_subscription,
        => {
            const account = account_id orelse return null;
            if (account.len == 0) return null;
            hash.update("\x00account\x00");
            hash.update(account);
        },
    }
    var bytes: [Sha256.digest_length]u8 = undefined;
    hash.final(&bytes);
    return .{ .bytes = bytes };
}

test "credential authority uses account identity for provider subscriptions" {
    const first = derive(.chatgpt_subscription, "acct_1").?;
    const refreshed = derive(.chatgpt_subscription, "acct_1").?;
    const other = derive(.chatgpt_subscription, "acct_2").?;
    try std.testing.expect(first.eql(refreshed));
    try std.testing.expect(!first.eql(other));
    try std.testing.expect(derive(.chatgpt_subscription, null) == null);
    try std.testing.expect(derive(.grok_subscription, "") == null);
    const google_sub_1 = derive(.google_subscription, "1076915035").?;
    const google_sub_2 = derive(.google_subscription, "1076915036").?;
    try std.testing.expect(!google_sub_1.eql(google_sub_2));
    try std.testing.expect(derive(.google_subscription, null) == null);
    try std.testing.expect(derive(.google_subscription, "") == null);
    try std.testing.expect(@sizeOf(Identity) == 32);
    _ = types.CredentialSource;
}

test "a configured credential's authority is its connection" {
    const opencode_go = derive(.configured, "opencode-go").?;
    try std.testing.expect(opencode_go.eql(derive(.configured, "opencode-go").?));
    try std.testing.expect(!opencode_go.eql(derive(.configured, "openrouter").?));
    try std.testing.expect(derive(.configured, null) == null);
    try std.testing.expect(derive(.configured, "") == null);
}
