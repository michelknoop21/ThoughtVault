// Task status pipeline (10 stages)
export type TaskStatus =
  | "pending"
  | "uploading"
  | "downloading"
  | "converting"
  | "transcribing"
  | "generating"
  | "completed"
  | "failed"
  | "cancelled"
  | "queued"
  | "paused"
  | "error";

export const TaskStatusLabels: Record<TaskStatus, string> = {
  pending: "Wachten...",
  uploading: "Uploaden...",
  downloading: "Downloaden...",
  converting: "Converteren...",
  transcribing: "Transcriberen...",
  generating: "Notulen genereren...",
  completed: "Voltooid",
  failed: "Mislukt",
  cancelled: "Geannuleerd",
  queued: "In wachtrij",
  paused: "Gepauzeerd",
  error: "Fout",
};

// Recording modes
export type RecordingMode = "microphone" | "combined";

// Notulen providers
export type NotulenProvider = "cloud" | "ollama" | "lm-studio" | "openai" | "anthropic" | "openrouter";

// Processing mode: "cloud" = upload to backend, "local" = transcribe + generate
// fully on-device (Whisper + Ollama/LM Studio). Mirrors the macOS processingMode.
export type ProcessingMode = "cloud" | "local";

// Existing model IDs stay compatible with saved settings.
export const WHISPER_MODELS: { id: string; label: string; size: string }[] = [
  { id: "faster-whisper-small", label: "Faster Whisper Small: Nederlands, CPU int8", size: "~486 MB" },
  { id: "parakeet-tdt-0.6b-v3", label: "Parakeet TDT v3: lokaal op CPU", size: "~714 MB" },
  { id: "base", label: "Base: compact model, lagere nauwkeurigheid", size: "~142 MB" },
  { id: "small", label: "Small: sneller, minder accuraat", size: "~466 MB" },
  { id: "medium", label: "Medium: balans tussen snelheid en kwaliteit", size: "~1,5 GB" },
  { id: "large-v3", label: "Large v3: beste kwaliteit, traag op CPU", size: "~3 GB" },
];

// Opt-in cloud speech-to-text with the user's own key (DEC-074). Any
// OpenAI-compatible /v1/audio/transcriptions endpoint; custom = own base URL.
export type TranscriptionEngine = "whisper" | "cloud_api";
export type CloudSttProvider = "openai" | "groq" | "openrouter" | "custom";
export const CLOUD_STT_PRESETS: Record<CloudSttProvider, { label: string; baseUrl: string; models: string[]; credentialKey: string }> = {
  openai: { label: "OpenAI", baseUrl: "https://api.openai.com", models: ["gpt-4o-transcribe", "gpt-4o-mini-transcribe", "whisper-1"], credentialKey: "openai_api_key" },
  groq: { label: "Groq", baseUrl: "https://api.groq.com/openai", models: ["whisper-large-v3", "whisper-large-v3-turbo"], credentialKey: "groq_api_key" },
  openrouter: { label: "OpenRouter", baseUrl: "https://openrouter.ai/api", models: ["microsoft/mai-transcribe-2", "elevenlabs/scribe-v2", "mistralai/voxtral-small-transcribe-3-0", "openai/gpt-4o-transcribe", "openai/whisper-large-v3"], credentialKey: "openrouter_api_key" },
  custom: { label: "Eigen adres", baseUrl: "", models: [], credentialKey: "custom_stt_api_key" },
};
/** OpenRouter transcription models shown as recommended, with their label: the best Dutch transcription and speaker
 * labels in the measurement of 24 November 2026 (docs/qa/sprekers-2026-11-24), plus the strongest unmeasured one. */
