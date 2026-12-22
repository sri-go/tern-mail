import { BaseAnthropic } from "@anthropic-ai/sdk/client";
import { APIError } from "@anthropic-ai/sdk/core/error";
import { Messages as BetaMessages } from "@anthropic-ai/sdk/resources/beta/messages/messages";
import type { AiProviderId } from "../shared/types";
import type { Env } from "./env";

/**
 * The AI companies Tern can ask a question, each behind the same `ask`. Nothing here knows what
 * the question is about. To add a company, write its `ask` and add it to PROVIDERS, its id to
 * AiProviderId and its key to Env; to add a model, add a line to its list. The apps show whatever is here.
 */

export interface AiQuestion {
  model: AiModel;
  /** What to do. The person's or Tern's own words, never the email's. */
  instructions: string;
  /** What to do it to. It can hold text that strangers wrote. */
  content: string;
  /** The JSON the answer must be: every property required, no others allowed. */
  schema: { type: "object"; properties: Record<string, unknown>; required: readonly string[]; additionalProperties: false };
}

export interface AiModel {
  id: string;
  name: string;
  /** Anthropic can pass a question this model's safety check declines to another one. Not every model has that. */
  fallback?: boolean;
}

export interface AiProvider {
  id: AiProviderId;
  name: string;
  /** The Worker secret that holds its API key. */
  secret: "ANTHROPIC_API_KEY" | "OPENAI_API_KEY";
  /** The first one is used until the person picks another. */
  models: [AiModel, ...AiModel[]];
  /** The answer as JSON text, or null when the model declined to give one. Throws AiError. */
  ask(apiKey: string, question: AiQuestion): Promise<string | null>;
}

/** Why a provider gave no answer. It never carries the provider's own message, which can quote the request. */
export class AiError extends Error {
  constructor(
    /** The HTTP status, or null when the provider couldn't be reached. */
    readonly status: number | null,
    readonly outOfCredit = false,
  ) {
    super(`AI request failed (${status ?? "no answer"})`);
  }
}

/** Room for a model's thinking as well as its short answer. */
const MAX_OUTPUT_TOKENS = 4000;

// ---------- Anthropic ----------

/**
 * The Anthropic client with only the endpoint Tern uses. The full client brings every
 * API resource along, which would make the Worker several times larger.
 */
class AnthropicClient extends BaseAnthropic {
  beta = { messages: new BetaMessages(this) };
}

async function askClaude(apiKey: string, q: AiQuestion): Promise<string | null> {
  const client = new AnthropicClient({ apiKey, maxRetries: 1 });
  try {
    const response = await client.beta.messages.create({
      model: q.model.id,
      max_tokens: MAX_OUTPUT_TOKENS,
      system: q.instructions,
      messages: [{ role: "user", content: q.content }],
      output_config: { effort: "low", format: { type: "json_schema", schema: q.schema } },
      ...(q.model.fallback ? { betas: ["server-side-fallback-2026-07-01"], fallbacks: "default" as const } : {}),
    });
    if (response.stop_reason === "refusal") return null;
    return response.content.flatMap((b) => (b.type === "text" ? [b.text] : [])).join("");
  } catch (err) {
    if (err instanceof APIError) throw new AiError(err.status ?? null);
    throw err;
  }
}

// ---------- OpenAI ----------

interface OpenAiReply {
  status?: string;
  incomplete_details?: { reason?: string } | null;
  output?: { type: string; phase?: string | null; content?: { type: string; text?: string }[] }[];
}

/** Error codes for an account with no credit left or over a limit it set. OpenAI sends them as a 429, like "slow down". */
const OPENAI_NO_CREDIT = /quota|credit|spend_limit|usage_limit/;

async function askOpenAi(apiKey: string, q: AiQuestion): Promise<string | null> {
  let res: Response;
  try {
    res = await fetch("https://api.openai.com/v1/responses", {
      method: "POST",
      headers: { authorization: `Bearer ${apiKey}`, "content-type": "application/json" },
      body: JSON.stringify({
        model: q.model.id,
        instructions: q.instructions,
        input: [{ role: "user", content: q.content }],
        max_output_tokens: MAX_OUTPUT_TOKENS,
        reasoning: { effort: "low" },
        text: { format: { type: "json_schema", name: "answer", strict: true, schema: q.schema } },
        // OpenAI otherwise keeps each response, email and all, for its API to look up again.
        store: false,
      }),
      signal: AbortSignal.timeout(60_000),
    });
  } catch {
    throw new AiError(null);
  }
  if (!res.ok) {
    const body = (await res.json().catch(() => null)) as { error?: { code?: string | null; type?: string | null } | null } | null;
    throw new AiError(res.status, OPENAI_NO_CREDIT.test(`${body?.error?.code} ${body?.error?.type}`));
  }
  const reply = (await res.json().catch(() => ({}))) as OpenAiReply;
  if (reply.incomplete_details?.reason === "content_filter") return null;
  // A reply can hold working notes as well as the answer, which comes last.
  const messages = (reply.output ?? []).filter((o) => o.type === "message");
  const parts = (messages.find((m) => m.phase === "final_answer") ?? messages[messages.length - 1])?.content ?? [];
  if (parts.some((p) => p.type === "refusal")) return null;
  return parts.flatMap((p) => (p.type === "output_text" ? [p.text ?? ""] : [])).join("");
}

// ---------- the list ----------

export const PROVIDERS: [AiProvider, ...AiProvider[]] = [
  {
    id: "claude",
    name: "Claude",
    secret: "ANTHROPIC_API_KEY",
    models: [
      { id: "claude-haiku-5-5", name: "Claude Haiku 5.5" },
      { id: "claude-sonnet-5-6", name: "Claude Sonnet 5.6", fallback: true },
      { id: "claude-opus-5-6", name: "Claude Opus 5.6", fallback: true },
    ],
    ask: askClaude,
  },
  {
    id: "openai",
    name: "OpenAI",
    secret: "OPENAI_API_KEY",
    models: [
      { id: "gpt-6-luna", name: "GPT-6 Luna" },
      { id: "gpt-6.1-terra", name: "GPT-6.1 Terra" },
      { id: "gpt-6.2-sol", name: "GPT-6.2 Sol" },
    ],
    ask: askOpenAi,
  },
];

/**
 * The provider and model to use. A choice the person made always stands, even without its key, so
 * their mail never goes to a company they didn't pick. Until they choose, it's the first with a key.
 */
export function chosenAi(env: Env, choice: { provider?: string; model?: string }): { provider: AiProvider; model: AiModel; apiKey: string | null } {
  const provider = PROVIDERS.find((p) => p.id === choice.provider) ?? PROVIDERS.find((p) => env[p.secret]) ?? PROVIDERS[0];
  const model = provider.models.find((m) => m.id === choice.model) ?? provider.models[0];
  return { provider, model, apiKey: env[provider.secret] || null };
}
