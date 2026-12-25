// Shapes shared by the Worker and the apps.

export type Actor = "agent" | "human";

export interface ThreadSummary {
  id: string;
  subject: string;
  snippet: string;
  fromName: string;
  fromEmail: string;
  participants: string[];
  lastMessageAt: number;
  messageCount: number;
  labels: string[];
  unread: boolean;
  starred: boolean;
  inInbox: boolean;
  snoozedUntil: number | null;
  /** Who you wrote to, by name, while every email in it is yours. Empty once someone has answered. */
  sentTo: string[];
}

/** A file in an email. The file itself stays in Gmail until someone opens it. */
export interface Attachment {
  /** Which part of the email it is. Gmail's own attachment ids change on every read, so they aren't kept. */
  partId: string;
  filename: string;
  mimeType: string;
  size: number;
  /** Set when the email's HTML can show it, as cid:<contentId>. */
  contentId: string | null;
  /** Shown inside the email's body, such as a logo, rather than attached as a file. */
  inline: boolean;
}

/** A stretch of text that is bold, a link and so on. Positions count UTF-16 units, as both JavaScript and the apps do. */
export interface Mark {
  start: number;
  end: number;
  style: "bold" | "italic" | "underline" | "strike" | "link" | "font" | "size" | "color" | "highlight";
  /** Where a link goes. */
  href?: string;
  /** Which font, size, color or highlight: a name from the lists in `src/worker/richtext.ts`. */
  value?: string;
}

/** Plain text with its formatting kept beside it. */
export interface RichText {
  text: string;
  marks: Mark[];
}

/** Someone to complete an address with. */
export interface Contact {
  name: string;
  email: string;
}

/** A file on a draft that hasn't been sent. */
export interface DraftAttachment {
  id: number;
  filename: string;
  mimeType: string;
  size: number;
  contentId: string | null;
  /** False while its pieces are still arriving, or if the upload was cut off. */
  uploaded: boolean;
}

export interface Message {
  id: string;
  threadId: string;
  fromName: string;
  fromEmail: string;
  to: string;
  cc: string;
  /** Only on your own sent mail: Gmail doesn't tell anyone else. */
  bcc: string;
  replyTo: string;
  subject: string;
  date: number;
  snippet: string;
  bodyText: string;
  bodyHtml: string;
  messageIdHeader: string;
  referencesHeader: string;
  /** Set on mail sent from Tern with read status on; null everywhere else. */
  readStatus: ReadStatus | null;
  /** Null for mail stored before Tern kept this; opening the thread fills it in from Gmail. */
  attachments: Attachment[] | null;
}

/** How often a sent message's pixel was loaded. A hint: some mail apps preload images, others block them. */
export interface ReadStatus {
  opens: number;
  firstOpenedAt: number | null;
  lastOpenedAt: number | null;
}

export interface ThreadDetail extends ThreadSummary {
  messages: Message[];
}

export interface Label {
  id: string;
  name: string;
  type: "system" | "user";
}

export type ActionKind =
  | "archive"
  | "unarchive"
  | "mark_read"
  | "mark_unread"
  | "star"
  | "unstar"
  | "label"
  | "snooze"
  | "unsnooze"
  | "draft"
  | "discard_draft"
  | "schedule_send"
  | "send_failed"
  | "answer_invitation"
  | "add_event"
  | "unsubscribe"
  | "sender"
  | "send";

export interface ActionRecord {
  id: number;
  createdAt: number;
  actor: Actor;
  kind: ActionKind;
  threadId: string | null;
  threadSubject: string | null;
  params: Record<string, unknown>;
  reason: string;
  canUndo: boolean;
  undoneAt: number | null;
}

export interface Draft {
  id: number;
  createdAt: number;
  updatedAt: number;
  createdBy: Actor;
  threadId: string | null;
  threadSubject: string | null;
  inReplyToMessageId: string | null;
  to: string;
  cc: string;
  bcc: string;
  subject: string;
  body: string;
  /** The body's formatting. */
  marks: Mark[];
  /** Whether your signature goes below it when it's sent. */
  signature: boolean;
  reason: string;
  status: "pending" | "sent" | "discarded";
  /** The email this draft forwards. Its text and header go below the body when it is sent. */
  forwardOfMessageId: string | null;
  attachments: DraftAttachment[];
  /** Set once the person has sent it and the Worker is holding it: when it goes out. */
  sendAt: number | null;
  /** Why the last attempt to send it didn't work. */
  sendError: string | null;
}

