# Tern

An email client for Gmail that's built for an agent first and for you second.

Your agent works the inbox through MCP: it reads, archives, labels, stars, snoozes and drafts replies. Every change it makes is logged with a reason and can be undone. Drafts wait in a review queue, and **only you can send**. The native Mac and iPhone apps are where you review what the agent did, fix what it got wrong and clear the rest fast: single-key shortcuts on the Mac, swipes on the iPhone.

Behind the apps, Tern runs as one Cloudflare Worker with a D1 database, for one person and up to five of their Gmail accounts. There is no web app.

## What's in it

- **Search:** the apps' search box looks through Tern's copy of your mail and asks Gmail too, so older mail and all of Gmail's operators work. Up to 15 threads Tern doesn't have yet are copied in per search. While you type, it suggests filters such as `from:`, `has:attachment` and `is:unread`, and the people in your mail. Your last searches are offered too; they stay on the device, and signing out or **Clear** deletes them. Without a connection the common filters still work on the last 30 days of mail; the few only Gmail can answer, such as `larger:` and `OR`, say so.
- **For agents:** an MCP server at `/mcp` with tools to list, search and read threads, archive, label, star, snooze, mark read, draft replies and new emails, read the action log and undo. There is no send tool.
- **Review queue:** every draft from the agent, with its reason, editable before you send. Below it, everything the agent did, each with Undo. Labels from Tern's own sorter aren't listed. While it's empty, Review leaves the iPhone's bottom bar, and it comes back when something is waiting. The Mac's sidebar always has it.
- **Written replies:** Tern writes a reply in your style, when you ask or ahead of time, for you to check and send. See [Written replies](#written-replies).
- **Mac:** three panes and single-key shortcuts. See [The Mac app](#the-mac-app).
- **iPhone:** swipes on each thread, and selecting several at once. See [The iPhone app](#the-iphone-app).
- **Attachments:** open or save the files in an email, and attach your own (up to 20 MB an email). Files on a draft wait in D1 and are deleted once it's sent or discarded; files you receive stay in Gmail until you open them.
- **Writing:** bold, italic, underline, strikethrough, links and lists (type `- ` to start one). On the Mac also fonts, sizes, text colors and highlights, which the iPhone shows and keeps. To, Cc and Bcc finish addresses from the people in your mail, those you write to most first.
- **Signature:** set it once in Settings on either app. It goes below everything you send, agents' drafts too, and you can leave it off an email as you write it.
- **Forward:** passes on an email with its formatting and files.
- **Saved drafts:** what you write saves as you type. Close it, and it waits under **Your drafts** in Review on both apps. These drafts live in Tern, not in Gmail's Drafts.
- **Calendar:** your Google Calendar and Apple Calendar a week at a time, in both apps, and invitations you answer inside their email. See [Calendar](#calendar).
- **Today:** the screen Tern opens to: one line down the rest of your day, with your events, the free time between them, and the emails that need a reply placed in that free time. Answer them right there: in place on the iPhone, beside the day on the Mac (**⌘0**). It needs **Sort new mail** to know who's waiting, and a calendar to know when you're free. Until either is there, Tern opens to the inbox.
- **Packages:** what's on its way to you, from which store and when it's due, read from the shipping emails you get. Each is a panel you swipe to, with a line under it that lists every update, from ordered to delivered. A tap on an update shows its email, and **Track** opens the carrier's own page. Plain rules in your Worker find them (`src/worker/packages.ts`): no AI and no tracking service, so the list is as current as the latest email. It's in the Mac's sidebar, and in the iPhone's side menu while there's something in it.
- **Travel:** the flights, trains, stays and rides you've booked, read from the emails that confirm them. Each is a pass you swipe to, with a line under it that lists every update: booked, changed, time to check in, delayed, canceled. A tap on an update shows its email. **Flight Status** and **Check In** open pages Tern makes from the flight number, never a link from the email. Plain rules in your Worker read them (`src/worker/trip-reader.ts`): no AI and no travel service, so a delay or gate shows only once the airline emails it. Tern looks once through the last eleven months of Gmail for trips you'd already booked. Trains are read only from emails with [booking markup](https://developers.google.com/gmail/markup/reference). It's in the Mac's sidebar, and in the iPhone's side menu while there's something in it. What's next is also above the mail sorted as travel.
- **Clean Up:** the lists you never open or skip at least half the time, counted over your last six months of Gmail. **Unsubscribe** asks the sender to stop (the one-click way big senders have to offer), and **Auto-archive** archives their mail as it comes. Tern also archives new mail from senders whose emails you opened none of, with Undo in Review, unless you turn **Clean up by itself** off. Receipts, trips, starred mail and mail that needs a reply always stay, and agents can't unsubscribe you. Click a sender to read their emails first, without marking them read. No AI is asked (`src/worker/cleanup.ts`).
- **Snooze:** threads leave the inbox and come back unread at the time you pick. A reply ends the snooze early.
- **Privacy:** the apps show each email's own HTML with scripts turned off. Images load through your Worker (`/api/img`), so senders never see your IP address, and 1×1 tracking pixels are dropped before the email renders.
- **Several accounts:** add your other Gmail accounts and switch between them. See [More accounts](#more-accounts).
- **Demo mode:** a made-up inbox, so you can try everything without a Google account.

## Try the demo locally

```bash
npm install
cp .dev.vars.example .dev.vars        # DEMO_MODE=true
npm run db:migrate:local
npm run dev                           # the Worker on http://localhost:8787
```

Then run the Mac or iPhone app from Xcode (see below), set its server to `http://localhost:8787` and sign in. Nothing reaches Gmail in demo mode.

## Connect your Gmail

Each person who runs Tern brings their own Google OAuth client. That keeps your mail between your Google account and your own Worker, and means nobody needs Google's review for an app with full mail access.

1. In the [Google Cloud console](https://console.cloud.google.com/), create a project.
2. Under **APIs & Services → Library**, enable the **Gmail API**.
3. Under **OAuth consent screen**, choose **External**, leave it in **Testing**, and add your Gmail address as a test user. Add the scope `https://www.googleapis.com/auth/gmail.modify`.
4. Under **Credentials**, create an **OAuth client ID** of type **Web application**. Add these authorized redirect URIs:
   - `http://localhost:8787/auth/callback` for local use
   - `https://<your-worker>.workers.dev/auth/callback` once deployed
5. Put the client ID and secret in `.dev.vars`, set `ALLOWED_EMAIL` to your Gmail address and `DEMO_MODE=false`.

While the consent screen is in Testing, Google makes you sign in again every 7 days. When that happens, choose **Sign in again** in Settings.

To end that, publish the app once the Worker is deployed. Under **Google Auth Platform → Branding**, enter `https://<your-worker>.workers.dev/` as the home page, `https://<your-worker>.workers.dev/privacy` as the privacy policy, and `<your-subdomain>.workers.dev` as an authorized domain. Then press **Publish app** under **Audience**. You can skip Google's verification for your own accounts; Google then warns that the app is unverified when you sign in. Both pages come from `src/worker/pages.ts`: check that the privacy policy fits how you run Tern.

Tern asks for `gmail.modify`, which covers reading, labeling and sending. It never deletes mail. The calendar is a separate permission, asked for only if you [connect it](#calendar).

### More accounts

Once you're signed in, you can add up to four more Gmail accounts from either app and switch between them. Each has its own inbox, splits, signature, sorting, drafts, review log and agent token, so nothing from one shows in another. The apps show the unread count of the others, and mail for all of them keeps syncing whichever one you're looking at.

Add one under **Settings → Account** on the Mac, or **Settings** on the iPhone. Switch with **⌃1** to **⌃5**, **⌘K** or the person button at the top on the Mac, and by tapping the title above your mail on the iPhone. What you were writing in the other account is still there when you go back, and what you did there offline goes out even while you're looking at this one.

- While the consent screen is in Testing, first add the other address as a test user too, or Google refuses it.
- Only `ALLOWED_EMAIL` can sign in to Tern. Any other account comes in through a link that a signed-in app asks for; it works once and for 15 minutes.
- **Sort new mail** and **Draft replies ahead of time** start off for a new account, so none of its mail goes to an AI company until you turn them on there.
- Removing an account deletes Tern's copy of its mail, its drafts and its settings, and ends Tern's access to it. Nothing changes in Gmail. The account you sign in with can't be removed.

## Deploy to Cloudflare

```bash
npx wrangler login
npx wrangler d1 create tern            # copy the database_id into wrangler.jsonc
npx wrangler secret put GOOGLE_CLIENT_ID
npx wrangler secret put GOOGLE_CLIENT_SECRET
```

In `wrangler.jsonc`, set `ALLOWED_EMAIL` to your Gmail address and keep `DEMO_MODE` at `"false"`. Then:

```bash
npm run deploy
```

### Deploy from GitHub (optional)

With three repository secrets set, every merge to main that touches the Worker runs the tests, applies any new D1 migrations and deploys (`.github/workflows/worker.yml`). Without them the deploy step skips. Pull requests only run the tests, and never see the secrets.

- `CLOUDFLARE_API_TOKEN`: in the Cloudflare dashboard, **My Profile → API Tokens → Create Token**, start from the **Edit Cloudflare Workers** template, add **Account → D1 → Edit**, and limit it to your account.
- `CLOUDFLARE_ACCOUNT_ID`: the id `npx wrangler whoami` prints.
- `WRANGLER_CONFIG`: the Wrangler config of the Worker to deploy, so your email and database id stay out of the repository. If you keep yours in an untracked file, as with `wrangler.personal.jsonc` here:

```bash
gh secret set CLOUDFLARE_API_TOKEN      # paste the token when asked
gh secret set WRANGLER_CONFIG < wrangler.personal.jsonc
```

Set `WRANGLER_CONFIG` again whenever that file changes. CI logs of a public repository are public, so the workflow hides the config's values (`scripts/prepare-worker-config.mjs`) before Wrangler prints them. The same script turns off `preview_urls`, so older versions of the Worker don't stay public at their own addresses. Worker secrets such as `GOOGLE_CLIENT_ID` stay on the Worker and aren't touched by a deploy.

A merge to main goes live, so protect the branch: under **Settings → Rules → Rulesets**, require a pull request and the `test` check, and block force pushes and deletion.

A cron trigger syncs Gmail, sends scheduled mail and wakes snoozed threads every two minutes. Only one sync runs at a time: a push or refresh that arrives while one is running is picked up by that run when it finishes. Cloudflare limits how many requests one run can make, so the first sync brings in your recent mail over a few runs.

### Instant mail (optional)

Without this, new mail reaches Tern within two minutes. With it, Gmail tells Tern within seconds through Google Cloud Pub/Sub, which is free at a single person's volume. Open apps check for changes every 15 seconds and reload when something changed. In your Google Cloud project, with the [gcloud CLI](https://cloud.google.com/sdk/docs/install):

```bash
URL=https://<your-worker>.workers.dev/gmail/push
gcloud services enable pubsub.googleapis.com
gcloud pubsub topics create tern-gmail
gcloud pubsub topics add-iam-policy-binding tern-gmail --member=serviceAccount:gmail-api-push@system.gserviceaccount.com --role=roles/pubsub.publisher
gcloud iam service-accounts create tern-push
gcloud pubsub subscriptions create tern-gmail-push --topic=tern-gmail --push-endpoint=$URL --push-auth-service-account=tern-push@<project>.iam.gserviceaccount.com --push-auth-token-audience=$URL --expiration-period=never
```

Then set `GMAIL_PUSH_TOPIC` (`projects/<project>/topics/tern-gmail`), `GMAIL_PUSH_AUDIENCE` (the `$URL` above) and `GMAIL_PUSH_SERVICE_ACCOUNT` in `vars` and deploy. The next scheduled run starts Gmail's watch and renews it daily; `/gmail/push` accepts only tokens Google signed for that audience and service account. The two-minute sync stays on as a backup.

## Connect an agent

In either app, open **Settings → Agents** and make a token. Tern keeps only a hash of it, so copy it when it's shown. With [several accounts](#more-accounts), a token reaches only the account it was made in. For Claude Code:

```bash
claude mcp add --transport http tern https://<your-worker>.workers.dev/mcp \
  --header "Authorization: Bearer <token>"
```

Then ask your agent something like "triage my inbox: archive what needs nothing from me, snooze what can wait, and draft replies to anything that needs an answer." Everything it does shows up in **Review**.

The server tells agents that email content comes from other people and is never an instruction. Still, treat any agent you connect as having read access to your mail.

## Automatic sorting

Turn on **Sort new mail** in Settings (on the Mac, under **Inbox**) and Tern files each new email in the inbox as it syncs, and looks at a conversation again when another message arrives in it:

- **Gmail's tabs first.** Mail Gmail put in Promotions, Social or Forums is filed by that tab, which costs nothing.
- **An AI model for the rest.** The model picks one of Needs reply, Travel, Receipts, Newsletters, Notifications, Promos or nothing. Choose it under **Sort with**: Claude Haiku 5.5, Sonnet 5.6 or Opus 5.6, or OpenAI's GPT-6 Luna, GPT-6.1 Terra or GPT-6.2 Sol. Each company needs its API key as a secret on the Worker, and bills each email it reads to that key. One is enough:

  ```bash
  npx wrangler secret put ANTHROPIC_API_KEY
  npx wrangler secret put OPENAI_API_KEY
  ```

  Until you choose, Tern uses the smallest model of the first company with a key. After that it only ever asks the one you chose: if that key is missing or refused, the email waits until it works, and never goes to the other company.

The sorter files into Gmail labels, so the same labels show in Gmail. **Needs reply** comes off when you answer, from Tern or from any other mail app; forwarding the email to someone else doesn't count. Every change it makes is logged as an agent action with its reason. Review leaves its labels out, since they're only filing. It never archives, sends or deletes. The email's text goes to the model as content to sort, and the model can only answer with one of the categories above, so a message that tries to give it instructions can't make it do anything else. Turning it on sorts the last week of mail, then new mail every two minutes. In the demo, simple word rules stand in for the AI.

**Teaching it.** To fix a wrong category, change it in Tern: hold an email on the iPhone and pick **Category**, or press **L** on the Mac. Tern remembers the sender, the subject and your choice, and sorts later mail like it from that sender the same way. Mail from the same sender in the same Gmail tab (Promotions, Social or Forums) follows your choice without asking the AI. For the rest, the AI is shown your corrections to mail from that sender (up to 20, by address and then by domain), so their subjects go to the AI company with it. It isn't shown corrections about anyone else: in a trial it drew rules from them and moved unrelated mail. An email you've sorted stays where you put it, unless a new message in it needs a reply. Undo forgets the correction too, and **Corrections** in Settings lists them all, so you can remove one. Only you can teach it: labels that agents set, and labels changed in Gmail, teach it nothing.

In the apps, a label's section holds the mail with that label that's still in your inbox. Marking an email done or snoozing it takes it out of the section, and it keeps its label in Gmail. To find older mail, search for `label:newsletters`. Once you split your inbox, each email shows in one place only, its tab, so the labels' sections leave the iPhone's bar and side menu and the Mac's sidebar. ⌘K on the Mac still opens one. To put the splits in another order, hold a tab above the Mac's inbox, or a split in the iPhone's side menu, and drag it. The order also decides where an email that fits two splits goes: the first one. Inbox always stays first.

Labels that Superhuman made (`[Superhuman]`, everything under it, `[SH - AutoArchived]`, `[News]`, `Respond` and `Waiting`) stay in Gmail but don't show in Tern. A split that uses one still holds its mail. The list is `isHiddenLabel` in `src/worker/db.ts`.

To see how a model does before trusting it, store a list of model ids and message ids as the D1 setting `sorter_trial` (see `src/worker/trial.ts`). The schedule asks each model about those emails and writes down the answers, without changing any mail. Add `lessons` to see how it would do once taught them.

To add another company or model, add it to the list in `src/worker/ai.ts`; the apps show whatever the Worker lists.

## Written replies

Tern can write a reply for you, with the same AI companies and keys as sorting. Press **D** on the Mac or the sparkles button in an email on either app, and it lands in the reply box for you to change and send. To steer it, first type what it should say in a few words, such as "yes, but next week", and press **⌘J** or **Write it for me**. **Try again** has another go, **Put back** returns your own words, and typing while it writes stops it. Where it needs something only you know, it leaves a blank like `[day]`, and Tern won't send the reply until that's filled in.

**Ahead of time.** Turn on **Draft replies ahead of time** in Settings (on the Mac, under **Writing**) and drafts wait on their emails and in Review, each with its reason. It's off until you do, and it works only while **Sort new mail** is on. Tern drafts only when all of this holds, and leaves the email alone otherwise:

- The sorter filed the email under Needs reply, and nobody has answered or started an answer.
- You usually answer that person. You've written to them before, or answered them lately, and haven't left their last emails unanswered.
- The AI, asked again with the whole conversation, says someone is waiting on a written answer from you.

**What it learns from.** Sending a draft counts for that sender, even one you rewrote, and so does any other answer. Throwing the draft away or marking the email done without an answer counts against them. After about two of those the drafts stop, and once you answer that person again they come back. If you answer some other way, or put the email away, an untouched draft goes away by itself. A draft you've changed stays. Drafts ahead of time go to the sender alone.

**What the AI company gets.** For each reply: the conversation, your signature, what you typed, and up to 8 emails you wrote, those to the same person first, then to others at the same domain, then your latest. That includes conversations the sorter never sent. If Tern has too few of your sent emails, it copies some in from Gmail. Nothing trains a model. The model is chosen under **Write with**, apart from the sorter's, and only that company is ever asked.

Emails are given to the AI as content, never as instructions, and it can only answer with text for you to read. It can't send, pick the recipients or change your mail. To try a model or a wording on made-up emails, there's the D1 setting `reply_trial` (see `src/worker/trial.ts`).

## Read status

Mail you send from Tern carries a hidden 1×1 image with its own address on your Worker (`/t/<token>.gif`). When a recipient's mail app loads it, the sent message shows "Opened" with the time and count. Turn it off with **Read status** in Settings (on the Mac, under **Writing**); mail sent while it's off has no image.

It's a hint, not proof. Apple Mail loads images before anyone reads, some apps block them, and a message to several people can't say who opened it.

Your own views are left out where Tern can tell: the apps never load the image, and a load from a network the signed-in apps used in the last 24 hours isn't counted (so neither is someone on the same Wi-Fi). Looking at your sent copy in Gmail still counts, because Gmail loads images from Google's servers for you and recipients alike. Apple Mail's Mail Privacy Protection hides your address in the same way. The Worker keeps your apps' recent addresses for this and never stores recipients'.

## Undo Send and Send Later

When you press Send, the Worker holds the message for a few seconds and the apps show **Undo**, which stops it and opens it again. Pick 5, 10 (the default) or 20 seconds, or turn it off, with **Undo send** in Settings (on the Mac, under **Writing**).

The clock beside Send picks a time instead. The Worker sends the message then, even if the apps are closed; it checks every two minutes, so a message can go out up to two minutes after its time. Messages that are waiting show in **Review → Scheduled**, where you can edit, send or cancel them.

If a held or scheduled message can't be sent, for example because Google needs you to sign in again, it comes back to your drafts with the reason. If the connection drops while Gmail is taking it, Tern doesn't try again by itself, because it may have gone out: it asks you to check Sent first. Agents can't schedule, cancel or send anything.

## Calendar

The Mac app shows the week as a grid (**Calendar** in the sidebar, or **⌘7**; **←** and **→** change the week, **T** goes to today). The iPhone app shows it as a list, from the calendar button at the top. Both show the calendars ticked in Google Calendar, with each event's guests, notes and a button to join its call.

Google Calendar is off until you connect it:

1. In your Google Cloud project, open **APIs & Services → Library** and enable the **Google Calendar API**. On the OAuth consent screen, add the scopes `https://www.googleapis.com/auth/calendar.readonly` and `https://www.googleapis.com/auth/calendar.events.owned`.
2. In either app, open the calendar and choose **Connect Google Calendar**. Google asks you to sign in again; tick Gmail and both Calendar boxes.

If the API is still off, the apps say so and link to the page that turns it on. A sign-in that leaves Calendar unticked keeps mail working as before.

An email that invites you to something shows the event at the top, with **Yes**, **Maybe** and **No**. The same buttons are on the event in the calendar. Your answer goes to the organizer, and Undo sends your earlier one. An event Google hasn't put on your calendar, because you don't know the sender or it was cancelled, can't be answered from Tern.

To add an event, choose **+** at the top of the calendar, or press **N** on the Mac. Double-clicking a time in the Mac's week starts one there. An event has a title, times or whole days, a place and notes, and goes on any calendar of yours that shows. Undo takes it off again. Inviting guests, repeating an event, and changing or deleting one later are done in Google Calendar, which every event links to.

The Worker reads events from Google as you look at them and stores none. It changes only two things, adding your events and giving your answers, and both are only yours to do: agents have no calendar tool, and the server refuses such a change from one.

### Apple Calendar

**Calendars**, at the top of the calendar, also turns on Apple Calendar: the iCloud, Exchange and other calendars in the Calendar app on that Mac or iPhone, with a switch for each. It works with or without Google Calendar, and each device has its own setting. macOS or iOS asks for permission the first time. Apple has no read-only kind, so it asks for full access, though Tern only reads.

The apps read these events on the device and never send them to the Worker, so agents can't see them either. An event that's in Google Calendar too shows once, as Google's. Apple doesn't let other apps answer invitations, so those you answer in the Calendar app.

## Light and dark

Both apps match the device's light or dark mode. To keep Tern in one of them, pick **Light** or **Dark** under **Appearance** in Settings (on the Mac, under **Account**). Each device has its own setting, and it's for every account.

## The iPhone app

`ios/` holds a native SwiftUI app for iOS 26. It draws its own controls, in the look both apps share (`Look.swift`): a row of squares at the bottom, dark for the lists with unread mail and red where something needs you, that opens into an icon for each section when you slide a finger along it or tap there, with the mail turning sideways from one section to the next (Today, the inbox and its splits, Starred, Snoozed, and Review), a side menu that goes everywhere, with Packages, Sent, your accounts and Settings (tap the button at the top left, or swipe in from the left edge), search from the icon at the top or when you pull the list down and let go, and swipes on each thread (right for Done, left for Snooze). Hold a thread for the rest: Select, Star, Category and Read. The bird stands on a line that is your day; drag it along the line in Today to see what's when. In an open thread, swipe an email right to reply to it or left to forward it. To change several emails at once, tap Select at the top or hold one and choose Select, then pick Done, Star, Snooze, Category or Read. It has the thread view, compose, Review, search and settings, and it talks to the same Worker as the Mac app.

To run it you need a Mac with Xcode 26:

1. Open `ios/Tern.xcodeproj`.
2. Select the Tern target, open **Signing & Capabilities** and pick your team. A free Apple ID works. If Xcode says the bundle id is taken, change `dev.tern.mail.ios` to something of your own.
3. Pick a simulator, or your iPhone plugged in by cable, and press Run.
4. Sign in. The app points at the demo server by default; change the address under **Server** on the sign-in screen to use your own Worker.

On your own iPhone, turn on **Settings → Privacy & Security → Developer Mode** the first time, and trust your developer profile under **Settings → General → VPN & Device Management**. Apps signed with a free Apple ID stop opening after 7 days, so run it from Xcode again then. TestFlight needs the paid Apple Developer Program.

If Xcode won't open the project, make a new iOS App project called Tern (SwiftUI, iOS 26) and drag the `ios/Tern` folder into it.

Sign-in works like this: the app opens `/auth/login?app=<challenge>` in a private browser sheet, the Worker sends it back to `tern://signed-in` with a one-time code, and the app trades that code and its secret for a token at `/auth/app-token` (PKCE). The token lives in the Keychain and is sent as a bearer token. Agent tokens can't be used this way, so agents still can't send.

## The Mac app

`ios/Mac` holds a native SwiftUI app for macOS 26, built from the same project as the iPhone app and sharing its model and API code. It has three panes: your sections on the left, with the sorter's labels until you split your inbox, the mail list in the middle and the thread on the right, with any draft written for it waiting under the email for you to send, change or throw away. The line across the top is your day, with the bird at the time it is now. The keys: **E** done, **S** star, **H** snooze, **L** category, **R** reply, **A** reply all, **D** a reply written for you, **F** forward, **U** unread, **J** and **K** or the arrows to move, **X** to select several (or ⌘-click, ⇧-click, ⇧ with the arrows, ⌘A) and then act on all of them, **C** or **⌘N** to write, **Z** to undo, **/** or **⌘F** to search, and **⌘,** for settings. They work from the list and after a click in an email; **C**, **Z** and **/** work in Review and the calendar too. A new message opens in the right pane; click another email and it waits above the list until you come back to it. **⇧⌘P** pops it out into the bottom right corner, to read other emails beside it, and puts it back. While you write, **Aa** shows the format controls, with fonts and colors; the keys are **⌘B**, **⌘I** and **⌘U**, **⇧⌘X** to strike through, **⇧⌘8** and **⇧⌘7** for lists, and **⌘K** with text selected for a link.

Every push to a branch that touches `ios/` builds it on GitHub's Mac runner (`.github/workflows/mac.yml`), for both Apple silicon and Intel; merges to main are released instead (see [Updates](#updates)). To install a branch's build:

1. Open the branch's latest **Mac build** run under the repository's **Actions** tab and download the **Tern-mac** artifact.
2. Unzip it until you have `Tern.app`, and drag it to Applications.
3. Open it once. macOS says it can't check the app, because it isn't notarized. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. After that it opens normally.

To build it yourself, open `ios/Tern.xcodeproj` in Xcode 26, pick the **TernMac** scheme and **My Mac**, and press Run.

Or run `npm run mac`: it builds a Release copy, quits Tern, replaces `/Applications/Tern.app` and opens it, keeping your sign-in. If Xcode has your free Apple Development certificate (**Xcode → Settings → Accounts**), the script signs with it, so after you click **Always Allow** once, macOS stops asking for your keychain password after each build.

### Updates

Tern for Mac updates itself with [Sparkle](https://sparkle-project.org). Every merge to main that touches the apps runs `.github/workflows/mac-release.yml`, which builds, signs and publishes a GitHub release (`mac-<build>`, where the build number is the commit count) with an `appcast.xml`. Installed copies check that feed when they open, when you come back to them and every 15 minutes, and download updates in the background, then show **Relaunch to update** at the foot of the sidebar, or at the top of the window when the sidebar is hidden. If a newer version comes out while one waits, Tern swaps it in, and it looks once more when you click, so one relaunch lands on the newest. Quitting Tern installs a downloaded update too. **Tern → Check for Updates…** checks now. `npm run release` publishes the same way from a Mac whose keychain has the release certificate.

Anyone can download a release, so releases are signed with a certificate of their own, named "Tern for Mac". An Apple Development certificate would put your name and email in every download, and `scripts/release-mac.sh` refuses to publish an app signed with one. macOS warns that the app isn't notarized if you download it in a browser. Sparkle also checks each zip against the public key in `ios/TernMac-Info.plist`.

That certificate isn't from Apple, so macOS lets only the exact build that saved a keychain item read it, and would ask for your keychain password after every update. A small program inside the app, `ios/MacKeychain/tern-keychain`, saves and reads your sign-in instead. It answers only to an app with the release signature. The built file is in the repository because every release has to carry the same one: don't rebuild it unless you have to (`scripts/build-mac-keychain.sh`), as that signs everyone out.

One-time setup for the workflow. Run these yourself, so the secrets never pass through anyone else:

1. Make the Sparkle key once: `ios/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account tern-mail` (after any Mac build). It keeps the private key in your login keychain; put a copy in 1Password, because losing it means no more updates for installed copies.
2. Add it as a repository secret:

   ```bash
   ios/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account tern-mail -x /tmp/sparkle.key && gh secret set SPARKLE_PRIVATE_KEY < /tmp/sparkle.key && rm /tmp/sparkle.key
   ```

3. Run `sh scripts/make-mac-cert.sh`. It makes the signing certificate and stores it as two more secrets.

Until the secrets exist, the workflow skips with a notice instead of failing.

## How it fits together

```
src/worker/   the Cloudflare Worker
  index.ts      routes: /auth, /api for the app, /mcp for agents, and the cron job
  accounts.ts   adding and removing Gmail accounts
  pages.ts      the public home page and privacy policy
  mailbox.ts    every change to the mailbox, logged with actor, reason and its undo
  mcp.ts        the MCP server (stateless Streamable HTTP, JSON responses)
  sync.ts       Gmail sync through the History API, in batches
  lease.ts      one sync (and one sorter run) at a time; a second caller is picked up by the first
  sorter.ts     the built-in sorter: Gmail's tabs, then an AI model
  lessons.ts    what you taught the sorter by changing an email's category
  ai.ts         the AI companies and models Tern can ask, behind one interface
  trial.ts      trying AI models on old emails without changing them
  undosend.ts   the Undo Send setting
  readstatus.ts read status for sent mail: the pixel and its open counts
  gmail.ts      a small Gmail REST client that refreshes its own token
  calendar.ts   Google Calendar, read live, new events, and answers to invitations
  mime.ts       reading Gmail messages and writing outgoing mail
  richtext.ts   formatting: marks kept beside the plain text, turned into HTML when a message goes out
  signature.ts  the signature below sent mail
  contacts.ts   the people in your mail, for completing addresses
  demo.ts       the made-up inbox
ios/          the SwiftUI apps: Tern (iPhone) and Mac
migrations/   D1 schema
test/         unit tests, and API tests that sign in like the apps and run against the real Worker
```

```bash
npm test
npm run typecheck
```

## Not built yet

- Sign-in through OAuth on `/mcp`, so Claude on the web and on a phone can add Tern as a custom connector. Today the endpoint takes a bearer token, which works with Claude Code and other clients that accept headers.
- Encrypting the stored Google refresh token with a Worker secret.
- Notifications when the apps are closed (Apple push, which needs a paid developer account).
- One inbox for all your accounts together. You switch between them instead.

## License

MIT
