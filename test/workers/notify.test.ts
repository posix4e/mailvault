// Telling the owner's devices that mail came, with this file standing in for Apple.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { tick } from "../../src/jobs/tick";
import { payload, send, type Ask } from "../../src/notify/apple";
import { receive } from "../../src/receive";
import { replayPending, toBase64 } from "../../src/store/ingest";
import { enrol, Holder, nextEpoch, owner, setUpVault, type Set } from "../support/client";
import { arrive, empty, letter, stores, T0, unreliable } from "../support/vault";

const PHONE = "ab".repeat(32);
const PAD = "cd".repeat(80);
let v: Set;
let pad: Holder;
let pair: CryptoKeyPair;
let set: typeof stores;

/** Apple: what it was asked, and what it answers to each token. */
function apple(answers: Record<string, [number, string?]> = {}) {
  const asked: { token: string; url: string; headers: Record<string, string>; body: string }[] = [];
  const ask: Ask = async (url, init) => {
    const token = url.split("/").at(-1)!;
    asked.push({ token, url, headers: init.headers as Record<string, string>, body: init.body as string });
    const [status, reason] = answers[token] ?? [200];
    if (status === 0) throw new Error("no way there");
    return new Response(reason ? JSON.stringify({ reason }) : null, { status });
  };
  return { asked, ask, answers, tokens: () => asked.splice(0).map((a) => a.token).sort() };
}
const tell = (h: Holder, token: string | null, gateway = "production") => h.ask("POST", "/api/notify", token === null ? { token } : { token, gateway });
const waiting = async () => (await env.DB.prepare("SELECT count(*) AS n FROM notices").first<{ n: number }>())!.n;

