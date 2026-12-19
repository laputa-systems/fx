const std = @import("std");
const model_provider = @import("../config/model_provider.zig");
const types = @import("../shared/types.zig");

pub const Entry = struct {
    id: model_provider.ProviderId,
    slug: []const u8,
    aliases: []const []const u8 = &.{},
    name: []const u8,
    route_name: []const u8,
    description: []const u8,
    subscription: bool,
    login_source: types.CredentialSource,
};

/// The order here is the order of every list of providers to choose from.
pub const entries: []const Entry = &.{};

/// The sign-in names joined with `|`, as `fx login` and `/logout` usage shows them.
pub const slug_choices: []const u8 = blk: {
    var text: []const u8 = "";
    for (entries, 0..) |entry, index| text = text ++ (if (index == 0) "" else "|") ++ entry.slug;
    break :blk text;
};

/// The provider names, as `--provider`, `fx provider`, and settings take them.
pub const provider_names: [entries.len][]const u8 = blk: {
    var names: [entries.len][]const u8 = undefined;
    for (&names, entries) |*name, entry| name.* = entry.id.label();
    break :blk names;
};

/// The provider names joined with commas, for messages.
pub const provider_name_list: []const u8 = blk: {
    var text: []const u8 = "";
    for (provider_names, 0..) |name, index| text = text ++ (if (index == 0) "" else ", ") ++ name;
    break :blk text;
};

pub fn parse(value: []const u8) ?model_provider.ProviderId {
    for (entries) |*entry| {
        if (std.ascii.eqlIgnoreCase(value, entry.slug)) return entry.id;
        for (entry.aliases) |alias| if (std.ascii.eqlIgnoreCase(value, alias)) return entry.id;
    }
    return null;
}

const configured_entry = Entry{
    .id = model_provider.parse("configured").?,
    .slug = "configured",
    .name = "Configured provider",
    .route_name = "Configured provider",
    .description = "Endpoint and authentication from profile settings",
    .subscription = false,
    .login_source = .configured,
};

const gateway_entry = Entry{
    .id = .gateway,
    .slug = "vercel",
    .aliases = &.{ "gateway", "ai-gateway" },
    .name = "Vercel AI Gateway",
    .route_name = "Vercel AI Gateway",
    .description = "AI Gateway billing through AI_GATEWAY_API_KEY",
    .subscription = false,
    .login_source = .ai_gateway_api_key,
};

const unavailable_entry = Entry{
    .id = .gateway,
    .slug = "unavailable",
    .name = "Unavailable provider",
    .route_name = "Unavailable provider",
    .description = "Not included in this build profile",
    .subscription = false,
    .login_source = .stored_key,
};

pub fn find(id: model_provider.ProviderId) *const Entry {
    return switch (id) {
        .gateway => &gateway_entry,
        .configured => &configured_entry,
        .codex, .grok, .google => &unavailable_entry,
    };
}

pub fn label(id: model_provider.ProviderId) []const u8 {
    return find(id).route_name;
}

test "the catalog parses no retired provider name" {
    for ([_][]const u8{ "vercel", "gateway", "codex", "grok", "google" }) |name| {
        try std.testing.expect(parse(name) == null);
    }
    try std.testing.expectEqual(@as(usize, 0), entries.len);
    try std.testing.expectEqualStrings("Configured provider", label(model_provider.parse("configured").?));
}
