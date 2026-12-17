import test from "node:test";
import assert from "node:assert/strict";
import worker from "../src/index.js";
import { bridgeGemini } from "../src/gemini-live.js";

class Socket extends EventTarget {
  messages = [];
  send(message) { this.messages.push(JSON.parse(message)); }
  close(code) { this.closeCode = code; }
  receive(message, binary = false) {
    const data = JSON.stringify(message);
    this.dispatchEvent(new MessageEvent("message", {
      data: binary ? new TextEncoder().encode(data).buffer : data,
    }));
  }
}

function fixture(t, screen = true) {
  const client = new Socket();
  const google = new Socket();
  let time = 1000;
  const close = bridgeGemini(client, google, { model: "gemini-3.8-live", screen, now: () => time });
  t.after(close);
  return { client, google, advance: n => time += n };
}

test("setup gates media and translates PCM, captions, JPEG and interruptions", t => {
  const { client, google, advance } = fixture(t);
  assert.equal(google.messages[0].setup.model, "models/gemini-3.8-live");
  assert.deepEqual(google.messages[0].setup.outputAudioTranscription, {});
  google.receive({ setupComplete: {} }, true);
  assert.deepEqual(client.messages, [{ type: "ready" }]);
  client.receive({ type: "audio", data: "AAE=" });
  assert.equal(google.messages.at(-1).realtimeInput.audio.mimeType, "audio/pcm;rate=16000");
  client.receive({ type: "video", data: "AAE=" });
  client.receive({ type: "video", data: "AAI=" });
  assert.equal(google.messages.filter(m => m.realtimeInput?.video).length, 1);
  advance(1000);
  client.receive({ type: "video", data: "AAM=" });
  assert.equal(google.messages.filter(m => m.realtimeInput?.video).length, 2);
  google.receive({ serverContent: { outputTranscription: { text: "हाँ, बिल्कुल" },
    modelTurn: { parts: [{ inlineData: { mimeType: "audio/pcm;rate=24000", data: "AAE=" } }] } } });
  assert.deepEqual(client.messages.slice(-2), [{ type: "caption", text: "हाँ, बिल्कुल" }, { type: "audio", data: "AAE=" }]);
  google.receive({ serverContent: { inputTranscription: { text: "Click Next", finished: true } } });
  assert.deepEqual(client.messages.at(-1), { type: "input_caption", text: "Click Next", finished: true });
  google.receive({ serverContent: { interrupted: true } });
  assert.equal(client.messages.at(-1).type, "interrupted");
});

test("ignores duplicate and canceled calls, preserves call IDs, clears state on reconnect", t => {
  const call = { id: "gemini-01", name: "highlight_element", args: { version: "v1", targetID: "x" } };
  const old = fixture(t);
  old.google.receive({ setupComplete: {} });
  old.google.receive({ toolCall: { functionCalls: [call, call] } });
  assert.equal(old.client.messages.filter(m => m.type === "call").length, 1);
  old.client.receive({ type: "result", id: call.id, response: { error: "stale" } });
  const result = old.google.messages.at(-1).toolResponse.functionResponses[0];
  assert.deepEqual(result, { id: call.id, name: call.name, response: { error: "stale" } });
  old.google.receive({ toolCall: { functionCalls: [{ ...call, id: "gemini-02" }] } });
  old.google.receive({ toolCallCancellation: { ids: ["gemini-02"] } });
  old.client.receive({ type: "result", id: "gemini-02", response: { highlighted: true } });
  assert.equal(old.google.messages.at(-1).toolResponse.functionResponses[0].id, call.id);
  old.google.dispatchEvent(new Event("close"));
  const next = fixture(t);
  next.google.receive({ setupComplete: {} });
  next.client.receive({ type: "result", id: call.id, response: { highlighted: true } });
  assert.equal(next.google.messages.length, 1);
});

