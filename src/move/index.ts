// The move from v1 (MIG). The owner's Mac opens v1's messages, works each out and seals it with the same code as here
// (src/store/ingest.ts, in migrate/), and only sealed results come in. The credential it uses can add mail and nothing
// else: not even read what it added.
//
// One request brings several messages: four bytes with the length of a JSON note, the note, then each sealed object
// after the other, as long as the note says. Asked twice, or stopped anywhere, it can be asked again.
import { came } from "../health";
import { allBoxed } from "../sort/boxes";
import { learn } from "../sort/senders";
import { currentEpoch, DAY, fromBase64, objectKey, type Row, type Stores } from "../store/ingest";
import { pieceKey, putPiece, readPiece } from "../search/pieces";

/** As v1 had them. */
export interface Marks {
  done: number | null;
  snooze: number | null;
  toread: number | null;
  junk: string | null;
  kept: boolean;
  expires: number | null;
}

interface Brought {
  old: string;
  seen: number;
  why: string | null;
  marks: Marks;
  row: Row;
  /** The sealed object's length in this request; 0: the vault has it already. */
  bytes: number;
  /** Its search words come in a piece; false: as a loose card, like arriving mail's. */
  piece: boolean;
}

/** One of v1's that is not brought: it left v1, or could not be read there. */
interface Passed {
  old: string;
  seen: number;
  why: string;
  /** What to know it by if Gmail still has it (LIFE-08): the marks of its Message-ID and of itself. */
  claim: string | null;
  id: string | null;
}

export const AT_ONCE = 100;
const NOTE = 8 * 1024 * 1024;

const isOld = (s: unknown): s is string => typeof s === "string" && /^[0-9A-Z]{26}$/.test(s);
const isId = (s: unknown): s is string => typeof s === "string" && /^[0-9a-f]{32}$/.test(s);
const isNat = (n: unknown): n is number => typeof n === "number" && Number.isSafeInteger(n) && n >= 0;
const isTime = (n: unknown): n is number | null => n === null || isNat(n);
const WHY = /^[a-z0-9-]{1,40}$/;

function readBrought(v: unknown): v is Brought {
  const b = (v ?? {}) as Record<string, any>;
  const r = (b.row ?? {}) as Record<string, any>;
  const m = (b.marks ?? {}) as Record<string, any>;
  return isOld(b.old) && isNat(b.seen) && (b.why === null || WHY.test(b.why)) && isNat(b.bytes) && typeof b.piece === "boolean" &&
    isTime(m.done) && isTime(m.snooze) && isTime(m.toread) && isTime(m.expires) && typeof m.kept === "boolean" && (m.junk === null || (typeof m.junk === "string" && WHY.test(m.junk))) &&
    isId(r.id) && typeof r.gmail === "boolean" && (r.folder === "in" || r.folder === "sent") && isNat(r.at) && isNat(r.size) && isNat(r.epoch) && typeof r.envelope === "string" && typeof r.card === "string" &&
    Array.isArray(r.addresses) && r.addresses.length <= 200 && r.addresses.every((a: unknown) => typeof a === "string" && a.length <= 320) &&
    (r.claim === null || isId(r.claim)) && Array.isArray(r.events) && r.events.length <= 20 && r.events.every(isId);
}

const readPassed = (v: unknown): v is Passed => {
  const p = (v ?? {}) as Record<string, any>;
  return isOld(p.old) && isNat(p.seen) && typeof p.why === "string" && WHY.test(p.why) && (p.claim === null || isId(p.claim)) && (p.id === null || isId(p.id));
};

