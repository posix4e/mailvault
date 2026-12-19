// HLT-06. On 2026-12-16 two of v1's timed queries read every message each five minutes, and D1 refused the app
// meanwhile. So every statement the vault runs is caught here as it runs, and SQLite is asked how it would do it: it
// may go through the few rows of a list it was given, never through a table that grows with the mail.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { tick } from "../../src/jobs/tick";
import { act, did, GRACE, sweepCount, type Act } from "../../src/ops/act";
import { connect, disconnect, finishReconnect, health, startReconnect } from "../../src/gmail/accounts";
import { doubts, drain, failures, retry, takeDoubt } from "../../src/gmail/drain";
import { mirror, queueJunk, stuck } from "../../src/gmail/mirror";
import { drafts, drop, dropFile, putFile, save } from "../../src/send/drafts";
import { mayStart, send, senders, settleOne } from "../../src/send/send";
import { DAY } from "../../src/store/ingest";
import { writePrefs } from "../../src/store/prefs";
import { leave as leaveList, lists } from "../../src/sort/lists";
import { returnRuled, ruledBy, rules, setRule } from "../../src/sort/rules";
import { knowMany } from "../../src/sort/senders";
import { CLIENT, Google, REDIRECT, SECRET, VERIFIER } from "../support/google";
import { counts, LISTS, page } from "../../src/sync/lists";
import { newest, since, these } from "../../src/sync/log";
import { cards, index } from "../../src/search/pieces";
import { arrive, freshVault, letter, stores, T0 } from "../support/vault";

const GROWING = ["messages", "claims", "changes", "ops", "op_items", "cards", "events", "gmail_ids", "gmail_todo", "gmail_queue", "gmail_did", "gmail_doubts", "drafts", "sends", "echoes", "ruled", "list_of", "caught"];

function watched(db: D1Database, seen: Set<string>): D1Database {
  return new Proxy(db, {
    get(target, name) {
      if (name === "prepare") return (sql: string) => (seen.add(sql), target.prepare(sql));
      const value = Reflect.get(target, name) as unknown;
      return typeof value === "function" ? (value as (...a: unknown[]) => unknown).bind(target) : value;
    },
  });
}

async function wholeTableReads(sql: string): Promise<string[]> {
  const params = Math.max(0, ...[...sql.matchAll(/\?(\d+)/g)].map((m) => Number(m[1])), (sql.match(/\?(?!\d)/g) ?? []).length);
  const { results } = await env.DB.prepare(`EXPLAIN QUERY PLAN ${sql}`).bind(...Array.from({ length: params }, () => null)).all<{ detail: string }>();
  const alias = new Map([...sql.matchAll(/\b(messages|claims|changes|ops|op_items|cards|events|gmail_ids|gmail_todo|gmail_queue|gmail_did|gmail_doubts|drafts|sends|echoes|ruled|list_of|caught)\s+(?:AS\s+)?([a-z])\b/g)].map((m) => [m[2]!, m[1]!]));
  const steps = results.map((r) => r.detail);
  const sorts = steps.some((d) => d.includes("TEMP B-TREE"));
  const ends = /ORDER BY[\s\S]*LIMIT/.test(sql) && !sorts;
  const mail = (name: string) => GROWING.includes(alias.get(name) ?? name);
  return steps.filter((d) => {
    const m = /^(SCAN|SEARCH) (\w+)(.*)$/.exec(d);
    if (!m || !mail(m[2]!)) return false;
    // Reading an index in order is right only when a LIMIT ends it, and it cannot end what must be sorted first.
    // "Done all" is about the whole Inbox, and this index holds the Inbox and nothing else.
    if (d === "SCAN m USING INDEX messages_inbox") return false;
    if (m[1] === "SCAN") return !(ends && /USING (COVERING )?INDEX/.test(m[3]!));
    // Looking up by something nearly every row has is the whole table under another name.
    return /\((kind|state|folder)=\?\)$/.test(m[3]!) || (sorts && /LIMIT/.test(sql));
  });
}

/** Everything Gmail's side does, so that each of its statements is seen: connecting, fetching, a gap, failures, mail
    that left, the mirror and junk, reconnecting and disconnecting. */
