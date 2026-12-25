// The two pages anyone can open: what Tern is, and what it does with your mail. Google asks for both
// before an app may leave Testing. They hold no name or address of whoever runs this Worker.

const STYLE = `
:root { color-scheme: light dark; --page: #fff; --ink: #000; --soft: #5e5e5e; --line: #e2e2e2; --accent: #000; --red: #ff2e12; }
@media (prefers-color-scheme: dark) { :root { --page: #1c1b1a; --ink: #ece9e4; --soft: #a29e97; --line: #484542; --accent: #ece9e4; --red: #ff5e40; } }
body { margin: 0; background: var(--page); color: var(--ink); font: 17px/1.6 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; }
main { max-width: 38rem; margin: 0 auto; padding: 4.5rem 1.5rem 4rem; }
h1 { font-size: 2.1rem; line-height: 1.2; letter-spacing: -0.02em; margin: 0 0 1rem; }
h2 { font-size: 1.15rem; line-height: 1.35; margin: 2.4rem 0 0.5rem; }
p, ul { margin: 0 0 1rem; }
ul { padding-left: 1.2rem; }
li { margin-bottom: 0.45rem; }
a { color: var(--accent); }
h1 svg { display: block; height: 4.5rem; }
.lead { font-size: 1.2rem; line-height: 1.5; }
.soft { color: var(--soft); }
footer { margin-top: 3rem; padding-top: 1.2rem; border-top: 1px solid var(--line); color: var(--soft); font-size: 0.95rem; }
`;

/** The name as the apps draw it (`ios/Tern/TernMark.swift`): the r is a tern. */
const NAME = `<svg role="img" aria-label="Tern" viewBox="0 -690 1727 690" fill="currentColor"><path d="M80-690H220V-460H320V-340H220V0H80V-340H0V-460H80Z"/><path d="M489-230H813A230 230 0 1 0 813-184H489Z"/><path d="M873 0V-280A180 180 0 0 1 1233-280H1013V0Z"/><path fill="var(--red)" d="M1013-280H1313L1013-164Z"/><path d="M1357 0V-275A185 185 0 0 1 1727-275V0H1587V-275H1497V0Z"/></svg>`;

const page = (title: string, body: string) => `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${title}</title>
<style>${STYLE}</style>
</head>
<body>
<main>${body}</main>
</body>
</html>
`;

/** Nothing on them loads or runs, and search engines are asked to leave them out: this is somebody's own mail server. */
export const PAGE_HEADERS = {
  "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  "Cache-Control": "public, max-age=300",
  "Referrer-Policy": "no-referrer",
  "X-Content-Type-Options": "nosniff",
  "X-Robots-Tag": "noindex",
};

export const HOME_PAGE = page(
  "Tern",
  `
<h1>${NAME}</h1>
<p class="lead">An email and calendar app for Gmail, on the Mac and iPhone.</p>
<p>Tern shows your Gmail inbox in its own apps. You read, search, write and send mail there, and archive, label, star or snooze it. It can also:</p>
<ul>
<li>sort new mail into categories, such as what needs a reply</li>
<li>write a reply for you to check, change and send</li>
<li>show your Google Calendar, add events to it and answer invitations</li>
<li>list the packages on their way to you, from the shipping emails you get</li>
<li>show the flights, stays and rides you've booked, from the emails that confirm them</li>
<li>help you leave mailing lists you never read</li>
</ul>
<p>Only you can send. An AI agent you connect can sort mail and draft replies, and each change it makes is listed and can be undone.</p>
<h2>Who can use it</h2>
<p>This is a private copy of Tern. The person who runs it uses it for their own Gmail accounts, and it lets nobody else sign in. You sign in from the Mac or iPhone app, not on this page.</p>
<footer><a href="/privacy">Privacy policy</a></footer>
`,
);

