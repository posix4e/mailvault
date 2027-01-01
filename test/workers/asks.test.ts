// An assistant that asks: its requests wait for one of the owner's devices, and it reads only what that device answers.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { api, ROUTES } from "../../src/api";
import { DENIED_WITHIN, KEPT, MOST_A_DAY, MOST_DENIED, TAKE_UP, TELL_ALL, WAIT } from "../../src/ask/asks";
import { tick } from "../../src/jobs/tick";
import { ASKING, payload } from "../../src/notify/apple";
import { importPublicKey, seal } from "../../src/seal/hpke";
import { fromBase64, toBase64 } from "../../src/store/ingest";
import { enrol, Holder, lock, machine, owner, setUpVault, type Set } from "../support/client";
import { arrive, empty, stores, T0 } from "../support/vault";

let v: Set;
let dot: Holder;
const hex = () => [...crypto.getRandomValues(new Uint8Array(16))].map((b) => b.toString(16).padStart(2, "0")).join("");
const utf8 = (s: string) => new TextEncoder().encode(s);

async function assistant(name: string, ...abilities: string[]): Promise<Holder> {
  const h = await Holder.make(name);
  expect(await v.phone.ask("POST", "/api/assistants", { assistant: h.note(), abilities, keys: [] })).toMatchObject({ ok: true });
  return h;
}

/** A request as `mvault` makes one: its words sealed to the epoch's key. */
async function request(words: object, more: object = {}) {
  const key = await dot.ask("GET", "/api/asks/key", undefined, machine);
  const id = hex();
  const sealed = await seal(await importPublicKey(fromBase64(key.public)), utf8("MailVault 3 ask"), utf8(`${id}\n${key.epoch}`), utf8(JSON.stringify(words)));
  return { id, epoch: key.epoch as number, sealed: toBase64(sealed), queries: 1, described: false, ...more };
}
const asks = (at: number, as: Holder = dot) => (r: object) => as.ask("POST", "/api/asks", r, machine, at);
const state = async (id: string, at: number, as: Holder = dot) => (await as.ask("GET", `/api/asks/${id}`, undefined, machine, at)).state as string;
const decide = (id: string, allow: boolean, at: number, by: Holder = v.phone, verdict = "none") => by.ask("POST", "/api/asks/decide", { id, allow, verdict }, owner, at);

async function answer(id: string, bytes: Uint8Array, at: number, by: Holder = v.phone): Promise<{ status: number; ok: boolean; error?: string }> {
  const q = new Request(`https://vault.example/api/answers?id=${id}`, { method: "POST", headers: { "x-mailvault-credential": `Vault ${toBase64(by.secret)}`, "content-length": String(bytes.length) }, body: bytes });
  const r = await api(q, new URL(q.url), { ...stores, DB: env.DB, MAIL: env.MAIL }, owner, at);
  return { status: r.status, ...((await r.json()) as { ok: boolean; error?: string }) };
}
async function fetched(id: string, at: number, as: Holder = dot): Promise<Uint8Array | number> {
  const q = new Request(`https://vault.example/api/answers/${id}`, { headers: { "x-mailvault-credential": `Vault ${toBase64(as.secret)}` } });
  const r = await api(q, new URL(q.url), { ...stores, DB: env.DB, MAIL: env.MAIL }, machine, at);
  if (r.status !== 200) {
    await r.body?.cancel();
    return r.status;
  }
  return new Uint8Array(await r.arrayBuffer());
}
const notices = async () => (await env.DB.prepare("SELECT msg, holder FROM notices ORDER BY holder").all<{ msg: string; holder: string }>()).results;

beforeEach(async () => {
  await empty();
  v = await setUpVault();
  dot = await assistant("Dot", "ask");
});