export interface AccountStatus {
  email: string;
  demo: boolean;
  gmailConnected: boolean;
  lastSyncAt: number | null;
  lastSyncError: string | null;
  pendingDrafts: number;
  mcpTokenSet: boolean;
}

/** What sending answers. With `actionId` set the message is held until `sendAt`, and undoing that action takes it back. */
export interface SendResult {
  actionId: number | null;
  sendAt: number | null;
  /** How many seconds Undo Send holds it; null when it went out at once or was scheduled for later. */
  undoSeconds: number | null;
  messageId?: string;
  threadId?: string;
}

/** What the built-in sorter files an email as; "other" files it nowhere. */
export type SortCategory = "needs_reply" | "travel" | "receipts" | "newsletters" | "notifications" | "promos" | "other";

/** An email the person sorted by hand, which the sorter goes by for later mail like it. */
export interface SortLesson {
  threadId: string;
  createdAt: number;
  category: SortCategory;
  fromName: string;
  fromEmail: string;
  subject: string;
}

/** A company whose AI models Tern can use. */
export type AiProviderId = "claude" | "openai";

/** One of them to choose from. `secret` is the Worker secret that holds its API key, and `ready` says whether that is set. */
export interface AiChoice {
  id: AiProviderId;
  name: string;
  secret: string;
  ready: boolean;
  models: { id: string; name: string }[];
}

/** The reply writer: which AI model it asks, and whether it also drafts replies before you ask. */
export interface RepliesStatus {
  ahead: boolean;
  /** As in SorterStatus: "missing" means the chosen model has no API key, so nothing is written. */
  ai: "connected" | "missing" | "demo";
  provider: AiProviderId;
  model: string;
  providers: AiChoice[];
  /** Why the last draft Tern tried to write by itself didn't work. */
  lastError: string | null;
}

/** The built-in sorter: whether it runs, which AI model it asks, and the ones to choose from. */
export interface SorterStatus {
  enabled: boolean;
  /** Always off, as the switch is gone. Apps from before then can't read the status without it. */
  archiveNoise: false;
  /** "demo" sorts the made-up inbox with simple rules; "missing" means the chosen model has no API key, so only Gmail's tabs are used. */
  ai: "connected" | "missing" | "demo";
  /** The same as `ai`, for apps from before the choice of model. */
  claude: "connected" | "missing" | "demo";
  provider: AiProviderId;
  model: string;
  providers: AiChoice[];
  lastRunAt: number | null;
  lastError: string | null;
  /** What the person has taught it, newest first. */
  lessons: SortLesson[];
}

export type BaseMailbox = "inbox" | "starred" | "snoozed" | "all" | "sent";
/** A built-in mailbox, one label's threads in the inbox as `label:<label id>`, or one tab of the split inbox as `split:<split id>` (`split:other` for the rest). */
export type Mailbox = BaseMailbox | `label:${string}` | `split:${string}`;

/** A tab of the split inbox that the person defines: inbox threads that carry any of these labels. */
export interface Split {
  id: string;
  name: string;
  /** Gmail label ids, user or system (IMPORTANT, CATEGORY_UPDATES…). */
  labels: string[];
}

/** A split as the apps show it, with how many inbox threads it holds. The first tab is always "other", shown as Inbox: the mail no split takes. */
export interface SplitTab extends Split {
  count: number;
  unread: number;
}

/** One of the sections you swipe between on a phone, with how many threads it holds. */
export interface Section {
  id: Mailbox;
  name: string;
  count: number;
  /** How many of those are unread. */
  unread: number;
}

/** One event from Google Calendar, read when an app shows its week. Tern doesn't store any. */
export interface CalendarEvent {
  /** Unique across calendars: the same meeting can be on two of them. */
  id: string;
  title: string;
  /** Times for an event at a time of day; null for an all-day one. */
  start: number | null;
  end: number | null;
  /** Dates (YYYY-MM-DD) for an all-day event; null otherwise. The end is the day after its last. */
  startDate: string | null;
  endDate: string | null;
  location: string;
  /** Written by whoever made the event, sometimes in HTML. Shown as plain text only. */
  description: string;
  /** Where to join the video call. Always https. */
  meetUrl: string | null;
  /** The event in Google Calendar. Always https. */
  url: string | null;
  organizer: string;
  guests: CalendarGuest[];
  /** Your own answer when you're a guest; null on events without guests. */
  myResponse: CalendarResponse | null;
  /** Someone else invited you, on your own calendar, so the answer is yours to give. */
  answerable: boolean;
  /** For one of a repeating event, the id that stands for all of them. */
  seriesId: string | null;
  /** This stands for a whole repeating event, as an invitation to one does. */
  repeats: boolean;
  calendar: string;
  /** The calendar's color in Google Calendar, as #rrggbb. */
  color: string;
  /** The same on every calendar that holds the event, so the apps can tell it's also in Apple Calendar. */
  uid: string | null;
}

