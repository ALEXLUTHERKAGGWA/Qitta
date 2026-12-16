import type { Application } from './domain.ts';
/** Retain pages already read and any Realtime messages newer than an HTTP snapshot. */
export function mergeApplication(
  previous: Application | undefined,
  next: Application,
  viewer?: string,
): Application {
  if (!previous) return next;
  const messages = new Map(previous.messages.map((m) => [m.id, m]));
  for (const message of next.messages) messages.set(message.id, message);
  const ordered = [...messages.values()].sort(
    (a, b) => a.created_at.localeCompare(b.created_at) || a.id.localeCompare(b.id),
  );
  const prior = previous.messages[0],
    fresh = next.messages[0];
  const retainsOlder =
    prior &&
    fresh &&
    (prior.created_at < fresh.created_at ||
      (prior.created_at === fresh.created_at && prior.id < fresh.id));
  const newer = viewer
    ? previous.messages.filter(
        (m) =>
          (m.message_no || 0) > (next.last_message_no || 0) &&
          m.sender_id !== viewer &&
          (m.message_no || 0) > (next.last_read_no || 0),
      ).length
    : 0;
  return {
    ...next,
    unread_count: (next.unread_count || 0) + newer,
    last_message_no: Math.max(previous.last_message_no || 0, next.last_message_no || 0),
    messages: ordered,
    has_older_messages: retainsOlder ? previous.has_older_messages : next.has_older_messages,
  };
}
