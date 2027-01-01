// Who can open the vault. Every key here arrives locked: devices make them, lock them to each holder and send them.
// The vault sees public keys, locked keys, and proofs that check a passphrase without opening anything (SEAL-03).
import { importPublicKey, SEAL_OVERHEAD } from "../seal/hpke";
import { fromBase64, toBase64 } from "../store/ingest";

export type Kind = "device" | "assistant" | "passphrase" | "kit";
/** `import`: adding what v1 had, sealed already, and nothing else. Never together with another. */
/** `ask`: instead of `read`. It has no key, and reads only what a device answered it (CLI-19). */
export type Ability = "read" | "draft" | "act" | "import" | "ask";

export interface NewHolder {
  id: string;
  name: string;
  public: string; // base64
  /** A credential or a proof, 32 bytes in base64. Only its hash is kept. */
  secret: string;
  salt?: string;
  rounds?: number;
}

export interface LockedKey {
  epoch: number;
  holder: string;
  sealed: string;
}

export interface NewEpoch {
  epoch: number;
  public: string;
}

export interface Caller {
  id: string;
  kind: "device" | "assistant";
  abilities: Ability[];
}

export type Refused = { ok: false; error: "bad-request" | "already-set-up" | "not-set-up" | "wrong" | "raced" | "unknown" } | { ok: false; error: "wait"; until: number };
export type Done = { ok: true };

// What comes from outside is read by these, and nothing else is trusted to have a shape.

const isId = (s: unknown): s is string => typeof s === "string" && /^[0-9a-f]{32}$/.test(s);
function bytesOf(s: unknown, length: number): Uint8Array<ArrayBuffer> | null {
  if (typeof s !== "string" || s.length > 400) return null;
  try {
    const b = fromBase64(s);
    return b.length === length ? b : null;
  } catch {
    return null;
  }
}
async function pointOf(s: unknown): Promise<Uint8Array<ArrayBuffer> | null> {
  const b = bytesOf(s, 65);
  if (!b) return null;
  return importPublicKey(b).then(() => b, () => null);
}

export async function hashOf(secret: Uint8Array): Promise<string> {
  const d = new Uint8Array(await crypto.subtle.digest("SHA-256", secret as Uint8Array<ArrayBuffer>));
  return [...d].map((b) => b.toString(16).padStart(2, "0")).join("");
}

interface Ready {
  id: string;
  kind: Kind;
  insert: (db: D1Database, now: number) => D1PreparedStatement;
  check: string;
}

async function ready(kind: Kind, v: unknown, more: { abilities?: Ability[]; madeBy?: string } = {}): Promise<Ready | null> {
  if (v === null || typeof v !== "object") return null;
  const h = v as Record<string, unknown>;
  const point = await pointOf(h.public);
  const secret = bytesOf(h.secret, 32);
  if (!isId(h.id) || !point || !secret || typeof h.name !== "string") return null;
  const name = h.name.replace(/[\u0000-\u001f\u007f]+/g, " ").trim().slice(0, 80);
  if (name === "") return null;
  let salt: string | null = null;
  let rounds: number | null = null;
  if (kind === "passphrase") {
    if (!bytesOf(h.salt, 16) || !Number.isSafeInteger(h.rounds) || (h.rounds as number) < 1) return null;
    salt = h.salt as string;
    rounds = h.rounds as number;
  }
  const id = h.id;
  const check = await hashOf(secret);
  return {
    id,
    kind,
    check,
    insert: (db, now) =>
      db
        .prepare(
          `INSERT INTO holders (id, kind, name, public_key, check_hash, salt, rounds, abilities, made_by, made_at)
           VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)`,
        )
        .bind(id, kind, name, point, check, salt, rounds, (more.abilities ?? []).join(" "), more.madeBy ?? null, now),
  };
}

