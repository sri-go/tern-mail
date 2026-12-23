import { PROVIDERS } from "./ai";
import type { Db } from "./db";
import { getSetting, rowToMessage, setSetting } from "./db";
import type { Env } from "./env";
import { exclusively } from "./lease";
import type { Lesson } from "./lessons";
import { lessonsAbout } from "./lessons";
import type { Verdict } from "./sorter";
import { classifierFor, describeError, sortInput } from "./sorter";

/**
 * A trial of the sorter: what each of some AI models would say about emails that are already here.
 * It only writes its own setting. No label moves, nothing is marked as sorted and nothing shows in
 * Review. Whoever runs the server starts one by storing the setting `sorter_trial` as
 * {"models": [model ids], "messages": [message ids]}, with "lessons" to try what it learns from and
 * "taught" to try another wording for them. The 2-minute schedule works through it and adds `results`
 * and, when it can't go on, `error`. Delete the setting when done with it.
 */
export const TRIAL_KEY = "sorter_trial";

export interface Trial {
  models: string[];
  messages: string[];
  /** What to tell the models the person has taught the sorter. What they really taught it isn't used. */
  lessons?: Lesson[];
  /** Another wording to try in place of what the sorter tells the models about the lessons. */
  taught?: string;
  /** What each model said, by message id and then model id. */
  results?: Record<string, Record<string, Verdict>>;
  /** Set when a model couldn't be asked. The trial stops there, so a bad key isn't tried over and over. */
  error?: string;
}

/** Each email is one request a model, and a Worker run may only make so many. */
const EMAILS_PER_RUN = 10;

/** Does the next few emails of a trial, if there is one. Returns how many it did. */
export async function runTrial(env: Env, db: Db): Promise<number> {
  if (!(await getSetting(db, TRIAL_KEY))) return 0;
  let did = 0;
  await exclusively(db, "trial", async (round) => {
    if (round) return;
    const trial = JSON.parse((await getSetting(db, TRIAL_KEY)) ?? "{}") as Trial;
    if (trial.error || !trial.messages?.length) return;
    const results = trial.results ?? {};
    const next = trial.messages.filter((id) => !results[id]).slice(0, EMAILS_PER_RUN);
    if (!next.length) return;
    try {
      const models = trial.models.map((id) => {
        const provider = PROVIDERS.find((p) => p.models.some((m) => m.id === id));
        const classifier = provider && classifierFor(env, { provider: provider.id, model: id });
        if (!classifier) throw new TrialError(provider ? `There's no ${provider.secret} on the server.` : `Tern doesn't know the model ${id}.`);
        return { id, classifier };
      });
      await Promise.all(
        next.map(async (id) => {
          const row = await db.prepare("SELECT * FROM messages WHERE id = ?").bind(id).first();
          if (!row) {
            results[id] = {};
            return;
          }
          const message = rowToMessage(row);
          const lessons = lessonsAbout(trial.lessons ?? [], message.fromEmail);
          const input = sortInput(message, JSON.parse(String(row.label_ids ?? "[]")) as string[]);
          const said: Record<string, Verdict> = {};
          for (const m of models) {
            said[m.id] = await m.classifier.classify(input, lessons, trial.taught && `\n\n${trial.taught}`).catch((err) => {
              throw new TrialError(`${m.id}: ${describeError(err, m.classifier.name)}`);
            });
          }
          results[id] = said;
          did++;
        }),
      );
    } catch (err) {
      trial.error = err instanceof TrialError ? err.message : "The trial failed.";
    }
    await setSetting(db, TRIAL_KEY, JSON.stringify({ ...trial, results }));
  });
  return did;
}

class TrialError extends Error {}
