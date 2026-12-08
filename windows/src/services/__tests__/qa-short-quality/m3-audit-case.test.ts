// Opt-in recorder for one M3 audit case (ThoughtVaultTests/Fixtures/M3LiveContentGate.json).
// Sends the source check and the content check of the fixed source and notule, like M3Gate.audit on macOS, through
// the production LLMService.complete with only the Tauri proxy replaced by fetch.
// Start it through scripts/qa/record-m3-windows-meetings.sh --case; skipped otherwise.
//   TV_M3_MODE=dry-run  no network: replays the recorded answers and prints prompt hashes.
//   TV_M3_MODE=record   at most 2 requests, no retries; key from VAULT_VALUE.
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";
import { expect, it, vi } from "vitest";
import { LLMService } from "../../llm";
import { auditNotule, auditSource, constraintSentences } from "../../notuleAudit";
import { useSettingsStore } from "../../../stores/settingsStore";

const mode = process.env.TV_M3_MODE;
const caseName = process.env.TV_M3_CASE;
const key = mode === "record" ? process.env.VAULT_VALUE ?? "" : "m3-dry-run-fake-key";
type ProxyRequest = { url: string; headers: Record<string, string>; body: string; timeout_seconds: number };
let transport: (request: ProxyRequest) => Promise<{ status: number; body: string }> = async () => { throw new Error("QA: no transport"); };
vi.mock("@tauri-apps/api/core", () => ({
  invoke: (command: string, args: { request: ProxyRequest }) => command === "log_write" ? Promise.resolve()
    : command === "proxy_request" ? transport(args.request) : Promise.reject(new Error(`QA: unexpected ${command}`)),
}));
vi.mock("../../tauriCommands", () => ({ loadCredential: async () => key }));

const sha256 = (text: string) => createHash("sha256").update(text, "utf8").digest("hex");
const CAP = 2;

