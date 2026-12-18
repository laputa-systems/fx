//! fx's side of the usage module: HTTP through the gateway client, or the
//! JS host's `fetch` in WebAssembly, the clock, and which sign-in `/usage`
//! reads with.

const std = @import("std");
const fleet_profile = @import("../config/fleet_profile.zig");
const fmt_rt = @import("../shared/fmt_rt.zig");
const usage = @import("../../usage/usage.zig");
const client = @import("../../gateway/client.zig");
const google_gemini = @import("../../gateway/google_gemini.zig");
const js_host_stream_provider = @import("../../gateway/js_host_stream_provider.zig");
const catalog_fetch_failure = @import("../../gateway/catalog_fetch_failure.zig");
const stream_provider = @import("../agent/stream_provider.zig");
const host_target = @import("../hosts/target.zig");
const auth_runtime = @import("../auth/auth_runtime.zig");
const credentials = @import("../auth/credentials.zig");
const gateway_endpoint = @import("../gateway_endpoint/gateway_endpoint.zig");
const oauth_transport = @import("../auth/oauth_transport.zig");
const model_provider = @import("../config/model_provider.zig");
const debug_trace = @import("../shared/debug_trace.zig");
const io_mod = @import("../shared/io.zig");
const profile_paths = @import("../shared/profile_paths.zig");
const stored_login_testing = @import("../auth/stored_login_testing.zig");
const raw_answer_testing = @import("../../gateway/raw_answer_testing.zig");
const types = @import("../shared/types.zig");

const Allocator = std.mem.Allocator;

/// Test-only: a file holding the current time in milliseconds, so the E2E
/// driver can move `/usage`'s clock. Unset in normal use.
const clock_file_env = "FX_TEST_USAGE_CLOCK_FILE";

/// A host with no home directory, for a dashboard that `host` replaces once
/// the home is known.
pub const unset: usage.Host = .{ .fetch_fn = fetch, .now_fn = now, .io_fn = io, .home = "", .renew_fn = renewFromStore };

/// `home` is the user's home directory; the cache follows `$FX_HOME`.
pub fn host(home: []const u8) usage.Host {
    return .{
        .fetch_fn = fetch,
        .now_fn = now,
        .io_fn = io,
        .home = profile_paths.rootParent(home),
        .fx_dir_name = profile_paths.rootName(),
        .renew_fn = renewFromStore,
    };
}

/// `host` for the WebAssembly terminal, which runs each fetch inside its event
/// loop: while a request waits on the JS host, it pulses `app` so the
/// terminal keeps drawing and reading input. Quitting cancels the request.
pub fn cooperativeHost(comptime App: type, app: *App, home: []const u8) usage.Host {
    const Cooperative = struct {
        fn fetch(ctx: ?*anyopaque, alloc: Allocator, request: usage.Request, cancel: *std.atomic.Value(bool)) usage.FetchError!usage.Response {
            return send(alloc, request, cancel, .{ .ctx = ctx.?, .run = pulse });
        }

        fn pulse(ctx: *anyopaque) anyerror!void {
            const owner: *App = @ptrCast(@alignCast(ctx));
            try owner.cooperativeTransportPulse(owner.screenAgent());
            if (owner.should_exit) return error.Cancelled;
        }
    };
    return .{ .ctx = app, .fetch_fn = Cooperative.fetch, .now_fn = now, .io_fn = io, .home = home };
}

fn io(_: ?*anyopaque) std.Io {
    return io_mod.getIo();
}

