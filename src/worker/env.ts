export interface Env {
  DB: D1Database;
  ASSETS: Fetcher;
  DEMO_MODE?: string;
  ALLOWED_EMAIL?: string;
  GOOGLE_CLIENT_ID?: string;
  GOOGLE_CLIENT_SECRET?: string;
}

export function isDemo(env: Env): boolean {
  return env.DEMO_MODE === "true";
}

export const now = (): number => Date.now();

export type AppEnv = { Bindings: Env; Variables: { email: string } };
