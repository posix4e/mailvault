// Rules for future mail: a sender's or a domain's new mail straight to Done, or to Expiring for 30 days (RULE-01 to
// RULE-03).
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { api } from "../../src/api";
import { drain } from "../../src/gmail/drain";
import { mirror } from "../../src/gmail/mirror";
import { tick } from "../../src/jobs/tick";
import { SHARED } from "../../src/sort/senders";
import bulkLean from "../../lean/Vault/Bulk.lean?raw";
import { marker } from "../../src/seal/marks";
import { DAY, fromBase64, ingest, toBase64 } from "../../src/store/ingest";
import { Holder, lock, owner, setUpVault, type Answer, type Set } from "../support/client";
import { CLIENT, Google, REDIRECT, SECRET, VERIFIER } from "../support/google";
import { open } from "../support/open";
import { arrive, empty, letter, stores, T0 } from "../support/vault";

let v: Set;
let n = 0;
const hex = () => [...crypto.getRandomValues(new Uint8Array(16))].map((b) => b.toString(16).padStart(2, "0")).join("");
const ask = (method: string, path: string, body?: unknown) => v.phone.ask(method, path, body);
const ruleOf = (sender: string, goesTo: string | null) => ask("POST", "/api/rules", { sender, goesTo });
const from = (who: string, id: string, at = T0) => arrive({ from: who, id }, "owner@mine.example", at);
const list = async (name: string) => ((await ask("GET", `/api/list?name=${name}`)).items as { id: string }[]).map((i) => i.id);
const row = (id: string) =>
  env.DB.prepare("SELECT done_at, expires_at, usual_expiry, junk, state FROM messages WHERE id = ?1").bind(id).first<{ done_at: number | null; expires_at: number | null; usual_expiry: number; junk: string | null; state: string }>();
const notices = async (id: string) => (await env.DB.prepare("SELECT count(*) AS n FROM notices WHERE msg = ?1").bind(id).first<{ n: number }>())!.n;
const markOf = async (sender: string) => (await marker(stores.MARK_SECRET)).sender(sender);
const ruled = async (mark: string) => ((await env.DB.prepare("SELECT msg FROM ruled WHERE mark = ?1 ORDER BY at DESC, msg DESC").bind(mark).all<{ msg: string }>()).results.map((r) => r.msg));

beforeEach(async () => {
  await empty();
  v = await setUpVault();
  await env.DB.prepare("INSERT INTO owned (name, kind) VALUES ('mine.example', 'domain')").run();
  await env.DB.prepare("INSERT INTO notified (holder, token, gateway, at) VALUES (?1, 't', 'production', 1)").bind(v.phone.id).run();
});

