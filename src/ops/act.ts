// Dealing with mail. One operation has an id the device made; asked twice it is done once and answered the same
// (ACT-04). It writes down what each mark was before and after, and Undo puts back exactly that and nothing that
// was done since (ACT-02).
import { queueArchive, queueJunk } from "../gmail/mirror";
import { DAY } from "../store/ingest";
import { days } from "../store/prefs";

/** What a bulk Done, Expire or Junk leaves alone, checked when it runs, so a Keep made since the device looked still holds
    (BULK-03). */
export const SPARES = ["kept", "toread", "snoozed", "boxed"] as const;
export type Spare = (typeof SPARES)[number];

export type Act =
  | { act: "undone" | "unsnooze" | "toread" | "untoread" | "unkeep" | "restore"; ids: string[] }
  /** `spare`: what is left alone. Left out, all are taken, as before. */
  | { act: "done" | "expire"; ids: string[]; spare?: Spare[] }
  | { act: "snooze"; ids: string[]; until: number }
  /** To Junk, as what the owner says it is; and "Not junk", which also keeps it from being labelled again (JUNK-04). */
  | { act: "junk"; ids: string[]; as: "spam" | "phishing" | "judged"; phishing?: string[]; spare?: Spare[] }
  | { act: "notjunk"; ids: string[] }
  /** `until` null: for ever. `made`: when the person did it, if the device was offline then. */
  | { act: "keep"; ids: string[]; until: number | null; made?: number }
  /** "Done all": the Inbox as it was when the device last heard of it (`asOf`, its place in the log), and how many the
      person was told there are. If there are not exactly that many, nothing is done. */
  /** With `box`: what is in that box, and nothing else (ACT-07). */
  | { act: "sweep"; asOf: number; count: number; box?: string }
  | { act: "undo"; of: string }
  /** What a rule caught, back to the Inbox: not done, expiring when it usually would, and back if it expired (RULE-03).
      Only the vault makes it, from what the rule `mark` caught (src/sort/rules.ts); a device cannot ask for it here. */
  | { act: "return"; ids: string[]; mark: string };

export interface Actor {
  id: string;
  /** An assistant takes back only what it did itself. */
  assistant: boolean;
}

export type Why = "unknown" | "expired" | "too-late" | "cannot-snooze" | "not-yours" | "nothing-to-do" | "spared";
export type Answer = { ok: true; changed: string[]; skipped: { id: string; why: Why }[] } | { ok: false; error: "bad-request" | "not-allowed" | "op-reused" | "unknown-op" | "not-yours" | "count-changed" };

export const MOST = 500;
const SNOOZE_YEARS = 5;
/** How long what has expired can still come back (LIFE-03, LIFE-04). */
export const GRACE = 7 * DAY;

const isId = (s: unknown): s is string => typeof s === "string" && /^[0-9a-f]{32}$/.test(s);
const isTime = (n: unknown): n is number => typeof n === "number" && Number.isSafeInteger(n) && n > 0;

/** What is to be left alone, in one order, so the same request is the same op whatever order it named them in. Null: not that. */
function readSpare(spare: unknown): { spare?: Spare[] } | null {
  if (spare === undefined) return {};
  if (!Array.isArray(spare) || !spare.every((s) => SPARES.includes(s as Spare))) return null;
  return { spare: SPARES.filter((s) => (spare as unknown[]).includes(s)) };
}

