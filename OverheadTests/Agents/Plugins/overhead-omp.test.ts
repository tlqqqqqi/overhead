// Behaviour tests for the omp extension (Overhead/Modules/Agents/Resources/overhead-omp.js).
// Run with `node --test` (Node strips the types). PluginScriptTests runs this file against the
// copy shipped in the app bundle by setting OVERHEAD_OMP_EXTENSION.

import { test, beforeEach, afterEach } from "node:test";
import assert from "node:assert/strict";
import { createServer, type Server, type Socket } from "node:net";
import { mkdtempSync, rmSync } from "node:fs";
import { join } from "node:path";

const extensionPath =
    process.env.OVERHEAD_OMP_EXTENSION ??
    new URL("../../../Overhead/Modules/Agents/Resources/overhead-omp.js", import.meta.url).pathname;
const extension = await import(extensionPath);
const overhead = extension.default as (pi: unknown) => void;
const askOverhead = extension.askOverhead as (options: Record<string, unknown>) => Promise<string | null>;

type Handler = (event: unknown, ctx: unknown) => unknown;

/** A stand-in for omp's extension API: records handlers and lets a test fire them. */
class FakePi {
    handlers = new Map<string, Handler[]>();
    on(name: string, handler: Handler): void {
        const list = this.handlers.get(name) ?? [];
        list.push(handler);
        this.handlers.set(name, list);
    }
    async fire(name: string, event: Record<string, unknown>, ctx: unknown = context()): Promise<unknown[]> {
        const results: unknown[] = [];
        for (const handler of this.handlers.get(name) ?? []) {
            results.push(await handler({ type: name, ...event }, ctx));
        }
        return results;
    }
}

function context(sessionId = "sess-1", cwd = "/tmp/project") {
    return {
        cwd,
        hasUI: true,
        model: { id: "test-model" },
        sessionManager: { getSessionId: () => sessionId },
    };
}

/** A fake Overhead socket: records every line it reads and answers via `reply`. */
class FakeOverhead {
    lines: Record<string, unknown>[] = [];
    raw: string[] = [];
    server: Server;
    path: string;
    sockets = new Set<Socket>();
    closedAfterLine = 0;
    reply: (line: Record<string, unknown>, socket: Socket) => void = (_line, socket) => socket.end();

    constructor(path: string) {
        this.path = path;
        this.server = createServer((socket) => {
            this.sockets.add(socket);
            let buffer = "";
            let read = false;
            socket.on("close", () => {
                this.sockets.delete(socket);
                if (read) this.closedAfterLine += 1;
            });
            socket.on("data", (chunk) => {
                buffer += chunk.toString("utf8");
                const newline = buffer.indexOf("\n");
                if (newline < 0) return;
                const text = buffer.slice(0, newline);
                buffer = buffer.slice(newline + 1);
                read = true;
                this.raw.push(text);
                const line = JSON.parse(text);
                this.lines.push(line);
                this.reply(line, socket);
            });
            socket.on("error", () => {});
        });
    }
    listen(): Promise<void> {
        return new Promise((resolve) => this.server.listen(this.path, resolve));
    }
    close(): Promise<void> {
        for (const socket of this.sockets) socket.destroy();
        return new Promise((resolve) => this.server.close(() => resolve()));
    }
    async waitFor(count: number, ms = 2000): Promise<void> {
        const deadline = Date.now() + ms;
        while (this.lines.length < count && Date.now() < deadline) await sleep(10);
    }
}

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

let dir: string;
let fake: FakeOverhead;

beforeEach(async () => {
    dir = mkdtempSync("/tmp/ovh-omp-");
    process.env.OVERHEAD_AGENTS_SOCKET = join(dir, "a.sock");
    fake = new FakeOverhead(join(dir, "a.sock"));
    await fake.listen();
});

afterEach(async () => {
    await fake.close();
    rmSync(dir, { recursive: true, force: true });
});

/** Fires one omp event and returns the single wire line it produced (asserting there is one). */
async function oneLine(pi: FakePi, name: string, event: Record<string, unknown>): Promise<Record<string, unknown>> {
    const before = fake.lines.length;
    await pi.fire(name, event);
    await fake.waitFor(before + 1);
    await sleep(100);
    assert.equal(fake.lines.length, before + 1, `${name} should send exactly one line`);
    return fake.lines[before];
}

