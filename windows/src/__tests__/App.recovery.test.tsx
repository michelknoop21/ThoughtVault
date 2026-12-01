import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { useSupportStore } from "../stores/supportStore";
import App from "../App";
import { useSettingsStore } from "../stores/settingsStore";
import { useRecordingStore } from "../stores/recordingStore";
import { useSupportLifecycle } from "../hooks/useSupportLifecycle";

const mocks = vi.hoisted(() => ({
  hydrate: vi.fn(async () => {}),
  failChild: false,
  rootMounts: 0,
  rootCleanups: 0,
}));
vi.mock("../services/crashReporter", () => ({
  initCrashReporter: vi.fn(), reportFailure: vi.fn(async () => {}), markStage: vi.fn(),
  stageForStatus: () => null, failureFromTransition: () => null, processingDiagnostic: () => null,
}));
vi.mock("../stores/localTranscriptsStore", () => ({ useLocalTranscriptsStore: { getState: () => ({ hydrate: mocks.hydrate }) } }));
vi.mock("../hooks/useSupportLifecycle", () => ({ useSupportLifecycle: vi.fn() }));
vi.mock("../hooks/useGlobalRecordingHandler", async () => {
  const { useEffect } = await import("react");
  return { useGlobalRecordingHandler: () => useEffect(() => {
    mocks.rootMounts++;
    return () => { mocks.rootCleanups++; };
  }, []) };
});
vi.mock("../hooks/useUpdateCheck", () => ({ useUpdateCheck: () => ({ isUpdateAvailable: false, downloaded: false, installNow: async () => {} }) }));
vi.mock("../components/ui/UpdateBanner", () => ({ UpdateBanner: () => null }));
vi.mock("../components/layout/TitleBar", () => ({ TitleBar: () => null }));
vi.mock("../components/layout/Sidebar", () => ({ Sidebar: () => null }));
vi.mock("../components/ProcessingBar", () => ({ ProcessingBar: () => null }));
vi.mock("../components/support/IdentityGate", () => ({ IdentityGate: () => <p>naamscherm</p> }));
vi.mock("../components/onboarding/OnboardingWizard", () => ({ OnboardingWizard: () => <p>onboarding</p> }));
vi.mock("../pages/HomePage", () => ({ HomePage: () => {
  if (mocks.failChild) throw new Error("Transient child failure");
  return null;
} }));
vi.mock("../pages/RecordingPage", () => ({ RecordingPage: () => null }));
vi.mock("../pages/TranscriptsPage", () => ({ TranscriptsPage: () => null }));
vi.mock("../pages/SettingsPage", () => ({ SettingsPage: () => null }));
vi.mock("../pages/TasksPage", () => ({ TasksPage: () => null }));
vi.mock("../pages/PeoplePage", () => ({ PeoplePage: () => null }));

let root: Root;
beforeEach(async () => {
  useSupportStore.setState({ name: "Test", email: "test@example.com" });
  mocks.failChild = false;
  useSettingsStore.setState({ has_completed_onboarding: true });
  useRecordingStore.setState({ backgroundTasks: [] });
  root = createRoot(document.createElement("div"));
  await act(async () => root.render(<App />));
});
afterEach(async () => { await act(async () => root.unmount()); vi.clearAllMocks(); });

it("keeps support lifecycle mounted while local notes are still loading", async () => {
  await act(async () => root.unmount());
  let finish!: () => void;
  mocks.hydrate.mockImplementationOnce(() => new Promise<void>(resolve => { finish = resolve; }));
  vi.mocked(useSupportLifecycle).mockClear();
  const host = document.createElement("div");
  root = createRoot(host);
  await act(async () => root.render(<App />));
  expect(host.textContent).toBe("");
  expect(useSupportLifecycle).toHaveBeenCalled();
  await act(async () => finish());
});

it("keeps the root recording owner and a running task through child recovery", async () => {
  useRecordingStore.getState().addBackgroundTask({ task_id: "local-run", status: "generating", progress: 63, mode: "microphone", created_at: "2026-11-24" });
  const ownedTask = useRecordingStore.getState().backgroundTasks[0];
  await act(async () => root.unmount());
  const host = document.createElement("div");
  root = createRoot(host);
  await act(async () => root.render(<App />));
  const mounts = mocks.rootMounts;
  const cleanups = mocks.rootCleanups;
  const consoleError = vi.spyOn(console, "error").mockImplementation(() => {});
  mocks.failChild = true;
  await act(async () => root.render(<App />));
  expect(host.textContent).toContain("Opnieuw proberen");
  mocks.failChild = false;
  await act(async () => { Array.from(host.querySelectorAll("button")).find(button => button.textContent === "Opnieuw proberen")!.click(); });
  expect(mocks.rootMounts).toBe(mounts);
  expect(mocks.rootCleanups).toBe(cleanups);
  expect(useRecordingStore.getState().backgroundTasks).toEqual([ownedTask]);
  consoleError.mockRestore();
});

it.each([
  ["", "test@example.com"], ["Test", ""], ["Test", "test@"], ["   ", "test@example.com"],
])("requires identity for existing users (%s, %s)", async (name, email) => {
  await act(async () => root.unmount());
  useSettingsStore.setState({ has_completed_onboarding: true });
  useSupportStore.setState({ name, email });
  const host = document.createElement("div");
  root = createRoot(host);
  const mounts = mocks.rootMounts;
  vi.mocked(useSupportLifecycle).mockClear();
  await act(async () => root.render(<App />));
  expect(mocks.rootMounts).toBe(mounts + 1);
  expect(useSupportLifecycle).toHaveBeenCalled();
  expect(host.textContent).toContain("naamscherm");
});

it("gates before onboarding without stopping the root hooks", async () => {
  await act(async () => root.unmount());
  useSupportStore.setState({ name: "", email: "" });
  useSettingsStore.setState({ has_completed_onboarding: false });
  const host = document.createElement("div");
  root = createRoot(host);
  const mounts = mocks.rootMounts;
  vi.mocked(useSupportLifecycle).mockClear();
  await act(async () => root.render(<App />));
  expect(mocks.rootMounts).toBe(mounts + 1);
  expect(useSupportLifecycle).toHaveBeenCalled();
  expect(host.textContent).toContain("naamscherm");
  expect(host.textContent).not.toContain("onboarding");
  await act(async () => useSupportStore.setState({ name: "Test", email: "test@example.com" }));
  expect(host.textContent).toContain("onboarding");
});
