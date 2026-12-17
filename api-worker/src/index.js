export { GeminiLiveSession } from "./gemini-live.js";

var __defProp = Object.defineProperty;
var __name = (target, value) => __defProp(target, "name", { value, configurable: true });

// src/index.js
var __defProp2 = Object.defineProperty;
var __name2 = /* @__PURE__ */ __name((target, value) => __defProp2(target, "name", { value, configurable: true }), "__name");
var COUNTERS = ["asks", "deep_tasks", "dictation_seconds", "searches", "screen_help", "tts_chars", "route_calls"];
var LIGHT = "deepseek/deepseek-v4.1-flash";
var LIGHT_BACKUP = "claude-haiku-4-5-20251001";
var DEEP = "claude-sonnet-5-5";
const CODING_MODEL = "anthropic/claude-sonnet-5.5";
const CODING_MAX_TOKENS = 600;
var ROUTER_MODEL = "claude-haiku-4-5-20251001";
var TTS_MODEL = "google/gemini-3.8-flash-lite-tts";
var ASR_MODEL = "nvidia/nemotron-3.5-asr-streaming-multilingual-0.6b";
var VOICES = ["Kore", "Puck", "Zephyr", "Charon", "Aoede", "Sulafat", "Achird"];
var MAX_VISION_BYTES = 10 * 1024 * 1024;
var MAX_AUDIO_BYTES = 25 * 1024 * 1024;
var MAX_OUTPUT_TOKENS = { light: 4096, deep: 8192 };
var DEFAULT_OUTPUT_TOKENS = 4096;
function safeMaxTokens(value, tier) {
  if (value === void 0) return DEFAULT_OUTPUT_TOKENS;
  if (typeof value !== "number" || !Number.isSafeInteger(value) || value < 1) return null;
  return Math.min(value, MAX_OUTPUT_TOKENS[tier]);
}
function versionIsOlder(current, minimum) {
  const valid=v=>typeof v==='string' && /^\d{1,5}\.\d{1,5}\.\d{1,5}$/.test(v);
  if(!valid(minimum)) return false;
  if(!valid(current)) return true;
  const a=current.split('.').map(Number), b=minimum.split('.').map(Number);
  for(let i=0;i<3;i++) {if(a[i]!==b[i]) return a[i]<b[i];}
  return false;
}
__name(safeMaxTokens, "safeMaxTokens");
__name2(safeMaxTokens, "safeMaxTokens");
async function routeAllowed(env, uid) {
  if (!env.ROUTE_LIMITER || typeof env.ROUTE_LIMITER.limit !== "function") {
    console.error("route_limiter_unavailable");
    return "unavailable";
  }
  try {
    const result = await env.ROUTE_LIMITER.limit({ key: `route:${uid}` });
    if (result?.success === true) return "allowed";
    if (result?.success === false) return "limited";
    console.error("route_limiter_invalid_result");
    return "unavailable";
  } catch {
    console.error("route_limiter_unavailable");
    return "unavailable";
  }
}
__name(routeAllowed, "routeAllowed");
__name2(routeAllowed, "routeAllowed");
var CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, content-type, idempotency-key, x-bibbles-version",
  "Access-Control-Allow-Methods": "GET, POST, DELETE, OPTIONS",
  "Access-Control-Expose-Headers": "X-Bibbles-Task"
};
var json = /* @__PURE__ */ __name2((data, status = 200, extra = {}) => new Response(JSON.stringify(data), {
  status,
  headers: { "content-type": "application/json", ...CORS, ...extra }
}), "json");
var month = /* @__PURE__ */ __name2(() => (/* @__PURE__ */ new Date()).toISOString().slice(0, 7), "month");
function sb(env, path, init = {}) {
  return fetch(`${env.SUPABASE_URL}${path}`, {
    ...init,
    headers: {
      apikey: env.SUPABASE_SERVICE_ROLE_KEY,
      ...(env.SUPABASE_SERVICE_ROLE_KEY?.startsWith('eyJ') ? {authorization:`Bearer ${env.SUPABASE_SERVICE_ROLE_KEY}`} : {}),
      "content-type": "application/json",
      ...init.headers || {}
    }
  });
}
__name(sb, "sb");
__name2(sb, "sb");
async function getUserId(req, env) {
  const token = (req.headers.get("authorization") || "").replace(/^Bearer /i, "");
  if (!token) return null;
  const r = await fetch(`${env.SUPABASE_URL}/auth/v1/user`, {
    headers: { apikey: env.SUPABASE_ANON_KEY, authorization: `Bearer ${token}` }
  });
  if (!r.ok) return null;
  return (await r.json()).id;
}
__name(getUserId, "getUserId");
__name2(getUserId, "getUserId");
async function getConfig(env) {
  const r = await sb(env, "/rest/v1/app_config?select=key,value");
  if (!r.ok) throw new Error("configuration_unavailable");
  const rows = await r.json();
  if (!Array.isArray(rows) || rows.some((row) => !row || typeof row.key !== "string")) {
    throw new Error("configuration_invalid");
  }
  return Object.fromEntries(rows.map((x) => [x.key, x.value]));
}
__name(getConfig, "getConfig");
__name2(getConfig, "getConfig");
async function consume(env, uid, counter, amount, requestKey) {
  const r = await sb(env, "/rest/v1/rpc/consume_usage_once", {
    method: "POST",
    body: JSON.stringify({ p_user: uid, p_month: month(), p_counter: counter, p_amount: amount, p_request_key: requestKey })
  });
  if (!r.ok) throw new Error("usage_unavailable");
  const result = await r.json();
  if (typeof result?.allowed !== "boolean") throw new Error("usage_invalid");
  return result;
}
__name(consume, "consume");
__name2(consume, "consume");
var limitReached = /* @__PURE__ */ __name2((counter, c) => json({ error: "limit_reached", counter, plan: c.plan, used: c.used, limit: c.limit }, 429), "limitReached");
function usageError(counter, result) {
  if (result.duplicate) return json({ error: "request_in_progress" }, 409);
  if (!result.allowed) return limitReached(counter, result);
  return null;
}
function logRequest(env, ctx, uid, mode, model, status, started) {
  ctx.waitUntil(
    sb(env, "/rest/v1/request_log", {
      method: "POST",
      headers: { Prefer: "return=minimal" },
      body: JSON.stringify({ user_id: uid, mode, model, status, duration_ms: Date.now() - started })
    }).then((r) => { if(!r.ok) console.error(JSON.stringify({event:'request_log_failed',status:r.status})); },
      () => console.error(JSON.stringify({event:'request_log_unavailable'})))
  );
}
__name(logRequest, "logRequest");
__name2(logRequest, "logRequest");
function scrubObj(o) {
  if (o && typeof o === "object") {
    delete o.model;
    delete o.provider;
    if (o.message && typeof o.message === "object") delete o.message.model;
  }
  return o;
}
__name(scrubObj, "scrubObj");
__name2(scrubObj, "scrubObj");
function scrubSSE(body) {
  const dec = new TextDecoder();
  const enc = new TextEncoder();
  let buf = "";
  const fix = /* @__PURE__ */ __name2((line) => {
    if (!line.startsWith("data:")) return line;
    const p = line.slice(5).trim();
    if (!p || p === "[DONE]") return line;
    try {
      const event = JSON.parse(p);
      if (event?.type === "error" || event?.error) {
        return 'data: {"type":"error","error":{"type":"server_error","message":"The response was interrupted. Please try again."}}';
      }
      return "data: " + JSON.stringify(scrubObj(event));
    } catch {
      return "data: {}";
    }
  }, "fix");
  return body.pipeThrough(
    new TransformStream({
      transform(chunk, ctrl) {
        buf += dec.decode(chunk, { stream: true });
        const lines = buf.split("\n");
        buf = lines.pop();
        if (lines.length) ctrl.enqueue(enc.encode(lines.map(fix).join("\n") + "\n"));
      },
      flush(ctrl) {
        if (buf) ctrl.enqueue(enc.encode(fix(buf)));
      }
    })
  );
}
__name(scrubSSE, "scrubSSE");
__name2(scrubSSE, "scrubSSE");
function webCitations(lists, seen = new Set()) {
  const citations = [];
  for (const list of lists) {
    if (!Array.isArray(list)) continue;
    for (const annotation of list) {
      if (seen.size >= 8) return citations;
      const citation = annotation?.type === "url_citation" ? annotation.url_citation : null;
      if (typeof citation?.url !== "string") continue;
      let url;
      try {
        url = new URL(citation.url);
      } catch {
        continue;
      }
      if (url.protocol !== "https:" || !url.hostname || url.username || url.password || seen.has(url.href)) continue;
      seen.add(url.href);
      const title = typeof citation.title === "string" ? citation.title.trim() : "";
      citations.push({ type: "web_search_result_location", url: url.href, title: (title || url.hostname).slice(0, 90) });
    }
  }
  return citations;
}