/** Checks a request that came from outside. Null: not one. */
export function readAct(value: unknown, now: number): Act | null {
  if (value === null || typeof value !== "object") return null;
  const v = value as Record<string, unknown>;
  if (v.act === "undo") return typeof v.of === "string" && isOpId(v.of) ? { act: "undo", of: v.of } : null;
  if (v.act === "sweep") {
    return Number.isSafeInteger(v.asOf) && (v.asOf as number) >= 0 && isTime(v.count) && (v.box === undefined || (typeof v.box === "string" && v.box.length <= 254))
      ? { act: "sweep", asOf: v.asOf as number, count: v.count, ...(v.box === undefined ? {} : { box: v.box.toLowerCase() }) }
      : null;
  }
  if (!Array.isArray(v.ids) || v.ids.length === 0 || v.ids.length > MOST || !v.ids.every(isId)) return null;
  const ids = [...new Set(v.ids as string[])];
  switch (v.act) {
    case "done":
    case "expire": {
      const spare = readSpare(v.spare);
      return spare === null ? null : { act: v.act, ids, ...spare };
    }
    case "undone":
    case "unsnooze":
    case "toread":
    case "untoread":
    case "unkeep":
    case "restore":
    case "notjunk":
      return { act: v.act, ids };
    case "junk": {
      // "judged": a device's judge moved confident spam, which "Not junk" had not kept out (JUNK-01)
      if (v.as !== "spam" && v.as !== "phishing" && v.as !== "judged") return null;
      // "Move 3 to Junk" is one act, so that one Undo takes it back, and some of the three may be phishing (JUNK-05)
      if (v.phishing !== undefined && !(Array.isArray(v.phishing) && v.phishing.every((i) => ids.includes(i as string)))) return null;
      const spare = readSpare(v.spare);
      return spare === null ? null : { act: "junk", ids, as: v.as, ...(v.phishing === undefined ? {} : { phishing: v.phishing as string[] }), ...spare };
    }
    case "snooze":
      return isTime(v.until) && v.until <= now + SNOOZE_YEARS * 366 * DAY ? { act: "snooze", ids, until: v.until } : null;
    case "keep": {
      if (v.until !== null && !isTime(v.until)) return null;
      if (v.made !== undefined && !isTime(v.made)) return null;
      const keep: Act = { act: "keep", ids, until: v.until as number | null };
      // A clock that runs ahead cannot have made it later than now.
      if (v.made !== undefined) keep.made = Math.min(v.made as number, now);
      return keep;
    }
    default:
      return null;
  }
}

export const isOpId = (s: string): boolean => /^[A-Za-z0-9_-]{16,64}$/.test(s);

interface Change {
  /** Which of the messages asked for it applies to. */
  where: string;
  set: string;
  bind: (string | number | null)[];
}

/** What each spared kind is, as a condition on the message; ?2 is the time. Each is true or false, never null. */
const SPARED: Record<Spare, string> = {
  kept: "kept = 1",
  toread: "toread_at IS NOT NULL",
  snoozed: "(snooze_until IS NOT NULL AND snooze_until > ?2)",
  boxed: "boxed = 1",
};
const spared = (spare: Spare[] | undefined) => (spare?.length ? spare.map((s) => SPARED[s]).join(" OR ") : null);
const sparing = (spare: Spare[] | undefined) => (spare?.length ? ` AND NOT (${spared(spare)})` : "");

// ?1 is the operation, ?2 the time. Each condition also says that there is something to change, so that a mark that is
// already as asked puts nothing in the log.
type OnIds = Extract<Act, { ids: string[] }>;

