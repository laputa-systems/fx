//! A session's sink: every fact a host saves about a session, and every read
//! of what was saved, goes through it. The calls name facts, not storage
//! steps. A fact that a later step depends on, such as the tools a turn is
//! about to run, returns an `Unstored` mark, and the caller passes it to
//! `store` before that step.
//!
//! The sink has the native session log (`tests/tla/session_manager/system-design.md`
//! D63). `src/acp` reaches the session log only through here (the tests at the
//! end of this file).

const std = @import("std");
const types = @import("../shared/types.zig");
const session_usage = @import("../session_usage/session_usage.zig");
const session_adapter = @import("session_adapter.zig");
const session_codec = @import("session_codec.zig");
const session_child_store = @import("session_child_store.zig");
const tool_call_identities = @import("../mcp/tool_call_identities.zig");
const debug_trace = @import("../shared/debug_trace.zig");
const model_provider = @import("../config/model_provider.zig");
const test_providers = @import("../shared/test_providers.zig");

const Allocator = std.mem.Allocator;
const Session = session_adapter.Session;

/// A fact that a later step depends on, written but perhaps not stored yet.
/// The caller passes it to `store` before that step, after it released the
/// session's write lock, and Zig refuses to leave it unused (a test below
/// refuses `_ =` of it too).
pub const Unstored = union(enum) {
    /// The session log has written the fact before its call returns, and a
    /// process that dies keeps what it wrote.
    stored,

    /// The later of two marks, the one whose store covers both. Both come
    /// from the same store.
    pub fn later(a: ?Unstored, b: ?Unstored) ?Unstored {
        const first = a orelse return b;
        const second = b orelse return first;
        return switch (first) {
            .stored => second,
        };
    }
};

/// A kind of fact that a store may keep.
pub const Fact = enum {
    /// The turn: it opens before the model is asked, and its end is kept.
    turns,
    /// The calls a turn is about to run, before they run, and the open
    /// turn's other pieces as they finish (`turnProgress`).
    turn_pieces,
    /// The record of each model request, which a crash or a close continues
    /// that request from (`requestRecord`, `interruptedRequest`).
    request_records,
    /// The saved history, which a read visits turn by turn
    /// (`visitHistoryWithHeld`).
    saved_history,
    /// Each reply's usage.
    usage,
    /// A prompt's images, kept once by name.
    prompt_images,
    /// The workspace's state at each step of a turn.
    workspace_captures,
    /// The session's preferences: provider, model, effort, and modes.
    preferences,
    /// The inputs the host accepted, and those it took back.
    inputs,
    /// The session's title, which the person may choose (`rename`).
    title,
};

/// The native session log store, in `home` or the environment's fx home, or
/// null when it does not open.
pub fn openLogStore(alloc: Allocator, home: ?[]const u8) ?session_adapter.Store {
    return (if (home) |path|
        session_adapter.Store.open(alloc, path)
    else
        session_adapter.Store.openFromEnv(alloc)) catch |err| {
        debug_trace.logf("acp", "event=sessions_v2_store_unavailable err={s}", .{@errorName(err)});
        return null;
    };
}

/// The session's provider, model, and speeds, each with where it came from,
/// and the time. A preference is kept only when it is the session's own
/// choice (`session_codec.runChoices`), so an environment value, which
/// applies to every run of the process, is never kept.
pub const LiveSession = struct {
    /// The provider the session runs on: what it saved, or the
    /// environment's.
    provider: session_codec.Sourced(model_provider.ProviderId),
    model: session_codec.Sourced([]const u8),
    effort: session_codec.Sourced(types.ReasoningEffort),
    fast_mode: session_codec.Sourced(bool),
    ultrafast_mode: session_codec.Sourced(bool),
    now_ms: i64,
};

/// A preference the client chose for the session (`preferenceChosen`).
pub const PreferenceChange = union(enum) {
    /// A provider, with the model the session runs on it.
    provider: struct { id: model_provider.ProviderId, model: []const u8 },
    model: []const u8,
    effort: types.ReasoningEffort,
    fast_mode: bool,
    ultrafast_mode: bool,
};

