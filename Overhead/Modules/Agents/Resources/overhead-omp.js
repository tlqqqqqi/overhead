// Overhead's omp (oh-my-pi) extension: reports omp sessions to the Overhead notch app.
//
// Installed as ~/.omp/agent/extensions/overhead.js (or loaded with `omp -e`). Each omp event
// below becomes one line on Overhead's Unix socket, in the wire contract's Overhead shape
// (Claude's hook vocabulary, agent "omp"):
//
//   session_start                         -> SessionStart
//   before_agent_start (reason "prompt")  -> UserPromptSubmit
//   tool_call                             -> PreToolUse
//   tool_result                           -> PostToolUse
//   agent_end (settled, or only waiting   -> Stop, with the background jobs still running
//     for background jobs)
//   a job that ends after that            -> SubagentStop, with the jobs left
//   agent_start on a job's result         -> TurnStart
//   session_shutdown                      -> SessionEnd
//   tool_approval_requested               -> PermissionRequest (mode permission when omp lets an
//                                            extension answer, else a progress event)
//
// Events are fire-and-forget: they never block omp, never throw, and a missing socket is
// silent. The extension never blocks a tool call; it answers omp's own approval dialog only
// with the notch's explicit answer, and never after the dialog was answered (then, or when the
// session ends, it withdraws the notch's question with a "cancel" line). `askOverhead` is
// for a guard that wants the notch to answer its own question; it resolves null on anything but
// a matching answer, so the guard falls back to its terminal prompt. No dependencies: Node built-ins only (omp runs on Bun).

import { connect } from "node:net";
import { randomBytes } from "node:crypto";

/** How long an event send may take before it is dropped. */
const EVENT_DEADLINE_MS = 2000;
/** How often the jobs left running after a turn are counted. */
const JOBS_INTERVAL_MS = 2000;
/** The bridge's default wait for an answer. */
const DEFAULT_ASK_TIMEOUT_MS = 100_000;
/** A reply longer than this is not `<id> allow|deny`. */
const MAX_REPLY_BYTES = 1024;

                                 

                      
                  
                                                                                          
                                                                                               
                                         
                                                                  
 

                  
                                                                               
 

                             
                      
                
                     
                       
                    
                       
 

/** Overhead's socket; OVERHEAD_AGENTS_SOCKET overrides it, as for the bridge. */
function socketPath()         {
    const override = process.env.OVERHEAD_AGENTS_SOCKET;
    if (override) return override;
    return `${process.env.HOME ?? ""}/Library/Application Support/Overhead/agents.sock`;
}

function requestId()         {
    return randomBytes(16).toString("hex");
}

function line(mode                                   , id        , event                         )         {
    return JSON.stringify({ v: 1, mode, agent: "omp", id, pid: process.pid, event }) + "\n";
}

/**
 * Sends one event line. Resolves once the line is written (or failed, or the deadline passed);
 * never rejects. The socket closes after the write; Overhead drops event connections itself.
 */
function sendEvent(event                         )                {
    return sendLine(line("event", requestId(), event));
}

/** Withdraws a pending permission request answered elsewhere (wire contract "Cancel"). */
function sendCancel(id        )                {
    return sendLine(line("cancel", id, {}));
}

/** Writes one line on a new connection and closes it; never rejects, never throws. */
function sendLine(text        )                {
    return new Promise((resolve) => {
        let done = false;
        let socket                                        ;
        const finish = () => {
            if (done) return;
            done = true;
            clearTimeout(timer);
            resolve();
        };
        const timer = setTimeout(() => {
            socket?.destroy();
            finish();
        }, EVENT_DEADLINE_MS);
        timer.unref?.();
        try {
            socket = connect(socketPath());
            socket.on("error", () => {
                socket?.destroy();
                finish();
            });
            socket.on("close", finish);
            socket.end(text, () => finish());
        } catch {
            finish();
        }
    });
}

                      
                                      
               
                                     
                                                                  
                   
 

/** One permission round-trip that can be dropped before Overhead answers. */
function ask(options                                     )             {
    let cancel = () => {};
    const id = requestId();
    const result = new Promise                 ((resolve) => {
        let done = false;
        let buffer = "";
        let socket                                        ;
        const finish = (decision                 ) => {
            if (done) return;
            done = true;
            clearTimeout(timer);
            socket?.destroy();
            resolve(decision);
        };
        cancel = () => finish(null);
        const decide = (reply        )                  => {
            if (reply.endsWith("\r")) reply = reply.slice(0, -1);
            if (reply === `${id} allow`) return "allow";
            if (reply === `${id} deny`) return "deny";
            return null;
        };
        const timeout = typeof options?.timeoutMs === "number" && options.timeoutMs > 0
            ? options.timeoutMs
            : DEFAULT_ASK_TIMEOUT_MS;
        const timer = setTimeout(() => finish(null), timeout);
        try {
            const event                          = {
                hook_event_name: "PermissionRequest",
                session_id: options.sessionId,
                cwd: options.cwd,
                tool_name: options.toolName,
                tool_input: options.toolInput ?? {},
            };
            if (typeof options.toolUseId === "string") event.tool_use_id = options.toolUseId;
            if (typeof options.reason === "string") event.reason = options.reason;
            const text = line("permission", id, event);
            socket = connect(socketPath());
            socket.setEncoding("utf8");
            socket.on("error", () => finish(null));
            socket.on("data", (chunk        ) => {
                buffer += chunk;
                const newline = buffer.indexOf("\n");
                if (newline >= 0) finish(decide(buffer.slice(0, newline)));
                else if (buffer.length > MAX_REPLY_BYTES) finish(null);
            });
            // A reply without a final newline still counts, as `head -n 1` does in the bridge.
            socket.on("end", () => finish(decide(buffer)));
            socket.on("close", () => finish(null));
            socket.write(text);
        } catch {
            finish(null);
        }
    });
    return { id, result, cancel: () => cancel() };
}

