const std = @import("std");
const fleet_profile = @import("../config/fleet_profile.zig");

pub const Profile = struct {
    durable_sessions: bool,
    profile_usage: bool,
    native_auth: bool,
    file_index: bool,
    mcp: bool,
    hooks: bool,
    mods: bool,
    subagents: bool,
    auto_upgrade: bool,
    skills: bool,
    clipboard: bool,
    url_opening: bool,
    web_search: bool,
    tools: bool,
};

pub const Capability = std.meta.FieldEnum(Profile);

pub fn allows(comptime App: type, comptime capability: Capability) bool {
    if (!@hasDecl(App, "host_profile")) return @field(native, @tagName(capability));
    return @field(App.host_profile, @tagName(capability));
}

pub const native = Profile{
    .durable_sessions = true,
    .profile_usage = true,
    .native_auth = true,
    .file_index = true,
    .mcp = true,
    .hooks = true,
    .mods = true,
    .subagents = true,
    .auto_upgrade = !fleet_profile.enabled,
    .skills = true,
    .clipboard = true,
    .url_opening = true,
    .web_search = true,
    .tools = true,
};

pub const host: Profile = native;

test "apps without a host profile retain native capabilities" {
    const App = struct {};
    try std.testing.expect(allows(App, .durable_sessions));
    try std.testing.expect(allows(App, .native_auth));
}

test "host profile capabilities are selected by field" {
    const App = struct {
        pub const host_profile = Profile{
            .durable_sessions = false,
            .profile_usage = true,
            .native_auth = true,
            .file_index = true,
            .mcp = true,
            .hooks = true,
            .mods = true,
            .subagents = true,
            .auto_upgrade = true,
            .skills = true,
            .clipboard = true,
            .url_opening = true,
            .web_search = true,
            .tools = true,
        };
    };
    try std.testing.expect(!allows(App, .durable_sessions));
    try std.testing.expect(allows(App, .native_auth));
}
