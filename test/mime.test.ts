import { describe, expect, it } from "vitest";
import { base64UrlToBytes, buildRawMessage, htmlToText, parseAddressList, parseGmailMessage, toBase64Url } from "../src/worker/mime";

describe("addresses", () => {
  it("splits lists without breaking quoted names", () => {
    const list = parseAddressList('"Ruiz, Ana" <ana@x.example>, Leo <LEO@x.example>, plain@x.example');
    expect(list).toEqual([
      { name: "Ruiz, Ana", email: "ana@x.example" },
      { name: "Leo", email: "leo@x.example" },
      { name: "", email: "plain@x.example" },
    ]);
  });
});

describe("parseGmailMessage", () => {
  it("reads headers and the text and html parts, skipping attachments", () => {
    const msg = parseGmailMessage({
      id: "m1",
      threadId: "t1",
      labelIds: ["INBOX", "UNREAD"],
      snippet: "Hi &amp; hello",
      internalDate: "1700000000000",
      payload: {
        mimeType: "multipart/mixed",
        headers: [
          { name: "From", value: "Maya Brooks <maya@example.org>" },
          { name: "To", value: "you@example.com" },
          { name: "Subject", value: "Café plans" },
          { name: "Message-ID", value: "<abc@mail.example>" },
        ],
        parts: [
          {
            mimeType: "multipart/alternative",
            parts: [
              { mimeType: "text/plain", body: { data: toBase64Url("Café at 7? ☕") } },
              { mimeType: "text/html", body: { data: toBase64Url("<p>Café at 7?</p>") } },
            ],
          },
          { mimeType: "application/pdf", filename: "menu.pdf", body: { attachmentId: "att1", size: 100 } },
        ],
      },
    });
    expect(msg.fromName).toBe("Maya Brooks");
    expect(msg.fromEmail).toBe("maya@example.org");
    expect(msg.subject).toBe("Café plans");
    expect(msg.bodyText).toBe("Café at 7? ☕");
    expect(msg.bodyHtml).toBe("<p>Café at 7?</p>");
    expect(msg.snippet).toBe("Hi & hello");
    expect(msg.date).toBe(1700000000000);
    expect(msg.messageIdHeader).toBe("<abc@mail.example>");
  });
});

describe("buildRawMessage", () => {
  it("encodes non-ASCII subjects and bodies and keeps threading headers", () => {
    const raw = buildRawMessage({
      from: "you@example.com",
      to: "Ana Ruiz <ana@x.example>",
      subject: "Re: Café plans",
      body: "Sounds great — see you there",
      inReplyTo: "<abc@mail.example>",
      references: "<abc@mail.example>",
    });
    const text = new TextDecoder().decode(base64UrlToBytes(raw));
    expect(text).toContain("To: Ana Ruiz <ana@x.example>");
    expect(text).toContain("Subject: =?UTF-8?B?");
    expect(text).toContain("In-Reply-To: <abc@mail.example>");
    const bodyB64 = text.split("\r\n\r\n")[1]!.replace(/\r\n/g, "");
    expect(new TextDecoder().decode(Uint8Array.from(atob(bodyB64), (c) => c.charCodeAt(0)))).toBe("Sounds great — see you there");
  });

  it("adds an HTML copy ending in the pixel when read status is on", () => {
    const raw = buildRawMessage({ from: "you@example.com", to: "ana@x.example", subject: "Hi", body: "1 < 2\nBye", pixelUrl: "https://tern.test/t/abc.gif" });
    const text = new TextDecoder().decode(base64UrlToBytes(raw));
    expect(text).toContain("Content-Type: multipart/alternative; boundary=");
    const parts = text.split(/\r\n--tern-[^\r]+/).slice(1, 3).map((p) => atob(p.split("\r\n\r\n")[1]!.replace(/\r\n/g, "")));
    expect(parts[0]).toBe("1 < 2\r\nBye");
    expect(parts[1]).toContain("<div>1 &lt; 2</div><div>Bye</div>");
    expect(parts[1]).toContain('<img src="https://tern.test/t/abc.gif"');
  });
});

describe("htmlToText", () => {
  it("drops tags, scripts and styles", () => {
    expect(htmlToText("<style>p{}</style><p>Hello<br>there</p><script>x()</script><ul><li>One</li></ul>")).toBe("Hello\nthere\n- One");
  });
});

describe("invitations as files", () => {
  const part = (partId: string, mimeType: string, filename = "") => ({ partId, mimeType, filename, headers: [], body: { size: 3, data: "YWJj" } });
  const files = (parts: ReturnType<typeof part>[]) => parseGmailMessage({ id: "m", threadId: "t", payload: { mimeType: "multipart/mixed", headers: [], parts } } as never).attachments;

  it("lists an invitation sent with no name, but not beside the same one as a file", () => {
    expect(files([part("0", "text/plain"), part("1", "text/calendar")]).map((f) => f.filename)).toEqual(["Invitation.ics"]);
    expect(files([part("1", "text/calendar"), part("2", "application/ics", "invite.ics")]).map((f) => f.partId)).toEqual(["2"]);
  });
});
