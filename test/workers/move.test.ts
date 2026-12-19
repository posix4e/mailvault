// The move from v1: what the owner's Mac sends, made here by the same code it uses.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import type { Envelope } from "../../src/derive";
import type { Card } from "../../src/derive/card";
import { pieceKey, putPiece, readPiece } from "../../src/search/pieces";
import { sealObject, type Epoch } from "../../src/seal/item";
import { importPublicKey } from "../../src/seal/hpke";
import { marker } from "../../src/seal/marks";
import { DAY, fromBase64, know, objectKey, partsOf, rowOf, type Arrival } from "../../src/store/ingest";
import { counts } from "../../src/sync/lists";
import { newest, since, type Item } from "../../src/sync/log";
import type { Marks } from "../../src/move";
import { enrol, Holder, machine, nextEpoch, owner, raw, setUpVault, type Set } from "../support/client";
import { openItem, openObject } from "../support/open";
import { arrive, empty, letter, stores, T0 } from "../support/vault";

const OLD = (n: number) => `01HZZZZZZZZZZZZZZZZZZZ${String(n).padStart(4, "0")}`;
const none: Marks = { done: null, snooze: null, toread: null, junk: null, kept: false, expires: T0 + 90 * DAY };
const b64 = (h: Holder) => btoa(String.fromCharCode(...h.secret));
let v: Set;
let mover: Holder;

beforeEach(async () => {
  await empty();
  v = await setUpVault();
  mover = await Holder.make("The move");
  expect((await v.phone.ask("POST", "/api/assistants", { assistant: mover.note(), abilities: ["import"], keys: [] })).ok).toBe(true);
});

const epoch = async (): Promise<Epoch> => {
  const e = await mover.ask("GET", "/api/import", undefined, machine);
  return { epoch: e.epoch as number, key: await importPublicKey(fromBase64(e.public as string)) };
};
async function object(e: Epoch, id: string, parts: Parameters<typeof sealObject>[2]): Promise<Uint8Array> {
  const o = await sealObject(e, id, parts);
  const pieces: Uint8Array<ArrayBuffer>[] = [];
  for await (const p of o.pieces) pieces.push(p);
  return new Uint8Array(await new Blob(pieces).arrayBuffer());
}
/** One of v1's messages, as the Mac sends it. */
async function made(n: number, how: Partial<Arrival> & { text?: string; marks?: Partial<Marks>; piece?: boolean; why?: string } = {}, e?: Epoch) {
  const to = e ?? (await epoch());
  const marks = await marker(stores.MARK_SECRET);
  const bytes = how.raw ?? letter({ id: `m${n}@x`, subject: `Old ${n}`, text: how.text ?? `words of ${n}` });
  const mail: Arrival = { raw: bytes, address: "", folder: how.folder ?? "in", at: how.at ?? T0 - n * DAY, missing: how.missing };
  const k = await know(marks, bytes, how.missing);
  const row = await rowOf(marks, to, k, mail, ["owner@mine.example"], null);
  const sealed = await object(to, k.id, partsOf(k, bytes));
  return { note: { old: OLD(n), seen: 5, why: how.why ?? null, marks: { ...none, ...how.marks }, row, bytes: sealed.length, piece: how.piece ?? false }, sealed, id: k.id, card: k.derived.card };
}
type Made = Awaited<ReturnType<typeof made>>;
function body(note: object, objects: Uint8Array[], cut = 0): string {
  const j = new TextEncoder().encode(JSON.stringify(note));
  const head = new Uint8Array(4);
  new DataView(head.buffer).setUint32(0, j.length);
  const all = new Uint8Array([head, j, ...objects].reduce((n, b) => n + b.length, 0));
  let at = 0;
  for (const b of [head, j, ...objects]) { all.set(b, at); at += b.length; }
  return all.subarray(0, all.length - cut) as never;
}
async function post(what: unknown, as: Holder = mover, path = "/api/import") {
  const { api } = await import("../../src/api");
  const url = new URL(`https://vault.example${path}`);
  const r = await api(new Request(url, { method: "POST", body: what as BodyInit, headers: { "x-mailvault-credential": `Vault ${b64(as)}` } }), url, { ...stores, DB: env.DB, MAIL: env.MAIL }, machine, T0);
  return { status: r.status, ...((await r.json()) as { ok: boolean; error?: string }) };
}
const bring = (all: Made[], more: object = {}, cut = 0) => post(body({ brought: all.map((m) => m.note), ...more }, all.map((m) => m.sealed), cut));
const items = async () => new Map((await since(env.DB, 0)).items.map((i) => [i.id, i]));
const count = async (t: string) => (await env.DB.prepare(`SELECT count(*) AS n FROM ${t}`).first<{ n: number }>())!.n;

