// Drafts: sealed by the device that wrote them, so the vault knows only that there is one, which version, and whose it
// is. The files are sealed too, under a key that only the draft itself says (SEND-03).
import type { Caller } from "../keys/holders";
import { currentEpoch, DAY, fromBase64, toBase64, type Stores } from "../store/ingest";

/** Of one draft: sealed text of half a MiB, its people and what it answers. In base64 it has to fit a request. */
const LARGEST = 760_000;
export const PIECE = 900_000;
export const FILES = { most: 10, bytes: 3 * 1024 * 1024 };
/** Drafts from one assistant in a day (docs/SPEC.md, Limits). */
const A_DAY = 50;

export interface DraftItem {
  seq?: number;
  kind: "draft";
  id: string;
  state: "draft" | "sending" | "gone";
  version: number;
  changed: number;
  epoch?: number;
  sealed?: string;
  by?: string;
  /** What came of sending it last, when that is not done and settled. */
  send?: { id: string; state: string; code: string | null };
}

type Answer = { ok: true; version: number } | { ok: false; error: string; version?: number };

const isId = (s: unknown): s is string => typeof s === "string" && /^[0-9a-f]{32}$/.test(s);
const isVersion = (n: unknown): n is number => typeof n === "number" && Number.isSafeInteger(n) && n >= 0;
export const fileKey = (draft: string, file: string, piece: number): string => `f/${draft}/${file}/${piece}`;

export const DRAFT_COLUMNS = `d.id, d.state, d.version, d.changed_at, d.epoch, d.sealed, d.made_by,
  (SELECT s.id || ' ' || s.state || ' ' || coalesce(s.code, '') FROM sends s WHERE s.draft = d.id ORDER BY s.at DESC LIMIT 1) AS send`;
export interface DraftRow {
  id: string;
  state: "draft" | "sending" | "gone";
  version: number;
  changed_at: number;
  epoch: number | null;
  sealed: number[] | null;
  made_by: string;
  send: string | null;
}

export function draftOf(r: DraftRow): DraftItem {
  const base = { kind: "draft" as const, id: r.id, state: r.state, version: r.version, changed: r.changed_at };
  if (r.state === "gone") return base;
  const [id, state, code] = (r.send ?? "").split(" ");
  return { ...base, epoch: r.epoch!, sealed: toBase64(new Uint8Array(r.sealed ?? [])), by: r.made_by, ...(id && state !== "sent" ? { send: { id, state: state!, code: code || null } } : {}) };
}

export async function drafts(db: D1Database): Promise<DraftItem[]> {
  const { results } = await db.prepare(`SELECT ${DRAFT_COLUMNS} FROM drafts d INDEXED BY drafts_open WHERE d.state <> 'gone' ORDER BY d.changed_at DESC LIMIT 500`).all<DraftRow>();
  return results.map(draftOf);
}

/** Whether this caller may change it: the owner any, an assistant its own that the owner has not touched (CLI-04). */
const mayChange = `(?A = 0 OR (made_by = ?W AND owners = 0))`;

/** A draft made, or changed from the version the writer had. `changed`: it is another by now, and the writer keeps its own
    as a draft beside it (SEND-04). */
