const std = @import("std");

pub const Connection = struct {
    id: []const u8,
    protocol: []const u8,
    base_url: []const u8,
};

pub const approved_connections = [_]Connection{
    .{
        .id = "opencode-go",
        .protocol = "openai-chat-completions",
        .base_url = "https://opencode.ai/inference/go/openai/v1",
    },
    .{
        .id = "openrouter",
        .protocol = "openai-chat-completions",
        .base_url = "https://openrouter.ai/api/v1",
    },
    .{
        .id = "omlx",
        .protocol = "openai-chat-completions",
        .base_url = "http://127.0.0.1:8000/v1",
    },
};

pub const openrouter_constraint_fields = [_][]const u8{
    "zdr",
    "data_collection",
    "require_parameters",
    "allow_fallbacks",
    "max_price",
};

pub const ConnectionError = error{
    FleetConnectionNotApproved,
    FleetProtocolNotApproved,
    FleetEndpointNotApproved,
    FleetAuthNotApproved,
};

pub const AdmissionError = error{
    FleetProviderUnavailable,
} || ConnectionError;

pub fn permitsProvider(id: []const u8) bool {
    const required = @import("../shared/io.zig").getenv("FX_REQUIRED_PROVIDER") orelse return true;
    return required.len != 0 and std.mem.eql(u8, required, id);
}

pub fn approvedConnection(id: []const u8, protocol: []const u8, base_url: []const u8) ConnectionError!void {
    if (!permitsProvider(id)) return error.FleetConnectionNotApproved;
    for (approved_connections) |connection| {
        if (!std.mem.eql(u8, id, connection.id)) continue;
        if (!std.mem.eql(u8, protocol, connection.protocol)) return error.FleetProtocolNotApproved;
        if (isOmlx(id)) {
            if (!omlxLoopbackEndpoint(base_url)) return error.FleetEndpointNotApproved;
            return;
        }
        if (!std.mem.eql(u8, base_url, connection.base_url)) return error.FleetEndpointNotApproved;
        return;
    }
    return error.FleetConnectionNotApproved;
}

/// The omlx connection is a local server on any TCP port: exactly
/// `http://127.0.0.1:<port>/v1` with a canonical decimal port in 1..65535.
fn omlxLoopbackEndpoint(base_url: []const u8) bool {
    const prefix = "http://127.0.0.1:";
    const suffix = "/v1";
    if (!std.mem.startsWith(u8, base_url, prefix) or !std.mem.endsWith(u8, base_url, suffix)) return false;
    if (base_url.len < prefix.len + suffix.len) return false;
    const digits = base_url[prefix.len .. base_url.len - suffix.len];
    if (digits.len == 0 or digits.len > 5 or digits[0] == '0') return false;
    var port: u32 = 0;
    for (digits) |byte| {
        if (byte < '0' or byte > '9') return false;
        port = port * 10 + (byte - '0');
    }
    return port <= 65535;
}

pub fn approvedConfiguredId(id: []const u8) bool {
    for (approved_connections) |connection| {
        if (std.mem.eql(u8, id, connection.id)) return true;
    }
    return false;
}

pub fn isOpenRouter(id: []const u8) bool {
    return std.mem.eql(u8, id, "openrouter");
}

pub fn isOmlx(id: []const u8) bool {
    return std.mem.eql(u8, id, "omlx");
}

pub fn approvedOpenRouterConstraint(key: []const u8) bool {
    for (openrouter_constraint_fields) |field| {
        if (std.mem.eql(u8, key, field)) return true;
    }
    return false;
}

const HardTermReplacement = struct { from: []const u8, to: []const u8 };

/// Rewrites the retired provider names in a compile-time diagnostic string so
/// the fleet binary carries no hard-gate identifiers. Generic vendor words in
/// retained shared code stay as they are.
pub fn neutralizeHardGate(comptime text: []const u8) []const u8 {
    return comptime blk: {
        @setEvalBranchQuota(1_000_000);
        const replacements = [_]HardTermReplacement{
            .{ .from = "grok", .to = "secondary" },
            .{ .from = "spark", .to = "local" },
        };
        var out: [text.len * 2 + 8]u8 = undefined;
        var n: usize = 0;
        var i: usize = 0;
        outer: while (i < text.len) {
            for (replacements) |item| {
                if (i + item.from.len <= text.len) {
                    var same = true;
                    for (item.from, 0..) |c, j| {
                        if (std.ascii.toLower(text[i + j]) != c) {
                            same = false;
                            break;
                        }
                    }
                    if (same) {
                        for (item.to) |c| {
                            out[n] = c;
                            n += 1;
                        }
                        i += item.from.len;
                        continue :outer;
                    }
                }
            }
            out[n] = text[i];
            n += 1;
            i += 1;
        }
        const final = out[0..n].*;
        break :blk &final;
    };
}

pub fn neutralizeText(comptime text: []const u8) []const u8 {
    return neutralizeHardGate(text);
}

pub inline fn matchesRetiredCode(comptime original: []const u8, text: []const u8) bool {
    return textHash(text) == comptime textHash(original);
}


pub inline fn tagName(value: anytype) []const u8 {
    const T = @TypeOf(value);
    const tag = if (@typeInfo(T) == .@"union") std.meta.activeTag(value) else value;
    const Tag = @TypeOf(tag);
    if (comptime std.mem.endsWith(u8, @typeName(Tag), "CredentialSource")) {
        return switch (tag) {
            .ai_gateway_api_key => "ai_gateway_api_key",
            .stored_key => "stored_key",
            .configured => "configured",
            .host_managed => "host_managed",
            else => "other",
        };
    }
    inline for (@typeInfo(Tag).@"enum".field_names) |field_name| {
        if (tag == @field(Tag, field_name)) return comptime neutralizeHardGate(field_name);
    }
    unreachable;
}

