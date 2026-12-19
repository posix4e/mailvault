// Entries of the spec that several parts make true together, each shown whole in one place.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { api, ROUTES } from "../../src/api";
import { needs } from "../../src/health";
import { tick } from "../../src/jobs/tick";
import { DAY, toBase64, type Stores } from "../../src/store/ingest";
import { Holder, lock, owner, raw, machine, setUpVault, type Set } from "../support/client";
import { CLIENT, Google, REDIRECT, SECRET, VERIFIER } from "../support/google";
import { empty, letter, stores, T0 } from "../support/vault";

let v: Set;
const hex = () => [...crypto.getRandomValues(new Uint8Array(16))].map((b) => b.toString(16).padStart(2, "0")).join("");
async function assistant(...abilities: string[]): Promise<Holder> {
  const h = await Holder.make("Claude");
  const keys = abilities.includes("read") ? [await lock(1, v.phone.epochs.get(1)!, h)] : [];
  expect(await v.phone.ask("POST", "/api/assistants", { assistant: h.note(), abilities, keys })).toMatchObject({ ok: true });
  return h;
}
const notices = async () => (await env.DB.prepare("SELECT count(*) AS n FROM notices").first<{ n: number }>())!.n;

beforeEach(async () => {
  await empty();
  v = await setUpVault();
});

describe("assistants", () => {
  it("none can send, answer an invitation, unsubscribe, expire, block, or change settings, devices or Gmail, whatever it was given [CLI-06]", async () => {
    const claude = await assistant("read", "draft", "act");
    // Sending is how an invitation is answered and a list written to; nothing else here reaches anybody outside.
    const owners = ROUTES.filter((r) => r.who === "owner").map((r) => `${r.method} ${r.path}`);
    for (const must of ["POST /api/send", "POST /api/send/settle", "POST /api/senders", "POST /api/rulings", "POST /api/prefs", "POST /api/assistants", "POST /api/revoke", "POST /api/notify", "POST /api/gmail/connect", "POST /api/gmail/disconnect", "POST /api/gmail/retry"]) expect(owners).toContain(must);
    for (const r of ROUTES.filter((x) => x.who === "owner")) {
      const got = await raw(r.method, r.path.replace("{id}", hex()), r.method === "POST" ? {} : undefined, { "x-mailvault-credential": `Vault ${toBase64(claude.secret)}` }, machine);
      expect([r.path, got.status]).toEqual([r.path, 403]);
      await got.body?.cancel();
    }
    expect(await claude.ask("POST", "/api/ops", { op: hex(), do: { act: "expire", ids: [hex()] } }, machine)).toMatchObject({ status: 403, error: "not-allowed" });
  });

  it("with `act` one can also box and report junk and take each back, only a keep of its own, many only when counted, and Gmail is not changed by it [CLI-05]", async () => {
    const g = new Google();
    const on = { ...stores, DB: env.DB, MAIL: env.MAIL, GMAIL_SECRET: "a gmail secret for the tests and nothing else", GOOGLE: g.ask } as Stores;
    const call = async (as: Holder, path: string, body: unknown, now = T0) => {
      const q = new Request(`https://vault.example${path}`, { method: "POST", headers: { "x-mailvault-credential": `Vault ${toBase64(as.secret)}` }, body: JSON.stringify(body) });
      return (await (await api(q, new URL(q.url), on, owner, now)).json()) as Record<string, any>;
    };
    await call(v.phone, "/api/gmail/connect", { client: CLIENT, secret: SECRET, code: g.code("me@gmail.example"), verifier: VERIFIER, redirect: REDIRECT });
    await call(v.phone, "/api/prefs", { gmailArchive: true });
    const gid = g.deliver("me@gmail.example", letter({ id: "g@x" }));
    await tick(on, T0 + 1000);
    const { id } = (await env.DB.prepare("SELECT msg AS id FROM gmail_ids").first<{ id: string }>())!;
    const claude = await assistant("read", "act");
    const act = (as: Holder, what: object) => call(as, "/api/ops", { op: hex(), do: what }, T0 + 2000);
    for (const [what, back] of [[{ act: "junk", as: "spam" }, "notjunk"], [{ act: "done" }, "undone"], [{ act: "toread" }, "untoread"], [{ act: "snooze", until: T0 + DAY }, "unsnooze"], [{ act: "keep", until: null }, "unkeep"]] as const) {
      expect((await act(claude, { ...what, ids: [id] })).changed).toEqual([id]);
      expect((await act(claude, { act: back, ids: [id] })).changed).toEqual([id]);
    }
    await act(v.phone, { act: "keep", ids: [id], until: null });
    expect(await act(claude, { act: "unkeep", ids: [id] })).toMatchObject({ changed: [], skipped: [{ id, why: "not-yours" }] });
    expect((await call(claude, "/api/boxes", { address: "me@gmail.example", on: true })).ok && (await call(claude, "/api/boxes", { address: "me@gmail.example", on: false })).ok).toBe(true);
    // the whole Inbox only by the number it was told
    expect((await act(claude, { act: "sweep", asOf: 1e9, count: 7 })).error).toBe("count-changed");
    expect((await act(claude, { act: "sweep", asOf: 1e9, count: 1 })).changed).toEqual([id]);
    await tick(on, T0 + 60_000);
    expect(g.changes().filter((c) => c.url.includes("/modify"))).toEqual([]);
    expect(g.labels("me@gmail.example", gid)).toContain("INBOX");
  });
});