/** Reads a body a given number of bytes at a time, without ever holding the whole. */
class Cut {
  private left: Uint8Array = new Uint8Array(0);
  constructor(private readonly from: ReadableStreamDefaultReader<Uint8Array>) {}
  private async next(): Promise<boolean> {
    if (this.left.length > 0) return true;
    for (;;) {
      const { done, value } = await this.from.read();
      if (done) return false;
      if (value.length === 0) continue;
      this.left = value;
      return true;
    }
  }
  /** Hands on exactly `n` bytes. False: there were not that many. */
  async pass(n: number, to: (b: Uint8Array) => Promise<void> | void): Promise<boolean> {
    for (let todo = n; todo > 0; ) {
      if (!(await this.next())) return false;
      const b = this.left.subarray(0, todo);
      this.left = this.left.subarray(b.length);
      todo -= b.length;
      await to(b);
    }
    return true;
  }
  async take(n: number): Promise<Uint8Array | null> {
    const out = new Uint8Array(n);
    let at = 0;
    const whole = await this.pass(n, (b) => {
      out.set(b, at);
      at += b.length;
    });
    return whole ? out : null;
  }
  async ended(): Promise<boolean> {
    return !(await this.next());
  }
}

/** One object out of the body into the bucket. One that is there already stays: the credential adds, and changes nothing. */
async function keep(bucket: R2Bucket, key: string, length: number, body: Cut): Promise<boolean> {
  if (await bucket.head(key)) return body.pass(length, () => {});
  const { readable, writable } = new FixedLengthStream(length);
  const writer = writable.getWriter();
  writer.closed.catch(() => {});
  const putting = bucket.put(key, readable);
  // A put that is refused before it has read all must not leave the writing waiting for a reader.
  let refused = false;
  putting.catch((e) => ((refused = true), writer.abort(e).catch(() => {})));
  const whole = await body.pass(length, async (b) => {
    if (!refused) await writer.write(b).catch(() => {});
  });
  await (whole ? writer.close() : writer.abort("cut short")).catch(() => {});
  if (!whole) return putting.then(() => false, () => false);
  await putting;
  return true;
}

/** The marks as a message here can have them, in the order they are compared in: what is done waits for nothing. */
const settled = (m: Marks) => [m.done, m.done === null ? m.snooze : null, m.done === null ? m.toread : null, m.junk, m.kept ? 1 : 0, m.expires];

function write(db: D1Database, b: Brought): D1PreparedStatement[] {
  const { row: r } = b;
  const marks = settled(b.marks);
  const envelope = fromBase64(r.envelope);
  const usual = r.at + 90 * DAY;
  return [
    // Already here by another way (Gmail, or directly): that one stays as it is, with this address too.
    db
      .prepare(
        `INSERT INTO messages (id, state, folder, arrived_at, size, addresses, epoch, envelope, usual_expiry, done_at, snooze_until, toread_at, junk, kept, expires_at, via, boxed)
         VALUES (?1, 'live', ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ${allBoxed("?5")}) ON CONFLICT (id) DO NOTHING`,
      )
      .bind(r.id, r.folder, r.at, r.size, JSON.stringify(r.addresses), r.epoch, envelope, usual, ...marks, r.gmail ? "gmail" : null),
    db.prepare("INSERT OR REPLACE INTO changes (kind, id) SELECT 'msg', ?1 WHERE changes() > 0").bind(r.id),
    db.prepare("INSERT OR IGNORE INTO in_box (address, at, msg) SELECT j.value, m.arrived_at, m.id FROM messages m, json_each(m.addresses) j WHERE m.id = ?1 AND m.state IN ('live', 'expired')").bind(r.id),
    ...(b.piece ? [] : [db.prepare("INSERT OR IGNORE INTO cards (msg, at, epoch, sealed) SELECT id, arrived_at, ?3, ?4 FROM messages WHERE id = ?1 AND envelope = ?2").bind(r.id, envelope, r.epoch, fromBase64(r.card))]),
    ...(r.claim ? [db.prepare("INSERT OR IGNORE INTO claims (mark, msg) VALUES (?1, ?2)").bind(r.claim, r.id)] : []),
    ...r.events.map((e) => db.prepare("INSERT OR IGNORE INTO events (mark, msg) VALUES (?1, ?2)").bind(e, r.id)),
    db
      .prepare("INSERT INTO moved (old, msg, why, seen, marks) VALUES (?1, ?2, ?3, ?4, ?5) ON CONFLICT (old) DO UPDATE SET msg = excluded.msg, why = excluded.why, seen = excluded.seen, marks = excluded.marks")
      .bind(b.old, r.id, b.why, b.seen, JSON.stringify(marks)),
  ];
}

