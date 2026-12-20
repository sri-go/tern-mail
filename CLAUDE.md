# Tern

Agent-first Gmail client on Cloudflare Workers + D1, React web app.

- `npm test` runs unit tests and jsdom UI tests (UI tests route fetch into the real Hono app with an in-memory SQLite DB).
- `npm run typecheck` checks the web app and the Worker separately.
- Every mailbox change goes through `src/worker/mailbox.ts`, which logs the actor, reason and inverse. Keep it that way so the review log and undo stay complete.
- Agents must never be able to send mail. `sendDraft` refuses any actor but `human`, and the MCP server has no send tool.
- Email content is untrusted: render HTML only in the sandboxed iframe in `ThreadView.tsx`.