function installed(): FakePi {
    const pi = new FakePi();
    overhead(pi);
    return pi;
}

function assertEnvelope(line: Record<string, unknown>, mode: string): void {
    assert.equal(line.v, 1);
    assert.equal(line.mode, mode);
    assert.equal(line.agent, "omp");
    assert.match(String(line.id), /^[0-9a-f]{32}$/);
    assert.equal(line.pid, process.pid);
    assert.equal(typeof line.event, "object");
}

test("session_start becomes SessionStart", async () => {
    const line = await oneLine(installed(), "session_start", {});
    assertEnvelope(line, "event");
    assert.deepEqual(line.event, {
        hook_event_name: "SessionStart",
        session_id: "sess-1",
        cwd: "/tmp/project",
        model: "test-model",
    });
});

test("a user prompt (before_agent_start) becomes UserPromptSubmit", async () => {
    const line = await oneLine(installed(), "before_agent_start", { reason: "prompt", prompt: "fix the tests" });
    assertEnvelope(line, "event");
    assert.deepEqual(line.event, {
        hook_event_name: "UserPromptSubmit",
        session_id: "sess-1",
        cwd: "/tmp/project",
        prompt: "fix the tests",
    });
});

test("a session revive is not a prompt and sends nothing", async () => {
    const pi = installed();
    await pi.fire("before_agent_start", { reason: "revive", prompt: "" });
    await sleep(200);
    assert.equal(fake.lines.length, 0);
});

test("tool_call becomes PreToolUse and never blocks the tool", async () => {
    const pi = installed();
    const results = await pi.fire("tool_call", { toolName: "bash", toolCallId: "call-1", input: { command: "ls" } });
    assert.deepEqual(results, [undefined]);
    await fake.waitFor(1);
    await sleep(100);
    assert.equal(fake.lines.length, 1);
    const line = fake.lines[0];
    assertEnvelope(line, "event");
    assert.deepEqual(line.event, {
        hook_event_name: "PreToolUse",
        session_id: "sess-1",
        cwd: "/tmp/project",
        tool_name: "bash",
        tool_input: { command: "ls" },
        tool_use_id: "call-1",
    });
});

test("tool_result becomes PostToolUse and leaves the result alone", async () => {
    const pi = installed();
    const results = await pi.fire("tool_result", {
        toolName: "edit",
        toolCallId: "call-2",
        input: { path: "a.swift" },
        content: [{ type: "text", text: "ok" }],
        isError: false,
    });
    assert.deepEqual(results, [undefined]);
    await fake.waitFor(1);
    await sleep(100);
    assert.equal(fake.lines.length, 1);
    assert.deepEqual(fake.lines[0].event, {
        hook_event_name: "PostToolUse",
        session_id: "sess-1",
        cwd: "/tmp/project",
        tool_name: "edit",
        tool_input: { path: "a.swift" },
        tool_use_id: "call-2",
    });
});

test("a settled agent_end becomes Stop with the last assistant text", async () => {
    const line = await oneLine(installed(), "agent_end", {
        messages: [
            { role: "user", content: [{ type: "text", text: "hi" }] },
            { role: "assistant", content: [{ type: "text", text: "first" }] },
            {
                role: "assistant",
                content: [
                    { type: "thinking", thinking: "hmm" },
                    { type: "text", text: "All tests " },
                    { type: "text", text: "pass." },
                ],
            },
        ],
    });
    assertEnvelope(line, "event");
    assert.deepEqual(line.event, {
        hook_event_name: "Stop",
        session_id: "sess-1",
        cwd: "/tmp/project",
        last_assistant_message: "All tests pass.",
    });
});

test("an agent_end that will continue sends nothing", async () => {
    const pi = installed();
    await pi.fire("agent_end", { messages: [], willContinue: true });
    await sleep(200);
    assert.equal(fake.lines.length, 0);
});

/** A context whose background jobs the test sets. */
function withJobs(jobs: { running: unknown[]; session?: string }) {
    return { cwd: "/tmp/project", sessionManager: { getSessionId: () => jobs.session ?? "sess-1" }, getAsyncJobSnapshot: () => ({ running: jobs.running }) };
}
const events = () => fake.lines.map((line) => line.event as Record<string, any>);

