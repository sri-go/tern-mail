# Tern

Agent-first Gmail client: a Cloudflare Worker + D1 backend, and native SwiftUI apps for Mac and iPhone in `ios/`. There is no web app.

- `npm test` runs unit tests and API tests. API tests sign in like the apps (`test/api.ts`) and call the real Hono app with an in-memory SQLite DB.
- `npm run typecheck` checks the Worker and the tests.
- Build the apps with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project ios/Tern.xcodeproj -scheme Tern` (or `-scheme TernMac`) if `xcode-select` points at the Command Line Tools.
- Every mailbox change goes through `src/worker/mailbox.ts`, which logs the actor, reason and inverse. Keep it that way so the review log and undo stay complete.
- Agents must never be able to send mail. `sendDraft` refuses any actor but `human`, and the MCP server has no send tool.
- Email content is untrusted: the apps show it as plain text through `PlainText.fromHTML` (`ios/Tern/PlainText.swift`). Don't add a web view for mail without scripts and remote loads turned off.