function change(a: OnIds, actor: Actor, now: number, usual: number): Change {
  const live = "state = 'live'";
  switch (a.act) {
    case "done":
      return { where: `${live} AND done_at IS NULL${sparing(a.spare)}`, set: "done_at = ?2, toread_at = NULL, snooze_until = NULL", bind: [] };
    case "undone":
      return { where: `${live} AND done_at IS NOT NULL`, set: "done_at = NULL", bind: [] };
    case "snooze":
      return { where: `${live} AND (folder = 'in' OR returned = 1) AND junk IS NULL`, set: "snooze_until = ?3, done_at = NULL", bind: [a.until] };
    case "unsnooze":
      return { where: `${live} AND snooze_until IS NOT NULL`, set: "snooze_until = NULL", bind: [] };
    case "junk":
      return { where: `${live} AND (folder = 'in' OR returned = 1) AND junk IS NULL${a.as === "judged" ? " AND cleared = 0 AND done_at IS NULL" : ""}${sparing(a.spare)}`, set: "junk = CASE WHEN id IN (SELECT value FROM json_each(?4)) THEN 'phishing' ELSE ?3 END, cleared = 0", bind: [a.as, JSON.stringify(a.phishing ?? [])] };
    case "notjunk":
      return { where: `${live} AND (junk IS NOT NULL OR cleared = 0) AND folder = 'in'`, set: "junk = NULL, cleared = 1", bind: [] };
    case "toread":
      return { where: `${live} AND toread_at IS NULL`, set: "toread_at = ?2", bind: [] };
    case "untoread":
      return { where: `${live} AND toread_at IS NOT NULL`, set: "toread_at = NULL", bind: [] };
    case "keep": {
      // Never sooner than it would have gone; and one made in time brings the message back (LIFE-03).
      const made = a.made ?? now;
      return {
        where: `(${live} OR (state = 'expired' AND left_at > ?2 - ${GRACE} AND expires_at >= ?4))`,
        set: `state = 'live', left_at = NULL, kept = 1, kept_by = ?5,
              expires_at = CASE WHEN ?3 IS NULL OR expires_at IS NULL THEN NULL ELSE max(expires_at, ?3) END`,
        bind: [a.until, made, actor.id],
      };
    }
    case "unkeep":
      // At least seven days are left (LIFE-09).
      return {
        where: `${live} AND kept = 1${actor.assistant ? " AND kept_by = ?3" : ""}`,
        set: `kept = 0, kept_by = NULL, expires_at = max(usual_expiry, ?2 + ${GRACE})`,
        bind: actor.assistant ? [actor.id] : [],
      };
    case "expire":
      return { where: `${live}${sparing(a.spare)}`, set: "state = 'expired', left_at = ?2", bind: [] };
    case "return":
      // Expiring no sooner than it usually would, and never within the next seven days (LIFE-09).
      return {
        where: `(${live} OR (state = 'expired' AND left_at > ?2 - ${GRACE})) AND (done_at IS NOT NULL OR state = 'expired' OR (kept = 0 AND expires_at < usual_expiry))`,
        set: `state = 'live', left_at = NULL, done_at = NULL,
              expires_at = CASE WHEN kept = 0 AND expires_at IS NOT NULL THEN max(expires_at, coalesce(usual_expiry, expires_at), ?2 + ${GRACE}) ELSE expires_at END`,
        bind: [],
      };
    case "restore":
      // To the list it left, with its earlier expiry, or the usual number of days from now if that is later (LIFE-09).
      return {
        where: `state = 'expired' AND left_at > ?2 - ${GRACE}`,
        set: "state = 'live', left_at = NULL, expires_at = CASE WHEN expires_at IS NULL THEN NULL ELSE max(expires_at, ?3) END",
        bind: [usual],
      };
  }
}

const MARKS = [
  ["done_at", "done"],
  ["snooze_until", "snooze"],
  ["toread_at", "toread"],
  ["kept", "kept"],
  ["kept_by", "kept_by"],
  ["expires_at", "expires"],
  ["junk", "junk"],
  ["cleared", "cleared"],
] as const;

const afterwards = (db: D1Database, op: string, assistant: boolean) => [
  db
    .prepare(
      `UPDATE op_items SET (a_state, ${MARKS.map(([, i]) => `a_${i}`).join(", ")}) =
         (SELECT state, ${MARKS.map(([m]) => m).join(", ")} FROM messages WHERE id = op_items.msg) WHERE op = ?1`,
    )
    .bind(op),
  db.prepare("INSERT OR REPLACE INTO changes (kind, id) SELECT 'msg', msg FROM op_items WHERE op = ?1").bind(op),
  // And what Gmail is to be told of it, in the same batch, so that it is never lost (GML-08). What an assistant does is
  // the vault's alone (CLI-05).
  ...(assistant ? [] : [queueArchive(db, op)]),
];

/** What the owner reports, or takes back, is so in Gmail too (JUNK-04). An assistant's report is the vault's alone (CLI-05). */
const reported = (db: D1Database, op: string, now: number) => [1, 0].map((spam) => queueJunk(db, `SELECT msg FROM op_items WHERE op = ?1 AND b_junk IS NOT a_junk AND a_junk IS ${spam ? "NOT NULL" : "NULL"}`, op, spam === 1, now));

/** "Not junk" on mail that is in Junk because its list was left joins the list again: what it sends after is not
    Junk (UNS-05). */
const rejoined = (db: D1Database, op: string) =>
  db.prepare("DELETE FROM left_lists WHERE mark IN (SELECT l.mark FROM op_items i JOIN list_of l ON l.msg = i.msg WHERE i.op = ?1 AND i.b_junk = 'left')").bind(op);