pub const SessionSink = union(enum) {
    /// No store keeps the session: a session that only memory keeps.
    none,
    /// The native session log. The sink owns it: `close` closes it.
    v2: *Session,

    /// The sink of a session that `maybe_log` keeps, or `.none` with no
    /// log.
    pub fn ofLog(maybe_log: ?*Session) SessionSink {
        const log = maybe_log orelse return .none;
        return .{ .v2 = log };
    }

    /// A new session in the native session log of `log_store`, first written
    /// with `seed`, as its sink, which owns the log.
    pub fn createLog(alloc: Allocator, log_store: *session_adapter.Store, workspace: []const u8, host: session_adapter.Host, seed: session_adapter.Seed) !SessionSink {
        return .{ .v2 = try Session.create(alloc, log_store, workspace, host, seed) };
    }

    /// The session `session_id` from the native session log of `log_store`, as
    /// its sink, which owns the log, on one try of the writer lock
    /// (`Session.resumeSessionWithoutWaiting`).
    pub fn openLog(alloc: Allocator, log_store: *session_adapter.Store, session_id: []const u8, workspace: []const u8, host: session_adapter.Host) !SessionSink {
        return .{ .v2 = try Session.resumeSessionWithoutWaiting(alloc, log_store, .{ .id = session_id }, workspace, host) };
    }

    /// Whether the store keeps facts of `fact`'s kind. A fact of a kind it
    /// does not keep is not written.
    pub fn keeps(self: SessionSink, fact: Fact) bool {
        return switch (self) {
            .none => false,
            .v2 => switch (fact) {
                .turns, .turn_pieces, .request_records, .saved_history, .usage, .prompt_images, .workspace_captures, .preferences, .inputs, .title => true,
            },
        };
    }

    /// Whether a store keeps the session. A session takes one store, once.
    pub fn hasStore(self: SessionSink) bool {
        return switch (self) {
            .none => false,
            .v2 => true,
        };
    }

    /// The id the store gave the session, or null when it gave none.
    pub fn id(self: SessionSink) ?[]const u8 {
        return switch (self) {
            .none => null,
            .v2 => |log| log.id(),
        };
    }

    /// The session's id for a trace line.
    pub fn traceId(self: SessionSink) []const u8 {
        return switch (self) {
            .none => "none",
            .v2 => |log| log.id(),
        };
    }

    /// Ends the session's hold on its store.
    pub fn close(self: SessionSink) void {
        switch (self) {
            .none => {},
            .v2 => |log| log.close(),
        }
    }

    /// Waits until the store holds `mark` and every fact before it. The
    /// caller does not hold the session's write lock.
    pub fn store(_: SessionSink, mark: Unstored) !void {
        switch (mark) {
            .stored => {},
        }
    }

    // -- the turn -----------------------------------------------------------

    /// The turn opens, before the model is asked, so a full store refuses
    /// the prompt before anything runs.
    pub fn openTurn(self: SessionSink) !void {
        switch (self) {
            .none => {},
            .v2 => |log| try log.beginTurn(),
        }
    }

    /// The calls a turn is about to run, and the text of the message that
    /// issued them (`turnProgress`).
    pub const Running = struct {
        calls: []const types.ToolCall = &.{},
        assistant: ?[]const u8 = null,
    };

    /// The pieces of the open turn that finished so far and the calls that
    /// run now, with the record for the send that follows: the calls'
    /// intent is a fact their effects depend on.
    pub fn turnProgress(
        self: SessionSink,
        user: types.UserTurn,
        execution: types.ExecutionMemory,
        saved_execution: ?types.ExecutionMemory,
        running: Running,
        record: types.RecoveryRecordWrite,
    ) !Unstored {
        switch (self) {
            .none => {},
            .v2 => |log| try log.appendProgressWithRecord(user, execution, saved_execution, .{ .calls = running.calls, .assistant = running.assistant }, record),
        }
        return .stored;
    }

    /// The recovery record of the send that comes next, or its removal.
    /// Null when the store kept nothing.
    pub fn requestRecord(self: SessionSink, record: types.RecoveryRecordWrite) !?Unstored {
        return switch (self) {
            .none => null,
            .v2 => |log| if (try log.saveRecovery(record)) .stored else null,
        };
    }

    /// The next turn continues the turn that stopped before it, whose
    /// execution `base` holds, after `crashes` abrupt deaths; null continues
    /// nothing. The crash count is a fact every later step depends on. The
    /// caller holds the session's write lock.
    pub fn continueTurn(self: SessionSink, base: ?*const types.ExecutionMemory, crashes: u8) !Unstored {
        switch (self) {
            .none => {},
            .v2 => |log| log.setContinuesYielded(base, crashes),
        }
        return .stored;
    }

    /// The person cancelled the open turn: the store marks it cancelling
    /// before fx says it is cancelled (D108). For the session log, the host
    /// asked for the turn's mark in the record `watchTurns` gave it, and this
    /// wakes the cancel marker, which marks that turn's log turn. The caller
    /// holds the session's write lock.
    pub fn turnCancelling(self: SessionSink) !void {
        switch (self) {
            .none, .v2 => session_adapter.wakeCancelMarker(),
        }
    }

    /// Gives the store the host's record of its turns' cancels
    /// (`turnCancelling`, `Session.watchTurns`). `marks` outlives the session.
    pub fn watchTurns(self: SessionSink, marks: *session_adapter.TurnMarks) void {
        switch (self) {
            .none => {},
            .v2 => |log| log.watchTurns(marks),
        }
    }

    /// The writes that come from now on are host turn `turn`'s
    /// (`Session.turnBegins`).
    pub fn turnBegins(self: SessionSink, turn: u64) void {
        switch (self) {
            .none => {},
            .v2 => |log| log.turnBegins(turn),
        }
    }

    /// Readies a turn's commit: what the store needs from `turn` first.
    pub fn prepareTurn(self: SessionSink, turn: *types.HistoryTurn) !void {
        switch (self) {
            .none => {},
            .v2 => |log| try log.prepareTurn(turn),
        }
    }

    /// The turn ended as `turn` says.
    pub fn commitTurn(self: SessionSink, turn: types.HistoryTurn, language: types.ConversationLanguage) !void {
        switch (self) {
            .none => {},
            .v2 => |log| try log.commitTurn(turn, language),
        }
    }

    /// `commitTurn`, with the workspace captures the turn took.
    pub fn commitTurnWithCaptures(self: SessionSink, turn: types.HistoryTurn, language: types.ConversationLanguage, capture: Session.CaptureTurn) !void {
        switch (self) {
            .none => {},
            .v2 => |log| try log.commitTurnWithCaptures(turn, language, capture),
        }
    }

    /// Whether a commit that failed with `err` may still have reached the
    /// store, so the caller keeps what the commit named.
    pub fn writeMayHaveLanded(self: SessionSink, err: anyerror) bool {
        return switch (self) {
            .none => false,
            .v2 => session_adapter.writeMayHaveLanded(err),
        };
    }

    /// The history was compacted: it now starts with `summary`.
    pub fn commitCompaction(
        self: SessionSink,
        summary: types.CompactedSummaryHistoryTurn,
        active_prefix: bool,
        retained_from: ?types.ContextHistoryCut,
    ) !void {
        switch (self) {
            .none => {},
            .v2 => |log| try log.commitCompaction(summary, active_prefix, retained_from),
        }
    }

    /// The open turn is dropped, for `reason`: a host left it out.
    pub fn dropOpenTurn(self: SessionSink, reason: []const u8) !void {
        switch (self) {
            .none => {},
            .v2 => |log| try log.dropOpenTurn(reason),
        }
    }

    /// A continued turn failed before it wrote anything of its own.
    pub fn endFailedContinuation(self: SessionSink) void {
        switch (self) {
            .none => {},
            .v2 => |log| log.endFailedContinuation(),
        }
    }

    /// The request a crash or a close left unfinished, to continue, or
    /// null when there is none.
    pub fn interruptedRequest(self: SessionSink) !?Session.InterruptedRequest {
        return switch (self) {
            .none => null,
            .v2 => |log| try log.interruptedRequest(),
        };
    }

    // -- the session's facts ------------------------------------------------

    /// A reply's usage, and who billed it.
    pub fn replyUsage(self: SessionSink, reply: session_usage.Reply) !void {
        switch (self) {
            .none => {},
            .v2 => |log| try log.recordUsage(reply),
        }
    }

    /// Every line written so far, on disk. The other stores keep their own
    /// commit points.
    pub fn syncWritten(self: SessionSink) !void {
        switch (self) {
            .none => {},
            .v2 => |log| try log.syncWritten(),
        }
    }

    /// The status a model request's recovery shows.
    pub fn routeRecoveryStatus(self: SessionSink, status: types.RouteRecoveryStatus) !void {
        switch (self) {
            .none => {},
            .v2 => |log| try log.saveModelRecovery(status),
        }
    }

    /// A prompt's images, which the store keeps once by name.
    pub fn promptImages(self: SessionSink, alloc: Allocator, images: []types.ImageAttachment) !void {
        switch (self) {
            .none => {},
            .v2 => |log| try log.savePromptImages(alloc, images),
        }
    }

    /// The title fx generated for the session, for `history`. Whether the
    /// store took it, which it does only while no title is set.
    pub fn generatedTitle(self: SessionSink, history: []const types.HistoryTurn, title: []const u8) !bool {
        return switch (self) {
            .none => false,
            .v2 => |log| try log.installGeneratedTitle(history, title),
        };
    }

    /// A title the person chose. A generated title never replaces it.
    pub fn rename(self: SessionSink, title: []const u8) !void {
        switch (self) {
            .none => return error.SessionPersistenceUnavailable,
            .v2 => |log| try log.rename(title),
        }
    }

    /// The client's own system prompt for the session.
    pub fn clientSystemPrompt(self: SessionSink, text: []const u8) !void {
        switch (self) {
            .none => {},
            .v2 => |log| try log.setClientPrompt(text),
        }
    }

    /// The client's system prompt as the store keeps it, owned by `alloc`,
    /// or null when it has none.
    pub fn savedClientPrompt(self: SessionSink, alloc: Allocator) !?[]u8 {
        return switch (self) {
            .none => null,
            .v2 => |log| try log.clientPrompt(alloc),
        };
    }

    /// The session's preferences changed to `preferences`.
    pub fn preferencesChanged(self: SessionSink, preferences: session_codec.DurableSessionPreferences) !void {
        switch (self) {
            .none => {},
            .v2 => |log| try log.setPreferences(preferences),
        }
    }

    /// The session's preferences as the store keeps them, owned by `alloc`.
    pub fn currentPreferences(self: SessionSink, alloc: Allocator) !session_codec.DurableSessionPreferences {
        return switch (self) {
            .none => error.SessionPersistenceUnavailable,
            .v2 => |log| try log.currentPreferences(alloc),
        };
    }

    /// The client chose `change` for the session, which runs as `live`
    /// before it, and the store keeps it as the session's own choice: the
    /// session log writes it over the preferences it keeps, and keeps no value
    /// of `live` that is not the session's own, such as the environment's
    /// model (`session_codec.runChoices`). The caller holds the session's
    /// write lock and sets the live value only once this returns.
    pub fn preferenceChosen(
        self: SessionSink,
        alloc: Allocator,
        live: LiveSession,
        change: PreferenceChange,
    ) !void {
        switch (self) {
            .none => return error.SessionPersistenceUnavailable,
            .v2 => |log| {
                var stored = try log.currentPreferences(alloc);
                defer stored.deinit(alloc);
                // Each change writes only its own field of what the log
                // keeps, and a model only as the pair that runs: with the
                // provider the session runs on, when that provider is the
                // session's own and not the environment's. A speed writes
                // both speeds, as one fact (`withSpeedChoice`).
                var next = stored;
                switch (change) {
                    .provider => |chosen| {
                        next.provider = chosen.id;
                        next.model = @constCast(chosen.model);
                    },
                    .model => |model| next = stored.withRunChoices(session_codec.runChoices(.{
                        .provider = live.provider,
                        .model = .{ .value = model, .source = .flag },
                    })),
                    .effort => |effort| next.effort = effort,
                    .fast_mode => |fast| next = stored.withSpeedChoice(.{ .fast_mode = fast }),
                    .ultrafast_mode => |ultrafast| next = stored.withSpeedChoice(.{ .ultrafast_mode = ultrafast }),
                }
                try log.setPreferences(next);
            },
        }
    }

    // -- inputs -------------------------------------------------------------

    /// The host accepted `text` as an input. The session log numbers it and
    /// returns its number.
    pub fn inputAccepted(self: SessionSink, text: []const u8) !u64 {
        return switch (self) {
            .none => error.SessionPersistenceUnavailable,
            .v2 => |log| try log.recordInputAccepted(text),
        };
    }

    /// The host took back the input numbered `number`.
    pub fn inputWithdrawn(self: SessionSink, number: u64) !void {
        switch (self) {
            .none => {},
            .v2 => |log| try log.recordInputWithdrawn(number),
        }
    }

    /// The host took back each numbered input in `ids`.
    pub fn inputsWithdrawn(self: SessionSink, ids: []const u64) !void {
        switch (self) {
            .none => {},
            .v2 => |log| try log.recordInputsWithdrawn(ids),
        }
    }

    /// Reads the numbered pending inputs page by page, or null when nothing
    /// keeps them.
    pub fn pendingInputsReader(self: SessionSink) ?session_adapter.PendingInputsReader {
        return switch (self) {
            .none => null,
            .v2 => |log| log.pendingInputsReader(),
        };
    }

    // -- reads --------------------------------------------------------------

    /// Visits the saved history, oldest turn first. When a damaged line
    /// stops the read, the turns of `held`, the history in memory, that come
    /// after it follow, and it returns true
    /// (`session_adapter.Session.visitHistoryWithHeld`).
    pub fn visitHistoryWithHeld(self: SessionSink, alloc: Allocator, held: []const types.HistoryTurn, visitor: anytype) !bool {
        return switch (self) {
            .none => error.SessionPersistenceUnavailable,
            .v2 => |log| try log.visitHistoryWithHeld(alloc, held, visitor),
        };
    }

    // -- history pages (`src/acp/history_pages.zig`) ------------------------

    /// Whether the store reads its history back a page at a time.
    pub fn readsHistoryPages(self: SessionSink) bool {
        return switch (self) {
            .none => false,
            .v2 => true,
        };
    }

    /// Where the history page that ends before `before`, or at the newest
    /// line when null, begins.
    pub fn historyPageStart(self: SessionSink, before: ?session_adapter.LogCursor) !Session.PageStart {
        return switch (self) {
            .none => error.SessionPersistenceUnavailable,
            .v2 => |log| try log.historyPageStart(before),
        };
    }

    /// Whether `at` is a line a history page can begin at.
    pub fn isHistoryPageStart(self: SessionSink, at: session_adapter.LogCursor) !bool {
        return switch (self) {
            .none => error.SessionPersistenceUnavailable,
            .v2 => |log| try log.isHistoryPageStart(at),
        };
    }

    /// Visits the saved history from `from`, or from the start when null, up
    /// to the line at `stop_offset`. Returns whether a damaged line stopped
    /// it first.
    pub fn visitHistoryRange(self: SessionSink, alloc: Allocator, from: ?session_adapter.LogCursor, stop_offset: ?u64, visitor: anytype) !bool {
        return switch (self) {
            .none => error.SessionPersistenceUnavailable,
            .v2 => |log| try log.visitHistoryRange(alloc, from, stop_offset, visitor),
        };
    }

    /// The newest line, where a paged load's pages end: none yet for a new
    /// session no turn has written, or damaged when it can't be read.
    pub fn historyEnd(self: SessionSink) !Session.HistoryEnd {
        return switch (self) {
            .none => error.SessionPersistenceUnavailable,
            .v2 => |log| try log.historyEnd(),
        };
    }

    /// Whether the line `at` names is still there, with its seq.
    pub fn hasHistoryLine(self: SessionSink, at: session_adapter.LogCursor) !bool {
        return switch (self) {
            .none => error.SessionPersistenceUnavailable,
            .v2 => |log| try log.hasHistoryLine(at),
        };
    }

    /// What the store says of the session, or null when nothing keeps it.
    pub fn info(self: SessionSink, alloc: Allocator) !?Session.Info {
        return switch (self) {
            .none => null,
            .v2 => |log| try log.info(alloc),
        };
    }

    /// The session as a reopen restores it.
    pub fn durableState(self: SessionSink, alloc: Allocator, workspace: []const u8) !session_adapter.Resumed {
        return switch (self) {
            .none => error.SessionPersistenceUnavailable,
            .v2 => |log| try log.durableState(alloc, workspace),
        };
    }

    /// The capability that lets the session's children and artifacts reach
    /// its folder.
    pub fn childCapability(self: SessionSink) !*session_child_store.SessionChildCapability {
        return switch (self) {
            .none => error.SessionPersistenceUnavailable,
            .v2 => |log| try log.childCapability(),
        };
    }

    // -- what other modules keep in the store -------------------------------

    /// The tool identities shown for replay, as the store keeps them (D46),
    /// owned by `alloc`; empty when it keeps none.
    pub fn restoreToolIdentities(self: SessionSink, alloc: Allocator) Allocator.Error!tool_call_identities.Record {
        return switch (self) {
            .none => .{},
            .v2 => |log| try tool_call_identities.restore(alloc, log),
        };
    }

    /// Where the tool identities shown for replay are kept (D46).
    pub fn toolIdentityTarget(self: SessionSink) tool_call_identities.Target {
        return switch (self) {
            .none => .none,
            .v2 => |log| .{ .v2 = log },
        };
    }

    /// The log a workspace capture writes into, or null when the store
    /// keeps no captures.
    pub fn captureLog(self: SessionSink) ?*Session {
        return switch (self) {
            .none => null,
            .v2 => |log| log,
        };
    }

    /// The log that keeps the session's subagents (D22), or null when the
    /// store keeps none.
    pub fn childLog(self: SessionSink) ?*Session {
        return switch (self) {
            .none => null,
            .v2 => |log| log,
        };
    }
};

