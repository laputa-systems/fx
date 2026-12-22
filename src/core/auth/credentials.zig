const std = @import("std");
const text_utils = @import("../shared/text_utils.zig");
const builtin = @import("builtin");
const gemini_api_key = @import("gemini_api_key.zig");
const debug_trace = @import("../shared/debug_trace.zig");
const gateway_endpoint = @import("../gateway_endpoint/gateway_endpoint.zig");
const host = @import("../hosts/host.zig");
const io_mod = @import("../shared/io.zig");
const native_keychain = @import("../hosts/native_keychain.zig");
const model_provider = @import("../config/model_provider.zig");
const fleet_profile = @import("../config/fleet_profile.zig");
const oauth = @import("oauth.zig");
const oauth_session = @import("oauth_session.zig");
const oauth_transport = @import("oauth_transport.zig");
const login_plan = @import("plan.zig");
const profile_paths = @import("../shared/profile_paths.zig");
const secret = @import("secret.zig");
const sign_in_trace = @import("sign_in_trace.zig");
const types = @import("../shared/types.zig");

pub const Source = types.CredentialSource;

pub const AuthMode = enum {
    local,
    host_managed,
};

pub const AuthModeError = error{InvalidAuthMode};

pub fn parseAuthMode(value: ?[]const u8) AuthModeError!AuthMode {
    const raw = value orelse return .local;
    if (std.mem.eql(u8, raw, "local")) return .local;
    if (std.mem.eql(u8, raw, "host-managed")) return .host_managed;
    return error.InvalidAuthMode;
}

pub const CatalogPublicOnly = union(enum) {
    no_credential,
    fx_login_team_required,
    fx_login_refresh_required,
    credential_refresh_required: Source,
    credential_refresh_failed: Source,
    authenticated_credential_rejected: Source,
    chatgpt_subscription,
    grok_subscription,

    fn credentialSource(self: CatalogPublicOnly) ?Source {
        return switch (self) {
            .no_credential => null,
            .fx_login_team_required, .fx_login_refresh_required => .fx_login,
            .credential_refresh_required => |source| source,
            .credential_refresh_failed => |source| source,
            .authenticated_credential_rejected => |source| source,
            .chatgpt_subscription => .chatgpt_subscription,
            .grok_subscription => .grok_subscription,
        };
    }
};

pub const CatalogPublicOnlyReason = std.meta.Tag(CatalogPublicOnly);

pub fn publicOnlyReasonTag(reason: CatalogPublicOnlyReason) []const u8 {
    return switch (reason) {
        .no_credential => "no_credential",
        .fx_login_team_required => "provider_login_team_required",
        .fx_login_refresh_required => "provider_login_refresh_required",
        .credential_refresh_required => "credential_refresh_required",
        .credential_refresh_failed => "credential_refresh_failed",
        .authenticated_credential_rejected => "authenticated_credential_rejected",
        .chatgpt_subscription, .grok_subscription => "other",
    };
}

pub const CatalogAuthenticatedSource = enum {
    vercel_oidc_token,
    ai_gateway_api_key,
    fx_login,
    stored_key,
    chatgpt_subscription,
    grok_subscription,
    gemini_api_key,
    google_subscription,

    fn credentialSource(self: CatalogAuthenticatedSource) Source {
        return switch (self) {
            .vercel_oidc_token => .vercel_oidc_token,
            .ai_gateway_api_key => .ai_gateway_api_key,
            .fx_login => .fx_login,
            .stored_key => .stored_key,
            .chatgpt_subscription => .chatgpt_subscription,
            .grok_subscription => .grok_subscription,
            .gemini_api_key => .gemini_api_key,
            .google_subscription => .google_subscription,
        };
    }
};

const CatalogAuthority = enum {
    automatic,
    explicit,
};

/// A borrowed authorization decision for one model-catalog request. Public-only
/// states cannot carry credential or team bytes; authenticated states carry the
/// only values the request is allowed to send.
pub const CatalogAccess = union(enum) {
    public_only: CatalogPublicOnly,
    authenticated: struct {
        source: CatalogAuthenticatedSource,
        credential: []const u8,
        team_context: ?[]const u8,
        account_id: ?[]const u8 = null,
        authority: CatalogAuthority = .automatic,
    },
    host_managed,

    pub fn credentialSource(self: CatalogAccess) ?Source {
        return switch (self) {
            .public_only => |access| access.credentialSource(),
            .authenticated => |access| access.source.credentialSource(),
            .host_managed => .host_managed,
        };
    }

    pub fn publicOnlyReason(self: CatalogAccess) ?CatalogPublicOnlyReason {
        const access = self.publicOnly() orelse return null;
        return std.meta.activeTag(access);
    }

    pub fn publicOnly(self: CatalogAccess) ?CatalogPublicOnly {
        return switch (self) {
            .public_only => |access| access,
            .authenticated, .host_managed => null,
        };
    }

    pub fn publicFallbackAfterRejection(self: CatalogAccess) ?CatalogAccess {
        if (gateway_endpoint.requestFile() != null) return null;
        return switch (self) {
            .public_only => null,
            .authenticated => |access| if (access.authority == .explicit or
                access.source == .chatgpt_subscription or
                access.source == .grok_subscription or
                access.source == .gemini_api_key or
                access.source == .google_subscription)
                null
            else
                .{
                    .public_only = .{
                        .authenticated_credential_rejected = access.source.credentialSource(),
                    },
                },
            .host_managed => null,
        };
    }

    /// The same access with another token for the same sign-in, such as one
    /// renewed after the first was rejected. Public access is unchanged.
    pub fn withCredential(self: CatalogAccess, credential: []const u8) CatalogAccess {
        return switch (self) {
            .authenticated => |access| blk: {
                var renewed = access;
                renewed.credential = credential;
                break :blk .{ .authenticated = renewed };
            },
            .public_only, .host_managed => self,
        };
    }

    pub fn withExplicitAuthority(self: CatalogAccess) CatalogAccess {
        return switch (self) {
            .public_only => |access| .{ .public_only = access },
            .authenticated => |access| .{ .authenticated = .{
                .source = access.source,
                .credential = access.credential,
                .team_context = access.team_context,
                .account_id = access.account_id,
                .authority = .explicit,
            } },
            .host_managed => .host_managed,
        };
    }

    pub fn authorizationCredential(self: CatalogAccess) ?[]const u8 {
        return switch (self) {
            .public_only => null,
            .authenticated => |access| access.credential,
            .host_managed => null,
        };
    }

    pub fn teamContext(self: CatalogAccess) ?[]const u8 {
        const team = switch (self) {
            .public_only => return null,
            .authenticated => |access| access.team_context orelse return null,
            .host_managed => return null,
        };
        return if (team.len > 0) team else null;
    }

    pub fn accountId(self: CatalogAccess) ?[]const u8 {
        const account_id = switch (self) {
            .public_only => return null,
            .authenticated => |access| access.account_id orelse return null,
            .host_managed => return null,
        };
        return if (account_id.len > 0) account_id else null;
    }
};

