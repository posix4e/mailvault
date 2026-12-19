// The vault's part of search: handing out sealed words, and taking them back put together.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { toBase64 } from "../../src/store/ingest";
import { api } from "../../src/api";
import { owner, setUpVault, type Set } from "../support/client";
import { arrive, empty, stores } from "../support/vault";

let v: Set;
const hex = () => [...crypto.getRandomValues(new Uint8Array(16))].map((b) => b.toString(16).padStart(2, "0")).join("");
const object = new Uint8Array(500).fill(7);
const put = async (note: object, body: Uint8Array = object) => {
  const line = new TextEncoder().encode(`${JSON.stringify(note)}\n`);
  const all = new Uint8Array(line.length + body.length);
  all.set(line);
  all.set(body, line.length);
  const q = new Request("https://vault.example/api/pieces", { method: "POST", headers: { "x-mailvault-credential": `Vault ${toBase64(v.phone.secret)}`, "content-length": String(all.length) }, body: all });
  const got = await api(q, new URL(q.url), { ...stores, DB: env.DB, MAIL: env.MAIL }, owner, 5);
  return (await got.json()) as { ok: boolean; error?: string };
};
const note = (cards: string[], more: object = {}) => ({ id: hex(), low: 1, high: 9, count: Math.max(1, cards.length), epoch: 1, replaces: [], cards, ...more });

beforeEach(async () => {
  await empty();
  v = await setUpVault();
});

describe("the search index at the vault", () => {
  it("SRCH-08: loose words are put together once: of two devices that do it at once the second is refused, and nothing is lost", async () => {
    const ids: string[] = [];
    for (let i = 0; i < 4; i++) ids.push((await arrive({ id: `m${i}@x` }, "owner@mine.example", 1000 + i)).id);
    const page = await v.phone.ask("GET", "/api/cards");
    expect(page.cards.map((c: { id: string }) => c.id)).toEqual([...ids].reverse());
    expect(page.next).toBeNull();
    expect((await v.phone.ask("GET", `/api/cards?after=1002.${ids[2]}`)).cards.map((c: { id: string }) => c.id)).toEqual([ids[1], ids[0]]);
    const first = note(ids.slice(0, 3));
    expect(await put(first)).toEqual({ ok: true });
    // the same again, its answer lost; and another device with one of the same cards
    expect(await put(first)).toEqual({ ok: true });
    expect(await put(note(ids.slice(2)))).toEqual({ ok: false, error: "raced" });
    expect(await v.phone.ask("GET", "/api/index")).toMatchObject({ pieces: [{ id: first.id, count: 3, bytes: 500 }], loose: 1 });
    expect((await env.MAIL.list({ prefix: "i/" })).objects.map((o) => o.key)).toEqual([`i/${first.id}`]);
    // a better one takes its place, and only while it is there
    const second = note([ids[3]!], { count: 4, replaces: [first.id] });
    expect(await put(second)).toEqual({ ok: true });
    expect(await put(note([], { replaces: [first.id] }))).toEqual({ ok: false, error: "raced" });
    expect(await v.phone.ask("GET", "/api/index")).toMatchObject({ pieces: [{ id: second.id }], loose: 0 });
    expect((await env.MAIL.list({ prefix: "i/" })).objects.map((o) => o.key)).toEqual([`i/${second.id}`]);
  });

  it("takes no piece for an older key, without a note, or with nothing in it; and gives the rows of what is live alone", async () => {
    const { id } = await arrive({});
    expect((await put(note([id], { epoch: 2 }))).error).toBe("raced");
    expect((await put({ what: 1 })).error).toBe("bad-request");
    expect((await put(note([]))).error).toBe("bad-request");
    expect((await v.phone.ask("POST", "/api/rows", { ids: [id, hex()] })).items).toMatchObject([{ id, state: "live" }]);
    await env.DB.prepare("UPDATE messages SET state = 'expired', left_at = 1").run();
    expect((await v.phone.ask("POST", "/api/rows", { ids: [id] })).items).toEqual([]);
    expect((await v.phone.ask("POST", "/api/rows", { ids: ["x"] })).status).toBe(400);
  });

  it("gives the rows of what is in Recently expired too when asked, so that everything from a sender says where all of it is [BULK-01]", async () => {
    const { id } = await arrive({});
    await env.DB.prepare("UPDATE messages SET state = 'expired', left_at = 1").run();
    expect((await v.phone.ask("POST", "/api/rows", { ids: [id] })).items).toEqual([]);
    expect((await v.phone.ask("POST", "/api/rows", { ids: [id], expired: true })).items).toMatchObject([{ id, state: "expired" }]);
    await env.DB.prepare("UPDATE messages SET state = 'erasing'").run();
    expect((await v.phone.ask("POST", "/api/rows", { ids: [id], expired: true })).items).toEqual([]);
    expect((await v.phone.ask("POST", "/api/rows", { ids: [id], expired: "yes" })).status).toBe(400);
  });

  it("gives only what can change about each message when asked, with no envelope, addresses or verdict, so that all mail by sender does not fetch 25,000 envelopes [BULK-12]", async () => {
    const { id } = await arrive({});
    await env.DB.prepare("UPDATE messages SET done_at = 5, junk = 'spam', boxed = 1").run();
    const [whole] = (await v.phone.ask("POST", "/api/rows", { ids: [id] })).items;
    const [marks] = (await v.phone.ask("POST", "/api/rows", { ids: [id], marks: true })).items;
    expect(whole).toMatchObject({ id, envelope: expect.any(String), addresses: expect.any(Array) });
    expect(marks).toMatchObject({ id, state: "live", folder: "in", done: 5, junk: "spam", boxed: true, kept: whole.kept, arrived: whole.arrived });
    expect(Object.keys(marks)).not.toContain("envelope");
    expect(Object.keys(marks)).not.toContain("addresses");
    expect(Object.keys(marks)).not.toContain("verdict");
    expect(JSON.stringify(marks).length * 3).toBeLessThan(JSON.stringify(whole).length);
    await env.DB.prepare("UPDATE messages SET state = 'expired', left_at = 1").run();
    expect((await v.phone.ask("POST", "/api/rows", { ids: [id], marks: true })).items).toEqual([]);
    expect((await v.phone.ask("POST", "/api/rows", { ids: [id], marks: true, expired: true })).items).toMatchObject([{ id, state: "expired", left: 1 }]);
    expect((await v.phone.ask("POST", "/api/rows", { ids: [id], marks: "yes" })).status).toBe(400);
  });
});