test "a session log keeps each preference the client chose, and never the environment's model or provider beside it" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const home = try @import("../shared/io.zig").dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(home);
    var store = try session_adapter.Store.open(alloc, home);
    defer store.deinit(alloc);
    var settings_model = "openai/settings-model".*;
    const omlx = try test_providers.omlxBound();
    const openrouter = try test_providers.openrouterBound();
    const sink = try SessionSink.createLog(alloc, &store, "/w", .acp, .{
        .preferences = .{ .provider = omlx, .model = &settings_model, .effort = .auto, .fast_mode = false },
        .language = types.ConversationLanguage.default(),
        .permission_state = .{},
    });
    defer sink.close();
    const Kept = struct {
        fn expect(log: SessionSink, provider: model_provider.ProviderId, model: []const u8, effort: types.ReasoningEffort) !void {
            var kept = try log.currentPreferences(std.testing.allocator);
            defer kept.deinit(std.testing.allocator);
            try std.testing.expect(kept.provider.eql(provider));
            try std.testing.expectEqualStrings(model, kept.model);
            try std.testing.expect(kept.effort.eql(effort));
        }
    };
    // The session runs on FX_MODEL, which an effort change does not keep.
    var live: LiveSession = .{
        .provider = .{ .value = omlx, .source = .session },
        .model = .{ .value = "openai/env-model", .source = .env },
        .effort = .{ .value = .auto, .source = .session },
        .fast_mode = .{ .value = false, .source = .session },
        .ultrafast_mode = .{ .value = false, .source = .session },
        .now_ms = 1,
    };
    try sink.preferenceChosen(alloc, live, .{ .effort = .literal("high") });
    try Kept.expect(sink, omlx, "openai/settings-model", .literal("high"));
    // A model the client picks on the session's own provider is kept.
    try sink.preferenceChosen(alloc, live, .{ .model = "openai/picked" });
    try Kept.expect(sink, omlx, "openai/picked", .literal("high"));
    // On FX_PROVIDER's provider it is not: the log keeps the pair it had.
    live.provider = .{ .value = openrouter, .source = .env };
    try sink.preferenceChosen(alloc, live, .{ .model = "gpt-env-provider" });
    try Kept.expect(sink, omlx, "openai/picked", .literal("high"));
    // A provider the client picks is kept with its model.
    try sink.preferenceChosen(alloc, live, .{ .provider = .{ .id = openrouter, .model = "gpt-chosen" } });
    try Kept.expect(sink, openrouter, "gpt-chosen", .literal("high"));
}

