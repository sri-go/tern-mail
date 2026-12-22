// After an app did `-startTab offline` with the server off and came back: did all of it arrive, once?
const get = async (path) => {
  const res = await fetch(`http://localhost:8787${path}`, { headers: { authorization: `Bearer ${process.argv[2]}`, "x-tern": "1" } });
  if (!res.ok) throw new Error(`${path}: ${res.status} ${await res.text()}`);
  return res.json();
};

/** The answer may still be held for Undo Send, so it's asked for again for a while. */
let sent = [];
for (let i = 0; i < 25; i++) {
  sent = (await get("/api/threads/demo-landlord")).messages.filter((m) => m.bodyText.includes("Written without a connection."));
  if (sent.length) break;
  await new Promise((done) => setTimeout(done, 1000));
}

const starred = (await get("/api/threads/demo-invoice")).starred;
const archived = !(await get("/api/threads/demo-recruiter")).inInbox;
const left = (await get("/api/drafts")).filter((d) => d.body.includes("Written without a connection."));
console.log({ starred, archived, sent: sent.length, to: sent[0]?.to, draftsLeft: left.length });
if (!starred || !archived || sent.length !== 1 || left.length) {
  console.error("Something done offline didn't arrive, or arrived twice.");
  process.exit(1);
}
console.log("Everything done offline arrived once.");
