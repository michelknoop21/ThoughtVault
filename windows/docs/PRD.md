# ThoughtVault Windows: Product Requirements

_Last updated: 2026-11-24_

## Overview

ThoughtVault Windows is a Tauri 2 desktop app that records meetings, transcribes them and writes structured notes. It works without a ThoughtVault account or server: the user picks a transcription engine and an AI provider, and the notes stay on the PC. The macOS app (SwiftUI) is the reference for behaviour.

## Users

- People who record their own meetings and want notes without typing along
- Prezent and Yinga colleagues who use ThoughtVault for customer conversations and quotes via Prospect Flow
- Users who keep sensitive conversations on the PC with a local model (Ollama, LM Studio, whisper)

## Features

### Recording
- Microphone, system audio or both, through WASAPI (cpal)
- Live waveform, pause and resume, a quick note during the recording
- 16 kHz mono WAV in `AppData/Recordings`

### Transcription
- On the PC: whisper.cpp models, faster-whisper-small or an NVIDIA model, downloaded on first use
- Or a cloud speech-to-text endpoint (OpenAI-compatible) with the user's own key
- Personal corrections and a glossary for names and terms

### Notes
- Generated with Ollama, LM Studio, OpenAI, Anthropic or OpenRouter
- Profiles with their own prompt and detail level
- Regenerate, retranscribe, merge notes, labels and library folders
- Export to DOCX, PDF, Markdown, HTML and plain text; sync to Obsidian

### People and participants
- A local people directory; participants per recording

### Support
- Feedback form and automatic error reports through the support relay, with the user's consent

## Out of scope

- A ThoughtVault server, accounts, login or admin functions
- Calendar integration (the Microsoft 365 link was removed in November 2026)
- Live transcription during the recording
- Video recording
- Plugins for Teams, Zoom or Meet

## Success criteria

| Metric | Target |
|--------|--------|
| Recording to notes | 3 clicks or fewer |
| Feature parity | Same behaviour as the macOS app where both have the feature |
| No server dependency | Every screen works with only a local engine and a configured AI provider |