export const OPENROUTER_RECOMMENDED_STT: Record<string, string> = {
  "microsoft/mai-transcribe-2": "MAI-Transcribe 2 (Microsoft)",
  "elevenlabs/scribe-v2": "Scribe v2 (ElevenLabs)",
  "mistralai/voxtral-small-transcribe-3-0": "Voxtral Small Transcribe 3 (Mistral)",
};
/** Readable model name: the recommended label, else the provider's "Vendor: Model" name as "Model (Vendor)", else the id. */
export function cloudSttLabel(id: string, names: Record<string, string> = {}): string {
  const name = OPENROUTER_RECOMMENDED_STT[id] ?? names[id];
  if (!name) return id;
  const [vendor, model] = name.split(/:\s+(.+)/);
  return model ? `${model} (${vendor})` : name;
}
/** Choices split for the picker: on OpenRouter the recommended ones apart, sorted by label otherwise. */
export function cloudSttGroups(provider: CloudSttProvider, listed: string[], names: Record<string, string> = {}): { recommended: string[]; other: string[] } {
  const choices = cloudSttChoices(provider, listed);
  if (provider !== "openrouter") return { recommended: [], other: choices };
  const recommended = Object.keys(OPENROUTER_RECOMMENDED_STT).filter(m => choices.includes(m));
  const other = choices.filter(m => !recommended.includes(m)).sort((a, b) => cloudSttLabel(a, names).localeCompare(cloudSttLabel(b, names), "nl"));
  return { recommended, other };
}
/** Model choices: on OpenRouter the key's list once loaded (presets it contains first), otherwise the presets (DEC-080). */
export function cloudSttChoices(provider: CloudSttProvider, listed: string[]): string[] {
  const presets = CLOUD_STT_PRESETS[provider].models;
  if (provider !== "openrouter" || !listed.length) return presets;
  return [...presets.filter(m => listed.includes(m)), ...listed.filter(m => !presets.includes(m)).sort()];
}
/** Whether `model` can be kept before the key's list is known: OpenRouter ids are always `vendor/model`. */
export function cloudSttKeeps(provider: CloudSttProvider, model: string): boolean {
  const presets = CLOUD_STT_PRESETS[provider].models;
  return provider === "openrouter" ? model.includes("/") : !presets.length || presets.includes(model);
}

// In-progress recording/processing task
export interface TranscriptTask {
  task_id: string;
  status: TaskStatus;
  progress: number; // 0-100
  message?: string;
  raw_transcription?: string;
  notule_html?: string;
  error_message?: string;
  filename?: string;
  local_audio_path?: string;
  extracted_title?: string;
  profile_id?: string;
  source_type?: string;
  source_url?: string;
  mode: RecordingMode;
  duration_seconds?: number;
  created_at: string;
  updated_at?: string;
  queue_position?: number;
  username?: string;
}

/** How a notule run is billed: OpenRouter reports a cost, OpenAI and Anthropic do not, local servers are free,
 * Ollama with a key is a subscription. */
export type NotuleBilling = "metered" | "unpriced" | "free" | "subscription";

/** Real length, requests and cost of the run that wrote a notule. Absent on notules from before this existed. */
export interface NotuleUsage {
  provider: string;
  model: string;
  billing: NotuleBilling;
  transcript_chars: number;
  notule_chars: number;
  words: number;
  sentences: number;
  requests: number;
  unknown_requests: number;
  input_tokens: number;
  output_tokens: number;
  reasoning_tokens: number;
  /** USD; null when unknown (a request that should have a cost lacked it, or the provider reports none). */
  cost_usd: number | null;
  duration_ms: number;
  steps: Record<string, { requests: number; input_tokens: number; output_tokens: number }>;
  content_check: "ran" | "skipped";
  /** Detail level of the run; absent for notules generated before detail levels existed. */
  detail_level?: NotuleDetailLevel;
}

/** How much detail a notule keeps; absent everywhere means volledig. */
export type NotuleDetailLevel = "kort" | "normaal" | "volledig";

/** Per-device totals for one month ("yyyy-MM"). */
export interface MonthUsage {
  notules: number;
  requests: number;
  cost_usd: number;
  unknown_cost_runs: number;
}

// Completed saved transcript
export interface MergeSource { id: string; title: string; date: string; }

export interface Transcript {
  merge_sources?: MergeSource[];
  document_branding_json?: string | null;
  organization?: import("./services/libraryOrganization").NoteOrganization;
  auto_label_error?: string;
  notule_usage?: NotuleUsage;
  /** Detail level the notule was (or will be) generated with; regenerate and retry start from it. */
  detail_level?: NotuleDetailLevel;
  notule_draft_html?: string;
  notule_review_reason?: string;
  profile_id?: string;
  id: string;
  task_id?: string;
  title: string;
  raw_transcription?: string;
  notule_html?: string;
  preview?: string;
  quick_note?: string;
  has_notes?: boolean;
  has_transcription?: boolean;
  duration_seconds: number;
  profile_name?: string;
  tags: string[];
  created_at: string;
  updated_at: string;
}

