// What an assistant with `ask` asks to read (CLI-19 to CLI-26). It holds no key, so the vault has nothing to give it
// but this: its request waits here, sealed, until one of the owner's devices allows it, runs it and leaves an answer
// sealed to that assistant alone. The vault reads neither.
import type { Caller } from "../keys/holders";
import { fromBase64, toBase64, type Stores } from "../store/ingest";

/** How long a request waits to be allowed, and then to be answered (CLI-25). */
export const WAIT = 120_000;
/** How long an answer is kept for the assistant to fetch. */
export const KEPT = 600_000;
/** A device that asked this lately is in use; and how long one of them has to take a request up before all are told (CLI-23). */
export const IN_USE = 15_000;
export const TAKE_UP = 10_000;
/** One that still waits this long after it was asked is told to every device, whoever took it up: a device left open
    and in front, with nobody at it, is in use as far as the vault can tell (CLI-23). */
export const TELL_ALL = 30_000;
/** The most one assistant may ask in a day; and after so many denials within `DENIED_WITHIN`, it is refused until that
    long after the last of them (CLI-27). */
export const MOST_A_DAY = 200;
export const MOST_DENIED = 3;
export const DENIED_WITHIN = 600_000;
const DAY = 86_400_000;
export const MOST_QUERIES = 20;
const MOST_SEALED = 16 * 1024;
export const MOST_ANSWER = 8 * 1024 * 1024;
/** Waiting at once, from one assistant. */
const MOST_WAITING = 5;

const isId = (s: unknown): s is string => typeof s === "string" && /^[0-9a-f]{32}$/.test(s);

type No<E extends string> = { ok: false; error: E };
export type State = "pending" | "claimed" | "answered" | "denied" | "expired";

interface Row { who: string; at: number; state: "pending" | "claimed" | "answered" | "denied"; by: string | null; decided_at: number | null; answered_at: number | null; size: number | null; shown_at: number | null; pushed: number }

/** What has become of it by now: what nobody allowed or answered in time has run out. */
export function stateAt(r: Pick<Row, "at" | "state" | "decided_at">, now: number): State {
  if (r.state === "pending" && now >= r.at + WAIT) return "expired";
  if (r.state === "claimed" && now >= (r.decided_at ?? 0) + WAIT) return "expired";
  return r.state;
}

/** Every device that has notices on is told that an assistant is asking, and nothing more (CLI-23). */
const tellAll = (db: D1Database, id: string, now: number) => [
  db.prepare("INSERT OR REPLACE INTO notices (msg, holder, at) SELECT 'ask', holder, ?1 FROM notified").bind(now),
  db.prepare("UPDATE asks SET pushed = 1 WHERE id = ?1").bind(id),
];