test "a session log keeps Fast and Ultrafast as their own field, and never the environment's model beside them" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const home = try @import("../shared/io.zig").dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(home);
    var store = try session_adapter.Store.open(alloc, home);
    defer store.deinit(alloc);
    var settings_model = "openai/settings-model".*;
    const sink = try SessionSink.createLog(alloc, &store, "/w", .acp, .{
        .preferences = .{ .model = &settings_model, .effort = .auto, .fast_mode = false },
        .language = types.ConversationLanguage.default(),
        .permission_state = .{},
    });
    defer sink.close();
    // The session runs on FX_MODEL, with an effort the log does not keep.
    const live: LiveSession = .{
        .provider = .{ .value = .gateway, .source = .session },
        .model = .{ .value = "openai/env-model", .source = .env },
        .effort = .{ .value = .literal("high"), .source = .session },
        .fast_mode = .{ .value = false, .source = .session },
        .ultrafast_mode = .{ .value = false, .source = .session },
        .now_ms = 1,
    };
    try sink.preferenceChosen(alloc, live, .{ .fast_mode = true });
    {
        var kept = try sink.currentPreferences(alloc);
        defer kept.deinit(alloc);
        try std.testing.expectEqualStrings("openai/settings-model", kept.model);
        try std.testing.expect(kept.effort.eql(.auto));
        try std.testing.expect(kept.fast_mode);
    }
    try sink.preferenceChosen(alloc, live, .{ .ultrafast_mode = true });
    var kept = try sink.currentPreferences(alloc);
    defer kept.deinit(alloc);
    try std.testing.expectEqualStrings("openai/settings-model", kept.model);
    try std.testing.expect(kept.effort.eql(.auto));
    try std.testing.expect(kept.ultrafast_mode);
}

