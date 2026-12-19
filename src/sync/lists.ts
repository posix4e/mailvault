// The lists a person sees, from the vault's side: a page of one at a time, however far back, and how many there are in
// each. A device holds recent mail and asks here for the rest (LST-03, LST-04). Every page comes from its list's own
// index and stops at its limit.
import { DAY } from "../store/ingest";
import { COLUMNS, itemOf, type Item, type Row } from "./log";

const WEEK = 7 * DAY;

interface List {
  index: string;
  /** The index's own condition, word for word, or SQLite does not use it. */
  where: string;
  /** What the list is in the order of. */
  by: "arrived_at" | "snooze_until" | "expires_at" | "left_at";
  order: "ASC" | "DESC";
  /** What else is asked of each, by the clock (?1). */
  and?: string;
}

export const LISTS: Record<string, List> = {
  inbox: {
    index: "messages_inbox", where: "m.state = 'live' AND (m.folder = 'in' OR m.returned = 1) AND m.boxed = 0 AND m.done_at IS NULL AND m.junk IS NULL",
    by: "arrived_at", order: "DESC", and: "(m.snooze_until IS NULL OR m.snooze_until <= ?1)",
  },
  toread: { index: "messages_toread", where: "m.state = 'live' AND m.toread_at IS NOT NULL", by: "arrived_at", order: "DESC" },
  done: { index: "messages_done", where: "m.state = 'live' AND m.done_at IS NOT NULL", by: "arrived_at", order: "DESC" },
  sent: { index: "messages_sent", where: "m.state = 'live' AND m.folder = 'sent'", by: "arrived_at", order: "DESC" },
  junk: { index: "messages_junk", where: "m.state = 'live' AND m.junk IS NOT NULL", by: "arrived_at", order: "DESC" },
  all: { index: "messages_newest", where: "m.state = 'live'", by: "arrived_at", order: "DESC" },
  snoozed: { index: "messages_snoozed", where: "m.state = 'live' AND m.snooze_until IS NOT NULL", by: "snooze_until", order: "ASC", and: "m.snooze_until > ?1" },
  expiring: { index: "messages_due", where: "m.state = 'live' AND m.expires_at IS NOT NULL", by: "expires_at", order: "ASC", and: `m.expires_at <= ?1 + ${WEEK}` },
  expired: { index: "messages_left", where: "m.state = 'expired'", by: "left_at", order: "DESC" },
};

export const MOST = 200;

/** A page of a list. `after` is where the last page ended, as that page said; none is the beginning. */
export async function page(db: D1Database, name: string, after: string | null, limit: number, now: number): Promise<{ items: Item[]; next: string | null } | null> {
  const l = Object.hasOwn(LISTS, name) ? LISTS[name]! : null;
  const place = after === null ? null : /^(\d{1,15})\.([0-9a-f]{32})$/.exec(after);
  if (!l || (after !== null && !place)) return null;
  const n = Math.min(MOST, Math.max(1, Math.floor(limit) || MOST));
  const beyond = l.order === "DESC" ? "<" : ">";
  const { results } = await db
    .prepare(
      `SELECT ${COLUMNS}, m.${l.by} AS place FROM messages m INDEXED BY ${l.index} CROSS JOIN changes c ON c.kind = 'msg' AND c.id = m.id
       WHERE ${l.where} AND ?1 > 0${l.and ? ` AND ${l.and}` : ""}${place ? ` AND (m.${l.by}, m.id) ${beyond} (?3, ?4)` : ""}
       ORDER BY m.${l.by} ${l.order}, m.id ${l.order} LIMIT ?2`,
    )
    .bind(now, n, ...(place ? [Number(place[1]), place[2]!] : []))
    .all<Row & { place: number }>();
  const last = results.at(-1);
  return { items: results.map(itemOf), next: last && results.length === n ? `${last.place}.${last.id}` : null };
}

export interface Counts {
  inbox: number;
  toread: number;
  done: number;
  sent: number;
  junk: number;
  all: number;
  snoozed: number;
  expiring: number;
  expired: number;
}

/** How many messages each list has, all the vault's. */
export async function counts(db: D1Database, now: number): Promise<Counts> {
  const [t, waiting, due, left] = await db.batch<Record<string, number>>([
    db.prepare("SELECT every, inbox, toread, done, sent, junk FROM tallies WHERE one = 1"),
    db
      .prepare(
        `SELECT count(*) AS n, coalesce(sum((folder = 'in' OR returned = 1) AND boxed = 0 AND done_at IS NULL AND junk IS NULL), 0) AS inbox
         FROM messages INDEXED BY messages_snoozed WHERE state = 'live' AND snooze_until IS NOT NULL AND snooze_until > ?1`,
      )
      .bind(now),
    db.prepare("SELECT count(*) AS n FROM messages WHERE state = 'live' AND expires_at IS NOT NULL AND expires_at <= ?1").bind(now + WEEK),
    db.prepare("SELECT count(*) AS n FROM messages INDEXED BY messages_left WHERE state = 'expired' AND left_at > ?1").bind(now - WEEK),
  ]);
  const a = t!.results[0]!;
  const w = waiting!.results[0]!;
  return {
    inbox: a.inbox! - w.inbox!, toread: a.toread!, done: a.done!, sent: a.sent!, junk: a.junk!, all: a.every!,
    snoozed: w.n!, expiring: due!.results[0]!.n!, expired: left!.results[0]!.n!,
  };
}