/** A new request. `told`: the devices are to be notified now, since none is in use. */
export async function make(db: D1Database, caller: Caller, body: Record<string, unknown>, now: number): Promise<{ ok: true; id: string; until: number; told: boolean } | No<"bad-request" | "not-allowed" | "undescribed" | "op-reused" | "too-many" | "too-many-today" | "wait">> {
  if (caller.kind !== "assistant") return { ok: false, error: "not-allowed" };
  let sealed: Uint8Array;
  try {
    sealed = fromBase64(typeof body.sealed === "string" && body.sealed.length <= 2 * MOST_SEALED ? body.sealed : "");
  } catch {
    return { ok: false, error: "bad-request" };
  }
  const n = body.queries;
  if (!isId(body.id) || sealed.length < 32 || sealed.length > MOST_SEALED || !Number.isSafeInteger(n) || (n as number) < 1 || (n as number) > MOST_QUERIES || typeof body.described !== "boolean" || !Number.isSafeInteger(body.epoch)) {
    return { ok: false, error: "bad-request" };
  }
  // A batch says what it is doing and why (CLI-21). The vault cannot read whether it does: the device looks again.
  if ((n as number) > 1 && !body.described) return { ok: false, error: "undescribed" };
  const before = await db.prepare("SELECT who, at, sealed FROM asks WHERE id = ?1").bind(body.id).first<{ who: string; at: number; sealed: number[] }>();
  if (before) {
    return before.who === caller.id && toBase64(new Uint8Array(before.sealed)) === toBase64(sealed) ? { ok: true, id: body.id, until: before.at + WAIT, told: false } : { ok: false, error: "op-reused" };
  }
  if (!(await db.prepare("SELECT 1 FROM epochs WHERE epoch = ?1").bind(body.epoch).first())) return { ok: false, error: "bad-request" };
  const waiting = await db.prepare("SELECT count(*) AS n FROM asks INDEXED BY asks_who WHERE who = ?1 AND at > ?2 AND state = 'pending'").bind(caller.id, now - WAIT).first<{ n: number }>();
  if ((waiting?.n ?? 0) >= MOST_WAITING) return { ok: false, error: "too-many" };
  // Asking costs the owner a look each time, so it is rationed: so many a day, and a pause after the owner said no
  // three times running (CLI-27).
  const denied = (
    await db
      .prepare("SELECT decided_at FROM asks INDEXED BY asks_who WHERE who = ?1 AND at > ?2 AND state = 'denied' ORDER BY at DESC LIMIT ?3")
      .bind(caller.id, now - 2 * DENIED_WITHIN - WAIT, MOST_DENIED)
      .all<{ decided_at: number }>()
  ).results.map((r) => r.decided_at).sort((x, y) => y - x);
  if (denied.length >= MOST_DENIED && denied[0]! - denied[MOST_DENIED - 1]! <= DENIED_WITHIN && now < denied[0]! + DENIED_WITHIN) return { ok: false, error: "wait" };
  const lately = await db.prepare("SELECT count(*) AS n FROM asks INDEXED BY asks_who WHERE who = ?1 AND at > ?2").bind(caller.id, now - DAY).first<{ n: number }>();
  if ((lately?.n ?? 0) >= MOST_A_DAY) return { ok: false, error: "too-many-today" };
  const inUse = (await db.prepare("SELECT 1 FROM fronts f JOIN holders h ON h.id = f.holder WHERE f.at > ?1 AND h.revoked_at IS NULL LIMIT 1").bind(now - IN_USE).first()) !== null;
  await db.batch([
    db.prepare("INSERT INTO asks (id, who, at, epoch, sealed, queries, described) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)").bind(body.id, caller.id, now, body.epoch, sealed, n, body.described ? 1 : 0),
    ...(inUse ? [] : tellAll(db, body.id, now)),
  ]);
  return { ok: true, id: body.id, until: now + WAIT, told: !inUse };
}

export interface Waiting { id: string; who: string; name: string; public: string; at: number; until: number; epoch: number; sealed: string; queries: number; described: boolean }

/** What waits to be allowed, oldest first, for a device. `front`: the device is in use, and takes these up (CLI-23). */
export async function waiting(db: D1Database, device: string, front: boolean, now: number): Promise<Waiting[]> {
  const { results } = await db
    .prepare(
      `SELECT a.id, a.who, h.name, h.public_key, a.at, a.epoch, a.sealed, a.queries, a.described, a.shown_at
       FROM asks a INDEXED BY asks_open JOIN holders h ON h.id = a.who
       WHERE a.state = 'pending' AND a.at > ?1 AND h.revoked_at IS NULL ORDER BY a.at LIMIT 20`,
    )
    .bind(now - WAIT)
    .all<{ id: string; who: string; name: string; public_key: number[]; at: number; epoch: number; sealed: number[]; queries: number; described: number; shown_at: number | null }>();
  if (front) {
    const fresh = results.filter((r) => r.shown_at === null).map((r) => r.id);
    await db.batch([
      db.prepare("INSERT INTO fronts (holder, at) VALUES (?1, ?2) ON CONFLICT (holder) DO UPDATE SET at = excluded.at").bind(device, now),
      ...(fresh.length ? [db.prepare("UPDATE asks SET shown_at = ?1 WHERE shown_at IS NULL AND id IN (SELECT value FROM json_each(?2))").bind(now, JSON.stringify(fresh))] : []),
    ]);
  }
  return results.map((r) => ({
    id: r.id, who: r.who, name: r.name, public: toBase64(new Uint8Array(r.public_key)), at: r.at, until: r.at + WAIT, epoch: r.epoch, sealed: toBase64(new Uint8Array(r.sealed)), queries: r.queries, described: r.described === 1,
  }));
}

