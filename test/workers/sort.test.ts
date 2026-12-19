// Junk, blocked senders, boxes, and messages about one event.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { tick } from "../../src/jobs/tick";
import { ingest } from "../../src/store/ingest";
import { setUpVault, Holder, lock, type Set } from "../support/client";
import { open } from "../support/open";
import { arrive, empty, letter, stores, T0 } from "../support/vault";
import { fromBase64 } from "../../src/store/ingest";

let v: Set;
const hex = () => [...crypto.getRandomValues(new Uint8Array(16))].map((b) => b.toString(16).padStart(2, "0")).join("");
const ask = (method: string, path: string, body?: unknown) => v.phone.ask(method, path, body);
const act = (what: string, ids: string[], more: object = {}) => ask("POST", "/api/ops", { op: hex(), do: { act: what, ids, ...more } });
const list = async (name: string, more = "") => ((await ask("GET", `/api/list?name=${name}${more}`)).items as { id: string }[]).map((i) => i.id);
const box = async (address: string) => list("box", `&address=${address}`);
const counts = async () => ask("GET", "/api/counts");
const from = (who: string, id: string, address = "owner@mine.example") => arrive({ from: who, id }, address);

beforeEach(async () => {
  await empty();
  v = await setUpVault();
  await env.DB.prepare("INSERT INTO owned (name, kind) VALUES ('mine.example', 'domain')").run();
  await env.DB.prepare("INSERT INTO notified (holder, token, gateway, at) VALUES (?1, 't', 'production', 1)").bind(v.phone.id).run();
});

describe("junk", () => {
  it("reported, it is only in Junk, and Undo or Not junk puts it back as it was; Not junk is remembered [JUNK-08]", async () => {
    const [a, b] = [(await from("Spam <x@spam.example>", "a@x")).id, (await from("Maya <maya@press.example>", "b@x")).id];
    await act("toread", [a]);
    const op = await act("junk", [a, b], { as: "phishing" });
    expect(op.changed.sort()).toEqual([a, b].sort());
    expect([await list("inbox"), (await list("junk")).sort(), (await counts()).inbox, (await counts()).junk]).toEqual([[], [a, b].sort(), 0, 2]);
    expect((await ask("GET", "/api/mail")).items.map((i: { junk: string }) => i.junk)).toEqual(["phishing", "phishing"]);
    expect((await act("undo", [])).error).toBe("bad-request");
    expect((await ask("POST", "/api/ops", { op: hex(), do: { act: "undo", of: op.op ?? "x".repeat(16) } })).ok).toBe(false);
    expect((await act("notjunk", [a])).changed).toEqual([a]);
    expect((await ask("GET", "/api/mail")).items.find((i: { id: string }) => i.id === a)).toMatchObject({ junk: null, cleared: true, toread: T0 });
    expect(await list("inbox")).toEqual([a]);
  });

  it("JUNK-05: what is labelled goes in one act, each as what it looks like", async () => {
    const ids = [(await from("A <a@x.example>", "1@x")).id, (await from("B <b@x.example>", "2@x")).id];
    expect((await act("junk", ids, { as: "spam", phishing: [ids[1]] })).changed).toHaveLength(2);
    expect(Object.fromEntries((await ask("GET", "/api/mail")).items.map((i: { id: string; junk: string }) => [i.id, i.junk]))).toEqual({ [ids[0]!]: "spam", [ids[1]!]: "phishing" });
    expect((await act("junk", [ids[0]!], { as: "spam", phishing: [hex()] })).error).toBe("bad-request");
  });

  it("one Undo returns many, and nothing that was done since is undone", async () => {
    const ids = [(await from("A <a@x.example>", "1@x")).id, (await from("B <b@x.example>", "2@x")).id];
    const op = hex();
    await ask("POST", "/api/ops", { op, do: { act: "junk", ids, as: "spam" } });
    await act("notjunk", [ids[0]!]);
    expect((await ask("POST", "/api/ops", { op: hex(), do: { act: "undo", of: op } })).ok).toBe(true);
    expect((await ask("GET", "/api/mail")).items.map((i: { junk: string | null }) => i.junk)).toEqual([null, null]);
    expect((await list("inbox")).sort()).toEqual([...ids].sort());
  });
});