// omp keeps "Waiting for background job", or the user stops the wait: the model is done either way.
test("an agent_end that only waits for background jobs becomes Stop with their count", async () => {
    const pi = installed();
    await pi.fire("agent_end", { messages: [], willContinue: true, awaitingAsyncWork: true }, withJobs({ running: [{ id: "bg_1", command: "secret" }] }));
    await fake.waitFor(1);
    assert.equal(events()[0].hook_event_name, "Stop");
    assert.deepEqual(events()[0].background_tasks, [{ status: "running" }]);
    await pi.fire("session_shutdown", {});
});

test("jobs that end after the turn are told once", async () => {
    const pi = installed();
    const jobs = { running: [{ id: "a" }, { id: "b" }] as unknown[] };
    await pi.fire("agent_end", { messages: [] }, withJobs(jobs));
    await fake.waitFor(1);
    jobs.running = [];
    await fake.waitFor(2, 4000);
    assert.equal(events()[1].hook_event_name, "SubagentStop");
    assert.deepEqual(events()[1].background_tasks, []);
    await sleep(2500);
    assert.equal(fake.lines.length, 2);
});

test("once the agent works again its jobs are not reported until the next end", async () => {
    const pi = installed();
    const jobs = { running: [{ id: "a" }] as unknown[] };
    await pi.fire("agent_end", { messages: [], willContinue: true, awaitingAsyncWork: true }, withJobs(jobs));
    await fake.waitFor(1);
    await pi.fire("agent_start", {}, withJobs(jobs));
    // A job's result woke it: no prompt tells, so this does.
    await fake.waitFor(2);
    assert.equal(events()[1].hook_event_name, "TurnStart");
    jobs.running = [];
    await sleep(2500);
    assert.equal(fake.lines.length, 2);
});

test("a turn the user starts is told by its prompt alone", async () => {
    const pi = installed();
    const ctx = withJobs({ running: [{ id: "a" }] });
    await pi.fire("agent_start", {}, ctx);
    await pi.fire("agent_end", { messages: [] }, ctx);
    await pi.fire("before_agent_start", { reason: "prompt", prompt: "Go" }, ctx);
    await pi.fire("agent_start", {}, ctx);
    await fake.waitFor(2);
    await sleep(200);
    assert.deepEqual(events().map((event) => event.hook_event_name).sort(), ["Stop", "UserPromptSubmit"]);
});

// /fork gives the same process a new session id and keeps the jobs.
test("a prompt in a new session clears the old one's jobs", async () => {
    const pi = installed();
    const jobs = { running: [{ id: "a" }] as unknown[], session: "old" };
    await pi.fire("agent_end", { messages: [] }, withJobs(jobs));
    await fake.waitFor(1);
    jobs.session = "new";
    await pi.fire("before_agent_start", { reason: "prompt", prompt: "Go" }, withJobs(jobs));
    await fake.waitFor(3);
    const cleared = events().find((event) => event.hook_event_name === "SubagentStop");
    assert.equal(cleared?.session_id, "old");
    assert.deepEqual(cleared?.background_tasks, []);
});

test("jobs move to a new session that only waits", async () => {
    const pi = installed();
    const jobs = { running: [{ id: "a" }] as unknown[], session: "old" };
    await pi.fire("agent_end", { messages: [] }, withJobs(jobs));
    await fake.waitFor(1);
    jobs.session = "new";
    await fake.waitFor(3, 4000);
    const counts = Object.fromEntries(events().slice(1).map((event) => [event.session_id, event.background_tasks.length]));
    assert.deepEqual(counts, { old: 0, new: 1 });
    await pi.fire("session_shutdown", {}, withJobs(jobs));
});

test("session_shutdown becomes SessionEnd and is on the socket when the handler returns", async () => {
    const pi = installed();
    await pi.fire("session_shutdown", {});
    await fake.waitFor(1, 500);
    assert.equal(fake.lines.length, 1);
    assert.deepEqual(fake.lines[0].event, {
        hook_event_name: "SessionEnd",
        session_id: "sess-1",
        cwd: "/tmp/project",
    });
});

