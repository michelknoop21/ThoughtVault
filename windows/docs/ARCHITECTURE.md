# ThoughtVault Windows: Architecture

_Last updated: 2026-11-24_

The app runs without a ThoughtVault server or account. Recording, transcription, note generation and storage happen on the PC. Network calls only go to services the user sets up (an AI provider, a cloud speech-to-text endpoint, Prospect Flow, Obsidian) plus the support relay and the update feed.

## Layers

```
+-----------------------------+
|     React 19 Frontend       |  WebView2
|  TypeScript · Tailwind CSS  |
|  Zustand                    |
+-----------+-----------------+
            | Tauri IPC
+-----------+-----------------+
|     Rust Backend (Tauri 2)  |
|  cpal · whisper-rs · keyring|
|  reqwest                    |
+-----------------------------+
```

## Frontend

```
src/
  components/   layout, onboarding, recording, settings, support, tasks, transcripts
  hooks/        useAudioLevel, useGlobalRecordingHandler, useSupportLifecycle, useUpdateCheck, useWidgetWindow
  pages/        Home, Recording, Transcripts, Tasks, Profiles, People, Settings
  services/     localPipeline, llm, taskHistory, obsidian, prospectFlow, supportRelay, tauriCommands, ...
  stores/       localTranscripts, profiles, recording, settings, support, peopleDirectory, ...
  types.ts      shared types and default settings
```

| Store | Holds |
|-------|-------|
| localTranscriptsStore | Notes and library folders, in a Tauri plugin-store file |
| profilesStore | Note profiles (built-in and the user's own) |
| recordingStore | Recording phase, audio level, timer, background tasks |
| settingsStore | Engine, model and provider choices, onboarding flag (persisted, version 4) |
| supportStore | Name and email for feedback, automatic error reports |

Version 4 of `settingsStore` removed the server settings. Its migration turns a stored `"cloud"` provider into `"openrouter"`, drops `processing_mode`, `server_url` and `ms365_*`, and deletes the old login and the Microsoft 365 tokens from the credential store and localStorage.

## Processing

```
WASAPI capture (cpal) → 16 kHz mono WAV in AppData/Recordings
    ↓
localPipeline, transcription engine:
    whisper    on the PC: whisper.cpp models, faster-whisper-small or an NVIDIA model
    cloud_api  an OpenAI-compatible speech-to-text endpoint with the user's key
    ↓
llm.ts, note generation: ollama, lm-studio, openai, anthropic or openrouter
    ↓
note in localTranscriptsStore, steps in taskHistory
```

Task statuses: `pending`, `queued`, `converting`, `transcribing`, `generating`, `paused`, ending in `completed`, `failed`, `cancelled` or `error`. A history entry that was still running when the app closed shows as "Onderbroken".

## Rust commands

| Module | Commands |
|--------|---------|
| `audio` | Recording and level metering |
| `auth` | Keys in the Windows credential manager (keyring) |
| `filesystem` | AppData paths, file handling, cleanup of old recordings |
| `http` | `proxy_request` for AI providers, support relay and Prospect Flow; Obsidian helpers |
| `system` | Process detection and system information |

Plugins: shell, updater, store, single-instance, fs and dialog. The deep-link and notification plugins left together with the Microsoft 365 login.

## Data

| What | Where |
|------|-------|
| Notes and library | Tauri plugin-store file |
| Settings | localStorage (`settings-store`) |
| API keys | Windows credential manager |
| Recordings | `AppData/Recordings/` |
| Logs | `AppData/logs/` |

The bundle identifier stays `nl.prezent.transcript-studio`, so existing installs keep their data folders.