describe("notifications", () => {
  it("boxed, junk, imported, sent and duplicate mail does not notify; one that a second delivery brings into the Inbox does, once [NTF-02]", async () => {
    await env.DB.prepare("INSERT INTO notified (holder, token, gateway, at) VALUES (?1, 't', 'production', 1)").bind(v.phone.id).run();
    await v.phone.ask("POST", "/api/boxes", { address: "hub@mine.example", on: true, mine: true });
    await v.phone.ask("POST", "/api/rulings", { sender: "pest@ads.example", what: "block" });
    // without Apple's key nobody is told, so what waits is looked at here before the next thing happens
    const told = async (what: () => Promise<unknown>) => {
      await env.DB.prepare("DELETE FROM notices").run();
      await what();
      return notices();
    };
    const { ingest } = await import("../../src/store/ingest");
    const put = (id: string, o: object = {}) => ingest(stores, { raw: letter({ id }), address: "owner@mine.example", folder: "in", at: T0, ...o });
    expect(await told(() => put("a@x"))).toBe(1);
    expect(await told(() => put("a@x"))).toBe(0);
    expect(await told(() => put("a@x", { address: "second@mine.example" }))).toBe(0);
    expect(await told(() => put("b@x", { address: "hub@mine.example" }))).toBe(0);
    expect(await told(() => put("b@x"))).toBe(1);
    expect(await told(() => put("b@x", { address: "third@mine.example" }))).toBe(0);
    expect(await told(() => ingest(stores, { raw: letter({ id: "c@x", from: "P <pest@ads.example>" }), address: "owner@mine.example", folder: "in", at: T0 }))).toBe(0);
    expect(await told(() => put("d@x", { junk: "gmail" }))).toBe(0);
    expect(await told(() => put("e@x", { folder: "sent" }))).toBe(0);
    // the import's own way in
    const row = { id: hex(), folder: "in", at: T0, size: 1, addresses: ["owner@mine.example"], epoch: 1, envelope: toBase64(new Uint8Array(200)), expires: null, claim: null, card: toBase64(new Uint8Array(200)), events: [], gmail: false };
    const mover = await Holder.make("Import");
    await v.phone.ask("POST", "/api/assistants", { assistant: mover.note(), abilities: ["import"], keys: [] });
    const note = JSON.stringify({ brought: [{ old: "01HZZZZZZZZZZZZZZZZZZZZZZZ", seen: 1, why: null, marks: { done: null, snooze: null, toread: null, junk: null, kept: false, expires: null }, row, piece: false, bytes: 0 }] });
    const before = (await env.DB.prepare("SELECT count(*) AS n FROM messages").first<{ n: number }>())!.n;
    expect(await told(async () => {
      const text = new TextEncoder().encode(note);
      const all = new Uint8Array(4 + text.length);
      new DataView(all.buffer).setUint32(0, text.length);
      all.set(text, 4);
      const q = new Request("https://vault.example/api/import", { method: "POST", headers: { "x-mailvault-credential": `Vault ${toBase64(mover.secret)}` }, body: all });
      const r = await api(q, new URL(q.url), { ...stores, DB: env.DB, MAIL: env.MAIL }, machine, T0);
      expect(((await r.json()) as { ok: boolean }).ok).toBe(true);
    })).toBe(0);
    expect((await env.DB.prepare("SELECT count(*) AS n FROM messages").first<{ n: number }>())!.n).toBe(before + 1);
  });
});

describe("health", () => {
  it("every background failure is recorded with its reason and shown until it is settled, and one failing task does not stop the others [HLT-03]", async () => {
    const broken = { ...stores, DB: env.DB, MAIL: new Proxy(env.MAIL, { get: (t, k) => (k === "list" ? () => Promise.reject(new Error("R2 says: secret@address.example")) : ((x) => (typeof x === "function" ? (x as Function).bind(t) : x))(Reflect.get(t, k))) }) };
    for (let i = 0; i < 3; i++) await tick(broken, T0 + i * 300_000);
    const jobs = (await env.DB.prepare("SELECT name, failures, error FROM jobs").all<{ name: string; failures: number; error: string | null }>()).results;
    expect(jobs.find((j) => j.name === "pending")).toEqual({ name: "pending", failures: 3, error: "failed" });
    expect(jobs.filter((j) => j.name !== "pending").every((j) => j.failures === 0)).toBe(true);
    expect((await needs(env.DB, T0 + 700_000)).needs.map((n) => n.what)).toEqual(["not-stored"]);
    expect(JSON.stringify(jobs)).not.toContain("address.example");
    await tick({ ...stores, DB: env.DB, MAIL: env.MAIL }, T0 + 900_000);
    expect((await needs(env.DB, T0 + 1_000_000)).needs).toEqual([]);
  });
});