test("every event gets its own random id", async () => {
    const pi = installed();
    await pi.fire("session_start", {});
    await pi.fire("session_start", {});
    await fake.waitFor(2);
    assert.equal(fake.lines.length, 2);
    assert.notEqual(fake.lines[0].id, fake.lines[1].id);
});

test("a context without a session id sends nothing and does not throw", async () => {
    const pi = installed();
    await pi.fire("session_start", {}, { cwd: "/tmp/project" });
    await pi.fire("session_start", {}, { cwd: "/tmp/project", sessionManager: { getSessionId: () => { throw new Error("x"); } } });
    await sleep(200);
    assert.equal(fake.lines.length, 0);
});

test("with no socket every handler returns quickly and never throws", async () => {
    process.env.OVERHEAD_AGENTS_SOCKET = join(dir, "missing.sock");
    const pi = installed();
    const started = Date.now();
    await pi.fire("session_start", {});
    await pi.fire("before_agent_start", { reason: "prompt", prompt: "x" });
    await pi.fire("tool_call", { toolName: "bash", toolCallId: "c", input: { command: "ls" } });
    await pi.fire("tool_result", { toolName: "bash", toolCallId: "c", input: {}, content: [], isError: false });
    await pi.fire("agent_end", { messages: [] });
    await pi.fire("session_shutdown", {});
    assert.ok(Date.now() - started < 2000, "handlers took too long without a socket");
    await sleep(100);
    assert.equal(fake.lines.length, 0);
});

test("a socket path that is not a socket is silent too", async () => {
    process.env.OVERHEAD_AGENTS_SOCKET = dir;
    const pi = installed();
    await pi.fire("session_shutdown", {});
    assert.equal(await askOverhead({ sessionId: "s", cwd: "/", toolName: "bash", toolInput: {}, reason: "r", timeoutMs: 300 }), null);
});

// askOverhead

const question = {
    sessionId: "sess-9",
    cwd: "/tmp/project",
    toolName: "bash",
    toolInput: { command: "rm -rf build" },
    reason: "Deletes files",
    timeoutMs: 2000,
};

test("askOverhead sends a PermissionRequest line", async () => {
    fake.reply = (line, socket) => socket.end(`${line.id} allow\n`);
    await askOverhead(question);
    assert.equal(fake.lines.length, 1);
    const line = fake.lines[0];
    assertEnvelope(line, "permission");
    assert.deepEqual(line.event, {
        hook_event_name: "PermissionRequest",
        session_id: "sess-9",
        cwd: "/tmp/project",
        tool_name: "bash",
        tool_input: { command: "rm -rf build" },
        reason: "Deletes files",
    });
    assert.ok(fake.raw[0].indexOf("\n") < 0);
});

test("askOverhead returns allow on a matching allow", async () => {
    fake.reply = (line, socket) => socket.write(`${line.id} allow\n`);
    assert.equal(await askOverhead(question), "allow");
});

test("askOverhead returns deny on a matching deny", async () => {
    fake.reply = (line, socket) => socket.end(`${line.id} deny\n`);
    assert.equal(await askOverhead(question), "deny");
});

test("askOverhead returns null on silence after its timeout", async () => {
    fake.reply = () => {};
    const started = Date.now();
    assert.equal(await askOverhead({ ...question, timeoutMs: 300 }), null);
    assert.ok(Date.now() - started < 1500);
});

test("askOverhead returns null on a reply for another id", async () => {
    fake.reply = (_line, socket) => socket.end(`${"0".repeat(32)} allow\n`);
    assert.equal(await askOverhead(question), null);
});

test("askOverhead returns null on a malformed reply", async () => {
    for (const reply of ["allow\n", "garbage\n", "", "{\"decision\":\"allow\"}\n"]) {
        fake.reply = (_line, socket) => socket.end(reply);
        assert.equal(await askOverhead(question), null, `reply ${JSON.stringify(reply)}`);
    }
    fake.reply = (line, socket) => socket.end(`${line.id} allow please\n`);
    assert.equal(await askOverhead(question), null);
});

test("askOverhead returns null when the socket is missing", async () => {
    process.env.OVERHEAD_AGENTS_SOCKET = join(dir, "missing.sock");
    const started = Date.now();
    assert.equal(await askOverhead(question), null);
    assert.ok(Date.now() - started < 500);
});

