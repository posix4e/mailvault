// Sending, at most once (SEND-11). The order is what makes it so:
//   1. the draft, at the version the owner sees, goes from 'draft' to 'sending'. One device wins; the others are told;
//   2. the sealed copy is stored, and only then
//   3. the message leaves, once, with nothing that tries again;
//   4. what came of it is written down.
// Stopped before 3, nothing left, and the draft comes back. Stopped after it, nobody can know: it is 'unknown' until the
// owner says (SEND-13). The same id asked for again is answered with what came of it, and sends nothing.
import { accounts, tokenFor } from "../gmail/accounts";
import { askOf, GoogleError, sendRaw, threadOf, type GmailEnv } from "../gmail/google";
import { pieceNonce, sealItem } from "../seal/item";
import { marker } from "../seal/marks";
import { currentEpoch, DAY, fromBase64, know, objectKey, partsOf, putObject, rowOf, type Stores } from "../store/ingest";
import { reachedAddresses } from "../sort/boxes";
import { knowAll } from "../sort/senders";
import { days } from "../store/prefs";
import { clearFiles, fileKey, FILES, PIECE } from "./drafts";
import { CALENDAR_TYPE, compose, headerSafe, type File, type Mailbox, type Outgoing } from "./mime";
import { SENT_HEADER } from "../derive";

/** How many in a day: a slip or a stolen phone cannot spend the domains' good name. */
export const A_DAY = 200;
/** In all three lines together (docs/SPEC.md, Limits). */
const PEOPLE = 20;
const TEXT = 512 * 1024;
/** A request never lasts this long, so what is still 'sending' then was stopped. */
const STUCK = 15 * 60_000;

export interface State {
  ok: true;
  id: string;
  state: "sending" | "sent" | "refused" | "unknown";
  code: string | null;
  /** Its copy in Sent. */
  msg: string | null;
}
export type Said = State | { ok: false; error: string; version?: number };

interface Asked extends Omit<Outgoing, "id" | "at" | "sending" | "files"> {
  id: string;
  draft: string;
  was: number;
  /** The message it answers, so that Gmail can put it in the same conversation. */
  answers: string | null;
  /** The message a list asked for to unsubscribe: whoever it goes to is no contact for it (UNS-10). */
  unsubscribe?: true;
  files: { file: string; name: string; type: string; bytes: number; key: Uint8Array<ArrayBuffer> }[];
}

