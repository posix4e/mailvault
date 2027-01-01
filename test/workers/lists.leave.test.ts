// Leaving a list with a tap, what it sends after, and the lists never opened (UNS-02, UNS-05, UNS-07).
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { GRACE, leave, postable, POST_BODY } from "../../src/sort/lists";
import { ingest } from "../../src/store/ingest";
import { owner, raw, setUpVault, type Set } from "../support/client";
import { toBase64 } from "../../src/store/ingest";
import { empty, stores, T0 } from "../support/vault";

let v: Set;
beforeEach(async () => {
  await empty();
  v = await setUpVault();
});

const ask = (method: string, path: string, body?: unknown) => v.phone.ask(method, path, body);
const fetchBody = (path: string) => raw("GET", path, undefined, { "x-mailvault-credential": `Vault ${toBase64(v.phone.secret)}` }, owner, T0);
const bytes = (...lines: string[]) => new TextEncoder().encode(lines.join("\r\n"));
const news = (id: string, at: number) =>
  ingest(stores, { raw: bytes("From: Weekly <news@shop.example>", "To: owner@mine.example", "List-Unsubscribe: <https://shop.example/u/1>", "List-Unsubscribe-Post: List-Unsubscribe=One-Click", "Subject: This week", `Message-ID: <${id}@x>`, "", "Deals."), address: "owner@mine.example", folder: "in", at });
const all = async () => (await ask("GET", "/api/lists")).lists as { came: number; unopened: number; lastMsg: string; left: number | null; accepted: boolean | null; muted: boolean; mark: string }[];
const junk = async (id: string) => (await env.DB.prepare("SELECT junk FROM messages WHERE id = ?1").bind(id).first<{ junk: string | null }>())!.junk;