/** The device is no longer in front. */
export const aside = (db: D1Database, device: string) => db.prepare("DELETE FROM fronts WHERE holder = ?1").bind(device).run();

const rowOf = (db: D1Database, id: string) =>
  db.prepare("SELECT who, at, state, by, decided_at, answered_at, size, shown_at, pushed FROM asks WHERE id = ?1").bind(id).first<Row>();

/** What has become of its own request, for the assistant that waits. While it waits it is also the clock: a request
    that no device in use took up in ten seconds is told to all of them, and so is one that still waits after thirty,
    whoever took it up. Each is told once. `told`: that was done now. */
export async function stateOf(db: D1Database, caller: Caller, id: string, now: number): Promise<{ ok: true; state: State; until: number; told: boolean } | No<"unknown">> {
  const r = await rowOf(db, id);
  if (!r || r.who !== caller.id) return { ok: false, error: "unknown" };
  const state = stateAt(r, now);
  let told = false;
  if (state === "pending" && r.pushed === 0 && ((r.shown_at === null && now >= r.at + TAKE_UP) || now >= r.at + TELL_ALL)) {
    await db.batch(tellAll(db, id, now));
    told = true;
  }
  return { ok: true, state, until: state === "claimed" ? (r.decided_at ?? 0) + WAIT : state === "answered" ? (r.answered_at ?? 0) + KEPT : r.at + WAIT, told };
}

const VERDICTS = ["fits", "differs", "unsure", "none"];

/** Allowed, which claims it for the device that is to run it, or denied. The first decision stands (CLI-23). */
export async function decide(db: D1Database, device: string, body: Record<string, unknown>, now: number): Promise<{ ok: true } | No<"bad-request" | "unknown" | "already" | "gone">> {
  if (!isId(body.id) || typeof body.allow !== "boolean" || !VERDICTS.includes(body.verdict as string)) return { ok: false, error: "bad-request" };
  const [did] = await db.batch([
    db
      .prepare("UPDATE asks SET state = ?2, by = ?3, decided_at = ?4, verdict = ?5 WHERE id = ?1 AND state = 'pending' AND at > ?6 AND who IN (SELECT id FROM holders WHERE revoked_at IS NULL)")
      .bind(body.id, body.allow ? "claimed" : "denied", device, now, body.verdict, now - WAIT),
    // Nobody needs to be told of it any more, unless another still waits.
    db.prepare("DELETE FROM notices WHERE msg = 'ask' AND NOT EXISTS (SELECT 1 FROM asks INDEXED BY asks_open WHERE state = 'pending' AND at > ?1)").bind(now - WAIT),
  ]);
  if ((did!.meta.changes ?? 0) > 0) return { ok: true };
  const r = await rowOf(db, body.id);
  if (!r) return { ok: false, error: "unknown" };
  // The same decision by the same device, asked again: its first answer was lost.
  if (r.by === device && r.state === (body.allow ? "claimed" : "denied")) return { ok: true };
  return { ok: false, error: r.state === "pending" ? "gone" : "already" };
}

export const answerKey = (id: string) => `a/${id}`;

