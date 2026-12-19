// Google, as the vault asks it: OAuth's token endpoint and the few Gmail calls used. The outside `fetch` is a parameter
// so a test stands in for Google (test/support/google.ts). What goes wrong is a code, never Google's words, which can
// quote an address (SEAL-07).
import type { Stores } from "../store/ingest";

export const TOKEN = "https://oauth2.googleapis.com/token";
export const AUTH = "https://accounts.google.com/o/oauth2/v2/auth";
export const REVOKE = "https://oauth2.googleapis.com/revoke";
export const GMAIL = "https://gmail.googleapis.com/gmail/v1/users/me";
const UPLOAD = "https://gmail.googleapis.com/upload/gmail/v1/users/me";
/** Read, and later archive, report spam and move to the Trash and out: `gmail.modify` is the narrowest scope that covers
    them. It cannot delete anything outright. docs/VAULT.md, "Gmail". */
export const SCOPE = "https://www.googleapis.com/auth/gmail.modify";

export type Ask = (url: string, init: RequestInit) => Promise<Response>;

export interface GmailEnv extends Stores {
  /** At least 32 characters: what the accounts' credentials are sealed under. Losing it means connecting again. */
  GMAIL_SECRET?: string;
  /** A stand-in for Google, for tests. The Worker leaves it out and asks Google itself. */
  GOOGLE?: Ask;
}

export const askOf = (env: GmailEnv): Ask => env.GOOGLE ?? ((url, init) => fetch(url, init));

/** `refused`: Google will not take this credential again until the owner reconnects. `later`: not now, try again.
    `gone`: Gmail has no such message. */
export class GoogleError extends Error {
  constructor(readonly how: "refused" | "later" | "gone", readonly code: string) {
    super(code);
  }
}

/** The history id is older than what Gmail keeps (about a week): the gap must be found another way (GML-03). */
export class TooOld extends Error {}

/** How many requests a run may still make: Workers allow a bounded number of subrequests in one invocation. */
export class Budget {
  constructor(public requests: number, public bytes = Infinity, readonly until = Infinity) {}
  get spent(): boolean {
    return this.requests <= 0 || this.bytes <= 0 || Date.now() >= this.until;
  }
}

async function call(ask: Ask, url: string, init: RequestInit, budget?: Budget, wait = 20_000): Promise<Response> {
  if (budget) {
    if (budget.requests <= 0) throw new GoogleError("later", "budget");
    budget.requests--;
  }
  try {
    return await ask(url, { ...init, signal: AbortSignal.timeout(wait) });
  } catch {
    throw new GoogleError("later", "network");
  }
}

const form = (fields: Record<string, string>): RequestInit => ({
  method: "POST",
  headers: { "content-type": "application/x-www-form-urlencoded" },
  body: new URLSearchParams(fields).toString(),
});

/** What Google says about a token request that failed. Its `error` is an enum, so it may be kept as the code. */
async function tokenFailure(r: Response): Promise<GoogleError> {
  const error = String(((await r.json().catch(() => ({}))) as { error?: unknown }).error ?? "");
  const code = /^[a-z_]{1,40}$/.test(error) ? error : `http_${r.status}`;
  // A refused grant or client is the owner's to mend; a 5xx or 429 is Google's own trouble and passes.
  if ((r.status === 400 || r.status === 401) && ["invalid_grant", "invalid_client", "unauthorized_client"].includes(error)) return new GoogleError("refused", code);
  return new GoogleError("later", code);
}

export interface Grant {
  refresh: string;
  access: string;
}

/** Trades the code that Google gave `mvault` (or the phone) for a refresh token, with the PKCE verifier. */
export async function exchange(ask: Ask, c: { client: string; secret: string; code: string; verifier: string; redirect: string }): Promise<Grant> {
  const r = await call(ask, TOKEN, form({ grant_type: "authorization_code", client_id: c.client, client_secret: c.secret, code: c.code, code_verifier: c.verifier, redirect_uri: c.redirect }));
  if (!r.ok) throw await tokenFailure(r);
  const body = (await r.json().catch(() => ({}))) as { refresh_token?: unknown; access_token?: unknown; scope?: unknown };
  if (typeof body.access_token !== "string") throw new GoogleError("later", "no_access_token");
  if (typeof body.refresh_token !== "string") throw new GoogleError("refused", "no_refresh_token");
  if (typeof body.scope === "string" && !body.scope.split(" ").includes(SCOPE)) throw new GoogleError("refused", "scope");
  return { refresh: body.refresh_token, access: body.access_token };
}