test "the later of two marks is the one whose store covers both" {
    try std.testing.expectEqual(@as(?Unstored, null), Unstored.later(null, null));
    try std.testing.expectEqual(@as(?Unstored, .stored), Unstored.later(.stored, null));
}

/// The lines of `source` above its top-level tests that name a field `.v2`:
/// a read, a write or its address. A struct literal that sets the field
/// (`.{ .v2 = log }`) makes a sink, so it is not counted. Zig's own parser
/// reads the file, so a test between two functions is skipped and a
/// comment is never counted.
fn namedLogFields(alloc: Allocator, source: [:0]const u8, found: *std.ArrayList(usize)) !void {
    var tree = try std.zig.Ast.parse(alloc, source, .{ .mode = .zig });
    defer tree.deinit(alloc);
    for (tree.rootDecls()) |decl| {
        if (tree.nodeTag(decl) == .test_decl) continue;
        var token = tree.firstToken(decl);
        while (token < tree.lastToken(decl)) : (token += 1) {
            if (tree.tokenTag(token) != .period or tree.tokenTag(token + 1) != .identifier) continue;
            if (!std.mem.eql(u8, tree.tokenSlice(token + 1), "v2")) continue;
            if (setsLiteralField(tree, token)) continue;
            try found.append(alloc, tree.tokenLocation(0, token).line + 1);
        }
    }
}