export type CalendarResponse = "accepted" | "declined" | "tentative" | "needsAction";

export interface CalendarGuest {
  name: string;
  email: string;
  response: CalendarResponse;
  self: boolean;
}

export interface CalendarReply {
  /** "not_connected" until the person allows it on Google's screen; "api_off" while their Google Cloud project has the Calendar API off. */
  status: "connected" | "not_connected" | "api_off";
  events: CalendarEvent[];
  /** Whether Google lets Tern answer invitations and add events, which someone who connected before Tern could won't have allowed. */
  canAnswer: boolean;
  /** The calendars of yours that show, which are the ones that can take a new event. Your main one is first. */
  calendars: OwnCalendar[];
  /** Calendars Google didn't answer for this time, by name. */
  unavailable: string[];
  /** With "api_off": the page in the Google Cloud console that turns it on. */
  setupUrl: string | null;
}

/** One of the person's own calendars. */
export interface OwnCalendar {
  id: string;
  name: string;
  /** Its color in Google Calendar, as #rrggbb. */
  color: string;
}

/** An event to add to one of the person's calendars. It has times, or dates when it lasts all day, as in CalendarEvent. */
export interface NewEvent {
  /** Made up by the app, so that asking twice doesn't add it twice: 0-9 and a-v, as Google wants it. */
  id: string;
  calendarId: string;
  title: string;
  start: number | null;
  end: number | null;
  startDate: string | null;
  endDate: string | null;
  /** The time zone it was planned in, such as America/New_York. */
  timeZone: string;
  location: string;
  description: string;
}

export interface AddedEvent {
  event: CalendarEvent;
  actionId: number;
}

/** The event an email invites you to. */
export interface InvitationReply {
  /** "none" when the email's calendar file isn't an invitation; "missing" when its event isn't on your calendar. The rest are as in CalendarReply. */
  status: "found" | "missing" | "none" | "not_connected" | "api_off";
  event: CalendarEvent | null;
  canAnswer: boolean;
  setupUrl: string | null;
}

/** What the apps ask for every few seconds, to know when to load again. */
export interface Changes {
  /** The later of the two below, for apps from before they were told apart. */
  changedAt: number;
  /** When sync last stored changed mail. */
  syncedAt: number;
  /** When a change was last made, here or by an agent. */
  actedAt: number;
  lastSyncAt: number | null;
  lastSyncError: string | null;
  /** Every account in Tern, the one that signs in first. */
  accounts: Account[];
}

/** One of the Gmail accounts in Tern. */
export interface Account {
  id: number;
  email: string;
  /** Unread threads in its inbox. */
  unread: number;
  /** Why its last sync failed, if it did. */
  problem: string | null;
}

/** How much is in each section and tab. */
export interface Counts {
  changes: Changes;
  sections: Section[];
  splits: SplitTab[];
}

export type Carrier = "UPS" | "USPS" | "FedEx" | "OnTrac" | "DHL";
export type PackageStatus = "shipped" | "out" | "delayed" | "delivered";

/** Something on its way, or just delivered, as the latest email about it said. */
export interface Package {
  id: string;
  store: string;
  carrier: Carrier | null;
  tracking: string | null;
  order: string | null;
  status: PackageStatus;
  /** The day it's expected, as YYYY-MM-DD in the time zone the app asked with. */
  due: string | null;
  /** The part of that day, such as "4:30 PM – 8:30 PM". */
  hours: string | null;
  deliveredOn: string | null;
  /** Where the building's front desk put it. */
  place: string | null;
  /** The carrier's tracking page. Null when no email gave a number Tern knows a page for. */
  url: string | null;
  /** The email that said so last. */
  thread: ThreadSummary;
  /** What each email about it said, oldest first. */
  updates: PackageUpdate[];
}