it.runIf(!!caseName && (mode === "dry-run" || mode === "record"))("records one M3 audit case through the production Windows audit", async () => {
  const fixturePath = process.env.TV_M3_FIXTURE, dir = process.env.TV_M3_DIR;
  if (!fixturePath || !dir) throw new Error("TV_M3_FIXTURE and TV_M3_DIR are required");
  if (!key) throw new Error("VAULT_VALUE is empty: start via vault-exec OLLAMA_CLOUD_API");
  if (mode === "record" && existsSync(dir)) throw new Error(`${dir} exists; evidence is never overwritten`);
  const fixture = JSON.parse(readFileSync(fixturePath, "utf8"));
  const testCase = fixture.auditCases.find((c: { name: string }) => c.name === caseName);
  if (!testCase) throw new Error(`QA: no audit case named ${caseName}`);
  useSettingsStore.setState({ notulen_provider: "ollama", ollama_url: fixture.baseURL, ollama_model: fixture.model });

  type Exchange = { system: string; user: string; body: string; status?: number; response?: string; error?: string };
  const exchanges: Exchange[] = [];
  let stopped = false;
  transport = async request => {
    const [system, user] = JSON.parse(request.body).messages.map((message: { content: string }) => message.content);
    // Hard cap and no retries: after any failure nothing more leaves this machine.
    if (stopped || exchanges.length >= CAP) throw new Error("QA: request cap or earlier failure, not sent");
    const exchange: Exchange = { system, user, body: request.body };
    exchanges.push(exchange);
    if (mode === "dry-run") {
      const content = testCase.windows[exchanges.length - 1].response;
      exchange.status = 200;
      exchange.response = JSON.stringify({ model: fixture.model, choices: [{ index: 0, message: { role: "assistant", content }, finish_reason: "stop" }] });
      return { status: 200, body: exchange.response };
    }
    try {
      const response = await fetch(request.url, { method: "POST", headers: request.headers, body: request.body,
        signal: AbortSignal.timeout(request.timeout_seconds * 1000) });
      exchange.status = response.status;
      exchange.response = await response.text();
    } catch (error) {
      exchange.error = error instanceof Error ? error.message : String(error);
    }
    if (exchange.status !== 200) stopped = true;
    if (exchange.error) throw new Error(exchange.error);
    return { status: exchange.status!, body: exchange.response! };
  };

  // Same order and arguments as M3Gate.audit on macOS: the source check only warns, auditNotule decides.
  const request = (system: string, user: string) => LLMService.complete(system, user);
  let accepted = false, reason = "";
  try {
    await auditSource(testCase.source, "", request);
    await auditNotule(testCase.source, testCase.html, "", request, constraintSentences(testCase.source));
    accepted = true;
  } catch (error) {
    reason = error instanceof Error ? error.message : String(error);
  }

  const rows = exchanges.map((e, i) => ({
    exchange: `${testCase.name}[${i}]`, systemSha256: sha256(e.system), userSha256: sha256(e.user),
    matchesFixture: sha256(e.system) === testCase.windows[i].systemSha256 && sha256(e.user) === testCase.windows[i].userSha256,
  }));
  if (mode === "dry-run") {
    process.stdout.write(`M3_CASE_DRY_RUN ${JSON.stringify({ requests: exchanges.length, cap: CAP, rows, accepted, reason }, null, 1)}\n`);
    expect(exchanges.length).toBe(CAP);
    return;
  }

  // Raw evidence first, also after a failure: requests are bodies only (the key is a header and never stored).
  mkdirSync(dir, { recursive: true });
  const written: string[] = [];
  const write = (name: string, text: string) => { writeFileSync(resolve(dir, name), text, { flag: "wx" }); written.push(name); };
  const parsed = (raw?: string) => { try { return JSON.parse(raw ?? ""); } catch { return undefined; } };
  const modelText = (e: Exchange): string | undefined => parsed(e.response)?.choices?.[0]?.message?.content;
  exchanges.forEach((e, i) => {
    const label = `${testCase.name}-${i + 1}`;
    write(`${label}.request.json`, e.body);
    write(`${label}.response.json`, e.error ? `TRANSPORT ERROR: ${e.error}\n` : e.response ?? "");
    const text = modelText(e);
    if (typeof text === "string") write(`${label}.response.txt`, text);
  });
  write(`${testCase.name}.result.json`, JSON.stringify({
    name: testCase.name, scope: "Production Windows auditSource and auditNotule via LLMService.complete, Tauri proxy replaced by fetch",
    model: fixture.model, accepted, reason, expectAccept: testCase.expectAccept, rows,
  }, null, 2) + "\n");
  write("artifact-manifest.json", JSON.stringify(written.map(path => {
    const data = readFileSync(resolve(dir, path));
    return { path, sha256: createHash("sha256").update(data).digest("hex"), length: data.length };
  }), null, 2) + "\n");

  // Never keep anything that contains the key.
  if (written.some(name => readFileSync(resolve(dir, name), "utf8").includes(key))) {
    rmSync(dir, { recursive: true, force: true });
    throw new Error("QA: evidence contained the API key and was deleted");
  }

  const problems = [
    ...(exchanges.length === CAP ? [] : [`${exchanges.length} of ${CAP} requests sent`]),
    ...exchanges.filter(e => e.status !== 200).map(e => e.error ?? `HTTP ${e.status}`),
    ...exchanges.filter(e => parsed(e.response)?.model !== fixture.model).map(e => `model ${parsed(e.response)?.model}`),
    ...exchanges.filter(e => !modelText(e)?.trim()).map(() => "no model text"),
    // An unexpected verdict is a finding to report, never a new expectation.
    ...(accepted === testCase.expectAccept ? [] : [`verdict ${accepted ? "accepted" : "rejected"}, expected the opposite`]),
  ];
  if (problems.length) throw new Error(`QA: fixture not updated: ${problems.join("; ")}`);

  testCase.windows = exchanges.map(e => ({ systemSha256: sha256(e.system), userSha256: sha256(e.user), response: modelText(e) }));
  testCase.windowsReason = reason;
  const updated = JSON.stringify(fixture, null, 1);
  if (updated.includes(key)) throw new Error("QA: fixture would contain the API key");
  writeFileSync(fixturePath, updated);
  process.stdout.write(`M3_CASE_RECORDED ${JSON.stringify({ dir, requests: exchanges.length, accepted, reason })}\n`);
}, 25 * 60_000);