describe("the move from v1", () => {
  it("MIG-01, MIG-02: each message is here as v1 had it, opens with the owner's key, and keeps its dates and marks", async () => {
    const all = [await made(1), await made(2, { marks: { done: T0 - 5, snooze: T0 + 9, toread: 3 } }), await made(3, { marks: { kept: true, expires: null, toread: 7 } }), await made(4, { marks: { junk: "spam" } }), await made(5, { folder: "sent" })];
    expect((await bring(all)).ok).toBe(true);
    const got = await items();
    const of = (m: Made) => got.get(m.id)! as Item;
    expect(all.map((m) => { const i = of(m); return [i.folder, i.arrived, i.done, i.snooze, i.toread, i.junk, i.kept, i.expires]; })).toEqual([
      ["in", T0 - DAY, null, null, null, null, false, none.expires], ["in", T0 - 2 * DAY, T0 - 5, null, null, null, false, none.expires],
      ["in", T0 - 3 * DAY, null, null, 7, null, true, null], ["in", T0 - 4 * DAY, null, null, null, "spam", false, none.expires], ["sent", T0 - 5 * DAY, null, null, null, null, false, none.expires]]);
    const key = v.phone.epochs.get(1)!;
    expect((await openItem<Envelope>(key, "envelope", all[0]!.id, 1, fromBase64(of(all[0]!).envelope!))).subject).toBe("Old 1");
    const parts = await openObject(key, all[0]!.id, new Uint8Array(await (await env.MAIL.get(objectKey(all[0]!.id)))!.arrayBuffer()));
    expect(new TextDecoder().decode(parts.at(-1)!.bytes)).toContain("words of 1");
    expect(await counts(env.DB, T0)).toMatchObject({ inbox: 2, done: 1, toread: 1, sent: 1, junk: 1, all: 5 });
    const card = await env.DB.prepare("SELECT sealed FROM cards WHERE msg = ?").bind(all[0]!.id).first<{ sealed: number[] }>();
    expect((await openItem<Card>(key, "card", all[0]!.id, 1, new Uint8Array(card!.sealed))).t).toBe("words of 1");
  });

  it("tells nobody, and what it was asked twice is done once", async () => {
    await v.phone.ask("POST", "/api/notify", { token: "ab".repeat(32), gateway: "production" });
    const all = [await made(1, { at: T0 }), await made(2)];
    for (let i = 0; i < 3; i++) expect((await bring(all)).ok).toBe(true);
    expect(await Promise.all(["notices", "messages", "moved", "cards"].map(count))).toEqual([0, 2, 2, 2]);
    expect((await counts(env.DB, T0)).inbox).toBe(2);
  });

  it("a request cut short anywhere writes no row, and asked again whole it is right", async () => {
    const all = [await made(1), await made(2, { text: "long ".repeat(90_000) })];
    for (const cut of [1, all[1]!.sealed.length - 1, all[1]!.sealed.length, all[1]!.sealed.length + 10, all[1]!.sealed.length + all[0]!.sealed.length + 5]) {
      expect((await bring(all, {}, cut)).ok).toBe(false);
      expect(await count("messages")).toBe(0);
    }
    expect((await bring(all)).ok).toBe(true);
    for (const m of all) expect(new Uint8Array(await (await env.MAIL.get(objectKey(m.id)))!.arrayBuffer()).length).toBe(m.sealed.length);
  });

  it("a message that is here already, by Gmail or directly, stays as it is", async () => {
    const { id } = await arrive({ id: "m1@x", subject: "Old 1", text: "words of 1" });
    await v.phone.ask("POST", "/api/ops", { op: "operation-before-move", do: { act: "toread", ids: [id] } });
    const before = new Uint8Array(await (await env.MAIL.get(objectKey(id)))!.arrayBuffer());
    const m = await made(1, { marks: { done: 4 } });
    expect(m.id).toBe(id);
    expect((await bring([m])).ok).toBe(true);
    expect((await items()).get(id)).toMatchObject({ arrived: T0, done: null, toread: T0 });
    // the credential adds: it cannot put another object in the place of one that is there
    expect(new Uint8Array(await (await env.MAIL.get(objectKey(id)))!.arrayBuffer())).toEqual(before);
  });

  it("what v1 changed later comes along, and what the owner did here since stays", async () => {
    const all = [await made(1), await made(2), await made(3)];
    await bring(all);
    await v.phone.ask("POST", "/api/ops", { op: "operation-since-move1", do: { act: "toread", ids: [all[1]!.id] } });
    const changed = all.map((m) => ({ old: m.note.old, seen: 9, marks: { ...none, done: 8, toread: 4 } }));
    expect((await post(body({ changed }, []))).ok).toBe(true);
    expect((await post(body({ changed }, []))).ok).toBe(true);
    const got = await items();
    expect(all.map((m) => [got.get(m.id)!.done, got.get(m.id)!.toread])).toEqual([[8, null], [null, T0], [8, null]]);
    await post(body({ changed: [{ old: OLD(1), seen: 10, marks: { ...none, junk: "spam" } }] }, []));
    expect((await items()).get(all[0]!.id)).toMatchObject({ done: null, junk: "spam" });
  });

  it("LIFE-08: mail that had left v1 is known by its marks and nothing else; what was brought before it left stays", async () => {
    const one = await made(1);
    await bring([one]);
    const marks = await marker(stores.MARK_SECRET);
    const passed = [{ old: OLD(1), seen: 9, why: "deleted", claim: null, id: null }, { old: OLD(2), seen: 9, why: "deleted", claim: await marks.claim("m2@x"), id: "ab".repeat(16) }];
    for (let i = 0; i < 2; i++) expect((await post(body({ passed }, []))).ok).toBe(true);
    expect((await items()).get(one.id)!.state).toBe("live");
    expect(await env.DB.prepare("SELECT m.state, m.envelope FROM claims c JOIN messages m ON m.id = c.msg WHERE c.mark = ?").bind(passed[1]!.claim).first()).toEqual({ state: "gone", envelope: null });
    expect((await mover.ask("GET", "/api/import/account", undefined, machine)).account).toEqual(expect.arrayContaining([{ why: null, n: 1, taken: true }, { why: "deleted", n: 1, taken: false }]));
  });

  it("goes on where it was: what is here, and which of it has its search words in a piece", async () => {
    const all = [await made(1, { piece: true }), await made(2, { piece: true }), await made(3)];
    await bring(all);
    await post(body({ passed: [{ old: OLD(4), seen: 2, why: "unreadable", claim: null, id: null }] }, []));
    const how = async () => ((await mover.ask("GET", "/api/import", undefined, machine)).items as [string, number, number][]).map((i) => i[2]);
    expect(await how()).toEqual([1, 1, 2, 0]);
    const e = await epoch();
    const id = "cd".repeat(16);
    const sealed = await object(e, id, [{ name: "cards", type: "application/json", bytes: new TextEncoder().encode(all.slice(0, 2).map((m) => JSON.stringify({ id: m.id, ...m.card })).join("\n")) }]);
    const piece = { id, low: T0 - 2 * DAY, high: T0 - DAY, count: 2, epoch: 1, replaces: [], cards: [] };
    const note = { piece, bytes: sealed.length, of: [OLD(1), OLD(2)] };
    expect((await post(body({ ...note, of: [OLD(1)] }, [sealed]))).ok).toBe(false);
    for (let i = 0; i < 2; i++) expect((await post(body(note, [sealed]))).ok).toBe(true);
    expect(await how()).toEqual([2, 2, 2, 0]);
    expect(await count("pieces")).toBe(1);
    const kept = await openObject(v.phone.epochs.get(1)!, id, new Uint8Array(await (await env.MAIL.get(pieceKey(id)))!.arrayBuffer()));
    expect(new TextDecoder().decode(kept[0]!.bytes)).toContain("words of 2");
    expect((await mover.ask("GET", `/api/import?after=${OLD(3)}`, undefined, machine)).items).toEqual([[OLD(4), 2, 0]]);
  });

  it("its credential adds and does nothing else, not even with another ability, and ends itself", async () => {
    await bring([await made(1)]);
    for (const path of ["/api/mail", "/api/log?after=0", "/api/keys", "/api/holders", "/api/prefs", `/api/mail/${(await made(1)).id}`]) expect([path, (await mover.ask("GET", path, undefined, machine)).status]).toEqual([path, 403]);
    expect((await mover.ask("POST", "/api/ops", { op: "operation-by-the-move", do: { act: "done", ids: ["a"] } }, machine)).status).toBe(403);
    const two = await Holder.make("Two");
    expect((await v.phone.ask("POST", "/api/assistants", { assistant: two.note(), abilities: ["import", "read"], keys: [] })).status).toBe(400);
    const reader = await Holder.make("Reader");
    const { lock } = await import("../support/client");
    await v.phone.ask("POST", "/api/assistants", { assistant: reader.note(), abilities: ["read"], keys: await Promise.all([...v.phone.epochs].map(([e, pair]) => lock(e, pair, reader))) });
    expect((await post(body({}, []), reader)).error).toBe("not-allowed");
    expect((await reader.ask("POST", "/api/import/end", {}, machine)).status).toBe(403);
    expect((await mover.ask("POST", "/api/import/end", {}, machine)).ok).toBe(true);
    expect((await mover.ask("GET", "/api/import", undefined, machine)).error).toBe("no-credential");
    expect((await v.phone.ask("GET", "/api/me")).ok).toBe(true);
  });

  it("takes nothing sealed to a key that someone who was shut out may have", async () => {
    const before = await epoch();
    const m = await made(1, {}, before);
    const pad = (await enrol("passphrase", v.words, "Pad")).device;
    const next = await nextEpoch((await v.phone.ask("GET", "/api/holders")) as never, [pad.id]);
    expect((await v.phone.ask("POST", "/api/revoke", { ids: [pad.id], epoch: next.epoch, keys: next.keys })).ok).toBe(true);
    expect((await bring([m])).error).toBe("raced");
    expect(await count("messages")).toBe(0);
    expect((await bring([await made(1)])).ok).toBe(true);
  });

  it("refuses what is no such request", async () => {
    const m = await made(1);
    const wrong = [{ ...m.note, old: "x" }, { ...m.note, row: { ...m.note.row, id: "../m/x" } }, { ...m.note, marks: { ...none, junk: "Win a prize!" } }, { ...m.note, bytes: -1 }, { ...m.note, row: { ...m.note.row, addresses: [5] } }];
    for (const w of wrong) expect([JSON.stringify(w).slice(0, 60), (await post(body({ brought: [w] }, [m.sealed]))).status]).toEqual([JSON.stringify(w).slice(0, 60), 400]);
    for (const w of ["", "abc", new Uint8Array([255, 255, 255, 255, 1])]) expect((await post(w)).status).toBe(400);
    expect((await post(body({ brought: [m.note] }, [m.sealed, new Uint8Array(1)]))).status).toBe(400);
    expect(await count("messages")).toBe(0);
    expect(owner.kind).toBe("person");
  });

  it("a larger piece takes the place of those it names, once; the second device that tidied the same is refused", async () => {
    const note = (id: string, more: object = {}) => readPiece({ id: id.repeat(32), low: 1, high: 2, count: 1, epoch: 1, replaces: [], cards: [], ...more })!;
    for (const id of ["a", "b"]) { await env.MAIL.put(pieceKey(id.repeat(32)), "x"); expect(await putPiece(stores, note(id), 1, T0)).toBe(true); }
    const { id: card } = await arrive({});
    for (const id of ["c", "d"]) await env.MAIL.put(pieceKey(id.repeat(32)), "x");
    const took = await Promise.all(["c", "d"].map((id) => putPiece(stores, note(id, { count: 3, replaces: ["a".repeat(32), "b".repeat(32)], cards: [card] }), 1, T0)));
    expect(took.filter(Boolean)).toHaveLength(1);
    const { results } = await env.DB.prepare("SELECT id, count FROM pieces").all<{ id: string; count: number }>();
    expect(results).toHaveLength(1);
    expect((await env.MAIL.list({ prefix: "i/" })).objects.map((o) => o.key)).toEqual([pieceKey(results[0]!.id)]);
    expect(await count("cards")).toBe(0);
  });
});