function readKeys(v: unknown): LockedKey[] | null {
  if (!Array.isArray(v) || v.length > 2000) return null;
  for (const k of v as Record<string, unknown>[]) {
    if (k === null || typeof k !== "object" || !Number.isSafeInteger(k.epoch) || !isId(k.holder) || !bytesOf(k.sealed, 32 + SEAL_OVERHEAD)) return null;
  }
  return v as LockedKey[];
}

async function readEpoch(v: unknown): Promise<{ epoch: number; point: Uint8Array<ArrayBuffer> } | null> {
  if (v === null || typeof v !== "object") return null;
  const e = v as Record<string, unknown>;
  const point = await pointOf(e.public);
  return point && Number.isSafeInteger(e.epoch) && (e.epoch as number) >= 1 ? { epoch: e.epoch as number, point } : null;
}

const putKeys = (db: D1Database, keys: LockedKey[]) =>
  db
    .prepare(
      // Hex, since JSON has no bytes: one statement however many there are.
      "INSERT INTO epoch_keys (epoch, holder, sealed) SELECT value ->> 0, value ->> 1, unhex(value ->> 2) FROM json_each(?1)",
    )
    .bind(JSON.stringify(keys.map((k) => [k.epoch, k.holder, [...fromBase64(k.sealed)].map((b) => b.toString(16).padStart(2, "0")).join("")])));

/** A holder that reads, has not been revoked, and lacks a key to some of the mail: nobody is left in that state, and
    nobody who was revoked is left with a key. Also no epoch is skipped. */
const COMPLETE = `INSERT INTO refuse (because)
  SELECT NULL WHERE EXISTS (
      SELECT 1 FROM holders h CROSS JOIN epochs e
      WHERE h.revoked_at IS NULL AND (h.kind <> 'assistant' OR ' ' || h.abilities || ' ' LIKE '% read %')
        AND NOT EXISTS (SELECT 1 FROM epoch_keys k WHERE k.epoch = e.epoch AND k.holder = h.id))
    OR EXISTS (SELECT 1 FROM epoch_keys k JOIN holders h ON h.id = k.holder
      WHERE h.revoked_at IS NOT NULL OR (h.kind = 'assistant' AND ' ' || h.abilities || ' ' NOT LIKE '% read %'))
    OR (SELECT count(*) FROM epochs) <> (SELECT coalesce(max(epoch), 0) FROM epochs)`;

const putEpoch = (db: D1Database, e: { epoch: number; point: Uint8Array<ArrayBuffer> }, now: number) =>
  db.prepare("INSERT INTO epochs (epoch, public_key, started_at) VALUES (?1, ?2, ?3)").bind(e.epoch, e.point, now);

/** All or nothing. False: what the caller knew of the vault was no longer so, or the answer was lost. */
async function whole(db: D1Database, statements: D1PreparedStatement[]): Promise<boolean> {
  try {
    await db.batch([...statements, db.prepare(COMPLETE)]);
    return true;
  } catch {
    return false;
  }
}

const holds = async (db: D1Database, h: Ready): Promise<boolean> =>
  (await db.prepare("SELECT 1 FROM holders WHERE id = ?1 AND check_hash = ?2 AND revoked_at IS NULL").bind(h.id, h.check).first()) !== null;

export const isSetUp = async (db: D1Database): Promise<boolean> => (await db.prepare("SELECT 1 FROM epochs LIMIT 1").first()) !== null;

/** Once, on an empty vault: its first key, the passphrase, the kit, and the device that made them if it is to stay
    one (`mvault` keeps nothing). */
export async function setUp(db: D1Database, body: unknown, now: number): Promise<Done | Refused> {
  const b = (body ?? {}) as Record<string, unknown>;
  const [epoch, passphrase, kit, device] = await Promise.all([
    readEpoch(b.epoch), ready("passphrase", b.passphrase), ready("kit", b.kit), b.device === undefined ? undefined : ready("device", b.device),
  ]);
  const keys = readKeys(b.keys);
  if (!epoch || epoch.epoch !== 1 || !passphrase || !kit || device === null || !keys) return { ok: false, error: "bad-request" };
  const did = await whole(db, [putEpoch(db, epoch, now), ...[passphrase, kit, ...(device ? [device] : [])].map((h) => h.insert(db, now)), putKeys(db, keys)]);
  if (did || (await holds(db, passphrase))) return { ok: true };
  return { ok: false, error: (await isSetUp(db)) ? "already-set-up" : "bad-request" };
}