pub fn catalogAccessAt(credential: ?Credential, now_ms: i64) CatalogAccess {
    const selected = credential orelse return .{ .public_only = .no_credential };
    if (selected.source == .fx_login and selected.needsRefreshAt(now_ms)) {
        return .{ .public_only = .fx_login_refresh_required };
    }
    if (sourceRefreshable(selected.source) and selected.needsRefreshAt(now_ms)) {
        return .{ .public_only = .{ .credential_refresh_required = selected.source } };
    }
    return catalogAccessForCredentialAndAccount(
        selected.source,
        selected.token,
        selected.gatewayTeam(),
        selected.accountId(),
    );
}

pub fn catalogAccessAfterRefreshFailure(source: Source) CatalogAccess {
    return .{
        .public_only = .{
            .credential_refresh_failed = source,
        },
    };
}

pub fn catalogAccessForCredential(
    source: ?Source,
    credential: []const u8,
    team_context: ?[]const u8,
) CatalogAccess {
    return catalogAccessForCredentialAndAccount(source, credential, team_context, null);
}

pub fn catalogAccessForCredentialAndAccount(
    source: ?Source,
    credential: []const u8,
    team_context: ?[]const u8,
    account_id: ?[]const u8,
) CatalogAccess {
    const selected_source = source orelse return .{ .public_only = .no_credential };
    if (selected_source == .host_managed) return .host_managed;
    const authenticated_source: CatalogAuthenticatedSource = switch (selected_source) {
        .vercel_oidc_token => .vercel_oidc_token,
        .ai_gateway_api_key => .ai_gateway_api_key,
        .stored_key => .stored_key,
        .chatgpt_subscription => .chatgpt_subscription,
        .grok_subscription => .grok_subscription,
        .gemini_api_key => .gemini_api_key,
        .google_subscription => .google_subscription,
        .host_managed => unreachable,
        .configured => return .{ .public_only = .no_credential },
        .fx_login => blk: {
            const team = team_context orelse
                return .{ .public_only = .fx_login_team_required };
            if (!types.validGatewayTeam(team))
                return .{ .public_only = .fx_login_team_required };
            break :blk .fx_login;
        },
    };
    return .{
        .authenticated = .{
            .source = authenticated_source,
            .credential = credential,
            .team_context = if (authenticated_source == .chatgpt_subscription or
                authenticated_source == .grok_subscription or
                authenticated_source == .gemini_api_key or
                authenticated_source == .google_subscription)
                null
            else
                team_context,
            .account_id = if (authenticated_source == .grok_subscription or
                authenticated_source == .google_subscription) account_id else null,
        },
    };
}

pub const keychain_backend_label = "macOS Keychain";
pub const profile_file_backend_label = "profile file";

/// Platform default backend label for struct defaults where no runtime env is read.
pub const stored_key_backend_label = if (builtin.target.os.tag == .macos) keychain_backend_label else profile_file_backend_label;

pub fn storedKeyBackendLabel() []const u8 {
    return storedKeyBackendLabelFor(native_keychain.mayUseKeychain());
}

pub fn storedKeyBackendLabelFor(uses_keychain: bool) []const u8 {
    return if (uses_keychain) keychain_backend_label else profile_file_backend_label;
}

pub fn unreadableStoreMessage() []const u8 {
    return if (native_keychain.mayUseKeychain())
        "fx could not read the stored API key from " ++ keychain_backend_label ++ ". A key may be saved but unreadable. Set FX_TRACE_LOG for the failing step."
    else
        "fx could not read the stored API key from " ++ profile_file_backend_label ++ ". A key may be saved but unreadable. Set FX_TRACE_LOG for the failing step.";
}

const keychain_prompt_limit_text = std.fmt.comptimePrint("{d}", .{native_keychain.max_prompt_value_bytes});