function searchFinished(reason) {
  return reason === "stop" || reason === "length";
}

function openAIStreamToAnthropic(body, search = false) {
  const dec = new TextDecoder();
  const enc = new TextEncoder();
  let buf = "";
  let started = false;
  let finished = false;
  let nextIndex = 0;
  let textIdx = -1;
  let openIdx = -1;
  const toolIdx = {};
  let stop = "end_turn";
  let searchFinishReason;
  const seenCitations = new Set();
  let outTok = 0;
  const ev = /* @__PURE__ */ __name2((type, data) => enc.encode(`event: ${type}
data: ${JSON.stringify({ type, ...data })}

`), "ev");
  const start = /* @__PURE__ */ __name2((out) => {
    if (started) return;
    started = true;
    out.push(ev("message_start", {
      message: {
        id: "msg_" + crypto.randomUUID(),
        type: "message",
        role: "assistant",
        content: [],
        stop_reason: null,
        stop_sequence: null,
        usage: { input_tokens: 0, output_tokens: 0 }
      }
    }));
  }, "start");
  const closeOpen = /* @__PURE__ */ __name2((out) => {
    if (openIdx >= 0) {
      out.push(ev("content_block_stop", { index: openIdx }));
      openIdx = -1;
    }
  }, "closeOpen");
  const openText = (out) => {
    if (textIdx < 0 || openIdx !== textIdx) {
      closeOpen(out);
      textIdx = nextIndex++;
      openIdx = textIdx;
      out.push(ev("content_block_start", { index: textIdx, content_block: { type: "text", text: "" } }));
    }
  };
  const failSearch = (out, message) => {
    finished = true;
    out.push(ev("error", { error: { type: "api_error", message } }));
  };
  const finish = /* @__PURE__ */ __name2((out) => {
    if (finished) return;
    finished = true;
    start(out);
    closeOpen(out);
    out.push(ev("message_delta", { delta: { stop_reason: stop, stop_sequence: null }, usage: { output_tokens: outTok } }));
    out.push(ev("message_stop", {}));
  }, "finish");
  const handle = /* @__PURE__ */ __name2((line, out) => {
    if (finished || !line.startsWith("data:")) return;
    const p = line.slice(5).trim();
    if (!p) return;
    if (p === "[DONE]") {
      if (search && searchFinished(searchFinishReason)) finish(out);
      else if (search) failSearch(out, "Web search ended without a completion reason.");
      return;
    }
    let j;
    try {
      j = JSON.parse(p);
    } catch {
      if (search) failSearch(out, "Web search returned malformed data.");
      return;
    }
    if (!j || typeof j !== "object" || Array.isArray(j)) {
      if (search) failSearch(out, "Web search returned malformed data.");
      return;
    }
    const ch = j.choices?.[0];
    if (search && (j.error || (ch?.finish_reason && !searchFinished(ch.finish_reason)))) {
      failSearch(out, "The web search provider could not finish the request.");
      return;
    }
    start(out);
    if (j.usage?.completion_tokens) outTok = j.usage.completion_tokens;
    if (!ch) return;
    const d = ch.delta || {};
    if (typeof d.content === "string" && d.content) {
      openText(out);
      out.push(ev("content_block_delta", { index: textIdx, delta: { type: "text_delta", text: d.content } }));
    }
    if (search) {
      for (const citation of webCitations([d.annotations, ch.message?.annotations, ch.annotations], seenCitations)) {
        openText(out);
        out.push(ev("content_block_delta", { index: textIdx, delta: { type: "citations_delta", citation } }));
      }
    }
    for (const tc of d.tool_calls || []) {
      const k = tc.index ?? 0;
      if (toolIdx[k] === void 0) {
        closeOpen(out);
        toolIdx[k] = nextIndex++;
        openIdx = toolIdx[k];
        out.push(ev("content_block_start", {
          index: toolIdx[k],
          content_block: { type: "tool_use", id: tc.id || "toolu_" + crypto.randomUUID().replace(/-/g, ""), name: tc.function?.name || "", input: {} }
        }));
      }
      const args = tc.function?.arguments;
      if (args) out.push(ev("content_block_delta", { index: toolIdx[k], delta: { type: "input_json_delta", partial_json: args } }));
    }
    if (ch.finish_reason) {
      stop = ch.finish_reason === "tool_calls" ? "tool_use" : ch.finish_reason === "length" ? "max_tokens" : "end_turn";
      if (search) searchFinishReason = ch.finish_reason;
    }
  }, "handle");
  return body.pipeThrough(
    new TransformStream({
      transform(chunk, ctrl) {
        buf += dec.decode(chunk, { stream: true });
        const lines = buf.split("\n");
        buf = lines.pop();
        const out = [];
        for (const l of lines) handle(l, out);
        for (const o of out) ctrl.enqueue(o);
      },
      flush(ctrl) {
        const out = [];
        buf += dec.decode();
        if (buf) handle(buf, out);
        if (search) {
          if (!finished) failSearch(out, "The web search connection closed before completion.");
        } else {
          finish(out);
        }
        for (const o of out) ctrl.enqueue(o);
      }
    })
  );
}
__name(openAIStreamToAnthropic, "openAIStreamToAnthropic");
__name2(openAIStreamToAnthropic, "openAIStreamToAnthropic");
function callAnthropic(env, model, payload) {
  return fetch("https://api.anthropic.com/v1/messages", {
    method: "POST",
    headers: {
      "x-api-key": env.ANTHROPIC_API_KEY,
      "anthropic-version": "2023-06-01",
      "content-type": "application/json"
    },
    body: JSON.stringify({ ...payload, model })
  });
}
__name(callAnthropic, "callAnthropic");
__name2(callAnthropic, "callAnthropic");
function callOpenRouter(env, path, payload, signal) {
  return fetch(`https://openrouter.ai/api/v1${path}`, {
    method: "POST",
    headers: { authorization: `Bearer ${env.OPENROUTER_API_KEY}`, "content-type": "application/json" },
    body: JSON.stringify(payload),
    signal
  });
}
__name(callOpenRouter, "callOpenRouter");
__name2(callOpenRouter, "callOpenRouter");
var shouldFallback = /* @__PURE__ */ __name2((r) => !r || r.status >= 500 || r.status === 429 || r.status === 402 || r.status === 408, "shouldFallback");
function splitSystem(messages) {
  const sysMsg = (messages || []).find((m) => m.role === "system");
  const system = sysMsg ? typeof sysMsg.content === "string" ? sysMsg.content : void 0 : void 0;
  return { system, msgs: (messages || []).filter((m) => m.role !== "system") };
}
__name(splitSystem, "splitSystem");
__name2(splitSystem, "splitSystem");
function toOpenAI(body) {
  const msgs = [];
  if (body.system) {
    msgs.push({
      role: "system",
      content: typeof body.system === "string" ? body.system : body.system.map((b) => b.text || "").join("\n")
    });
  }
  for (const m of body.messages || []) {
    if (typeof m.content === "string") {
      msgs.push({ role: m.role, content: m.content });
      continue;
    }
    const parts = [];
    const toolCalls = [];
    const toolResults = [];
    for (const b of m.content || []) {
      if (b.type === "text") parts.push({ type: "text", text: b.text });
      else if (b.type === "image" && b.source?.type === "base64")
        parts.push({ type: "image_url", image_url: { url: `data:${b.source.media_type};base64,${b.source.data}` } });
      else if (b.type === "tool_use")
        toolCalls.push({ id: b.id, type: "function", function: { name: b.name, arguments: JSON.stringify(b.input || {}) } });
      else if (b.type === "tool_result")
        toolResults.push({
          role: "tool",
          tool_call_id: b.tool_use_id,
          content: typeof b.content === "string" ? b.content : JSON.stringify(b.content)
        });
    }
    for (const t of toolResults) msgs.push(t);
    if (parts.length || toolCalls.length) {
      const mm = { role: m.role, content: parts.length ? parts : null };
      if (toolCalls.length) mm.tool_calls = toolCalls;
      msgs.push(mm);
    }
  }
  return msgs;
}
__name(toOpenAI, "toOpenAI");
__name2(toOpenAI, "toOpenAI");
function toolsToOpenAI(body) {
  const out = {};
  if (Array.isArray(body.tools) && body.tools.length) {
    out.tools = body.tools.map((t) => ({
      type: "function",
      function: { name: t.name, description: t.description, parameters: t.input_schema }
    }));
    const tc = body.tool_choice;
    if (tc?.type === "auto") out.tool_choice = "auto";
    else if (tc?.type === "any") out.tool_choice = "required";
    else if (tc?.type === "tool") out.tool_choice = { type: "function", function: { name: tc.name } };
  }
  return out;
}
__name(toolsToOpenAI, "toolsToOpenAI");
__name2(toolsToOpenAI, "toolsToOpenAI");
function fromOpenAI(j, search = false) {
  const ch = j.choices?.[0];
  const msg = ch?.message || {};
  const content = [];
  if (msg.content) {
    const text = { type: "text", text: typeof msg.content === "string" ? msg.content : JSON.stringify(msg.content) };
    if (search) text.citations = webCitations([msg.annotations, ch?.annotations]);
    content.push(text);
  }
  for (const tc of msg.tool_calls || []) {
    let input = {};
    try {
      input = JSON.parse(tc.function?.arguments || "{}");
    } catch {
    }
    content.push({ type: "tool_use", id: tc.id, name: tc.function?.name, input });
  }
  const fr = ch?.finish_reason;
  return {
    id: "msg_" + crypto.randomUUID(),
    type: "message",
    role: "assistant",
    content,
    stop_reason: fr === "tool_calls" ? "tool_use" : fr === "length" ? "max_tokens" : "end_turn",
    usage: { input_tokens: j.usage?.prompt_tokens || 0, output_tokens: j.usage?.completion_tokens || 0 }
  };
}
__name(fromOpenAI, "fromOpenAI");
__name2(fromOpenAI, "fromOpenAI");
async function anthropicReply(r, stream, hdr) {
  if (stream) {
    return new Response(scrubSSE(r.body), {
      status: 200,
      headers: { "content-type": "text/event-stream", "cache-control": "no-cache", ...CORS, ...hdr }
    });
  }
  return json(scrubObj(await r.json()), 200, hdr);
}
__name(anthropicReply, "anthropicReply");
__name2(anthropicReply, "anthropicReply");
function b64(buf) {
  const u = new Uint8Array(buf);
  let s = "";
  for (let i = 0; i < u.length; i += 32768) s += String.fromCharCode(...u.subarray(i, i + 32768));
  return btoa(s);
}
__name(b64, "b64");
__name2(b64, "b64");
function wavSeconds(buf) {
  if (buf.byteLength < 44) return null;
  const dv = new DataView(buf);
  const tag = /* @__PURE__ */ __name2((o) => String.fromCharCode(dv.getUint8(o), dv.getUint8(o + 1), dv.getUint8(o + 2), dv.getUint8(o + 3)), "tag");
  if (tag(0) !== "RIFF" || tag(8) !== "WAVE") return null;
  if (dv.getUint32(4,true) + 8 !== buf.byteLength) return null;
  let byteRate = 0, dataBytes = 0;
  for (let pos=12; pos+8<=buf.byteLength;) {
    const kind=tag(pos), size=dv.getUint32(pos+4,true), start=pos+8;
    if (start+size>buf.byteLength) return null;
    if (kind==='fmt ') {
      if (size<16 || byteRate) return null;
      const format=dv.getUint16(start,true), channels=dv.getUint16(start+2,true);
      const rate=dv.getUint32(start+4,true), bits=dv.getUint16(start+14,true);
      byteRate=dv.getUint32(start+8,true);
      if (![1,3].includes(format) || ![1,2].includes(channels) || rate<8000 || rate>96000
          || ![8,16,24,32].includes(bits) || byteRate!==rate*channels*bits/8
          || dv.getUint16(start+12,true)!==channels*bits/8) return null;
    } else if (kind==='data') dataBytes+=size;
    pos=start+size+(size%2);
  }
  const seconds=byteRate && dataBytes ? Math.ceil(dataBytes/byteRate) : 0;
  return seconds>0 && seconds<=600 ? seconds : null;
}
__name(wavSeconds, "wavSeconds");
__name2(wavSeconds, "wavSeconds");
var upstreamError = /* @__PURE__ */ __name2(() => json({ error: "upstream_error" }, 502), "upstreamError");

