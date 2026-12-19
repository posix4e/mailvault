// Lists the owner gets mail from: leaving one with a tap, what it sends after that, and the ones never opened (UNS-02,
// UNS-05, UNS-07). The vault keeps a scrambled mark of each sender, never its address in the clear.
import { sealItem } from "../seal/item";
import { marker } from "../seal/marks";
import { currentEpoch, toBase64, type Stores } from "../store/ingest";
import { isAddress } from "../send/send";

/** A list that was left may go on for a few days: what it sends after that goes where the owner chose (UNS-05). */
export const GRACE = 3 * 86_400_000;
/** "Keep" on a suggestion: not asked again for this long (UNS-07). */
export const MUTE = 90 * 86_400_000;
/** What a one-tap unsubscribe sends (RFC 8058), as lean/Vault/Unsubscribe.lean's POST_BODY. */
export const POST_BODY = "List-Unsubscribe=One-Click";

/** Mail from a list: it carries a list's own headers. */
export const fromList = (headers: [string, string][]): boolean => headers.some(([k]) => ["list-unsubscribe", "list-id"].includes(k.toLowerCase()));

/** Where a left list's later mail goes (UNS-05). */
export const GOES = ["junk", "done", "expire30"] as const;
export type Goes = (typeof GOES)[number];

/** What arriving mail from a list adds to its count, and whether it comes after the owner left it, and then where it
    goes (UNS-05, UNS-07). `mark` is the list's, which is its sender's. */
export async function listed(env: Stores, sender: string, msg: string, at: number): Promise<{ left: boolean; goes: Goes; mark: string; work: D1PreparedStatement[] }> {
  const a = sender.trim().toLowerCase();
  if (!isAddress(a)) return { left: false, goes: "junk", mark: "", work: [] };
  const mark = await (await marker(env.MARK_SECRET)).sender(a);
  const gone = await env.DB.prepare("SELECT at, goes_to FROM left_lists WHERE mark = ?1").bind(mark).first<{ at: number; goes_to: string | null }>();
  const epoch = await currentEpoch(env.DB);
  return {
    left: gone !== null && at > gone.at + GRACE,
    goes: GOES.includes(gone?.goes_to as Goes) ? (gone!.goes_to as Goes) : "junk",
    mark,
    work: [
      env.DB.prepare(
        `INSERT INTO lists (mark, came, unopened, last, last_msg, epoch, sealed) VALUES (?1, 1, 1, ?2, ?3, ?4, ?5)
         ON CONFLICT (mark) DO UPDATE SET came = came + 1, unopened = unopened + 1, last = max(last, ?2), last_msg = CASE WHEN ?2 >= last THEN ?3 ELSE last_msg END`,
      ).bind(mark, at, msg, epoch.epoch, await sealItem(epoch, "sender", mark, new TextEncoder().encode(a))),
      env.DB.prepare("INSERT OR IGNORE INTO list_of (msg, mark) VALUES (?1, ?2)").bind(msg, mark),
    ],
  };
}

/** The owner opened this message: its list was read, and is not one to suggest leaving (UNS-07). */
export const opened = (db: D1Database, msg: string) => db.prepare("UPDATE lists SET unopened = 0 WHERE mark = (SELECT mark FROM list_of WHERE msg = ?1)").bind(msg);

