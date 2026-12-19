// The connected Gmail accounts. The credential, a refresh token and the client's secret, is sealed under the Worker
// secret GMAIL_SECRET and bound to its account, so a copy of D1 holds nothing that opens Gmail, and a sealed credential
// moved to another row does not open. No route, error or log ever gives it back (SEAL-08).
import { NotConfigured } from "../seal/marks";
import { toBase64 } from "../store/ingest";
import { accessToken, askOf, AUTH, exchange, GoogleError, profile, revoke, SCOPE, type Ask, type Budget, type GmailEnv } from "./google";

export interface Credential {
  refresh: string;
  secret: string;
}

export interface Account {
  address: string;
  client: string;
  state: "on" | "reconnect";
  cursor: string;
  cursor_at: number;
  gap_from: number | null;
  gap_page: string | null;
}

export type Result<T extends object = object> = ({ ok: true } & T) | { ok: false; error: string };

const utf8 = (s: string) => new TextEncoder().encode(s);

async function key(secret: string | undefined): Promise<CryptoKey> {
  // An empty or short secret would seal with a key anyone could make.
  if (!secret || secret.length < 32) throw new NotConfigured();
  const base = await crypto.subtle.importKey("raw", utf8(secret), "HKDF", false, ["deriveKey"]);
  return crypto.subtle.deriveKey(
    { name: "HKDF", hash: "SHA-256", salt: new Uint8Array(0), info: utf8("MailVault 3 Gmail credential") },
    base,
    { name: "AES-GCM", length: 256 },
    false,
    ["encrypt", "decrypt"],
  );
}

/** Sealed for one purpose and one account: `what` and `address` are the additional data. */
export async function sealFor(env: GmailEnv, what: string, address: string, value: unknown): Promise<Uint8Array> {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const sealed = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: utf8(`${what}\n${address}`) }, await key(env.GMAIL_SECRET), utf8(JSON.stringify(value))));
  const out = new Uint8Array(iv.length + sealed.length);
  out.set(iv);
  out.set(sealed, iv.length);
  return out;
}

export async function openFor<T>(env: GmailEnv, what: string, address: string, sealed: Uint8Array): Promise<T> {
  const plain = await crypto.subtle.decrypt({ name: "AES-GCM", iv: sealed.subarray(0, 12), additionalData: utf8(`${what}\n${address}`) }, await key(env.GMAIL_SECRET), sealed.subarray(12));
  return JSON.parse(new TextDecoder().decode(plain)) as T;
}

export const ACCOUNT_COLUMNS = "address, client, state, cursor, cursor_at, gap_from, gap_page";

export async function accounts(db: D1Database): Promise<Account[]> {
  return (await db.prepare(`SELECT ${ACCOUNT_COLUMNS} FROM gmail_accounts ORDER BY address`).all<Account>()).results;
}

/** A token for the next hour, or the account is marked as needing the owner when Google refuses its grant (GML-09). */
export async function tokenFor(env: GmailEnv, a: Pick<Account, "address" | "client">, budget?: Budget, ask: Ask = askOf(env)): Promise<string> {
  const row = await env.DB.prepare("SELECT sealed FROM gmail_accounts WHERE address = ?1").bind(a.address).first<{ sealed: number[] | ArrayBuffer }>();
  if (!row) throw new GoogleError("refused", "disconnected");
  let c: Credential;
  try {
    c = await openFor<Credential>(env, "credential", a.address, new Uint8Array(row.sealed as ArrayBuffer));
  } catch (e) {
    // No secret at all may be put right by setting it again. One that does not open the credential means GMAIL_SECRET
    // was changed, or the row was moved: only connecting again mends that.
    if (e instanceof NotConfigured) throw new GoogleError("later", "not-configured");
    await noteError(env.DB, a.address, "credential", true);
    throw new GoogleError("refused", "credential");
  }
  try {
    return await accessToken(ask, { client: a.client, secret: c.secret, refresh: c.refresh }, budget);
  } catch (e) {
    if (e instanceof GoogleError && e.how === "refused") await noteError(env.DB, a.address, e.code, true);
    throw e;
  }
}

/** What went wrong, as a code. `refused`: Google will not take the grant until the owner reconnects. */
export async function noteError(db: D1Database, address: string, code: string, refused = false): Promise<void> {
  await db
    .prepare(`UPDATE gmail_accounts SET error = ?2${refused ? ", state = 'reconnect'" : ""} WHERE address = ?1`)
    .bind(address, code.slice(0, 40))
    .run();
}

const isText = (v: unknown, most = 2048): v is string => typeof v === "string" && v.length > 0 && v.length <= most && !/[\s\0]/.test(v);
const CLIENT = /^[0-9]{1,40}-[0-9a-z]{1,64}\.apps\.googleusercontent\.com$/;
/** Google takes a loopback address of any port for an installed app's client, and nothing else. */
const LOOPBACK = /^http:\/\/(127\.0\.0\.1|\[::1\]|localhost)(:\d{1,5})?(\/[A-Za-z0-9._~\/-]*)?$/;