export const PRIVACY_PAGE = page(
  "Privacy policy for Tern",
  `
<h1>Privacy policy</h1>
<p class="lead">Tern uses your Google data to show you your mail and calendar and to do what you ask with them. It isn't sold, and there are no ads and no analytics.</p>
<p class="soft">Last changed December 24, 2026. This covers the copy of Tern at this address, which is run privately for one person's own Gmail accounts.</p>

<h2>What Tern gets from Google</h2>
<ul>
<li><strong>Gmail:</strong> your email address, your messages with their files, and your labels. Tern uses this to show, search, sort, change and send your mail. It doesn't permanently delete mail from Gmail.</li>
<li><strong>Google Calendar, only if you connect it:</strong> your calendars and events. Tern uses this to show them, to add the events you make and to send your answers to invitations.</li>
</ul>

<h2>What is stored, and where</h2>
<ul>
<li><strong>On Tern's server,</strong> which runs at Cloudflare: a copy of your recent mail, older mail you've looked up and emails about trips you've booked, your labels, drafts with their files, settings, a log of changes, what it works out from your mail (such as your packages and trips, and how often you open each sender's mail), and the key Google gives Tern to reach your account. Files you receive stay in Gmail, and calendar events are read from Google each time and not stored.</li>
<li><strong>On your Mac or iPhone:</strong> recent mail and its pictures, so they open without a connection, and your sign-in, in the Keychain. If you turn on Apple Calendar, its events are read on the device and never sent to the server.</li>
<li><strong>Network addresses:</strong> the server keeps the addresses your own signed-in apps connect from for about a day, so that opening your own sent mail isn't counted as someone reading it.</li>
</ul>
<p>Tern's pages set no cookies, apart from short-lived ones while you sign in with Google.</p>

<h2>Who else gets any of it</h2>
<ul>
<li><strong>Cloudflare</strong> runs the server and stores its data.</li>
<li><strong>An AI company, only for the features you use:</strong> Anthropic or OpenAI, whichever one is chosen in Settings. If you turn on sorting, it gets the sender, subject and text of new mail, and the subjects and categories of mail you've sorted yourself from the same sender. If you have Tern write a reply, it gets that conversation, your signature, what you typed and a few emails you wrote before, to match your style. It may keep these for a limited time to check for abuse, under its own terms.</li>
<li><strong>An agent, only if you connect one:</strong> it can read your mail through Tern, so whoever runs that agent gets what it reads. It can't send mail, and it can't see your calendar.</li>
<li><strong>The people you write to</strong> get what you send. Mail sent from Tern holds a small hidden image that shows you whether it was opened and when. You can turn this off in Settings. Tern doesn't store recipients' network addresses.</li>
<li><strong>Senders:</strong> pictures in emails are fetched by Tern's server, so the sender can tell that a picture was loaded but doesn't get your network address. If you unsubscribe from a list, Tern asks its sender to stop.</li>
</ul>
<p>Nobody else gets it. No person reads your mail through Tern except you, unless you ask for help with a particular email or the law requires it.</p>

<h2>Google's rules</h2>
<p>Tern's use of information received from Google APIs, and its transfer to any other app, adheres to the <a href="https://developers.google.com/terms/api-services-user-data-policy">Google API Services User Data Policy</a>, including the Limited Use requirements. Your Google data is never used for advertising, to judge credit, or to train AI models.</p>

<h2>How long it's kept, and how to remove it</h2>
<ul>
<li>Signing out deletes the mail saved on that device. Tern's server keeps its copy, so it's there when you sign in again.</li>
<li>Removing an added account in Settings deletes the server's copy of its mail, drafts and settings, and gives back Google's permission. Nothing changes in Gmail. The first account, which Tern is signed in with, goes when the person who runs this server deletes its database.</li>
<li>Cloudflare's backups can hold deleted data for up to 30 days more.</li>
<li>You can end Tern's access yourself at any time, on the <a href="https://myaccount.google.com/connections">connections page of your Google Account</a>.</li>
</ul>

<h2>How it's protected</h2>
<p>Everything travels over encrypted connections, and Cloudflare encrypts what it stores. Only the accounts of the person who runs this server can be used with it.</p>

<h2>Changes and questions</h2>
<p>If what Tern does with your data changes, this page changes with it. For questions, or to have your data deleted, write to the contact address shown for Tern on Google's sign-in screen.</p>
<footer><a href="/">About Tern</a></footer>
`,
);
