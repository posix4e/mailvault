// Notices through Apple's push service. Apple learns that there is new mail and the message's mark, which says nothing
// without the vault; never a sender, a subject or an address (NTF-01, SEAL-07).
import type { Stores } from "../store/ingest";
import { fromBase64, toBase64 } from "../store/ingest";

const GATEWAYS = { development: "https://api.sandbox.push.apple.com", production: "https://api.push.apple.com" } as const;

/** A notice that could not be sent for this long is not sent at all: the app has fetched the mail by then, or will. */
const LATE = 3_600_000;
/** Apple takes one signature for an hour, and asks for no more than one in twenty minutes. */
const REUSED = 50 * 60_000;
const AT_ONCE = 100;

export type Ask = (url: string, init: RequestInit) => Promise<Response>;
interface Apple { key: string; keyId: string; team: string; topic: string }
interface Notice { msg: string; holder: string; token: string; gateway: keyof typeof GATEWAYS }

const apple = (env: Stores): Apple | null =>
  env.APNS_KEY_P8 && env.APNS_KEY_ID && env.APNS_TEAM_ID && env.APNS_TOPIC ? { key: env.APNS_KEY_P8, keyId: env.APNS_KEY_ID, team: env.APNS_TEAM_ID, topic: env.APNS_TOPIC } : null;

const utf8 = (s: string) => new TextEncoder().encode(s);
const url64 = (b: Uint8Array) => toBase64(b).replace(/\+/g, "-").replace(/\//g, "_").replace(/=/g, "");

let signed: { by: string; at: number; token: string } | null = null;

async function signature(a: Apple, now: number): Promise<string> {
  const by = `${a.team}/${a.keyId}/${a.key}`;
  if (signed && signed.by === by && now >= signed.at && now - signed.at < REUSED) return signed.token;
  const key = await crypto.subtle.importKey("pkcs8", fromBase64(a.key.replace(/-----[^-]+-----|\s/g, "")), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const said = `${url64(utf8(JSON.stringify({ alg: "ES256", kid: a.keyId })))}.${url64(utf8(JSON.stringify({ iss: a.team, iat: Math.floor(now / 1000) })))}`;
  const token = `${said}.${url64(new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, utf8(said))))}`;
  signed = { by, at: now, token };
  return token;
}

/** All that Apple is told. `content-available` wakes the app, so that the mail is there when it is opened (NTF-04). */
export const PROBLEM = { aps: { alert: "MailVault needs you", sound: "default" }, problem: true };
/** An assistant is asking to read (CLI-23). Not which, nor what: the app fetches that, and shows it once unlocked. */
export const ASKING = { aps: { alert: "An assistant is asking", sound: "default", "content-available": 1 }, ask: true };
export const payload = (msg: string) => msg === "problem" ? PROBLEM : msg === "ask" ? ASKING : ({ aps: { alert: "New mail", sound: "default", "content-available": 1 }, id: msg });

type Came = "sent" | "dead" | "later" | "refused";

async function one(a: Apple, n: Notice, now: number, ask: Ask): Promise<Came> {
  let r: Response;
  try {
    r = await ask(`${GATEWAYS[n.gateway]}/3/device/${n.token}`, {
      method: "POST",
      headers: {
        authorization: `bearer ${await signature(a, now)}`,
        "apns-topic": a.topic, "apns-push-type": "alert", "apns-priority": "10", "apns-expiration": String(Math.floor(now / 1000) + 86_400),
        // If an answer is lost and the notice is sent again, it takes the first one's place on the screen.
        "apns-collapse-id": n.msg,
        "content-type": "application/json",
      },
      body: JSON.stringify(payload(n.msg)),
      signal: AbortSignal.timeout(10_000),
    });
  } catch {
    return "later";
  }
  if (r.ok) {
    await r.body?.cancel().catch(() => {});
    return "sent";
  }
  const why = ((await r.json().catch(() => ({}))) as { reason?: unknown }).reason;
  if (r.status === 410 || why === "BadDeviceToken" || why === "Unregistered" || why === "DeviceTokenNotForTopic") return "dead";
  if (r.status === 403) signed = null;
  return r.status === 429 || r.status >= 500 || r.status === 403 ? "later" : "refused";
}

/** Sends what is waiting. Each notice is taken out before it is sent, so two that send at once never send the same one;
    what Apple could not take now goes back, for the next tick. @returns how many Apple took */
export async function send(env: Stores, now: number, ask: Ask = fetch): Promise<number> {
  const { DB } = env;
  const a = apple(env);
  // With nobody to send by, none of them waits.
  await DB.prepare("DELETE FROM notices WHERE at <= ?1").bind(a ? now - LATE : now).run();
  if (!a) return 0;
  const { results } = await DB.prepare("DELETE FROM notices WHERE (msg, holder) IN (SELECT msg, holder FROM notices ORDER BY msg, holder LIMIT ?1) RETURNING msg, holder, at")
    .bind(AT_ONCE)
    .all<{ msg: string; holder: string; at: number }>();
  if (results.length === 0) return 0;
  const to = new Map((await DB.prepare("SELECT n.holder, n.token, n.gateway FROM notified n JOIN holders h ON h.id = n.holder WHERE h.revoked_at IS NULL").all<Omit<Notice, "msg">>()).results.map((d) => [d.holder, d]));
  const came = await Promise.all(results.map(async (r) => {
    const d = to.get(r.holder);
    return { ...r, token: d?.token, came: d ? await one(a, { msg: r.msg, ...d }, now, ask) : ("refused" as const) };
  }));
  const back = came.filter((c) => c.came === "later");
  const dead = [...new Set(came.filter((c) => c.came === "dead").map((c) => c.token!))];
  if (back.length + dead.length > 0) {
    await DB.batch([
      ...back.map((c) => DB.prepare("INSERT OR IGNORE INTO notices (msg, holder, at) SELECT ?1, holder, ?3 FROM notified WHERE holder = ?2").bind(c.msg, c.holder, c.at)),
      // By the token, not the device: it may have given a new one while this was asked.
      ...dead.map((t) => DB.prepare("DELETE FROM notified WHERE token = ?1").bind(t)),
    ]);
  }
  const count = (w: Came) => came.filter((c) => c.came === w).length;
  console.log(JSON.stringify({ event: "notified", sent: count("sent"), later: count("later"), dead: count("dead"), refused: count("refused") }));
  return count("sent");
}
