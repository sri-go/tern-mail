# Tern

Agent-first Gmail client: a Cloudflare Worker + D1 backend, and native SwiftUI apps for Mac and iPhone in `ios/`. There is no web app.

- `npm test` runs unit tests and API tests. API tests sign in like the apps (`test/api.ts`) and call the real Hono app with an in-memory SQLite DB.
- `npm run typecheck` checks the Worker and the tests.
- Merging to main deploys: a change under `src/` or `migrations/` goes to the live Worker (`.github/workflows/worker.yml`), and a change under `ios/` ships a Mac update. CI logs are public, so never print the Worker's config or secrets in a workflow.
- Build the apps with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project ios/Tern.xcodeproj -scheme Tern` (or `-scheme TernMac`) if `xcode-select` points at the Command Line Tools.
- Every mailbox change goes through `src/worker/mailbox.ts`, which logs the actor, reason and inverse. Keep it that way so the review log and undo stay complete.
- There can be several Gmail accounts. `Db` carries which one a request is for, and every query on mail, labels, actions, drafts, lessons or replies keeps to it with `ours(db)` (`src/worker/db.ts`; the test database refuses one that doesn't), and settings go through `getSetting` and `setSetting`. Only `ALLOWED_EMAIL` may sign in; other accounts are added only through a link made by a signed-in app (`src/worker/accounts.ts`).
- Agents must never be able to send mail. `sendDraft` refuses any actor but `human`, and the MCP server has no send tool.
- Tern's own written replies (`src/worker/replies.ts`) are held to the same rule: they are text or a draft, and only the AI company that was picked may see mail.
- What you write is plain text plus marks (`src/worker/richtext.ts`), never HTML: the Worker makes the HTML when it sends. Agents can't set Bcc, and every place that offers Send shows all recipients.
- Email content is untrusted. The apps render it in `ios/Tern/MailHTMLView.swift`: JavaScript off, a Content-Security-Policy that allows only inline styles and `tern-img:` images, every navigation cancelled, and images fetched only through the signed-in `/api/img` proxy (`src/worker/images.ts`) or, for pictures inside the email (`cid:`), from that email's own files. Keep all four; never load remote content in the web view directly. Mail without HTML falls back to `PlainText`.
- `/` and `/privacy` (`src/worker/pages.ts`) are public, and Google's sign-in screen links to them. A change to what Tern stores or what leaves it, such as a new outside service, changes the privacy page too. Neither page names whoever runs the Worker.
