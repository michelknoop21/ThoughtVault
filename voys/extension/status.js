// Only the original session can resume after a consultation.
let original, id, previous;
function sample() {
  const count = document.querySelector("c-session-count [data-selector=badge]")?.textContent;
  const sessions = document.querySelectorAll("c-sessions c-session");
  if (count === "0") {
    original = id = undefined;
    return "idle";
  }
  if (!id && count === "1" && sessions.length === 1 && sessions[0].matches(".status-active")) {
    original = sessions[0].getAttribute("session-id");
    if (original) id = crypto.randomUUID();
  }
  if (!id) return "idle";
  const active = count === "1" && sessions.length === 1 &&
    sessions[0].getAttribute("session-id") === original &&
    sessions[0].matches(".status-active") && !document.querySelector("c-complete-attended-transfer");
  return (active ? "active:" : "hold:") + id;
}
function report(force) {
  const state = sample();
  if (force || state !== previous) {
    previous = state;
    chrome.runtime.sendMessage(state).catch(() => { previous = undefined; });
  }
}
new MutationObserver(() => report(false)).observe(document.body, {
  childList: true, subtree: true, attributes: true, attributeFilter: ["class", "session-id"],
});
report(true);
setInterval(() => report(true), 1000);
addEventListener("pagehide", () => chrome.runtime.sendMessage("idle").catch(() => {}));
