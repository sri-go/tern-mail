-- Bcc: on drafts, and on your own sent mail, where Gmail keeps it for you alone.
ALTER TABLE drafts ADD COLUMN bcc_addrs TEXT NOT NULL DEFAULT '';
ALTER TABLE messages ADD COLUMN bcc_addrs TEXT NOT NULL DEFAULT '';
-- Rich text: which stretches of the body are bold, links and so on, as JSON. The body stays plain text.
ALTER TABLE drafts ADD COLUMN marks TEXT NOT NULL DEFAULT '[]';
-- Whether the person's signature goes below this one when it is sent.
ALTER TABLE drafts ADD COLUMN signature INTEGER NOT NULL DEFAULT 1;