pub const keychain_gateway_key_unsupported_message = "That API key can't be saved in the " ++ keychain_backend_label ++ " this way: it takes at most " ++ keychain_prompt_limit_text ++ " bytes on one line. Set FX_DISABLE_KEYCHAIN=1 to keep it in ~/.fx/. Nothing was stored."
;
pub const keychain_gemini_key_unsupported_message = "That API key can't be saved in the " ++ keychain_backend_label ++ " this way: it takes at most " ++ keychain_prompt_limit_text ++ " bytes on one line. Set FX_DISABLE_KEYCHAIN=1 to keep it in ~/.fx/. Nothing was stored."
;

/// Both modes resolve the same source set; the mode selects only whether an expired
/// fx login session is refreshed first.
pub const LoadMode = enum { stored, refresh_if_needed };

pub const missing_credential_message = "fx needs access to Vercel AI Gateway. Set AI_GATEWAY_API_KEY before starting fx.";
pub const missing_interactive_credential_message = missing_credential_message;
const missing_configured_credential_message = "fx needs a configured provider credential. Check the connection's auth in ~/.fx/settings.json.";
pub const missing_chatgpt_credential_message = missing_configured_credential_message;
pub const missing_chatgpt_interactive_credential_message = missing_configured_credential_message;
pub const missing_grok_credential_message = missing_configured_credential_message;
pub const missing_grok_interactive_credential_message = missing_configured_credential_message;
pub const missing_google_credential_message = missing_configured_credential_message;
pub const google_sign_in_required_message = "Sign in again with the configured provider.";
pub const google_session_damaged_message = "Your saved sign-in is damaged; sign in again.";
pub const host_managed_auth_message = "Authentication is managed by the host.";

test "auth mode accepts only local and host-managed process values" {
    try std.testing.expectEqual(AuthMode.local, try parseAuthMode(null));
    try std.testing.expectEqual(AuthMode.local, try parseAuthMode("local"));
    try std.testing.expectEqual(AuthMode.host_managed, try parseAuthMode("host-managed"));
    try std.testing.expectError(error.InvalidAuthMode, parseAuthMode("host_managed"));
    try std.testing.expectError(error.InvalidAuthMode, parseAuthMode(""));
}

test "host-managed catalog access is authenticated without local headers" {
    const access: CatalogAccess = .host_managed;
    try std.testing.expect(access.authorizationCredential() == null);
    try std.testing.expect(access.accountId() == null);
    try std.testing.expect(access.teamContext() == null);
    try std.testing.expectEqual(Source.host_managed, access.credentialSource().?);
    try std.testing.expect(access.publicOnlyReason() == null);
    try std.testing.expect(access.publicFallbackAfterRejection() == null);
}

pub const Credential = struct {
    token: []u8,
    source: Source,
    account_id: ?[]u8 = null,
    team_id: ?[]u8 = null,
    team_slug: ?[]u8 = null,
    refresh_after_ms: ?i64 = null,

    pub fn clone(self: Credential, alloc: std.mem.Allocator) !Credential {
        const token = try alloc.dupe(u8, self.token);
        errdefer secret.zeroAndFree(alloc, token);
        const account_id = if (self.account_id) |value| try alloc.dupe(u8, value) else null;
        errdefer if (account_id) |value| alloc.free(value);
        const team_id = if (self.team_id) |value| try alloc.dupe(u8, value) else null;
        errdefer if (team_id) |value| alloc.free(value);
        const team_slug = if (self.team_slug) |value| try alloc.dupe(u8, value) else null;
        errdefer if (team_slug) |value| alloc.free(value);
        return .{
            .token = token,
            .source = self.source,
            .account_id = account_id,
            .team_id = team_id,
            .team_slug = team_slug,
            .refresh_after_ms = self.refresh_after_ms,
        };
    }

    pub fn deinit(self: *Credential, alloc: std.mem.Allocator) void {
        secret.zeroAndFree(alloc, self.token);
        if (self.account_id) |account_id| alloc.free(account_id);
        if (self.team_id) |team| alloc.free(team);
        if (self.team_slug) |team| alloc.free(team);
        self.* = undefined;
    }

    pub fn gatewayTeam(self: Credential) ?[]const u8 {
        if (self.team_id) |team| return team;
        return self.team_slug;
    }

    pub fn accountId(self: Credential) ?[]const u8 {
        return self.account_id;
    }

    pub fn needsRefreshAt(self: Credential, now_ms: i64) bool {
        const refresh_after_ms = self.refresh_after_ms orelse return false;
        return refresh_after_ms <= now_ms;
    }
};

pub const StoredKeyReadStatus = enum {
    not_attempted,
    not_found,
    unavailable,
};

/// Why the fx login produced no credential. Only meaningful once resolution has
/// reached the fx-login step and it stayed silent. `unavailable` means the
/// session could not be loaded or its refresh failed, which is different from
/// having no session at all: the login exists and may still be repairable.
pub const FxLoginReadStatus = enum {
    not_attempted,
    absent,
    unavailable,
};

pub const LoadFailure = struct {
    source: Source,
    err: anyerror,
};

pub const Resolution = struct {
    credential: ?Credential = null,
    stored_key_status: StoredKeyReadStatus = .not_attempted,
    fx_login_status: FxLoginReadStatus = .not_attempted,
    failure: ?LoadFailure = null,
};