/**
 * Asks Overhead to answer a permission question. Resolves "allow" or "deny" only on the reply
 * `<id> allow|deny` for this request; null on no socket, timeout, another id or any other reply.
 * Never rejects.
 */
export function askOverhead(options            )                           {
    return ask(options).result;
}

function sessionOf(ctx            )                                             {
    try {
        const sessionId = ctx?.sessionManager?.getSessionId?.();
        if (typeof sessionId !== "string" || sessionId === "") return null;
        const cwd = typeof ctx.cwd === "string" ? ctx.cwd : process.cwd();
        return { session_id: sessionId, cwd };
    } catch {
        return null;
    }
}

/** The visible text of the last assistant message, if any. */
function lastAssistantText(messages         )                     {
    if (!Array.isArray(messages)) return undefined;
    for (let index = messages.length - 1; index >= 0; index--) {
        const message = messages[index];
        if (message?.role !== "assistant") continue;
        const content = message.content;
        if (typeof content === "string") return content;
        if (!Array.isArray(content)) return undefined;
        const text = content
            .filter((part     ) => part?.type === "text" && typeof part.text === "string")
            .map((part     ) => part.text)
            .join("");
        return text === "" ? undefined : text;
    }
    return undefined;
}

/** Builds and sends one event; anything going wrong is swallowed. */
function report(ctx            , name        , fields                               )                {
    try {
        const session = sessionOf(ctx);
        if (!session) return Promise.resolve();
        return sendEvent({ hook_event_name: name, ...session, ...fields() });
    } catch {
        return Promise.resolve();
    }
}

/** Tool inputs by call id, so an approval (whose event has no input) can show what it runs. */
const MAX_REMEMBERED_INPUTS = 64;

/** The background jobs running now, by count only; null when omp does not say. */
function runningJobs(ctx            )                                  {
    try {
        const running = ctx?.getAsyncJobSnapshot?.()?.running;
        return Array.isArray(running) ? running.map(() => ({ status: "running" })) : null;
    } catch {
        return null;
    }
}