describe("an assistant that asks", () => {
  it("holds no key, is refused every list, search and message, and reads only an answer made for it [CLI-19]", async () => {
    const { id } = await arrive({});
    expect((await env.DB.prepare("SELECT count(*) AS n FROM epoch_keys WHERE holder = ?1").bind(dot.id).first<{ n: number }>())!.n).toBe(0);
    // whatever `read` opens is closed to it
    for (const r of ROUTES.filter((x) => x.who === "read")) {
      const got = await dot.ask(r.method, r.path.replace("{id}", id) + (r.path === "/api/log" ? "?after=0" : ""), r.method === "POST" ? {} : undefined, machine);
      expect([r.path, got.status, got.error]).toEqual([r.path, 403, "not-allowed"]);
    }
    expect(ROUTES.filter((x) => x.who === "read").map((r) => r.path)).toEqual(expect.arrayContaining(["/api/keys", "/api/mail", "/api/log", "/api/list", "/api/mail/{id}", "/api/index", "/api/cards", "/api/pieces/{id}", "/api/rows", "/api/drafts", "/api/files"]));
    // it cannot be made to read as well, nor slipped a key
    const both = await Holder.make("Both");
    expect((await v.phone.ask("POST", "/api/assistants", { assistant: both.note(), abilities: ["ask", "read"], keys: [await lock(1, v.phone.epochs.get(1)!, both)] })).status).toBe(400);
    const slipped = await Holder.make("Slipped");
    expect((await v.phone.ask("POST", "/api/assistants", { assistant: slipped.note(), abilities: ["ask"], keys: [await lock(1, v.phone.epochs.get(1)!, slipped)] })).error).toBe("raced");
    // an answer is its own: another assistant that asks does not get it, and one that reads by itself has nothing to ask
    const r = await request({ queries: [{ kind: "list" }] });
    expect(await asks(T0)(r)).toMatchObject({ ok: true, id: r.id, until: T0 + WAIT });
    expect((await decide(r.id, true, T0 + 1)).ok).toBe(true);
    expect((await answer(r.id, utf8("sealed to Dot"), T0 + 2)).ok).toBe(true);
    const duet = await assistant("Duet", "ask");
    expect([await fetched(r.id, T0 + 3, duet), await state(r.id, T0 + 3, duet)]).toEqual([404, undefined]);
    expect(new TextDecoder().decode((await fetched(r.id, T0 + 3)) as Uint8Array)).toBe("sealed to Dot");
    const reader = await Holder.make("Reader");
    expect((await v.phone.ask("POST", "/api/assistants", { assistant: reader.note(), abilities: ["read"], keys: [await lock(1, v.phone.epochs.get(1)!, reader)] })).ok).toBe(true);
    expect((await reader.ask("POST", "/api/asks", await request({}), machine)).status).toBe(403);
    // and a device does not ask itself
    expect((await v.phone.ask("POST", "/api/asks", await request({}))).status).toBe(403);
  });

  it("CLI-20: one request is one approval, and until a device allows it there is nothing to fetch", async () => {
    const r = await request({ why: "", queries: [{ kind: "search", line: "from:acme" }] });
    expect((await asks(T0)(r)).ok).toBe(true);
    expect([await state(r.id, T0 + 1), await fetched(r.id, T0 + 1)]).toEqual(["pending", 404]);
    // the device sees it, sealed, with whose it is and the key its answer is sealed to
    const seen = (await v.phone.ask("GET", "/api/asks", undefined, owner, T0 + 2)).asks;
    expect(seen).toEqual([{ id: r.id, who: dot.id, name: "Dot", public: toBase64(dot.point), at: T0, until: T0 + WAIT, epoch: 1, sealed: r.sealed, queries: 1, described: false }]);
    // allowed, and still nothing until that device has answered
    expect((await decide(r.id, true, T0 + 3, v.phone, "fits")).ok).toBe(true);
    expect([await state(r.id, T0 + 4), await fetched(r.id, T0 + 4)]).toEqual(["claimed", 404]);
    expect((await v.phone.ask("GET", "/api/asks", undefined, owner, T0 + 4)).asks).toEqual([]);
    expect((await answer(r.id, new Uint8Array([1, 2, 3]), T0 + 5)).ok).toBe(true);
    expect([await state(r.id, T0 + 6), await fetched(r.id, T0 + 6)]).toEqual(["answered", new Uint8Array([1, 2, 3])]);
    // asked again with the same id, it is the same request; the id with other words is refused
    expect(await asks(T0 + 7)(r)).toMatchObject({ ok: true, until: T0 + WAIT });
    expect((await asks(T0 + 7)({ ...(await request({})), id: r.id })).error).toBe("op-reused");
    // denied: nothing, ever
    const no = await request({ queries: [{ kind: "list" }] });
    await asks(T0)(no);
    expect((await decide(no.id, false, T0 + 1)).ok).toBe(true);
    expect([await state(no.id, T0 + 2), await fetched(no.id, T0 + 2), (await answer(no.id, new Uint8Array([1]), T0 + 2)).error]).toEqual(["denied", 404, "not-yours"]);
    // more than 20 queries, none, or more waiting at once than five
    for (const queries of [0, 21, 1.5, "2"]) expect((await asks(T0)(await request({}, { queries, described: true }))).status).toBe(400);
    for (let i = 0; i < 5; i++) expect((await asks(T0 + 10)(await request({}))).ok).toBe(true);
    expect(await asks(T0 + 10)(await request({}))).toMatchObject({ status: 409, error: "too-many" });
  });

  it("CLI-21: the vault refuses a batch that does not say what it is doing and why", async () => {
    expect(await asks(T0)(await request({}, { queries: 2, described: false }))).toMatchObject({ status: 400, error: "undescribed" });
    expect((await asks(T0)(await request({}, { queries: 2, described: true }))).ok).toBe(true);
    expect((await asks(T0)(await request({}, { queries: 1, described: false }))).ok).toBe(true);
    expect((await env.DB.prepare("SELECT count(*) AS n FROM asks").first<{ n: number }>())!.n).toBe(2);
  });

  it("CLI-23: a device in use is left to take a request up; when none does in ten seconds, none is in use, or it still waits after thirty, every device with notices on is told once, and only that an assistant is asking", async () => {
    const pad = (await enrol("passphrase", v.words, "Pad")).device;
    await v.phone.ask("POST", "/api/notify", { token: "ab".repeat(32), gateway: "production" });
    await pad.ask("POST", "/api/notify", { token: "cd".repeat(32), gateway: "production" });
    // nobody in use: told at once
    const a = await request({});
    await asks(T0)(a);
    expect(await notices()).toEqual([{ msg: "ask", holder: pad.id }, { msg: "ask", holder: v.phone.id }].sort((x, y) => x.holder.localeCompare(y.holder)));
    expect(payload("ask")).toEqual(ASKING);
    expect(JSON.stringify(ASKING)).toBe('{"aps":{"alert":"An assistant is asking","sound":"default","content-available":1},"ask":true}');
    // decided: nobody is told of it any more
    await decide(a.id, false, T0 + 1);
    expect(await notices()).toEqual([]);
    // the pad is in front: it says so by asking, and a new request is left to it
    expect((await pad.ask("GET", "/api/asks?front=1", undefined, owner, T0 + 1000)).asks).toEqual([]);
    const b = await request({});
    await asks(T0 + 2000)(b);
    expect(await notices()).toEqual([]);
    expect([await state(b.id, T0 + 2000 + TAKE_UP - 1), await notices()]).toEqual(["pending", []]);
    // it did not take it up in ten seconds: all are told, once
    expect([await state(b.id, T0 + 2000 + TAKE_UP), (await notices()).length]).toEqual(["pending", 2]);
    await env.DB.prepare("DELETE FROM notices").run();
    expect([await state(b.id, T0 + 2000 + TAKE_UP + 2000), await notices()]).toEqual(["pending", []]);
    // one that a device in use did take up is left to it at first; still waiting after thirty seconds, it is told to
    // all, once: a device left open with nobody at it is in use as far as the vault can tell
    await pad.ask("GET", "/api/asks?front=1", undefined, owner, T0 + 200_000);
    const c = await request({});
    await asks(T0 + 201_000)(c);
    expect((await pad.ask("GET", "/api/asks?front=1", undefined, owner, T0 + 203_000)).asks.map((x: { id: string }) => x.id)).toEqual([c.id]);
    expect([await state(c.id, T0 + 201_000 + TAKE_UP + 5000), await notices()]).toEqual(["pending", []]);
    expect([await state(c.id, T0 + 201_000 + TELL_ALL - 1), await notices()]).toEqual(["pending", []]);
    expect([await state(c.id, T0 + 201_000 + TELL_ALL), (await notices()).length]).toEqual(["pending", 2]);
    await env.DB.prepare("DELETE FROM notices").run();
    expect([await state(c.id, T0 + 201_000 + TELL_ALL + 5000), await notices()]).toEqual(["pending", []]);
    // a device that only fetched in the background, or went aside, is not in use
    await pad.ask("GET", "/api/asks?front=0", undefined, owner, T0 + 400_000);
    await v.phone.ask("GET", "/api/asks", undefined, owner, T0 + 400_000);
    await asks(T0 + 401_000)(await request({}));
    expect((await notices()).length).toBe(2);
  });

  it("CLI-23: the first decision stands, whichever device made it, and only that device answers", async () => {
    const pad = (await enrol("passphrase", v.words, "Pad")).device;
    const r = await request({});
    await asks(T0)(r);
    expect((await decide(r.id, true, T0 + 1, pad)).ok).toBe(true);
    expect(await decide(r.id, false, T0 + 2)).toMatchObject({ status: 409, error: "already" });
    expect((await decide(r.id, true, T0 + 2, pad)).ok).toBe(true);
    expect(await answer(r.id, new Uint8Array([9]), T0 + 3)).toMatchObject({ status: 403, error: "not-yours" });
    expect((await answer(r.id, new Uint8Array([7]), T0 + 3, pad)).ok).toBe(true);
    expect((await answer(r.id, new Uint8Array([7]), T0 + 4, pad)).ok).toBe(true);
    expect(await fetched(r.id, T0 + 5)).toEqual(new Uint8Array([7]));
    expect((await decide(hex(), true, T0)).status).toBe(404);
    expect((await decide(r.id, true, T0, v.phone, "certainly")).status).toBe(400);
  });

  it("after three denials in ten minutes an assistant is refused until ten minutes after the last, and another assistant is not; and it may ask 200 times a day [CLI-27]", async () => {
    const duet = await assistant("Duet", "ask");
    for (let i = 0; i < MOST_DENIED; i++) {
      const r = await request({});
      expect(await asks(T0 + i * 1000)(r)).toMatchObject({ ok: true });
      expect((await decide(r.id, false, T0 + i * 1000 + 1)).ok).toBe(true);
    }
    const last = T0 + (MOST_DENIED - 1) * 1000 + 1;
    expect(await asks(last + 1)(await request({}))).toMatchObject({ status: 429, error: "wait" });
    expect(await asks(last + DENIED_WITHIN - 1)(await request({}))).toMatchObject({ status: 429, error: "wait" });
    expect((await v.phone.ask("GET", "/api/asks", undefined, owner, last + 2)).asks).toEqual([]);
    expect(await asks(last + 1, duet)({ ...(await request({})) })).toMatchObject({ ok: true });
    const again = await request({});
    expect(await asks(last + DENIED_WITHIN)(again)).toMatchObject({ ok: true });
    // allowed ones do not count against it, and two denials are not three
    expect((await decide(again.id, true, last + DENIED_WITHIN + 1)).ok).toBe(true);
    // a day's worth: the rows are written as the vault would have, each answered long ago
    const day = T0 + 10 * 86_400_000;
    const rows = Array.from({ length: MOST_A_DAY }, (_, i) => env.DB.prepare("INSERT INTO asks (id, who, at, epoch, sealed, queries, described, state, by, decided_at) VALUES (?1, ?2, ?3, 1, x'00', 1, 0, 'claimed', ?4, ?3)").bind(hex(), dot.id, day + i, v.phone.id));
    await env.DB.batch(rows.slice(0, MOST_A_DAY - 1));
    expect(await asks(day + 1000)(await request({}))).toMatchObject({ ok: true });
    expect(await asks(day + 2000)(await request({}))).toMatchObject({ status: 429, error: "too-many-today" });
    expect(await asks(day + 2000, duet)(await request({}))).toMatchObject({ ok: true });
    expect(await asks(day + 86_400_000 + 1001)(await request({}))).toMatchObject({ ok: true });
  });

  it("CLI-25: what nobody allowed in two minutes is refused, what was allowed and not answered in two more as well, and an answer is kept ten minutes", async () => {
    const late = await request({});
    await asks(T0)(late);
    expect(await state(late.id, T0 + WAIT - 1)).toBe("pending");
    expect(await state(late.id, T0 + WAIT)).toBe("expired");
    expect((await v.phone.ask("GET", "/api/asks", undefined, owner, T0 + WAIT)).asks).toEqual([]);
    expect(await decide(late.id, true, T0 + WAIT)).toMatchObject({ status: 404, error: "gone" });
    expect(await fetched(late.id, T0 + WAIT + 1)).toBe(404);

    const slow = await request({});
    await asks(T0)(slow);
    expect((await decide(slow.id, true, T0 + 1000)).ok).toBe(true);
    expect(await state(slow.id, T0 + 1000 + WAIT - 1)).toBe("claimed");
    expect(await state(slow.id, T0 + 1000 + WAIT)).toBe("expired");
    expect(await answer(slow.id, new Uint8Array([1]), T0 + 1000 + WAIT)).toMatchObject({ status: 404, error: "gone" });
    expect([await fetched(slow.id, T0 + 1000 + WAIT + 1), await env.MAIL.head(`a/${slow.id}`)]).toEqual([404, null]);

    const kept = await request({});
    await asks(T0)(kept);
    await decide(kept.id, true, T0 + 1);
    await answer(kept.id, new Uint8Array([4, 2]), T0 + 2);
    expect(await fetched(kept.id, T0 + 2 + KEPT - 1)).toEqual(new Uint8Array([4, 2]));
    expect(await fetched(kept.id, T0 + 2 + KEPT)).toBe(404);
    await tick({ ...stores, DB: env.DB, MAIL: env.MAIL }, T0 + 2 + KEPT);
    expect(await env.MAIL.head(`a/${kept.id}`)).toBeNull();
    // a revoked assistant's request is shown to nobody and cannot be allowed
    const gone = await request({});
    await asks(T0 + 900_000)(gone);
    await env.DB.prepare("UPDATE holders SET revoked_at = ?1 WHERE id = ?2").bind(T0, dot.id).run();
    expect((await v.phone.ask("GET", "/api/asks", undefined, owner, T0 + 900_001)).asks).toEqual([]);
    expect((await decide(gone.id, true, T0 + 900_001)).ok).toBe(false);
  });

  it("CLI-26: each request is listed for the owner with when, what became of it and on which device, and its words stay sealed in all that is stored", async () => {
    const a = await request({ why: "Looking for the Zanzibar invoice", queries: [{ kind: "search", line: "from:quentin zanzibar" }, { kind: "list" }] }, { queries: 2, described: true });
    const b = await request({ queries: [{ kind: "list" }] });
    const c = await request({ queries: [{ kind: "list" }] });
    await asks(T0)(a);
    await asks(T0 + 1)(b);
    await asks(T0 + 2)(c);
    await decide(a.id, true, T0 + 3, v.phone, "differs");
    await answer(a.id, utf8("an answer, sealed by the device"), T0 + 4);
    await decide(b.id, false, T0 + 5);
    const listed = (await v.phone.ask("GET", `/api/did?who=${dot.id}`, undefined, owner, T0 + WAIT + 10)).asked;
    expect(listed).toEqual([
      { id: c.id, at: T0 + 2, queries: 1, state: "expired", by: null, verdict: null, epoch: 1, sealed: c.sealed },
      { id: b.id, at: T0 + 1, queries: 1, state: "denied", by: v.phone.id, verdict: "none", epoch: 1, sealed: b.sealed },
      { id: a.id, at: T0, queries: 2, state: "answered", by: v.phone.id, verdict: "differs", epoch: 1, sealed: a.sealed },
    ]);
    expect((await dot.ask("GET", `/api/did?who=${dot.id}`, undefined, machine)).status).toBe(403);
    let seen = "";
    const latin = (x: ArrayBuffer | number[]) => new TextDecoder("latin1").decode(x instanceof ArrayBuffer ? x : new Uint8Array(x));
    for (const row of (await env.DB.prepare("SELECT * FROM asks").all()).results) for (const x of Object.values(row)) seen += Array.isArray(x) ? latin(x as number[]) : `${String(x)}\n`;
    for (const o of (await env.MAIL.list()).objects) seen += o.key + latin(await (await env.MAIL.get(o.key))!.arrayBuffer());
    expect(seen).toContain(a.id);
    for (const word of ["zanzibar", "quentin", "invoice", "looking", "search"]) expect(seen.toLowerCase()).not.toContain(word);
  });
});
