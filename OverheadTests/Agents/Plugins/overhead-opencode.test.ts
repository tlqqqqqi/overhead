// Behaviour tests for the OpenCode plugin: a fake OpenCode context drives it and a fake
// Overhead socket server records the wire lines and answers permission requests.
// Run: node --test OverheadTests/Agents/Plugins/overhead-opencode.test.ts

import { test, afterEach } from "node:test"
import assert from "node:assert/strict"
import net from "node:net"
import fs from "node:fs"
import os from "node:os"
import path from "node:path"

import plugin from "../../../Overhead/Modules/Agents/Resources/overhead-opencode.js"

type Line = { v: number; mode: string; agent: string; id: string; pid: number; event: Record<string, unknown> }

/// A fake Overhead socket: records each received line and lets a test answer it.
async function fakeServer(answer?: (line: Line, socket: net.Socket) => void) {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "oh-oc-"))
    const sock = path.join(dir, "agents.sock")
    const lines: Line[] = []
    const waiters: Array<() => void> = []
    const sockets: net.Socket[] = []
    const server = net.createServer({ allowHalfOpen: true }, (socket) => {
        sockets.push(socket)
        let buffer = ""
        socket.on("error", () => {})
        socket.on("data", (chunk) => {
            buffer += chunk.toString("utf8")
            const newline = buffer.indexOf("\n")
            if (newline < 0) return
            const line = JSON.parse(buffer.slice(0, newline)) as Line
            buffer = ""
            lines.push(line)
            waiters.splice(0).forEach((wake) => wake())
            if (line.mode === "event" || line.mode === "cancel") socket.end()
            else answer?.(line, socket)
        })
    })
    await new Promise<void>((resolve) => server.listen(sock, resolve))
    process.env.OVERHEAD_AGENTS_SOCKET = sock
    cleanups.push(async () => {
        sockets.forEach((s) => s.destroy())
        await new Promise<void>((resolve) => server.close(() => resolve()))
        fs.rmSync(dir, { recursive: true, force: true })
    })
    return {
        lines,
        async waitFor(count: number) {
            const deadline = Date.now() + 3000
            while (lines.length < count) {
                if (Date.now() > deadline) throw new Error(`expected ${count} lines, got ${lines.length}`)
                await new Promise<void>((resolve) => {
                    waiters.push(resolve)
                    setTimeout(resolve, 50)
                })
            }
        },
    }
}

/// A fake OpenCode V2 plugin context: an event stream the test pushes into, the prompt hook
/// and a recording permission.reply.
function fakeContext() {
    const queue: unknown[] = []
    let wake: (() => void) | null = null
    let ended = false
    const replies: Array<{ sessionID: string; requestID: string; decision: string }> = []
    const hooks: Record<string, (event: any) => unknown> = {}
    const ctx = {
        location: { directory: "/tmp/project" },
        event: {
            subscribe(options?: { types?: string[]; signal?: AbortSignal }) {
                options?.signal?.addEventListener("abort", () => {
                    ended = true
                    wake?.()
                })
                return {
                    async *[Symbol.asyncIterator]() {
                        while (!ended) {
                            if (queue.length > 0) {
                                yield queue.shift()
                                continue
                            }
                            await new Promise<void>((resolve) => (wake = resolve))
                            wake = null
                        }
                    },
                }
            },
        },
        session: {
            async hook(name: string, callback: (event: any) => unknown) {
                hooks[name] = callback
                return { dispose() {} }
            },
        },
        permission: {
            async reply(input: { sessionID: string; requestID: string; decision: string }) {
                replies.push(input)
            },
        },
    }
    return {
        ctx,
        replies,
        hooks,
        push(type: string, data: Record<string, unknown>) {
            queue.push({ id: `evt_${Math.random()}`, created: Date.now(), type, data })
            wake?.()
        },
    }
}

const cleanups: Array<() => Promise<void> | void> = []
afterEach(async () => {
    for (const cleanup of cleanups.splice(0).reverse()) await cleanup()
    delete process.env.OVERHEAD_AGENTS_SOCKET
    delete process.env.OVERHEAD_BRIDGE_TIMEOUT
})

async function start(fake: ReturnType<typeof fakeContext>) {
    const cleanup = await plugin.setup(fake.ctx as any)
    cleanups.push(() => (typeof cleanup === "function" ? cleanup() : undefined))
}

const settle = (ms = 150) => new Promise((resolve) => setTimeout(resolve, ms))

test("exports a V2 server plugin definition", () => {
    assert.equal(typeof plugin.id, "string")
    assert.ok(plugin.id.length > 0)
    assert.equal(typeof plugin.setup, "function")
})