const FREE = 3;
const LONGEST = 3600;

/** Checks a passphrase or a kit. The try is counted before it is looked at, so that a hundred guesses sent at once
    are counted one by one (KEY-06). */
export async function prove(db: D1Database, by: unknown, proof: unknown, now: number): Promise<{ ok: true; id: string } | Refused> {
  const secret = bytesOf(proof, 32);
  if ((by !== "passphrase" && by !== "kit") || !secret) return { ok: false, error: "bad-request" };
  if (!(await isSetUp(db))) return { ok: false, error: "not-set-up" };
  const counted = await db
    .prepare(
      `UPDATE tries SET wrong = wrong + 1,
         next_at = ?1 + CASE WHEN wrong + 1 < ${FREE} THEN 0 ELSE 1000 * min(${LONGEST}, 2 << min(wrong + 1 - ${FREE}, 20)) END
       WHERE one = 1 AND next_at <= ?1 RETURNING wrong`,
    )
    .bind(now)
    .first<{ wrong: number }>();
  if (!counted) {
    const t = await db.prepare("SELECT next_at FROM tries WHERE one = 1").first<{ next_at: number }>();
    return { ok: false, error: "wait", until: t?.next_at ?? now + 1000 * LONGEST };
  }
  const holder = await db
    .prepare("SELECT id FROM holders WHERE check_hash = ?1 AND kind = ?2 AND revoked_at IS NULL")
    .bind(await hashOf(secret), by)
    .first<{ id: string }>();
  if (!holder) return { ok: false, error: "wrong" };
  await db.prepare("UPDATE tries SET wrong = 0, next_at = 0 WHERE one = 1").run();
  return { ok: true, id: holder.id };
}

/** How the passphrase is worked into a key: the same on every device, and no secret. */
export async function recipe(db: D1Database): Promise<{ ok: true; salt: string; rounds: number } | Refused> {
  const p = await db.prepare("SELECT salt, rounds FROM holders WHERE kind = 'passphrase' AND revoked_at IS NULL").first<{ salt: string; rounds: number }>();
  return p ? { ok: true, ...p } : { ok: false, error: "not-set-up" };
}

/** Every epoch's key, locked to one holder. */
export async function keysOf(db: D1Database, holder: string): Promise<{ epoch: number; public: string; sealed: string }[]> {
  const { results } = await db
    .prepare("SELECT k.epoch, e.public_key, k.sealed FROM epoch_keys k JOIN epochs e ON e.epoch = k.epoch WHERE k.holder = ?1 ORDER BY k.epoch")
    .bind(holder)
    .all<{ epoch: number; public_key: number[]; sealed: number[] }>();
  return results.map((r) => ({ epoch: r.epoch, public: toBase64(new Uint8Array(r.public_key)), sealed: toBase64(new Uint8Array(r.sealed)) }));
}

export interface HolderNote {
  id: string;
  kind: Kind;
  name: string;
  public: string;
  abilities: Ability[];
  made: number;
  madeBy: string | null;
  seen: number | null;
}

