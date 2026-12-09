import type { AppSettings, NotulenProvider } from "../types";
import { isOllamaCloudURL } from "./ollamaModels";

/** List price in USD per million tokens. */
export interface ModelPrice { input: number; output: number }

/** Mid-tier ceiling: USD 3 per million input tokens and USD 15 per million output tokens. */
export const PRICE_CAP: ModelPrice = { input: 3, output: 15 };

/** List prices of the hosted models the app knows (list prices checked November 2026). */
export const KNOWN_PRICES: Record<string, ModelPrice> = {
  "claude-haiku-5-5": { input: 0.1, output: 0.5 },
  "claude-haiku-4-5": { input: 1, output: 5 },
  "claude-sonnet-5-5": { input: 2, output: 10 },
  "claude-sonnet-5": { input: 2, output: 10 },
  "claude-sonnet-4-6": { input: 3, output: 15 },
  "claude-opus-5-5": { input: 4, output: 20 },
  "claude-opus-5": { input: 5, output: 25 },
  "claude-opus-4-8": { input: 5, output: 25 },
  "claude-fable-5-2": { input: 8, output: 40 },
  "claude-fable-5-1": { input: 10, output: 50 },
  "gpt-5.6-luna": { input: 0.2, output: 1.2 },
  "gpt-5.6-terra": { input: 2, output: 12 },
  "gpt-5.6-sol": { input: 4, output: 20 },
  "mistral-large-4-0": { input: 0.7, output: 2.1 },
  "mistral-medium-3-5": { input: 1.5, output: 7.5 },
  "mistral-small-2603": { input: 0.15, output: 0.6 },
  "gpt-6-luna": { input: 0.1, output: 0.5 },
  "gpt-6-sol": { input: 2, output: 10 },
  "gpt-6.1-terra": { input: 1, output: 5 },
  "gpt-6.1-sol": { input: 2, output: 10 },
};

/** Provider as the model choice sees it: the hosted flat-rate endpoint counts as its own provider. */
export type ModelProvider = Exclude<NotulenProvider, "cloud"> | "ollama-cloud";

export function modelProvider(settings: Pick<AppSettings, "notulen_provider" | "ollama_url">): ModelProvider {
  if (settings.notulen_provider === "ollama" && isOllamaCloudURL(settings.ollama_url)) return "ollama-cloud";
  return settings.notulen_provider === "cloud" ? "ollama" : settings.notulen_provider;
}

const SUGGESTED: Partial<Record<ModelProvider, string[]>> = {
  openrouter: ["mistralai/mistral-large-4-0", "anthropic/claude-sonnet-5.5", "openai/gpt-6.1-terra"],
  anthropic: ["claude-sonnet-5-5", "claude-haiku-5-5"],
  openai: ["gpt-5.6-terra", "gpt-5.6-luna"],
  "ollama-cloud": ["mistral-large-4", "gpt-oss:120b"],
};

export function suggestedModels(provider: ModelProvider): string[] {
  return SUGGESTED[provider] ?? [];
}

/** Providers that bill every token to the user's own API key. */
export function isMetered(provider: ModelProvider): boolean {
  return provider === "openai" || provider === "anthropic" || provider === "openrouter";
}

/**
 * Known price; a routed id such as `vendor/model` falls back to its last part, and a version
 * written with a dot (`x-5.5`) also matches the dashed spelling (`x-5-5`).
 */
export function priceOf(model: string): ModelPrice | undefined {
  const last = model.split("/").pop() ?? model;
  return [model, last, last.replace(/\./g, "-")].map(id => KNOWN_PRICES[id]).find(Boolean);
}

export function isWithinCap(price: ModelPrice): boolean {
  return price.input <= PRICE_CAP.input && price.output <= PRICE_CAP.output;
}

/** Metered providers only allow a model with a known price within the cap; local and flat-rate ones are free. */
export function isModelAllowed(model: string, provider: ModelProvider, reportedPrice?: ModelPrice): boolean {
  if (!isMetered(provider)) return true;
  // OpenRouter reports its prices with the model list; they count like macOS's remembered prices.
  const listed = provider === "openrouter" ? rememberedPrice(model, OPENROUTER_API_URL) : undefined;
  const prices = [reportedPrice, priceOf(model), listed].filter((price): price is ModelPrice => !!price);
  return prices.length > 0 && prices.every(isWithinCap);
}

/**
 * The model a notule request uses: a model a metered provider does not allow (above the cap or
 * without a known price) becomes the provider's first suggestion.
 */
export function usableModel(model: string, provider: ModelProvider): string {
  return isModelAllowed(model, provider) ? model : suggestedModels(provider)[0] ?? model;
}

/** Short notice for the task details when usableModel replaced `model`. */
export function capNotice(model: string, provider: ModelProvider): string | undefined {
  const used = usableModel(model, provider);
  return used === model ? undefined : `${model} valt boven de prijsgrens, daarom is ${used} gebruikt.`;
}

/**
 * Checked on every compatible request, at any address: a model
 * whose price is known and above the cap is never sent. There is no fallback model at that point.
 * An unknown price is allowed, because such an endpoint is usually self-hosted; the metered
 * providers already replaced an unknown model with a suggestion (usableModel).
 */