/** An address a one-tap unsubscribe may be sent to: https, a named host, nothing hidden before an `@`. */
export function postable(url: string): boolean {
  if (url.length > 2048 || !/^https:\/\//i.test(url)) return false;
  try {
    const u = new URL(url);
    return u.protocol === "https:" && u.username === "" && u.password === "" && /[a-z]/i.test(u.hostname.split(".").at(-1) ?? "") && !u.hostname.startsWith("[");
  } catch {
    return false;
  }
}

type Result = "accepted" | "refused" | "silent";
type Leave = { ok: true; accepted?: boolean; result?: Result } | { ok: false; error: string };

/** The owner left a list: one tap is sent from here (RFC 8058), and every way is remembered (UNS-02, UNS-05). `goesTo`:
    where what it sends after goes; Junk when not said, as before there was a choice. */
export async function leave(env: Stores, body: Record<string, unknown>, now: number, post: typeof fetch = fetch): Promise<Leave> {
  const sender = typeof body.sender === "string" ? body.sender.trim().toLowerCase() : "";
  const how = body.how;
  if (!isAddress(sender) || (how !== "oneclick" && how !== "page" && how !== "mail")) return { ok: false, error: "bad-request" };
  if (body.goesTo !== undefined && !GOES.includes(body.goesTo as Goes)) return { ok: false, error: "bad-request" };
  const goes = (body.goesTo ?? "junk") as Goes;
  const url = typeof body.url === "string" ? body.url : "";
  if (how === "oneclick" && !postable(url)) return { ok: false, error: "bad-request" };
  const mark = await (await marker(env.MARK_SECRET)).sender(sender);
  let result: Result | null = null;
  if (how === "oneclick") {
    try {
      const r = await post(url, { method: "POST", headers: { "content-type": "application/x-www-form-urlencoded" }, body: POST_BODY, redirect: "manual", signal: AbortSignal.timeout(10_000) });
      result = r.status >= 200 && r.status < 300 ? "accepted" : "refused";
    } catch {
      result = "silent";
    }
  }
  await env.DB.prepare("INSERT INTO left_lists (mark, at, how, result, goes_to) VALUES (?1, ?2, ?3, ?4, ?5) ON CONFLICT (mark) DO UPDATE SET at = ?2, how = ?3, result = ?4, goes_to = ?5")
    .bind(mark, now, how, result, goes)
    .run();
  return { ok: true, ...(result ? { accepted: result === "accepted", result } : {}) };
}

export interface ListRow {
  mark: string; came: number; unopened: number; last: number; lastMsg: string; muted: boolean; left: number | null;
  /** Whether a one-tap request was taken; null when none was sent. Kept for builds that know only this (UNS-02). */
  accepted: boolean | null;
  /** What came of a one-tap request: taken, refused, or no answer; null when none was sent (UNS-09). */
  result: Result | null;
  /** Where what it sends after it was left goes; null while it was not left (UNS-05). */
  goesTo: Goes | null;
  epoch: number; sealed: string;
}

/** The most lists the page has (UNS-09). */
export const MOST_LISTS = 500;

/** Every list, the newest first, with what the owner did about it. Lists are counted from mail that arrived since the
    vault began to count them (migration 0012), and at most MOST_LISTS are given: `more` says there were others (UNS-09). */
export async function lists(db: D1Database, now: number): Promise<{ lists: ListRow[]; more: boolean; most: number; covers: "since-counted" }> {
  const { results } = await db
    .prepare(
      `SELECT l.mark, l.came, l.unopened, l.last, l.last_msg, l.muted_until, l.epoch, l.sealed, g.at AS left_at, g.result, g.goes_to
       FROM lists l LEFT JOIN left_lists g ON g.mark = l.mark ORDER BY l.last DESC LIMIT ?1`,
    )
    .bind(MOST_LISTS + 1)
    .all<{ mark: string; came: number; unopened: number; last: number; last_msg: string; muted_until: number | null; epoch: number; sealed: number[]; left_at: number | null; result: Result | null; goes_to: Goes | null }>();
  return {
    lists: results.slice(0, MOST_LISTS).map((r) => ({
      mark: r.mark, came: r.came, unopened: r.unopened, last: r.last, lastMsg: r.last_msg, muted: r.muted_until !== null && r.muted_until > now,
      left: r.left_at, accepted: r.result === null ? null : r.result === "accepted", result: r.result, goesTo: r.left_at === null ? null : (r.goes_to ?? "junk"),
      epoch: r.epoch, sealed: toBase64(new Uint8Array(r.sealed)),
    })),
    more: results.length > MOST_LISTS,
    most: MOST_LISTS,
    covers: "since-counted",
  };
}

/** "Keep" on a suggestion to leave a list: not asked again for a while (UNS-07). */
export async function keepList(db: D1Database, body: Record<string, unknown>, now: number): Promise<{ ok: true } | { ok: false; error: string }> {
  if (typeof body.mark !== "string" || !/^[0-9a-f]{16,64}$/.test(body.mark)) return { ok: false, error: "bad-request" };
  await db.prepare("UPDATE lists SET muted_until = ?2 WHERE mark = ?1").bind(body.mark, now + MUTE).run();
  return { ok: true };
}
