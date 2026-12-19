// Keeping one message: work out what it is, seal it, put it in R2, then write its row and its place in the log in one
// batch. Nothing is accepted before the sealed object is stored (RTE-02). If the row cannot be written then, a note of
// it is left in R2 and the next tick writes it.
import { derive, type Derived } from "../derive";
import { sealItem, sealObject, type Epoch, type Part } from "../seal/item";
import { importPublicKey } from "../seal/hpke";
import { marker, NotConfigured, type Marker } from "../seal/marks";
import { arrivalJunk } from "../sort/auth";
import { fromList, listed } from "../sort/lists";
import { allBoxed } from "../sort/boxes";
import { claimsOwn, queueRuled, ruledMarks, ruleFor, type GoesTo } from "../sort/ruled";
import { knowAll, marksOf } from "../sort/senders";
import { daysOf, RULES_COUNT } from "./prefs";

export interface Stores {
  DB: D1Database;
  MAIL: R2Bucket;
  MARK_SECRET?: string;
  /** Apple's push service: src/notify/apple.ts. Without them nobody is notified, and all else is the same. */
  APNS_KEY_P8?: string;
  APNS_KEY_ID?: string;
  APNS_TEAM_ID?: string;
  APNS_TOPIC?: string;
  /** Cloudflare's Email Sending: src/send/send.ts. */
  EMAIL?: Pick<SendEmail, "send">;
}

export interface Arrival {
  raw: Uint8Array;
  /** Which of the owner's addresses it was for. */
  address: string;
  /** It did not come to `address` itself but was fetched from that account: whichever of the owner's addresses its
      headers name is the one it was for, and the account only if they name none (BOX-01, BOX-02). */
  fetched?: true;
  /** `raw` is only its headers, and the whole has this many bytes (LST-16). */
  missing?: number;
  folder: "in" | "sent";
  /** When it arrived or was sent, in milliseconds. */
  at: number;
  /** It arrives in Junk, and why: "gmail" is Gmail's Spam (GML-06). */
  junk?: string;
  /** Gmail's copy: not stored if its Message-ID is that of mail that left the vault, since it may be the same (LIFE-08). */
  unlessLeft?: true;
  /** When the vault received it, if not now: what a rule's Done and 30 days count from (RULE-01). */
  received?: number;
}

/** `new`: stored now. `address`: already here, and now known to have reached this address too. `again`: nothing to do. */
export type Outcome = { id: string; kept: "new" | "address" | "again" } | { id: string; kept: "later" } | { id: string; kept: "doubt" };

export const DAY = 86_400_000;
export const objectKey = (id: string): string => `m/${id}`;
export const pendingKey = (id: string): string => `pending/${id}`;

export async function currentEpoch(db: D1Database): Promise<Epoch> {
  const row = await db.prepare("SELECT epoch, public_key FROM epochs ORDER BY epoch DESC LIMIT 1").first<{ epoch: number; public_key: number[] }>();
  if (!row) throw new NotConfigured();
  return { epoch: row.epoch, key: await importPublicKey(new Uint8Array(row.public_key)) };
}

/** A row that is ready to be written, as it waits in R2 when D1 did not answer. All of it is clear facts or sealed. */
export interface Row {
  id: string;
  folder: "in" | "sent";
  at: number;
  size: number;
  addresses: string[];
  epoch: number;
  envelope: string; // base64
  expires: number | null;
  claim: string | null;
  junk?: string | null;
  card: string; // base64
  events: string[];
  gmail: boolean;
  /** What its sender may have been ruled on by (src/sort/senders.ts). */
  senders?: string[];
  /** The rule, or the left list, that sends it to Done, and when the vault received it (RULE-01, UNS-05). */
  rule?: { mark: string; goes: GoesTo; received: number };
  /** Only its headers are here: the rest is in Gmail alone (LST-16). */
  part?: true;
}

export const toBase64 = (b: Uint8Array): string => {
  let s = "";
  for (let i = 0; i < b.length; i += 0x8000) s += String.fromCharCode(...b.subarray(i, i + 0x8000));
  return btoa(s);
};
export const fromBase64 = (s: string): Uint8Array<ArrayBuffer> => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));