/** The answer, sealed to the assistant, from the device that allowed it and no other, and only in time (CLI-25). */
export async function answer(env: Stores, device: string, id: string | null, body: ReadableStream | null, length: number, now: number): Promise<{ ok: true } | No<"bad-request" | "unknown" | "not-yours" | "gone" | "too-large">> {
  if (!isId(id) || !body || !Number.isSafeInteger(length) || length < 1) return { ok: false, error: "bad-request" };
  if (length > MOST_ANSWER) return { ok: false, error: "too-large" };
  const r = await rowOf(env.DB, id);
  if (!r) return { ok: false, error: "unknown" };
  if (r.state === "answered" && r.by === device) return { ok: true };
  if (r.state !== "claimed" || r.by !== device) return { ok: false, error: "not-yours" };
  if (stateAt(r, now) === "expired") return { ok: false, error: "gone" };
  const put = await env.MAIL.put(answerKey(id), body);
  const did = await env.DB.prepare("UPDATE asks SET state = 'answered', answered_at = ?2, size = ?3 WHERE id = ?1 AND state = 'claimed' AND by = ?4 AND decided_at > ?5").bind(id, now, put?.size ?? length, device, now - WAIT).run();
  if ((did.meta.changes ?? 0) > 0) return { ok: true };
  await env.MAIL.delete(answerKey(id));
  return { ok: false, error: "gone" };
}

/** Its own answer, while it is kept. */
export async function fetchAnswer(env: Stores, caller: Caller, id: string, now: number): Promise<Response | null> {
  const r = await rowOf(env.DB, id);
  if (!r || r.who !== caller.id || r.state !== "answered" || r.size === null || now >= (r.answered_at ?? 0) + KEPT) return null;
  const o = await env.MAIL.get(answerKey(id));
  return o ? new Response(o.body, { headers: { "content-type": "application/octet-stream", "cache-control": "no-store", "content-length": String(o.size) } }) : null;
}

/** Erases answers that were kept long enough. @returns how many */
export async function forgetAnswers(env: Stores, now: number): Promise<number> {
  const { results } = await env.DB.prepare("SELECT id FROM asks INDEXED BY asks_kept WHERE size IS NOT NULL AND answered_at <= ?1 ORDER BY answered_at LIMIT 500").bind(now - KEPT).all<{ id: string }>();
  if (results.length === 0) return 0;
  await env.MAIL.delete(results.map((r) => answerKey(r.id)));
  await env.DB.prepare("UPDATE asks SET size = NULL WHERE id IN (SELECT value FROM json_each(?1))").bind(JSON.stringify(results.map((r) => r.id))).run();
  return results.length;
}

/** Requests so old that nobody looks them up any more, with those of the operations (src/jobs/tick.ts). */
export const forgetAsks = (db: D1Database, before: number) =>
  db.prepare("DELETE FROM asks WHERE id IN (SELECT id FROM asks INDEXED BY asks_old WHERE at < ?1 AND size IS NULL ORDER BY at LIMIT 100)").bind(before);

export interface Asked { id: string; at: number; queries: number; state: State; by: string | null; verdict: string | null; epoch: number; sealed: string }

/** What an assistant asked, newest first, for the owner to look through (CLI-26). The words are the device's to open. */
export async function asked(db: D1Database, who: string, now: number): Promise<Asked[]> {
  const { results } = await db
    .prepare("SELECT id, at, queries, state, by, decided_at, verdict, epoch, sealed FROM asks INDEXED BY asks_who WHERE who = ?1 ORDER BY at DESC LIMIT 200")
    .bind(who)
    .all<{ id: string; at: number; queries: number; state: Row["state"]; by: string | null; decided_at: number | null; verdict: string | null; epoch: number; sealed: number[] }>();
  return results.map((r) => ({ id: r.id, at: r.at, queries: r.queries, state: stateAt(r, now), by: r.by, verdict: r.verdict, epoch: r.epoch, sealed: toBase64(new Uint8Array(r.sealed)) }));
}
