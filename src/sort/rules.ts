// Rules for future mail: a sender's, or a whole domain's, new mail goes straight to Done, or to Done and expiring in 30
// days, instead of the Inbox (RULE-01 to RULE-03). As with blocks, the vault keeps a scrambled mark of each sender to
// know its mail by, and the sender sealed for the owner's devices. No assistant sees whom the owner ruled (CLI-03).
import { act, GRACE, isOpId, MOST, type Actor, type Answer } from "../ops/act";
import { sealItem } from "../seal/item";
import { marker } from "../seal/marks";
import { currentEpoch, toBase64, type Stores } from "../store/ingest";
import { RULES_COUNT } from "../store/prefs";
import { isAddress } from "../send/send";
import { COLUMNS, itemOf, type Item, type Row } from "../sync/log";
import { GOES_TO, under, type GoesTo } from "./ruled";
import { nearShared } from "./senders";

export { claimsOwn, GOES_TO, queueRuled, ruleFor, ruledMarks, RULED_DAYS, type GoesTo } from "./ruled";

const domainOf = (a: string) => a.slice(a.lastIndexOf("@") + 1);

/** `sender`: an address, or `@domain` for all of it. `goesTo` null takes the rule away and leaves what it caught where it
    is (RULE-03). A shared provider, and the owner's own domains and addresses, cannot be ruled (RULE-02). */
export async function setRule(env: Stores, body: Record<string, unknown>, now: number): Promise<{ ok: true } | { ok: false; error: string }> {
  const sender = typeof body.sender === "string" ? body.sender.trim().toLowerCase() : "";
  const whole = sender.startsWith("@");
  const goes = body.goesTo;
  if (!isAddress(whole ? `a${sender}` : sender) || (goes !== null && !GOES_TO.includes(goes as GoesTo))) return { ok: false, error: "bad-request" };
  const mark = await (await marker(env.MARK_SECRET)).sender(sender);
  if (goes === null) {
    await env.DB.batch([env.DB.prepare("DELETE FROM rules WHERE mark = ?1").bind(mark), env.DB.prepare("DELETE FROM ruled WHERE mark = ?1").bind(mark), counted(env.DB)]);
    return { ok: true };
  }
  const domain = domainOf(sender);
  if (whole && nearShared(domain)) return { ok: false, error: "shared" };
  const { results } = await env.DB.prepare("SELECT name, kind FROM owned").all<{ name: string; kind: string }>();
  const own = results.filter((r) => r.kind === "domain").map((r) => r.name.toLowerCase());
  if (under(domain, own) || results.some((r) => r.name.toLowerCase() === sender)) return { ok: false, error: "own" };
  const epoch = await currentEpoch(env.DB);
  await env.DB.batch([
    env.DB.prepare("INSERT INTO rules (mark, goes_to, whole, epoch, sealed, made_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6) ON CONFLICT (mark) DO UPDATE SET goes_to = ?2")
      .bind(mark, goes, whole ? 1 : 0, epoch.epoch, await sealItem(epoch, "sender", mark, new TextEncoder().encode(sender)), now),
    counted(env.DB),
  ]);
  return { ok: true };
}

/** How many rules there are, where arriving mail looks (RULES_COUNT), in the batch that changed them. */
const counted = (db: D1Database) =>
  db.prepare(`INSERT INTO prefs (name, value) SELECT '${RULES_COUNT}', count(*) FROM rules WHERE true ON CONFLICT (name) DO UPDATE SET value = excluded.value`);

export interface Rule {
  mark: string;
  goesTo: GoesTo;
  whole: boolean;
  epoch: number;
  /** The sender, or `@domain`, sealed as a "sender" item. */
  sealed: string;
  made: number;
  /** How many messages it caught that are still here. */
  caught: number;
}

export const RULES_PAGE = 500;

const place = (after: string | null) => (after === null ? null : /^(\d{1,15})\.([0-9a-f]{32})$/.exec(after));

/** A page of rules, newest first. `after` is where the last page ended, as its `next` said; none is the beginning.
    `counted` false leaves out how many each caught, for a device that only needs to know the rules, as every sync does
    (RULE-04): counting reads every message each rule caught. Null: `after` is not one. */
export async function rules(db: D1Database, after: string | null = null, limit = RULES_PAGE, counted = true): Promise<{ rules: (Omit<Rule, "caught"> & { caught?: number })[]; next: string | null } | null> {
  const p = place(after);
  if (after !== null && !p) return null;
  const n = Math.min(RULES_PAGE, Math.max(1, Math.floor(limit) || RULES_PAGE));
  const { results } = await db
    .prepare(
      `SELECT mark, goes_to, whole, epoch, sealed, made_at AS made, ${counted ? "(SELECT count(*) FROM ruled k WHERE k.mark = r.mark)" : "NULL"} AS caught FROM rules r
       ${p ? "WHERE (made_at, mark) < (?2, ?3)" : ""} ORDER BY made_at DESC, mark DESC LIMIT ?1`,
    )
    .bind(n + 1, ...(p ? [Number(p[1]), p[2]!] : []))
    .all<{ mark: string; goes_to: GoesTo; whole: number; epoch: number; sealed: number[]; made: number; caught: number | null }>();
  const page = results.slice(0, n);
  const last = page.at(-1);
  return {
    rules: page.map((r) => ({ mark: r.mark, goesTo: r.goes_to, whole: r.whole === 1, epoch: r.epoch, sealed: toBase64(new Uint8Array(r.sealed)), made: r.made, ...(r.caught === null ? {} : { caught: r.caught }) })),
    next: last && results.length > n ? `${last.made}.${last.mark}` : null,
  };
}

