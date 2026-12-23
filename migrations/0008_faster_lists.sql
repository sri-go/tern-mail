-- Lists by date read only the rows they show, instead of every thread each time.
CREATE INDEX threads_recent ON threads (last_message_at DESC);
CREATE INDEX threads_starred ON threads (last_message_at DESC) WHERE starred = 1;
-- What the sorter hasn't looked at yet, which is usually nothing.
CREATE INDEX threads_unsorted ON threads (last_message_at DESC) WHERE sorted_at IS NULL;
