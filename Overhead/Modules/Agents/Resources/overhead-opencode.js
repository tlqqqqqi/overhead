// UNTESTED against real OpenCode (not installed on the dev Mac): built from the V2 plugin docs and node tests with a fake context.
//
// Overhead's OpenCode server plugin (V2 API). Installed by Connect as
// ~/.config/opencode/plugins/overhead.js. It sends OpenCode's session, prompt, tool and
// permission events to Overhead's Unix socket as wire lines (agent "opencode", the Overhead
// event shape in Claude's vocabulary) and answers a permission request from the notch with
// ctx.permission.reply. OpenCode's own prompt stays up meanwhile; the first answer wins.
//
// Rules, as the shell bridge: never allow by default; no socket, no answer, a timeout or any
// other reply is no decision. Nothing here ever throws into OpenCode. Node built-ins only:
// a plain default export of { id, setup } is what OpenCode's loader decodes, so the
// @opencode/plugin package (whose Plugin.define is an identity helper) is not imported.

import net from "node:net"
import crypto from "node:crypto"
import os from "node:os"
import path from "node:path"

                                   
                                             

/// What the wire carries for a permission request while it waits.
                                                                       

const AGENT = "opencode"
const EVENT_WRITE_TIMEOUT_MS = 2000

function socketPath()         {
    return (
        process.env.OVERHEAD_AGENTS_SOCKET ||
        path.join(os.homedir(), "Library", "Application Support", "Overhead", "agents.sock")
    )
}

/// The bridge's deadline in seconds (OVERHEAD_BRIDGE_TIMEOUT, default 100).
function deadlineMs()         {
    const seconds = Number(process.env.OVERHEAD_BRIDGE_TIMEOUT)
    return (Number.isFinite(seconds) && seconds > 0 ? seconds : 100) * 1000
}

const isObject = (value         )                =>
    typeof value === "object" && value !== null && !Array.isArray(value)
const str = (value         )                     => (typeof value === "string" && value.length > 0 ? value : undefined)

/// OpenCode tool and permission action names -> the names Overhead's summary rules know.
function toolName(name        )         {
    switch (name) {
        case "shell":
        case "bash":
            return "Bash"
        case "edit":
        case "patch":
            return "Edit"
        case "write":
            return "Write"
        case "read":
            return "Read"
        default:
            return name
    }
}

/// A tool's input with OpenCode's camelCase path also under Claude's `file_path`.
function toolInput(input         )       {
    if (!isObject(input)) return {}
    const result       = { ...input }
    // UNVERIFIED: V2 tool input field `filePath` (V1 naming; not in the V2 docs read).
    if (typeof result.file_path !== "string" && typeof input.filePath === "string") result.file_path = input.filePath
    return result
}

/// Sends one line. For an event or a cancel the socket closes once written; for a permission
/// request the callback gets the first reply line, or null on silence, close, error or timeout.
function send(
    mode      ,
    event      ,
    onReply                                 ,
    id         = crypto.randomBytes(16).toString("hex"),
)                    {
    const line = JSON.stringify({ v: 1, mode, agent: AGENT, id, pid: process.pid, event }) + "\n"
    let finished = false
    const finish = (reply               ) => {
        if (finished) return
        finished = true
        clearTimeout(timer)
        socket.destroy()
        try {
            onReply?.(reply)
        } catch {}
    }
    let socket            
    try {
        socket = net.createConnection({ path: socketPath(), allowHalfOpen: true })
    } catch {
        try {
            onReply?.(null)
        } catch {}
        return null
    }
    const timer = setTimeout(() => finish(null), mode === "permission" ? deadlineMs() : EVENT_WRITE_TIMEOUT_MS)
    timer.unref?.()
    socket.on("error", () => finish(null))
    socket.on("close", () => finish(null))
    socket.on("connect", () => {
        if (mode !== "permission") {
            socket.end(line)
            socket.once("finish", () => finish(null))
        } else {
            // No half-close: the app reads up to the newline, and end-of-file then means this
            // request was let go (answered in OpenCode, timed out or the plugin stopped).
            socket.write(line)
        }
    })
    if (mode === "permission") {
        let buffer = ""
        socket.setEncoding("utf8")
        socket.on("data", (chunk        ) => {
            buffer += chunk
            const newline = buffer.indexOf("\n")
            if (newline >= 0) finish(buffer.slice(0, newline) === `${id} allow` ? "allow" : buffer.slice(0, newline) === `${id} deny` ? "deny" : null)
            else if (buffer.length > 4096) finish(null)
        })
        socket.on("end", () => finish(null))
    }
    return socket
}