/// A newer token for a sign-in the provider refused, which another fx process
/// saved since this one read it: the stored fx login for the same team, or
/// the stored Codex or Grok sign-in for the same account. Never refreshes the
/// sign-in. Only a file-backed API key can change after a refusal.
fn renewFromStore(_: ?*anyopaque, alloc: Allocator, renewal: usage.Renewal) ?[]u8 {
    const sign_in: auth_runtime.SharedSignIn = switch (renewal.scope) {
        .member => .{ .source = .fx_login, .team = renewal.team },
        .codex => .{ .source = .chatgpt_subscription, .account_id = renewal.account_id },
        .grok => .{ .source = .grok_subscription, .account_id = renewal.account_id },
        .google => .{ .source = .google_subscription, .account_id = renewal.account_id },
        .api_key => {
            const name = gateway_endpoint.requestFile() orelse return null;
            return gateway_endpoint.replacement(alloc, name, renewal.rejected) catch null;
        },
    };
    var stored = (auth_runtime.storedReplacement(alloc, sign_in, renewal.rejected) catch return null) orelse {
        debug_trace.logf("usage", "refused sign-in has no newer stored token scope={t}", .{renewal.scope});
        return null;
    };
    defer stored.deinit(alloc);
    debug_trace.logf("usage", "refused sign-in renewed from the store scope={t}", .{renewal.scope});
    return alloc.dupe(u8, stored.token) catch null;
}

/// Room for a credential's display label.
pub const LabelBuffer = [160]u8;

/// The sign-in `/usage` reads with, or null when fx is not signed in to AI
/// Gateway. Borrows from `auth` and `label_buf`.
pub fn credential(auth: *const auth_runtime.Runtime, label_buf: *LabelBuffer) ?usage.Credential {
    const current = auth.gatewayCredential() orelse {
        const selected = auth.selected_credential;
        debug_trace.logf("usage", "no gateway credential: source={s} selected={} needs_refresh={}", .{
            if (auth.credentialSource()) |source| fleet_profile.tagName(source) else "none",
            selected != null,
            if (selected) |c| c.needsRefreshAt(io_mod.milliTimestamp()) else false,
        });
        return null;
    };
    const mapped = fromParts(current.source, current.api_key, current.gateway_team, current.team_slug, current.account, label_buf);
    if (mapped == null) debug_trace.logf("usage", "gateway credential not usable: source={s}", .{fleet_profile.tagName(current.source)});
    return mapped;
}



/// The same mapping for a credential loaded without the auth runtime, as
/// `fx usage` does. Borrows from `c` and `label_buf`.
pub fn fromCredential(c: credentials.Credential, label_buf: *LabelBuffer) ?usage.Credential {
    return fromParts(c.source, c.token, c.gatewayTeam(), c.team_slug, c.account_id, label_buf);
}

fn fromParts(
    source: credentials.Source,
    token: ?[]const u8,
    team: ?[]const u8,
    team_slug: ?[]const u8,
    account: ?[]const u8,
    label_buf: *LabelBuffer,
) ?usage.Credential {
    const bearer = token orelse return null;
    return switch (source) {
        .fx_login => .{
            .scope = .member,
            .bearer = bearer,
            .team = team,
            .subject = account orelse team orelse "",
            .label = fmt_rt.bufPrint(label_buf, "{s} (fx login)", .{types.displayGatewayTeam(team_slug, team) orelse "no team"}) catch "fx login",
        },
        .stored_key, .ai_gateway_api_key => .{
            .scope = .api_key,
            .bearer = bearer,
            .team = null,
            .subject = bearer,
            .label = if (source == .ai_gateway_api_key)
                fmt_rt.bufPrint(label_buf, "API key ({s})", .{credentials.sourceLabel(source)}) catch "API key"
            else
                "API key (stored)",
        },
        .chatgpt_subscription => .{
            .scope = .codex,
            .bearer = bearer,
            .team = null,
            .subject = account orelse bearer,
            .account_id = account,
            .label = "codex (ChatGPT)",
        },
        .grok_subscription => .{
            .scope = .grok,
            .bearer = bearer,
            .team = null,
            .subject = account orelse bearer,
            .account_id = account,
            .label = "grok (xAI)",
        },
        .google_subscription => .{
            .scope = .google,
            .bearer = bearer,
            .team = null,
            .subject = account orelse bearer,
            .account_id = account,
            .label = "Google AI Ultra plan",
        },
        else => null,
    };
}