/** A message with everything worked out: what it is, and each thing the vault keeps of it ready to be sealed. The move
    from v1 does this on the owner's Mac with this same code (migrate/), so a message is one message whichever way it
    came. */
export interface Known {
  id: string;
  derived: Derived;
}

export async function know(marks: Marker, raw: Uint8Array, missing?: number): Promise<Known> {
  const derived = await derive(raw, missing);
  return { id: await marks.message(derived.identity), derived };
}

export async function rowOf(marks: Marker, epoch: Epoch, k: Known, mail: Arrival, addresses: string[], expires: number | null): Promise<Row> {
  const { id, derived } = k;
  return {
    id,
    folder: mail.folder,
    at: mail.at,
    size: mail.missing ?? mail.raw.length,
    addresses,
    epoch: epoch.epoch,
    envelope: toBase64(await sealItem(epoch, "envelope", id, new TextEncoder().encode(JSON.stringify(derived.envelope)))),
    expires,
    claim: derived.claims ? await marks.claim(derived.claims) : null,
    junk: mail.junk ?? null,
    card: toBase64(await sealItem(epoch, "card", id, new TextEncoder().encode(JSON.stringify(derived.card)))),
    events: await Promise.all(derived.events.map((uid) => marks.event(uid))),
    gmail: mail.fetched === true,
    senders: mail.folder === "in" ? await marksOf(marks, derived.envelope.from.address) : [],
    ...(mail.missing !== undefined ? { part: true as const } : {}),
  };
}

export const partsOf = (k: Known, raw: Uint8Array): Part[] => [
  { name: "body", type: "application/json", bytes: new TextEncoder().encode(JSON.stringify(k.derived.body)) },
  ...k.derived.attachments.map((a) => ({ name: a.note.name, type: a.note.type, bytes: a.bytes })),
  { name: "original", type: "message/rfc822", bytes: raw },
];

export async function ingest(env: Stores, arrival: Arrival): Promise<Outcome> {
  let mail = arrival;
  const marks = await marker(env.MARK_SECRET);
  const epoch = await currentEpoch(env.DB);
  const k = await know(marks, mail.raw, mail.missing);
  const id = k.id;
  const addresses = await reached(env.DB, mail, k.derived.named);

  // A repeat is the usual case here (one message to three addresses is three deliveries) and needs no new object.
  const known = await env.DB.prepare("SELECT state, addresses FROM messages WHERE id = ?").bind(id).first<{ state: string; addresses: string | null }>();
  if (known && (known.state === "gone" || known.state === "erasing" || addresses.every((a) => (JSON.parse(known.addresses ?? "[]") as string[]).includes(a)))) {
    return { id, kept: "again" };
  }

  // The owner's own message, come back to them or found in Gmail's Sent: it is the one that is in Sent already (RTE-12).
  const sent = k.derived.echo ? await env.DB.prepare("SELECT msg FROM echoes WHERE mark = ?1").bind(await marks.echo(k.derived.echo)).first<{ msg: string }>() : null;
  if (sent && sent.msg !== id) return { id: sent.msg, kept: mail.folder === "in" && (await cameBack(env.DB, sent.msg, addresses)) ? "address" : "again" };

  // What fails its sender's own checks goes to Junk as it comes, with no notice, before any device judges it (JUNK-11)
  const own = mail.folder === "in" && !known ? (await env.DB.prepare("SELECT name FROM owned WHERE kind = 'domain'").all<{ name: string }>()).results.map((r) => r.name) : [];
  if (mail.folder === "in" && !mail.junk && !known) {
    const junk = arrivalJunk(mail.fetched ? "gmail" : "direct", k.derived.body.headers, k.derived.envelope.from.address, own);
    if (junk) mail = { ...mail, junk };
  }
  // mail from a list is counted for it; what a list sends after the owner left it goes where the owner chose: Junk,
  // unless it was Done or Expiring (UNS-05, UNS-07)
  const list = mail.folder === "in" && !known && fromList(k.derived.body.headers) ? await listed(env, k.derived.envelope.from.address, id, mail.at) : null;
  if (list?.left && list.goes === "junk" && !mail.junk) mail = { ...mail, junk: "left" };
  // The days mail is kept, and whether there are rules to look for, at once.
  const [kept, rules] = await Promise.all(["expiry_days", RULES_COUNT].map((name) => env.DB.prepare("SELECT value FROM prefs WHERE name = ?1").bind(name).first<string>("value")));
  let row = await rowOf(marks, epoch, k, mail, addresses, mail.at + daysOf(kept ?? undefined) * DAY);
  // Junk of any kind beats a rule; mail claiming the owner's own domains is never ruled (RULE-01, RULE-02)
  const after = list?.left && list.goes !== "junk" ? { mark: list.mark, goes: list.goes } : null;
  // A left list the owner chose Done or Expiring for still goes there when it claims one of their domains (UNS-05).
  if (mail.folder === "in" && !mail.junk && !known && (after || Number(rules ?? 0) > 0)) {
    const ruled = await ruleFor(env.DB, row.senders ?? [], after, claimsOwn(k.derived.envelope.from.address, own));
    if (ruled) row = { ...row, rule: { ...ruled, received: mail.received ?? (mail.fetched ? Date.now() : mail.at) } };
  }
  if (mail.unlessLeft && !known && row.claim && (await left(env.DB, row.claim))) return { id, kept: "doubt" };
  if (!known) await putObject(env.MAIL, epoch, id, partsOf(k, mail.raw));
  try {
    const kept = await writeRow(env.DB, row);
    if (kept === "new" && list?.work.length) await env.DB.batch(list.work).catch(() => {});
    // what the owner sent from Gmail names people they know, as what they send here does (JUNK-10)
    if (kept === "new" && mail.folder === "sent") {
      const knowing = await knowAll(env, [...k.derived.envelope.to, ...k.derived.envelope.cc].map((p) => p.address), mail.at).catch(() => []);
      if (knowing.length) await env.DB.batch(knowing).catch(() => {});
    }
    return { id, kept };
  } catch {
    // The object is safe. If this fails too the message was not accepted, and the sender's server tries again.
    await env.MAIL.put(pendingKey(id), JSON.stringify(row));
    return { id, kept: "later" };
  }
}

