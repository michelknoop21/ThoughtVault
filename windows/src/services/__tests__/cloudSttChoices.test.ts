import { expect, it } from "vitest";
import { CLOUD_STT_PRESETS, cloudSttChoices, cloudSttGroups, cloudSttKeeps, cloudSttLabel } from "../../types";

it("shows the OpenRouter key's transcription models, presets it contains first", () => {
  const listed = ["mistralai/voxtral-small-transcribe-3-0", "openai/gpt-4o-transcribe", "deepgram/nova-3"];
  expect(cloudSttChoices("openrouter", listed)).toEqual(["mistralai/voxtral-small-transcribe-3-0", "openai/gpt-4o-transcribe", "deepgram/nova-3"]);
  expect(cloudSttChoices("openrouter", [])).toEqual(CLOUD_STT_PRESETS.openrouter.models);
  expect(cloudSttChoices("groq", listed)).toEqual(CLOUD_STT_PRESETS.groq.models);
});

it("keeps a routed id until the key's list is known", () => {
  expect(cloudSttKeeps("openrouter", "mistralai/voxtral-small-transcribe-3-0")).toBe(true);
  expect(cloudSttKeeps("openrouter", "gpt-4o-transcribe")).toBe(false);
  expect(cloudSttKeeps("openai", "openai/gpt-4o-transcribe")).toBe(false);
  expect(cloudSttKeeps("custom", "whatever")).toBe(true);
});

it("puts the recommended OpenRouter models apart, in their own order, and only those the key may use", () => {
  const listed = ["x-ai/grok-stt-2.0", "elevenlabs/scribe-v2", "deepgram/nova-3", "microsoft/mai-transcribe-2"];
  const names = { "x-ai/grok-stt-2.0": "SpaceXSI: Grok STT 2.0", "deepgram/nova-3": "Deepgram: Nova-3" };
  expect(cloudSttGroups("openrouter", listed, names)).toEqual({
    recommended: ["microsoft/mai-transcribe-2", "elevenlabs/scribe-v2"],
    other: ["x-ai/grok-stt-2.0", "deepgram/nova-3"],
  });
  expect(cloudSttGroups("openrouter", []).recommended[0]).toBe("microsoft/mai-transcribe-2");
  expect(cloudSttGroups("groq", listed)).toEqual({ recommended: [], other: CLOUD_STT_PRESETS.groq.models });
});

it("labels models by name with the vendor last, falling back to the id", () => {
  expect(cloudSttLabel("microsoft/mai-transcribe-2")).toBe("MAI-Transcribe 2 (Microsoft)");
  expect(cloudSttLabel("deepgram/nova-3", { "deepgram/nova-3": "Deepgram: Nova-3" })).toBe("Nova-3 (Deepgram)");
  expect(cloudSttLabel("whisper-1")).toBe("whisper-1");
});