/** One step of a package's way, as an email told it. */
export interface PackageUpdate {
  /** `due` is a new day for one that was already on its way, and `desk` the building's front desk having it. */
  what: PackageStatus | "ordered" | "due" | "desk";
  at: number;
  /** The day it was expected from then on. */
  due: string | null;
  /** The email itself, unless it's in the trash. */
  thread: ThreadSummary | null;
}

export type BookingKind = "flight" | "train" | "stay" | "ride";

/** Somewhere a booking starts or ends: an airport with its code, a station, or an address. */
export interface TripPlace {
  code: string | null;
  name: string;
}

/** A flight, train, stay or ride you've booked, as the emails about it say. Days are YYYY-MM-DD and times HH:MM, both as the clock there shows them. */
export interface Booking {
  id: string;
  kind: BookingKind;
  /** The airline or hotel. */
  company: string;
  /** The flight or train number, such as "AA 100". */
  number: string | null;
  /** The confirmation code. */
  code: string | null;
  from: TripPlace | null;
  to: TripPlace | null;
  day: string;
  time: string | null;
  endDay: string | null;
  endTime: string | null;
  /** When that is anywhere, for telling how long is left. */
  starts: number;
  ends: number;
  /** The time it was due to leave, when it's late. */
  wasTime: string | null;
  seat: string | null;
  terminal: string | null;
  gate: string | null;
  /** Where a stay is. */
  address: string | null;
  status: "booked" | "delayed" | "canceled";
  /** Pages made from the airline and the number, never taken from an email. */
  statusUrl: string | null;
  checkInUrl: string | null;
  /** The trip it belongs to: where to, and its first and last day. */
  trip: { name: string; start: string; end: string };
  /** The last email about it. */
  thread: ThreadSummary;
  /** What each email about it said, oldest first. */
  updates: BookingUpdate[];
}

export interface BookingUpdate {
  what: "booked" | "changed" | "checkin" | "delayed" | "canceled";
  at: number;
  /** When it was to start from then on. */
  day: string;
  time: string | null;
  /** The email itself, unless it's in the trash. */
  thread: ThreadSummary | null;
}

/** Everything the apps show before an email is opened. */
export interface Home extends Counts {
  account: AccountStatus;
  /** The list of each tab, or of the inbox without tabs, and of the mailbox that is open. */
  lists: Record<string, ThreadSummary[]>;
  drafts: Draft[];
  scheduled: Draft[];
  agentActions: ActionRecord[];
  labels: Label[];
  signature: RichText;
  packages: Package[];
  /** What you've booked and not yet finished, soonest first. */
  bookings: Booking[];
  /** How many senders there are to clean up after, for the apps to say so. */
  cleanup: number;
}

/** What the person decided about a sender: leave their mail as it is, have it skip the inbox, or that and unsubscribe. */
export type SenderDecision = "keep" | "archive" | "unsubscribed";

/** Someone whose list mail is skipped at least half the time. */
export interface CleanupSender {
  email: string;
  name: string;
  /** Their emails in the last six months, and how many of those were never opened. */
  received: number;
  unopened: number;
  /** Tern can ask them to stop. Otherwise their mail can only skip the inbox. */
  canUnsubscribe: boolean;
  /** Where to unsubscribe by hand, when Tern can't do it. Always https. */
  page: string | null;
  decision: SenderDecision | null;
  /** How many of their emails cleanup has archived. */
  archived: number;
  /** They were asked to stop more than two weeks before their last email. */
  stillSending: boolean;
}

/** A sender's emails, to look through before deciding about them. */
export interface CleanupMail {
  /** The latest first. */
  threads: ThreadSummary[];
  /** The ids of those Tern would leave in the inbox: receipts, trips, starred mail, and mail that isn't from their list. */
  spared: string[];
}

export interface Cleanup {
  /** New mail from senders whose emails are never opened skips the inbox without asking. */
  auto: boolean;
  /** Not every sender has been looked at yet. */
  looking: boolean;
  suggestions: CleanupSender[];
  /** Those the person has decided about, the latest first. */
  decided: CleanupSender[];
}

/** What deciding about senders answers. */
export interface CleanupResult {
  /** What Undo takes back; empty after unsubscribing, which can't be. */
  actionIds: number[];
  cleanup: Cleanup;
}

/** The mail an app keeps on its device. */
export interface RecentMail {
  threads: ThreadSummary[];
  /** The top of some mailboxes, as ids of threads above. */
  lists: Record<string, string[]>;
}