async function digest(a: object): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(JSON.stringify(a)));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/** What "Done all" is about to take: the Inbox less what is marked to read, snoozed, or changed since `asOf` (ACT-06). */
const SWEPT = `m.state = 'live' AND (m.folder = 'in' OR m.returned = 1) AND m.boxed = 0 AND m.done_at IS NULL AND m.junk IS NULL AND m.toread_at IS NULL
  AND (m.snooze_until IS NULL OR m.snooze_until <= ?2)
  AND EXISTS (SELECT 1 FROM changes c WHERE c.kind = 'msg' AND c.id = m.id AND c.seq <= ?3)`;

/** What a box's list has (src/sort/boxes.ts). */
const IN_BOX = `m.state = 'live' AND m.boxed = 1 AND m.done_at IS NULL AND m.junk IS NULL AND (m.snooze_until IS NULL OR m.snooze_until <= ?1)`;

/** How many that is, and how many stay for being to read. Told to the person before anything is changed. */
export async function sweepCount(db: D1Database, asOf: number, now: number, box?: string): Promise<{ count: number; toread: number }> {
  if (box !== undefined) {
    const b = await db
      .prepare(
        `SELECT coalesce(sum(m.toread_at IS NULL AND EXISTS (SELECT 1 FROM changes c WHERE c.kind = 'msg' AND c.id = m.id AND c.seq <= ?2)), 0) AS n, coalesce(sum(m.toread_at IS NOT NULL), 0) AS toread
         FROM in_box i CROSS JOIN messages m ON m.id = i.msg WHERE i.address = ?3 AND ${IN_BOX}`,
      )
      .bind(now, asOf, box)
      .first<{ n: number; toread: number }>();
    return { count: b?.n ?? 0, toread: b?.toread ?? 0 };
  }
  const r = await db
    .prepare(
      `SELECT coalesce(sum(m.toread_at IS NULL AND EXISTS (SELECT 1 FROM changes c WHERE c.kind = 'msg' AND c.id = m.id AND c.seq <= ?2)), 0) AS n,
              coalesce(sum(m.toread_at IS NOT NULL), 0) AS toread
       FROM messages m INDEXED BY messages_inbox
       WHERE m.state = 'live' AND (m.folder = 'in' OR m.returned = 1) AND m.boxed = 0 AND m.done_at IS NULL AND m.junk IS NULL AND (m.snooze_until IS NULL OR m.snooze_until <= ?1)`,
    )
    .bind(now, asOf)
    .first<{ n: number; toread: number }>();
  return { count: r?.n ?? 0, toread: r?.toread ?? 0 };
}

export async function act(db: D1Database, actor: Actor, op: string, a: Act, now: number): Promise<Answer> {
  if (!isOpId(op)) return { ok: false, error: "bad-request" };
  // What an assistant does must be the owner's to take back at leisure: never an expiry (CLI-06).
  if (actor.assistant && a.act === "expire") return { ok: false, error: "not-allowed" };
  // A return is asked by its rule, and the vault picks the messages: asked again, the same op is the same request.
  const request = await digest(a.act === "return" ? { act: a.act, mark: a.mark } : a);
  const before = await asked(db, op);
  if (before) return before.who === actor.id && before.request === request ? answer(db, op, a) : { ok: false, error: "op-reused" };

  if (a.act === "undo") {
    const of = await asked(db, a.of);
    if (!of || of.act === "undo") return { ok: false, error: "unknown-op" };
    if (actor.assistant && of.who !== actor.id) return { ok: false, error: "not-yours" };
  }

  // The operation's own row goes first: if another request with this id got there before, the whole batch is refused
  // and nothing is done twice.
  const usual = now + (await days(db)) * DAY;
  const work = a.act === "undo" ? undo(db, op, a.of, now, usual) : a.act === "sweep" ? sweep(db, op, a, now) : apply(db, op, a, actor, now, usual);
  const first = db.prepare("INSERT INTO ops (id, who, act, request, at) VALUES (?1, ?2, ?3, ?4, ?5)").bind(op, actor.id, a.act, request, now);
  try {
    await db.batch([first, ...work, ...(a.act === "notjunk" ? [rejoined(db, op)] : []), ...afterwards(db, op, actor.assistant), ...(actor.assistant ? [] : reported(db, op, now)),
      // what went to Junk before its notice went out is not told of (JUNK-07)
      db.prepare("DELETE FROM notices WHERE msg IN (SELECT msg FROM op_items WHERE op = ?1 AND a_junk IS NOT NULL)").bind(op)]);
  } catch (e) {
    // It may have been done and the answer lost, or another request with the same id may have won.
    const there = await asked(db, op);
    if (!there) {
      if (a.act === "sweep" && (await sweepCount(db, a.asOf, now, a.box)).count !== a.count) return { ok: false, error: "count-changed" };
      throw e;
    }
    if (there.who !== actor.id || there.request !== request) return { ok: false, error: "op-reused" };
  }
  return answer(db, op, a);
}