/** A token for the next hour. Not kept: a run asks once for each account, and that is cheap. */
export async function accessToken(ask: Ask, c: { client: string; secret: string; refresh: string }, budget?: Budget): Promise<string> {
  const r = await call(ask, TOKEN, form({ grant_type: "refresh_token", client_id: c.client, client_secret: c.secret, refresh_token: c.refresh }), budget);
  if (!r.ok) throw await tokenFailure(r);
  const body = (await r.json().catch(() => ({}))) as { access_token?: unknown };
  if (typeof body.access_token !== "string") throw new GoogleError("later", "no_access_token");
  return body.access_token;
}

/** Ends the grant at Google. True when Google has no such grant now, whether or not it had one. */
export async function revoke(ask: Ask, token: string): Promise<boolean> {
  try {
    const r = await call(ask, REVOKE, form({ token }));
    await r.body?.cancel().catch(() => {});
    return r.ok || r.status === 400;
  } catch {
    return false;
  }
}

async function gmail(ask: Ask, token: string, path: string, budget?: Budget, init: RequestInit = {}, wait?: number): Promise<Response> {
  const r = await call(ask, `${GMAIL}${path}`, { ...init, headers: { authorization: `Bearer ${token}`, ...(init.headers as Record<string, string> | undefined) } }, budget, wait);
  if (r.ok) return r;
  throw failure(r.status, r.status === 403 ? await r.text().catch(() => "") : (await r.body?.cancel().catch(() => {}), ""));
}

/** What a refused answer means, by its status and, for a 403, whether it names the scope. Never Google's words. */
function failure(status: number, text: string): GoogleError {
  if (status === 403 && /insufficientPermissions|ACCESS_TOKEN_SCOPE_INSUFFICIENT/.test(text)) return new GoogleError("refused", "scope");
  if (status === 404) return new GoogleError("gone", "http_404");
  return new GoogleError("later", `http_${status}`);
}

const json = async <T>(r: Response): Promise<T> => {
  try {
    return (await r.json()) as T;
  } catch {
    throw new GoogleError("later", "unreadable");
  }
};

/** Whose account the token is for, and where its history stands now. */
export async function profile(ask: Ask, token: string, budget?: Budget): Promise<{ address: string; history: string }> {
  const p = await json<{ emailAddress?: unknown; historyId?: unknown }>(await gmail(ask, token, "/profile", budget));
  if (typeof p.emailAddress !== "string" || typeof p.historyId !== "string") throw new GoogleError("later", "unreadable");
  return { address: p.emailAddress.trim().toLowerCase(), history: p.historyId };
}

export interface Added {
  gid: string;
  labels: string[] | null;
}

/** One page of what was added since `start`. `last` is the newest history record on the page, `now` the mailbox's own
    id, which is the same on every page and so may be taken only once the last page is read. */
export async function historyPage(ask: Ask, token: string, start: string, page: string | null, budget?: Budget): Promise<{ added: Added[]; last: string | null; now: string | null; next: string | null }> {
  const q = new URLSearchParams({ startHistoryId: start, historyTypes: "messageAdded", maxResults: "500" });
  if (page) q.set("pageToken", page);
  let r: Response;
  try {
    r = await gmail(ask, token, `/history?${q}`, budget);
  } catch (e) {
    if (e instanceof GoogleError && e.how === "gone") throw new TooOld();
    throw e;
  }
  const body = await json<{ history?: { id?: unknown; messagesAdded?: { message?: { id?: unknown; labelIds?: unknown } }[] }[]; historyId?: unknown; nextPageToken?: unknown }>(r);
  const added: Added[] = [];
  let last: string | null = null;
  for (const h of body.history ?? []) {
    if (typeof h.id === "string") last = h.id;
    for (const m of h.messagesAdded ?? []) {
      if (typeof m.message?.id === "string") added.push({ gid: m.message.id, labels: Array.isArray(m.message.labelIds) ? (m.message.labelIds as string[]) : null });
    }
  }
  return { added, last, now: typeof body.historyId === "string" ? body.historyId : null, next: typeof body.nextPageToken === "string" ? body.nextPageToken : null };
}

/** One page of the mailbox's messages since a time, Spam and Trash included, newest first. */
export async function listSince(ask: Ask, token: string, since: number, page: string | null, budget?: Budget): Promise<{ gids: string[]; next: string | null }> {
  const q = new URLSearchParams({ q: `after:${Math.floor(since / 1000)}`, includeSpamTrash: "true", maxResults: "500" });
  if (page) q.set("pageToken", page);
  const body = await json<{ messages?: { id?: unknown }[]; nextPageToken?: unknown }>(await gmail(ask, token, `/messages?${q}`, budget));
  return { gids: (body.messages ?? []).flatMap((m) => (typeof m.id === "string" ? [m.id] : [])), next: typeof body.nextPageToken === "string" ? body.nextPageToken : null };
}

export interface Facts {
  labels: string[];
  size: number;
  at: number;
}

const path = (gid: string) => `/messages/${encodeURIComponent(gid)}`;