/** What v1 changed about a message since it was brought. Whatever the owner did here since then stays (MIG-02). */
function again(db: D1Database, c: { old: string; seen: number; marks: Marks }): D1PreparedStatement[] {
  const marks = settled(c.marks);
  const still = `json_array(done_at, snooze_until, toread_at, junk, kept, expires_at) = (SELECT marks FROM moved WHERE old = ?1)`;
  return [
    db
      .prepare(
        `UPDATE messages SET done_at = ?2, snooze_until = ?3, toread_at = ?4, junk = ?5, kept = ?6, expires_at = ?7
         WHERE id = (SELECT msg FROM moved WHERE old = ?1) AND state = 'live' AND ${still}`,
      )
      .bind(c.old, ...marks),
    db.prepare("INSERT OR REPLACE INTO changes (kind, id) SELECT 'msg', msg FROM moved WHERE old = ?1 AND changes() > 0").bind(c.old),
    db.prepare("UPDATE moved SET seen = ?2, marks = ?3 WHERE old = ?1 AND msg IS NOT NULL").bind(c.old, c.seen, JSON.stringify(marks)),
  ];
}

/** One that is in v1 no more. Known by its marks if Gmail gives it again, and nothing else is kept of it. */
function pass(db: D1Database, p: Passed): D1PreparedStatement[] {
  return [
    ...(p.id
      ? [
          db.prepare("INSERT OR IGNORE INTO messages (id, state) VALUES (?1, 'gone')").bind(p.id),
          ...(p.claim ? [db.prepare("INSERT OR IGNORE INTO claims (mark, msg) SELECT ?1, id FROM messages WHERE id = ?2 AND state = 'gone'").bind(p.claim, p.id)] : []),
        ]
      : []),
    // One that was brought and left v1 afterwards stays here: the owner has it in this vault.
    db.prepare("INSERT INTO moved (old, why, seen) VALUES (?1, ?2, ?3) ON CONFLICT (old) DO UPDATE SET seen = excluded.seen, why = CASE WHEN msg IS NULL THEN excluded.why ELSE why END").bind(p.old, p.why, p.seen),
  ];
}

type Answer = { ok: true } | { ok: false; error: string };
const bad: Answer = { ok: false, error: "bad-request" };

export async function bring(env: Stores, request: Request, now: number): Promise<Answer> {
  if (!request.body) return bad;
  const reader = request.body.getReader();
  try {
    return await take(env, new Cut(reader), now);
  } finally {
    await reader.cancel().catch(() => {});
  }
}

