//! The words fx shows when a provider switch stops because the target's model
//! list did not load: what failed, the HTTP status when there is one, and
//! what to do next. The TUI, `fx login`, `fx provider` and ACP share them, so
//! each surface gives the same reason for the same failure (RULES.md R1.4,
//! R2.3).

const std = @import("std");
const model_catalog = @import("model_catalog.zig");
const model_provider = @import("../config/model_provider.zig");
const types = @import("../shared/types.zig");

/// Where the text shows. It decides how the text names the sign-in step.
pub const Surface = enum { tui, cli, acp };

pub const Context = struct {
    surface: Surface,
    /// The credential the switch used, when fx knows it. A rejected API key
    /// needs a different next step than a rejected sign-in.
    source: ?types.CredentialSource = null,
};

/// Why the model list of `target` did not load, and what to do next. The
/// text is one or two sentences and ends with a period. The caller owns it.
pub fn reason(
    alloc: std.mem.Allocator,
    _: model_provider.ProviderId,
    failure: model_catalog.Failure,
    _: Context,
) std.mem.Allocator.Error![]u8 {
    return alloc.dupe(u8, switch (failure.category) {
        .cancellation => "Provider switching was cancelled.",
        .transport => "fx couldn't connect to the model provider to load the target provider catalog.",
        .authentication => "The provider did not accept the credential for its model list.",
        .rate_limited => "The provider is busy, so fx could not load its model list. Try again in a moment.",
        .gateway_unavailable => "The provider did not answer, so fx could not load its model list. Try again in a moment.",
        .malformed_response => "The provider sent a model list fx could not read. Try again in a moment.",
        .http_status => "The provider refused the model list request.",
        .resource_exhausted => "fx ran out of memory while it loaded the model list.",
        .runtime => "fx could not load the model list because of an internal error.",
    });
}

test "each failure category says what failed" {
    const alloc = std.testing.allocator;
    const Case = struct { failure: model_catalog.Failure, want: []const u8 };
    const cases = [_]Case{
        .{ .failure = .{ .category = .cancellation }, .want = "Provider switching was cancelled." },
        .{ .failure = .{ .category = .transport }, .want = "fx couldn't connect to the model provider to load the target provider catalog." },
        .{ .failure = .{ .category = .authentication }, .want = "The provider did not accept the credential for its model list." },
        .{ .failure = .{ .category = .rate_limited }, .want = "The provider is busy, so fx could not load its model list. Try again in a moment." },
        .{ .failure = .{ .category = .gateway_unavailable }, .want = "The provider did not answer, so fx could not load its model list. Try again in a moment." },
        .{ .failure = .{ .category = .malformed_response }, .want = "The provider sent a model list fx could not read. Try again in a moment." },
        .{ .failure = .{ .category = .http_status }, .want = "The provider refused the model list request." },
        .{ .failure = .{ .category = .resource_exhausted }, .want = "fx ran out of memory while it loaded the model list." },
        .{ .failure = .{ .category = .runtime }, .want = "fx could not load the model list because of an internal error." },
    };
    for (cases) |case| {
        const text = try reason(alloc, .gateway, case.failure, .{ .surface = .tui });
        defer alloc.free(text);
        try std.testing.expectEqualStrings(case.want, text);
    }
}