export async function save(env: Stores, who: Caller, body: Record<string, unknown>, now: number): Promise<Answer> {
  const { id, was, epoch, sealed } = body;
  if (!isId(id) || !isVersion(was) || typeof sealed !== "string" || sealed.length > LARGEST * 1.4 || !/^[A-Za-z0-9+/]+=*$/.test(sealed)) return { ok: false, error: "bad-request" };
  if (epoch !== (await currentEpoch(env.DB)).epoch) return { ok: false, error: "raced" };
  const assistant = who.kind === "assistant";
  const bytes = fromBase64(sealed);
  if (was === 0) {
    if (assistant) {
      const { n } = (await env.DB.prepare("SELECT count(*) AS n FROM drafts WHERE made_by = ?1 AND made_at > ?2").bind(who.id, now - DAY).first<{ n: number }>())!;
      const again = await env.DB.prepare("SELECT 1 FROM drafts WHERE id = ?1 AND made_by = ?2").bind(id, who.id).first();
      if (n >= A_DAY && !again) return { ok: false, error: "wait" };
    }
    await env.DB.batch([
      env.DB.prepare(
        `INSERT INTO drafts (id, state, version, changed_at, epoch, sealed, made_by, made_at, owners) VALUES (?1, 'draft', 1, ?2, ?3, ?4, ?5, ?2, ?6) ON CONFLICT (id) DO NOTHING`,
      ).bind(id, now, epoch, bytes, who.id, assistant ? 0 : 1),
      env.DB.prepare("INSERT OR REPLACE INTO changes (kind, id) SELECT 'draft', ?1 WHERE changes() > 0").bind(id),
    ]);
  } else {
    await env.DB.batch([
      env.DB.prepare(
        `UPDATE drafts SET version = version + 1, changed_at = ?2, epoch = ?3, sealed = ?4, owners = max(owners, ?5)
         WHERE id = ?1 AND state = 'draft' AND version = ?6 AND ${mayChange.replace("?A", "?7").replace("?W", "?8")}`,
      ).bind(id, now, epoch, bytes, assistant ? 0 : 1, was, assistant ? 1 : 0, who.id),
      env.DB.prepare("INSERT OR REPLACE INTO changes (kind, id) SELECT 'draft', ?1 WHERE changes() > 0").bind(id),
    ]);
  }
  // Read back, so that a repeat whose first answer was lost is told the same: what is there is what was sent.
  const r = await env.DB.prepare("SELECT version, state, made_by, owners, sealed = ?2 AS same FROM drafts WHERE id = ?1").bind(id, bytes).first<{ version: number; state: string; made_by: string; owners: number; same: number }>();
  if (!r) return { ok: false, error: "unknown" };
  if (r.same && r.version === was + 1) return { ok: true, version: r.version };
  if (assistant && (r.made_by !== who.id || r.owners)) return { ok: false, error: "not-yours" };
  return { ok: false, error: r.state === "gone" ? "gone" : "changed", version: r.version };
}

/** Takes a draft away, with its files. Nothing of it stays but that there was one. */
export async function drop(env: Stores, who: Caller, body: Record<string, unknown>, now: number): Promise<Answer> {
  const { id, was } = body;
  if (!isId(id) || !isVersion(was)) return { ok: false, error: "bad-request" };
  const assistant = who.kind === "assistant";
  await env.DB.batch([
    env.DB.prepare(
      `UPDATE drafts SET state = 'gone', sealed = NULL, epoch = NULL, version = version + 1, changed_at = ?2
       WHERE id = ?1 AND state = 'draft' AND version = ?3 AND ${mayChange.replace("?A", "?4").replace("?W", "?5")}`,
    ).bind(id, now, was, assistant ? 1 : 0, who.id),
    env.DB.prepare("INSERT OR REPLACE INTO changes (kind, id) SELECT 'draft', ?1 WHERE changes() > 0").bind(id),
  ]);
  const r = await env.DB.prepare("SELECT version, state, made_by, owners FROM drafts WHERE id = ?1").bind(id).first<{ version: number; state: string; made_by: string; owners: number }>();
  if (!r) return { ok: false, error: "unknown" };
  if (r.state === "gone") {
    await clearFiles(env, id);
    return { ok: true, version: r.version };
  }
  return { ok: false, error: assistant && (r.made_by !== who.id || r.owners) ? "not-yours" : "changed", version: r.version };
}

export async function clearFiles(env: Stores, draft: string): Promise<void> {
  const { results } = await env.DB.prepare("SELECT file, piece FROM draft_files WHERE draft = ?1").bind(draft).all<{ file: string; piece: number }>();
  if (results.length === 0) return;
  await env.MAIL.delete(results.map((r) => fileKey(draft, r.file, r.piece)));
  await env.DB.prepare("DELETE FROM draft_files WHERE draft = ?1").bind(draft).run();
}