/** A message's labels, size and date, without the message. */
export async function facts(ask: Ask, token: string, gid: string, budget?: Budget): Promise<Facts> {
  const m = await json<{ labelIds?: unknown; sizeEstimate?: unknown; internalDate?: unknown }>(
    await gmail(ask, token, `${path(gid)}?format=minimal&fields=labelIds,sizeEstimate,internalDate`, budget),
  );
  const at = Number(m.internalDate);
  return { labels: Array.isArray(m.labelIds) ? (m.labelIds as string[]) : [], size: Number(m.sizeEstimate) || 0, at: Number.isSafeInteger(at) && at > 0 ? at : 0 };
}

/** The message as it was sent. The answer is read as text and decoded a piece at a time, so that the Worker holds the
    text and the bytes and not three copies besides. */
export async function rawOf(ask: Ask, token: string, gid: string, budget?: Budget): Promise<Uint8Array> {
  const text = await (await gmail(ask, token, `${path(gid)}?format=raw&fields=raw&prettyPrint=false`, budget, {}, 60_000)).text();
  const at = /"raw"\s*:\s*"/.exec(text);
  const end = at ? text.indexOf('"', at.index + at[0].length) : -1;
  if (!at || end < 0) throw new GoogleError("later", "unreadable");
  return fromBase64Url(text, at.index + at[0].length, end);
}

/** Only its headers, for a message too large to fetch whole (LST-16). */
export async function headersOf(ask: Ask, token: string, gid: string, budget?: Budget): Promise<Uint8Array> {
  const m = await json<{ payload?: { headers?: { name?: unknown; value?: unknown }[] } }>(await gmail(ask, token, `${path(gid)}?format=metadata&fields=payload/headers`, budget));
  const lines = (m.payload?.headers ?? []).flatMap((h) => (typeof h.name === "string" && typeof h.value === "string" ? [`${h.name}: ${h.value.replace(/[\r\n]+/g, " ")}`] : []));
  return new TextEncoder().encode(`${lines.join("\r\n")}\r\n\r\n`);
}

/** Labels on and off one message. Doing it twice is the same as once. */
export async function relabel(ask: Ask, token: string, gid: string, change: { add?: string[]; remove?: string[] }, budget?: Budget): Promise<void> {
  const r = await gmail(ask, token, `${path(gid)}/modify`, budget, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ addLabelIds: change.add ?? [], removeLabelIds: change.remove ?? [] }),
  });
  await r.body?.cancel().catch(() => {});
}

/** Gmail's HTTP batch: several calls in one request, each answered alone (GML-15). */
export const BATCH = "https://gmail.googleapis.com/batch/gmail/v1";
/** The most calls one batch may carry. */
export const BATCH_MOST = 100;
/** The most ids one `batchModify` may carry. */
export const MODIFY_MOST = 1000;

/** One call's answer in a batch: what it said, or what went wrong with it alone. */
export type Part<T> = T | GoogleError;

/** Sends up to 100 calls as one request. A refused or unreadable whole is thrown; each part's own failure is its answer. */
async function batch(ask: Ask, token: string, calls: { method: "GET" | "POST"; path: string }[], budget?: Budget): Promise<Part<string>[]> {
  if (calls.length === 0) return [];
  if (calls.length > BATCH_MOST) throw new RangeError("batch");
  const b = `mailvault_${crypto.randomUUID().replace(/-/g, "")}`;
  const body = calls.map((c, i) => `--${b}\r\nContent-Type: application/http\r\nContent-ID: <item${i}>\r\n\r\n${c.method} /gmail/v1/users/me${c.path}\r\n\r\n`).join("") + `--${b}--\r\n`;
  const r = await call(ask, BATCH, { method: "POST", headers: { authorization: `Bearer ${token}`, "content-type": `multipart/mixed; boundary=${b}` }, body }, budget);
  if (!r.ok) throw failure(r.status, r.status === 403 ? await r.text().catch(() => "") : (await r.body?.cancel().catch(() => {}), ""));
  const boundary = /boundary="?([^";]+)"?/.exec(r.headers.get("content-type") ?? "")?.[1];
  // Read as bytes: a multipart answer is text, though its type does not say so.
  const text = await r.arrayBuffer().then((b) => new TextDecoder().decode(b)).catch(() => null);
  if (!boundary || text === null) throw new GoogleError("later", "unreadable");
  const answers = new Map<number, Part<string>>();
  for (const part of text.split(`--${boundary}`).slice(1)) {
    const id = /content-id:\s*<?response-item(\d+)>?/i.exec(part);
    const status = /^HTTP\/[\d.]+\s+(\d{3})/m.exec(part);
    if (!id || !status) continue;
    const rest = part.slice(status.index);
    const gap = /\r?\n\r?\n/.exec(rest);
    const inner = gap ? rest.slice(gap.index + gap[0].length).trimEnd() : "";
    const code = Number(status[1]);
    answers.set(Number(id[1]), code >= 200 && code < 300 ? inner : failure(code, inner));
  }
  return calls.map((_, i) => answers.get(i) ?? new GoogleError("later", "unreadable"));
}

