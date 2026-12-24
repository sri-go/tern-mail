export interface Env {
  DB: D1Database;
  DEMO_MODE?: string;
  ALLOWED_EMAIL?: string;
  GOOGLE_CLIENT_ID?: string;
  GOOGLE_CLIENT_SECRET?: string;
  /** Keys for the AI companies the sorter can ask about mail that Gmail hasn't already put in a tab (ai.ts). One is enough. */
  ANTHROPIC_API_KEY?: string;
  OPENAI_API_KEY?: string;
  /** Gmail push (src/worker/push.ts): the Pub/Sub topic Gmail posts to, as projects/<id>/topics/<name>. */
  GMAIL_PUSH_TOPIC?: string;
  /** The audience the push subscription puts in its token: this Worker's /gmail/push address. */
  GMAIL_PUSH_AUDIENCE?: string;
  /** The service account the push subscription signs its tokens as. */
  GMAIL_PUSH_SERVICE_ACCOUNT?: string;
}

export function isDemo(env: Env): boolean {
  return env.DEMO_MODE === "true";
}

export const now = (): number => Date.now();

export type AppEnv = { Bindings: Env; Variables: { email: string; account: number } };