beforeEach(async () => {
  await empty();
  v = await setUpVault();
  pad = (await enrol("passphrase", v.words, "Pad")).device;
  pair ??= (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
  const pem = toBase64(new Uint8Array((await crypto.subtle.exportKey("pkcs8", pair.privateKey)) as ArrayBuffer)).replace(/(.{64})/g, "$1\n");
  set = { ...stores, DB: env.DB, MAIL: env.MAIL, APNS_KEY_P8: `-----BEGIN PRIVATE KEY-----\n${pem}\n-----END PRIVATE KEY-----\n`, APNS_KEY_ID: "KEY1234567", APNS_TEAM_ID: "TEAM123456", APNS_TOPIC: "example.app" };
});

describe("notices", () => {
  it("NTF-01: each device that asked is told once of each new message, and of nothing but that there is one", async () => {
    await tell(v.phone, PHONE);
    await tell(pad, PAD, "development");
    const a = apple();
    const { id } = await arrive({ subject: "Zanzibar", from: "Quentin <q@secret.example>", text: "481516" });
    expect(await send(set, T0, a.ask)).toBe(2);
    expect(a.asked.map((x) => x.url).sort()).toEqual([`https://api.push.apple.com/3/device/${PHONE}`, `https://api.sandbox.push.apple.com/3/device/${PAD}`]);
    for (const x of a.asked) {
      expect(JSON.parse(x.body)).toEqual({ aps: { alert: "New mail", sound: "default", "content-available": 1 }, id });
      expect(x.headers).toMatchObject({ "apns-topic": "example.app", "apns-push-type": "alert", "apns-collapse-id": id });
      expect(JSON.stringify(x)).not.toMatch(/zanzibar|quentin|secret|481516|mine\.example/i);
    }
    a.tokens();
    // again, to another address, and by the tick: nothing more to say
    await arrive({ subject: "Zanzibar", from: "Quentin <q@secret.example>", text: "481516" });
    await arrive({ subject: "Zanzibar", from: "Quentin <q@secret.example>", text: "481516" }, "other@mine.example");
    expect([await send(set, T0, a.ask), a.tokens()]).toEqual([0, []]);
  });

  it("the signature is one that Apple can check, and is used again for fifty minutes", async () => {
    await tell(v.phone, PHONE);
    const a = apple();
    for (const [id, at] of [["1@x", 0], ["2@x", 49], ["3@x", 51]] as const) {
      await arrive({ id }, undefined, T0 + at * 60_000);
      await send(set, T0 + at * 60_000, a.ask);
    }
    const [one, two, three] = a.asked.map((x) => x.headers.authorization!.replace("bearer ", ""));
    expect([one === two, one === three]).toEqual([true, false]);
    const [head, body, mark] = one!.split(".") as [string, string, string];
    const read = (s: string) => Uint8Array.from(atob(s.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
    expect(JSON.parse(new TextDecoder().decode(read(head)))).toEqual({ alg: "ES256", kid: "KEY1234567" });
    expect(JSON.parse(new TextDecoder().decode(read(body)))).toEqual({ iss: "TEAM123456", iat: T0 / 1000 });
    expect(await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, pair.publicKey, read(mark), new TextEncoder().encode(`${head}.${body}`))).toBe(true);
  });

  it("NTF-03: nobody is told who has not asked, who stopped asking, who was shut out, or an assistant", async () => {
    const a = apple();
    const after = async (id: string) => (await arrive({ id }), await send(set, T0, a.ask), a.tokens());
    expect(await after("1@x")).toEqual([]);
    await tell(v.phone, PHONE);
    await tell(pad, PAD);
    expect(await after("2@x")).toEqual([PHONE, PAD].sort());
    expect((await tell(v.phone, null)).ok).toBe(true);
    expect(await after("3@x")).toEqual([PAD]);
    // a notice was waiting when it was shut out
    await arrive({ id: "4@x" });
    expect(await waiting()).toBe(1);
    const next = await nextEpoch((await v.phone.ask("GET", "/api/holders")) as never, [pad.id]);
    expect((await v.phone.ask("POST", "/api/revoke", { ids: [pad.id], epoch: next.epoch, keys: next.keys })).ok).toBe(true);
    expect(await after("5@x")).toEqual([]);
    expect((await tell(pad, PAD)).error).toBe("revoked");
  });

  it("a locked device is still told, and unlocked again it is told once, under its new name", async () => {
    await tell(v.phone, PHONE);
    const a = apple();
    await arrive({ id: "1@x" });
    await send(set, T0, a.ask);
    expect(a.tokens()).toEqual([PHONE]);
    // the same phone, as another device: the token goes with it
    await tell(pad, PHONE);
    await arrive({ id: "2@x" });
    await send(set, T0, a.ask);
    expect(a.tokens()).toEqual([PHONE]);
    expect(await env.DB.prepare("SELECT holder FROM notified").all().then((r) => r.results)).toEqual([{ holder: pad.id }]);
  });

  it("what Apple cannot take now is sent later, for an hour; what it will never take is not sent again", async () => {
    await tell(v.phone, PHONE);
    await tell(pad, PAD);
    const a = apple({ [PHONE]: [503], [PAD]: [410, "Unregistered"] });
    await arrive({ id: "1@x" });
    expect(await send(set, T0, a.ask)).toBe(0);
    expect(a.tokens()).toEqual([PHONE, PAD].sort());
    expect(await env.DB.prepare("SELECT token FROM notified").all().then((r) => r.results)).toEqual([{ token: PHONE }]);
    a.answers[PHONE] = [0];
    expect([await send(set, T0 + 1, a.ask), a.tokens()]).toEqual([0, [PHONE]]);
    a.answers[PHONE] = [200];
    expect([await send(set, T0 + 2, a.ask), a.tokens()]).toEqual([1, [PHONE]]);
    expect(await waiting()).toBe(0);
    await arrive({ id: "2@x" });
    expect([await send(set, T0 + 3_600_000, a.ask), a.tokens(), await waiting()]).toEqual([0, [], 0]);
    // not what it should have been: no sense in asking again
    a.answers[PHONE] = [400, "PayloadTooLarge"];
    await arrive({ id: "3@x" });
    await send(set, T0, a.ask);
    expect([a.tokens(), await waiting()]).toEqual([[PHONE], 0]);
  });

  it("two that send at the same moment send each notice once", async () => {
    await tell(v.phone, PHONE);
    for (let i = 0; i < 20; i++) await arrive({ id: `${i}@x` });
    const a = apple();
    const took = await Promise.all([1, 2, 3].map(() => send(set, T0, a.ask)));
    expect(took.reduce((x, y) => x + y)).toBe(20);
    expect(new globalThis.Set(a.asked.map((x) => x.headers["apns-collapse-id"])).size).toBe(20);
    expect(a.asked).toHaveLength(20);
  });

  it("mail that D1 did not take at first is told of when its row is written, once", async () => {
    await tell(v.phone, PHONE);
    const { db, next } = unreliable(env.DB);
    next("refuse");
    expect((await arrive({}, undefined, T0, { ...stores, DB: db, MAIL: env.MAIL })).kept).toBe("later");
    expect(await waiting()).toBe(0);
    expect(await replayPending({ ...stores, DB: env.DB, MAIL: env.MAIL })).toBe(1);
    const a = apple();
    expect([await send(set, T0, a.ask), a.tokens()]).toEqual([1, [PHONE]]);
    // D1 wrote it and its answer was lost: told of at once, and not again when the note of it is gone through
    next("lose-the-answer");
    expect((await arrive({ id: "lost@x" }, undefined, T0, { ...stores, DB: db, MAIL: env.MAIL })).kept).toBe("later");
    expect([await send(set, T0, a.ask), a.tokens()]).toEqual([1, [PHONE]]);
    expect(await replayPending({ ...stores, DB: env.DB, MAIL: env.MAIL })).toBe(1);
    expect([await send(set, T0, a.ask), a.tokens()]).toEqual([0, []]);
    // a vault with no key of Apple's: none of them waits
    await arrive({ id: "none@x" });
    await tick({ ...stores, DB: env.DB, MAIL: env.MAIL }, T0 + 1);
    expect(await waiting()).toBe(0);
  });

  it("the sender's server is answered before Apple is, and a failing Apple refuses no mail", async () => {
    await tell(v.phone, PHONE);
    const raw = letter({});
    const later: Promise<unknown>[] = [];
    await receive({ to: "owner@mine.example", rawSize: raw.length, raw: new Response(raw as Uint8Array<ArrayBuffer>).body!, setReject() {} } as unknown as ForwardableEmailMessage, { ...stores, DB: env.DB, MAIL: env.MAIL }, T0, (w) => later.push(w));
    // the notice, the count for health, and the domain it came to
    expect(later).toHaveLength(3);
    await Promise.all(later);
    expect((await env.DB.prepare("SELECT count(*) AS n FROM messages").first<{ n: number }>())!.n).toBe(1);
  });

  it("refuses what is no token, and `mvault` with the passphrase, which is no device", async () => {
    for (const bad of [{}, { token: "xyz", gateway: "production" }, { token: PHONE }, { token: PHONE, gateway: "elsewhere" }, { token: PHONE.toUpperCase(), gateway: "production" }, { token: "a".repeat(202), gateway: "production" }]) {
      expect((await v.phone.ask("POST", "/api/notify", bad)).status).toBe(400);
    }
    const secret = crypto.getRandomValues(new Uint8Array(32));
    const { ask, raw } = await import("../support/client");
    expect((await ask("POST", "/api/unlock", { by: "passphrase", proof: toBase64(v.words.secret), session: toBase64(secret) })).ok).toBe(true);
    const got = await raw("POST", "/api/notify", { token: PHONE, gateway: "production" }, { "x-mailvault-credential": `Vault ${toBase64(secret)}` }, owner);
    expect(await got.json()).toEqual({ ok: false, error: "not-allowed" });
    expect(payload("x").aps.alert).toBe("New mail");
  });
});