describe("lists", () => {
  it("counts what a list sends and what was never opened; a judge's look is not an opening [UNS-07]", async () => {
    const a = await news("a", T0), b = await news("b", T0 + 1);
    expect(await all()).toMatchObject([{ came: 2, unopened: 2, lastMsg: b.id, left: null }]);
    await fetchBody(`/api/mail/${a.id}`);
    expect((await all())[0]!.unopened).toBe(2);
    await fetchBody(`/api/mail/${a.id}?seen=1`);
    expect((await all())[0]!.unopened).toBe(0);
    await news("c", T0 + 2);
    expect((await all())[0]).toMatchObject({ came: 3, unopened: 1 });
  });

  it("Keep on a suggestion is not asked again for a while [UNS-07]", async () => {
    await news("a", T0);
    const [l] = await all();
    expect((await ask("POST", "/api/lists", { mark: l!.mark })).ok).toBe(true);
    expect((await all())[0]!.muted).toBe(true);
    expect((await ask("POST", "/api/lists", { mark: "nope" })).ok).toBe(false);
  });

  it("one tap is sent from the vault as RFC 8058 asks, and whether the list took it is kept [UNS-02]", async () => {
    await news("a", T0);
    const sent: { url: string; init: RequestInit }[] = [];
    const post = (async (url: string, init: RequestInit) => (sent.push({ url, init }), new Response(null, { status: 202 }))) as unknown as typeof fetch;
    expect(await leave(stores, { sender: "News@Shop.example", how: "oneclick", url: "https://shop.example/u/1" }, T0, post)).toEqual({ ok: true, accepted: true, result: "accepted" });
    expect(sent).toMatchObject([{ url: "https://shop.example/u/1", init: { method: "POST", body: POST_BODY } }]);
    expect((await all())[0]).toMatchObject({ left: T0, accepted: true });
    const refuse = (async () => new Response("no", { status: 500 })) as unknown as typeof fetch;
    expect(await leave(stores, { sender: "news@shop.example", how: "oneclick", url: "https://shop.example/u/1" }, T0, refuse)).toEqual({ ok: true, accepted: false, result: "refused" });
  });

  it("a page or a mail is remembered too, and nothing is sent anywhere but a named https host [UNS-02]", async () => {
    expect(await ask("POST", "/api/leave", { sender: "news@shop.example", how: "page" })).toMatchObject({ ok: true });
    for (const url of ["http://shop.example/u", "https://user@shop.example/u", "https://198.51.100.7/u", "https://[::1]/u", "javascript:x"]) expect(postable(url)).toBe(false);
    expect((await ask("POST", "/api/leave", { sender: "news@shop.example", how: "oneclick", url: "http://shop.example/u" })).ok).toBe(false);
  });

  it("what a list sends three days after it was left is in Junk, and before that it is not [UNS-05]", async () => {
    await ask("POST", "/api/leave", { sender: "news@shop.example", how: "page" });
    const left = (await env.DB.prepare("SELECT at FROM left_lists").first<{ at: number }>())!.at;
    const soon = await news("soon", left + 1000), late = await news("late", left + GRACE + 1000);
    expect([await junk(soon.id), await junk(late.id)]).toEqual([null, "left"]);
  });

  it("Not junk on a left list's mail joins the list again, and on other junk leaves it left [UNS-05]", async () => {
    await ask("POST", "/api/leave", { sender: "news@shop.example", how: "page" });
    const left = (await env.DB.prepare("SELECT at FROM left_lists").first<{ at: number }>())!.at;
    const early = await news("early", left + 1000), late = await news("late", left + GRACE + 1000);
    // reported by hand, it is not in Junk for the list
    await ask("POST", "/api/ops", { op: "operation-junk-0001", do: { act: "junk", ids: [early.id], as: "spam" } });
    await ask("POST", "/api/ops", { op: "operation-keep-0001", do: { act: "notjunk", ids: [early.id] } });
    expect((await all())[0]!.left).toBe(left);
    expect((await ask("POST", "/api/ops", { op: "operation-keep-0002", do: { act: "notjunk", ids: [late.id] } })).ok).toBe(true);
    expect([await junk(late.id), (await all())[0]!.left]).toEqual([null, null]);
    expect(await junk((await news("after", left + GRACE + 2000)).id)).toBeNull();
  });

  it("a left list's later mail goes where the owner chose: Junk by default, or Done, or Expiring for 30 days, never told of [UNS-05]", async () => {
    await env.DB.prepare("INSERT INTO notified (holder, token, gateway, at) VALUES (?1, 't', 'production', 1)").bind(v.phone.id).run();
    const marks = async (id: string) => env.DB.prepare("SELECT junk, done_at, expires_at FROM messages WHERE id = ?1").bind(id).first<{ junk: string | null; done_at: number | null; expires_at: number }>();
    const told = async (id: string) => (await env.DB.prepare("SELECT count(*) AS n FROM notices WHERE msg = ?1").bind(id).first<{ n: number }>())!.n;
    expect((await ask("POST", "/api/leave", { sender: "news@shop.example", how: "page", goesTo: "done" })).ok).toBe(true);
    const at = (await env.DB.prepare("SELECT at FROM left_lists").first<{ at: number }>())!.at;
    const soon = await news("soon", at + 1000), done = await news("done", at + GRACE + 1000);
    expect(await marks(soon.id)).toMatchObject({ junk: null, done_at: null });
    expect(await marks(done.id)).toMatchObject({ junk: null, done_at: at + GRACE + 1000 });
    expect((await all())[0]).toMatchObject({ left: at, goesTo: "done" });
    // what it sent after is with what a rule catches, under the list's mark, for Return
    const mark = (await all())[0]!.mark;
    expect((await ask("GET", `/api/ruled/${mark}`)).items.map((i: { id: string }) => i.id)).toEqual([done.id]);
    await ask("POST", "/api/leave", { sender: "news@shop.example", how: "page", goesTo: "expire30" });
    const left = (await env.DB.prepare("SELECT at FROM left_lists").first<{ at: number }>())!.at;
    const expiring = await news("expiring", left + GRACE + 1000);
    expect(await marks(expiring.id)).toMatchObject({ junk: null, done_at: left + GRACE + 1000, expires_at: left + GRACE + 1000 + 30 * 86_400_000 });
    // as before there was a choice, left out it is Junk
    await ask("POST", "/api/leave", { sender: "news@shop.example", how: "page" });
    const junked = await news("junked", left + GRACE + 2000);
    expect(await marks(junked.id)).toMatchObject({ junk: "left", done_at: null });
    expect([await told(soon.id), await told(done.id), await told(expiring.id), await told(junked.id)]).toEqual([1, 0, 0, 0]);
    expect((await ask("POST", "/api/leave", { sender: "news@shop.example", how: "page", goesTo: "trash" })).ok).toBe(false);
    // a block wins over the list's choice
    await ask("POST", "/api/leave", { sender: "news@shop.example", how: "page", goesTo: "done" });
    await ask("POST", "/api/rulings", { sender: "news@shop.example", what: "block" });
    const blocked = await news("blocked", left + GRACE + 3000);
    expect(await marks(blocked.id)).toMatchObject({ junk: "blocked", done_at: null });
    // erased, nothing is said of which list it came from or what took it
    const { tick } = await import("../../src/jobs/tick");
    await env.DB.prepare("UPDATE messages SET state = 'expired', left_at = ?1").bind(T0).run();
    await tick(stores, T0 + 8 * 86_400_000);
    expect(await env.DB.prepare("SELECT (SELECT count(*) FROM list_of) AS l, (SELECT count(*) FROM ruled) AS r, (SELECT count(*) FROM messages WHERE state <> 'gone') AS m").first()).toEqual({ l: 0, r: 0, m: 0 });
  });

  it("a left list that claims one of the owner's own domains still goes where the owner chose, never to the Inbox [UNS-05]", async () => {
    await env.DB.prepare("INSERT INTO owned (name, kind) VALUES ('theirs.example', 'domain')").run();
    await env.DB.prepare("INSERT INTO notified (holder, token, gateway, at) VALUES (?1, 't', 'production', 1)").bind(v.phone.id).run();
    expect((await ask("POST", "/api/rules", { sender: "@theirs.example", goesTo: "done" })).error).toBe("own");
    expect((await ask("POST", "/api/leave", { sender: "news@theirs.example", how: "page", goesTo: "done" })).ok).toBe(true);
    const at = (await env.DB.prepare("SELECT at FROM left_lists").first<{ at: number }>())!.at;
    const ours = (id: string, from: string, when: number) =>
      ingest(stores, { raw: bytes(`From: ${from}`, "To: owner@mine.example", "List-Unsubscribe: <https://theirs.example/u/1>", "Subject: This month", `Message-ID: <${id}@x>`, "", "News."), address: "owner@mine.example", folder: "in", at: when });
    const later = await ours("later", "Ours <news@theirs.example>", at + GRACE + 1000);
    const other = await ours("other", "Desk <desk@theirs.example>", at + GRACE + 1000);
    const marks = async (id: string) => env.DB.prepare("SELECT junk, done_at FROM messages WHERE id = ?1").bind(id).first<{ junk: string | null; done_at: number | null }>();
    expect(await marks(later.id)).toMatchObject({ junk: null, done_at: at + GRACE + 1000 });
    // no rule takes the owner's domain: only the list they left
    expect(await marks(other.id)).toMatchObject({ junk: null, done_at: null });
    expect((await env.DB.prepare("SELECT count(*) AS n FROM notices WHERE msg = ?1").bind(later.id).first<{ n: number }>())!.n).toBe(0);
  });

  it("the Lists page says what came of each one-tap request, and that it holds at most 500 lists of what came since they were counted [UNS-09]", async () => {
    const list = (who: string, id: string, at: number) =>
      ingest(stores, { raw: bytes(`From: ${who}`, "To: owner@mine.example", "List-Unsubscribe: <https://shop.example/u/1>", `Message-ID: <${id}@x>`, "", "Deals."), address: "owner@mine.example", folder: "in", at });
    await list("taken@shop.example", "t", T0);
    await list("refused@shop.example", "r", T0 + 1);
    await list("silent@shop.example", "s", T0 + 2);
    await list("page@shop.example", "p", T0 + 3);
    const answer = (status: number | null) => (async () => (status === null ? Promise.reject(new Error("no answer")) : new Response(null, { status }))) as unknown as typeof fetch;
    expect(await leave(stores, { sender: "taken@shop.example", how: "oneclick", url: "https://shop.example/u/1" }, T0, answer(200))).toEqual({ ok: true, accepted: true, result: "accepted" });
    expect(await leave(stores, { sender: "refused@shop.example", how: "oneclick", url: "https://shop.example/u/1" }, T0, answer(403))).toEqual({ ok: true, accepted: false, result: "refused" });
    expect(await leave(stores, { sender: "silent@shop.example", how: "oneclick", url: "https://shop.example/u/1" }, T0, answer(null))).toEqual({ ok: true, accepted: false, result: "silent" });
    await leave(stores, { sender: "page@shop.example", how: "page" }, T0);
    const got = await ask("GET", "/api/lists");
    expect([got.more, got.most, got.covers]).toEqual([false, 500, "since-counted"]);
    expect(got.lists.map((l: { result: string | null; accepted: boolean | null; goesTo: string | null }) => [l.result, l.accepted, l.goesTo])).toEqual([
      [null, null, "junk"], ["silent", false, "junk"], ["refused", false, "junk"], ["accepted", true, "junk"],
    ]);
    // past 500, the newest 500 and word that there are more
    await env.DB.prepare(
      "WITH RECURSIVE k(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM k WHERE i < 499) INSERT INTO lists (mark, came, unopened, last, last_msg, epoch, sealed) SELECT printf('%032x', i), 1, 1, ?1 + i, printf('%032x', i), 1, x'00' FROM k",
    ).bind(T0 + 10).run();
    const full = await ask("GET", "/api/lists");
    expect([full.lists.length, full.more, full.lists.some((l: { result: string | null }) => l.result !== null)]).toEqual([500, true, false]);
  });
});