/** Everyone a new key must be locked to, and what Settings lists. */
export async function listHolders(db: D1Database): Promise<{ epoch: number; holders: HolderNote[] }> {
  const [top, rows] = (await db.batch([
    db.prepare("SELECT coalesce(max(epoch), 0) AS epoch FROM epochs"),
    db.prepare("SELECT id, kind, name, public_key, abilities, made_at, made_by, seen_at FROM holders WHERE revoked_at IS NULL ORDER BY made_at, id"),
  ])) as [D1Result<{ epoch: number }>, D1Result<{ id: string; kind: Kind; name: string; public_key: number[]; abilities: string; made_at: number; made_by: string | null; seen_at: number | null }>];
  return {
    epoch: top.results[0]!.epoch,
    holders: rows.results.map((r) => ({
      id: r.id, kind: r.kind, name: r.name, public: toBase64(new Uint8Array(r.public_key)), abilities: splitAbilities(r.abilities),
      made: r.made_at, madeBy: r.made_by, seen: r.seen_at,
    })),
  };
}

const splitAbilities = (s: string): Ability[] => s.split(" ").filter(Boolean) as Ability[];

/** A device that gave the passphrase or the kit, with every key locked to it. `was`: what this device was called before
    it was locked. Locking destroyed that key and credential, so it is the same device in the list, and no new epoch. */
export async function addDevice(db: D1Database, body: unknown, now: number): Promise<Done | Refused> {
  const b = (body ?? {}) as Record<string, unknown>;
  const device = await ready("device", b.device);
  const keys = readKeys(b.keys);
  if (!device || !keys || keys.some((k) => k.holder !== device.id)) return { ok: false, error: "bad-request" };
  if (b.was !== undefined && !isId(b.was)) return { ok: false, error: "bad-request" };
  const before = b.was === undefined ? [] : [
    db.prepare("DELETE FROM epoch_keys WHERE holder IN (SELECT id FROM holders WHERE id = ?1 AND kind = 'device' AND revoked_at IS NULL)").bind(b.was),
    // Until here a locked device was told of new mail; now it says for itself, under its new name, whether it still is.
    db.prepare("DELETE FROM notified WHERE holder = ?1").bind(b.was),
    db.prepare("DELETE FROM holders WHERE id = ?1 AND kind = 'device' AND revoked_at IS NULL").bind(b.was),
    db.prepare("UPDATE holders SET made_by = ?2 WHERE made_by = ?1 AND kind = 'assistant'").bind(b.was, device.id),
  ];
  if ((await whole(db, [...before, device.insert(db, now), putKeys(db, keys)])) || (await holds(db, device))) return { ok: true };
  return { ok: false, error: "raced" };
}

/** An assistant, made on one of the owner's devices with the abilities they picked (CLI-01). */
export async function addAssistant(db: D1Database, by: string, body: unknown, now: number): Promise<Done | Refused> {
  const b = (body ?? {}) as Record<string, unknown>;
  const alone = Array.isArray(b.abilities) && b.abilities.length === 1 && b.abilities[0] === "import";
  const all: Ability[] = alone ? ["import"] : ["read", "ask", "draft", "act"];
  const asked = Array.isArray(b.abilities) ? (b.abilities as unknown[]) : [];
  if (asked.length === 0 || !asked.every((a) => all.includes(a as Ability))) return { ok: false, error: "bad-request" };
  // One that asks each time has no key, so it cannot also read by itself (CLI-19).
  if (asked.includes("ask") && asked.includes("read")) return { ok: false, error: "bad-request" };
  // The Mac it is set up on, when that is one of the vault's devices: it goes when the Mac goes (KEY-18).
  if (b.on !== undefined && !(isId(b.on) && (await db.prepare("SELECT 1 FROM holders WHERE id = ?1 AND kind = 'device' AND revoked_at IS NULL").bind(b.on).first()))) return { ok: false, error: "unknown" };
  const helper = await ready("assistant", b.assistant, { abilities: all.filter((a) => asked.includes(a)), madeBy: (b.on as string | undefined) ?? by });
  const keys = readKeys(b.keys);
  if (!helper || !keys || keys.some((k) => k.holder !== helper.id)) return { ok: false, error: "bad-request" };
  // One import at a time: the credential of one that was cut off is of no more use.
  const before = alone ? [db.prepare("DELETE FROM holders WHERE kind = 'assistant' AND abilities = 'import'")] : [];
  if ((await whole(db, [...before, helper.insert(db, now), ...(keys.length ? [putKeys(db, keys)] : [])])) || (await holds(db, helper))) return { ok: true };
  return { ok: false, error: "raced" };
}