/// The single credential resolution method. Walks source precedence, then falls back to
/// the stored key, reporting why that store was silent when it produced nothing.
pub fn resolve(
    alloc: std.mem.Allocator,
    transport: oauth_transport.Provider,
    secret_store: host.SecretStore,
    mode: LoadMode,
) !Resolution {
    return resolvePreferring(alloc, transport, secret_store, mode, null);
}

/// The Gateway's one credential: the key `gateway_endpoint` names while that
/// setting is there, with nothing standing in when it cannot be used, else
/// `AI_GATEWAY_API_KEY`.
fn resolveGateway(alloc: std.mem.Allocator) !Resolution {
    const credential = loadGatewayKey(alloc) catch |err| {
        if (err == error.OutOfMemory) return err;
        debug_trace.logf("auth", "gateway key load failed err={t}", .{err});
        return .{ .failure = .{ .source = gateway_endpoint_source, .err = err } };
    };
    return .{ .credential = credential };
}

fn loadGatewayKey(alloc: std.mem.Allocator) !?Credential {
    if (!fleet_profile.permitsProvider("gateway")) return error.FleetProviderUnavailable;
    if (gateway_endpoint.isSet()) {
        const key = (try gateway_endpoint.loadKey(alloc)) orelse return error.EndpointInvalid;
        return .{ .token = key, .source = gateway_endpoint_source };
    }
    return loadEnvCredential(alloc, "AI_GATEWAY_API_KEY", .ai_gateway_api_key);
}

pub fn resolveForProvider(
    alloc: std.mem.Allocator,
    _: oauth_transport.Provider,
    _: host.SecretStore,
    _: LoadMode,
    provider: model_provider.ProviderId,
    _: ?Source,
) !Resolution {
    if (provider == .configured) {
        var registry = try @import("../config/config_runtime.zig").loadConfiguredProviders(alloc);
        defer registry.deinit(alloc);
        const bound = try provider.bind(registry);
        const definition = registry.get(bound.label()).?;
        var held: ?Credential = switch (definition.auth) {
            .none, .command => .{ .token = try alloc.dupe(u8, ""), .source = .configured },
            .bearer => |env| try loadEnvCredential(alloc, env, .configured),
            .bearer_file => return error.InvalidAuth,
        };
        // The connection name is non-secret. Startup never runs an auth helper.
        errdefer if (held) |*credential| credential.deinit(alloc);
        if (held) |*credential| credential.account_id = try alloc.dupe(u8, definition.id);
        return .{ .credential = held };
    }
    if (provider == .gateway) return resolveGateway(alloc);
    return .{ .failure = .{ .source = .configured, .err = error.FleetProviderUnavailable } };
}

/// The source preference `resolveForProvider` acts on for `provider`: null
/// where it reads as none, such as a Codex login preferred for the Gateway
/// or any preference for a provider with one login source.
pub fn effectivePreferred(_: model_provider.ProviderId, _: ?Source) ?Source {
    return null;
}

/// `preferred` is the source the user last chose in the hub. It is an exact
/// authority choice, not a precedence hint: absence or refresh failure must not
/// silently select a different billing, account, or team boundary. Only null
/// runs automatic precedence.
pub fn resolvePreferring(
    _: std.mem.Allocator,
    _: oauth_transport.Provider,
    _: host.SecretStore,
    _: LoadMode,
    _: ?Source,
) !Resolution {
    return .{};
}

pub fn loadSource(
    alloc: std.mem.Allocator,
    _: oauth_transport.Provider,
    _: host.SecretStore,
    source: Source,
) !?Credential {
    return if (source == .ai_gateway_api_key) loadGatewayKey(alloc) else null;
}

/// The source the `gateway_endpoint` key loads as. It holds an API key for
/// the Gateway, never refreshes and names no team, as an
/// `AI_GATEWAY_API_KEY` key does; while the setting is there, no other key
/// loads as this source.
pub const gateway_endpoint_source: Source = .ai_gateway_api_key;

pub fn sourceExists(
    _: std.mem.Allocator,
    secret_store: host.SecretStore,
    source: Source,
) !bool {
    return switch (source) {
        .ai_gateway_api_key => nonEmptyEnvValue("AI_GATEWAY_API_KEY") != null,
        .stored_key => secret_store.presence() == .present,
        else => false,
    };
}

pub fn sourcePresence(
    secret_store: host.SecretStore,
    source: Source,
) host.SecretStorePresence {
    return switch (source) {
        .ai_gateway_api_key => if (nonEmptyEnvValue("AI_GATEWAY_API_KEY") != null) .present else .missing,
        .stored_key => secret_store.presence(),
        else => .missing,
    };
}

pub fn geminiApiKeyEnvPresent() bool {
    return false;
}

/// Whether reading `provider`'s credential with `preferred` can find a saved
/// one, from presence alone: no secret is read and nothing asks the person,
/// so a run can answer before its read ends. False only when each source the
/// read would try is missing; storage that cannot tell may hold one.
pub fn savedCredentialMayExist(
    _: host.SecretStore,
    provider: model_provider.ProviderId,
    _: ?Source,
) bool {
    if (!fleet_profile.permitsProvider(provider.label())) return false;
    return switch (provider) {
        .configured => true,
        .gateway => gateway_endpoint.isSet() or nonEmptyEnvValue("AI_GATEWAY_API_KEY") != null,
        .codex, .grok, .google => false,
    };
}

pub fn requireSignInStorage(_: Source) error{CredentialStorageUnavailable}!void {
    return;
}