const asked = (db: D1Database, op: string) =>
  db.prepare("SELECT who, act, request FROM ops WHERE id = ?").bind(op).first<{ who: string; act: string; request: string }>();

const REMEMBER = `INSERT INTO op_items (op, msg, b_state, ${MARKS.map(([, i]) => `b_${i}`).join(", ")})`;
const AS_IT_WAS = MARKS.map(([m]) => `m.${m}`).join(", ");

function sweep(db: D1Database, op: string, a: Extract<Act, { act: "sweep" }>, now: number): D1PreparedStatement[] {
  return [
    a.box === undefined
      ? db.prepare(`${REMEMBER} SELECT ?1, m.id, m.state, ${AS_IT_WAS} FROM messages m INDEXED BY messages_inbox WHERE ${SWEPT}`).bind(op, now, a.asOf)
      : db
          .prepare(
            `${REMEMBER} SELECT ?2, m.id, m.state, ${AS_IT_WAS} FROM in_box i CROSS JOIN messages m ON m.id = i.msg
             WHERE i.address = ?4 AND ${IN_BOX} AND m.toread_at IS NULL AND EXISTS (SELECT 1 FROM changes c WHERE c.kind = 'msg' AND c.id = m.id AND c.seq <= ?3)`,
          )
          .bind(now, op, a.asOf, a.box),
    db.prepare("INSERT INTO refuse (because) SELECT NULL WHERE (SELECT count(*) FROM op_items WHERE op = ?1) <> ?2").bind(op, a.count),
    db.prepare("UPDATE messages SET done_at = ?2, snooze_until = NULL WHERE id IN (SELECT msg FROM op_items WHERE op = ?1)").bind(op, now),
  ];
}

function apply(db: D1Database, op: string, a: OnIds, actor: Actor, now: number, usual: number): D1PreparedStatement[] {
  const c = change(a, actor, now, usual);
  const ids = 3 + c.bind.length;
  return [
    db
      .prepare(
        `${REMEMBER} SELECT ?1, m.id, m.state, ${AS_IT_WAS} FROM messages m
         WHERE m.id IN (SELECT value FROM json_each(?${ids})) AND ?2 > 0 AND ${c.where}`,
      )
      .bind(op, now, ...c.bind, JSON.stringify(a.ids)),
    // SQLite refuses a value that no ? asks for, so only as many are given as `set` uses.
    db
      .prepare(`UPDATE messages SET ${c.set} WHERE id IN (SELECT msg FROM op_items WHERE op = ?1) AND ?2 > 0`)
      .bind(...[op, now, ...c.bind].slice(0, Math.max(2, ...[...c.set.matchAll(/\?(\d)/g)].map((m) => Number(m[1]))))),
  ];
}

/** A mark goes back only if it is still what that operation made it. What that operation expired comes back; nothing is
    ever sent back to having expired. What comes back has at least seven days, or the usual number if its own date is
    past (LIFE-09). */
function undo(db: D1Database, op: string, of: string, now: number, usual: number): D1PreparedStatement[] {
  const still = MARKS.map(([m, i]) => `(i.b_${i} IS NOT i.a_${i} AND m.${m} IS i.a_${i})`).join(" OR ");
  return [
    db
      .prepare(
        `${REMEMBER} SELECT ?1, m.id, m.state, ${AS_IT_WAS} FROM op_items i JOIN messages m ON m.id = i.msg
         WHERE i.op = ?2 AND ((m.state = 'live' AND (${still})) OR (m.state = 'expired' AND i.b_state = 'live' AND i.a_state = 'expired'))`,
      )
      .bind(op, of),
    db
      .prepare(
        `UPDATE messages SET ${MARKS.map(([m, i]) => `${m} = CASE WHEN messages.${m} IS i.a_${i} THEN i.b_${i} ELSE messages.${m} END`).join(", ")},
           state = 'live', left_at = NULL
         FROM op_items i WHERE i.op = ?2 AND i.msg = messages.id AND messages.id IN (SELECT msg FROM op_items WHERE op = ?1)`,
      )
      .bind(op, of),
    db
      .prepare(
        `UPDATE messages SET expires_at = CASE WHEN expires_at <= ?2 THEN ?3 ELSE ?2 + ${GRACE} END
         WHERE id IN (SELECT msg FROM op_items WHERE op = ?1 AND (b_state = 'expired' OR EXISTS (
             SELECT 1 FROM op_items i WHERE i.op = ?4 AND i.msg = op_items.msg AND i.b_expires IS NOT i.a_expires)))
           AND expires_at IS NOT NULL AND expires_at < ?2 + ${GRACE}`,
      )
      .bind(op, now, usual, of),
  ];
}