// omp's own approval prompt (tool_approval_requested, answered with ctx.resolveToolApproval)

/** A context whose omp can answer approvals; records every answer. */
function approvalContext(answerable = true) {
    const answers: [string, unknown][] = [];
    const ctx = {
        ...context(),
        resolveToolApproval: (approvalId: string, answer: unknown) => {
            answers.push([approvalId, answer]);
            return answerable;
        },
    };
    return { ctx, answers };
}

function approvalEvent(extra: Record<string, unknown> = {}): Record<string, unknown> {
    return {
        approvalId: "appr-1",
        sessionId: "sess-1",
        toolName: "bash",
        toolCallId: "call-7",
        answerable: true,
        prompt: { full: "Run rm -rf build?", compact: "rm -rf build" },
        ...extra,
    };
}

async function requestApproval(pi: FakePi, ctx: unknown, extra: Record<string, unknown> = {}): Promise<void> {
    await pi.fire("tool_call", { toolName: "bash", toolCallId: "call-7", input: { command: "rm -rf build" } }, ctx);
    await pi.fire("tool_approval_requested", approvalEvent(extra), ctx);
}

test("an answerable approval becomes a PermissionRequest without holding omp's dialog", async () => {
    const pi = installed();
    const { ctx } = approvalContext();
    fake.reply = (line, socket) => { if (line.mode === "event") socket.end(); };
    const started = Date.now();
    await requestApproval(pi, ctx);
    assert.ok(Date.now() - started < 500, "the handler must return before the notch answers");
    await fake.waitFor(2);
    const permission = fake.lines.find((line) => line.mode === "permission");
    assert.ok(permission, "a permission line is sent");
    assertEnvelope(permission, "permission");
    assert.deepEqual(permission.event, {
        hook_event_name: "PermissionRequest",
        session_id: "sess-1",
        cwd: "/tmp/project",
        tool_name: "bash",
        tool_input: { command: "rm -rf build" },
        tool_use_id: "call-7",
        reason: "rm -rf build",
    });
});

test("a notch allow answers the approval once", async () => {
    const pi = installed();
    const { ctx, answers } = approvalContext();
    fake.reply = (line, socket) => socket.end(line.mode === "permission" ? `${line.id} allow\n` : undefined);
    await requestApproval(pi, ctx);
    const deadline = Date.now() + 2000;
    while (answers.length === 0 && Date.now() < deadline) await sleep(10);
    await sleep(100);
    assert.deepEqual(answers, [["appr-1", "once"]]);
});

test("a notch deny denies the approval", async () => {
    const pi = installed();
    const { ctx, answers } = approvalContext();
    fake.reply = (line, socket) => socket.end(line.mode === "permission" ? `${line.id} deny\n` : undefined);
    await requestApproval(pi, ctx);
    const deadline = Date.now() + 2000;
    while (answers.length === 0 && Date.now() < deadline) await sleep(10);
    await sleep(100);
    assert.deepEqual(answers, [["appr-1", "deny"]]);
});

test("no notch answer leaves omp's dialog alone", async () => {
    const pi = installed();
    const { ctx, answers } = approvalContext();
    fake.reply = (line, socket) => socket.end(line.mode === "permission" ? "garbage\n" : undefined);
    await requestApproval(pi, ctx);
    await fake.waitFor(2);
    await sleep(200);
    assert.deepEqual(answers, []);
});

test("an approval answered in the terminal first drops the notch request and is never answered", async () => {
    const pi = installed();
    const { ctx, answers } = approvalContext();
    let held: { line: Record<string, unknown>; socket: Socket } | undefined;
    fake.reply = (line, socket) => {
        if (line.mode === "permission") held = { line, socket };
        else socket.end();
    };
    await requestApproval(pi, ctx);
    await fake.waitFor(2);
    assert.ok(held, "the request reached the notch");
    const closedBefore = fake.closedAfterLine;
    await pi.fire("tool_approval_resolved", { approvalId: "appr-1", approved: true, by: "local" }, ctx);
    const deadline = Date.now() + 2000;
    while (fake.closedAfterLine === closedBefore && Date.now() < deadline) await sleep(10);
    assert.ok(fake.closedAfterLine > closedBefore, "the pending socket request is dropped");
    if (!held.socket.destroyed) held.socket.end(`${held.line.id} allow\n`);
    await sleep(200);
    assert.deepEqual(answers, []);
});