/** Puts a sent message in the Inbox too, as sent by the owner to themself. Again, it only learns a further address. */
async function cameBack(db: D1Database, id: string, addresses: string[]): Promise<boolean> {
  const [did] = await db.batch([
    db
      .prepare(
        // what counts for a box is where it came back to, and not the address it was sent from
        `UPDATE messages SET returned = 1, boxed = ${allBoxed("?2")}, addresses = (
             SELECT json_group_array(value) FROM (SELECT value FROM json_each(messages.addresses) UNION
               SELECT value FROM json_each(?2)))
         WHERE id = ?1 AND state = 'live' AND (returned = 0 OR EXISTS (SELECT 1 FROM json_each(?2) WHERE value NOT IN (SELECT value FROM json_each(messages.addresses))))`,
      )
      .bind(id, JSON.stringify(addresses)),
    db.prepare("INSERT OR REPLACE INTO changes (kind, id) SELECT 'msg', ?1 WHERE changes() > 0").bind(id),
    db.prepare("INSERT OR IGNORE INTO in_box (address, at, msg) SELECT j.value, m.arrived_at, m.id FROM messages m, json_each(?2) j WHERE m.id = ?1 AND m.state = 'live'").bind(id, JSON.stringify(addresses)),
  ]);
  return (did!.meta.changes ?? 0) > 0;
}

/** Whether a message with this Message-ID left the vault: expired, erased, or deleted before the import. */
async function left(db: D1Database, claim: string): Promise<boolean> {
  const row = await db
    .prepare("SELECT 1 AS yes FROM claims c LEFT JOIN messages m ON m.id = c.msg WHERE c.mark = ?1 AND (m.id IS NULL OR m.state <> 'live') LIMIT 1")
    .bind(claim)
    .first<{ yes: number }>();
  return row !== null;
}