/// The plugin's state for one OpenCode server.
function makeHandler(ctx     ) {
    const fallbackCwd         = str(ctx?.location?.directory) ?? process.cwd()
    const cwdBySession = new Map                ()
    const toolNames = new Map                ()
    const pending = new Map                 ()

    const base = (sessionID        , hookEventName        )       => ({
        hook_event_name: hookEventName,
        session_id: sessionID,
        cwd: cwdBySession.get(sessionID) ?? fallbackCwd,
    })
    const emit = (event      ) => {
        send("event", event)
    }

    function permissionAsked(data      ) {
        const requestID = str(data.id)
        const sessionID = str(data.sessionID)
        if (!requestID || !sessionID || pending.has(requestID)) return
        // Both shapes seen in OpenCode's docs: `permission` + `patterns` + `tool.callID` (the v1
        // schema) and `action` + `resources` + `source.id`.
        const action = str(data.permission) ?? str(data.action) ?? "unknown"
        const list = Array.isArray(data.patterns) ? data.patterns : data.resources
        const resources = Array.isArray(list) ? list.filter((r)              => typeof r === "string") : []
        const metadata = isObject(data.metadata) ? data.metadata : {}
        const name = toolName(action)
        let input      
        switch (name) {
            case "Bash":
                // UNVERIFIED: metadata.command (the docs only say resources hold the scanned commands).
                input = { command: str(metadata.command) ?? resources.join("\n") }
                break
            case "Edit":
            case "Write":
            case "Read":
                input = { file_path: resources[0] ?? "" }
                break
            case "webfetch":
                input = { url: resources[0] ?? "" }
                break
            default:
                input = { resources }
        }
        const event       = { ...base(sessionID, "PermissionRequest"), tool_name: name, tool_input: input }
        const source = isObject(data.source) ? data.source : undefined
        if (str(source?.id)) event.tool_use_id = source .id
        const tool = isObject(data.tool) ? data.tool : undefined
        if (str(tool?.callID)) event.tool_use_id = tool .callID
        if (str(data.message)) event.reason = data.message

        const entry          = { socket: null, done: false, id: crypto.randomBytes(16).toString("hex") }
        pending.set(requestID, entry)
        entry.socket = send("permission", event, (reply) => {
            if (entry.done) return
            entry.done = true
            pending.delete(requestID)
            if (reply === null) return
            const decision = reply === "allow" ? "once" : "reject"
            try {
                Promise.resolve(ctx.permission.reply({ sessionID, requestID, decision })).catch(() => {})
            } catch {}
        }, entry.id)
    }

    /// The user answered in OpenCode itself: never reply, close the notch's request.
    function permissionReplied(data      ) {
        const requestID = str(data.requestID)
        if (!requestID) return
        const entry = pending.get(requestID)
        if (!entry) return
        entry.done = true
        pending.delete(requestID)
        entry.socket?.destroy()
        // Tell the app the question is gone, so the notch drops it.
        send("cancel", {}, undefined, entry.id)
    }

    function onEvent(raw         ) {
        if (!isObject(raw) || typeof raw.type !== "string" || !isObject(raw.data)) return
        const data = raw.data
        const sessionID = str(data.sessionID)
        switch (raw.type) {
            case "session.created": {
                if (!sessionID) return
                // UNVERIFIED: Location.Ref field `directory` on session.created's `location`.
                const directory = isObject(data.location) ? str(data.location.directory) : undefined
                if (directory) cwdBySession.set(sessionID, directory)
                const event = base(sessionID, "SessionStart")
                if (isObject(data.model) && str(data.model.id)) event.model = data.model.id
                emit(event)
                return
            }
            case "session.tool.input.started":
                if (str(data.id) && str(data.name)) toolNames.set(data.id          , data.name          )
                return
            case "session.tool.called": {
                if (!sessionID || !str(data.id)) return
                const name = toolNames.get(data.id          ) ?? "unknown"
                emit({ ...base(sessionID, "PreToolUse"), tool_name: toolName(name), tool_input: toolInput(data.input), tool_use_id: data.id })
                return
            }
            case "session.tool.success":
            case "session.tool.failed": {
                if (!sessionID || !str(data.id)) return
                const name = toolNames.get(data.id          ) ?? "unknown"
                toolNames.delete(data.id          )
                emit({ ...base(sessionID, "PostToolUse"), tool_name: toolName(name), tool_use_id: data.id })
                return
            }
            case "session.idle":
                if (sessionID) emit(base(sessionID, "Stop"))
                return
            // UNVERIFIED: event type `session.deleted` and its `sessionID` field.
            case "session.deleted":
                if (!sessionID) return
                emit(base(sessionID, "SessionEnd"))
                cwdBySession.delete(sessionID)
                return
            case "permission.asked":
                permissionAsked(data)
                return
            case "permission.replied":
                permissionReplied(data)
                return
        }
    }

    function onPrompt(event     ) {
        const sessionID = str(event?.sessionID)
        if (!sessionID) return
        const prompt = str(event?.prompt?.text) ?? ""
        emit({ ...base(sessionID, "UserPromptSubmit"), prompt })
    }

    function close() {
        for (const entry of pending.values()) {
            entry.done = true
            entry.socket?.destroy()
        }
        pending.clear()
    }

    return { onEvent, onPrompt, close }
}

const EVENT_TYPES = [
    "session.created",
    "session.deleted",
    "session.idle",
    "session.tool.input.started",
    "session.tool.called",
    "session.tool.success",
    "session.tool.failed",
    "permission.asked",
    "permission.replied",
]

export default {
    id: "overhead",
    async setup(ctx     ) {
        const controller = new AbortController()
        let handler                                            
        try {
            handler = makeHandler(ctx)
            const h = handler
            try {
                await ctx.session.hook("prompt", (event         ) => {
                    try {
                        h.onPrompt(event)
                    } catch {}
                })
            } catch {}
            try {
                const stream = ctx.event.subscribe({ types: EVENT_TYPES, signal: controller.signal })
                void (async () => {
                    try {
                        for await (const event of stream) {
                            try {
                                h.onEvent(event)
                            } catch {}
                        }
                    } catch {}
                })()
            } catch {}
        } catch {}
        return () => {
            try {
                controller.abort()
                handler?.close()
            } catch {}
        }
    },
}
