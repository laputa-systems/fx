const std = @import("std");
const model_provider = @import("model_provider.zig");

pub const max_preferences = 35;
pub const Preferences = struct {
    pub const Entry = struct { provider: model_provider.NameKey, model: []u8 };
    entries: std.ArrayList(Entry) = .empty,

    pub fn get(self: *const Preferences, provider: model_provider.ProviderId) ?[]const u8 {
        return self.getName(provider.label());
    }

    fn getName(self: *const Preferences, name: []const u8) ?[]const u8 {
        for (self.entries.items) |*entry| if (entry.provider.eqlName(name)) return entry.model;
        return null;
    }

    pub fn putCopy(self: *Preferences, alloc: std.mem.Allocator, provider: model_provider.ProviderId, model: []const u8) !void {
        const owned = try alloc.dupe(u8, model);
        errdefer alloc.free(owned);
        try self.putOwned(alloc, provider, owned);
    }

    /// Takes model only on success.
    fn putOwned(self: *Preferences, alloc: std.mem.Allocator, provider: model_provider.ProviderId, model: []u8) !void {
        for (self.entries.items) |*entry| if (entry.provider.eqlProvider(provider)) {
            alloc.free(entry.model);
            entry.model = model;
            return;
        };
        if (self.entries.items.len == max_preferences) return error.TooManyModelPreferences;
        try self.entries.append(alloc, .{ .provider = model_provider.NameKey.fromProvider(provider), .model = model });
    }

    pub fn mergeOwnedFrom(self: *Preferences, alloc: std.mem.Allocator, incoming: *Preferences) !void {
        var additional: usize = 0;
        for (incoming.entries.items) |entry| if (self.getName(entry.provider.label()) == null) {
            additional += 1;
        };
        if (additional > max_preferences - self.entries.items.len) return error.TooManyModelPreferences;
        try self.entries.ensureUnusedCapacity(alloc, additional);
        for (incoming.entries.items) |entry| {
            for (self.entries.items) |*current| {
                if (!current.provider.eqlName(entry.provider.label())) continue;
                alloc.free(current.model);
                current.* = entry;
                break;
            } else self.entries.appendAssumeCapacity(entry);
        }
        incoming.entries.clearRetainingCapacity();
    }

    pub fn count(self: *const Preferences) usize {
        return self.entries.items.len;
    }
    pub fn isEmpty(self: *const Preferences) bool {
        return self.count() == 0;
    }

    pub fn deinit(self: *Preferences, alloc: std.mem.Allocator) void {
        for (self.entries.items) |entry| alloc.free(entry.model);
        self.entries.deinit(alloc);
        self.* = .{};
    }
};

test "model preferences are bounded and provider keyed" {
    var preferences: Preferences = .{};
    defer preferences.deinit(std.testing.allocator);
    const openrouter = model_provider.parse("openrouter").?;
    const opencode_go = model_provider.parse("opencode-go").?;
    const omlx = model_provider.parse("omlx").?;
    try preferences.putCopy(std.testing.allocator, openrouter, "vendor/model");
    try preferences.putCopy(std.testing.allocator, opencode_go, "glm-5.1");
    try preferences.putCopy(std.testing.allocator, opencode_go, "kimi-k2.7");
    try preferences.putCopy(std.testing.allocator, omlx, "local-model");
    try std.testing.expectEqualStrings("vendor/model", preferences.get(openrouter).?);
    try std.testing.expectEqualStrings("kimi-k2.7", preferences.get(opencode_go).?);
    try std.testing.expectEqualStrings("local-model", preferences.get(omlx).?);
    try std.testing.expect(preferences.get(model_provider.parse("other").?) == null);
    try std.testing.expectEqual(@as(usize, 3), preferences.count());
}