const isId = (s: unknown): s is string => typeof s === "string" && /^[0-9a-f]{32}$/.test(s);
const ADDRESS = /^[^\s@<>,;"()[\]\\]{1,64}@[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+$/i;
export const isAddress = (s: unknown): s is string => typeof s === "string" && s.length <= 254 && /^[\x21-\x7e]+$/.test(s) && ADDRESS.test(s);
const isMessageId = (s: unknown): s is string => typeof s === "string" && s.length <= 500 && /^<[^\s<>]+>$/.test(s) && /^[\x21-\x7e]+$/.test(s);
const domainOf = (a: string): string => a.slice(a.lastIndexOf("@") + 1).toLowerCase();

function people(v: unknown): Mailbox[] | null {
  if (!Array.isArray(v) || v.length > 500) return null;
  const out: Mailbox[] = [];
  for (const p of v as { name?: unknown; address?: unknown }[]) {
    if (!p || !isAddress(p.address) || typeof p.name !== "string" || p.name.length > 200 || !headerSafe(p.name)) return null;
    out.push({ name: p.name, address: p.address });
  }
  return out;
}

/** Each address once, in the first place that names it. */
function once(...lists: Mailbox[][]): Mailbox[][] {
  const seen = new Set<string>();
  return lists.map((l) => l.filter((p) => !seen.has(p.address.toLowerCase()) && (seen.add(p.address.toLowerCase()), true)));
}

/** The newest that fit in a header Cloudflare takes: 2,048 bytes. */
function fitting(references: string[]): string[] {
  const out: string[] = [];
  let n = 0;
  for (const r of references.slice().reverse()) {
    n += r.length + 1;
    if (n > 1900) break;
    out.unshift(r);
  }
  return out;
}

function read(b: Record<string, unknown>): Asked | string {
  const [to, cc, bcc, from] = [people(b.to), people(b.cc), people(b.bcc), people([b.from])];
  if (!isId(b.id) || !isId(b.draft) || typeof b.was !== "number" || !Number.isSafeInteger(b.was)) return "bad-request";
  if (!from || !to || !cc || !bcc) return "address";
  const [t, c, bc] = once(to, cc, bcc) as [Mailbox[], Mailbox[], Mailbox[]];
  const n = t.length + c.length + bc.length;
  if (n === 0) return "nobody";
  if (n > PEOPLE) return "too-many-people";
  if (typeof b.subject !== "string" || b.subject.length > 998 || !headerSafe(b.subject)) return "subject";
  if (typeof b.text !== "string" || new TextEncoder().encode(b.text).length > TEXT) return "too-large";
  if (b.inReplyTo !== "" && !isMessageId(b.inReplyTo)) return "bad-request";
  if (!Array.isArray(b.references) || b.references.length > 100 || !b.references.every(isMessageId)) return "bad-request";
  if (!Array.isArray(b.files) || b.files.length > FILES.most) return "too-large";
  const files: Asked["files"] = [];
  for (const f of b.files as Record<string, unknown>[]) {
    const key = typeof f.key === "string" && /^[A-Za-z0-9+/]{43}=$/.test(f.key) ? fromBase64(f.key) : null;
    if (!isId(f.file) || !key || typeof f.name !== "string" || f.name.length === 0 || f.name.length > 200 || !headerSafe(f.name)) return "bad-request";
    if (typeof f.type !== "string" || !/^[\w!#$&^.+-]{1,60}\/[\w!#$&^.+-]{1,60}$/.test(f.type) || typeof f.bytes !== "number" || !Number.isSafeInteger(f.bytes) || f.bytes < 0) return "bad-request";
    files.push({ file: f.file, name: f.name, type: f.type, bytes: f.bytes, key });
  }
  // Only an answer, and only a calendar: it goes out under the owner's name.
  const calendar = b.calendar ?? undefined;
  if (calendar !== undefined && (typeof calendar !== "string" || calendar.length > 256 * 1024 || !/^BEGIN:VCALENDAR\r\n[\s\S]*\r\nMETHOD:REPLY\r\n[\s\S]*END:VCALENDAR\r\n$/.test(calendar))) return "bad-request";
  if (files.reduce((s, f) => s + f.bytes, 0) > FILES.bytes) return "too-large";
  if (b.unsubscribe !== undefined && typeof b.unsubscribe !== "boolean") return "bad-request";
  return {
    id: b.id, draft: b.draft, was: b.was, from: from[0]!, to: t, cc: c, bcc: bc, subject: b.subject, text: b.text,
    inReplyTo: b.inReplyTo as string, references: fitting(b.references as string[]), answers: isId(b.answers) ? b.answers : null, files,
    ...(calendar === undefined ? {} : { calendar }),
    ...(b.unsubscribe === true ? { unsubscribe: true as const } : {}),
  };
}

/** From where the owner may send as this address (SEND-06): their own domain that is set up for it, or a Gmail account. */
async function wayOf(env: GmailEnv, address: string): Promise<{ by: "cloudflare" } | { by: "gmail"; address: string; client: string } | string> {
  const gmail = (await accounts(env.DB)).find((a) => a.address === address.toLowerCase());
  if (gmail) return gmail.state === "on" ? { by: "gmail", address: gmail.address, client: gmail.client } : "reconnect";
  const d = await env.DB.prepare("SELECT sends FROM owned WHERE name = ?1 AND kind = 'domain'").bind(domainOf(address)).first<{ sends: number }>();
  return d?.sends && env.EMAIL ? { by: "cloudflare" } : "cannot-send-as";
}

/** What the owner may send as, for the editor. */
export async function senders(env: GmailEnv): Promise<{ domains: string[]; accounts: { address: string; state: string }[]; addresses: string[] }> {
  const { results } = await env.DB.prepare("SELECT name FROM owned WHERE kind = 'domain' AND sends = 1 ORDER BY name").all<{ name: string }>();
  return { domains: env.EMAIL ? results.map((r) => r.name) : [], accounts: (await accounts(env.DB)).map(({ address, state }) => ({ address, state })), addresses: await reachedAddresses(env.DB) };
}

/** `mvault sending` says so once Cloudflare keeps no text of what is sent from a domain, and takes it back (SEAL-09). */
export async function mayStart(db: D1Database, body: Record<string, unknown>): Promise<{ ok: true } | { ok: false; error: string }> {
  const name = typeof body.domain === "string" ? body.domain.trim().toLowerCase() : "";
  if (!isAddress(`a@${name}`) || typeof body.sends !== "boolean") return { ok: false, error: "bad-request" };
  await db.prepare("INSERT INTO owned (name, kind, sends) VALUES (?1, 'domain', ?2) ON CONFLICT (name) DO UPDATE SET sends = ?2 WHERE kind = 'domain'").bind(name, body.sends ? 1 : 0).run();
  return { ok: true };
}

/** A draft's file, put together and opened with the key that the draft holds. Null: not all there, or not it. */
async function fileOf(env: Stores, draft: string, f: Asked["files"][number]): Promise<File | null> {
  const key = await crypto.subtle.importKey("raw", f.key, "AES-GCM", false, ["decrypt"]);
  const bytes = new Uint8Array(f.bytes);
  const pieces = Math.max(1, Math.ceil(f.bytes / PIECE));
  for (let i = 0; i < pieces; i++) {
    const sealed = await (await env.MAIL.get(fileKey(draft, f.file, i)))?.arrayBuffer();
    if (!sealed) return null;
    try {
      const plain = new Uint8Array(await crypto.subtle.decrypt({ name: "AES-GCM", iv: pieceNonce(0, i, i === pieces - 1), additionalData: new TextEncoder().encode(`file\n${f.file}`) }, key, sealed));
      if (plain.length !== Math.min(PIECE, f.bytes - i * PIECE)) return null;
      bytes.set(plain, i * PIECE);
    } catch {
      return null;
    }
  }
  return { name: f.name, type: f.type, bytes };
}

async function stateOf(db: D1Database, id: string): Promise<State | null> {
  const r = await db.prepare("SELECT id, state, code, msg FROM sends WHERE id = ?1").bind(id).first<Omit<State, "ok">>();
  return r ? { ok: true, ...r } : null;
}

const logged = (db: D1Database, kind: "draft" | "msg", id: string) => db.prepare("INSERT OR REPLACE INTO changes (kind, id) SELECT ?1, ?2 WHERE changes() > 0").bind(kind, id);

/** It did not leave: the draft is the owner's again, and the copy that said it was sent goes. */
async function refused(db: D1Database, id: string, code: string, now: number, mine: string | null = null): Promise<void> {
  await db.batch([
    // With `mine`, only while no other call with this id has stored its copy: that one may be sending.
    db.prepare("UPDATE sends SET state = 'refused', code = ?2 WHERE id = ?1 AND state = 'sending' AND (?3 IS NULL OR msg IS NULL OR msg = ?3)").bind(id, code, mine),
    db.prepare("UPDATE drafts SET state = 'draft', version = version + 1, changed_at = ?2 WHERE state = 'sending' AND id = (SELECT draft FROM sends WHERE id = ?1 AND state = 'refused')").bind(id, now),
    db.prepare("INSERT OR REPLACE INTO changes (kind, id) SELECT 'draft', draft FROM sends WHERE id = ?1 AND changes() > 0").bind(id),
    db.prepare("UPDATE messages SET state = 'erasing' WHERE state IN ('live', 'expired') AND id = (SELECT msg FROM sends WHERE id = ?1 AND state = 'refused')").bind(id),
    db.prepare("INSERT OR REPLACE INTO changes (kind, id) SELECT 'msg', msg FROM sends WHERE id = ?1 AND changes() > 0").bind(id),
  ]);
}

/** Said by Cloudflare before it takes a message. Any other answer, or none, and it may have gone. */
const NO = /^E_(?:VALIDATION_ERROR|FIELD_MISSING|TOO_MANY_\w+|SENDER_\w+|EMAIL_SENDING_NOT_READY|RECIPIENT_\w+|ACCOUNT_SUSPENDED|CONTENT_TOO_LARGE|RATE_LIMIT_EXCEEDED|DAILY_LIMIT_EXCEEDED|HEADERS?_\w+)$/;

type Left = { how: "sent"; claim: string | null; gid: string | null } | { how: "refused"; code: string } | { how: "unknown"; code: string };

async function leave(env: GmailEnv, way: { by: "cloudflare" } | { by: "gmail"; address: string; client: string }, m: Outgoing, raw: Uint8Array<ArrayBuffer>, answers: string | null): Promise<Left> {
  if (way.by === "gmail") {
    let token: string;
    let thread: string | null = null;
    const ask = askOf(env);
    try {
      token = await tokenFor(env, way);
      const there = answers ? await env.DB.prepare("SELECT gid FROM gmail_ids WHERE msg = ?1 AND account = ?2").bind(answers, way.address).first<{ gid: string }>() : null;
      if (there) thread = await threadOf(ask, token, there.gid);
    } catch (e) {
      return { how: "refused", code: e instanceof GoogleError && e.how === "refused" ? "reconnect" : "later" };
    }
    try {
      return { how: "sent", claim: null, gid: await sendRaw(ask, token, raw, thread) };
    } catch (e) {
      return e instanceof GoogleError && e.how === "refused" ? { how: "refused", code: e.code } : { how: "unknown", code: "no-answer" };
    }
  }
  const at = (p: Mailbox) => (p.name.trim() ? { name: p.name.trim(), email: p.address } : p.address);
  const list = (ps: Mailbox[]) => (ps.length ? ps.map(at) : undefined);
  try {
    const { messageId } = await env.EMAIL!.send({
      from: at(m.from), to: list(m.to), cc: list(m.cc), bcc: list(m.bcc), subject: m.subject, text: m.text,
      ...(m.files.length || m.calendar
        ? { attachments: [...m.files, ...(m.calendar ? [{ name: "invite.ics", type: CALENDAR_TYPE, bytes: new TextEncoder().encode(m.calendar) }] : [])].map((f) => ({ filename: f.name, type: f.type, content: f.bytes, disposition: "attachment" as const })) }
        : {}),
      headers: { [SENT_HEADER]: m.sending, ...(m.inReplyTo ? { "In-Reply-To": m.inReplyTo } : {}), ...(m.references.length ? { References: m.references.join(" ") } : {}) },
    } as Parameters<SendEmail["send"]>[0]);
    return { how: "sent", claim: typeof messageId === "string" ? messageId : null, gid: null };
  } catch (e) {
    const code = String((e as { code?: unknown } | null)?.code ?? "");
    return NO.test(code) ? { how: "refused", code } : { how: "unknown", code: /^E_[A-Z_]{1,40}$/.test(code) ? code : "no-answer" };
  }
}

export async function send(env: GmailEnv, body: Record<string, unknown>, now: number): Promise<Said> {
  const m = read(body);
  if (typeof m === "string") return { ok: false, error: m };
  const before = await stateOf(env.DB, m.id);
  // Claimed, and no copy yet: the call that claimed it was stopped, or is at it now. This one goes on, and whichever
  // stores its copy first is the one that sends.
  if (before && !(before.state === "sending" && !before.msg)) return before;
  const way = await wayOf(env, m.from.address);
  if (typeof way === "string") return { ok: false, error: way };
  const files: File[] = [];
  for (const f of m.files) {
    const got = await fileOf(env, m.draft, f);
    if (!got) return { ok: false, error: "file-missing" };
    files.push(got);
  }
  const sending = m.id;
  // A Message-ID for each call, so that two calls' copies are never one message.
  const out: Outgoing = { ...m, id: `${crypto.randomUUID()}@${domainOf(m.from.address)}`, sending, at: now, files };
  const raw = compose(out);
  // All that can fail on its own account before anything is claimed.
  const [marks, epoch] = [await marker(env.MARK_SECRET), await currentEpoch(env.DB)];
  const k = await know(marks, raw);

  await env.DB.batch([
    env.DB.prepare(
      `UPDATE drafts SET state = 'sending', changed_at = ?2, owners = 1 WHERE id = ?1 AND state = 'draft' AND version = ?3
       AND (SELECT count(*) FROM sends WHERE at > ?4 AND state <> 'refused') < ${A_DAY} AND NOT EXISTS (SELECT 1 FROM sends WHERE id = ?5)`,
    ).bind(m.draft, now, m.was, now - DAY, m.id),
    env.DB.prepare("INSERT INTO sends (id, draft, state, at) SELECT ?1, ?2, 'sending', ?3 WHERE changes() > 0").bind(m.id, m.draft, now),
    logged(env.DB, "draft", m.draft),
  ]);
  const claimed = await stateOf(env.DB, m.id);
  if (!claimed) {
    const d = await env.DB.prepare("SELECT state, version FROM drafts WHERE id = ?1").bind(m.draft).first<{ state: string; version: number }>();
    if (!d) return { ok: false, error: "unknown" };
    if (d.state !== "draft") return { ok: false, error: "already" };
    return d.version === m.was ? { ok: false, error: "wait" } : { ok: false, error: "changed", version: d.version };
  }
  if (claimed.state !== "sending" || claimed.msg) return claimed;

  const stored = (what: string) => `${what} WHERE EXISTS (SELECT 1 FROM sends WHERE id = ?1 AND msg = ?2)`;
  try {
    const row = await rowOf(marks, epoch, k, { raw, address: m.from.address.toLowerCase(), folder: "sent", at: now }, [m.from.address.toLowerCase()], now + (await days(env.DB)) * DAY);
    await putObject(env.MAIL, epoch, k.id, partsOf(k, raw));
    const [mine] = await env.DB.batch([
      // Whoever writes this line is the one that sends. A second call finds it written and stops.
      env.DB.prepare("UPDATE sends SET msg = ?2 WHERE id = ?1 AND state = 'sending' AND msg IS NULL").bind(m.id, k.id),
      env.DB.prepare(
        `INSERT OR IGNORE INTO messages (id, state, folder, arrived_at, size, addresses, epoch, envelope, usual_expiry, expires_at)
         SELECT ?1, 'live', 'sent', ?2, ?3, ?4, ?5, ?6, ?7, ?7 WHERE changes() > 0`,
      ).bind(row.id, row.at, row.size, JSON.stringify(row.addresses), row.epoch, fromBase64(row.envelope), row.expires),
      logged(env.DB, "msg", k.id),
      env.DB.prepare(stored("INSERT OR IGNORE INTO cards (msg, at, epoch, sealed) SELECT ?2, ?3, ?4, ?5")).bind(m.id, k.id, now, row.epoch, fromBase64(row.card)),
      env.DB.prepare(stored("INSERT OR IGNORE INTO claims (mark, msg) SELECT ?3, ?2")).bind(m.id, k.id, row.claim),
      env.DB.prepare(stored("INSERT OR IGNORE INTO echoes (mark, msg) SELECT ?3, ?2")).bind(m.id, k.id, await marks.echo(k.derived.echo!)),
    ]);
    if (!mine!.meta.changes) {
      await env.MAIL.delete(objectKey(k.id));
      return (await stateOf(env.DB, m.id))!;
    }
  } catch {
    // No copy, or no word of it: nothing leaves. If the batch was done after all, the row says so, and the copy goes.
    await refused(env.DB, m.id, "not-stored", now, k.id).catch(() => {});
    return (await stateOf(env.DB, m.id)) ?? { ok: false, error: "unavailable" };
  }

  const left = await leave(env, way, out, raw, m.answers);
  console.log(JSON.stringify({ event: "sent", by: way.by, how: left.how, ...(left.how === "sent" ? {} : { code: left.code }) }));
  // It has left or it has not; only the writing down can be tried again.
  for (let i = 0; i < 3; i++) {
    try {
      if (left.how === "refused") await refused(env.DB, m.id, left.code, now);
      else if (left.how === "unknown") {
        await env.DB.batch([env.DB.prepare("UPDATE sends SET state = 'unknown', code = ?2 WHERE id = ?1 AND state = 'sending'").bind(m.id, left.code), logged(env.DB, "draft", m.draft)]);
      } else {
        // The Message-ID that went out, for a later reply to this message: it is Cloudflare's, not ours.
        const wire = left.claim && isMessageId(left.claim.startsWith("<") ? left.claim : `<${left.claim}>`) ? `<${left.claim.replace(/^<|>$/g, "")}>` : null;
        const envelope = wire ? await sealItem(epoch, "envelope", k.id, new TextEncoder().encode(JSON.stringify({ ...k.derived.envelope, messageId: wire }))) : null;
        await env.DB.batch([
          ...gone(env.DB, m.id, now),
          ...(envelope ? [env.DB.prepare("UPDATE messages SET envelope = ?2 WHERE id = ?1 AND state = 'live' AND epoch = ?3").bind(k.id, envelope, epoch.epoch), logged(env.DB, "msg", k.id)] : []),
          ...(wire ? [env.DB.prepare("INSERT OR IGNORE INTO claims (mark, msg) VALUES (?1, ?2)").bind(await marks.claim(wire.slice(1, -1).toLowerCase()), k.id)] : []),
          ...(way.by === "gmail" && left.gid ? [env.DB.prepare("INSERT OR IGNORE INTO gmail_ids (account, gid, msg) VALUES (?1, ?2, ?3)").bind(way.address, left.gid, k.id)] : []),
        ]);
        await clearFiles(env, m.draft).catch(() => {});
        // whoever the owner writes to is someone they know (JUNK-10), but not a list they asked to leave (UNS-10)
        const people = m.unsubscribe ? [] : [...k.derived.envelope.to, ...k.derived.envelope.cc].map((p) => p.address);
        const knowing = await knowAll(env, people, now).catch(() => []);
        if (knowing.length) await env.DB.batch(knowing).catch(() => {});
      }
      break;
    } catch {
      console.log(JSON.stringify({ event: "send-unrecorded", tries: i + 1 }));
    }
  }
  return (await stateOf(env.DB, m.id))!;
}

/** It was sent: the draft goes, everywhere. */
const gone = (db: D1Database, id: string, now: number): D1PreparedStatement[] => [
  db.prepare("UPDATE sends SET state = 'sent', code = NULL WHERE id = ?1 AND state IN ('sending', 'unknown')").bind(id),
  db.prepare("UPDATE drafts SET state = 'gone', sealed = NULL, epoch = NULL, version = version + 1, changed_at = ?2 WHERE state = 'sending' AND id = (SELECT draft FROM sends WHERE id = ?1 AND state = 'sent')").bind(id, now),
  db.prepare("INSERT OR REPLACE INTO changes (kind, id) SELECT 'draft', draft FROM sends WHERE id = ?1 AND changes() > 0").bind(id),
];

/** The owner says what came of a message that nobody knows of: it was sent, or it is theirs to send again (SEND-13). */
export async function settleOne(env: Stores, body: Record<string, unknown>, now: number): Promise<Said> {
  if (!isId(body.id) || typeof body.sent !== "boolean") return { ok: false, error: "bad-request" };
  const s = await stateOf(env.DB, body.id);
  if (!s) return { ok: false, error: "unknown" };
  if (s.state === "unknown") {
    if (body.sent) await env.DB.batch(gone(env.DB, s.id, now));
    else {
      await env.DB.prepare("UPDATE sends SET state = 'sending' WHERE id = ?1 AND state = 'unknown'").bind(s.id).run();
      await refused(env.DB, s.id, "again", now);
    }
  }
  return (await stateOf(env.DB, body.id))!;
}

/** What was stopped on the way. Without a copy nothing had left; with one it may have. Also the files of drafts that are gone. */
export async function settleStuck(env: Stores, now: number): Promise<number> {
  const { results } = await env.DB.prepare("SELECT id, draft, msg FROM sends INDEXED BY sends_open WHERE state = 'sending' AND at < ?1 LIMIT 50").bind(now - STUCK).all<{ id: string; draft: string; msg: string | null }>();
  for (const s of results) {
    if (s.msg) await env.DB.batch([env.DB.prepare("UPDATE sends SET state = 'unknown', code = 'stopped' WHERE id = ?1 AND state = 'sending'").bind(s.id), logged(env.DB, "draft", s.draft)]);
    else await refused(env.DB, s.id, "stopped", now);
  }
  const left = await env.DB.prepare("SELECT DISTINCT f.draft FROM draft_files f LEFT JOIN drafts d ON d.id = f.draft WHERE d.id IS NULL OR d.state = 'gone' LIMIT 20").all<{ draft: string }>();
  for (const { draft } of left.results) await clearFiles(env, draft);
  return results.length + left.results.length;
}