test("each OpenCode event becomes one wire line in the Overhead shape", async () => {
    const server = await fakeServer()
    const fake = fakeContext()
    await start(fake)

    fake.push("session.created", { sessionID: "ses_1", location: { directory: "/work/repo" } })
    await server.waitFor(1)
    await fake.hooks.prompt({ sessionID: "ses_1", messageID: "msg_1", prompt: { text: "fix the bug" }, delivery: "steer" })
    await server.waitFor(2)
    fake.push("session.tool.input.started", { sessionID: "ses_1", assistantMessageID: "m2", id: "call_1", name: "shell" })
    fake.push("session.tool.called", { sessionID: "ses_1", assistantMessageID: "m2", id: "call_1", input: { command: "ls -la" }, executed: true })
    await server.waitFor(3)
    fake.push("session.tool.success", { sessionID: "ses_1", assistantMessageID: "m2", id: "call_1", content: [{ type: "text", text: "ok" }], executed: true })
    await server.waitFor(4)
    fake.push("session.tool.input.started", { sessionID: "ses_1", assistantMessageID: "m2", id: "call_2", name: "edit" })
    fake.push("session.tool.called", { sessionID: "ses_1", assistantMessageID: "m2", id: "call_2", input: { filePath: "/work/repo/a.swift" }, executed: true })
    await server.waitFor(5)
    fake.push("session.tool.failed", { sessionID: "ses_1", assistantMessageID: "m2", id: "call_2", error: { type: "x", message: "boom" }, executed: true })
    await server.waitFor(6)
    fake.push("session.idle", { sessionID: "ses_1" })
    await server.waitFor(7)
    fake.push("session.deleted", { sessionID: "ses_1" })
    await server.waitFor(8)

    for (const line of server.lines) {
        assert.equal(line.v, 1)
        assert.equal(line.mode, "event")
        assert.equal(line.agent, "opencode")
        assert.match(line.id, /^[0-9a-f]{32}$/)
        assert.equal(line.pid, process.pid)
        assert.equal(line.event.session_id, "ses_1")
        assert.equal(line.event.cwd, "/work/repo")
    }
    assert.deepEqual(
        server.lines.map((l) => l.event.hook_event_name),
        ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PreToolUse", "PostToolUse", "Stop", "SessionEnd"],
    )
    assert.equal(server.lines[1].event.prompt, "fix the bug")
    assert.equal(server.lines[2].event.tool_name, "Bash")
    assert.deepEqual(server.lines[2].event.tool_input, { command: "ls -la" })
    assert.equal(server.lines[2].event.tool_use_id, "call_1")
    assert.equal(server.lines[3].event.tool_name, "Bash")
    assert.equal(server.lines[3].event.tool_use_id, "call_1")
    assert.equal(server.lines[4].event.tool_name, "Edit")
    assert.equal((server.lines[4].event.tool_input as any).file_path, "/work/repo/a.swift")
    assert.equal(server.lines[5].event.tool_name, "Edit")
    assert.equal(new Set(server.lines.map((l) => l.id)).size, server.lines.length)
})

test("a session without a known directory falls back to the plugin's location", async () => {
    const server = await fakeServer()
    const fake = fakeContext()
    await start(fake)
    fake.push("session.idle", { sessionID: "ses_9" })
    await server.waitFor(1)
    assert.equal(server.lines[0].event.cwd, "/tmp/project")
})

function askShell(fake: ReturnType<typeof fakeContext>, requestID = "per_1") {
    fake.push("permission.asked", {
        id: requestID,
        sessionID: "ses_1",
        action: "shell",
        resources: ["rm -rf build"],
        source: { type: "tool", messageID: "m2", id: "call_9" },
    })
}

test("permission.asked becomes a permission line with the tool and its command", async () => {
    const server = await fakeServer()
    const fake = fakeContext()
    await start(fake)
    askShell(fake)
    await server.waitFor(1)
    const line = server.lines[0]
    assert.equal(line.mode, "permission")
    assert.equal(line.agent, "opencode")
    assert.equal(line.event.hook_event_name, "PermissionRequest")
    assert.equal(line.event.session_id, "ses_1")
    assert.equal(line.event.tool_name, "Bash")
    assert.deepEqual(line.event.tool_input, { command: "rm -rf build" })
    assert.equal(line.event.tool_use_id, "call_9")
})

test("the documented request shape (permission, patterns, tool.callID) decodes the same", async () => {
    const server = await fakeServer()
    const fake = fakeContext()
    await start(fake)
    fake.push("permission.asked", {
        id: "per_3",
        sessionID: "ses_1",
        permission: "bash",
        patterns: ["rm -rf build"],
        metadata: {},
        always: [],
        tool: { messageID: "m2", callID: "call_7" },
    })
    await server.waitFor(1)
    const event = server.lines[0].event
    assert.equal(event.tool_name, "Bash")
    assert.deepEqual(event.tool_input, { command: "rm -rf build" })
    assert.equal(event.tool_use_id, "call_7")
})