// Bound the actual bytes read, not only a client-supplied Content-Length.
// null means invalid JSON; undefined means the request exceeded the limit.
async function readRouteBody(req, maxBytes = 40_000) {
  if (Number(req.headers.get("content-length")) > maxBytes) {
    await req.body?.cancel().catch(() => {});
    return undefined;
  }
  if (!req.body) return null;
  const reader = req.body.getReader();
  const decoder = new TextDecoder("utf-8", { fatal: true });
  let length = 0;
  let text = "";
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      length += value.byteLength;
      if (length > maxBytes) {
        await reader.cancel().catch(() => {});
        return undefined;
      }
      text += decoder.decode(value, { stream: true });
    }
    text += decoder.decode();
    return JSON.parse(text);
  } catch {
    await reader.cancel().catch(() => {});
    return null;
  } finally {
    reader.releaseLock();
  }
}

async function readAudio(req) {
  if (!req.body) return new ArrayBuffer(0);
  const reader=req.body.getReader(), chunks=[];
  let size=0;
  try {
    while(true) {
      const {done,value}=await reader.read();
      if(done) break;
      size+=value.byteLength;
      if(size>MAX_AUDIO_BYTES) {await reader.cancel();return null;}
      chunks.push(value);
    }
    const bytes=new Uint8Array(size);
    let offset=0;
    for(const chunk of chunks) {bytes.set(chunk,offset);offset+=chunk.byteLength;}
    return bytes.buffer;
  } finally {reader.releaseLock();}
}