test("a click proposal has one matching result and never crosses a reconnect", t => {
  const { client, google } = fixture(t);
  const call = { id: "nav", name: "click_element", args: { version: "previous", targetID: "next" } };
  google.receive({ setupComplete: {} });
  google.receive({ toolCall: { functionCalls: [call, call] } });
  assert.equal(client.messages.filter(m => m.type === "call").length, 1);
  client.receive({ type: "result", id: "nav", response: { error: "Screen changed before approval." } });
  client.receive({ type: "result", id: "nav", response: { pressed: true } });
  assert.equal(google.messages.length, 2);
  assert.deepEqual(google.messages.at(-1).toolResponse.functionResponses[0], {
    id: "nav", name: "click_element", response: { error: "Screen changed before approval." },
  });
});

test("denies pre-setup audio, unapproved screen sharing, and unknown tools", t => {
  const preflight = fixture(t);
  preflight.client.receive({ type: "audio", data: "AAE=" });
  assert.equal(preflight.client.closeCode, 1008);
  const audioOnly = fixture(t, false);
  audioOnly.google.receive({ setupComplete: {} });
  audioOnly.google.receive({ toolCall: { functionCalls: [{ id: "click-1", name: "exec_shell" }] } });
  assert.equal(audioOnly.google.messages.at(-1).toolResponse.functionResponses[0].response.error, "tool_not_allowed");
  assert.equal(audioOnly.client.messages.length, 1);
  audioOnly.client.receive({ type: "video", data: "AAE=" });
  assert.equal(audioOnly.client.closeCode, 1008);
});

test("worker requires auth and opt-in and forwards only screen choice to account-scoped binding", async t => {
  t.mock.method(globalThis, "fetch", async url => new Response(
    String(url).includes("/auth/") ? JSON.stringify({ id: "some-user" }) : "[]",
  ));
  let forwarded;
  const env = {
    SUPABASE_URL: "https://test.invalid", GEMINI_API_KEY: "test-only",
    GEMINI_LIVE_SESSIONS: {
      idFromName: id => id,
      get: id => ({ fetch: (url, init) => {
        forwarded = [id, url, init];
        return new Response(null, { status: 204 });
      } }),
    },
  };
  const url = "https://worker.invalid/v1/live/gemini?screen=1";
  const req = () => new Request(url, { headers: { Authorization: "Bearer test-token", Upgrade: "websocket" } });
  assert.equal((await worker.fetch(new Request(url), env)).status, 401);
  assert.equal((await worker.fetch(req(), env)).status, 503);
  env.GEMINI_LIVE_ENABLED = "true";
  env.GEMINI_LIVE_MODEL = "gemini-live-1";
  assert.equal((await worker.fetch(req(), env)).status, 503);
  env.GEMINI_LIVE_MODEL = "gemini-3.8-live";
  assert.equal((await worker.fetch(req(), env)).status, 204);
  assert.deepEqual(forwarded, ["some-user", "https://live.internal/session?screen=1", { headers: { Upgrade: "websocket" } }]);
});

test("app plan uses a version only, consumes one result and requires screen consent", t => {
  const { client, google } = fixture(t);
  const declaration = google.messages[0].setup.tools[0].functionDeclarations.find(d => d.name === "run_app_plan");
  assert.deepEqual(Object.keys(declaration.parameters.properties), ["version"]);
  const call = { id: "layout", name: "run_app_plan", args: { version: "v1" } };
  google.receive({ setupComplete: {} });
  google.receive({ serverContent: { inputTranscription: { text: "Open Notes", finished: true } } });
  google.receive({ toolCall: { functionCalls: [call, call] } });
  assert.equal(client.messages.filter(m => m.type === "call").length, 1);
  client.receive({ type: "result", id: call.id, response: { dispatched: true } });
  assert.deepEqual(google.messages.at(-1).toolResponse.functionResponses[0],
    { id: call.id, name: call.name, response: { dispatched: true } });
  const mic = fixture(t, false);
  mic.google.receive({ setupComplete: {} });
  mic.google.receive({ toolCall: { functionCalls: [call] } });
  assert.equal(mic.client.messages.some(m => m.type === "call"), false);
  google.receive({ serverContent: { interrupted: true }, toolCall: { functionCalls: [{ ...call, id: "late" }] } });
  assert.equal(client.messages.at(-1).type, "interrupted");
  assert.equal(client.messages.filter(m => m.type === "call").length, 1);
});