/// Whether the field name at `period` is set in a struct literal: it opens
/// the literal or follows a comma in it, and `=` follows it.
fn setsLiteralField(tree: std.zig.Ast, period: std.zig.Ast.TokenIndex) bool {
    if (period == 0 or tree.tokenTag(period + 2) != .equal) return false;
    return switch (tree.tokenTag(period - 1)) {
        .l_brace, .comma => true,
        else => false,
    };
}

test "a field named v2 is found above the tests when it is read, written or taken, but not in a literal that sets it" {
    const alloc = std.testing.allocator;
    var found: std.ArrayList(usize) = .empty;
    defer found.deinit(alloc);
    try namedLogFields(alloc,
        \\fn a(s: anytype) void {
        \\    s.sink.v2.close();
        \\    // s.v2.close();
        \\    _ = .{ .v2 = s };
        \\    _ = .{ .id = 1, .v2 = s };
        \\}
        \\test "x" {
        \\    s.v2.close();
        \\}
        \\fn b(s: anytype, other: anytype) void {
        \\    if (s.v2) |log| log.close();
        \\    s.sink.v2 = other;
        \\    const held = &s.sink.v2;
        \\    _ = held;
        \\    s.sink = .{
        \\        .v2 = other,
        \\    };
        \\}
    , &found);
    try std.testing.expectEqualSlices(usize, &.{ 2, 11, 12, 13 }, found.items);
}