fn loadEnvCredential(
    alloc: std.mem.Allocator,
    name: []const u8,
    source: Source,
) !?Credential {
    const value = nonEmptyEnvValue(name) orelse return null;
    return .{
        .token = try alloc.dupe(u8, value),
        .source = source,
    };
}

fn nonEmptyEnvValue(name: []const u8) ?[]const u8 {
    return nonEmptyValue(io_mod.getenv(name));
}

fn nonEmptyValue(value: ?[]const u8) ?[]const u8 {
    const raw = value orelse return null;
    if (std.mem.trim(u8, raw, " \t\r\n").len == 0) return null;
    return raw;
}

/// Reads the stored credential of a source fx can refresh, as saved, and
/// never calls the issuer, even for an expired one. Null for every other
/// source and when nothing is stored. The caller owns the result.
pub fn loadStoredSource(_: std.mem.Allocator, _: Source) !?Credential {
    return null;
}

pub fn refreshFxSession(
    alloc: std.mem.Allocator,
    transport: oauth_transport.Provider,
    mutation: *oauth_session.Mutation,
    session: *oauth_session.Session,
) !void {
    try mutation.requireWritable();
    const started = io_mod.awakeMilliTimestamp();
    var progress: IssuerProgress = .{};
    refreshFxSessionSteps(alloc, transport, mutation, session, &progress) catch |err| {
        const cancelled = err == error.Cancelled;
        sign_in_trace.record(.issuer, !cancelled, "outcome={s} step={t} err={s} ms={d} login_deleted={}", .{
            if (cancelled) "cancelled" else "failed",
            progress.step,
            @errorName(err),
            io_mod.awakeMilliTimestamp() - started,
            progress.login_deleted,
        });
        return err;
    };
    sign_in_trace.record(.issuer, false, "outcome=rotated ms={d}", .{io_mod.awakeMilliTimestamp() - started});
}

/// `refreshFxSession`'s work, which keeps `progress` at the step it reached
/// and notes when it deleted the saved login.
fn refreshFxSessionSteps(
    alloc: std.mem.Allocator,
    transport: oauth_transport.Provider,
    mutation: *oauth_session.Mutation,
    session: *oauth_session.Session,
    progress: *IssuerProgress,
) !void {
    const issuer_url = session.issuer;
    // Each request to the issuer has its whole budget from a fresh stamp, so
    // another fx waits for this one however slowly the issuer answers.
    mutation.restamp();
    var metadata = try oauth.discover(alloc, transport, issuer_url);
    defer metadata.deinit(alloc);
    try oauth_session.validateE2EEndpoint(issuer_url, metadata.token_endpoint);

    progress.step = .token;
    mutation.restamp();
    var refreshed = oauth.refreshToken(
        alloc,
        transport,
        metadata,
        session.client_id,
        session.refresh_token,
    ) catch |err| {
        _ = try settleFailedFxRefresh(alloc, mutation, session, progress, fxRefreshFailure(err), null);
        return err;
    };
    defer refreshed.deinit(alloc);
    progress.step = .save;

    // The issuer always rotates the refresh token, so a reply without one is
    // not a usable reply. A later invalid_grant deletes the login if the
    // issuer spent the saved token.
    const rotated_refresh_token = refreshed.refresh_token orelse {
        _ = try settleFailedFxRefresh(alloc, mutation, session, progress, .malformed_reply, null);
        return error.InvalidOAuthResponse;
    };
    const expires_at_ms = oauth.expiryTimestampMs(
        io_mod.milliTimestamp(),
        refreshed.expires_in,
    ) catch |err| {
        _ = try settleFailedFxRefresh(alloc, mutation, session, progress, fxRefreshFailure(err), rotated_refresh_token);
        return err;
    };

    const replacement = oauth_session.Session{
        .issuer = session.issuer,
        .client_id = session.client_id,
        .access_token = refreshed.access_token,
        .refresh_token = rotated_refresh_token,
        .expires_at_ms = expires_at_ms,
        .scope = refreshed.scope,
        .token_type = refreshed.token_type,
        .team_slug = session.team_slug,
        .team_id = session.team_id,
        // The account the login was saved under; a renewal never moves it.
        .account_id = session.account_id,
    };
    mutation.save(alloc, replacement) catch |err| {
        debug_trace.logf("auth", "fx login refresh save failed err={s}", .{@errorName(err)});
        const settled = try settleFailedFxRefresh(alloc, mutation, session, progress, .save_failed, rotated_refresh_token);
        // The kept login holds the rotated token, so a later refresh can use it.
        if (settled == .keep_with_rotated_token) return error.CredentialRefreshNotSaved;
        return error.CredentialRefreshPersistenceUncertain;
    };

    secret.zeroAndFree(alloc, session.access_token);
    session.access_token = refreshed.access_token;
    refreshed.access_token = &.{};

    secret.zeroAndFree(alloc, session.refresh_token);
    session.refresh_token = rotated_refresh_token;
    refreshed.refresh_token = null;

    alloc.free(session.scope);
    session.scope = refreshed.scope;
    refreshed.scope = &.{};

    alloc.free(session.token_type);
    session.token_type = refreshed.token_type;
    refreshed.token_type = &.{};

    session.expires_at_ms = expires_at_ms;
}

/// How far a request to the issuer got, for its `/trace` record.
const IssuerProgress = struct {
    step: enum { discover, token, save } = .discover,
    login_deleted: bool = false,
};