async function take(env: Stores, body: Cut, now: number): Promise<Answer> {
  const size = await body.take(4);
  const length = size ? new DataView(size.buffer).getUint32(0) : 0;
  if (length === 0 || length > NOTE) return bad;
  let note: Record<string, unknown>;
  try {
    note = JSON.parse(new TextDecoder().decode((await body.take(length)) ?? new Uint8Array(0))) as Record<string, unknown>;
  } catch {
    return bad;
  }
  const list = <T>(v: unknown, ok: (x: unknown) => boolean): T[] | null => (v === undefined ? [] : Array.isArray(v) && v.length <= AT_ONCE && v.every(ok) ? (v as T[]) : null);
  const brought = list<Brought>(note.brought, readBrought);
  const passed = list<Passed>(note.passed, readPassed);
  const changed = list<{ old: string; seen: number; marks: Marks }>(note.changed, (c) => readBrought({ ...(c as object), why: null, bytes: 0, piece: true, row: { id: "0".repeat(32), folder: "in", at: 0, size: 0, epoch: 1, envelope: "", card: "", addresses: [], claim: null, events: [], gmail: false } }));
  const piece = note.piece === undefined ? undefined : readPiece(note.piece);
  if (!brought || !passed || !changed || piece === null) return bad;

  // A new key began since this was sealed: someone was shut out, and may still hold the old one.
  const epoch = (await currentEpoch(env.DB)).epoch;
  if (brought.some((b) => b.row.epoch !== epoch) || (piece && piece.epoch !== epoch)) return { ok: false, error: "raced" };

  for (const b of brought) if (b.bytes > 0 && !(await keep(env.MAIL, objectKey(b.row.id), b.bytes, body))) return bad;
  if (piece) {
    const of = note.of;
    if (typeof note.bytes !== "number" || !isNat(note.bytes) || piece.replaces.length > 0 || piece.cards.length > 0 || !Array.isArray(of) || of.length !== piece.count || !of.every(isOld)) return bad;
    if (!(await keep(env.MAIL, pieceKey(piece.id), note.bytes, body)) || !(await body.ended())) return bad;
    const done = env.DB.prepare("UPDATE moved SET piece = ?1 WHERE old IN (SELECT value FROM json_each(?2))").bind(piece.id, JSON.stringify(of));
    return (await putPiece(env, piece, note.bytes, now, [done])) ? { ok: true } : { ok: false, error: "raced" };
  }
  if (!(await body.ended())) return bad;
  // A run that reached the end: what changed in v1 before this is here.
  if (note.until !== undefined) {
    if (!isNat(note.until)) return bad;
    await env.DB.prepare("INSERT INTO prefs (name, value) VALUES ('moved_until', ?1) ON CONFLICT (name) DO UPDATE SET value = ?1").bind(String(Math.trunc(note.until))).run();
  }
  const work = [...brought.flatMap((b) => write(env.DB, b)), ...passed.flatMap((p) => pass(env.DB, p)), ...changed.flatMap((c) => again(env.DB, c))];
  // v1 took in directly whatever did not come from Gmail, so those are domains of the owner's.
  const direct = brought.filter((b) => !b.row.gmail && b.row.folder === "in").flatMap((b) => b.row.addresses);
  if (direct.length > 0) work.push(learn(env.DB, direct));
  if (work.length > 0) await env.DB.batch(work);
  if (brought.length > 0) await came(env.DB, "import", now, brought.length);
  return { ok: true };
}

/** What is here already, a page at a time, so that a move that was stopped goes on where it was. */
export async function movedSoFar(db: D1Database, after: string): Promise<{ items: [string, number, 0 | 1 | 2][]; next: string | null; until: number | null }> {
  const PAGE = 10_000;
  // 0: not taken. 1: taken, and its search words are still to be put in a piece. 2: done.
  const { results } = await db
    .prepare(
      `SELECT old, seen, CASE WHEN msg IS NULL THEN 0 WHEN piece IS NOT NULL OR EXISTS (SELECT 1 FROM cards c WHERE c.msg = moved.msg) THEN 2 ELSE 1 END AS how
       FROM moved WHERE old > ?1 ORDER BY old LIMIT ${PAGE}`,
    )
    .bind(after)
    .all<{ old: string; seen: number; how: 0 | 1 | 2 }>();
  const until = await db.prepare("SELECT value FROM prefs WHERE name = 'moved_until'").first<{ value: string }>();
  return { items: results.map((r) => [r.old, r.seen, r.how]), next: results.length === PAGE ? results.at(-1)!.old : null, until: until ? Number(until.value) : null };
}

/** The count the owner is given at the end (MIG-01). It reads the whole table, so it is asked for once. */
export async function account(db: D1Database): Promise<{ why: string | null; n: number; taken: boolean }[]> {
  const { results } = await db.prepare("SELECT CASE WHEN msg IS NULL THEN coalesce(why, 'unknown') ELSE why END AS why, count(*) AS n, msg IS NULL AS lost FROM moved GROUP BY 1, 3").all<{ why: string | null; n: number; lost: number }>();
  return results.map((r) => ({ why: r.why, n: r.n, taken: r.lost === 0 }));
}