// Person profile for self-identification and attribution (Phase 1+)
// NOTE: This is NOT the same as Profile (notule-style template below).
// isSelf==true records the installing user; isInternal defaults to true.
export interface PersonProfile {
  id: string;
  name: string;
  role: string;
  organization: string;
  aliases: string[];
  meetingTypes: string[];
  expertiseTags: string[];
  responsibilities: string[];  // Tasks the minutes AI links actions to; [] for data from before this field
  emails: string[];        // Primary dedup key for directory entries (D-02)
  isSelf: boolean;
  isInternal: boolean | null;  // null = onbekend, true = intern, false = extern (D-01)
  createdAt: string;  // ISO-8601
  updatedAt: string;  // ISO-8601
}

// Profile for meeting notes generation
export interface Profile {
  id: string;
  name: string;
  description?: string;
  icon?: string;
  system_prompt?: string;
  notule_prompt?: string;
  output_template?: string;  // Backend uses output_template
  notule_template?: string;  // Frontend alias for compatibility
  /** Default detail level from the bundled templates (kort, normaal, volledig); absent means volledig. */
  detail_level?: string;
  is_default?: boolean;
  isDefault?: boolean;
  is_public?: boolean;       // Backend uses is_public
  isOwn?: boolean;
  isPublic?: boolean;
  user_id?: string;
  count?: number;            // For profile list endpoint
  limit?: number;            // For profile list endpoint
}

import profileTemplates from "./data/profileTemplates.json";

export const DEFAULT_PROFILES: Profile[] = profileTemplates.map((entry) => ({
  id: entry.id,
  name: entry.name,
  description: entry.description,
  icon: entry.emoji,
  system_prompt: entry.systemPrompt,
  notule_prompt: entry.notulePrompt,
  output_template: entry.template,
  detail_level: entry.detailLevel,
  is_default: true,
}));

// Authentication
export interface User {
  id: string;
  email: string;
  name: string;
  role: "user" | "admin";
  is_active: boolean;
  created_at: string;
}

export interface LoginResponse {
  token: string;
  user_id: string;
  role: "user" | "admin";
  requires_2fa?: boolean;
  temp_token?: string;
}

export interface TwoFactorSetup {
  qr_code: string;
  secret: string;
  backup_codes: string[];
}

// Admin
// Backend sends AdminUser with these exact field names:
// - id, username (this is the email!), name, role
// - created_at, updated_at, last_login
// - twofa_enabled, note_count, invite_code_used
export interface AdminUser {
  id: string;
  username?: string;  // Backend sends 'username' which is the email address
  name?: string;
  role: string;
  created_at?: string;
  updated_at?: string;
  last_login?: string;
  twofa_enabled?: boolean;
  note_count?: number;
  invite_code_used?: string;

  // Frontend convenience property (computed from username)
  email?: string;  // Alias for username (not sent by backend)
  transcripts_count?: number;  // Alias for note_count
  storage_bytes?: number;  // Not in backend, kept for legacy
}

export interface BugReport {
  id: string;
  user_id: string;
  user_email: string;
  description: string;
  status: "open" | "in_progress" | "resolved" | "closed";
  created_at: string;
}

export interface AdminFeedback {
  id: string;
  category: string;
  status: string;
  title: string;
  description: string;
  user_id?: string;
  username?: string;
  created_at?: string;
  updated_at?: string;
  response?: string;  // Frontend uses 'response' (backend accepts this in PUT)
  admin_response?: string;  // Backend sends 'admin_response' in GET
  admin_user_id?: string;
  resolved_at?: string;
  response_read_at?: string;
}

export interface SystemHealth {
  api_status: "ok" | "degraded" | "down" | "unknown";
  transcription_queue_length: number;
  active_tasks: number;
  storage_used_gb: number;
  version: string;
  model?: string;
  device?: string;
  max_upload_size_mb?: number;
}

export interface InviteCode {
  code: string;
  created_by?: string;  // Backend may send 'created_by'
  uses_remaining?: number;  // Backend sends 'uses_remaining'
  max_uses?: number;
  expires_at?: string;
  created_at?: string;
}

// Admin stats (dashboard metrics)
export interface AdminStats {
  total_users: number;
  total_notes: number;
  transcriptions_today: number;
  errors_7d: number;
}

// Admin errors
export interface AdminError {
  id: string;
  error_type?: string;
  endpoint?: string;
  method?: string;
  error_message?: string;
  error_detail?: string;
  status_code?: number;
  severity?: string;
  user_id?: string;
  username?: string;
  created_at?: string;
}

// Admin activity
export interface AdminActivity {
  id: string;
  action_type: string;
  user_id?: string;
  details?: string;
  created_at?: string;
}

