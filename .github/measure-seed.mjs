import { writeFileSync } from "node:fs";
const now = Date.now(), q = (s) => `'${String(s).replaceAll("'", "''")}'`;
const sql = [], names = ["Ana Ruiz", "Orbit Store", "Weekly Digest", "Leo Park", "Harbor Bank", "Trail News"];
for (let i = 0; i < 500; i++) {
  const id = `big-${String(i).padStart(3, "0")}`, name = names[i % 6], at = now - 3600e3 * 2 - i * 4900e3, hue = (i * 47) % 360;
  let rows = "";
  for (let r = 0; r < 60; r++) rows += `<tr><td style="padding:12px 24px;font-family:Helvetica,Arial,sans-serif;font-size:15px;line-height:22px;color:#333333;border-bottom:1px solid #eeeeee">${r % 12 === 1 ? `<img src="https://example.com/i/${i}/${r}.png" width="${120 + r * 2}"><br>` : ""}<a href="https://example.com/a/${i}/${r}?utm_source=mail&amp;utm_campaign=c${i}" style="color:#1155cc;text-decoration:none;font-weight:bold">Story ${r} of email ${i}</a><br><span style="color:#666666">Words about something that happened, with enough text here to fill two lines on most screens, number ${i * 60 + r}.</span></td></tr>`;
  const html = `<html><head><style>.x{color:#111}@media(max-width:600px){.w{width:100%!important}}</style></head><body style="margin:0;background-color:hsl(${hue},70%,75%)"><table width="100%" bgcolor="hsl(${hue},60%,40%)"><tr><td align="center"><table class="w" width="600" style="background:hsl(${hue},70%,75%)"><tr><td style="background-color:#${((i * 7919) % 0xffffff).toString(16).padStart(6, "0")};padding:30px;color:#ffffff;font-size:32px">Email number ${i}</td></tr>${rows}</table></td></tr></table></body></html>`;
  const labels = JSON.stringify([...(i < 40 ? ["INBOX"] : []), ...(i % 3 === 0 ? ["STARRED"] : []), ...(i % 4 === 1 ? ["News"] : [])]);
  sql.push(`INSERT INTO threads (id,subject,snippet,from_name,from_email,participants,last_message_at,message_count,label_ids,unread,starred,in_inbox) VALUES (${q(id)},${q(`Email number ${i}`)},'Words about something that happened',${q(name)},${q(`m${i % 6}@example.com`)},${q(JSON.stringify([name]))},${at},1,${q(labels)},0,${i % 3 === 0 ? 1 : 0},${i < 40 ? 1 : 0});`);
  sql.push(`INSERT INTO messages (id,thread_id,from_name,from_email,to_addrs,subject,date,snippet,body_text,body_html,attachments,label_ids) VALUES (${q(id + "-0")},${q(id)},${q(name)},${q(`m${i % 6}@example.com`)},'you@example.com',${q(`Email number ${i}`)},${at},'Words','Plain words of the email. ',${q(html)},'[]',${q(labels)});`);
}
writeFileSync(process.argv[2], sql.join("\n"));
