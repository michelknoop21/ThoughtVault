const browser = navigator.userAgent.includes("Edg/") ? "edge" : "chrome";
const tabs = new Map();
let port;
function send() {
  const now = Date.now();
  for (const [tab, item] of tabs) if (now - item.time > 2200) tabs.delete(tab);
  if (!tabs.size) {
    if (port) {
      port.postMessage(browser + ":idle");
      port.disconnect();
      port = undefined;
    }
    return;
  }
  const calls = [...tabs.values()].map(item => item.state).filter(state => state !== "idle");
  const state = calls.length > 1 ? "idle" : calls[0] || "idle";
  if (!port) {
    port = chrome.runtime.connectNative("ai.thoughtvault.voys");
    port.onDisconnect.addListener(p => {
      void chrome.runtime.lastError;
      if (port === p) port = undefined;
    });
  }
  port.postMessage(browser + ":" + state);
}
chrome.runtime.onMessage.addListener((state, sender) => {
  if (sender.origin !== "https://webphone.voys.nl" || sender.frameId !== 0 ||
      !sender.tab || typeof state !== "string" || !/^(idle|(active|hold):[a-f0-9-]{36})$/.test(state)) return;
  tabs.set(sender.tab.id, { state, time: Date.now() });
  send();
});
chrome.tabs.onRemoved.addListener(tab => { if (tabs.delete(tab)) send(); });
// Never replay an old active signal if a content script freezes.
setInterval(() => {
  if ([...tabs.values()].some(item => Date.now() - item.time > 2200)) send();
}, 500);