async function gmail(on: typeof stores & { GMAIL_SECRET: string }): Promise<void> {
  const g = new Google();
  const me = "owner@gmail.example";
  const ge = { ...on, GOOGLE: g.ask };
  const grant = (code: string) => ({ client: CLIENT, secret: SECRET, code, verifier: VERIFIER, redirect: REDIRECT });
  expect((await connect(ge, grant(g.code(me)), T0)).ok).toBe(true);
  await writePrefs(ge.DB, { gmailArchive: true });
  const g1 = g.deliver(me, letter({ id: "g1@x" }));
  g.deliver(me, letter({ id: "g2@x" }), ["SPAM"]);
  const bad = g.deliver(me, letter({ id: "g3@x" }));
  g.fail(new RegExp(bad), "500", 100);
  // five that Gmail says are near the largest: the run holds four, and the fifth waits
  for (let i = 0; i < 5; i++) g.deliver(me, letter({ id: `big${i}@x` }), ["INBOX"], T0, 24 * 1024 * 1024);
  await drain(ge, T0);
  g.fail(/history/, "500");
  await drain(ge, T0 + 1);
  g.pageSize = 3;
  g.deliver(me, letter({ id: "g4@x" }));
  g.forget(me);
  await drain(ge, T0 + DAY);
  await drain(ge, T0 + 9 * DAY);
  await retry(ge.DB, {}, T0 + 9 * DAY);
  await retry(ge.DB, { account: me, gid: bad }, T0 + 9 * DAY);
  await failures(ge.DB, T0);
  // the test's own look, not watched
  const { results } = await env.DB.prepare("SELECT msg FROM gmail_ids").all<{ msg: string }>();
  const ids = results.map((r) => r.msg);
  await act(ge.DB, { id: "p", assistant: false }, "operation-in-plans-gmail", { act: "done", ids }, T0);
  await mirror(ge, T0);
  await act(ge.DB, { id: "p", assistant: false }, "operation-in-plans-gmail2", { act: "undo", of: "operation-in-plans-gmail" }, T0);
  await ge.DB.batch([queueJunk(ge.DB, "SELECT value FROM json_each(?1)", JSON.stringify(ids), true, T0)]);
  await mirror(ge, T0);
  g.fail(/modify/, "500");
  await ge.DB.batch([queueJunk(ge.DB, "SELECT value FROM json_each(?1)", JSON.stringify(ids), false, T0)]);
  await mirror(ge, T0);
  await act(ge.DB, { id: "p", assistant: false }, "operation-in-plans-gmail3", { act: "expire", ids: [(await env.DB.prepare("SELECT msg FROM gmail_ids WHERE gid = ?1").bind(g1).first<{ msg: string }>())!.msg] }, T0);
  g.deliver(me, letter({ id: "g1@x", text: "Another." }));
  await drain(ge, T0 + 10 * DAY);
  const [d] = await doubts(ge.DB);
  if (d) await takeDoubt(ge, d, T0);
  await health(ge.DB, T0);
  await stuck(ge.DB);
  const start = await startReconnect(ge, { address: me, redirect: REDIRECT }, T0);
  if (start.ok) await finishReconnect(ge, { state: start.state, code: g.code(me) }, T0);
  g.refuse(me);
  await act(ge.DB, { id: "p", assistant: false }, "operation-in-plans-gmail4", { act: "done", ids }, T0);
  await mirror(ge, T0 + 11 * DAY);
  await drain(ge, T0 + 11 * DAY);
  await act(ge.DB, { id: "p", assistant: false }, "operation-in-plans-gmail5", { act: "undone", ids }, T0);
  await mirror(ge, T0 + 12 * DAY);
  await disconnect(ge, { address: me });
}

/** Rules, and lists that were left: making and taking them away, mail they catch, their pages, and Return. */
async function ruling(on: typeof stores): Promise<void> {
  const mail = (from: string, id: string, at = T0, extra?: string) => arrive({ from, id, ...(extra ? { extra } : {}) }, "owner@mine.example", at, on);
  await setRule(on, { sender: "news@shop.example", goesTo: "done" }, T0);
  await setRule(on, { sender: "@deals.example", goesTo: "expire30" }, T0 + 1);
  await setRule(on, { sender: "@mine.example", goesTo: "done" }, T0);
  await knowMany(on, { known: ["vip@deals.example"] }, T0);
  for (let i = 0; i < 3; i++) await mail("Shop <news@shop.example>", `rule-${i}@x`, T0 + i);
  await mail("Deals <a@mail.deals.example>", "rule-d@x");
  await mail("VIP <vip@deals.example>", "rule-v@x");
  await leaveList(on, { sender: "weekly@list.example", how: "page", goesTo: "done" }, T0 - 10 * DAY);
  await mail("Weekly <weekly@list.example>", "rule-l@x", T0, "List-Id: <weekly.list.example>");
  await lists(on.DB, T0);
  const page = await rules(on.DB, null, 1);
  await rules(on.DB, page!.next, 1);
  const mark = page!.rules[0]!.mark;
  const first = await ruledBy(on.DB, mark, null, 2);
  expect(first!.items.length).toBeGreaterThan(0);
  await ruledBy(on.DB, mark, first!.next ?? `5.${"0".repeat(32)}`, 2);
  for (const m of [mark, page!.rules.at(-1)!.mark]) {
    const back = await returnRuled(on.DB, { id: "p", assistant: false }, { mark: m, op: `operation-in-plans-return-${m.slice(0, 4)}` }, T0);
    expect(back.ok).toBe(true);
  }
  await act(on.DB, { id: "p", assistant: false }, "operation-in-plans-return-undo", { act: "undo", of: `operation-in-plans-return-${mark.slice(0, 4)}` }, T0);
  await setRule(on, { sender: "news@shop.example", goesTo: null }, T0);
}