describe("a rule", () => {
  it("sends a sender's new mail to Done as it arrives, with no notice; expire30 also expires it 30 days after the vault received it [RULE-01]", async () => {
    expect(await ruleOf("News@Shop.example", "done")).toMatchObject({ ok: true });
    expect(await ruleOf("@deals.example", "expire30")).toMatchObject({ ok: true });
    const before = (await from("Shop <news@shop.example>", "0@x", T0 - DAY)).id;
    const done = (await from("Shop <news@shop.example>", "1@x")).id;
    const expiring = (await from("Deals <hello@mail.deals.example>", "2@x")).id;
    const other = (await from("Maya <maya@press.example>", "3@x")).id;
    expect(await row(done)).toMatchObject({ done_at: T0, expires_at: T0 + 90 * DAY, junk: null });
    expect(await row(expiring)).toMatchObject({ done_at: T0, expires_at: T0 + 30 * DAY, usual_expiry: T0 + 90 * DAY });
    expect((await row(before))!.done_at).toBe(T0 - DAY);
    expect(await list("inbox")).toEqual([other]);
    expect((await list("done")).sort()).toEqual([before, done, expiring].sort());
    expect((await ask("GET", "/api/counts")).inbox).toBe(1);
    expect([await notices(done), await notices(expiring), await notices(other)]).toEqual([0, 0, 1]);
    expect(await ruled(await markOf("news@shop.example"))).toEqual([done, before]);
    expect(await ruled(await markOf("@deals.example"))).toEqual([expiring]);
    // In Expiring in its last week, and gone after 30 days and the 7 to restore it
    expect(await list("expiring")).toEqual([]);
    await tick(stores, T0 + 31 * DAY);
    expect((await row(expiring))!.state).toBe("expired");
    expect((await row(done))!.state).toBe("live");
    // erased, nothing is said of what caught it
    await tick(stores, T0 + 39 * DAY);
    expect([(await row(expiring))!.state, await ruled(await markOf("@deals.example"))]).toEqual(["gone", []]);
    // the same message again, to another address, is not ruled a second time and not told of
    expect((await arrive({ from: "Maya <maya@press.example>", id: "3@x" }, "me@mine.example")).kept).toBe("address");
    expect((await row(other))!.done_at).toBeNull();
  });

  it("counts from when the vault received the mail, not its date; with Archive in Gmail on, ruled Gmail mail leaves Gmail's inbox [RULE-01]", async () => {
    const g = new Google();
    const on = { ...stores, DB: env.DB, MAIL: env.MAIL, GMAIL_SECRET: "a gmail secret for the tests and nothing else", GOOGLE: g.ask };
    const call = async (method: string, path: string, body?: unknown): Promise<Answer> => {
      const request = new Request(`https://vault.example${path}`, { method, headers: { "x-mailvault-credential": `Vault ${toBase64(v.phone.secret)}` }, ...(body === undefined ? {} : { body: JSON.stringify(body) }) });
      const r = await api(request, new URL(request.url), on, owner, T0);
      return { status: r.status, ...((await r.json()) as object) } as Answer;
    };
    expect((await call("POST", "/api/gmail/connect", { client: CLIENT, secret: SECRET, code: g.code("owner@gmail.example"), verifier: VERIFIER, redirect: REDIRECT })).ok).toBe(true);
    await ruleOf("maya@press.example", "expire30");
    const old = T0 - 200 * DAY;
    // Archive in Gmail off: nothing changes there
    const quiet = g.deliver("owner@gmail.example", letter({ id: "q@x" }), ["INBOX"], old);
    const started = Date.now();
    await drain(on, T0);
    const q = (await env.DB.prepare("SELECT msg FROM gmail_ids WHERE gid = ?1").bind(quiet).first<{ msg: string }>())!.msg;
    const got = (await row(q))!;
    expect(got.done_at).toBeGreaterThanOrEqual(started);
    expect(got.done_at).toBeLessThanOrEqual(Date.now());
    // its usual expiry, from its old date, is sooner than 30 days from now, so that stands
    expect(got.expires_at).toBe(got.usual_expiry);
    await mirror(on, T0);
    expect(g.changes().filter((c) => c.url.includes("/modify"))).toEqual([]);
    // on: it leaves Gmail's inbox, and mail under no rule stays
    await call("POST", "/api/prefs", { gmailArchive: true });
    const loud = g.deliver("owner@gmail.example", letter({ id: "l@x" }), ["INBOX"], T0);
    const free = g.deliver("owner@gmail.example", letter({ id: "f@x", from: "Ola <ola@press.example>" }), ["INBOX"], T0);
    await drain(on, T0 + 60_000);
    await mirror(on, T0 + 60_000);
    expect(g.labels("owner@gmail.example", loud)).not.toContain("INBOX");
    expect(g.labels("owner@gmail.example", free)).toContain("INBOX");
    expect(g.labels("owner@gmail.example", quiet)).toContain("INBOX");
    const l = (await env.DB.prepare("SELECT msg FROM gmail_ids WHERE gid = ?1").bind(loud).first<{ msg: string }>())!.msg;
    const r = (await row(l))!;
    expect(r.expires_at! - r.done_at!).toBe(30 * DAY);
    // had already by another way, and ruled then: its Gmail copy leaves Gmail's inbox once it is fetched
    const twice = letter({ id: "t@x" });
    expect((await ingest(on, { raw: twice, address: "owner@mine.example", folder: "in", at: T0 })).kept).toBe("new");
    const copy = g.deliver("owner@gmail.example", twice, ["INBOX"], T0);
    await drain(on, T0 + 120_000);
    await mirror(on, T0 + 120_000);
    expect(g.labels("owner@gmail.example", copy)).not.toContain("INBOX");
  });

  it("gives way to Junk of any kind, and on a domain to a contact's own address; it never takes mail claiming the owner's domains, and cannot be made for them or a shared provider [RULE-02]", async () => {
    // a block wins over a rule on the same address or on its domain
    await ruleOf("news@shop.example", "done");
    await ask("POST", "/api/rulings", { sender: "@shop.example", what: "block" });
    const blocked = (await from("Shop <news@shop.example>", "b@x")).id;
    expect(await row(blocked)).toMatchObject({ junk: "blocked", done_at: null });
    expect(await ruled(await markOf("news@shop.example"))).toEqual([]);
    // Gmail's Spam too
    await ruleOf("@press.example", "done");
    const spam = await ingest(stores, { raw: letter({ id: "s@x", from: "Ola <ola@press.example>" }), address: "owner@mine.example", folder: "in", at: T0, fetched: true, junk: "gmail" });
    expect(await row(spam.id)).toMatchObject({ junk: "gmail", done_at: null });
    // a contact's own address beats the domain's rule; others at the domain, and under it, are ruled
    await ask("POST", "/api/known", { known: ["maya@press.example"] });
    const maya = (await from("Maya <maya@press.example>", "m@x")).id;
    const ola = (await from("Ola <ola@press.example>", "o@x")).id;
    const deep = (await from("Desk <desk@news.press.example>", "d@x")).id;
    expect([(await row(maya))!.done_at, (await row(ola))!.done_at, (await row(deep))!.done_at]).toEqual([null, T0, T0]);
    // but a rule on the contact's own address is the owner's word on that address
    await ruleOf("maya@press.example", "expire30");
    const maya2 = (await from("Maya <maya@press.example>", "m2@x")).id;
    expect(await row(maya2)).toMatchObject({ done_at: T0, expires_at: T0 + 30 * DAY });
    // the address's own rule beats its domain's
    await ruleOf("@deals.example", "expire30");
    await ruleOf("vip@deals.example", "done");
    expect((await row((await from("VIP <vip@deals.example>", "v@x")).id))!.expires_at).toBe(T0 + 90 * DAY);
    // what cannot be ruled
    for (const [sender, error] of [["@mine.example", "own"], ["boss@mine.example", "own"], ["@sub.mine.example", "own"], ["@gmail.com", "shared"], ["nobody", "bad-request"],
      // above or under a shared provider: Apple's relay, every UK address at Yahoo and Hotmail, and more than the one list had
      ["@appleid.com", "shared"], ["@privaterelay.appleid.com", "shared"], ["@co.uk", "shared"], ["@mx.gmail.com", "shared"], ["@duck.com", "shared"], ["@pm.me", "shared"]] as const) {
      expect(await ruleOf(sender, "done"), sender).toMatchObject({ ok: false, error });
    }
    // the vault refuses the providers the app and mvault never offer: one list, kept in both
    const lean = bulkLean.slice(bulkLean.indexOf("def SHARED : List String :="));
    expect([...lean.slice(0, lean.indexOf("]")).matchAll(/"([^"]+)"/g)].map((m) => m[1]).sort()).toEqual([...SHARED].sort());
    expect((await ask("POST", "/api/rules", { sender: "a@b.example", goesTo: "expire" })).error).toBe("bad-request");
    expect((await ruleOf("someone@gmail.com", "done")).ok).toBe(true);
    await env.DB.prepare("INSERT INTO owned (name, kind) VALUES ('owner@gmail.example', 'gmail')").run();
    expect((await ruleOf("owner@gmail.example", "done")).error).toBe("own");
    // a rule made before its domain became the owner's takes nothing that claims it
    await ruleOf("@later.example", "done");
    await env.DB.prepare("INSERT INTO owned (name, kind) VALUES ('later.example', 'domain')").run();
    const mine = (await from("Me <me@later.example>", "l@x")).id;
    expect(await row(mine)).toMatchObject({ done_at: null, junk: null });
    expect(await list("inbox")).toEqual(expect.arrayContaining([maya, mine]));
  });
});

describe("the Rules page", () => {
  it("lists each rule with what it caught; Return brings that back to the Inbox with one Undo; Remove leaves it where it is; no assistant sees or makes one [RULE-03]", async () => {
    await ruleOf("news@shop.example", "expire30");
    await ruleOf("@deals.example", "done");
    const caught: string[] = [];
    for (let i = 0; i < 5; i++) caught.push((await from("Shop <news@shop.example>", `${i}@x`, T0 + i)).id);
    await from("Deals <a@deals.example>", "d@x");
    const page = await ask("GET", "/api/rules");
    expect(page.next).toBeNull();
    // a sync asks without what each caught, which reads all of it
    expect((await ask("GET", "/api/rules?caught=no")).rules.map((r: { caught?: number }) => r.caught)).toEqual([undefined, undefined]);
    expect(page.rules.map((r: { goesTo: string; whole: boolean; caught: number }) => [r.goesTo, r.whole, r.caught]).sort()).toEqual([["done", true, 1], ["expire30", false, 5]]);
    const shop = page.rules.find((r: { goesTo: string }) => r.goesTo === "expire30");
    // the sender is sealed, for the owner's devices to read
    expect(new TextDecoder().decode(await open(v.phone.epochs.get(1)!, new TextEncoder().encode("MailVault 3"), new TextEncoder().encode(`sender\n${shop.mark}\n1`), fromBase64(shop.sealed)))).toBe("news@shop.example");
    // in pages, newest first
    const first = await ask("GET", `/api/ruled/${shop.mark}?limit=3`);
    expect(first.items.map((i: { id: string }) => i.id)).toEqual(caught.slice(2).reverse());
    const rest = await ask("GET", `/api/ruled/${shop.mark}?limit=3&after=${first.next}`);
    expect([rest.items.map((i: { id: string }) => i.id), rest.next]).toEqual([caught.slice(0, 2).reverse(), null]);
    expect((await ask("GET", `/api/ruled/${shop.mark}?after=x`)).error).toBe("bad-request");
    // a page exactly full is the last when nothing follows
    expect((await ask("GET", `/api/ruled/${shop.mark}?limit=5`)).next).toBeNull();
    expect((await ask("GET", `/api/ruled/${shop.mark}?limit=4`)).next).not.toBeNull();

    // one expired already, one the owner kept: Return brings all five back, expiring as usual
    await ask("POST", "/api/ops", { op: hex(), do: { act: "expire", ids: [caught[0]] } });
    await ask("POST", "/api/ops", { op: hex(), do: { act: "keep", ids: [caught[1]], until: null } });
    const op = `return-them-all-${++n}`.padEnd(16, "x");
    const back = await ask("POST", "/api/ruled/return", { mark: shop.mark, op });
    expect([back.ok, back.changed.sort(), back.more]).toEqual([true, [...caught].sort(), false]);
    expect((await list("inbox")).sort()).toEqual([...caught].sort());
    expect(await row(caught[2]!)).toMatchObject({ done_at: null, expires_at: T0 + 2 + 90 * DAY, state: "live" });
    expect(await row(caught[1]!)).toMatchObject({ done_at: null, expires_at: null });
    // asked again, the same answer, and nothing more done
    expect((await ask("POST", "/api/ruled/return", { mark: shop.mark, op })).changed.sort()).toEqual([...caught].sort());
    expect((await ask("POST", "/api/ruled/return", { mark: shop.mark, op: hex() })).changed).toEqual([]);
    // one Undo, as any operation, sends them back where the rule put them, the expired one to Done
    expect((await ask("POST", "/api/ops", { op: hex(), do: { act: "undo", of: op } })).changed.length).toBe(5);
    expect(await list("inbox")).toEqual([]);
    expect(await row(caught[2]!)).toMatchObject({ done_at: T0 + 2, expires_at: T0 + 2 + 30 * DAY });
    expect((await row(caught[0]!))!.state).toBe("live");
    for (const bad of [{ mark: "x", op: hex() }, { mark: shop.mark }, { mark: shop.mark, op: "short" }, { mark: shop.mark, op: hex(), after: "x" }]) expect((await ask("POST", "/api/ruled/return", bad)).status).toBe(400);

    // each Return goes on from where the last reached, as its `next` said, and looks at nothing above it again
    const place = async (id: string) => `${(await env.DB.prepare("SELECT at FROM ruled WHERE msg = ?1").bind(id).first<{ at: number }>())!.at}.${id}`;
    const [opA, opB] = [hex(), hex()];
    const below = await ask("POST", "/api/ruled/return", { mark: shop.mark, op: opA, after: await place(caught[3]!) });
    expect([below.changed.sort(), below.more, below.next]).toEqual([[caught[0], caught[1], caught[2]].sort(), false, null]);
    expect((await list("inbox")).sort()).toEqual([caught[0], caught[1], caught[2]].sort());
    const top = await ask("POST", "/api/ruled/return", { mark: shop.mark, op: opB, after: null });
    expect([top.changed.sort(), top.more]).toEqual([[caught[3], caught[4]].sort(), false]);
    for (const of of [opB, opA]) await ask("POST", "/api/ops", { op: hex(), do: { act: "undo", of } });
    expect(await list("inbox")).toEqual([]);

    // Remove: the rule goes, the caught mail stays where it is, and new mail is in the Inbox
    expect((await ruleOf("news@shop.example", null)).ok).toBe(true);
    expect((await ask("GET", "/api/rules")).rules.length).toBe(1);
    expect((await row(caught[3]!))!.done_at).toBe(T0 + 3);
    const later = (await from("Shop <news@shop.example>", "later@x")).id;
    expect(await list("inbox")).toEqual([later]);

    // the owner's alone
    const h = await Holder.make("Assistant");
    await ask("POST", "/api/assistants", { assistant: h.note(), abilities: ["read", "act"], keys: [await lock(1, v.phone.epochs.get(1)!, h)] });
    for (const [method, path, body] of [["GET", "/api/rules", undefined], ["POST", "/api/rules", { sender: "a@b.example", goesTo: "done" }], ["GET", `/api/ruled/${shop.mark}`, undefined], ["POST", "/api/ruled/return", { mark: shop.mark, op: hex() }]] as const) {
      expect((await h.ask(method, path, body)).status, path).toBe(403);
    }
  });
});