/** The labels of up to 100 messages, in one request: each a message's labels, or what went wrong with that one. */
export async function labelsOf(ask: Ask, token: string, gids: string[], budget?: Budget): Promise<Part<string[]>[]> {
  const answers = await batch(ask, token, gids.map((gid) => ({ method: "GET", path: `${path(gid)}?format=minimal&fields=id,labelIds` })), budget);
  return answers.map((a) => {
    if (a instanceof GoogleError) return a;
    try {
      const m = JSON.parse(a) as { labelIds?: unknown };
      return Array.isArray(m.labelIds) ? (m.labelIds as unknown[]).filter((l): l is string => typeof l === "string") : [];
    } catch {
      return new GoogleError("later", "unreadable");
    }
  });
}

/** Up to 100 messages to Gmail's Trash, or back out of it, in one request. Trash is not deleting: Gmail keeps it 30
    days, and `gmail.modify` cannot delete outright (GML-16). Doing it twice is the same as once. */
export async function trashMany(ask: Ask, token: string, gids: string[], back: boolean, budget?: Budget): Promise<Part<true>[]> {
  const answers = await batch(ask, token, gids.map((gid) => ({ method: "POST", path: `${path(gid)}/${back ? "untrash" : "trash"}` })), budget);
  return answers.map((a) => (a instanceof GoogleError ? a : true));
}

/** The same labels on and off up to 1000 messages, in one request. Doing it twice is the same as once. */
export async function relabelMany(ask: Ask, token: string, gids: string[], change: { add?: string[]; remove?: string[] }, budget?: Budget): Promise<void> {
  if (gids.length === 0) return;
  if (gids.length > MODIFY_MOST) throw new RangeError("batchModify");
  const r = await gmail(ask, token, "/messages/batchModify", budget, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ ids: gids, addLabelIds: change.add ?? [], removeLabelIds: change.remove ?? [] }),
  });
  await r.body?.cancel().catch(() => {});
}

/** Which of Gmail's conversations a message is in, so that a reply joins it (SEND-07). Null: it is not there any more. */
export async function threadOf(ask: Ask, token: string, gid: string): Promise<string | null> {
  try {
    const m = await json<{ threadId?: unknown }>(await gmail(ask, token, `${path(gid)}?format=minimal&fields=threadId`));
    return typeof m.threadId === "string" ? m.threadId : null;
  } catch {
    return null;
  }
}

/** Sends a message as it is; Gmail takes the Bcc line out of what the others get. An upload, since as JSON it could be
    at most 5 MB. @returns its id in Gmail */
export async function sendRaw(ask: Ask, token: string, raw: Uint8Array<ArrayBuffer>, thread: string | null): Promise<string | null> {
  const b = `mailvault-${crypto.randomUUID()}`;
  const r = await call(ask, `${UPLOAD}/messages/send?uploadType=multipart&fields=id`, {
    method: "POST",
    headers: { authorization: `Bearer ${token}`, "content-type": `multipart/related; boundary=${b}` },
    body: new Blob([`--${b}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n${JSON.stringify(thread ? { threadId: thread } : {})}\r\n--${b}\r\nContent-Type: message/rfc822\r\n\r\n`, raw, `\r\n--${b}--\r\n`]),
  }, undefined, 60_000);
  if (!r.ok) {
    await r.body?.cancel().catch(() => {});
    // A 4xx is a no: it was not sent. Anything else may have been.
    throw new GoogleError(r.status < 500 ? "refused" : "later", `http_${r.status}`);
  }
  const body = (await r.json().catch(() => ({}))) as { id?: unknown };
  return typeof body.id === "string" ? body.id : null;
}

function fromBase64Url(text: string, from: number, to: number): Uint8Array {
  const length = to - from;
  const out = new Uint8Array(Math.floor((length * 3) / 4) + 3);
  let n = 0;
  // A multiple of 4 characters at a time, so that each piece decodes alone.
  const STEP = 1 << 20;
  for (let i = from; i < to; i += STEP) {
    const piece = text.slice(i, Math.min(i + STEP, to)).replace(/-/g, "+").replace(/_/g, "/").replace(/=+$/, "");
    const padded = piece + "=".repeat((4 - (piece.length % 4)) % 4);
    let bin: string;
    try {
      bin = atob(padded);
    } catch {
      throw new GoogleError("later", "unreadable");
    }
    for (let j = 0; j < bin.length; j++) out[n++] = bin.charCodeAt(j);
  }
  return out.subarray(0, n);
}
