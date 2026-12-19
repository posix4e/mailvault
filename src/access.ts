// Cloudflare Access is the only identity. Every request but /health carries an assertion that Access
// signed, and this module is what decides whether to believe it.
//
// The Worker checks the assertion itself and does not trust the edge to have done so: a request
// that reached the Worker by a route Access does not stand in front of carries no valid assertion
// and is refused here.

export type Identity =
  | { kind: "person"; email: string }
  | { kind: "service"; clientId: string };

export type Refusal =
  | "not-configured"
  | "no-assertion"
  | "malformed"
  | "unknown-key"
  | "bad-signature"
  | "wrong-issuer"
  | "wrong-audience"
  | "expired"
  | "not-yet-valid"
  | "not-allowed";

export type Verdict = { ok: true; who: Identity } | { ok: false; why: Refusal };

export interface AccessConfig {
  team: string;
  audiences: string[];
  emails: string[];
  serviceClientIds: string[];
}

export interface Jwk {
  kid: string;
  kty: string;
  alg?: string;
  n: string;
  e: string;
}

/** Fetches the team's signing keys. `fresh` asks for a copy that is not from a cache. */
export type KeyLoader = (team: string, fresh: boolean) => Promise<Jwk[]>;

const SKEW_SECONDS = 30;
const KEY_TTL_MS = 60 * 60 * 1000;

function list(value: string | undefined): string[] {
  return (value ?? "")
    .split(",")
    .map((s) => s.trim())
    .filter((s) => s.length > 0);
}

export function accessConfig(env: {
  ACCESS_TEAM?: string;
  ACCESS_AUD?: string;
  ACCESS_ALLOWED_EMAILS?: string;
  ACCESS_SERVICE_CLIENT_IDS?: string;
}): AccessConfig {
  return {
    team: (env.ACCESS_TEAM ?? "").trim(),
    audiences: list(env.ACCESS_AUD),
    // No wildcard. "*" is an address nobody has, so it admits no one.
    emails: list(env.ACCESS_ALLOWED_EMAILS).map((e) => e.toLowerCase()),
    serviceClientIds: list(env.ACCESS_SERVICE_CLIENT_IDS),
  };
}

function fromBase64Url(text: string): Uint8Array | null {
  if (!/^[A-Za-z0-9_-]*$/.test(text)) return null;
  const padded = text.replace(/-/g, "+").replace(/_/g, "/") + "=".repeat((4 - (text.length % 4)) % 4);
  try {
    const binary = atob(padded);
    const out = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) out[i] = binary.charCodeAt(i);
    return out;
  } catch {
    return null;
  }
}

function jsonPart(text: string): Record<string, unknown> | null {
  const bytes = fromBase64Url(text);
  if (!bytes) return null;
  try {
    const value: unknown = JSON.parse(new TextDecoder().decode(bytes));
    return value !== null && typeof value === "object" && !Array.isArray(value)
      ? (value as Record<string, unknown>)
      : null;
  } catch {
    return null;
  }
}

let cache: { team: string; at: number; keys: Jwk[] } | null = null;

/** The team's keys from Access, kept for an hour in this isolate. */
export const loadKeysFromAccess: KeyLoader = async (team, fresh) => {
  const now = Date.now();
  if (!fresh && cache && cache.team === team && now - cache.at < KEY_TTL_MS) return cache.keys;
  const response = await fetch(`https://${team}.cloudflareaccess.com/cdn-cgi/access/certs`);
  if (!response.ok) throw new Error("access-certs-unavailable");
  const body = (await response.json()) as { keys?: Jwk[] };
  const keys = Array.isArray(body.keys) ? body.keys : [];
  cache = { team, at: now, keys };
  return keys;
};

async function keyFor(team: string, kid: string, load: KeyLoader): Promise<Jwk | null> {
  const known = (await load(team, false)).find((k) => k.kid === kid);
  if (known) return known;
  // Access rotates its keys: one it has just started signing with may not be in a cached copy.
  return (await load(team, true)).find((k) => k.kid === kid) ?? null;
}

export async function verifyAssertion(
  token: string | null,
  config: AccessConfig,
  load: KeyLoader = loadKeysFromAccess,
  nowSeconds: number = Math.floor(Date.now() / 1000),
): Promise<Verdict> {
  const refuse = (why: Refusal): Verdict => ({ ok: false, why });

  if (config.team === "" || config.audiences.length === 0) return refuse("not-configured");
  if (!token) return refuse("no-assertion");

  const parts = token.split(".");
  if (parts.length !== 3) return refuse("malformed");
  const [headerText, payloadText, signatureText] = parts as [string, string, string];
  const header = jsonPart(headerText);
  const claims = jsonPart(payloadText);
  const signature = fromBase64Url(signatureText);
  if (!header || !claims || !signature) return refuse("malformed");
  // One algorithm, named here. The token does not get to choose how it is checked.
  if (header.alg !== "RS256" || typeof header.kid !== "string") return refuse("malformed");

  const jwk = await keyFor(config.team, header.kid, load);
  if (!jwk || jwk.kty !== "RSA") return refuse("unknown-key");

  let key: CryptoKey;
  try {
    key = await crypto.subtle.importKey(
      "jwk",
      { kty: "RSA", n: jwk.n, e: jwk.e, alg: "RS256", ext: true },
      { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
      false,
      ["verify"],
    );
  } catch {
    return refuse("unknown-key");
  }
  const signed = new TextEncoder().encode(`${headerText}.${payloadText}`);
  const valid = await crypto.subtle.verify("RSASSA-PKCS1-v1_5", key, signature, signed);
  if (!valid) return refuse("bad-signature");

  if (claims.iss !== `https://${config.team}.cloudflareaccess.com`) return refuse("wrong-issuer");
  const audience = Array.isArray(claims.aud) ? claims.aud : [claims.aud];
  if (!audience.some((a) => typeof a === "string" && config.audiences.includes(a))) {
    return refuse("wrong-audience");
  }
  if (typeof claims.exp !== "number" || claims.exp + SKEW_SECONDS < nowSeconds) return refuse("expired");
  if (typeof claims.nbf === "number" && claims.nbf - SKEW_SECONDS > nowSeconds) return refuse("not-yet-valid");

  // A person's assertion names their email. A service token's has none and names the token's
  // client id as `common_name`.
  if (typeof claims.email === "string" && claims.email !== "") {
    const email = claims.email.toLowerCase();
    return config.emails.includes(email) ? { ok: true, who: { kind: "person", email } } : refuse("not-allowed");
  }
  if (typeof claims.common_name === "string" && claims.common_name !== "") {
    return config.serviceClientIds.includes(claims.common_name)
      ? { ok: true, who: { kind: "service", clientId: claims.common_name } }
      : refuse("not-allowed");
  }
  return refuse("not-allowed");
}