/** One sealed piece of a file. The vault cannot tell what is in it; it only holds all of them to the limit. */
export async function putFile(env: Stores, who: Caller, q: URLSearchParams, body: ReadableStream<Uint8Array> | null): Promise<{ ok: true } | { ok: false; error: string }> {
  const [draft, file, piece] = [q.get("draft"), q.get("file"), Number(q.get("piece"))];
  if (!isId(draft) || !isId(file) || !Number.isSafeInteger(piece) || piece < 0 || piece > 9 || !body) return { ok: false, error: "bad-request" };
  const d = await env.DB.prepare("SELECT state, made_by, owners FROM drafts WHERE id = ?1").bind(draft).first<{ state: string; made_by: string; owners: number }>();
  if (!d || d.state !== "draft") return { ok: false, error: "unknown" };
  if (who.kind === "assistant" && (d.made_by !== who.id || d.owners)) return { ok: false, error: "not-yours" };
  let n = 0;
  const bounded = body.pipeThrough(new TransformStream<Uint8Array, Uint8Array>({ transform: (c, to) => ((n += c.length) > PIECE + 16 ? to.terminate() : to.enqueue(c)) }));
  const bytes = new Uint8Array(await new Response(bounded).arrayBuffer());
  if (n > PIECE + 16) return { ok: false, error: "too-large" };
  if (bytes.length === 0 || bytes.length > PIECE + 16) return { ok: false, error: "too-large" };
  const { held, files } = (await env.DB.prepare("SELECT coalesce(sum(bytes), 0) AS held, count(DISTINCT file) AS files FROM draft_files WHERE draft = ?1 AND NOT (file = ?2 AND piece = ?3)").bind(draft, file, piece).first<{ held: number; files: number }>())!;
  // 16 bytes of each piece are its seal. A file taken out of the draft may still be here until the next saving.
  if (held + bytes.length > 2 * FILES.bytes || files > 2 * FILES.most) return { ok: false, error: "too-large" };
  await env.MAIL.put(fileKey(draft, file, piece), bytes);
  await env.DB.prepare("INSERT OR REPLACE INTO draft_files (draft, file, piece, bytes) VALUES (?1, ?2, ?3, ?4)").bind(draft, file, piece, bytes.length).run();
  return { ok: true };
}

/** A file was taken out of the draft. */
export async function dropFile(env: Stores, who: Caller, body: Record<string, unknown>): Promise<{ ok: true } | { ok: false; error: string }> {
  const { draft, file } = body;
  if (!isId(draft) || !isId(file)) return { ok: false, error: "bad-request" };
  const d = await env.DB.prepare("SELECT made_by, owners FROM drafts WHERE id = ?1").bind(draft).first<{ made_by: string; owners: number }>();
  if (!d) return { ok: false, error: "unknown" };
  if (who.kind === "assistant" && (d.made_by !== who.id || d.owners)) return { ok: false, error: "not-yours" };
  const { results } = await env.DB.prepare("SELECT piece FROM draft_files WHERE draft = ?1 AND file = ?2").bind(draft, file).all<{ piece: number }>();
  await env.MAIL.delete(results.map((r) => fileKey(draft, file, r.piece)));
  await env.DB.prepare("DELETE FROM draft_files WHERE draft = ?1 AND file = ?2").bind(draft, file).run();
  return { ok: true };
}

export async function getFile(env: Stores, q: URLSearchParams): Promise<Response | null> {
  const [draft, file, piece] = [q.get("draft"), q.get("file"), Number(q.get("piece"))];
  if (!isId(draft) || !isId(file) || !Number.isSafeInteger(piece) || piece < 0 || piece > 9) return null;
  const o = await env.MAIL.get(fileKey(draft, file, piece));
  return o ? new Response(o.body, { headers: { "content-type": "application/octet-stream", "cache-control": "no-store", "content-length": String(o.size) } }) : null;
}