export default function overhead(pi        )       {
    /** The finished turn whose jobs are watched; omp has no event for their end. */
    let watched                                                         = null;
    const sendJobs = (session                                         , jobs           ) =>
        sendEvent({ hook_event_name: "SubagentStop", ...session, background_tasks: jobs });
    const watchJobs = (ctx            , count        ) => {
        const session = sessionOf(ctx);
        if (!session || count === 0) return;
        const watch      = { session, count, timer: undefined };
        watched = watch;
        watch.timer = setInterval(() => {
            const jobs = runningJobs(ctx);
            if (jobs === null) return;
            // /fork gives this process a new session, and the jobs go with it.
            const current = sessionOf(ctx);
            if (current && current.session_id !== watch.session.session_id) {
                void sendJobs(watch.session, []);
                watch.session = current;
                watch.count = 0;
            }
            if (jobs.length !== watch.count) void sendJobs(watch.session, jobs);
            watch.count = jobs.length;
            if (watch.count === 0) clearInterval(watch.timer);
        }, JOBS_INTERVAL_MS);
        // Never keeps omp from exiting.
        watch.timer.unref?.();
    };
    /** Something new begins: its end tells what is left. A session left behind has nothing more. */
    const endWatch = (ctx            )          => {
        const watch = watched;
        if (!watch) return false;
        watched = null;
        clearInterval(watch.timer);
        const current = sessionOf(ctx);
        if (current && current.session_id !== watch.session.session_id) void sendJobs(watch.session, []);
        return true;
    };
    // Still watched here: no prompt began this turn, a job's result woke it.
    pi.on("agent_start", (_event, ctx) => {
        if (endWatch(ctx)) void report(ctx, "TurnStart", () => ({}));
    });

    const inputs = new Map                 ();
    const remember = (toolCallId         , input         ) => {
        if (typeof toolCallId !== "string") return;
        inputs.delete(toolCallId);
        inputs.set(toolCallId, input);
        while (inputs.size > MAX_REMEMBERED_INPUTS) inputs.delete(inputs.keys().next().value          );
    };
    /** Approvals waiting on the notch, by approval id. */
    const pending = new Map                    ();
    /** Answered elsewhere: close our request and tell Overhead to drop its question. */
    const withdraw = (approvalId        ) => {
        const request = pending.get(approvalId);
        if (!request) return;
        pending.delete(approvalId);
        request.cancel();
        void sendCancel(request.id);
    };

    pi.on("session_start", (_event, ctx) => {
        void report(ctx, "SessionStart", () => {
            const model = ctx?.model?.id;
            return typeof model === "string" ? { model } : {};
        });
    });

    pi.on("before_agent_start", (event, ctx) => {
        // "revive" restarts a session with no user prompt.
        if (event?.reason !== undefined && event.reason !== "prompt") return;
        if (typeof event?.prompt !== "string") return;
        endWatch(ctx);
        void report(ctx, "UserPromptSubmit", () => ({ prompt: event.prompt }));
    });

    pi.on("tool_call", (event, ctx) => {
        remember(event?.toolCallId, event?.input);
        void report(ctx, "PreToolUse", () => ({
            tool_name: event?.toolName,
            tool_input: event?.input ?? {},
            tool_use_id: event?.toolCallId,
        }));
    });

    pi.on("tool_result", (event, ctx) => {
        if (typeof event?.toolCallId === "string") inputs.delete(event.toolCallId);
        void report(ctx, "PostToolUse", () => ({
            tool_name: event?.toolName,
            tool_input: event?.input ?? {},
            tool_use_id: event?.toolCallId,
        }));
    });

    pi.on("agent_end", (event, ctx) => {
        if (event?.willContinue === true && event?.awaitingAsyncWork !== true) return;
        endWatch(ctx);
        const jobs = runningJobs(ctx);
        void report(ctx, "Stop", () => {
            const text = lastAssistantText(event?.messages);
            return {
                ...(text === undefined ? {} : { last_assistant_message: text }),
                ...(jobs === null ? {} : { background_tasks: jobs }),
            };
        });
        watchJobs(ctx, jobs?.length ?? 0);
    });

    // omp's own approval prompt. Overhead answers it only where omp lets an extension answer
    // (ctx.resolveToolApproval, answerable, an approvalId); otherwise the notch shows progress
    // only. The handler never waits for the notch: omp opens its dialog after it returns, and
    // the first answer wins. Silence leaves the dialog to the user.
    pi.on("tool_approval_requested", (event, ctx) => {
        try {
            const session = sessionOf(ctx);
            if (!session) return;
            const toolCallId = typeof event?.toolCallId === "string" ? event.toolCallId : undefined;
            const toolInput = event?.input ?? (toolCallId ? inputs.get(toolCallId) : undefined) ?? {};
            const compact = event?.prompt?.compact;
            const reason = typeof compact === "string" ? compact
                : typeof event?.reason === "string" ? event.reason
                : undefined;
            const approvalId = event?.approvalId;
            const resolve = ctx?.resolveToolApproval;
            const answerable = typeof resolve === "function" && event?.answerable !== false
                && typeof approvalId === "string" && approvalId !== "" && !pending.has(approvalId);
            if (!answerable) {
                void sendEvent({
                    hook_event_name: "PermissionRequest",
                    ...session,
                    tool_name: event?.toolName,
                    tool_input: toolInput,
                    ...(toolCallId ? { tool_use_id: toolCallId } : {}),
                    ...(reason !== undefined ? { reason } : {}),
                });
                return;
            }
            const request = ask({
                sessionId: session.session_id,
                cwd: session.cwd,
                toolName: event?.toolName,
                toolInput,
                toolUseId: toolCallId,
                reason,
            });
            pending.set(approvalId, request);
            const signal = event?.signal;
            const onAbort = () => withdraw(approvalId);
            if (signal?.aborted) withdraw(approvalId);
            else signal?.addEventListener?.("abort", onAbort, { once: true });
            void request.result.then((decision) => {
                signal?.removeEventListener?.("abort", onAbort);
                // Answered, aborted or resolved in the terminal meanwhile: never answer late.
                if (pending.get(approvalId) !== request) return;
                pending.delete(approvalId);
                if (decision === null) return;
                try {
                    void Promise.resolve(resolve.call(ctx, approvalId, decision === "allow" ? "once" : "deny"))
                        .catch(() => {});
                } catch {}
            });
        } catch {}
    });

    // The user (or an abort) answered first: drop the notch's request.
    pi.on("tool_approval_resolved", (event) => {
        const approvalId = event?.approvalId;
        if (typeof approvalId !== "string") return;
        withdraw(approvalId);
    });

    // omp may exit right after shutdown, so this one waits until the line is written
    // (bounded by the event deadline; instant when the socket is missing).
    pi.on("session_shutdown", async (_event, ctx) => {
        endWatch(ctx);
        await Promise.all([...pending.entries()].map(([approvalId, request]) => {
            pending.delete(approvalId);
            request.cancel();
            return sendCancel(request.id);
        }));
        await report(ctx, "SessionEnd", () => ({}));
    });
}