var index_default = {
  async scheduled(event,env,ctx) {
    const cutoff=new Date(Date.now()-60*86400_000).toISOString();
    ctx.waitUntil((async()=>{
      try {
        const r=await sb(env,`/rest/v1/usage_requests?created_at=lt.${encodeURIComponent(cutoff)}`,{method:'DELETE'});
        console[r.ok?'log':'error'](JSON.stringify({event:'usage_ledger_cleanup',status:r.status}));
      } catch {console.error(JSON.stringify({event:'usage_ledger_cleanup_failed'}));}
    })());
  },
  async fetch(req, env, ctx) {
    if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
    const url = new URL(req.url);
    const path = url.pathname;
    const started = Date.now();
    try {
      const uid = await getUserId(req, env);
      if (!uid) return json({ error: "unauthorized" }, 401);
      const suppliedKey = req.headers.get("Idempotency-Key");
      if (suppliedKey && !/^[A-Za-z0-9_.:-]{1,128}$/.test(suppliedKey)) return json({error:"bad_request"},400);
      const requestKey = `${path}:${suppliedKey || crypto.randomUUID()}`;
      let config;
      try {
        config = await getConfig(env);
      } catch {
        console.error("configuration_unavailable");
        return json({ error: "maintenance" }, 503);
      }
      if (config.maintenance_mode === true) return json({ error: "maintenance" }, 503);
      if(req.method==='POST' && versionIsOlder(req.headers.get('X-Bibbles-Version') || '0.1.0',config.min_app_version)) {
        return json({error:'update_required'},426);
      }
      const disabled = Array.isArray(config.disabled_modes) ? config.disabled_modes : [];
      if (path === "/v1/live/gemini" && req.method === "GET") {
        if (env.GEMINI_LIVE_ENABLED !== "true" || !env.GEMINI_API_KEY ||
            !env.GEMINI_LIVE_SESSIONS || disabled.includes("gemini_live")) {
          return json({ error: "mode_disabled" }, 503);
        }
        if (req.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
          return json({ error: "upgrade_required" }, 426);
        }
        const model = env.GEMINI_LIVE_MODEL || "gemini-3.8-live";
        if (!/^gemini-[a-z0-9.-]{1,80}$/.test(model) || model === "gemini-live-1") {
          return json({ error: "live_model_unverified" }, 503);
        }
        const session = env.GEMINI_LIVE_SESSIONS.get(env.GEMINI_LIVE_SESSIONS.idFromName(uid));
        const relay = new URL("https://live.internal/session");
        relay.searchParams.set("screen", url.searchParams.get("screen") === "1" ? "1" : "0");
        return session.fetch(relay.href, { headers: { Upgrade: "websocket" } });
      }

      if (path === "/v1/route" && req.method === "POST") {
        if (disabled.includes("route")) return json({ error: "mode_disabled", mode: "route" }, 503);
        const allowance = await routeAllowed(env, uid);
        if (allowance === "unavailable") {
          return json({ error: "mode_disabled", mode: "route" }, 503);
        }
        if (allowance === "limited") {
          return json({ error: "rate_limited" }, 429, { "Retry-After": "60" });
        }
        const body = await readRouteBody(req);
        if (body === undefined) return json({ error: "payload_too_large" }, 413);
        const messages = Array.isArray(body?.messages) ? body.messages : [];
        const textOnly = messages.length > 0 && messages.length <= 2 && messages.every(
          (m) => (m.role === "user" || m.role === "assistant") && typeof m.content === "string"
        );
        const systemOk = typeof body?.system === "string" || Array.isArray(body?.system) && body.system.every((b) => b?.type === "text" && typeof b.text === "string");
        if (!textOnly || !systemOk) return json({ error: "bad_request" }, 400);
        const c = await consume(env, uid, "route_calls", 1, requestKey);
        const denied = usageError("route_calls", c);
        if (denied) return denied;
        const r = await callAnthropic(env, ROUTER_MODEL, {
          max_tokens: 40,
          temperature: 0,
          system: body.system,
          messages
        });
        logRequest(env, ctx, uid, "route", ROUTER_MODEL, r.status, started);
        if (!r.ok) return upstreamError(r.status);
        return json(scrubObj(await r.json()));
      }
      if (path === "/v1/me" && req.method === "GET") {
        const [p, u, l, b] = await Promise.all([
          sb(env, `/rest/v1/profiles?id=eq.${uid}&select=plan,plan_expires_at`),
          sb(env, `/rest/v1/usage?user_id=eq.${uid}&month=eq.${month()}&select=*`),
          sb(env, `/rest/v1/plan_limits?select=*`),
          sb(env, `/rest/v1/bonus_credits?user_id=eq.${uid}&select=counter,amount,expires_at`)
        ]);
        if (![p,u,l,b].every(response=>response.ok)) throw new Error("usage_unavailable");
        const profile = (await p.json())[0];
        const plan = profile?.plan && (!profile.plan_expires_at || Date.parse(profile.plan_expires_at)>Date.now()) ? profile.plan : "alpha";
        const usageRow = (await u.json())[0] || {};
        const limitsRow = (await l.json()).find((x) => x.plan === plan) || {};
        const now = Date.now();
        const bonus = {};
        for (const x of await b.json()) {
          if (!x.expires_at || new Date(x.expires_at).getTime() > now) bonus[x.counter] = (bonus[x.counter] || 0) + x.amount;
        }
        const usage = {};
        const limits = {};
        for (const k of COUNTERS) {
          usage[k] = usageRow[k] || 0;
          limits[k] = (limitsRow[k] || 0) + (bonus[k] || 0);
        }
        return json({ plan, month: month(), usage, limits, min_app_version: config.min_app_version ?? null });
      }
      if (path === "/v1/account" && req.method === "DELETE") {
        if (!env.BILLING?.fetch) return json({error:'account_delete_unavailable'},503);
        const response=await env.BILLING.fetch(new Request('https://billing.internal/v1/account', {
          method:'DELETE',headers:{Authorization:req.headers.get('Authorization')}
        }));
        const result=await response.json();
        return json(result,response.status);
      }
      if (req.method !== "POST") return json({ error: "not found" }, 404);
      if (path === "/v1/chat") {
        const body = await readRouteBody(req, 512*1024);
        if (body === undefined) return json({error:"payload_too_large"},413);
        const mode = body?.mode;
        if (!["ask", "nemotron", "search", "deep", "coding"].includes(mode)) return json({ error: "bad_request" }, 400);
        const systemValid = body.system == null || typeof body.system === "string" || Array.isArray(body.system) && body.system.every((part) => part?.type === "text" && typeof part.text === "string");
        if (!Array.isArray(body.messages) || !body.messages.length || !systemValid || body.stream !== void 0 && typeof body.stream !== "boolean") {
          return json({ error: "bad_request" }, 400);
        }
        const isCoding = mode === "coding";
        if (isCoding) {
          const message = body.messages[0];
          if (body.messages.length !== 1 || message?.role !== "user" ||
              typeof message.content !== "string" || !message.content.trim() ||
              message.content.length > 8_192 || typeof body.system !== "string" ||
              body.system.length > 2_048 || body.stream || body.tools !== undefined ||
              body.tool_choice !== undefined) {
            return json({ error: "bad_request" }, 400);
          }
        }
        const task = mode === "deep" || isCoding ? "deep" : "light";
        const maxTokens = safeMaxTokens(body.max_tokens, task);
        if (maxTokens === null) return json({ error: "bad_request" }, 400);
        if (disabled.includes(mode) || mode === "nemotron" && disabled.includes("ask")) {
          return json({ error: "mode_disabled", mode }, 503);
        }
        const counter = task === "deep" ? "deep_tasks" : mode === "search" ? "searches" : "asks";
        const c = await consume(env, uid, counter, 1, requestKey);
        const denied = usageError(counter,c);
        if (denied) return denied;
        const hdr = { "X-Bibbles-Task": task };
        const stream = !!body.stream;
        const hoisted = splitSystem(body.messages);
        const norm = {
          system: body.system ?? hoisted.system,
          messages: hoisted.msgs,
          tools: body.tools,
          tool_choice: body.tool_choice,
          max_tokens: maxTokens
        };
        if (isCoding) {
          const response = await callOpenRouter(env, "/chat/completions", {
            model: CODING_MODEL,
            messages: toOpenAI(norm),
            stream: false,
            max_tokens: Math.min(maxTokens, CODING_MAX_TOKENS),
            provider: { data_collection: "deny" },
            reasoning: { effort: "low" }
          });
          logRequest(env, ctx, uid, mode, CODING_MODEL, response.status, started);
          if (!response.ok) return upstreamError();
          return json(fromOpenAI(await response.json()), 200, hdr);
        }
        const aPayload = { max_tokens: norm.max_tokens, messages: norm.messages, stream };
        if (norm.system) aPayload.system = norm.system;
        if (norm.tools) aPayload.tools = norm.tools;
        if (norm.tool_choice) aPayload.tool_choice = norm.tool_choice;
        if (mode === "deep") {
          const r2 = await callAnthropic(env, DEEP, aPayload);
          logRequest(env, ctx, uid, mode, DEEP, r2.status, started);
          if (!r2.ok) return upstreamError();
          return anthropicReply(r2, stream, hdr);
        }
        const orPayload = {
          model: LIGHT,
          messages: toOpenAI(norm),
          stream,
          max_tokens: norm.max_tokens,
          provider: { data_collection: "deny" },
          reasoning: { enabled: false },
          ...toolsToOpenAI(norm)
        };
        if (mode === "search") orPayload.plugins = [{ id: "web", max_results: 5 }];
        let r = null;
        try {
          r = await callOpenRouter(env, "/chat/completions", orPayload);
        } catch {
          r = null;
        }
        if (shouldFallback(r)) {
          const fb = await callAnthropic(env, LIGHT_BACKUP, aPayload);
          logRequest(env, ctx, uid, mode, LIGHT_BACKUP, fb.status, started);
          if (!fb.ok) return upstreamError();
          return anthropicReply(fb, stream, hdr);
        }
        const ok = r;
        logRequest(env, ctx, uid, mode, LIGHT, ok.status, started);
        if (!ok.ok) return upstreamError();
        if (stream) {
          return new Response(openAIStreamToAnthropic(ok.body, mode === "search"), {
            status: 200,
            headers: { "content-type": "text/event-stream", "cache-control": "no-cache", ...CORS, ...hdr }
          });
        }
        const result = await ok.json();
        if (mode === "search" && (result?.error || !searchFinished(result?.choices?.[0]?.finish_reason))) return upstreamError();
        return json(fromOpenAI(result, mode === "search"), 200, hdr);
      }
      if (path === "/v1/vision") {
        const body = await readRouteBody(req, MAX_VISION_BYTES);
        if (body === undefined) return json({error:"payload_too_large"},413);
        if (!body || body.tier !== void 0 && !["light", "deep"].includes(body.tier)) {
          return json({ error: "bad_request" }, 400);
        }
        const systemValid = body.system == null || typeof body.system === "string" || Array.isArray(body.system) && body.system.every((part) => part?.type === "text" && typeof part.text === "string");
        if (!Array.isArray(body.messages) || !body.messages.length || !systemValid) return json({ error: "bad_request" }, 400);
        if (disabled.includes("vision")) return json({ error: "mode_disabled", mode: "vision" }, 503);
        const tier = body.tier || "light";
        const maxTokens = safeMaxTokens(body.max_tokens, tier);
        if (maxTokens === null) return json({ error: "bad_request" }, 400);
        const counter = tier === "deep" ? "deep_tasks" : "screen_help";
        const c = await consume(env, uid, counter, 1, requestKey);
        const denied = usageError(counter,c);
        if (denied) return denied;
        const hdr = { "X-Bibbles-Task": tier };
        const anthropicPayload = {
          max_tokens: maxTokens,
          system: body.system,
          messages: body.messages
        };
        if (body.tools) anthropicPayload.tools = body.tools;
        if (body.tool_choice) anthropicPayload.tool_choice = body.tool_choice;
        if (tier === "deep") {
          const r2 = await callAnthropic(env, DEEP, anthropicPayload);
          logRequest(env, ctx, uid, "vision-deep", DEEP, r2.status, started);
          if (!r2.ok) return upstreamError();
          return json(scrubObj(await r2.json()), 200, hdr);
        }
        const payload = {
          model: LIGHT,
          messages: toOpenAI(body),
          max_tokens: maxTokens,
          provider: { data_collection: "deny" },
          reasoning: { enabled: false },
          ...toolsToOpenAI(body)
        };
        let r = null;
        try {
          r = await callOpenRouter(env, "/chat/completions", payload);
        } catch {
          r = null;
        }
        if (shouldFallback(r)) {
          const fb = await callAnthropic(env, LIGHT_BACKUP, anthropicPayload);
          logRequest(env, ctx, uid, "vision-light", LIGHT_BACKUP, fb.status, started);
          if (!fb.ok) return upstreamError();
          return json(scrubObj(await fb.json()), 200, hdr);
        }
        logRequest(env, ctx, uid, "vision-light", LIGHT, r.status, started);
        if (!r.ok) return upstreamError();
        return json(fromOpenAI(await r.json()), 200, hdr);
      }
      if (path === "/v1/tts") {
        const body = await readRouteBody(req, 16*1024);
        if (body === undefined) return json({error:"payload_too_large"},413);
        if (!body || typeof body.text !== 'string') return json({error:"bad_request"},400);
        const text = String(body.text || "");
        if (!text) return json({ error: "text_required" }, 400);
        if (text.length > 2e3) return json({ error: "text_too_long", max: 2e3 }, 400);
        if (disabled.includes("tts")) return json({ error: "mode_disabled", mode: "tts" }, 503);
        const voice = VOICES.includes(body.voice) ? body.voice : "Kore";
        const c = await consume(env, uid, "tts_chars", text.length, requestKey);
        const denied = usageError("tts_chars",c);
        if (denied) return denied;
        const r = await callOpenRouter(env, "/audio/speech", {
          model: TTS_MODEL,
          input: text,
          voice,
          response_format: "pcm",
          provider: { data_collection: "deny" }
        });
        logRequest(env, ctx, uid, "tts", TTS_MODEL, r.status, started);
        if (!r.ok) return upstreamError();
        return new Response(r.body, {
          status: 200,
          headers: { "content-type": r.headers.get("content-type") || "audio/pcm", ...CORS }
        });
      }
      if (path === "/v1/transcribe") {
        if (disabled.includes('dictation') || disabled.includes('transcribe')) return json({error:'mode_disabled',mode:'dictation'},503);
        if (Number(req.headers.get('content-length'))>MAX_AUDIO_BYTES) return json({error:'payload_too_large'},413);
        const buf = await readAudio(req);
        if (!buf) return json({error:'payload_too_large'},413);
        if (buf.byteLength === 0) return json({ error: "audio_required" }, 400);
        if (buf.byteLength > MAX_AUDIO_BYTES) return json({ error: "payload_too_large" }, 413);
        const ct = req.headers.get("content-type") || "audio/wav";
        const fmt = ct.includes("wav") ? "wav" : ct.includes("mpeg") || ct.includes("mp3") ? "mp3" : ct.includes("flac") ? "flac" : ct.includes("ogg") ? "ogg" : ct.includes("webm") ? "webm" : ct.includes("mp4") || ct.includes("m4a") ? "m4a" : "wav";
        const langParam = (url.searchParams.get("language") || "").toLowerCase();
        const language = /^[a-z]{2}$/.test(langParam) ? langParam : "";
        const clipSecs = wavSeconds(buf);
        if (!clipSecs) return json({error:'unsupported_audio'},400);
        const reserved = await consume(env, uid, "dictation_seconds", clipSecs, requestKey);
        const denied = usageError("dictation_seconds",reserved);
        if (denied) return denied;
        const deepgram = /* @__PURE__ */ __name(async (waitMs) => {
          const dgLang = language ? `language=${language}` : "language=multi";
          const r = await fetch(`https://api.deepgram.com/v1/listen?model=nova-3&smart_format=true&${dgLang}`, {
            method: "POST",
            headers: { authorization: `Token ${env.DEEPGRAM_API_KEY}`, "content-type": ct },
            body: buf,
            signal: AbortSignal.timeout(waitMs)
          });
          if (!r.ok) return { ok: false, status: r.status };
          const out = await r.json();
          return {
            ok: true,
            status: r.status,
            model: "deepgram-nova-3",
            text: out?.results?.channels?.[0]?.alternatives?.[0]?.transcript || "",
            secs: Math.round(out?.metadata?.duration || 0) || clipSecs
          };
        }, "deepgram");
        const nemotron = /* @__PURE__ */ __name(async (waitMs) => {
          const orBody = { model: ASR_MODEL, input_audio: { data: b64(buf), format: fmt } };
          if (language) orBody.language = language;
          const r = await callOpenRouter(env, "/audio/transcriptions", orBody, AbortSignal.timeout(waitMs));
          if (!r.ok) return { ok: false, status: r.status };
          const j = await r.json();
          return {
            ok: true,
            status: r.status,
            model: ASR_MODEL,
            text: String(j.text || ""),
            secs: Math.ceil(Number(j.usage?.seconds)) || clipSecs
          };
        }, "nemotron");
        const attempts = [
          ["deepgram", deepgram, Math.min(1e4, 4e3 + clipSecs * 300)],
          ["nemotron", nemotron, Math.min(12e3, 5e3 + clipSecs * 500)]
        ];
        let result = null;
        let status = 0;
        for (const [name, run, waitMs] of attempts) {
          const t0 = Date.now();
          try {
            const res = await run(waitMs);
            status = res.status;
            console.log(JSON.stringify({event:'transcription_attempt',provider:name,status:res.status,duration_ms:Date.now()-t0}));
            if (res.ok) {
              result = res;
              break;
            }
          } catch (e) {
            console.error(JSON.stringify({event:'transcription_attempt_failed',provider:name,duration_ms:Date.now()-t0,error:e?.name || 'Error'}));
          }
        }
        if (!result) {
          logRequest(env, ctx, uid, "dictation", "asr", status || 504, started);
          return upstreamError();
        }
        const text = result.text;
        logRequest(env, ctx, uid, "dictation", result.model, status, started);
        return json({ text, duration_seconds: clipSecs });
      }
      return json({ error: "not found" }, 404);
    } catch (e) {
      console.error(JSON.stringify({event:"worker_request_failed",path,error:e?.name || "Error"}));
      return json({ error: "server_error" }, 500);
    }
  }
};
export {
  index_default as default, wavSeconds, safeMaxTokens, versionIsOlder
};

