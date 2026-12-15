import { VoysMonitor } from "./components/Voys";
import { refreshProfileAccess } from "./services/prospectFlow";
import { BrowserRouter, Routes, Route, Navigate, useNavigate, useLocation } from "react-router-dom";
import { useContext, useEffect, useState } from "react";
import { startSupportOwner } from "./services/supportOwner";
import { UpdateContext } from "./contexts/UpdateContext";
import { useUpdateCheck } from "./hooks/useUpdateCheck";
import { UpdateBanner } from "./components/ui/UpdateBanner";
import { TitleBar } from "./components/layout/TitleBar";
import { Sidebar } from "./components/layout/Sidebar";
import { ErrorBoundary } from "./components/ui/ErrorBoundary";
import { InfoBarHost } from "./components/ui/InfoBar";
import FeedbackWidget from "./components/FeedbackWidget";
import { HomePage } from "./pages/HomePage";
import { RecordingPage } from "./pages/RecordingPage";
import { TranscriptsPage } from "./pages/TranscriptsPage";
import { SettingsPage } from "./pages/SettingsPage";
import { TasksPage } from "./pages/TasksPage";
import { PeoplePage } from "./pages/PeoplePage";
import { ProcessingBar } from "./components/ProcessingBar";
import { IdentityGate } from "./components/support/IdentityGate";
import { isCompleteIdentity, useSupportStore } from "./stores/supportStore";
import { OnboardingWizard } from "./components/onboarding/OnboardingWizard";
import { useProfilesStore } from "./stores/profilesStore";
import { useSettingsStore } from "./stores/settingsStore";
import { useLocalTranscriptsStore } from "./stores/localTranscriptsStore";
import { initCrashReporter } from "./services/crashReporter";
import { installClickPath, installConsoleForwarding, logRoute } from "./services/appLog";
import { syncMcpServer } from "./services/mcp/server";
import { useGlobalRecordingHandler } from "./hooks/useGlobalRecordingHandler";
import { useSupportLifecycle } from "./hooks/useSupportLifecycle";

initCrashReporter(); installConsoleForwarding(); installClickPath();



function AppShell({ children }: { children: React.ReactNode }) {
  const {isUpdateAvailable, latestVersion, downloadUrl, nativeUpdate, downloaded, installNow} = useContext(UpdateContext)!;
  const dismissed = useSettingsStore(s => s.dismissed_update_version);
  const updateSettings = useSettingsStore(s => s.updateSettings);
  return (
    <>
      <div className="app-shell">
        <a href="#main-content" className="skip-link">Ga naar hoofdinhoud</a>
        <VoysMonitor />
        <TitleBar />
        <div style={{ flex: 1, display: "flex", minHeight: 0 }}>
          <Sidebar updateAvailable={isUpdateAvailable} />
          <main className="app-main" id="main-content">
            <ProcessingBar />
            {isUpdateAvailable && latestVersion && dismissed !== latestVersion && <UpdateBanner downloaded={downloaded} onInstall={installNow} nativeUpdate={nativeUpdate} version={latestVersion} downloadUrl={downloadUrl} onDismiss={() => updateSettings({dismissed_update_version:latestVersion})} />}
            <div className="app-main-content">
              {children}
            </div>
          </main>
        </div>
      </div>
    </>
  );
}

function KeyboardShortcuts() {
  const navigate = useNavigate();

  useEffect(() => {
    function handleKeyDown(e: KeyboardEvent) {
      // Ignore if user is typing in an input/textarea/contenteditable
      const target = e.target as HTMLElement;
      if (
        target.tagName === "INPUT" ||
        target.tagName === "TEXTAREA" ||
        target.isContentEditable
      ) {
        return;
      }

      const ctrl = e.ctrlKey || e.metaKey;

      // Ctrl+1..6 mirrors the macOS navigation order
      if (ctrl && e.key === "1") { e.preventDefault(); navigate("/"); }
      if (ctrl && e.key === "2") { e.preventDefault(); navigate("/recording"); }
      if (ctrl && e.key === "3") { e.preventDefault(); navigate("/tasks"); }
      if (ctrl && e.key === "4") { e.preventDefault(); navigate("/transcripts"); }
      if (ctrl && e.key === "5") { e.preventDefault(); navigate("/people"); }
      if (ctrl && e.key === "6") { e.preventDefault(); navigate("/settings"); }

      // Ctrl+N = New recording
      if (ctrl && e.key === "n") { e.preventDefault(); navigate("/recording"); }

      // Ctrl+F = Focus search in transcripts
      if (ctrl && e.key === "f") { e.preventDefault(); navigate("/transcripts"); }

      // Escape = Close modals (handled by individual components)

      // Production document reload is denied by the native main navigation guard.
    }

    window.addEventListener("keydown", handleKeyDown);
    return () => window.removeEventListener("keydown", handleKeyDown);
  }, [navigate]);

  return null;
}