/// The kind of failure `err` from the fx login's token request is, for
/// `login_plan.afterFailedRefresh`.
fn fxRefreshFailure(err: anyerror) login_plan.RefreshFailure {
    return switch (err) {
        error.InvalidGrant,
        error.AccessDenied,
        error.ExpiredToken,
        error.InvalidClient,
        => .issuer_refused,
        error.InvalidOAuthResponse => .malformed_reply,
        else => .temporary,
    };
}

/// Carries out what `login_plan.afterFailedRefresh` says for the saved fx login
/// `session` after a refresh failed, and returns that plan. `rotated` is the
/// refresh token the issuer rotated that nothing has saved, if any.
fn settleFailedFxRefresh(
    alloc: std.mem.Allocator,
    mutation: *oauth_session.Mutation,
    session: *const oauth_session.Session,
    progress: *IssuerProgress,
    failure: login_plan.RefreshFailure,
    rotated: ?[]u8,
) !login_plan.SavedLoginPlan {
    const saved_login = login_plan.afterFailedRefresh(failure, rotated != null);
    debug_trace.logf("auth", "fx login refresh failed reason={t} saved_login={t}", .{ failure, saved_login });
    switch (saved_login) {
        .clear => {
            try retire_fx_session(alloc, mutation, session);
            progress.login_deleted = true;
        },
        .keep => {},
        .keep_with_rotated_token => {
            var kept = session.*;
            kept.refresh_token = rotated.?;
            mutation.save(alloc, kept) catch |err| {
                debug_trace.logf("auth", "fx login rotated refresh token not saved err={s}", .{@errorName(err)});
                return error.CredentialRefreshPersistenceUncertain;
            };
        },
    }
    return saved_login;
}

fn retire_fx_session(
    alloc: std.mem.Allocator,
    mutation: *oauth_session.Mutation,
    session: *const oauth_session.Session,
) !void {
    keepRetiredTeam(alloc, mutation, session);
    const result = mutation.delete(alloc) catch return error.OAuthSessionCleanupUncertain;
    if (result.local_cleanup_failed) return error.OAuthSessionCleanupUncertain;
}

/// A later sign-in, in this fx process or another, starts on the retired
/// login's team; a login without one leaves no older team behind. A failure
/// only changes which team that sign-in starts on, so it is traced, not
/// returned.
fn keepRetiredTeam(
    alloc: std.mem.Allocator,
    mutation: *oauth_session.Mutation,
    session: *const oauth_session.Session,
) void {
    if (oauth_session.hasKeepableTeam(session.team_id, session.team_slug)) {
        mutation.keepTeam(alloc, session.team_id, session.team_slug) catch |err| {
            debug_trace.logf("auth", "retired fx login team not kept err={s}", .{@errorName(err)});
            return;
        };
        debug_trace.logf("auth", "retired fx login team kept", .{});
        return;
    }
    const forgotten = mutation.forgetTeam() catch |err| {
        debug_trace.logf("auth", "kept team not forgotten reason=retired_login_has_no_team err={s}", .{@errorName(err)});
        return;
    };
    if (forgotten) debug_trace.logf("auth", "kept team forgotten reason=retired_login_has_no_team", .{});
}

pub fn sourceLabel(source: Source) []const u8 {
    return switch (source) {
        .configured => "configured provider",
        .host_managed => "host-managed credential",
        .stored_key => "stored key",
        else => "credential",
    };
}

pub fn sourceRefreshable(_: Source) bool {
    return false;
}

/// Whether a Gateway request must not carry a credential of `source`: while
/// the gateway endpoint setting is there, only the key it names, which loads
/// as `gateway_endpoint_source`, goes to the Gateway. A sign-in saved
/// meanwhile, such as a login's team, waits until the setting is removed.
pub fn gatewayEndpointRefuses(source: ?Source) bool {
    return gateway_endpoint.isSet() and source != gateway_endpoint_source;
}

/// Whether fx reads `source` again after the provider refused it with 401: a
/// source it can refresh, and the gateway endpoint's key, which the gateway's
/// owner can replace in the key file at any time.
pub fn sourceRenewsAfterRejection(source: Source) bool {
    return source == gateway_endpoint_source and gateway_endpoint.isSet() and gateway_endpoint.requestFile() == null;
}

test "credential gateway team prefers team id" {
    var credential = Credential{
        .token = try std.testing.allocator.dupe(u8, "token"),
        .source = .fx_login,
        .team_id = try std.testing.allocator.dupe(u8, "team_123"),
        .team_slug = try std.testing.allocator.dupe(u8, "vercel-labs"),
    };
    defer credential.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("team_123", credential.gatewayTeam().?);
}