/** Read back from what was written, so that a repeat is told what the first was told. */
async function answer(db: D1Database, op: string, a: Act): Promise<Answer> {
  const { results } = await db.prepare("SELECT msg FROM op_items WHERE op = ?1").bind(op).all<{ msg: string }>();
  const changed = results.map((r) => r.msg);
  if (a.act === "undo" || a.act === "sweep" || a.act === "return") return { ok: true, changed, skipped: [] };
  const did = new Set(changed);
  const left = a.ids.filter((id) => !did.has(id));
  if (left.length === 0) return { ok: true, changed, skipped: [] };
  // What was spared is judged at the op's own time (?2), so a repeat is told the same. ?2 is always asked for, since
  // SQLite refuses a value that no ? asks for.
  const spare = "spare" in a ? spared(a.spare) : null;
  const at = spare ? ((await db.prepare("SELECT at FROM ops WHERE id = ?1").bind(op).first<number>("at")) ?? 0) : 0;
  const rows = await db
    .prepare(
      `SELECT id, state, folder, junk, kept, done_at, ${spare ?? "0"} AS spared FROM messages
       WHERE id IN (SELECT value FROM json_each(?1)) AND ?2 >= 0`,
    )
    .bind(JSON.stringify(left), at)
    .all<{ id: string; state: string; folder: string; junk: string | null; kept: number; done_at: number | null; spared: number }>();
  const found = new Map(rows.results.map((r) => [r.id, r]));
  const why = (id: string): Why => {
    const m = found.get(id);
    if (!m) return "unknown";
    if (m.state !== "live") return a.act === "keep" || a.act === "restore" ? "too-late" : "expired";
    if (a.act === "snooze") return "cannot-snooze";
    if (a.act === "unkeep" && m.kept === 1) return "not-yours";
    // Already done is said as such, spared or not.
    if (m.spared === 1 && !(a.act === "done" && m.done_at !== null)) return "spared";
    return "nothing-to-do";
  };
  return { ok: true, changed, skipped: left.map((id) => ({ id, why: why(id) })) };
}

/** What somebody did, newest first: for the owner to look through (CLI-14). Which messages, by their ids, at most five
    of each: a device knows their subjects. */
export async function did(db: D1Database, who: string): Promise<{ at: number; act: string; op?: string; n: number; ids: string[] }[]> {
  const [ops, drafts] = (await db.batch([
    db.prepare(`SELECT o.id AS op, o.act, o.at, (SELECT count(*) FROM op_items i WHERE i.op = o.id) AS n,
        (SELECT json_group_array(msg) FROM (SELECT msg FROM op_items i WHERE i.op = o.id LIMIT 5)) AS ids
      FROM ops o INDEXED BY ops_who WHERE o.who = ?1 ORDER BY o.at DESC LIMIT 200`).bind(who),
    db.prepare("SELECT id, made_at AS at FROM drafts INDEXED BY drafts_made WHERE made_by = ?1 ORDER BY made_at DESC LIMIT 200").bind(who),
  ])) as [D1Result<{ op: string; act: string; at: number; n: number; ids: string }>, D1Result<{ id: string; at: number }>];
  return [...ops.results.map((r) => ({ ...r, ids: JSON.parse(r.ids) as string[] })), ...drafts.results.map((r) => ({ at: r.at, act: "draft", n: 1, ids: [r.id] }))]
    .sort((a, b) => b.at - a.at)
    .slice(0, 200);
}
