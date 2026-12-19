import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import type { Body, Envelope } from "../../src/derive";
import { receive, LARGEST } from "../../src/receive";
import { PIECE, sealObject } from "../../src/seal/item";
import { importPublicKey } from "../../src/seal/hpke";
import { ingest, objectKey } from "../../src/store/ingest";
import { newest, since } from "../../src/sync/log";
import { fromBase64 } from "../../src/store/ingest";
import { tick } from "../../src/jobs/tick";
import { leave } from "../../src/sort/lists";
import { setRule } from "../../src/sort/rules";
import { newKey, openItem, openObject } from "../support/open";
import { arrive, freshVault, letter, stores, T0, unreliable } from "../support/vault";

let key: CryptoKeyPair;
beforeEach(async () => {
  key = await freshVault();
});

const count = async (table: string) => (await env.DB.prepare(`SELECT count(*) AS n FROM ${table}`).first<{ n: number }>())!.n;
const objects = async () => (await env.MAIL.list()).objects.map((o) => o.key);
const stored = async (id: string) => new Uint8Array(await (await env.MAIL.get(objectKey(id)))!.arrayBuffer());

describe("arriving mail", () => {
  it("SEAL-01: is stored so that the owner's key opens it, words, attachment and original", async () => {
    const raw = new TextEncoder().encode(
      [
        "From: Maya <maya@press.example>", "To: owner@mine.example", "Subject: =?utf-8?q?Pr=C3=B6vetryck?=", "Message-ID: <a@b>",
        "MIME-Version: 1.0", 'Content-Type: multipart/mixed; boundary="x"', "", "--x", "Content-Type: text/html; charset=utf-8", "",
        "<style>p{}</style><p>Hello &amp; welcome</p>", "--x", 'Content-Type: application/pdf; name="proof.pdf"',
        "Content-Transfer-Encoding: base64", 'Content-Disposition: attachment; filename="proof.pdf"', "", btoa("%PDF-fake"), "--x--", "",
      ].join("\r\n"),
    );
    const { id, kept } = await ingest(stores, { raw, address: "Owner@Mine.example", folder: "in", at: T0 });
    expect(kept).toBe("new");
    const [item] = (await newest(env.DB)).items;
    const envelope = await openItem<Envelope>(key, "envelope", id, 1, fromBase64(item!.envelope!));
    expect(envelope).toMatchObject({
      from: { name: "Maya", address: "maya@press.example" }, subject: "Prövetryck", preview: "Hello & welcome",
      attachments: [{ name: "proof.pdf", type: "application/pdf", bytes: 9 }],
    });
    expect(item!.addresses).toEqual(["owner@mine.example"]);
    const parts = await openObject(key, id, await stored(id));
    expect(parts.map((p) => p.name)).toEqual(["body", "proof.pdf", "original"]);
    const body = JSON.parse(new TextDecoder().decode(parts[0]!.bytes)) as Body;
    expect(body.html).toContain("Hello &amp; welcome");
    expect(new TextDecoder().decode(parts[1]!.bytes)).toBe("%PDF-fake");
    expect(parts[2]!.bytes).toEqual(raw);
  });

  it("nothing that is stored holds a word of it, or an unkeyed hash of one [SEAL-01, SEAL-02, SEAL-05]", async () => {
    // ruled and left, so that what a rule caught and where a left list's mail goes are there to be read too
    expect(await setRule(stores, { sender: "@secret.example", goesTo: "done" }, T0)).toEqual({ ok: true });
    expect((await leave(stores, { sender: "quentin@secret.example", how: "page", goesTo: "expire30" }, T0 - 4 * 86_400_000)).ok).toBe(true);
    await arrive({ subject: "Zanzibar invoice", text: "Your code is 481516", from: "Quentin <quentin@secret.example>", id: "quux@secret.example", extra: "List-Id: <invoices.secret.example>" });
    expect(await env.DB.prepare("SELECT (SELECT count(*) FROM ruled) AS r, (SELECT count(*) FROM rules) AS u, (SELECT count(*) FROM list_of) AS l").first()).toEqual({ r: 1, u: 1, l: 1 });
    const said = ["zanzibar", "invoice", "481516", "quentin", "secret.example", "quux"];
    const { results } = await env.DB.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE '\\_%' ESCAPE '\\'").all<{ name: string }>();
    let seen = "";
    const latin = (b: ArrayBuffer | number[]) => new TextDecoder("latin1").decode(b instanceof ArrayBuffer ? b : new Uint8Array(b));
    for (const { name } of results) {
      for (const row of (await env.DB.prepare(`SELECT * FROM ${name}`).all()).results) {
        for (const v of Object.values(row)) seen += Array.isArray(v) ? latin(v as number[]) : `${String(v)}\n`;
      }
    }
    for (const o of (await env.MAIL.list({ include: ["customMetadata", "httpMetadata"] })).objects) {
      seen += o.key + JSON.stringify(o.customMetadata) + JSON.stringify(o.httpMetadata);
      seen += latin(await (await env.MAIL.get(o.key))!.arrayBuffer());
    }
    expect(seen).toContain("owner@mine.example"); // a clear fact, so the search above does look
    for (const word of said) expect(seen.toLowerCase()).not.toContain(word);
    for (const guess of ["quux@secret.example", "<quux@secret.example>", "Your code is 481516"]) {
      const h = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(guess)));
      expect(seen).not.toContain([...h.subarray(0, 8)].map((b) => b.toString(16).padStart(2, "0")).join(""));
    }
  });

  it("SEAL-04: does not open as another message, cut short, or with its pieces changed about", async () => {
    const a = (await arrive({ id: "a@x" })).id;
    const b = (await arrive({ id: "b@x" })).id;
    const object = await stored(a);
    await expect(openObject(key, b, object)).rejects.toThrow();
    await expect(openObject(key, a, object.slice(0, -1))).rejects.toThrow();
    const changed = object.slice();
    changed[changed.length - 40]! ^= 1;
    await expect(openObject(key, a, changed)).rejects.toThrow();

    const { pair, point } = await newKey();
    const bytes = new Uint8Array(PIECE * 2 + 5).map((_, i) => (i * 7) >> 3);
    const sealed = await sealObject({ epoch: 4, key: await importPublicKey(point) }, a, [{ name: "big", type: "x/y", bytes }, { name: "empty", type: "x/y", bytes: new Uint8Array(0) }]);
    const out: number[] = [];
    const pieces: Uint8Array[] = [];
    for await (const p of sealed.pieces) pieces.push(p);
    const whole = new Uint8Array(pieces.reduce((n, p) => n + p.length, 0));
    let at = 0;
    for (const p of pieces) { whole.set(p, at); out.push(at); at += p.length; }
    expect(whole.length).toBe(sealed.length);
    expect((await openObject(pair, a, whole)).map((p) => p.bytes.length)).toEqual([bytes.length, 0]);
    // the two whole pieces of "big", exchanged
    const swapped = whole.slice();
    swapped.set(pieces[3]!, out[2]!);
    swapped.set(pieces[2]!, out[3]!);
    await expect(openObject(pair, a, swapped)).rejects.toThrow();
  });

  it("names, subjects and file names are decoded in any script, and what cannot be shows as it arrived [LST-13]", async () => {
    const latin1 = (s: string) => Uint8Array.from(s, (c) => c.charCodeAt(0));
    const of = async (subject: string, name: string, file: string, id: string) => {
      const raw = latin1([
        `From: ${name} <a@b.example>`, "To: owner@mine.example", `Subject: ${subject}`, `Message-ID: <${id}>`, "MIME-Version: 1.0", 'Content-Type: multipart/mixed; boundary="x"', "",
        "--x", "Content-Type: text/plain", "", "x", "--x", "Content-Type: application/pdf", `Content-Disposition: attachment; ${file}`, "", "x", "--x--", "",
      ].join("\r\n"));
      const got = await ingest(stores, { raw, address: "owner@mine.example", folder: "in", at: T0 });
      const item = (await newest(env.DB)).items.find((i) => i.id === got.id)!;
      const e = await openItem<Envelope>(key, "envelope", got.id, 1, fromBase64(item.envelope!));
      return [e.subject, e.from.name, e.attachments[0]!.name];
    };
    const q = (s: string) => `=?UTF-8?B?${btoa(String.fromCharCode(...new TextEncoder().encode(s)))}?=`;
    expect(await of(q("دعوة إلى العشاء"), q("Ольга Петрова"), "filename*=UTF-8''%E8%AB%8B%E6%B1%82%E6%9B%B8.pdf", "1@x")).toEqual(["دعوة إلى العشاء", "Ольга Петрова", "請求書.pdf"]);
    // the older sets: Japanese, Russian, Chinese, and a file name in pieces
    expect(await of("=?ISO-2022-JP?B?GyRCMnE1RBsoQg==?=", "=?KOI8-R?B?79DYx8E=?=", "filename*0*=UTF-8''%D0%BE%D1%82; filename*1*=%D1%87%D1%91%D1%82.pdf", "2@x")).toEqual(["会議", "Опьга", "отчёт.pdf"]);
    expect((await of("=?GB2312?B?xOO6ww==?=", q("李雷"), `filename="${q("报告.pdf")}"`, "3@x"))).toEqual(["你好", "李雷", "报告.pdf"]);
    // no such set, and a word cut short
    const odd = await of("=?x-nobody?Q?abc?= and more", "=?UTF-8?B?", 'filename="plain.pdf"', "4@x");
    expect(odd[0]).toContain("abc");
    expect(odd[0]).toContain("and more");
    expect(odd.slice(1)).toEqual(["=?UTF-8?B?", "plain.pdf"]);
  });

  it("delivered again, by another way or to another address, is kept once with every address [RTE-03]", async () => {
    const first = await arrive({});
    expect((await arrive({})).kept).toBe("again");
    expect(await arrive({ received: "elsewhere.example" })).toEqual({ id: first.id, kept: "again" });
    expect(await arrive({ received: "elsewhere.example" }, "other@mine.example")).toEqual({ id: first.id, kept: "address" });
    const { items } = await newest(env.DB);
    expect(items).toHaveLength(1);
    expect(items[0]!.addresses).toEqual(["owner@mine.example", "other@mine.example"]);
    expect(await objects()).toEqual([objectKey(first.id)]);
  });

  it("twenty deliveries at the same moment are one message, with one entry in the log [RTE-03]", async () => {
    const done = await Promise.all(Array.from({ length: 20 }, (_, i) => arrive({}, `a${i % 4}@mine.example`)));
    expect(new Set(done.map((d) => d.id)).size).toBe(1);
    expect(done.filter((d) => d.kept === "new")).toHaveLength(1);
    expect(await count("messages")).toBe(1);
    expect(await count("changes")).toBe(1);
    expect((await newest(env.DB)).items[0]!.addresses!.sort()).toEqual([0, 1, 2, 3].map((i) => `a${i}@mine.example`));
  });

  it("RTE-04: two messages that claim the same identity are both kept, and so is a copy whose words changed", async () => {
    await arrive({});
    expect((await arrive({ text: "Other words." })).kept).toBe("new");
    expect((await arrive({ from: "Someone <else@press.example>" })).kept).toBe("new");
    expect((await arrive({ id: null })).kept).toBe("new");
    expect(await count("messages")).toBe(4);
  });

  it("a database that refuses loses nothing: the next tick writes the row, once [RTE-02]", async () => {
    const d = unreliable(env.DB);
    d.next("refuse");
    const got = await arrive({}, "owner@mine.example", T0, { ...stores, DB: d.db, MAIL: env.MAIL, MARK_SECRET: stores.MARK_SECRET });
    expect(got.kept).toBe("later");
    expect(await count("messages")).toBe(0);
    await tick(stores, T0 + 1000);
    await tick(stores, T0 + 2000);
    expect((await newest(env.DB)).items.map((i) => i.id)).toEqual([got.id]);
    expect(await objects()).toEqual([objectKey(got.id)]);
    await openObject(key, got.id, await stored(got.id));
  });

  it("a database that wrote and lost its answer makes no second message [RTE-02]", async () => {
    const d = unreliable(env.DB);
    d.next("lose-the-answer");
    const got = await arrive({}, "owner@mine.example", T0, { DB: d.db, MAIL: env.MAIL, MARK_SECRET: stores.MARK_SECRET });
    expect(got.kept).toBe("later");
    const { next } = await newest(env.DB);
    await tick(stores, T0 + 1000);
    expect((await newest(env.DB)).next).toBe(next); // and no device is told of it again
    expect(await count("messages")).toBe(1);
    expect(await count("changes")).toBe(1);
    expect(await objects()).toEqual([objectKey(got.id)]);
  });

  it("what cannot be stored is not accepted, and the error says nothing of it [RTE-02]", async () => {
    const raw = letter({ subject: "Zanzibar" });
    const message = (size = raw.length) => ({
      to: "owner@mine.example", from: "x@y.example", rawSize: size, raw: new Response(raw as Uint8Array<ArrayBuffer>).body!,
      rejected: "", setReject(why: string) { this.rejected = why; },
    });
    const broken = new Proxy(env.MAIL, { get: (t, n) => (n === "put" ? async () => { throw new Error("Zanzibar"); } : Reflect.get(t, n).bind?.(t) ?? Reflect.get(t, n)) });
    const take = (m: unknown, on: object = {}) => receive(m as ForwardableEmailMessage, { ...stores, DB: env.DB, MAIL: env.MAIL, ...on }, T0, () => {});
    await expect(take(message(), { MAIL: broken })).rejects.toThrow(/^not-stored$/);
    await expect(take(message(), { MARK_SECRET: "" })).rejects.toThrow(/^not-stored$/);
    await expect(take(message(raw.length + 1))).rejects.toThrow("cut-short");
    expect(await count("messages")).toBe(0);
    const large = message(LARGEST + 1);
    await take(large);
    expect(large.rejected).toContain("25 MiB");
    await env.DB.prepare("DELETE FROM epochs").run();
    await expect(take(message())).rejects.toThrow(/^not-stored$/); // no key to seal to: never stored in the clear
    expect(await objects()).toEqual([]);
  });

  it("keeps what no parser can read, with its original", async () => {
    const deep = `From: a@b.example\r\nSubject: deep\r\nContent-Type: multipart/mixed; boundary="0"\r\n\r\n${Array.from({ length: 400 }, (_, i) => `--${i}\r\nContent-Type: multipart/mixed; boundary="${i + 1}"\r\n\r\n`).join("")}`;
    for (const raw of [new TextEncoder().encode(deep), new Uint8Array(0), crypto.getRandomValues(new Uint8Array(5000))]) {
      const { id, kept } = await ingest(stores, { raw, address: "owner@mine.example", folder: "in", at: T0 });
      expect(kept).toBe("new");
      expect((await openObject(key, id, await stored(id))).at(-1)!.bytes).toEqual(raw);
    }
  });
});

describe("the log", () => {
  it("a device that loads the newest and then follows the log has what the vault has", async () => {
    for (let i = 0; i < 7; i++) await arrive({ id: `m${i}@x` }, undefined, T0 + i);
    const start = await newest(env.DB, 3);
    expect(start.items.map((i) => i.arrived)).toEqual([T0 + 6, T0 + 5, T0 + 4]);
    expect((await since(env.DB, start.next)).items).toEqual([]);
    await arrive({ id: "m0@x" }, "other@mine.example", T0 + 50);
    await arrive({ id: "late@x" }, undefined, T0 - 5);
    const page = await since(env.DB, start.next, 1);
    expect([page.items[0]!.addresses!.length, page.more]).toEqual([2, true]);
    const rest = await since(env.DB, page.next);
    expect([rest.items.map((i) => i.arrived), rest.more]).toEqual([[T0 - 5], false]);
    expect((await since(env.DB, rest.next)).next).toBe(rest.next);
  });
});