/// Why a provider whose sign-in could not be read shows no usage.
fn unreadable(provider: usage.Provider) usage.Unavailable {
    return switch (provider) {
        .gateway => .no_gateway_sign_in,
        .codex, .grok => .refresh_needed,
        .google => .google_refresh_needed,
    };
}


/// `https://chatgpt.com`, or a loopback origin set by E2E tests.
fn chatgptOrigin() []const u8 {
    return "";
}

/// The Grok CLI proxy, or a loopback origin set by E2E tests.
fn grokOrigin() []const u8 {
    return "";
}

fn vercelApiOrigin() []const u8 {
    return "";
}

fn fetch(
    _: ?*anyopaque,
    alloc: Allocator,
    request: usage.Request,
    cancel: *std.atomic.Value(bool),
) usage.FetchError!usage.Response {
    return send(alloc, request, cancel, null);
}

/// One usage GET: through fx's HTTP client natively, and through the JS
/// host's `fetch` in WebAssembly, pulsing `pulse` while it waits.
fn send(
    alloc: Allocator,
    request: usage.Request,
    cancel: *std.atomic.Value(bool),
    pulse: ?stream_provider.CooperativePulse,
) usage.FetchError!usage.Response {
    const origin = switch (request.service) {
        .gateway => client.gatewayBaseUrl(),
        .vercel_api => vercelApiOrigin(),
        .chatgpt => chatgptOrigin(),
        .grok => grokOrigin(),
        .google => google_gemini.configuredBaseUrl() catch return error.BadResponse,
    };
    const account: client.UsageAccount = if (request.account_id) |id| switch (request.service) {
        .chatgpt => .{ .chatgpt = id },
        .grok => .{ .grok = id },
        .gateway, .vercel_api, .google => .none,
    } else .none;
    const url = try fmt_rt.allocPrint(alloc, "{s}{s}", .{ origin, request.path });
    defer alloc.free(url);
    const sent = if (comptime host_target.is_wasm)
        client.fetchUsageGetThroughHost(alloc, js_host_stream_provider.transport, request.bearer, request.team, account, url, cancel, pulse)
    else
        client.fetchUsageGet(alloc, request.bearer, request.team, account, url, cancel);
    const result = sent catch |err| switch (err) {
        error.Cancelled => return error.Cancelled,
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            debug_trace.logf("usage", "usage fetch failed service={s} reason={s}", .{
                fleet_profile.tagName(request.service),
                @errorName(err),
            });
            // The size cap is fx's own limit, so classify does not sort it.
            const malformed = err == error.UsageResponseTooLarge or catalog_fetch_failure.classify(err).category == .malformed_response;
            return if (malformed) error.BadResponse else error.Unavailable;
        },
    };
    debug_trace.logf("usage", "usage fetch service={s} status={d}", .{
        fleet_profile.tagName(request.service),
        @backingInt(result.status),
    });
    return .{ .status = @backingInt(result.status), .body = result.body };
}

fn now(_: ?*anyopaque) i64 {
    if (io_mod.getenvAbsolutePath(clock_file_env)) |path| {
        if (readClockFile(path)) |ms| return ms;
    }
    return io_mod.milliTimestamp();
}

fn readClockFile(path: []const u8) ?i64 {
    var buf: [32]u8 = undefined;
    const file_io = io_mod.getIo();
    var file = std.Io.Dir.openFileAbsolute(file_io, path, .{}) catch return null;
    defer file.close(file_io);
    const len = file.readPositionalAll(file_io, &buf, 0) catch return null;
    return std.fmt.parseInt(i64, std.mem.trim(u8, buf[0..len], " \t\r\n"), 10) catch null;
}

test "a clock file given as a relative path is not read" {
    const env = try raw_answer_testing.Env.install(std.testing.allocator, &.{.{ clock_file_env, "relative-clock" }});
    defer env.deinit();
    const before = io_mod.milliTimestamp();
    try std.testing.expect(now(null) >= before);
}