export const RULED_PAGE = 200;

/** What a rule caught, newest first, in pages, also what has expired and may still come back. Null: `after` is not one.
    A left list's later mail that went to Done or Expiring is under the list's mark (UNS-05). */
export async function ruledBy(db: D1Database, mark: string, after: string | null = null, limit = RULED_PAGE): Promise<{ items: Item[]; next: string | null } | null> {
  const p = place(after);
  if (after !== null && !p) return null;
  const n = Math.min(RULED_PAGE, Math.max(1, Math.floor(limit) || RULED_PAGE));
  const { results } = await db
    .prepare(
      `SELECT ${COLUMNS}, k.at AS place FROM ruled k CROSS JOIN messages m ON m.id = k.msg CROSS JOIN changes c ON c.kind = 'msg' AND c.id = m.id
       WHERE k.mark = ?1 AND m.state IN ('live', 'expired')${p ? " AND (k.at, k.msg) < (?3, ?4)" : ""}
       ORDER BY k.at DESC, k.msg DESC LIMIT ?2`,
    )
    .bind(mark, n + 1, ...(p ? [Number(p[1]), p[2]!] : []))
    .all<Row & { place: number }>();
  // one more than a page, so that the last page says it is the last
  const page = results.slice(0, n);
  const last = page.at(-1);
  return { items: page.map(itemOf), next: last && results.length > n ? `${last.place}.${last.id}` : null };
}

/** What a rule caught that is not in the Inbox as other mail is: done, expiring sooner than usual, or expired and still
    able to come back; below `below` when given, where the last operation reached. ?1 the mark, ?2 the time, ?3 how many. */
const AWAY = (below: boolean) => `SELECT k.msg FROM ruled k CROSS JOIN messages m ON m.id = k.msg
  WHERE k.mark = ?1${below ? " AND (k.at, k.msg) < (?4, ?5)" : ""} AND ((m.state = 'live' AND (m.done_at IS NOT NULL OR (m.kept = 0 AND m.expires_at < m.usual_expiry)))
    OR (m.state = 'expired' AND m.left_at > ?2 - ${GRACE}))
  ORDER BY k.at DESC, k.msg DESC LIMIT ?3`;

type Place = [number, string];

const away = async (db: D1Database, mark: string, now: number, n: number, below: Place | null) =>
  (await db.prepare(AWAY(below !== null)).bind(mark, now, n, ...(below ?? [])).all<{ msg: string }>()).results.map((r) => r.msg);

/**
 * "Return them": what a rule caught goes back to the Inbox, the newest 500 at a time, as one operation each, so that
 * every device sees it in the log and Undo takes it back (RULE-03). `op` is the device's, as for /api/ops; asked again it
 * is answered the same. `after`: where the last operation reached, as its `next` said, so that each looks only below
 * what was returned before it. `more`: there is more to return, for another operation, from `next`.
 */
export async function returnRuled(db: D1Database, actor: Actor, body: Record<string, unknown>, now: number): Promise<(Answer & { more?: boolean; next?: string | null }) | { ok: false; error: "bad-request" }> {
  const mark = typeof body.mark === "string" && /^[0-9a-f]{32}$/.test(body.mark) ? body.mark : null;
  const p = body.after === undefined || body.after === null ? null : place(typeof body.after === "string" ? body.after : "");
  if (!mark || typeof body.op !== "string" || !isOpId(body.op) || (body.after !== undefined && body.after !== null && !p)) return { ok: false, error: "bad-request" };
  const from: Place | null = p ? [Number(p[1]), p[2]!] : null;
  const ids = await away(db, mark, now, MOST, from);
  if (ids.length === 0 && !(await db.prepare("SELECT 1 AS yes FROM ops WHERE id = ?1").bind(body.op).first())) return { ok: true, changed: [], skipped: [], more: false, next: null };
  const done = await act(db, actor, body.op, { act: "return", mark, ids }, now);
  if (!done.ok) return done;
  // where this operation reached: the oldest it took, from its answer, so that asked again it says the same
  const reached = [...done.changed, ...done.skipped.map((s) => s.id)];
  const low = reached.length
    ? await db.prepare("SELECT at, msg FROM ruled WHERE mark = ?1 AND msg IN (SELECT value FROM json_each(?2)) ORDER BY at, msg LIMIT 1").bind(mark, JSON.stringify(reached)).first<{ at: number; msg: string }>()
    : null;
  const next: Place | null = low ? [low.at, low.msg] : from;
  const more = (await away(db, mark, now, 1, next)).length > 0;
  return { ...done, more, next: more && next ? `${next[0]}.${next[1]}` : null };
}
