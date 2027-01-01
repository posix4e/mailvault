// The vault on this Mac, for trying `mvault` and the app: the real Worker, with this file standing in for Cloudflare
// Access and for Email Routing. It vouches for every caller, so it is never deployed and listens on localhost only.
import { makeWorker } from "../../src/index";
import { Google } from "../support/google";
import { ingest, type Stores } from "../../src/store/ingest";
import { tick } from "../../src/jobs/tick";
import { send } from "../../src/notify/apple";
import { mayStart } from "../../src/send/send";

const b64u = (b: Uint8Array | string) => {
  const d = typeof b === "string" ? new TextEncoder().encode(b) : b;
  return btoa(String.fromCharCode(...d)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=/g, "");
};
const RSA = { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" };
let pair: Promise<CryptoKeyPair> | undefined;
/** Google, for as long as this runs. */
const google = new Google();
/** Cloudflare's Email Sending: what was sent, newest first, and how the next one ends (a code of Cloudflare's, or "lost"). */
const mail = { sent: [] as unknown[], next: "" };
const mailer = {
  send: async (m: unknown) => {
    const next = mail.next;
    mail.next = "";
    if (next && next !== "lost") throw Object.assign(new Error("refused"), { code: next });
    const { attachments = [], ...rest } = m as { attachments?: { filename: string; type: string; content: Uint8Array }[] };
    mail.sent.unshift({ ...rest, attachments: attachments.map((a) => ({ name: a.filename, type: a.type, bytes: a.content.length })) });
    if (next === "lost") throw new TypeError("network connection lost");
    return { messageId: `<${crypto.randomUUID()}@local.example>` };
  },
};
/** The secret Access takes with a service token now: `/local/token` ends it, as Cloudflare does when a token runs out. */
let tokenSecret = "local.secret";
/** Cloudflare Access as the sign-in server of `mvault sign-in`: one that takes any client that comes back to 127.0.0.1.
 * `wanted`: nobody passes without its newest token, as at Cloudflare; until then everybody does. */
const signIn = { wanted: false, life: 900, clients: new Set<string>(), codes: new Map<string, { client: string; redirect: string; challenge: string }>(), access: "", refresh: "", issued: [] as string[], renewed: 0 };
const fresh = () => {
  signIn.access = `access.${crypto.randomUUID()}`;
  signIn.refresh = `refresh.${crypto.randomUUID()}`;
  signIn.issued.push(signIn.access, signIn.refresh);
  return Response.json({ access_token: signIn.access, refresh_token: signIn.refresh, token_type: "bearer", expires_in: signIn.life });
};
async function asAccess(url: URL, request: Request): Promise<Response | undefined> {
  const at = (path: string) => `${url.origin}/local/oauth/${path}`;
  if (url.pathname === "/.well-known/oauth-protected-resource") return Response.json({ resource: url.origin, authorization_servers: [url.origin] });
  if (url.pathname === "/.well-known/oauth-authorization-server") return Response.json({ issuer: url.origin, authorization_endpoint: at("authorize"), token_endpoint: at("token"), registration_endpoint: at("register") });
  if (url.pathname === "/local/oauth/register") {
    const j = (await request.json()) as { redirect_uris?: string[] };
    if (!j.redirect_uris?.length || !j.redirect_uris.every((u) => /^http:\/\/127\.0\.0\.1:\d+\/$/.test(u))) return Response.json({ error: "invalid_redirect_uri" }, { status: 400 });
    const client = crypto.randomUUID();
    signIn.clients.add(client);
    return Response.json({ client_id: client, redirect_uris: j.redirect_uris }, { status: 201 });
  }
  if (url.pathname === "/local/oauth/authorize") {
    const q = url.searchParams;
    const redirect = q.get("redirect_uri") ?? "";
    if (!signIn.clients.has(q.get("client_id") ?? "") || !redirect.startsWith("http://127.0.0.1:") || q.get("code_challenge_method") !== "S256" || q.get("resource") !== url.origin) return new Response("no", { status: 400 });
    const code = crypto.randomUUID();
    signIn.codes.set(code, { client: q.get("client_id")!, redirect, challenge: q.get("code_challenge") ?? "" });
    return new Response(null, { status: 302, headers: { location: `${redirect}?code=${code}&state=${encodeURIComponent(q.get("state") ?? "")}` } });
  }
  if (url.pathname === "/local/oauth/token") {
    const f = new URLSearchParams(await request.text());
    if (f.get("grant_type") === "refresh_token") {
      // a renewal is good for one use
      if (!signIn.refresh || f.get("refresh_token") !== signIn.refresh) return Response.json({ error: "invalid_grant" }, { status: 400 });
      signIn.renewed += 1;
      return fresh();
    }
    const c = signIn.codes.get(f.get("code") ?? "");
    signIn.codes.delete(f.get("code") ?? "");
    const hash = b64u(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(f.get("code_verifier") ?? ""))));
    if (!c || c.client !== f.get("client_id") || c.redirect !== f.get("redirect_uri") || c.challenge !== hash) return Response.json({ error: "invalid_grant" }, { status: 400 });
    return fresh();
  }
  if (url.pathname === "/local/signin") {
    const q = url.searchParams;
    if (q.has("want")) signIn.wanted = q.get("want") === "1";
    if (q.has("life")) signIn.life = Number(q.get("life"));
    if (q.has("end")) signIn.access = signIn.refresh = "";
    return Response.json({ ok: true, renewed: signIn.renewed, issued: signIn.issued });
  }
  return undefined;
}
const challenges = new Map<string, string>();
const asGoogle = async (url: string, init: RequestInit): Promise<Response> => {
  const f = new URLSearchParams(typeof init.body === "string" ? init.body : "");
  // The stand-in is told the verifier a code was asked for with; here only its hash is known, as at Google.
  const c = google.codes.get(f.get("code") ?? "");
  const hash = b64u(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(f.get("code_verifier") ?? ""))));
  if (c && challenges.get(f.get("code")!) === hash) c.verifier = f.get("code_verifier")!;
  return google.ask(url, init);
};