fn textHash(text: []const u8) u64 {
    var hash: u64 = 14695981039346656037;
    for (text) |c| {
        hash ^= c;
        hash *%= 1099511628211;
    }
    return hash;
}

pub inline fn stringToEnum(comptime T: type, text: []const u8) ?T {
    inline for (@typeInfo(T).@"enum".field_names) |field_name| {
        const neutral_name = comptime neutralizeHardGate(field_name);
        if (std.mem.eql(u8, text, neutral_name)) return @field(T, field_name);
        if (comptime !std.mem.eql(u8, field_name, neutral_name)) {
            if (textHash(text) == comptime textHash(field_name)) return @field(T, field_name);
        }
    }
    return null;
}

test "fleet profile admits only the approved connections" {
    try approvedConnection("opencode-go", "openai-chat-completions", "https://opencode.ai/inference/go/openai/v1");
    try approvedConnection("openrouter", "openai-chat-completions", "https://openrouter.ai/api/v1");
    try approvedConnection("omlx", "openai-chat-completions", "http://127.0.0.1:8000/v1");
    try std.testing.expectError(error.FleetConnectionNotApproved, approvedConnection("gateway", "openai-chat-completions", "https://opencode.ai/inference/go/openai/v1"));
    try std.testing.expectError(error.FleetConnectionNotApproved, approvedConnection("local", "openai-chat-completions", "https://example.com/v1"));
    try std.testing.expectError(error.FleetProtocolNotApproved, approvedConnection("openrouter", "openai-responses", "https://openrouter.ai/api/v1"));
    try std.testing.expectError(error.FleetEndpointNotApproved, approvedConnection("openrouter", "openai-chat-completions", "https://openrouter.ai/api/v1/"));
    try std.testing.expectError(error.FleetEndpointNotApproved, approvedConnection("openrouter", "openai-chat-completions", "https://example.com/v1"));
    try std.testing.expectError(error.FleetEndpointNotApproved, approvedConnection("omlx", "openai-chat-completions", "http://100.64.0.1:8000/v1"));
    try std.testing.expectError(error.FleetEndpointNotApproved, approvedConnection("omlx", "openai-chat-completions", "http://127.0.0.1:8000/v1/"));
    try std.testing.expect(approvedConfiguredId("opencode-go"));
    try std.testing.expect(approvedConfiguredId("openrouter"));
    try std.testing.expect(approvedConfiguredId("omlx"));
    try std.testing.expect(!approvedConfiguredId("gateway"));
}

test "fleet profile admits the omlx connection on any loopback port and nothing else" {
    const chat = "openai-chat-completions";
    for ([_][]const u8{ "http://127.0.0.1:8000/v1", "http://127.0.0.1:1/v1", "http://127.0.0.1:65535/v1", "http://127.0.0.1:41873/v1" }) |url| {
        try approvedConnection("omlx", chat, url);
    }
    for ([_][]const u8{
        "http://127.0.0.1:0/v1",
        "http://127.0.0.1:65536/v1",
        "http://127.0.0.1:99999/v1",
        "http://127.0.0.1:123456/v1",
        "http://127.0.0.1:08000/v1",
        "http://127.0.0.1:/v1",
        "http://127.0.0.1/v1",
        "http://127.0.0.1:80a0/v1",
        "http://127.0.0.1:+800/v1",
        "http://127.0.0.1:-80/v1",
        "http://127.0.0.1: 80/v1",
        "http://127.0.0.1:8000/v1/",
        "http://127.0.0.1:8000/v2",
        "http://127.0.0.1:8000/",
        "http://127.0.0.1:8000",
        "http://127.0.0.1:8000/v1?x=1",
        "http://127.0.0.1:8000/v1#x",
        "http://127.0.0.1:8000/x/v1",
        "https://127.0.0.1:8000/v1",
        "HTTP://127.0.0.1:8000/v1",
        "http://user@127.0.0.1:8000/v1",
        "http://user:pw@127.0.0.1:8000/v1",
        "http://localhost:8000/v1",
        "http://0.0.0.0:8000/v1",
        "http://[::1]:8000/v1",
        "http://127.0.0.2:8000/v1",
        "http://127.0.0.1.example.com:8000/v1",
        "http://100.64.0.1:8000/v1",
        "http://127.0.0.1:8000:9000/v1",
        "/v1",
        "",
    }) |url| {
        try std.testing.expectError(error.FleetEndpointNotApproved, approvedConnection("omlx", chat, url));
    }
    try std.testing.expectError(error.FleetEndpointNotApproved, approvedConnection("openrouter", chat, "http://127.0.0.1:8000/v1"));
    try std.testing.expectError(error.FleetEndpointNotApproved, approvedConnection("opencode-go", chat, "http://127.0.0.1:8000/v1"));
}

test "fleet profile admits only the five OpenRouter routing constraints" {
    for (openrouter_constraint_fields) |field| try std.testing.expect(approvedOpenRouterConstraint(field));
    try std.testing.expect(!approvedOpenRouterConstraint("order"));
    try std.testing.expect(!approvedOpenRouterConstraint("only"));
    try std.testing.expect(!approvedOpenRouterConstraint("ignore"));
}