async function writing(on: typeof stores): Promise<void> {
  const env2 = { ...on, EMAIL: { send: async () => ({ messageId: "<w@x>" }) as EmailSendResult } };
  const who = { id: "p", kind: "device" as const, abilities: [] };
  await mayStart(on.DB, { domain: "mine.example", sends: true });
  await senders(env2);
  for (const c of ["1", "2", "3"]) {
    const id = c.repeat(32);
    await save(env2, who, { id, was: 0, epoch: 1, sealed: "AAAA" }, T0);
    await save(env2, who, { id, was: 1, epoch: 1, sealed: "AAAB" }, T0);
    await save(env2, { ...who, kind: "assistant" }, { id, was: 1, epoch: 1, sealed: "AAAC" }, T0);
    await putFile(env2, who, new URLSearchParams({ draft: id, file: id, piece: "0" }), new Response("x").body);
    const ask = { id, draft: id, was: 2, from: { name: "", address: "me@mine.example" }, to: [{ name: "", address: "a@b.example" }], cc: [], bcc: [], subject: "", text: c, inReplyTo: "", references: [], files: [] };
    if (c === "2") env2.EMAIL = { send: () => Promise.reject(new Error()) };
    if (c !== "3") await send(env2, ask, T0);
  }
  await settleOne(env2, { id: "2".repeat(32), sent: false }, T0);
  await dropFile(env2, who, { draft: "3".repeat(32), file: "3".repeat(32) });
  await drop(env2, who, { id: "3".repeat(32), was: 2 }, T0);
  await drafts(on.DB);
  await did(on.DB, "p");
  await index(on.DB);
  await cards(on.DB, null);
  await cards(on.DB, `5.${"0".repeat(32)}`);
  await these(on.DB, ["1".repeat(32)]);
}

describe("HLT-06: what the vault asks of its database", () => {
  beforeEach(async () => void (await freshVault()));

  it("never reads a whole table, in anything it does [HLT-06]", async () => {
    const seen = new Set<string>();
    const on = { DB: watched(env.DB, seen), MAIL: env.MAIL, MARK_SECRET: stores.MARK_SECRET };
    const { id } = await arrive({}, "a@mine.example", T0, on);
    await arrive({}, "b@mine.example", T0, on);
    const all: Act[] = [
      { act: "done", ids: [id] }, { act: "undone", ids: [id] }, { act: "snooze", ids: [id], until: T0 + DAY }, { act: "unsnooze", ids: [id] },
      { act: "toread", ids: [id] }, { act: "untoread", ids: [id] }, { act: "keep", ids: [id], until: T0 }, { act: "unkeep", ids: [id] },
      { act: "undo", of: "operation-in-plans-0" }, { act: "sweep", asOf: 99, count: 1 }, { act: "expire", ids: [id] }, { act: "restore", ids: [id] },
    ];
    for (const [i, a] of all.entries()) {
      for (const assistant of [false, true]) {
        const got = await act(on.DB, { id: assistant ? "h" : "p", assistant }, `operation-in-plans-${assistant ? "h" : ""}${i}`, a, T0);
        if (!assistant) expect([a.act, got.ok]).toEqual([a.act, true]);
      }
    }
    await since(on.DB, 0);
    await newest(on.DB);
    await counts(on.DB, T0);
    await sweepCount(on.DB, 5, T0);
    for (const name of Object.keys(LISTS)) for (const after of [null, `5.${"0".repeat(32)}`]) await page(on.DB, name, after, 50, T0);
    await gmail({ ...on, GMAIL_SECRET: "a gmail secret for the tests and nothing else" });
    await writing(on);
    await ruling(on);
    for (const now of [T0, T0 + 91 * DAY, T0 + 92 * DAY + GRACE, T0 + 900 * DAY]) await tick(on, now);
    expect(await env.DB.prepare("SELECT count(*) AS n FROM messages WHERE state = 'gone'").first("n")).toBeGreaterThan(1);
    expect(await env.DB.prepare("SELECT count(*) AS n FROM ops").first("n")).toBe(0);

    const bad: string[] = [];
    for (const sql of seen) for (const scan of await wholeTableReads(sql)) bad.push(`${scan}\n    ${sql.replace(/\s+/g, " ").slice(0, 160)}`);
    expect(bad).toEqual([]);
    expect(seen.size).toBeGreaterThan(30);
  });

  it("and this test would notice one", async () => {
    expect(await wholeTableReads("SELECT id FROM messages WHERE size > ?1")).toHaveLength(1);
    expect(await wholeTableReads("SELECT m.id FROM messages m WHERE m.size > ?1 LIMIT 5")).toHaveLength(1);
    // As these two were first written. At 400,000 messages they read 1,200,000 and 800,000 rows for 500.
    const join = "SELECT c.seq, m.envelope FROM messages m JOIN changes c ON c.kind = 'msg' AND c.id = m.id WHERE m.state = 'live' ORDER BY m.arrived_at DESC LIMIT ?1";
    const log = "SELECT c.seq, m.envelope FROM changes c JOIN messages m ON m.id = c.id WHERE c.seq > ?1 AND c.kind = 'msg' ORDER BY c.seq LIMIT ?2";
    expect((await wholeTableReads(join)).length).toBeGreaterThan(0);
    expect((await wholeTableReads(log)).length).toBeGreaterThan(0);
  });
});