describe("blocked senders", () => {
  it("their mail goes to Junk with no notification, is never lost, and each block shows what it caught; lifting it leaves that there [JUNK-07]", async () => {
    const before = (await from("Pest <pest@ads.example>", "0@x")).id;
    expect(await ask("POST", "/api/rulings", { sender: "Pest@ads.example", what: "block" })).toMatchObject({ ok: true });
    expect(await ask("POST", "/api/rulings", { sender: "@noise.example", what: "block" })).toMatchObject({ ok: true });
    await env.DB.prepare("DELETE FROM notices").run();
    const caught = (await from("Pest <PEST@ads.example>", "1@x")).id;
    const deep = (await from("N <a@mail.eu.noise.example>", "2@x")).id;
    const other = (await from("Friend <friend@ads.example>", "3@x")).id;
    const near = (await from("N <a@notnoise.example>", "4@x")).id;
    expect((await list("junk")).sort()).toEqual([caught, deep].sort());
    expect((await list("inbox")).sort()).toEqual([before, other, near].sort());
    expect((await env.DB.prepare("SELECT msg FROM notices ORDER BY msg").all<{ msg: string }>()).results.map((r) => r.msg)).toEqual([other, near].sort());
    const all = (await ask("GET", "/api/rulings")).rulings as { mark: string; what: string; whole: boolean; epoch: number; sealed: string; caught: number }[];
    const pair = v.phone.epochs.get(1)!;
    const names = await Promise.all(all.map(async (r) => new TextDecoder().decode(await open(pair, new TextEncoder().encode("MailVault 3"), new TextEncoder().encode(`sender\n${r.mark}\n1`), fromBase64(r.sealed)))));
    expect(names.sort()).toEqual(["@noise.example", "pest@ads.example"]);
    expect(all.map((r) => r.caught)).toEqual([1, 1]);
    const pest = all[names.length && all.findIndex((r) => !r.whole)]!;
    expect((await ask("GET", `/api/caught/${pest.mark}`)).items).toMatchObject([{ id: caught, junk: "blocked" }]);
    // who is blocked is nowhere to be read in the stores
    expect(JSON.stringify((await env.DB.prepare("SELECT * FROM rulings").all()).results)).not.toContain("pest");
    expect(await ask("POST", "/api/rulings", { sender: "pest@ads.example", what: null })).toMatchObject({ ok: true });
    expect((await list("junk")).sort()).toEqual([caught, deep].sort());
    expect((await from("Pest <pest@ads.example>", "5@x")).kept).toBe("new");
    expect(await list("inbox")).toHaveLength(4);
  });

  it("the owner's own domains, and providers that everybody uses, cannot be blocked whole", async () => {
    const no = async (sender: string) => (await ask("POST", "/api/rulings", { sender, what: "block" })).error;
    expect([await no("@gmail.com"), await no("@mine.example"), await no("me@mine.example"), await no("nobody"), await no("@"), await no("a@b.example\n")]).toEqual(["shared", "own", "own", "bad-request", "bad-request", undefined]);
    expect(await no("someone@gmail.com")).toBeUndefined();
  });

  it("contacts and blocks come in pages, newest first, past 2,000; without a place it is the first page, as before", async () => {
    // 2,105 of them, many made in the same instant, so that pages part between equals
    const marks = Array.from({ length: 2105 }, () => hex());
    await env.DB.prepare(
      `INSERT INTO rulings (mark, what, whole, epoch, sealed, made_at) SELECT value, 'known', 0, 1, x'00', ${T0} + (key % 700) FROM json_each(?1)`,
    ).bind(JSON.stringify(marks)).run();
    type Page = { ok: boolean; rulings: { mark: string; made: number; what: string; caught: number }[]; next: string | null };
    const first = (await ask("GET", "/api/rulings")) as unknown as Page;
    expect([first.ok, first.rulings.length, first.rulings[0]]).toEqual([true, 2000, expect.objectContaining({ what: "known", made: T0 + 699, caught: 0 })]);
    const rest = (await ask("GET", `/api/rulings?after=${first.next}`)) as unknown as Page;
    expect([rest.rulings.length, rest.next]).toEqual([105, null]);
    const order = [...first.rulings, ...rest.rulings].map((r) => [r.made, r.mark] as const);
    expect(order).toEqual([...order].sort((x, y) => y[0] - x[0] || (y[1] < x[1] ? -1 : 1)));
    // smaller pages cover the same, once each
    const seen: string[] = [];
    let after: string | null = null;
    for (let i = 0; i < 30; i++) {
      const p = (await ask("GET", `/api/rulings?limit=100${after ? `&after=${after}` : ""}`)) as unknown as Page;
      seen.push(...p.rulings.map((r) => r.mark));
      after = p.next;
      if (!after) break;
    }
    expect([after, seen.length, new Set(seen).size]).toEqual([null, 2105, 2105]);
    expect(seen.sort()).toEqual(marks.sort());
    for (const bad of ["after=1.x", "after=", "limit=-1", "limit=two"]) expect((await ask("GET", `/api/rulings?${bad}`)).error).toBe("bad-request");
  });

  it("no assistant sees or changes whom the owner blocked", async () => {
    const h = await Holder.make("Claude");
    await ask("POST", "/api/assistants", { assistant: h.note(), abilities: ["read", "act"], keys: [await lock(1, v.phone.epochs.get(1)!, h)] });
    expect((await h.ask("GET", "/api/rulings")).status).toBe(403);
    expect((await h.ask("POST", "/api/rulings", { sender: "a@b.example", what: "block" })).status).toBe(403);
    // it can report junk, and box an address (CLI-05)
    const { id } = await arrive({});
    expect((await h.ask("POST", "/api/ops", { op: hex(), do: { act: "junk", ids: [id], as: "spam" } })).changed).toEqual([id]);
    expect((await h.ask("POST", "/api/boxes", { address: "owner@mine.example", on: true })).ok).toBe(true);
  });
});