/** The move's credential ends itself. It never had a key, so nothing else has to change. */
export async function leave(db: D1Database, id: string): Promise<Done | Refused> {
  await db.prepare("DELETE FROM holders WHERE id = ?1 AND kind = 'assistant' AND abilities = 'import'").bind(id).run();
  return { ok: true };
}

/** What mail is sealed to now: public, and needed by whoever seals elsewhere. */
export async function epochNow(db: D1Database): Promise<{ epoch: number; public: string }> {
  const e = await db.prepare("SELECT epoch, public_key FROM epochs ORDER BY epoch DESC LIMIT 1").first<{ epoch: number; public_key: number[] }>();
  return e ? { epoch: e.epoch, public: toBase64(new Uint8Array(e.public_key)) } : { epoch: 0, public: "" };
}

const REVOKE = "UPDATE holders SET revoked_at = ?1 WHERE revoked_at IS NULL AND id IN (SELECT value FROM json_each(?2))";
const DROP_KEYS = "DELETE FROM epoch_keys WHERE holder IN (SELECT value FROM json_each(?1))";
/** In the same step: whoever is shut out is told of nothing more (NTF-03). */
const HUSH = "DELETE FROM notified WHERE holder IN (SELECT value FROM json_each(?1))";

/** Shuts devices or assistants out. In the same step a new key begins that they are not given, so what they hold
    opens nothing that arrives afterwards (KEY-10). */
export async function revoke(db: D1Database, body: unknown, now: number): Promise<Done | Refused> {
  const b = (body ?? {}) as Record<string, unknown>;
  const epoch = await readEpoch(b.epoch);
  const keys = readKeys(b.keys);
  if (!epoch || !keys || keys.some((k) => k.epoch !== epoch.epoch) || !Array.isArray(b.ids) || b.ids.length === 0 || b.ids.length > 100 || !b.ids.every(isId)) {
    return { ok: false, error: "bad-request" };
  }
  const named = JSON.stringify(b.ids);
  const { results } = await db
    .prepare("SELECT kind, revoked_at FROM holders WHERE id IN (SELECT value FROM json_each(?1))")
    .bind(named)
    .all<{ kind: Kind; revoked_at: number | null }>();
  // The assistants set up on a device go with it, whether or not whoever asks knew of them (KEY-18).
  const theirs = await db
    .prepare("SELECT id FROM holders WHERE kind = 'assistant' AND revoked_at IS NULL AND made_by IN (SELECT h.id FROM json_each(?1) j JOIN holders h ON h.id = j.value WHERE h.kind = 'device')")
    .bind(named)
    .all<{ id: string }>();
  const gone = new Set<string>([...(b.ids as string[]), ...theirs.results.map((r) => r.id)]);
  const ids = JSON.stringify([...gone]);
  if (results.length !== new Set(b.ids).size) return { ok: false, error: "unknown" };
  if (results.some((h) => h.kind !== "device" && h.kind !== "assistant")) return { ok: false, error: "bad-request" };
  if (results.every((h) => h.revoked_at !== null)) return { ok: true };
  const did = await whole(db, [
    db.prepare(REVOKE).bind(now, ids), db.prepare(DROP_KEYS).bind(ids), db.prepare(HUSH).bind(ids), putEpoch(db, epoch, now),
    putKeys(db, keys.filter((k) => !theirs.results.some((t) => t.id === k.holder))),
  ]);
  return did || (await began(db, epoch)) ? { ok: true } : { ok: false, error: "raced" };
}

const began = async (db: D1Database, e: { epoch: number; point: Uint8Array<ArrayBuffer> }): Promise<boolean> =>
  (await db.prepare("SELECT 1 FROM epochs WHERE epoch = ?1 AND public_key = ?2").bind(e.epoch, e.point).first()) !== null;

