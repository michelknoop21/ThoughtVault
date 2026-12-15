import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { runInNewContext } from "node:vm";
import { randomUUID, createHash } from "node:crypto";

const source = name => readFileSync(new URL(name, import.meta.url), "utf8");

test("ringing, answer, hold, private consultation, resume and hangup", () => {
  let sessions = [], count = 0, changed, last;
  const call = (status, id = "private-session-id") => ({
    matches: selector => selector === ".status-" + status,
    getAttribute: name => name === "session-id" ? id : null,
  });
  runInNewContext(source("extension/status.js"), {
    document: {
      querySelector: selector => selector.includes("badge") ? { textContent: String(count) } : null,
      querySelectorAll: () => sessions,
    },
    chrome: { runtime: { sendMessage: async state => { last = state; } } },
    MutationObserver: class { constructor(cb) { changed = cb; } observe() {} },
    crypto: { randomUUID }, setInterval() {}, addEventListener() {},
  });
  function show(...items) { sessions = items; count = items.length; changed(); return last; }
  assert.equal(show(call("ringing")), "idle");
  const active = show(call("active"));
  assert.match(active, /^active:[a-f0-9-]{36}$/);
  const hold = active.replace("active", "hold");
  assert.equal(show(call("on_hold")), hold);
  assert.equal(show(call("on_hold"), call("active", "consult")), hold);
  assert.equal(show(call("active", "consult")), hold);
  sessions = []; changed();
  assert.equal(last, hold);
  assert.equal(show(call("active")), active);
  assert.equal(show(), "idle");
  assert.notEqual(show(call("active")), active);
});

test("only Voys top frames, reconnect and expire silent tabs", () => {
  let listener, tick, now = 0, connects = 0, disconnect;
  const messages = [];
  runInNewContext(source("extension/worker.js"), {
    chrome: { runtime: {
      onMessage: { addListener: fn => listener = fn },
      connectNative() {
        connects++;
        const port = { onDisconnect: { addListener: fn => disconnect = () => fn(port) },
          postMessage: m => messages.push(m), disconnect() {} };
        return port;
      },
    }, tabs: { onRemoved: { addListener() {} } } },
    navigator: { userAgent: "Edg/123" }, Date: { now: () => now },
    setInterval: fn => tick = fn,
  });
  const sender = { origin: "https://webphone.voys.nl", frameId: 0, tab: { id: 1 } };
  const state = "active:" + randomUUID();
  listener(state, { ...sender, frameId: 1 });
  listener(state, { ...sender, origin: "https://example.com" });
  listener("active:06123456", sender);
  assert.equal(connects, 0);
  listener(state, sender);
  assert.equal(messages.pop(), "edge:" + state);
  disconnect(); listener(state, sender);
  assert.equal(connects, 2);
  now = 4000; tick();
  assert.equal(messages.pop(), "edge:idle");
});

test("the Chrome store origin matches both native hosts and the Mac installer", () => {
  const manifest = JSON.parse(source("extension/manifest.json"));
  const id = createHash("sha256").update(Buffer.from(manifest.key, "base64")).digest("hex")
    .slice(0, 32).replace(/./g, c => String.fromCharCode(97 + parseInt(c, 16)));
  for (const file of ["../macos/Services/Voys.swift", "../windows/src-tauri/src/voys.rs"]) {
    assert.ok(source(file).includes(JSON.stringify(id)));
  }
  assert.ok(source("build-mac-host.sh").includes("chrome-extension://" + id + "/"));
  assert.deepEqual(manifest.content_scripts[0].matches, ["https://webphone.voys.nl/*"]);
});