interface Grant {
  client: string;
  secret: string;
  code: string;
  verifier: string;
  redirect: string;
}

function readGrant(b: Record<string, unknown>): Grant | null {
  const { client, secret, code, verifier, redirect } = b;
  if (!isText(client, 200) || !CLIENT.test(client) || !isText(secret, 200) || !isText(code) || !isText(redirect, 200) || !LOOPBACK.test(redirect)) return null;
  // PKCE's verifier: 43 to 128 of these (RFC 7636).
  if (typeof verifier !== "string" || !/^[A-Za-z0-9._~-]{43,128}$/.test(verifier)) return null;
  return { client, secret, code, verifier, redirect };
}

/** What a failure is called to whoever asked. Google's not-now is told apart from its no. */
const failed = (e: unknown): { ok: false; error: string } => {
  if (e instanceof NotConfigured) return { ok: false, error: "not-configured" };
  if (e instanceof GoogleError) return { ok: false, error: e.how === "refused" ? (e.code === "scope" ? "scope" : "refused") : "later" };
  throw e;
};

/**
 * Connects an account, or connects it again (GML-01, GML-09). `mvault` ran Google's sign-in for an installed app on
 * the owner's Mac, with PKCE and a loopback redirect, and hands over the code: the refresh token is made here and never
 * exists on the Mac. Google is asked whose account it is and where its history stands, and mail is fetched from then
 * on. Connected again, it keeps its cursor, so nothing that came meanwhile is missed.
 */
export async function connect(env: GmailEnv, body: Record<string, unknown>, now: number, ask: Ask = askOf(env)): Promise<Result<{ address: string }>> {
  const g = readGrant(body);
  if (!g) return { ok: false, error: "bad-request" };
  try {
    await key(env.GMAIL_SECRET);
    const grant = await exchange(ask, g);
    return await keep(env, g.client, g.secret, grant, now, ask, null);
  } catch (e) {
    return failed(e);
  }
}

async function keep(env: GmailEnv, client: string, secret: string, grant: { refresh: string; access: string }, now: number, ask: Ask, only: string | null): Promise<Result<{ address: string }>> {
  const p = await profile(ask, grant.access);
  if (only !== null && p.address !== only) {
    // Someone signed in to another account: that grant is of no use here, and is not kept anywhere.
    await revoke(ask, grant.refresh);
    return { ok: false, error: "wrong-account" };
  }
  const sealed = await sealFor(env, "credential", p.address, { refresh: grant.refresh, secret } satisfies Credential);
  await env.DB.batch([
    env.DB.prepare(
      `INSERT INTO gmail_accounts (address, client, sealed, state, cursor, cursor_at, connected_at) VALUES (?1, ?2, ?3, 'on', ?4, ?5, ?5)
       ON CONFLICT (address) DO UPDATE SET client = ?2, sealed = ?3, state = 'on', error = NULL`,
    ).bind(p.address, client, sealed, p.history, now),
    // Mail fetched from this account names the owner's own addresses in its headers; this one is the account itself.
    env.DB.prepare("INSERT OR IGNORE INTO owned (name, kind) VALUES (?1, 'gmail')").bind(p.address),
  ]);
  console.log(JSON.stringify({ event: "gmail-connected" }));
  return { ok: true, address: p.address };
}

/** Disconnects an account: its grant is ended at Google, and the mail already here stays (GML-10). If Google cannot be
    reached it is disconnected all the same, and `revoked` says that the grant may still stand. */
export async function disconnect(env: GmailEnv, body: Record<string, unknown>, ask: Ask = askOf(env)): Promise<Result<{ revoked: boolean }>> {
  const address = typeof body.address === "string" ? body.address.trim().toLowerCase() : "";
  const row = address ? await env.DB.prepare("SELECT sealed FROM gmail_accounts WHERE address = ?1").bind(address).first<{ sealed: number[] | ArrayBuffer }>() : null;
  if (!row) return { ok: false, error: address ? "unknown" : "bad-request" };
  let revoked = false;
  try {
    revoked = await revoke(ask, (await openFor<Credential>(env, "credential", address, new Uint8Array(row.sealed as ArrayBuffer))).refresh);
  } catch {
    // A credential that does not open (a changed GMAIL_SECRET) cannot be revoked from here either.
  }
  await env.DB.batch([
    env.DB.prepare("DELETE FROM gmail_accounts WHERE address = ?1").bind(address),
    env.DB.prepare("DELETE FROM owned WHERE name = ?1 AND kind = 'gmail'").bind(address),
    env.DB.prepare("DELETE FROM gmail_todo WHERE account = ?1").bind(address),
    env.DB.prepare("DELETE FROM gmail_doubts WHERE account = ?1").bind(address),
    env.DB.prepare("DELETE FROM gmail_starts WHERE address = ?1").bind(address),
  ]);
  console.log(JSON.stringify({ event: "gmail-disconnected", revoked }));
  return { ok: true, revoked };
}

/** A reconnection lasts this long between starting it and Google sending the person back. */
const STARTED = 15 * 60_000;