describe("boxes", () => {
  it("an address set aside: its mail, past and future, is in the box and not in the Inbox, and released it is back, with no mark changed [BOX-01] [BOX-03]", async () => {
    const past = (await arrive({ id: "1@x" }, "hub@mine.example")).id;
    const done = (await arrive({ id: "2@x" }, "hub@mine.example")).id;
    const other = (await arrive({ id: "3@x" }, "owner@mine.example")).id;
    await act("done", [done]);
    const at = (await ask("GET", "/api/log?after=0")).next;
    expect(await ask("POST", "/api/boxes", { address: "Hub@mine.example", on: true })).toMatchObject({ ok: true, working: false });
    expect([await list("inbox"), await box("hub@mine.example"), (await counts()).inbox]).toEqual([[other], [past], 1]);
    // every device is told of each
    expect((await ask("GET", `/api/log?after=${at}`)).items.map((i: { id: string; boxed?: true }) => [i.id, i.boxed]).sort()).toEqual([[past, true], [done, true]].sort());
    await env.DB.prepare("DELETE FROM notices").run();
    const next = (await arrive({ id: "4@x" }, "hub@mine.example")).id;
    expect(await box("hub@mine.example")).toEqual([next, past].sort().reverse().filter(Boolean).length === 2 ? expect.arrayContaining([next, past]) : []);
    // boxed mail does not notify (BOX-04)
    expect((await env.DB.prepare("SELECT count(*) AS n FROM notices").first<{ n: number }>())!.n).toBe(0);
    // from Gmail, which names the address only in a header of its own
    const raw = letter({ id: "5@x", extra: "Delivered-To: hub@mine.example" });
    const hub = await ingest(stores, { raw: new TextEncoder().encode(new TextDecoder().decode(raw).replace("To: Owner <owner@mine.example>", "To: repo@github.example")), address: "me@gmail.example", fetched: true, folder: "in", at: T0 });
    expect(await box("hub@mine.example")).toContain(hub.id);
    expect(await ask("GET", "/api/boxes")).toMatchObject({ boxes: [{ address: "hub@mine.example", working: false }] });
    await ask("POST", "/api/boxes", { address: "hub@mine.example", on: false });
    expect((await list("inbox")).sort()).toEqual([past, next, hub.id, other].sort());
    expect(await list("done")).toEqual([done]);
    expect((await ask("GET", "/api/boxes")).boxes).toEqual([]);
  });

  it("mail that also reached an address with no box is in the Inbox, whichever copy came first; in two boxes it is in both [BOX-02]", async () => {
    for (const a of ["one@mine.example", "two@mine.example"]) {
      await arrive({ id: `first-${a}` }, a);
      await ask("POST", "/api/boxes", { address: a, on: true });
    }
    await env.DB.prepare("DELETE FROM notices").run();
    const both = (await arrive({ id: "both@x" }, "one@mine.example")).id;
    await arrive({ id: "both@x" }, "two@mine.example");
    expect([(await box("one@mine.example")).includes(both), (await box("two@mine.example")).includes(both), (await list("inbox")).includes(both)]).toEqual([true, true, false]);
    // the owner's other address too: it comes into the Inbox, and is told of then, once (NTF-02)
    await arrive({ id: "both@x" }, "owner@mine.example");
    expect([(await box("one@mine.example")).includes(both), await list("inbox")]).toEqual([false, [both]]);
    await arrive({ id: "both@x" }, "third@mine.example");
    expect((await env.DB.prepare("SELECT msg FROM notices").all<{ msg: string }>()).results).toEqual([{ msg: both }]);
    const first = (await arrive({ id: "late@x" }, "owner@mine.example")).id;
    await arrive({ id: "late@x" }, "one@mine.example");
    expect((await list("inbox")).includes(first)).toBe(true);
  });

  it("Done all in a box covers that box and nothing else, and one Undo brings it back [ACT-07]", async () => {
    const inbox = (await arrive({ id: "i@x" }, "owner@mine.example")).id;
    const one = [(await arrive({ id: "1@x" }, "one@mine.example")).id, (await arrive({ id: "2@x" }, "one@mine.example")).id];
    const kept = (await arrive({ id: "3@x" }, "one@mine.example")).id;
    const two = (await arrive({ id: "4@x" }, "two@mine.example")).id;
    for (const address of ["one@mine.example", "two@mine.example"]) await ask("POST", "/api/boxes", { address, on: true });
    await act("toread", [kept]);
    const asOf = (await ask("GET", "/api/log?after=0")).next;
    expect(await ask("GET", `/api/sweep?asOf=${asOf}&box=one@mine.example`)).toMatchObject({ count: 2, toread: 1 });
    const op = hex();
    expect((await ask("POST", "/api/ops", { op, do: { act: "sweep", asOf, count: 3, box: "one@mine.example" } })).error).toBe("count-changed");
    expect((await ask("POST", "/api/ops", { op, do: { act: "sweep", asOf, count: 2, box: "one@mine.example" } })).changed.sort()).toEqual([...one].sort());
    expect([await box("one@mine.example"), await box("two@mine.example"), await list("inbox")]).toEqual([[kept], [two], [inbox]]);
    await ask("POST", "/api/ops", { op: hex(), do: { act: "undo", of: op } });
    expect((await box("one@mine.example")).sort()).toEqual([...one, kept].sort());
  });

  it("a box of very many is moved a piece at a time, also when it is stopped on the way; only the owner's addresses can be one, and fifty", async () => {
    const ids = Array.from({ length: 4000 }, (_, i) => (i + 1).toString(16).padStart(32, "0"));
    const all = JSON.stringify(ids);
    await env.DB.batch([
      env.DB.prepare("INSERT INTO messages (id, state, folder, arrived_at, size, addresses, epoch, envelope) SELECT value, 'live', 'in', key, 1, '[\"big@mine.example\"]', 1, x'00' FROM json_each(?1)").bind(all),
      env.DB.prepare("INSERT INTO in_box SELECT 'big@mine.example', key, value FROM json_each(?1)").bind(all),
      env.DB.prepare("INSERT INTO changes (kind, id) SELECT 'msg', value FROM json_each(?1)").bind(all),
    ]);
    expect(await ask("POST", "/api/boxes", { address: "big@mine.example", on: true })).toMatchObject({ working: true });
    expect((await counts()).inbox).toBe(1000);
    await tick(stores, T0);
    expect((await counts()).inbox).toBe(0);
    expect((await ask("GET", "/api/boxes")).boxes[0].working).toBe(false);
    expect(await ask("POST", "/api/boxes", { address: "stranger@else.example", on: true })).toMatchObject({ error: "not-mine" });
    for (let i = 0; i < 49; i++) expect((await ask("POST", "/api/boxes", { address: `b${i}@mine.example`, on: true })).ok).toBe(true);
    expect(await ask("POST", "/api/boxes", { address: "more@mine.example", on: true })).toMatchObject({ error: "too-many" });
    expect((await ask("GET", "/api/senders")).addresses).toEqual(["big@mine.example"]);
  });
});

describe("one event", () => {
  it("every message about it is found from any of them, and none of another's", async () => {
    const ics = (uid: string, id: string) =>
      new TextEncoder().encode(["From: Nadia <nadia@arch.example>", "To: owner@mine.example", "Subject: Walk", `Message-ID: <${id}@x>`, "MIME-Version: 1.0", "Content-Type: text/calendar; method=REQUEST", "", "BEGIN:VCALENDAR", "BEGIN:VEVENT", `UID:${uid}`, "END:VEVENT", "END:VCALENDAR", ""].join("\r\n"));
    const put = async (uid: string, id: string) => (await ingest(stores, { raw: ics(uid, id), address: "owner@mine.example", folder: "in", at: T0 })).id;
    const [a, b, c] = [await put("walk-1", "1"), await put("walk-1", "2"), await put("walk-2", "3")];
    expect((await ask("GET", `/api/events/${a}`)).items.map((i: { id: string }) => i.id).sort()).toEqual([a, b].sort());
    expect((await ask("GET", `/api/events/${c}`)).items.map((i: { id: string }) => i.id)).toEqual([c]);
  });
});