/// Calls `visit` with each Zig file under `sub_path` of the source tree, in
/// its folders too, and returns how many it visited. Set by `zig build test`.
fn visitSources(alloc: Allocator, sub_path: []const u8, context: anytype, comptime visit: fn (@TypeOf(context), []const u8, [:0]const u8) anyerror!void) !usize {
    const root = @import("test_paths").source_root;
    const io = std.testing.io;
    var src = try std.Io.Dir.cwd().openDir(io, root, .{});
    defer src.close(io);
    var dir = try src.openDir(io, sub_path, .{ .iterate = true });
    defer dir.close(io);
    var walker = try dir.walk(alloc);
    defer walker.deinit();
    var visited: usize = 0;
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.path, ".zig")) continue;
        const source = try dir.readFileAllocOptions(io, entry.path, alloc, .limited(16 << 20), .of(u8), 0);
        defer alloc.free(source);
        try visit(context, entry.path, source);
        visited += 1;
    }
    return visited;
}

const LogFieldCheck = struct {
    alloc: Allocator,
    found: *std.ArrayList(usize),

    fn visit(self: LogFieldCheck, path: []const u8, source: [:0]const u8) !void {
        self.found.clearRetainingCapacity();
        try namedLogFields(self.alloc, source, self.found);
        for (self.found.items) |line| std.debug.print("src/acp/{s}:{d} reaches the session log past the sink; call SessionSink instead\n", .{ path, line });
        if (self.found.items.len != 0) return error.BoundaryViolation;
    }
};

test "src/acp reaches the session log only through the sink" {
    const alloc = std.testing.allocator;
    var found: std.ArrayList(usize) = .empty;
    defer found.deinit(alloc);
    const checked = try visitSources(alloc, "acp", LogFieldCheck{ .alloc = alloc, .found = &found }, LogFieldCheck.visit);
    try std.testing.expect(checked > 10);
}

fn isOneOf(name: []const u8, names: []const []const u8) bool {
    for (names) |candidate| if (std.mem.eql(u8, name, candidate)) return true;
    return false;
}

/// The calls that return an `Unstored` mark.
const marking_calls = [_][]const u8{ "continueTurn", "turnProgress", "requestRecord" };

/// The lines of `source` that discard a mark: `_ =` before a call of
/// `marking_calls` in the same statement.
fn droppedMarks(alloc: Allocator, source: [:0]const u8, found: *std.ArrayList(usize)) !void {
    var tokens = std.zig.Tokenizer.init(source);
    var discarding: ?usize = null;
    var previous: std.zig.Token.Tag = .invalid;
    var previous_was_underscore = false;
    while (true) {
        const token = tokens.next();
        switch (token.tag) {
            .eof => return,
            .semicolon => discarding = null,
            .equal => if (previous_was_underscore) {
                discarding = std.mem.count(u8, source[0..token.loc.start], "\n") + 1;
            },
            .identifier => if (discarding) |line| {
                if (previous == .period and isOneOf(source[token.loc.start..token.loc.end], &marking_calls)) {
                    try found.append(alloc, line);
                    discarding = null;
                }
            },
            else => {},
        }
        previous_was_underscore = token.tag == .identifier and std.mem.eql(u8, source[token.loc.start..token.loc.end], "_");
        previous = token.tag;
    }
}

test "a dropped mark is found, over lines too, but not a kept one" {
    const alloc = std.testing.allocator;
    var found: std.ArrayList(usize) = .empty;
    defer found.deinit(alloc);
    try droppedMarks(alloc,
        \\fn a(j: anytype, sink: anytype) !void {
        \\    _ = try sink.requestRecord(record);
        \\    const mark = try sink.continueTurn(null, 0);
        \\    _ = mark;
        \\    _ = try sink
        \\        .turnProgress(user, execution, null, running, record);
        \\    _ = try sink.continueTurn(null, 1);
        \\    // _ = try sink.requestRecord(record);
        \\    _ = "_ = sink.turnProgress(";
        \\}
    , &found);
    try std.testing.expectEqualSlices(usize, &.{ 2, 5, 7 }, found.items);
}