/** Which of the owner's addresses a message was for. */
async function reached(db: D1Database, mail: Arrival, named: string[]): Promise<string[]> {
  const address = mail.address.trim().toLowerCase();
  if (!mail.fetched || named.length === 0) return [address];
  const names = [...new Set(named.flatMap((a) => [a, a.slice(a.lastIndexOf("@") + 1)]))];
  const { results } = await db
    // an address set aside in a box is the owner's, whatever its domain
    .prepare(
      `SELECT name FROM owned WHERE kind <> 'gmail' AND name IN (SELECT value FROM json_each(?1))
       UNION SELECT address FROM boxes WHERE state = 'on' AND address IN (SELECT value FROM json_each(?1))`,
    )
    .bind(JSON.stringify(names))
    .all<{ name: string }>();
  const owned = new Set(results.map((r) => r.name));
  const found = named.filter((a) => owned.has(a) || owned.has(a.slice(a.lastIndexOf("@") + 1)));
  return found.length > 0 ? found : [address];
}

export async function putObject(bucket: R2Bucket, epoch: Epoch, id: string, parts: Part[]): Promise<void> {
  const object = await sealObject(epoch, id, parts);
  const { readable, writable } = new FixedLengthStream(object.length);
  const writer = writable.getWriter();
  const writing = async () => {
    for await (const piece of object.pieces) await writer.write(piece);
    await writer.close();
  };
  // Either one failing stops the other. Without that, a put that is refused before it reads leaves the writing
  // waiting for a reader for ever, and the sender's server without an answer.
  const stop = (e: unknown): never => {
    writer.abort(e).catch(() => {});
    throw e;
  };
  // Both must end well: a put that answered although the writing failed is not a stored message.
  const [put, wrote] = await Promise.allSettled([bucket.put(objectKey(id), readable).catch(stop), writing().catch(stop)]);
  if (put.status === "rejected") throw put.reason;
  if (wrote.status === "rejected") throw wrote.reason;
}

/** The addresses of a message that is here, with those it has now reached too. */
const BOTH = `(SELECT json_group_array(value) FROM (SELECT value FROM json_each(messages.addresses) UNION ALL
               SELECT value FROM json_each(?5) WHERE value NOT IN (SELECT value FROM json_each(messages.addresses))))`;