const b64url = (b: Uint8Array) => toBase64(b).replace(/\+/g, "-").replace(/\//g, "_").replace(/=/g, "");
const sha256 = async (s: string) => b64url(new Uint8Array(await crypto.subtle.digest("SHA-256", utf8(s))));

/**
 * Starts reconnecting from a device (GML-09): the address of Google's sign-in to open, with a PKCE challenge, and a
 * state that finishing it needs. The verifier stays here, sealed. The client is the account's own, an installed app's,
 * so Google sends the person back only to a loopback address, which the device must be listening on.
 */
export async function startReconnect(env: GmailEnv, body: Record<string, unknown>, now: number): Promise<Result<{ url: string; state: string }>> {
  const address = typeof body.address === "string" ? body.address.trim().toLowerCase() : "";
  const redirect = body.redirect;
  if (!address || !isText(redirect, 200) || !LOOPBACK.test(redirect)) return { ok: false, error: "bad-request" };
  const a = await env.DB.prepare("SELECT client FROM gmail_accounts WHERE address = ?1").bind(address).first<{ client: string }>();
  if (!a) return { ok: false, error: "unknown" };
  const verifier = b64url(crypto.getRandomValues(new Uint8Array(48)));
  const state = b64url(crypto.getRandomValues(new Uint8Array(24)));
  try {
    await env.DB.batch([
      env.DB.prepare("DELETE FROM gmail_starts WHERE until < ?1").bind(now),
      env.DB.prepare("INSERT INTO gmail_starts (state, address, redirect, sealed, until) VALUES (?1, ?2, ?3, ?4, ?5)").bind(
        await sha256(state), address, redirect, await sealFor(env, "verifier", address, verifier), now + STARTED,
      ),
    ]);
  } catch (e) {
    return failed(e);
  }
  const url = new URL(AUTH);
  for (const [k, v] of Object.entries({
    client_id: a.client, redirect_uri: redirect, response_type: "code", scope: SCOPE, state, login_hint: address,
    // Both, or Google may give no new refresh token.
    access_type: "offline", prompt: "consent", code_challenge: await sha256(verifier), code_challenge_method: "S256",
  })) url.searchParams.set(k, v);
  return { ok: true, url: url.toString(), state };
}

/** Finishes it with the code Google sent back. The state is used once; the account signed in must be the same one. */
export async function finishReconnect(env: GmailEnv, body: Record<string, unknown>, now: number, ask: Ask = askOf(env)): Promise<Result<{ address: string }>> {
  if (!isText(body.state, 100) || !isText(body.code)) return { ok: false, error: "bad-request" };
  const { results } = await env.DB.prepare("DELETE FROM gmail_starts WHERE state = ?1 RETURNING address, redirect, sealed, until").bind(await sha256(body.state)).all<{
    address: string; redirect: string; sealed: number[] | ArrayBuffer; until: number;
  }>();
  const s = results[0];
  if (!s || s.until < now) return { ok: false, error: "unknown" };
  const row = await env.DB.prepare("SELECT client, sealed FROM gmail_accounts WHERE address = ?1").bind(s.address).first<{ client: string; sealed: number[] | ArrayBuffer }>();
  if (!row) return { ok: false, error: "unknown" };
  try {
    const verifier = await openFor<string>(env, "verifier", s.address, new Uint8Array(s.sealed as ArrayBuffer));
    const { secret } = await openFor<Credential>(env, "credential", s.address, new Uint8Array(row.sealed as ArrayBuffer));
    const grant = await exchange(ask, { client: row.client, secret, code: body.code, verifier, redirect: s.redirect });
    return await keep(env, row.client, secret, grant, now, ask, s.address);
  } catch (e) {
    return failed(e);
  }
}

export interface Health {
  address: string;
  /** `on`: connected. `reconnect`: Google refused the grant, and the owner must reconnect (HLT-02). */
  state: "on" | "reconnect";
  connectedAt: number;
  okAt: number | null;
  error: string | null;
  /** Mail that could not be taken yet and is being tried again, and mail that has waited past five days for the owner. */
  failing: number;
  listed: number;
  /** Mail whose Message-ID is that of mail that left the vault, for the owner to take in or not (LIFE-08). */
  doubts: number;
}

/** Each account's health, as Settings will show it. Counts come from indexes of the few rows that wait. */
export async function health(db: D1Database, now: number): Promise<Health[]> {
  const { results } = await db
    .prepare(
      `SELECT a.address, a.state, a.connected_at AS connectedAt, a.ok_at AS okAt, a.error,
         (SELECT count(*) FROM gmail_todo t WHERE t.account = a.address AND t.tries > 0 AND t.first_at > ?1) AS failing,
         (SELECT count(*) FROM gmail_todo t WHERE t.account = a.address AND t.tries > 0 AND t.first_at <= ?1) AS listed,
         (SELECT count(*) FROM gmail_doubts d WHERE d.account = a.address) AS doubts
       FROM gmail_accounts a ORDER BY a.address`,
    )
    .bind(now - GIVE_UP)
    .all<Health>();
  return results;
}

/** How long a message that cannot be taken is tried again before it waits for the owner (GML-02). */
export const GIVE_UP = 5 * 86_400_000;