const DroppedMarkCheck = struct {
    alloc: Allocator,
    folder: []const u8,
    found: *std.ArrayList(usize),

    fn visit(self: DroppedMarkCheck, path: []const u8, source: [:0]const u8) !void {
        self.found.clearRetainingCapacity();
        try droppedMarks(self.alloc, source, self.found);
        for (self.found.items) |line| std.debug.print("src/{s}/{s}:{d} drops a mark without storing it\n", .{ self.folder, path, line });
        if (self.found.items.len != 0) return error.TestUnexpectedResult;
    }
};

test "no caller drops a store's mark without storing it" {
    // A mark reaches `SessionSink.store` (`Unstored`). Zig refuses an unused
    // result; this refuses the explicit discard.
    const alloc = std.testing.allocator;
    var found: std.ArrayList(usize) = .empty;
    defer found.deinit(alloc);
    for ([_][]const u8{ "acp", "core/session", "core/agent/runtime" }) |folder| {
        const checked = try visitSources(alloc, folder, DroppedMarkCheck{ .alloc = alloc, .folder = folder, .found = &found }, DroppedMarkCheck.visit);
        try std.testing.expect(checked > 3);
    }
}

/// The lines of `source` that import a file under `src/acp/`, other than
/// for its JSON string writer alone (`@import("../../acp/jsonrpc.zig").writeJsonStr`,
/// as `src/core/app/crash_panic.zig` takes it). Zig's own tokenizer reads
/// the file, so a comment or a string is never counted.
fn acpImports(alloc: Allocator, source: [:0]const u8, found: *std.ArrayList(usize)) !void {
    var tokens: std.ArrayList(std.zig.Token) = .empty;
    defer tokens.deinit(alloc);
    var tokenizer = std.zig.Tokenizer.init(source);
    while (true) {
        const token = tokenizer.next();
        try tokens.append(alloc, token);
        if (token.tag == .eof) break;
    }
    const all = tokens.items;
    for (all, 0..) |token, index| {
        if (token.tag != .builtin or !std.mem.eql(u8, source[token.loc.start..token.loc.end], "@import")) continue;
        if (index + 2 >= all.len or all[index + 1].tag != .l_paren or all[index + 2].tag != .string_literal) continue;
        const path = source[all[index + 2].loc.start..all[index + 2].loc.end];
        if (std.mem.find(u8, path, "acp/") == null) continue;
        const writer_alone = std.mem.endsWith(u8, path, "/acp/jsonrpc.zig\"") and index + 5 < all.len and
            all[index + 3].tag == .r_paren and all[index + 4].tag == .period and all[index + 5].tag == .identifier and
            std.mem.eql(u8, source[all[index + 5].loc.start..all[index + 5].loc.end], "writeJsonStr");
        if (writer_alone) continue;
        try found.append(alloc, std.mem.count(u8, source[0..token.loc.start], "\n") + 1);
    }
}

test "an import of src/acp is found, but not of its JSON string writer alone" {
    const alloc = std.testing.allocator;
    var found: std.ArrayList(usize) = .empty;
    defer found.deinit(alloc);
    try acpImports(alloc,
        \\const writeJsonStr = @import("../../acp/jsonrpc.zig").writeJsonStr;
        \\const jsonrpc = @import("../../acp/jsonrpc.zig");
        \\const writer = @import("../../acp/jsonrpc.zig").Writer;
        \\const other = @import("../../acp/jsonrpc.zig").writeJsonStrings;
        \\// const server = @import("../../acp/server.zig");
        \\const text = "@import(\"../../acp/server.zig\")";
        \\const server = @import("../../acp/server.zig");
    , &found);
    try std.testing.expectEqualSlices(usize, &.{ 2, 3, 4, 7 }, found.items);
}

const AcpImportCheck = struct {
    alloc: Allocator,
    found: *std.ArrayList(usize),

    fn visit(self: AcpImportCheck, path: []const u8, source: [:0]const u8) !void {
        self.found.clearRetainingCapacity();
        try acpImports(self.alloc, source, self.found);
        for (self.found.items) |line| std.debug.print("src/core/session/{s}:{d} imports src/acp; the host connection hands the store what it needs\n", .{ path, line });
        if (self.found.items.len != 0) return error.BoundaryViolation;
    }
};

test "the session store imports nothing from src/acp" {
    const alloc = std.testing.allocator;
    var found: std.ArrayList(usize) = .empty;
    defer found.deinit(alloc);
    const checked = try visitSources(alloc, "core/session", AcpImportCheck{ .alloc = alloc, .found = &found }, AcpImportCheck.visit);
    try std.testing.expect(checked > 10);
}
