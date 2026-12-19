// How a device follows the vault: the newest messages once, then the numbered log. It never reads the whole archive,
// and neither does the vault to answer it.

import { toBase64 } from "../store/ingest";

export interface Item {
  seq: number;
  id: string;
  state: "live" | "expired" | "gone";
  folder?: "in" | "sent";
  arrived?: number;
  size?: number;
  addresses?: string[];
  epoch?: number;
  envelope?: string;
  /** When it expired, if it has. */
  left?: number | null;
  expires?: number | null;
  done?: number | null;
  snooze?: number | null;
  toread?: number | null;
  junk?: string | null;
  kept?: boolean;
  /** Fetched from Gmail. */
  gmail?: true;
  /** Sent by the owner, and come back to them. */
  returned?: true;
  boxed?: true;
  /** The owner said that it is no junk: it is not labelled again. */
  cleared?: true;
  verdict?: { level: string; how: string; sure: boolean; epoch: number; why: string };
}

export interface Page {
  items: Item[];
  /** Where to go on from. */
  next: number;
  more: boolean;
  /** A draft changed too: they are few, and asked for together (src/send/drafts.ts). */
  drafts?: true;
}

export interface Row {
  seq: number;
  id: string;
  state: string;
  folder: "in" | "sent";
  arrived_at: number;
  size: number;
  addresses: string;
  epoch: number;
  envelope: number[] | null;
  left_at: number | null;
  expires_at: number | null;
  done_at: number | null;
  snooze_until: number | null;
  toread_at: number | null;
  junk: string | null;
  kept: number;
  via: string | null;
  returned: number;
  boxed: number;
  cleared: number;
  verdict: string | null;
  verdict_how: string | null;
  verdict_sure: number;
  verdict_epoch: number | null;
  verdict_why: number[] | null;
}

export const COLUMNS = `c.seq, m.id, m.state, m.folder, m.arrived_at, m.size, m.addresses, m.epoch, m.envelope, m.left_at, m.expires_at,
  m.done_at, m.snooze_until, m.toread_at, m.junk, m.kept, m.via, m.returned, m.boxed, m.cleared,
  m.verdict, m.verdict_how, m.verdict_sure, m.verdict_epoch, m.verdict_why`;

export function itemOf(r: Row): Item {
  // What is being erased is gone to everyone who asks.
  if (r.state === "gone" || r.state === "erasing") return { seq: r.seq, id: r.id, state: "gone" };
  return {
    seq: r.seq,
    id: r.id,
    state: r.state as "live" | "expired",
    folder: r.folder,
    arrived: r.arrived_at,
    size: r.size,
    addresses: JSON.parse(r.addresses) as string[],
    epoch: r.epoch,
    envelope: toBase64(new Uint8Array(r.envelope ?? [])),
    left: r.left_at,
    expires: r.expires_at,
    done: r.done_at,
    snooze: r.snooze_until,
    toread: r.toread_at,
    junk: r.junk,
    kept: r.kept === 1,
    ...(r.via === "gmail" ? { gmail: true as const } : {}),
    ...(r.returned ? { returned: true as const } : {}),
    ...(r.boxed ? { boxed: true as const } : {}),
    ...(r.cleared ? { cleared: true as const } : {}),
    // what a device's judge made of it, the same on every device (JUNK-01)
    ...(r.verdict ? { verdict: { level: r.verdict, how: r.verdict_how ?? "rules", sure: r.verdict_sure === 1, epoch: r.verdict_epoch ?? 0, why: toBase64(new Uint8Array(r.verdict_why ?? [])) } } : {}),
  };
}

/** What can change about a message, without its envelope, addresses or verdict: what a search, an action on all it
    found and all mail by sender read of each (BULK-12). */
export type Marks = Pick<Item, "seq" | "id" | "state" | "folder" | "arrived" | "left" | "expires" | "done" | "snooze" | "toread" | "junk" | "kept" | "returned" | "boxed">;

export function marksOf(i: Item): Marks {
  const { seq, id, state, folder, arrived, left, expires, done, snooze, toread, junk, kept, returned, boxed } = i;
  return { seq, id, state, folder, arrived, left, expires, done, snooze, toread, junk, kept, ...(returned ? { returned } : {}), ...(boxed ? { boxed } : {}) };
}

/** These messages as they are now; one that is not here any more is left out, and one in Recently expired unless
    `expired` (BULK-01). For what a search found. With `marks`, only what can change about each (BULK-12). */
export async function these(db: D1Database, ids: string[], expired = false, marks = false): Promise<(Item | Marks)[]> {
  const { results } = await db
    .prepare(
      `SELECT ${COLUMNS} FROM json_each(?1) j CROSS JOIN messages m ON m.id = j.value CROSS JOIN changes c ON c.kind = 'msg' AND c.id = m.id
       WHERE m.state ${expired ? "IN ('live', 'expired')" : "= 'live'"}`,
    )
    .bind(JSON.stringify(ids))
    .all<Row>();
  return marks ? results.map((r) => marksOf(itemOf(r))) : results.map(itemOf);
}

export const PAGE = 500;
const bounded = (n: number): number => Math.min(PAGE, Math.max(1, Math.floor(n) || PAGE));

/** What changed after `seq`, oldest change first. */
export async function since(db: D1Database, seq: number, limit = PAGE): Promise<Page> {
  const n = bounded(limit);
  // The + keeps SQLite from looking entries up by their kind, which is the same for nearly all of them.
  const { results } = await db
    .prepare(
      `SELECT ${COLUMNS} FROM changes c CROSS JOIN messages m ON m.id = c.id
       WHERE c.seq > ?1 AND +c.kind = 'msg' ORDER BY c.seq LIMIT ?2`,
    )
    .bind(seq, n)
    .all<Row>();
  const more = results.length === n;
  const last = results.at(-1)?.seq ?? seq;
  // Only as far as this page went, so that nothing is said to be read that was not.
  const d = await db.prepare("SELECT max(seq) AS seq FROM changes INDEXED BY changes_drafts WHERE kind = 'draft' AND seq > ?1 AND seq <= ?2").bind(seq, more ? last : Number.MAX_SAFE_INTEGER).first<{ seq: number | null }>();
  return { items: results.map(itemOf), next: Math.max(last, d?.seq ?? 0), more, ...(d?.seq ? { drafts: true as const } : {}) };
}

/** The newest messages, for a device that has none, and the place in the log to follow from. One batch, so that
    nothing can change between the two. */
export async function newest(db: D1Database, limit = PAGE): Promise<Page> {
  const [head, rows] = (await db.batch([
    db.prepare("SELECT coalesce(max(seq), 0) AS seq FROM changes"),
    db
      .prepare(
        // Both the index and the order of the tables are said: left to choose, SQLite goes through the whole log and
        // sorts it (1.2 million rows read for 500, at 400,000 messages).
        `SELECT ${COLUMNS} FROM messages m INDEXED BY messages_newest CROSS JOIN changes c ON c.kind = 'msg' AND c.id = m.id
         WHERE m.state = 'live' ORDER BY m.arrived_at DESC, m.id DESC LIMIT ?1`,
      )
      .bind(bounded(limit)),
  ])) as [D1Result<{ seq: number }>, D1Result<Row>];
  return { items: rows.results.map(itemOf), next: head.results[0]!.seq, more: false };
}