/** Writes the row and its place in the log, or adds an address to the row that is there. Safe to repeat and to race. */
async function writeRow(db: D1Database, row: Row): Promise<"new" | "address" | "again"> {
  const envelope = fromBase64(row.envelope);
  const ruled = row.rule ? ruledMarks(row.rule.goes, row.rule.received, row.expires) : null;
  // Every sealing is different, so a row with this envelope is the one this batch wrote.
  const results = await db.batch<{ ours: number }>([
    // A second delivery can bring a message out of its box and into the Inbox, and then it is told of too (NTF-02).
    db
      .prepare(
        `INSERT OR IGNORE INTO notices (msg, holder, at)
         SELECT messages.id, n.holder, ?2 FROM messages CROSS JOIN notified n
         WHERE messages.id = ?1 AND messages.boxed = 1 AND messages.junk IS NULL AND messages.done_at IS NULL AND messages.state = 'live' AND NOT ${allBoxed(BOTH)} AND ?3 = ?3 AND ?4 = ?4`,
      )
      .bind(row.id, row.at, 0, 0, JSON.stringify(row.addresses)),
    db
      .prepare(
        // A blocked sender's mail is stored like any other, and is in Junk (JUNK-07).
        // A ruled sender's mail is done as it arrives, and may expire sooner (RULE-01).
        `INSERT INTO messages (id, state, folder, arrived_at, size, addresses, epoch, envelope, usual_expiry, expires_at, via, junk, boxed, done_at)
         VALUES (?1, 'live', ?2, ?3, ?4, ?5, ?6, ?7, ?8, coalesce(?13, ?8), ?9,
           coalesce(?10, (SELECT 'blocked' FROM rulings WHERE what = 'block' AND mark IN (SELECT value FROM json_each(?11)) LIMIT 1)), ${allBoxed("?5")}, ?12)
         ON CONFLICT (id) DO UPDATE SET addresses = ${BOTH}, boxed = ${allBoxed(BOTH)}
           WHERE state IN ('live', 'expired') AND EXISTS (SELECT 1 FROM json_each(?5) WHERE value NOT IN (SELECT value FROM json_each(messages.addresses)))
         RETURNING envelope = ?7 AS ours`,
      )
      .bind(row.id, row.folder, row.at, row.size, JSON.stringify(row.addresses), row.epoch, envelope, row.expires, row.gmail ? "gmail" : null, row.junk ?? null, JSON.stringify(row.senders ?? []), ruled?.done ?? null, ruled?.expires ?? null),
    // changes() is the statement before: nothing written, nothing in the log.
    db.prepare("INSERT OR REPLACE INTO changes (kind, id) SELECT 'msg', ?1 WHERE changes() > 0").bind(row.id),
    // And the same once more: a notice for each device that asked, if the message is new and for the Inbox (NTF-01).
    // What a rule sent to Done is not told of (RULE-01).
    db
      .prepare(
        `INSERT OR IGNORE INTO notices (msg, holder, at)
         SELECT m.id, n.holder, ?2 FROM messages m CROSS JOIN notified n
         WHERE changes() > 0 AND m.id = ?1 AND m.folder = 'in' AND m.junk IS NULL AND m.boxed = 0 AND m.done_at IS NULL AND m.state = 'live' AND m.envelope = ?3`,
      )
      .bind(row.id, row.at, envelope),
    // What each rule caught, for the Rules page and Return (RULE-03). Only if this batch wrote it, done, and not Junk.
    ...(row.rule
      ? [db.prepare("INSERT OR IGNORE INTO ruled (mark, at, msg) SELECT ?2, arrived_at, id FROM messages WHERE id = ?1 AND envelope = ?3 AND state = 'live' AND done_at IS NOT NULL AND junk IS NULL").bind(row.id, row.rule.mark, envelope)]
      : []),
    db.prepare("INSERT OR IGNORE INTO in_box (address, at, msg) SELECT j.value, m.arrived_at, m.id FROM messages m, json_each(?2) j WHERE m.id = ?1 AND m.state IN ('live', 'expired')").bind(row.id, JSON.stringify(row.addresses)),
    ...(row.senders?.length
      ? [db.prepare("INSERT OR IGNORE INTO caught (mark, at, msg) SELECT r.mark, m.arrived_at, m.id FROM json_each(?2) j CROSS JOIN rulings r ON r.mark = j.value CROSS JOIN messages m ON m.id = ?1 WHERE r.what = 'block' AND m.junk = 'blocked' AND m.state = 'live'").bind(row.id, JSON.stringify(row.senders))]
      : []),
    db
      .prepare("INSERT OR IGNORE INTO cards (msg, at, epoch, sealed) SELECT id, arrived_at, ?3, ?4 FROM messages WHERE id = ?1 AND envelope = ?2 AND state = 'live'")
      .bind(row.id, envelope, row.epoch, fromBase64(row.card)),
    ...row.events.map((mark) => db.prepare("INSERT OR IGNORE INTO events (mark, msg) SELECT ?2, id FROM messages WHERE id = ?1 AND state IN ('live', 'expired')").bind(row.id, mark)),
    ...(row.claim ? [db.prepare("INSERT OR IGNORE INTO claims (mark, msg) VALUES (?1, ?2)").bind(row.claim, row.id)] : []),
  ]);
  const wrote = results[1]!.results[0];
  if (!wrote) return "again";
  return wrote.ours ? "new" : "address";
}

/** Writes the rows that D1 did not take at the time. A few at once: the rest wait for the next tick. */
export async function replayPending(env: Stores, limit = 50): Promise<number> {
  const { objects } = await env.MAIL.list({ prefix: "pending/", limit });
  let did = 0;
  for (const { key } of objects) {
    const note = await env.MAIL.get(key);
    if (!note) continue;
    const row = await note.json<Row>();
    // ruled mail from Gmail, whole, leaves Gmail's inbox as it would have at the time (RULE-01)
    if ((await writeRow(env.DB, row)) === "new" && row.gmail && row.rule && !row.part) await queueRuled(env.DB, row.id, Date.now()).run();
    await env.MAIL.delete(key);
    did++;
  }
  return did;
}