function InboxRoute() {
  const { search } = useLocation();
  return <FeedbackWidget key={search} inbox={new URLSearchParams(search).get("nieuw") === "1" ? "unread" : "list"} />;
}

function ProtectedRoutes() {
  const identityMissing = useSupportStore(s => !isCompleteIdentity(s.name, s.email));
  const has_completed_onboarding = useSettingsStore(s => s.has_completed_onboarding);
  const location = useLocation();
  useEffect(() => logRoute(location.pathname), [location.pathname]);
  const showLocalProfiles = useProfilesStore((s) => s.showLocalProfiles);
  useEffect(() => { void refreshProfileAccess(); }, []);
  useEffect(() => { showLocalProfiles(); }, [showLocalProfiles]);

  if (identityMissing) {
    return <div className="app-shell"><TitleBar /><IdentityGate /></div>;
  }

  if (!has_completed_onboarding) {
    return (
      <div className="app-shell">
        <OnboardingWizard />
      </div>
    );
  }

  return (
    <AppShell>
      <KeyboardShortcuts />
      <Routes>
        <Route path="/"            element={<HomePage />} />
        <Route path="/meldingen"    element={<InboxRoute />} />
        <Route path="/recording"   element={<RecordingPage />} />
        <Route path="/tasks"       element={<TasksPage />} />
        <Route path="/transcripts" element={<TranscriptsPage />} />
        <Route path="/profiles"    element={<Navigate to="/settings?tab=notulen" replace />} />
        <Route path="/people"      element={<PeoplePage />} />
        <Route path="/settings"    element={<SettingsPage />} />
        <Route path="*"            element={<Navigate to="/" replace />} />
      </Routes>
    </AppShell>
  );
}

export default function App() {
  const updates = useUpdateCheck();
  useEffect(startSupportOwner, []);
  useGlobalRecordingHandler();
  useSupportLifecycle();
  const [localReady, setLocalReady] = useState(false);
  const [localLoadError, setLocalLoadError] = useState<string | null>(null);

  async function loadLocalNotes() {
    try {
      await useLocalTranscriptsStore.getState().hydrate();
      setLocalReady(true);
      setLocalLoadError(null);
    } catch (error) {
      setLocalLoadError(error instanceof Error ? error.message : "Lokale notulen laden mislukt");
    }
  }

  useEffect(() => { void loadLocalNotes(); }, []);

  const mcpEnabled = useSettingsStore((s) => s.mcp_enabled);
  useEffect(() => {
    if (!("__TAURI_INTERNALS__" in window)) return;
    return syncMcpServer(mcpEnabled);
  }, [mcpEnabled]);

  // One-time migration of recordings from %APPDATA% (Roaming) to %LOCALAPPDATA% (Local).
  // Roaming was getting picked up by OneDrive Known Folder Move and roaming profiles,
  // which locked WAV files mid-upload and caused "field required" 422s on the server.
  useEffect(() => {
    if (!("__TAURI_INTERNALS__" in window)) return;
    (async () => {
      try {
        const { migrateRecordingsDir } = await import("./services/tauriCommands");
        const moved = await migrateRecordingsDir();
        if (moved > 0) {
          console.log(`[App] Migrated ${moved} recording(s) to %LOCALAPPDATA%`);
        }
      } catch (err) {
        console.warn("[App] Recording-dir migration failed:", err);
      }
    })();
  }, []);

  // The approved desktop design uses the same night palette on every platform.
  useEffect(() => {
    document.documentElement.dataset.theme = "dark";
  }, []);

  if (!localReady) {
    return localLoadError ? (
      <div className="empty-state">
        <p>Lokale notulen konden niet worden geladen: {localLoadError}</p>
        <button className="btn btn-accent" onClick={() => void loadLocalNotes()}>Opnieuw proberen</button>
      </div>
    ) : null;
  }

  return (
    <UpdateContext.Provider value={updates}>
    <ErrorBoundary>
      <BrowserRouter>
        <div style={{ height: "100%" }}>
          <Routes>
            <Route path="/*"     element={<ProtectedRoutes />} />
          </Routes>
          <InfoBarHost />
        </div>
      </BrowserRouter>
    </ErrorBoundary>
    </UpdateContext.Provider>
  );
}