test("an aborted call drops the notch request", async () => {
    const pi = installed();
    const { ctx, answers } = approvalContext();
    const abort = new AbortController();
    let held: Socket | undefined;
    fake.reply = (line, socket) => { if (line.mode === "permission") held = socket; else socket.end(); };
    await requestApproval(pi, ctx, { signal: abort.signal });
    await fake.waitFor(2);
    assert.ok(held);
    abort.abort();
    const deadline = Date.now() + 2000;
    while (!held.destroyed && held.readable && Date.now() < deadline) await sleep(10);
    await sleep(50);
    assert.ok(held.destroyed || !held.readable, "the pending socket request is dropped");
    assert.deepEqual(answers, []);
});

test("an approval omp cannot take from an extension is progress only", async () => {
    for (const [ctx, extra] of [
        [approvalContext().ctx, { answerable: false }],
        [context(), {}],
    ] as const) {
        const before = fake.lines.length;
        const pi = installed();
        await pi.fire("tool_approval_requested", approvalEvent(extra), ctx);
        await fake.waitFor(before + 1);
        await sleep(100);
        assert.equal(fake.lines.length, before + 1);
        const line = fake.lines[before];
        assertEnvelope(line, "event");
        assert.equal((line.event as Record<string, unknown>).hook_event_name, "PermissionRequest");
    }
});

// Cancel: a pending notch question answered elsewhere is withdrawn on a new connection.

async function heldApproval(pi: FakePi, ctx: unknown): Promise<Record<string, unknown>> {
    fake.reply = (line, socket) => { if (line.mode !== "permission") socket.end(); };
    await requestApproval(pi, ctx);
    await fake.waitFor(2);
    const permission = fake.lines.find((line) => line.mode === "permission");
    assert.ok(permission, "the request reached the notch");
    return permission;
}

function cancels(): Record<string, unknown>[] {
    return fake.lines.filter((line) => line.mode === "cancel");
}

test("an approval answered in the terminal first sends one cancel for its request id", async () => {
    const pi = installed();
    const { ctx } = approvalContext();
    const permission = await heldApproval(pi, ctx);
    await pi.fire("tool_approval_resolved", { approvalId: "appr-1", approved: false, by: "local" }, ctx);
    await fake.waitFor(fake.lines.length + 1);
    await sleep(150);
    assert.deepEqual(cancels(), [{ v: 1, mode: "cancel", agent: "omp", id: permission.id, pid: process.pid, event: {} }]);
});

test("a session that ends with a pending notch question cancels it", async () => {
    const pi = installed();
    const { ctx } = approvalContext();
    const permission = await heldApproval(pi, ctx);
    await pi.fire("session_shutdown", {}, ctx);
    await fake.waitFor(fake.lines.length + 2);
    await sleep(150);
    assert.deepEqual(cancels().map((line) => line.id), [permission.id]);
    assert.ok(fake.lines.some((line) => (line.event as Record<string, unknown>).hook_event_name === "SessionEnd"));
});

test("an approval the notch answered sends no cancel when omp reports it resolved", async () => {
    const pi = installed();
    const { ctx, answers } = approvalContext();
    fake.reply = (line, socket) => socket.end(line.mode === "permission" ? `${line.id} allow\n` : undefined);
    await requestApproval(pi, ctx);
    const deadline = Date.now() + 2000;
    while (answers.length === 0 && Date.now() < deadline) await sleep(10);
    await pi.fire("tool_approval_resolved", { approvalId: "appr-1", approved: true, by: "extension" }, ctx);
    await sleep(200);
    assert.deepEqual(cancels(), []);
});

test("a cancel with no socket is silent", async () => {
    const pi = installed();
    const { ctx } = approvalContext();
    await heldApproval(pi, ctx);
    process.env.OVERHEAD_AGENTS_SOCKET = join(dir, "missing.sock");
    await pi.fire("tool_approval_resolved", { approvalId: "appr-1", approved: true, by: "local" }, ctx);
    await sleep(150);
    assert.deepEqual(cancels(), []);
});