test("an edit permission carries the path", async () => {
    const server = await fakeServer()
    const fake = fakeContext()
    await start(fake)
    fake.push("permission.asked", { id: "per_2", sessionID: "ses_1", action: "edit", resources: ["/work/repo/b.swift"] })
    await server.waitFor(1)
    assert.equal(server.lines[0].event.tool_name, "Edit")
    assert.deepEqual(server.lines[0].event.tool_input, { file_path: "/work/repo/b.swift" })
})

test("a notch allow replies once to OpenCode, exactly once", async () => {
    const server = await fakeServer((line, socket) => {
        socket.write(`${line.id} allow\n`)
        socket.write(`${line.id} allow\n`)
    })
    const fake = fakeContext()
    await start(fake)
    askShell(fake)
    await server.waitFor(1)
    await settle()
    fake.push("permission.replied", { sessionID: "ses_1", requestID: "per_1", reply: "once" })
    await settle()
    assert.deepEqual(fake.replies, [{ sessionID: "ses_1", requestID: "per_1", decision: "once" }])
})

test("a notch deny replies reject", async () => {
    const server = await fakeServer((line, socket) => socket.end(`${line.id} deny\n`))
    const fake = fakeContext()
    await start(fake)
    askShell(fake)
    await server.waitFor(1)
    await settle()
    assert.deepEqual(fake.replies, [{ sessionID: "ses_1", requestID: "per_1", decision: "reject" }])
})

test("a reply for another request id is no decision", async () => {
    const server = await fakeServer((_line, socket) => socket.end(`${"0".repeat(32)} allow\n`))
    const fake = fakeContext()
    await start(fake)
    askShell(fake)
    await server.waitFor(1)
    await settle()
    assert.deepEqual(fake.replies, [])
})

test("the TUI answering first means the plugin never replies and closes its request", async () => {
    let held: net.Socket | undefined
    let closed = false
    let lineId = ""
    const server = await fakeServer((line, socket) => {
        held = socket
        lineId = line.id
        socket.on("end", () => (closed = true))
    })
    const fake = fakeContext()
    await start(fake)
    askShell(fake)
    await server.waitFor(1)
    fake.push("permission.replied", { sessionID: "ses_1", requestID: "per_1", reply: "reject" })
    await settle()
    assert.equal(closed, true)
    // A late notch answer must not reach OpenCode.
    try {
        held?.write(`${lineId} allow\n`)
    } catch {}
    await settle()
    assert.deepEqual(fake.replies, [])
})

test("the TUI answering first sends a cancel line for the pending request", async () => {
    const server = await fakeServer(() => {})
    const fake = fakeContext()
    await start(fake)
    askShell(fake)
    await server.waitFor(1)
    fake.push("permission.replied", { sessionID: "ses_1", requestID: "per_1", reply: "once" })
    await server.waitFor(2)
    const cancel = server.lines[1]
    assert.equal(cancel.mode, "cancel")
    assert.equal(cancel.agent, "opencode")
    assert.equal(cancel.id, server.lines[0].id)
    assert.deepEqual(cancel.event, {})
})

test("silence until the deadline gives no reply and no throw", async () => {
    process.env.OVERHEAD_BRIDGE_TIMEOUT = "0.2"
    let closed = false
    const server = await fakeServer((_line, socket) => socket.on("end", () => (closed = true)))
    const fake = fakeContext()
    await start(fake)
    askShell(fake)
    await server.waitFor(1)
    await settle(500)
    assert.equal(closed, true)
    assert.deepEqual(fake.replies, [])
})

test("no socket: every event is silent, nothing throws, no reply", async () => {
    process.env.OVERHEAD_AGENTS_SOCKET = path.join(os.tmpdir(), `oh-missing-${process.pid}.sock`)
    const fake = fakeContext()
    await start(fake)
    fake.push("session.created", { sessionID: "ses_1" })
    await fake.hooks.prompt({ sessionID: "ses_1", messageID: "m", prompt: { text: "hi" }, delivery: "steer" })
    askShell(fake)
    fake.push("permission.asked", { bogus: true })
    fake.push("session.tool.called", null as any)
    await settle()
    assert.deepEqual(fake.replies, [])
})

test("a context missing domains or a reply that throws never throws into OpenCode", async () => {
    const server = await fakeServer((line, socket) => socket.end(`${line.id} allow\n`))
    await assert.doesNotReject(async () => {
        const cleanup = await plugin.setup({} as any)
        if (typeof cleanup === "function") await cleanup()
    })
    const fake = fakeContext()
    fake.ctx.permission.reply = async () => {
        throw new Error("gone")
    }
    await start(fake)
    askShell(fake)
    await server.waitFor(1)
    await settle()
})