/** A new passphrase or a new kit, by someone who proved one of them. The old one stops at once, and a new key begins
    that it is not given (KEY-12, KEY-15). */
export async function replace(db: D1Database, body: unknown, now: number): Promise<Done | Refused> {
  const b = (body ?? {}) as Record<string, unknown>;
  if (b.what !== "passphrase" && b.what !== "kit") return { ok: false, error: "bad-request" };
  const [next, epoch] = await Promise.all([ready(b.what, b.next), readEpoch(b.epoch)]);
  const keys = readKeys(b.keys);
  if (!next || !epoch || !keys) return { ok: false, error: "bad-request" };
  const old = await db.prepare("SELECT id FROM holders WHERE kind = ?1 AND revoked_at IS NULL").bind(b.what).first<{ id: string }>();
  if (!old) return { ok: false, error: "not-set-up" };
  const ids = JSON.stringify([old.id]);
  const did = await whole(db, [
    db.prepare(REVOKE).bind(now, ids), db.prepare(DROP_KEYS).bind(ids), next.insert(db, now), putEpoch(db, epoch, now), putKeys(db, keys),
  ]);
  return did || (await holds(db, next)) ? { ok: true } : { ok: false, error: "raced" };
}

const SESSION = 600_000;

/** Lets the caller act as the owner for ten minutes, with a credential it made and never stores. */
export async function beginSession(db: D1Database, holder: string, secret: unknown, now: number): Promise<{ ok: true; until: number } | Refused> {
  const s = bytesOf(secret, 32);
  if (!s) return { ok: false, error: "bad-request" };
  const until = now + SESSION;
  await db.batch([
    db.prepare("DELETE FROM sessions WHERE until <= ?1").bind(now),
    db.prepare("INSERT OR REPLACE INTO sessions (check_hash, holder, until) VALUES (?1, ?2, ?3)").bind(await hashOf(s), holder, until),
  ]);
  return { ok: true, until };
}

const SEEN_EVERY = 3_600_000;

/** Who is asking, by the credential of its own that each device and assistant has. */
export async function callerOf(db: D1Database, authorization: string | null, now: number): Promise<{ ok: true; who: Caller } | { ok: false; error: "no-credential" | "revoked" }> {
  const secret = bytesOf(/^Vault ([A-Za-z0-9+/=]{44})$/.exec(authorization ?? "")?.[1], 32);
  if (!secret) return { ok: false, error: "no-credential" };
  const check = await hashOf(secret);
  const h = await db
    .prepare("SELECT id, kind, abilities, seen_at, revoked_at FROM holders WHERE check_hash = ?1 AND kind IN ('device', 'assistant')")
    .bind(check)
    .first<{ id: string; kind: "device" | "assistant"; abilities: string; seen_at: number | null; revoked_at: number | null }>();
  if (!h) {
    // A session ends with the passphrase or the kit it began with.
    const s = await db
      .prepare("SELECT s.holder FROM sessions s JOIN holders p ON p.id = s.holder WHERE s.check_hash = ?1 AND s.until > ?2 AND p.revoked_at IS NULL")
      .bind(check, now)
      .first<{ holder: string }>();
    return s ? { ok: true, who: { id: s.holder, kind: "device", abilities: [] } } : { ok: false, error: "no-credential" };
  }
  // Said only to whoever has the revoked credential: it is what makes that device erase itself (KEY-10, KEY-17).
  if (h.revoked_at !== null) return { ok: false, error: "revoked" };
  if (h.seen_at === null || now - h.seen_at >= SEEN_EVERY) {
    await db.prepare("UPDATE holders SET seen_at = ?1 WHERE id = ?2").bind(now, h.id).run();
  }
  return { ok: true, who: { id: h.id, kind: h.kind, abilities: splitAbilities(h.abilities) } };
}