async function assertion(claims: object): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const body = `${b64u(JSON.stringify({ alg: "RS256", kid: "local" }))}.${b64u(JSON.stringify({ iss: "https://local.cloudflareaccess.com", aud: ["local"], iat: now, exp: now + 60, ...claims }))}`;
  return `${body}.${b64u(new Uint8Array(await crypto.subtle.sign(RSA.name, (await pair!).privateKey, new TextEncoder().encode(body))))}`;
}

const worker = makeWorker(async () => {
  const k = (await crypto.subtle.exportKey("jwk", (await pair!).publicKey)) as JsonWebKey;
  return [{ kid: "local", kty: "RSA", alg: "RS256", n: k.n!, e: k.e! }];
});

export default {
  async fetch(request, env, ctx): Promise<Response> {
    pair ??= crypto.subtle.generateKey(RSA, true, ["sign", "verify"]) as Promise<CryptoKeyPair>;
    const url = new URL(request.url);
    if (url.hostname !== "localhost" && url.hostname !== "127.0.0.1") return new Response("local only", { status: 403 });
    if (url.pathname === "/local/arrive") {
      const raw = new Uint8Array(await request.arrayBuffer());
      const at = Number(url.searchParams.get("at") ?? Date.now());
      return Response.json(await ingest(env as Stores, { raw, address: url.searchParams.get("to") ?? "owner@example.com", folder: "in", at }));
    }
    const signing = await asAccess(url, request);
    if (signing) return signing;
    if (url.pathname === "/local/token") {
      tokenSecret = url.searchParams.get("secret")!;
      return Response.json({ ok: true });
    }
    if (url.pathname === "/local/notices") {
      // What Apple would be asked to deliver now, and to whom: `xcrun simctl push` delivers it to a simulator.
      const said: { token: string; gateway: string; body: unknown }[] = [];
      const key = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
      const p8 = btoa(String.fromCharCode(...new Uint8Array((await crypto.subtle.exportKey("pkcs8", key.privateKey)) as ArrayBuffer)));
      await send({ ...(env as Stores), APNS_KEY_P8: p8, APNS_KEY_ID: "local", APNS_TEAM_ID: "local", APNS_TOPIC: "local" }, Date.now(), async (to, init) => {
        said.push({ token: to.split("/").at(-1)!, gateway: new URL(to).host, body: JSON.parse(init.body as string) });
        return new Response(null);
      });
      return Response.json(said);
    }
    if (url.pathname === "/local/google/code") {
      const q = url.searchParams;
      const code = google.code(q.get("account")!, { redirect: q.get("redirect")!, scope: q.get("scope")!, verifier: "unknown" });
      challenges.set(code, q.get("challenge")!);
      return Response.json({ code });
    }
    if (url.pathname === "/local/google/deliver") {
      return Response.json({ gid: google.deliver(url.searchParams.get("account")!, new Uint8Array(await request.arrayBuffer()), undefined, Date.now()) });
    }
    if (url.pathname === "/local/tick") {
      await tick({ ...env, GOOGLE: asGoogle } as Stores, Number(url.searchParams.get("now") ?? Date.now()));
      return Response.json({ ok: true });
    }
    if (url.pathname === "/local/mail") {
      if (url.searchParams.has("next")) mail.next = url.searchParams.get("next")!;
      return Response.json(mail.sent);
    }
    if (url.pathname === "/local/sends") return Response.json(await mayStart(env.DB, { domain: url.searchParams.get("domain")!, sends: true }));
    if (url.pathname === "/local/damage") {
      // One message's envelope, or its stored object, with one byte changed: what a fault or a hand at the stores would do.
      const id = url.searchParams.get("id")!;
      if (url.searchParams.get("what") === "envelope") {
        const row = (await env.DB.prepare("SELECT envelope FROM messages WHERE id = ?").bind(id).first<{ envelope: number[] }>())!;
        row.envelope[100]! ^= 1;
        await env.DB.prepare("UPDATE messages SET envelope = ?1 WHERE id = ?2").bind(new Uint8Array(row.envelope), id).run();
      } else {
        const b = new Uint8Array(await (await env.MAIL.get(`m/${id}`))!.arrayBuffer());
        b[200]! ^= 1;
        await env.MAIL.put(`m/${id}`, b);
      }
      return Response.json({ ok: true });
    }
    const headers = new Headers(request.headers);
    const machine = headers.get("cf-access-client-id");
    // As Access does with a service token whose secret is wrong: a page, and the vault is never asked.
    if (machine && headers.get("cf-access-client-secret") !== tokenSecret) return new Response("<!DOCTYPE html><title>Forbidden</title>", { status: 403, headers: { "content-type": "text/html" } });
    // As Access does once a sign-in is wanted: nobody is sent to sign in, and a token that is not the newest is refused.
    if (signIn.wanted && !machine && !url.pathname.startsWith("/local/")) {
      const shown = headers.get("authorization");
      if (!shown) return new Response(null, { status: 302, headers: { location: `${url.origin}/local/oauth/authorize` } });
      if (!signIn.access || shown !== `Bearer ${signIn.access}`) return new Response("<!DOCTYPE html><title>Unauthorized</title>", { status: 401, headers: { "content-type": "text/html" } });
    }
    headers.set("Cf-Access-Jwt-Assertion", await assertion(machine ? { common_name: machine, type: "app" } : { email: "owner@example.com", type: "app" }));
    const local = { ...env, GOOGLE: asGoogle, EMAIL: mailer, ACCESS_TEAM: "local", ACCESS_AUD: "local", ACCESS_ALLOWED_EMAILS: "owner@example.com", ACCESS_SERVICE_CLIENT_IDS: "local.access" };
    return worker.fetch!(new Request(request, { headers }) as never, local, ctx);
  },
} satisfies ExportedHandler<Env>;
