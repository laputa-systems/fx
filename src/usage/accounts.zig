//! The built-in providers fx can read an account's usage for, and what the
//! host found for each. `usage.zig` documents the report states and the
//! refresh rules.

const std = @import("std");
const usage = @import("usage.zig");

const Credential = usage.Credential;
const Unavailable = usage.Unavailable;

/// The built-in providers with an account, in the order their rows show.
pub const Provider = enum { gateway, codex, grok, google };

/// What the host found for one built-in provider.
pub const SignIn = union(enum) {
    /// No sign-in: the provider has no row.
    not_connected,
    /// The sign-in to read with. Borrowed for the call that receives it.
    credential: Credential,
    /// Signed in, but not with anything that can read usage.
    unavailable: Unavailable,
};

/// The sign-ins the host found now. Borrowed for the call that receives it.
pub const Connections = struct {
    built_in: std.EnumArray(Provider, SignIn) = .initFill(.not_connected),
    /// The configured connections' names, in settings order. The settings
    /// registry holds at most `configured_provider.max_providers` of them.
    configured: []const []const u8 = &.{},
};