test "catalog access isolates public and authenticated provider credentials" {
    const missing = catalogAccessAt(null, 0);
    try std.testing.expectEqual(CatalogPublicOnlyReason.no_credential, missing.publicOnlyReason().?);
    try std.testing.expect(missing.credentialSource() == null);
    try std.testing.expect(missing.authorizationCredential() == null);
    try std.testing.expect(missing.teamContext() == null);

    const refresh_failed = catalogAccessAfterRefreshFailure(.fx_login);
    try std.testing.expectEqual(CatalogPublicOnlyReason.credential_refresh_failed, refresh_failed.publicOnlyReason().?);
    try std.testing.expectEqual(Source.fx_login, refresh_failed.credentialSource().?);

    const chatgpt = catalogAccessForCredential(
        .chatgpt_subscription,
        "chatgpt-secret",
        "chatgpt-account",
    );
    try std.testing.expectEqual(Source.chatgpt_subscription, chatgpt.credentialSource().?);
    try std.testing.expectEqualStrings("chatgpt-secret", chatgpt.authorizationCredential().?);
    try std.testing.expect(chatgpt.teamContext() == null);
    try std.testing.expect(chatgpt.publicFallbackAfterRejection() == null);

    var grok_credential = Credential{
        .token = try std.testing.allocator.dupe(u8, "grok-secret"),
        .source = .grok_subscription,
        .account_id = try std.testing.allocator.dupe(u8, "acct_grok"),
    };
    defer grok_credential.deinit(std.testing.allocator);
    const grok = catalogAccessAt(grok_credential, 0);
    try std.testing.expectEqualStrings("acct_grok", grok.accountId().?);
    try std.testing.expect(grok.teamContext() == null);

    const rejected: CatalogAccess = .{ .public_only = .{ .authenticated_credential_rejected = .stored_key } };
    try std.testing.expectEqual(CatalogPublicOnlyReason.authenticated_credential_rejected, rejected.publicOnlyReason().?);
    try std.testing.expectEqual(Source.stored_key, rejected.credentialSource().?);
    try std.testing.expect(rejected.authorizationCredential() == null);
    try std.testing.expect(rejected.teamContext() == null);
}

test "selected fx login authorizes its team model catalog" {
    var login = Credential{
        .token = try std.testing.allocator.dupe(u8, "login-token"),
        .source = .fx_login,
        .team_id = try std.testing.allocator.dupe(u8, "team_123"),
    };
    defer login.deinit(std.testing.allocator);

    const access = catalogAccessAt(login, 0);
    try std.testing.expectEqual(Source.fx_login, access.credentialSource().?);
    try std.testing.expect(access.authorizationCredential() != null);
    try std.testing.expectEqualStrings("login-token", access.authorizationCredential().?);
    try std.testing.expectEqualStrings("team_123", access.teamContext().?);
}

test "fx login catalog access requires a fresh credential and selected team" {
    var login = Credential{
        .token = try std.testing.allocator.dupe(u8, "login-token"),
        .source = .fx_login,
        .refresh_after_ms = 10,
    };
    defer login.deinit(std.testing.allocator);

    const expired = catalogAccessAt(login, 10);
    try std.testing.expectEqual(CatalogPublicOnlyReason.fx_login_refresh_required, expired.publicOnlyReason().?);
    try std.testing.expect(expired.authorizationCredential() == null);
    try std.testing.expect(expired.teamContext() == null);

    login.refresh_after_ms = null;
    const missing_team = catalogAccessAt(login, 10);
    try std.testing.expectEqual(CatalogPublicOnlyReason.fx_login_team_required, missing_team.publicOnlyReason().?);
    try std.testing.expect(missing_team.authorizationCredential() == null);
    try std.testing.expect(missing_team.teamContext() == null);
}

test "authenticated catalog access carries source and permitted request context" {
    for ([_]Source{ .vercel_oidc_token, .ai_gateway_api_key, .stored_key }) |source| {
        var credential = Credential{
            .token = try std.testing.allocator.dupe(u8, "token"),
            .source = source,
            .team_slug = try std.testing.allocator.dupe(u8, "vercel-labs"),
        };
        defer credential.deinit(std.testing.allocator);

        const authenticated = catalogAccessAt(credential, 0);
        try std.testing.expect(authenticated.publicOnlyReason() == null);
        try std.testing.expectEqual(source, authenticated.credentialSource().?);
        try std.testing.expectEqualStrings("token", authenticated.authorizationCredential().?);
        try std.testing.expectEqualStrings("vercel-labs", authenticated.teamContext().?);

        const fallback = authenticated.publicFallbackAfterRejection().?;
        try std.testing.expectEqual(CatalogPublicOnlyReason.authenticated_credential_rejected, fallback.publicOnlyReason().?);
        try std.testing.expectEqual(source, fallback.credentialSource().?);
        try std.testing.expect(fallback.authorizationCredential() == null);
        try std.testing.expect(fallback.teamContext() == null);
        try std.testing.expect(fallback.publicFallbackAfterRejection() == null);

        const explicit = authenticated.withExplicitAuthority();
        try std.testing.expect(explicit.publicFallbackAfterRejection() == null);
    }
}

test "credential clone owns every secret and authority field independently" {
    const alloc = std.testing.allocator;
    var original = Credential{
        .token = try alloc.dupe(u8, "token"),
        .source = .fx_login,
        .account_id = try alloc.dupe(u8, "acct_1"),
        .team_id = try alloc.dupe(u8, "team_1"),
        .team_slug = try alloc.dupe(u8, "team-one"),
        .refresh_after_ms = 100,
    };
    defer original.deinit(alloc);
    var cloned = try original.clone(alloc);
    defer cloned.deinit(alloc);

    try std.testing.expectEqualStrings(original.token, cloned.token);
    try std.testing.expect(original.token.ptr != cloned.token.ptr);
    try std.testing.expectEqualStrings(original.account_id.?, cloned.account_id.?);
    try std.testing.expect(original.account_id.?.ptr != cloned.account_id.?.ptr);
    try std.testing.expectEqualStrings(original.team_id.?, cloned.team_id.?);
    try std.testing.expectEqualStrings(original.team_slug.?, cloned.team_slug.?);
    try std.testing.expectEqual(original.refresh_after_ms, cloned.refresh_after_ms);
}