export function modelRefusal(model: string, baseURL?: string): string | undefined {
  const prices = [priceOf(model), baseURL ? rememberedPrice(model, baseURL) : undefined];
  return prices.some(price => price && !isWithinCap(price))
    ? `${model} valt boven de prijsgrens en is niet gebruikt. Kies een goedkoper model bij Instellingen > Verwerking.` : undefined;
}

/**
 * Picker choices: suggestions first, then the current and listed models that pass the cap. OpenRouter lists
 * only what the key may use, so once its list is loaded a suggestion it does not contain is left out.
 */
export function modelChoices(provider: ModelProvider, current: string, available: string[] = []): string[] {
  const suggestions = provider === "openrouter" && available.length ? suggestedModels(provider).filter(model => available.includes(model)) : suggestedModels(provider);
  return [...new Set([...suggestions, current, ...available])]
    .filter(model => model && isModelAllowed(model, provider));
}

/**
 * A models endpoint that reports `pricing.prompt` / `pricing.completion` gives USD per token as
 * strings; negative values mean variable pricing and count as unknown.
 */
export function pricePerToken(pricing?: { prompt?: string; completion?: string }): ModelPrice | undefined {
  const input = Number(pricing?.prompt), output = Number(pricing?.completion);
  if (pricing?.prompt == null || pricing?.completion == null || !Number.isFinite(input) || !Number.isFinite(output) || input < 0 || output < 0) return undefined;
  return { input: input * 1_000_000, output: output * 1_000_000 };
}

/** "<model> · $2 / $10 per mln tokens" for models with a known price. */
export function modelLabel(model: string): string {
  const price = priceOf(model);
  return price ? `${model} · $${price.input.toLocaleString("nl-NL")} / $${price.output.toLocaleString("nl-NL")} per mln tokens` : model;
}

type ModelSettingKey = "openai_model" | "anthropic_model" | "openrouter_model" | "ollama_model" | "lm_studio_model";

/** Settings field that holds the model of `provider`. */
export function modelSettingKey(provider: ModelProvider): ModelSettingKey {
  switch (provider) {
    case "openai": return "openai_model";
    case "anthropic": return "anthropic_model";
    case "openrouter": return "openrouter_model";
    case "lm-studio": return "lm_studio_model";
    default: return "ollama_model";
  }
}


// Prices are scoped to the endpoint that reported them; no keys or transcript content is kept.
// They are stored so a listed model chosen in settings stays allowed after a restart, like on macOS.
const REPORTED_PRICES_KEY = "reported-model-prices";
const REPORTED_PRICES_MAX_AGE = 7 * 86400_000;
type ReportedPrices = Map<string, { at: number; prices: Map<string, ModelPrice> }>;

/** Anything unreadable is dropped: a damaged price must never make a model allowed. */
function loadReportedPrices(): ReportedPrices {
  const result: ReportedPrices = new Map();
  const valid = (value: unknown): value is number => typeof value === "number" && Number.isFinite(value) && value >= 0;
  try {
    const stored = JSON.parse(localStorage.getItem(REPORTED_PRICES_KEY) ?? "{}") as Record<string, { at?: unknown; prices?: Record<string, Partial<ModelPrice> | null> }>;
    for (const [scope, entry] of Object.entries(stored)) {
      if (!valid(entry?.at)) continue;
      const prices = Object.entries(entry.prices ?? {}).filter((row): row is [string, ModelPrice] => valid(row[1]?.input) && valid(row[1]?.output));
      result.set(scope, { at: entry.at, prices: new Map(prices) });
    }
  } catch { /* Damaged or unavailable storage: prices come back with the next list. */ }
  return result;
}

const reportedPrices = loadReportedPrices();
const priceScope = (baseURL: string) => baseURL.replace(/\/+$/, "").replace(/\/v1$/, "");

export function rememberReportedPrices(baseURL: string, rows: unknown[], now = Date.now()): void {
  const prices = new Map<string, ModelPrice>();
  for (const row of rows) {
    if (typeof row !== "object" || row === null) continue;
    const item = row as { id?: string; pricing?: { prompt?: string; completion?: string } };
    const price = pricePerToken(item.pricing);
    if (typeof item.id === "string" && price) prices.set(item.id, price);
  }
  reportedPrices.set(priceScope(baseURL), { at: now, prices });
  try {
    localStorage.setItem(REPORTED_PRICES_KEY, JSON.stringify(Object.fromEntries(
      [...reportedPrices].map(([scope, entry]) => [scope, { at: entry.at, prices: Object.fromEntries(entry.prices) }]))));
  } catch { /* Without storage the prices last until the app closes. */ }
}

/** OpenRouter's API base; its reported prices are stored under this scope. */
export const OPENROUTER_API_URL = "https://openrouter.ai/api/v1";

function rememberedPrice(model: string, baseURL: string): ModelPrice | undefined {
  const entry = reportedPrices.get(priceScope(baseURL));
  return entry && Date.now() - entry.at < REPORTED_PRICES_MAX_AGE ? entry.prices.get(model) : undefined;
}