// Calendar / Microsoft 365
export interface CalendarEvent {
  id: string;
  title: string;
  start: string;
  end: string;
  join_url?: string;
  platform?: "teams" | "zoom" | "meet" | "webex" | "goto" | "whereby" | "jitsi" | "other";
  organizer?: string;
  attendees?: string[];
}

// Offline queue
export interface QueuedUpload {
  id: string;
  file_path: string;
  profile_id: string;
  mode: RecordingMode;
  created_at: string;
  retry_count: number;
  file_size_bytes?: number;
  recording_duration_secs?: number;
  file_name?: string;
  last_error?: string;
  // ISO timestamp; queue worker skips this item until now() >= next_retry_at.
  // Absent on legacy items — those are treated as immediately ready.
  next_retry_at?: string;
}

// 2FA
export interface TwoFAStatus {
  enabled: boolean;
  backup_codes_remaining?: number;
}

export interface TwoFASetupResponse {
  qr_code: string;
  secret: string;
  totp_secret?: string;  // Backend may use totp_secret
}

export interface TwoFAVerifyResponse {
  backup_codes: string[];
  message?: string;
}

// Feedback (user-facing)
export interface FeedbackSubmission {
  category: "bug" | "feature" | "general";
  title: string;
  description: string;
}

export interface UserFeedback {
  id: string;
  category: string;
  title: string;
  description: string;
  status: string;
  response?: string;
  created_at: string;
}

// Version check
export interface VersionCheck {
  minimum_version: string;
  current_version: string;
  is_supported: boolean;
}

// API response wrappers for different backend response formats
export interface PaginatedResponse<T> {
  items?: T[];
  total?: number;
  limit?: number;
  offset?: number;
}

export interface ProfilesResponse {
  profiles?: Profile[];
}

// Settings
export interface AppSettings {
  /** Usage per month, counted on this pc only. */
  usage_ledger: Record<string, MonthUsage>;
  server_url: string;
  processing_mode: ProcessingMode;
  whisper_model: string;
  transcription_engine: TranscriptionEngine;
  cloud_stt_provider: CloudSttProvider;
  cloud_stt_model: string;
  cloud_stt_base_url: string;
  notulen_provider: NotulenProvider;
  /** Provider tried once when the main one fails; "" = no fallback. */
  notulen_fallback_provider: NotulenProvider | "";
  /** The user's notule detail level per profile id; a profile without a choice uses its default. */
  profile_detail_levels: Record<string, NotuleDetailLevel>;
  ollama_url: string;
  ollama_model: string;
  lm_studio_url: string;
  lm_studio_model: string;
  openai_model: string;
  anthropic_model: string;
  openrouter_model: string;
  default_profile_id: string;
  default_recording_mode: RecordingMode;
  has_completed_onboarding: boolean;
  check_for_updates: boolean;
  waveform_motion: "system" | "full" | "reduced";
  dismissed_update_version: string;
  ms365_tenant_id?: string;
  ms365_client_id?: string;
  obsidian_enabled: boolean;
  obsidian_base_url: string;
  obsidian_vault_path: string;
  prospectflow_base_url: string;
  /** Local MCP server for AI programs on this computer; writing needs its own switch. */
  mcp_enabled: boolean;
  mcp_allow_write: boolean;
}

export const DEFAULT_SETTINGS: AppSettings = {
  usage_ledger: {},
  server_url: "https://n8n.prezent.nl/tstudio/api",
  processing_mode: "local",
  whisper_model: "medium",
  transcription_engine: "whisper",
  cloud_stt_provider: "openai",
  cloud_stt_model: "gpt-4o-transcribe",
  cloud_stt_base_url: "",
  notulen_provider: "openrouter",
  notulen_fallback_provider: "",
  profile_detail_levels: {},
  ollama_url: "http://localhost:11434",
  ollama_model: "llama3.2",
  lm_studio_url: "http://localhost:1234",
  lm_studio_model: "local-model",
  openai_model: "gpt-5.6-terra",
  anthropic_model: "claude-sonnet-5-5",
  openrouter_model: "mistralai/mistral-large-4-0",
  default_profile_id: "standaard",
  default_recording_mode: "combined",
  has_completed_onboarding: false,
  check_for_updates: true,
  waveform_motion: "system",
  dismissed_update_version: "",
  obsidian_enabled: false,
  obsidian_base_url: "https://127.0.0.1:27124",
  obsidian_vault_path: "Notulen",
  prospectflow_base_url: "",
  mcp_enabled: false,
  mcp_allow_write: false,
};
