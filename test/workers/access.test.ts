import { env } from "cloudflare:test";
import { beforeAll, describe, expect, it } from "vitest";
import { accessConfig, verifyAssertion, type AccessConfig, type Jwk, type KeyLoader } from "../../src/access";
import { makeWorker } from "../../src/index";

const TEAM = "exampleteam";
const AUD = "aud-of-the-vault";
const NOW = 1_800_000_000;

const config: AccessConfig = {
  team: TEAM,
  audiences: [AUD, "aud-of-the-app"],
  emails: ["owner@example.com"],
  serviceClientIds: ["tools.access"],
};

function b64url(bytes: Uint8Array | string): string {
  const data = typeof bytes === "string" ? new TextEncoder().encode(bytes) : bytes;
  let binary = "";
  for (const b of data) binary += String.fromCharCode(b);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

interface Signer {
  jwk: Jwk;
  sign(claims: Record<string, unknown>, header?: Record<string, unknown>): Promise<string>;
}

async function makeSigner(kid: string): Promise<Signer> {
  const pair = (await crypto.subtle.generateKey(
    { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
    true,
    ["sign", "verify"],
  )) as CryptoKeyPair;
  const pub = (await crypto.subtle.exportKey("jwk", pair.publicKey)) as JsonWebKey;
  return {
    jwk: { kid, kty: "RSA", alg: "RS256", n: pub.n!, e: pub.e! },
    async sign(claims, header = {}) {
      const head = b64url(JSON.stringify({ alg: "RS256", kid, typ: "JWT", ...header }));
      const body = b64url(JSON.stringify(claims));
      const sig = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", pair.privateKey, new TextEncoder().encode(`${head}.${body}`));
      return `${head}.${body}.${b64url(new Uint8Array(sig))}`;
    },
  };
}

let access: Signer;
let stranger: Signer;
let load: KeyLoader;

const person = (over: Record<string, unknown> = {}) => ({
  iss: `https://${TEAM}.cloudflareaccess.com`,
  aud: [AUD],
  exp: NOW + 600,
  nbf: NOW - 10,
  iat: NOW - 10,
  email: "owner@example.com",
  sub: "user-1",
  ...over,
});

beforeAll(async () => {
  access = await makeSigner("key-1");
  stranger = await makeSigner("key-1"); // same key id, a different key
  load = async () => [access.jwk];
});

describe("the Access assertion in front of the vault", () => {
  it("admits the owner, whatever the case of the address", async () => {
    const token = await access.sign(person({ email: "Owner@Example.com" }));
    expect(await verifyAssertion(token, config, load, NOW)).toEqual({
      ok: true,
      who: { kind: "person", email: "owner@example.com" },
    });
  });

  it("admits a token for any of the vault's Access applications", async () => {
    const token = await access.sign(person({ aud: ["aud-of-the-app"] }));
    expect((await verifyAssertion(token, config, load, NOW)).ok).toBe(true);
  });

  it("admits a listed service token as a machine", async () => {
    const token = await access.sign(person({ email: undefined, sub: "", common_name: "tools.access" }));
    expect(await verifyAssertion(token, config, load, NOW)).toEqual({
      ok: true,
      who: { kind: "service", clientId: "tools.access" },
    });
  });

  it("refuses a request with no assertion", async () => {
    expect(await verifyAssertion(null, config, load, NOW)).toEqual({ ok: false, why: "no-assertion" });
  });

  it("refuses someone Access admitted who is not on the vault's list [KEY-13]", async () => {
    const token = await access.sign(person({ email: "someone@example.com" }));
    expect(await verifyAssertion(token, config, load, NOW)).toEqual({ ok: false, why: "not-allowed" });
  });

  it("refuses a service token that is not listed", async () => {
    const token = await access.sign(person({ email: undefined, common_name: "other.access" }));
    expect(await verifyAssertion(token, config, load, NOW)).toEqual({ ok: false, why: "not-allowed" });
  });

  it("has no wildcard: a list of * admits no one [KEY-13]", async () => {
    const open = accessConfig({ ACCESS_TEAM: TEAM, ACCESS_AUD: AUD, ACCESS_ALLOWED_EMAILS: "*" });
    const token = await access.sign(person());
    expect(await verifyAssertion(token, open, load, NOW)).toEqual({ ok: false, why: "not-allowed" });
  });

  it("refuses everyone while the team or the audience is not set", async () => {
    const token = await access.sign(person());
    for (const unset of [
      accessConfig({ ACCESS_TEAM: "", ACCESS_AUD: AUD, ACCESS_ALLOWED_EMAILS: "owner@example.com" }),
      accessConfig({ ACCESS_TEAM: TEAM, ACCESS_AUD: "", ACCESS_ALLOWED_EMAILS: "owner@example.com" }),
      accessConfig({}),
    ]) {
      expect(await verifyAssertion(token, unset, load, NOW)).toEqual({ ok: false, why: "not-configured" });
    }
  });

  it("refuses a token signed by a key that is not Access's", async () => {
    const token = await stranger.sign(person());
    expect(await verifyAssertion(token, config, load, NOW)).toEqual({ ok: false, why: "bad-signature" });
  });

  it("refuses a token whose claims were changed after signing", async () => {
    const token = await access.sign(person({ email: "someone@example.com" }));
    const [head, , sig] = token.split(".");
    const forged = `${head}.${b64url(JSON.stringify(person()))}.${sig}`;
    expect(await verifyAssertion(forged, config, load, NOW)).toEqual({ ok: false, why: "bad-signature" });
  });

  it("refuses a token that names its own algorithm", async () => {
    for (const alg of ["none", "HS256"]) {
      const token = await access.sign(person(), { alg });
      expect(await verifyAssertion(token, config, load, NOW)).toEqual({ ok: false, why: "malformed" });
    }
  });

  it("refuses a token for another team or another application", async () => {
    const otherTeam = await access.sign(person({ iss: "https://other.cloudflareaccess.com" }));
    expect(await verifyAssertion(otherTeam, config, load, NOW)).toEqual({ ok: false, why: "wrong-issuer" });
    const otherApp = await access.sign(person({ aud: ["aud-of-something-else"] }));
    expect(await verifyAssertion(otherApp, config, load, NOW)).toEqual({ ok: false, why: "wrong-audience" });
  });

  it("refuses an expired token and one not yet valid, with thirty seconds of grace", async () => {
    expect((await verifyAssertion(await access.sign(person({ exp: NOW - 20 })), config, load, NOW)).ok).toBe(true);
    expect(await verifyAssertion(await access.sign(person({ exp: NOW - 40 })), config, load, NOW)).toEqual({
      ok: false,
      why: "expired",
    });
    expect(await verifyAssertion(await access.sign(person({ exp: undefined })), config, load, NOW)).toEqual({
      ok: false,
      why: "expired",
    });
    expect(await verifyAssertion(await access.sign(person({ nbf: NOW + 40 })), config, load, NOW)).toEqual({
      ok: false,
      why: "not-yet-valid",
    });
  });

  it("asks Access for its keys again when a token names one it has not seen", async () => {
    const rotated = await makeSigner("key-2");
    const asked: boolean[] = [];
    const rotating: KeyLoader = async (_team, fresh) => {
      asked.push(fresh);
      return fresh ? [access.jwk, rotated.jwk] : [access.jwk];
    };
    expect((await verifyAssertion(await rotated.sign(person()), config, rotating, NOW)).ok).toBe(true);
    expect(asked).toEqual([false, true]);
    const unknown = await (await makeSigner("key-9")).sign(person());
    expect(await verifyAssertion(unknown, config, rotating, NOW)).toEqual({ ok: false, why: "unknown-key" });
  });

  it("refuses anything that is not three base64url parts of JSON", async () => {
    for (const bad of ["", "a.b", "a.b.c.d", "!!.!!.!!", `${b64url("[]")}.${b64url("{}")}.AAAA`]) {
      const verdict = await verifyAssertion(bad, config, load, NOW);
      expect(verdict.ok).toBe(false);
    }
  });
});

describe("the Worker's door", () => {
  const vars = { ACCESS_TEAM: TEAM, ACCESS_AUD: AUD, ACCESS_ALLOWED_EMAILS: "owner@example.com" };
  const call = (path: string, token?: string) =>
    makeWorker(async () => [access.jwk]).fetch!(
      new Request(`https://vault.example${path}`, token ? { headers: { "Cf-Access-Jwt-Assertion": token } } : {}),
      { ...env, ...vars },
      {} as ExecutionContext,
    );

  it("answers /health to anyone, with the Worker's name and nothing else", async () => {
    const response = await call("/health");
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ worker: "mailvault-v3", v: 3 });
  });

  it("refuses every other path without an assertion", async () => {
    for (const path of ["/", "/api/me", "/api/anything", "/mcp"]) {
      const response = await call(path);
      expect(response.status).toBe(401);
    }
  });

  it("answers the owner once Access has vouched for them", async () => {
    const token = await access.sign({ ...person(), exp: Math.floor(Date.now() / 1000) + 600, nbf: undefined });
    const response = await call("/api/vault", token);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ ok: true, setUp: false, signIn: "owner@example.com" });
  });

  it("answers 403, not 401, to someone Access admitted who is not on the list", async () => {
    const token = await access.sign({
      ...person({ email: "someone@example.com" }),
      exp: Math.floor(Date.now() / 1000) + 600,
      nbf: undefined,
    });
    expect((await call("/api/me", token)).status).toBe(403);
  });

  it("tells whoever it refuses that a vault answers here, and not why, or whether one is set up [KEY-14]", async () => {
    const soon = Math.floor(Date.now() / 1000) + 600;
    const turnedAway = [
      undefined, "nonsense", await stranger.sign({ ...person(), exp: soon, nbf: undefined }), await access.sign({ ...person(), exp: 1, nbf: undefined }),
      await access.sign({ ...person({ email: "someone@example.com" }), exp: soon, nbf: undefined }),
    ];
    for (const path of ["/", "/api/vault", "/api/mail", "/api/nothing"]) {
      for (const token of turnedAway) expect(await (await call(path, token)).text()).toBe('{"ok":false,"error":"refused"}');
    }
  });
});