const CredentialTestEnv = struct {
    alloc: std.mem.Allocator,
    map: std.process.Environ.Map,

    /// Installs exactly `entries`, so anything the resolver reads from the real
    /// environment, `HOME` included, is absent for the duration of the test.
    /// The Keychain is force-disabled: it is keyed by service and account, not
    /// by `HOME`, so without this a fixture session written under a tmp HOME
    /// migrates into the developer's real `FX_OAUTH_SESSION_V1` item and
    /// destroys their fx login.
    fn install(alloc: std.mem.Allocator, entries: []const [2][]const u8) !*CredentialTestEnv {
        const self = try alloc.create(CredentialTestEnv);
        errdefer alloc.destroy(self);
        self.* = .{
            .alloc = alloc,
            .map = std.process.Environ.Map.init(alloc),
        };
        errdefer self.map.deinit();

        try self.map.put("FX_DISABLE_KEYCHAIN", "1");
        for (entries) |entry| try self.map.put(entry[0], entry[1]);
        io_mod.setEnvironMap(&self.map);
        return self;
    }

    fn deinit(self: *CredentialTestEnv) void {
        io_mod.resetEnvironForTest();
        self.map.deinit();
        const alloc = self.alloc;
        alloc.destroy(self);
    }
};

const SecretStoreFixture = struct {
    value: ?[]const u8 = null,
    unreadable: bool = false,
    load_calls: usize = 0,
    presence_calls: usize = 0,

    fn provider(self: *@This()) host.SecretStore {
        return .{
            .context = self,
            .backend_label = "test credential store",
            .presence_fn = presence,
            .load_fn = load,
            .store_fn = store,
            .store_interactive_fn = storeInteractive,
        };
    }

    fn presence(raw_context: ?*anyopaque) host.SecretStorePresence {
        const self: *@This() = @ptrCast(@alignCast(raw_context.?));
        self.presence_calls += 1;
        if (self.unreadable) return .unavailable;
        return if (self.value == null) .missing else .present;
    }

    fn load(
        raw_context: ?*anyopaque,
        alloc: std.mem.Allocator,
    ) host.SecretStoreLoadError!?[]u8 {
        const self: *@This() = @ptrCast(@alignCast(raw_context.?));
        self.load_calls += 1;
        if (self.unreadable) return error.StoredKeyUnreadable;
        const value = self.value orelse return null;
        return try alloc.dupe(u8, value);
    }

    fn store(
        _: ?*anyopaque,
        _: std.mem.Allocator,
        _: []const u8,
    ) host.SecretStoreWriteError!void {
        return error.StoredKeyWriteFailed;
    }

    fn storeInteractive(
        _: ?*anyopaque,
    ) host.SecretStoreWriteError!bool {
        return false;
    }
};

test "a remembered choice that no longer resolves never crosses to precedence" {
    const alloc = std.testing.allocator;
    const env = try CredentialTestEnv.install(alloc, &.{
        .{ "AI_GATEWAY_API_KEY", "api-key" },
    });
    defer env.deinit();

    // fx_login is an explicit authority choice. Its absence must not authorize
    // an environment key from a different billing or team boundary.
    var resolution = try resolvePreferring(alloc, oauth_transport.unavailable_provider, host.unavailable_secret_store, .refresh_if_needed, .fx_login);
    defer if (resolution.credential) |*credential| credential.deinit(alloc);
    try std.testing.expect(resolution.credential == null);
}

test "stored key existence never loads secret bytes" {
    const alloc = std.testing.allocator;
    const env = try CredentialTestEnv.install(alloc, &.{});
    defer env.deinit();
    var store_fixture = SecretStoreFixture{ .value = "presence-only-secret" };

    try std.testing.expect(try sourceExists(
        alloc,
        store_fixture.provider(),
        .stored_key,
    ));
    try std.testing.expectEqual(@as(usize, 0), store_fixture.load_calls);
    try std.testing.expectEqual(@as(usize, 1), store_fixture.presence_calls);
}

const Subscription = enum { codex, grok };

test "fleet profile refuses retired provider login resolution before reading credentials" {
    const alloc = std.testing.allocator;
    for ([_]model_provider.ProviderId{ .google, .codex, .grok }) |provider| {
        const resolution = try resolveForProvider(alloc, oauth_transport.unavailable_provider, host.unavailable_secret_store, .refresh_if_needed, provider, null);
        try std.testing.expect(resolution.credential == null);
        try std.testing.expectEqual(@as(anyerror, error.FleetProviderUnavailable), resolution.failure.?.err);
        try std.testing.expect(!savedCredentialMayExist(host.unavailable_secret_store, provider, null));
    }
    for ([_]Source{ .vercel_oidc_token, .ai_gateway_api_key, .fx_login, .chatgpt_subscription, .grok_subscription, .gemini_api_key, .google_subscription }) |source| {
        try std.testing.expect(try loadSource(alloc, oauth_transport.unavailable_provider, host.unavailable_secret_store, source) == null);
        try std.testing.expect(!try sourceExists(alloc, host.unavailable_secret_store, source));
        try std.testing.expectEqual(host.SecretStorePresence.missing, sourcePresence(host.unavailable_secret_store, source));
    }
    try std.testing.expect(!sourceRefreshable(.fx_login));
    try std.testing.expect(!sourceRefreshable(.chatgpt_subscription));
    try std.testing.expect(!sourceRefreshable(.grok_subscription));
    try std.testing.expect(!sourceRefreshable(.google_subscription));
}
