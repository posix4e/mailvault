// What MailVault changes in Gmail: nothing, unless a switch is on or the owner reports junk.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { api } from "../../src/api";
import { drain } from "../../src/gmail/drain";
import { mirror, queueJunk } from "../../src/gmail/mirror";
import { tick } from "../../src/jobs/tick";
import { readPrefs } from "../../src/store/prefs";
import { DAY, toBase64 } from "../../src/store/ingest";
import { owner, setUpVault, type Answer, type Set } from "../support/client";
import { CLIENT, Google, REDIRECT, SECRET, VERIFIER } from "../support/google";
import { empty, letter, stores, T0 } from "../support/vault";

const ME = "owner@gmail.example";
const WORK = "work@gmail.example";
let v: Set;
let g: Google;
let on: typeof stores & { GMAIL_SECRET: string; GOOGLE: Google["ask"] };
let n = 0;

async function call(method: string, path: string, body?: unknown, now = T0, after?: (w: () => Promise<unknown>) => void): Promise<Answer> {
  const request = new Request(`https://vault.example${path}`, {
    method,
    headers: { "x-mailvault-credential": `Vault ${toBase64(v.phone.secret)}` },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
  const r = await api(request, new URL(request.url), on, owner, now, after);
  return { status: r.status, ...((await r.json()) as object) } as Answer;
}
const connect = (account: string) => call("POST", "/api/gmail/connect", { client: CLIENT, secret: SECRET, code: g.code(account), verifier: VERIFIER, redirect: REDIRECT });

/** An act through the route, and what it leaves to do after the answer, done then. */
async function mark(act: Record<string, unknown>, now = T0): Promise<string> {
  const op = `operation-mirror-${++n}`.padEnd(16, "x");
  const work: (() => Promise<unknown>)[] = [];
  const got = await call("POST", "/api/ops", { op, do: act }, now, (w) => work.push(w));
  expect(got.ok).toBe(true);
  for (const w of work) await w();
  return op;
}
const msgOf = async (account: string, gid: string) => (await env.DB.prepare("SELECT msg FROM gmail_ids WHERE account = ?1 AND gid = ?2").bind(account, gid).first<{ msg: string }>())!.msg;

beforeEach(async () => {
  await empty();
  await env.DB.batch(["gmail_accounts", "gmail_todo", "gmail_doubts", "gmail_queue", "gmail_did", "gmail_starts"].map((t) => env.DB.prepare(`DELETE FROM ${t}`)));
  v = await setUpVault();
  g = new Google();
  on = { ...stores, DB: env.DB, MAIL: env.MAIL, GMAIL_SECRET: "a gmail secret for the tests and nothing else", GOOGLE: g.ask };
  await connect(ME);
});

describe("changing Gmail", () => {
  it("connecting, fetching, marking and reconnecting change nothing in Gmail while its switch is off; reporting junk does [GML-07]", async () => {
    expect((await readPrefs(env.DB)).gmailArchive).toBe(false);
    const a = g.deliver(ME, letter({ id: "a@x" }));
    const b = g.deliver(ME, letter({ id: "b@x" }), ["SPAM"]);
    g.deliver(ME, letter({ id: "c@x" }), ["SENT"]);
    g.fail(/format=raw/, "500");
    await drain(on, T0);
    await drain(on, T0 + DAY);
    const ma = await msgOf(ME, a);
    const op = await mark({ act: "done", ids: [ma] });
    await mark({ act: "undo", of: op });
    await mark({ act: "done", ids: [ma] });
    await mark({ act: "undone", ids: [ma] });
    await mark({ act: "sweep", asOf: 1e9, count: (await call("GET", "/api/sweep?asOf=1000000000")).count });
    for (const t of [T0, T0 + DAY, T0 + 2 * DAY]) await tick(on, t);
    for (const p of ["/api/gmail", "/api/gmail/failures", "/api/gmail/doubts"]) await call("GET", p);
    await call("POST", "/api/gmail/retry", {});
    await call("POST", "/api/gmail/reconnect", { address: ME, redirect: REDIRECT });
    g.refuse(ME);
    await drain(on, T0 + 3 * DAY);
    expect(await env.DB.prepare("SELECT count(*) AS n FROM gmail_queue").first("n")).toBe(0);
    expect(g.changes()).toEqual([]);
    expect(g.asked.length).toBeGreaterThan(15);
    expect(g.asked.every((x) => x.method === "GET" || x.url === "https://oauth2.googleapis.com/token")).toBe(true);
    await connect(ME);
    // Reporting junk is the owner's own act on a message, and needs no switch
    const mb = await msgOf(ME, b);
    await env.DB.batch([queueJunk(env.DB, "SELECT value FROM json_each(?1)", JSON.stringify([ma, mb]), true, T0)]);
    await mirror(on, T0);
    expect(g.changed()).toEqual([`modify ${a}`]);
    // and disconnecting ends the grant, which is no change to the mail
    await call("POST", "/api/gmail/disconnect", { address: ME });
    expect(g.changes()).toHaveLength(1);
  });

  it("with Archive in Gmail on, done takes a message out of Gmail's inbox at once and Undo puts back only what it took out [GML-08]", async () => {
    const before = g.deliver(ME, letter({ id: "before@x" }));
    const a = g.deliver(ME, letter({ id: "a@x" }));
    const archived = g.deliver(ME, letter({ id: "archived@x" }), ["IMPORTANT"]);
    const both = letter({ id: "both@x" });
    const shared = g.deliver(ME, both);
    await connect(WORK);
    const sharedWork = g.deliver(WORK, both);
    await drain(on, T0);
    const [mBefore, mA, mArchived, mShared] = await Promise.all([msgOf(ME, before), msgOf(ME, a), msgOf(ME, archived), msgOf(ME, shared)]);
    expect(await msgOf(WORK, sharedWork)).toBe(mShared);

    // marked before the switch was on: never touched, not even by its Undo
    const early = await mark({ act: "done", ids: [mBefore] });
    expect((await call("POST", "/api/prefs", { gmailArchive: "yes" })).status).toBe(400);
    expect((await call("POST", "/api/prefs", { gmailArchive: true })).gmailArchive).toBe(true);
    await mark({ act: "undo", of: early });
    // marked done now: out of the inbox before the next tick
    const asked = g.changes().length;
    const op = await mark({ act: "done", ids: [mA, mArchived, mShared] });
    expect(g.labels(ME, a)).not.toContain("INBOX");
    // already out of Gmail's inbox, or in two accounts: left alone
    expect(g.labels(ME, archived)).toEqual(["IMPORTANT"]);
    expect([g.labels(ME, shared), g.labels(WORK, sharedWork)]).toEqual([["INBOX", "UNREAD"], ["INBOX", "UNREAD"]]);
    expect(g.changes().slice(asked)).toHaveLength(1);
    expect(g.labels(ME, before)).toContain("INBOX");
    // Undo puts back what MailVault took out, and adds INBOX to nothing that did not have it
    await mark({ act: "undo", of: op });
    expect(g.labels(ME, a)).toContain("INBOX");
    expect(g.labels(ME, archived)).toEqual(["IMPORTANT"]);
    expect(g.changes().slice(asked)).toHaveLength(2);
    // "Done all" is a mark like any other
    await mark({ act: "sweep", asOf: 1e9, count: (await call("GET", "/api/sweep?asOf=1000000000")).count });
    expect(g.labels(ME, a)).not.toContain("INBOX");
    expect(await env.DB.prepare("SELECT count(*) AS n FROM gmail_queue").first("n")).toBe(0);
  });

  it("GML-08: a change whose answer is lost, refused or late is made later, once, and taken back exactly", async () => {
    await call("POST", "/api/prefs", { gmailArchive: true });
    const a = g.deliver(ME, letter({ id: "a@x" }));
    const b = g.deliver(ME, letter({ id: "b@x" }));
    await drain(on, T0);
    const [mA, mB] = [await msgOf(ME, a), await msgOf(ME, b)];
    // Google took them out and the answer was lost: counted as a try, and asked again without looking, as what MailVault did
    g.fail(/batchModify/, "lose");
    await mark({ act: "done", ids: [mA, mB] });
    const inbox = () => [g.labels(ME, a), g.labels(ME, b)].map((l) => l.includes("INBOX"));
    expect(inbox()).toEqual([false, false]);
    const state = () => env.DB.prepare("SELECT (SELECT group_concat(state) FROM gmail_did) AS did, (SELECT group_concat(tries) FROM gmail_queue) AS tries").first();
    expect(await state()).toEqual({ did: "sending,sending", tries: "1,1" });
    // a tick before the wait is over does nothing; the one after asks again, and Google's 500 is a second try
    const changes = g.changes().length;
    await tick(on, T0 + 60_000);
    expect(g.changes().slice(changes)).toEqual([]);
    g.fail(/batchModify/, "500");
    await tick(on, T0 + 16 * 60_000);
    expect(await state()).toEqual({ did: "sending,sending", tries: "2,2" });
    await tick(on, T0 + 47 * 60_000);
    expect(inbox()).toEqual([false, false]);
    expect(await state()).toEqual({ did: "done,done", tries: null });
    // labels were read once, before the first ask
    expect(g.batches()).toEqual([2]);
    // the owner changes their mind before Gmail is told: the last word is what Gmail is left with
    g.fail(/oauth2.*token/, "500");
    const back = await mark({ act: "undone", ids: [mA] }, T0 + 20 * 60_000);
    await mark({ act: "done", ids: [mA] }, T0 + 20 * 60_000);
    await mark({ act: "undo", of: back }, T0 + 20 * 60_000);
    await tick(on, T0 + 50 * 60_000);
    expect(g.labels(ME, a)).not.toContain("INBOX");
    // the grant refused: what waits is made once the account is reconnected (GML-09)
    g.refuse(ME);
    await mark({ act: "undone", ids: [mA, mB] }, T0 + DAY);
    await tick(on, T0 + DAY + 5 * 60_000);
    expect(g.labels(ME, a)).not.toContain("INBOX");
    expect(await env.DB.prepare("SELECT tries FROM gmail_queue ORDER BY msg").all().then((r) => r.results)).toEqual([{ tries: 0 }, { tries: 0 }]);
    await connect(ME);
    await tick(on, T0 + DAY + 15 * 60_000);
    expect(inbox()).toEqual([true, true]);
    expect(await env.DB.prepare("SELECT count(*) AS n FROM gmail_did").first("n")).toBe(0);
  });

  it("with Archive in Gmail as it arrives on, each new message leaves Gmail's inbox once all of it is here, and no other does [GML-14]", async () => {
    expect((await readPrefs(env.DB)).gmailArrive).toBe(false);
    const before = g.deliver(ME, letter({ id: "before@x" }));
    await tick(on, T0);
    await call("POST", "/api/prefs", { gmailArrive: true });
    const a = g.deliver(ME, letter({ id: "a@x" }));
    const spam = g.deliver(ME, letter({ id: "s@x" }), ["SPAM"]);
    // one that cannot be stored yet stays there until it is
    g.fail(/format=raw/, "500");
    await tick(on, T0 + 300_000);
    const changed = () => g.changed().map((c) => c.split(" ")[1]);
    expect(changed().length).toBeLessThanOrEqual(1);
    await tick(on, T0 + DAY);
    await tick(on, T0 + DAY + 300_000);
    expect(changed()).toEqual([a]);
    expect(g.labels(ME, a)).not.toContain("INBOX");
    expect(g.labels(ME, before)).toContain("INBOX");
    expect(g.labels(ME, spam)).toEqual(["SPAM"]);
    // done, not done and Undo here change nothing more there
    const id = await msgOf(ME, a);
    await mark({ act: "done", ids: [id] }, T0 + DAY + 400_000);
    await mark({ act: "undone", ids: [id] }, T0 + DAY + 500_000);
    expect(changed()).toEqual([a]);
    expect(g.labels(ME, a)).not.toContain("INBOX");
    // only its headers are here: the rest is in Gmail alone, so it stays
    const { settle } = await import("../../src/gmail/drain");
    await env.DB.batch(settle(env.DB, ME, "big", { kind: "stored", outcome: { id: "f".repeat(32), kept: "new" }, whole: false }, T0));
    await env.DB.batch(settle(env.DB, ME, "late", { kind: "stored", outcome: { id: "e".repeat(32), kept: "later" }, whole: true }, T0));
    expect((await env.DB.prepare("SELECT count(*) AS n FROM gmail_queue").first<{ n: number }>())!.n).toBe(0);
  });

  it("expiring by bulk also archives in Gmail when Archive in Gmail is on: each part goes as done then expire, and what is spared stays [BULK-11]", async () => {
    await call("POST", "/api/prefs", { gmailArchive: true });
    const [a, b, kept] = ["a@x", "b@x", "kept@x"].map((id) => g.deliver(ME, letter({ id })));
    await drain(on, T0);
    const ids = [await msgOf(ME, a!), await msgOf(ME, b!), await msgOf(ME, kept!)];
    await mark({ act: "keep", ids: [ids[2]], until: null });
    const spare = ["kept", "toread", "snoozed", "boxed"];
    await mark({ act: "done", ids, spare });
    await mark({ act: "expire", ids, spare });
    expect([g.labels(ME, a!), g.labels(ME, b!), g.labels(ME, kept!)].map((l) => l.includes("INBOX"))).toEqual([false, false, true]);
    expect(await env.DB.prepare("SELECT state FROM messages WHERE id IN (SELECT value FROM json_each(?1)) ORDER BY id = ?2, id").bind(JSON.stringify(ids), ids[2]).all().then((r) => r.results.map((x) => x.state))).toEqual(["expired", "expired", "live"]);
    expect(await env.DB.prepare("SELECT count(*) AS n FROM gmail_queue").first("n")).toBe(0);
  });

  it("after an act, Gmail is asked only if no other run is at it, and a run that stopped holds it for two minutes at most [GML-08]", async () => {
    await call("POST", "/api/prefs", { gmailArchive: true });
    const a = g.deliver(ME, letter({ id: "a@x" }));
    await drain(on, T0);
    // another run holds the lease: the act is answered and its change waits
    await env.DB.prepare("INSERT INTO leases (name, holder, until) VALUES ('gmail-changes', 'other', ?1)").bind(T0 + 2 * 60_000).run();
    const asked = g.asked.length;
    await mark({ act: "done", ids: [await msgOf(ME, a)] });
    expect(await mirror(on, T0 + 60_000)).toBe(0);
    expect([g.asked.length, g.labels(ME, a)]).toEqual([asked, ["INBOX", "UNREAD"]]);
    // once its time is up, the next run takes it, and gives it back when it ends
    expect(await mirror(on, T0 + 2 * 60_000)).toBe(1);
    expect(g.labels(ME, a)).toEqual(["UNREAD"]);
    expect(await env.DB.prepare("SELECT count(*) AS n FROM leases").first("n")).toBe(0);
  });

  it("a change queued while a run holds the lease is made by that run before it gives the lease back, not by the cron [GML-08]", async () => {
    await call("POST", "/api/prefs", { gmailArchive: true });
    const [a, b] = ["a@x", "b@x"].map((id) => g.deliver(ME, letter({ id })));
    await drain(on, T0);
    const [ma, mb] = [await msgOf(ME, a!), await msgOf(ME, b!)];
    const ask = g.ask;
    let second = false;
    // while the first act's run talks to Google, a second act is made: its own run finds the lease held
    on = {
      ...on,
      GOOGLE: async (url, init) => {
        const r = await ask(url, init);
        if (!second && url.endsWith("/batchModify")) {
          second = true;
          await mark({ act: "done", ids: [mb] }, T0 + 1);
        }
        return r;
      },
    };
    await mark({ act: "done", ids: [ma] }, T0 + 1);
    expect(second).toBe(true);
    expect([g.labels(ME, a!).includes("INBOX"), g.labels(ME, b!).includes("INBOX")]).toEqual([false, false]);
    expect(await env.DB.prepare("SELECT count(*) AS n FROM gmail_queue").first("n")).toBe(0);
    expect(await env.DB.prepare("SELECT count(*) AS n FROM leases").first("n")).toBe(0);
  });

  it("Google's 429 waits a minute, is not counted as a try, and stops the run from asking more [GML-08]", async () => {
    await call("POST", "/api/prefs", { gmailArchive: true });
    const gids = ["a@x", "b@x", "c@x"].map((id) => g.deliver(ME, letter({ id })));
    await drain(on, T0);
    g.fail(/batchModify/, "429");
    await mark({ act: "done", ids: await Promise.all(gids.map((x) => msgOf(ME, x))) }, T0 + 1);
    const modifies = () => g.asked.filter((x) => x.url.endsWith("/batchModify")).length;
    expect(modifies()).toBe(1);
    const rows = await env.DB.prepare("SELECT tries, next_at FROM gmail_queue ORDER BY next_at").all<{ tries: number; next_at: number }>();
    expect(rows.results.map((r) => r.tries)).toEqual([0, 0, 0]);
    expect(rows.results.map((r) => r.next_at)).toEqual([T0 + 1 + 60_000, T0 + 1 + 60_000, T0 + 1 + 60_000]);
    expect(await env.DB.prepare("SELECT count(*) AS n FROM leases").first("n")).toBe(0);
    // the next tick makes all three
    await tick(on, T0 + 5 * 60_000);
    expect(gids.map((x) => g.labels(ME, x).includes("INBOX"))).toEqual([false, false, false]);
    expect(await env.DB.prepare("SELECT count(*) AS n FROM gmail_queue").first("n")).toBe(0);
  });

  it("a large action follows in Gmail with a hundred label reads to a request and one batchModify, only for mail confirmed in its inbox; mail not in it, in Trash or Spam, in two accounts or gone is left alone [GML-15]", async () => {
    await connect(WORK);
    const inbox = Array.from({ length: 240 }, (_, i) => g.deliver(ME, letter({ id: `m${i}@x` })));
    const archived = g.deliver(ME, letter({ id: "archived@x" }), ["IMPORTANT"]);
    const trashed = g.deliver(ME, letter({ id: "trashed@x" }), ["TRASH"]);
    const spam = g.deliver(ME, letter({ id: "spam@x" }), ["SPAM"]);
    const gone = g.deliver(ME, letter({ id: "gone@x" }));
    const both = letter({ id: "both@x" });
    const [shared, sharedWork] = [g.deliver(ME, both), g.deliver(WORK, both)];
    const mine = [...inbox, archived, trashed, spam, gone];
    const id = (i: number) => i.toString(16).padStart(32, "0");
    await env.DB.batch([
      env.DB.prepare("INSERT INTO gmail_ids (account, gid, msg) SELECT json_extract(value, '$[0]'), json_extract(value, '$[1]'), json_extract(value, '$[2]') FROM json_each(?1)").bind(
        JSON.stringify([...mine.map((gid, i) => [ME, gid, id(i)]), [ME, shared, id(999)], [WORK, sharedWork, id(999)]]),
      ),
      env.DB.prepare("INSERT INTO gmail_queue (msg, what, want, first_at, next_at) SELECT DISTINCT msg, 'archive', 1, ?1, ?1 FROM gmail_ids").bind(T0),
    ]);
    g.box(ME).messages.delete(gone!);
    // what is about to change is written down before Google is asked
    let written = -1;
    const ask = g.ask;
    on = {
      ...on,
      GOOGLE: async (url, init) => {
        if (url.endsWith("/batchModify")) written = (await env.DB.prepare("SELECT count(*) AS n FROM gmail_did WHERE state = 'sending'").first<{ n: number }>())!.n;
        return ask(url, init);
      },
    };
    expect(await mirror(on, T0)).toBe(240);
    expect(g.batches()).toEqual([100, 100, 44]);
    expect(g.asked.filter((x) => x.url.endsWith("/batchModify"))).toHaveLength(1);
    expect(g.changed().sort()).toEqual(inbox.map((x) => `modify ${x}`).sort());
    expect(written).toBe(240);
    expect(inbox.some((x) => g.labels(ME, x).includes("INBOX"))).toBe(false);
    expect([g.labels(ME, archived), g.labels(ME, trashed), g.labels(ME, spam), g.labels(ME, shared!), g.labels(WORK, sharedWork!)]).toEqual([["IMPORTANT"], ["TRASH"], ["SPAM"], ["INBOX", "UNREAD"], ["INBOX", "UNREAD"]]);
    expect(await env.DB.prepare("SELECT (SELECT count(*) FROM gmail_queue) AS queued, (SELECT count(*) FROM gmail_did WHERE state = 'done') AS did").first()).toEqual({ queued: 0, did: 240 });
    // taking it all back reads nothing, and puts back in one call what was taken out
    await env.DB.prepare("INSERT INTO gmail_queue (msg, what, want, first_at, next_at) SELECT DISTINCT msg, 'archive', 0, ?1, ?1 FROM gmail_ids").bind(T0 + 1).run();
    expect(await mirror(on, T0 + 1)).toBe(240);
    expect(g.batches()).toHaveLength(3);
    expect(g.asked.filter((x) => x.url.endsWith("/batchModify"))).toHaveLength(2);
    expect(inbox.every((x) => g.labels(ME, x).includes("INBOX"))).toBe(true);
    expect(g.labels(ME, archived)).toEqual(["IMPORTANT"]);
    expect(await env.DB.prepare("SELECT (SELECT count(*) FROM gmail_queue) + (SELECT count(*) FROM gmail_did) AS n").first("n")).toBe(0);
  });

  it("a batch's calls fail alone: a 500 is a try, a 429 waits a minute uncounted, a whole batch refused waits, and a batchModify refused for one vanished id goes a message at a time [GML-15]", async () => {
    await call("POST", "/api/prefs", { gmailArchive: true });
    const gids = ["a@x", "b@x", "c@x", "d@x"].map((id) => g.deliver(ME, letter({ id })));
    await drain(on, T0);
    const ids = await Promise.all(gids.map((x) => msgOf(ME, x)));
    const queue = async () => Object.fromEntries((await env.DB.prepare("SELECT msg, tries, next_at FROM gmail_queue").all<{ msg: string; tries: number; next_at: number }>()).results.map((r) => [gids[ids.indexOf(r.msg)], [r.tries, r.next_at]]));
    // the whole batch answered 429: nothing changes, nothing is counted
    g.fail(/batch\/gmail/, "429");
    await mark({ act: "done", ids }, T0 + 1);
    expect(await queue()).toEqual(Object.fromEntries(gids.map((x) => [x, [0, T0 + 1 + 60_000]])));
    expect(g.changes()).toEqual([]);
    // then b's read fails with a 500, which is a try, and c's with a 429, which waits a minute; a and d change
    const read = (gid: string) => new RegExp(`${gid}\\?format=minimal&fields=id,labelIds`);
    g.fail(read(gids[1]!), "500");
    g.fail(read(gids[2]!), "429");
    const t1 = T0 + 1 + 60_000;
    await mirror(on, t1);
    expect(g.changed()).toEqual([`modify ${gids[0]}`, `modify ${gids[3]}`]);
    expect(await queue()).toEqual({ [gids[1]!]: [1, t1 + 15 * 60_000], [gids[2]!]: [0, t1 + 60_000] });
    // c leaves Gmail between its read and the change: the batchModify refused, each is asked alone
    const ask = g.ask;
    on = {
      ...on,
      GOOGLE: async (url, init) => {
        if (url.endsWith("/batchModify")) g.box(ME).messages.delete(gids[2]!);
        return ask(url, init);
      },
    };
    await mirror(on, t1 + 15 * 60_000);
    expect(g.labels(ME, gids[1]!)).toEqual(["UNREAD"]);
    expect(await queue()).toEqual({});
    expect((await env.DB.prepare("SELECT msg FROM gmail_did WHERE state = 'done' ORDER BY msg").all<{ msg: string }>()).results.map((r) => gids[ids.indexOf(r.msg)]).sort()).toEqual([gids[0], gids[1], gids[3]].sort());
  });

  it("Move to Gmail's Trash what I expire starts off and needs Archive in Gmail; then expiring moves to Gmail's Trash what is in neither Trash nor Spam nor two accounts, and Undo and Restore take it out, to the inbox only if it was there [GML-16]", async () => {
    expect((await readPrefs(env.DB)).gmailTrash).toBe(false);
    expect((await call("POST", "/api/prefs", { gmailTrash: "yes" })).status).toBe(400);
    await connect(WORK);
    const early = g.deliver(ME, letter({ id: "early@x" }));
    const alone = g.deliver(ME, letter({ id: "alone@x" }));
    const c = g.deliver(ME, letter({ id: "c@x" }));
    const d = g.deliver(ME, letter({ id: "d@x" }), ["IMPORTANT"]);
    const e = g.deliver(ME, letter({ id: "e@x" }), ["SPAM"]);
    const both = letter({ id: "both@x" });
    const [shared, sharedWork] = [g.deliver(ME, both), g.deliver(WORK, both)];
    await drain(on, T0);
    const [mEarly, mAlone, mC, mD, mE, mShared] = await Promise.all([early, alone, c, d, e, shared].map((x) => msgOf(ME, x)));
    // either switch alone: expiring changes nothing in Gmail
    await call("POST", "/api/prefs", { gmailArchive: true });
    await mark({ act: "expire", ids: [mEarly] });
    await call("POST", "/api/prefs", { gmailArchive: false, gmailTrash: true });
    await mark({ act: "expire", ids: [mAlone] });
    expect(await env.DB.prepare("SELECT count(*) AS n FROM gmail_queue").first("n")).toBe(0);
    expect(g.changes()).toEqual([]);
    // both on
    expect((await call("POST", "/api/prefs", { gmailArchive: true })).gmailTrash).toBe(true);
    const op = await mark({ act: "expire", ids: [mC, mD, mE, mShared] });
    expect(g.changed().sort()).toEqual([`trash ${c}`, `trash ${d}`].sort());
    expect([g.labels(ME, c), g.labels(ME, d), g.labels(ME, e), g.labels(ME, shared!), g.labels(WORK, sharedWork!)]).toEqual([["UNREAD", "TRASH"], ["IMPORTANT", "TRASH"], ["SPAM"], ["INBOX", "UNREAD"], ["INBOX", "UNREAD"]]);
    // Undo takes both out of the Trash, and only what was in the inbox back to it
    await mark({ act: "undo", of: op });
    expect([g.labels(ME, c), g.labels(ME, d)]).toEqual([["UNREAD", "INBOX"], ["IMPORTANT"]]);
    // and so does Restore
    await mark({ act: "expire", ids: [mC] });
    expect(g.labels(ME, c)).toEqual(["UNREAD", "TRASH"]);
    await mark({ act: "restore", ids: [mC] });
    expect(g.labels(ME, c)).toEqual(["UNREAD", "INBOX"]);
    // what expired before both were on is not touched when it comes back
    await mark({ act: "restore", ids: [mEarly, mAlone] });
    expect([g.labels(ME, early), g.labels(ME, alone)]).toEqual([["INBOX", "UNREAD"], ["INBOX", "UNREAD"]]);
    expect(g.changed().filter((x) => !x.endsWith(c) && !x.endsWith(d))).toEqual([]);
    expect(await env.DB.prepare("SELECT (SELECT count(*) FROM gmail_queue) + (SELECT count(*) FROM gmail_did) AS n").first("n")).toBe(0);
    // nothing is ever deleted outright
    expect(g.asked.some((x) => x.method === "DELETE" || /\/delete$|batchDelete/.test(x.url))).toBe(false);
  });

  it("with both on, mail marked done and expired before Gmail is asked is archived and trashed in one round, and coming out of the Trash it stays out of the inbox [GML-16]", async () => {
    await call("POST", "/api/prefs", { gmailArchive: true, gmailTrash: true });
    const a = g.deliver(ME, letter({ id: "a@x" }));
    await drain(on, T0);
    const ma = await msgOf(ME, a);
    await env.DB.prepare("INSERT INTO leases (name, holder, until) VALUES ('gmail-changes', 'other', ?1)").bind(T0 + 60_000).run();
    await mark({ act: "done", ids: [ma] });
    const op = await mark({ act: "expire", ids: [ma] });
    expect(g.changes()).toEqual([]);
    await mirror(on, T0 + 60_000);
    expect(g.changed()).toEqual([`modify ${a}`, `trash ${a}`]);
    expect(g.labels(ME, a)).toEqual(["UNREAD", "TRASH"]);
    await mark({ act: "undo", of: op }, T0 + 60_000);
    expect(g.changed().slice(2)).toEqual([`untrash ${a}`]);
    expect(g.labels(ME, a)).toEqual(["UNREAD"]);
  });

  it("the migration that adds the Trash keeps every change waiting and every record of what was done, with their indexes [GML-16]", async () => {
    const m = (env as unknown as { TEST_MIGRATIONS: { name: string; queries: string[] }[] }).TEST_MIGRATIONS.find((x) => x.name.startsWith("0015_"))!;
    await env.DB.batch([
      env.DB.prepare("INSERT INTO gmail_queue (msg, what, want, ver, tries, first_at, next_at) VALUES ('m1', 'archive', 1, 3, 2, 10, 20), ('m2', 'spam', 0, 1, 0, 30, 40)"),
      env.DB.prepare("INSERT INTO gmail_did (msg, what, account, gid, state, inbox, at) VALUES ('m1', 'archive', ?1, 'g1', 'sending', 1, 50)").bind(ME),
    ]);
    const before = await env.DB.prepare("SELECT (SELECT json_group_array(json_array(msg, what, want, ver, tries, first_at, next_at)) FROM gmail_queue) AS q, (SELECT json_group_array(json_array(msg, what, account, gid, state, inbox, at)) FROM gmail_did) AS d").first();
    await env.DB.batch(m.queries.map((q) => env.DB.prepare(q)));
    expect(await env.DB.prepare("SELECT (SELECT json_group_array(json_array(msg, what, want, ver, tries, first_at, next_at)) FROM gmail_queue) AS q, (SELECT json_group_array(json_array(msg, what, account, gid, state, inbox, at)) FROM gmail_did) AS d").first()).toEqual(before);
    const indexes = await env.DB.prepare("SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'gmail_queue' AND sql IS NOT NULL ORDER BY name").all<{ name: string }>();
    expect(indexes.results.map((r) => r.name)).toEqual(["gmail_queue_due", "gmail_queue_failed"]);
    await env.DB.prepare("INSERT INTO gmail_queue (msg, what, want, first_at, next_at) VALUES ('m3', 'trash', 1, 1, 1)").run();
    await expect(env.DB.prepare("INSERT INTO gmail_queue (msg, what, want, first_at, next_at) VALUES ('m4', 'delete', 1, 1, 1)").run()).rejects.toThrow();
  });

  it("JUNK-04: a report marks the message spam in Gmail, and Not junk undoes only what the report did", async () => {
    const a = g.deliver(ME, letter({ id: "a@x" }));
    const archived = g.deliver(ME, letter({ id: "archived@x" }), []);
    const spam = g.deliver(ME, letter({ id: "spam@x" }), ["SPAM"]);
    await drain(on, T0);
    const ids = [await msgOf(ME, a), await msgOf(ME, archived), await msgOf(ME, spam)];
    await env.DB.batch([queueJunk(env.DB, "SELECT value FROM json_each(?1)", JSON.stringify(ids), true, T0)]);
    await mirror(on, T0);
    expect([g.labels(ME, a), g.labels(ME, archived), g.labels(ME, spam)]).toEqual([["UNREAD", "SPAM"], ["SPAM"], ["SPAM"]]);
    await env.DB.batch([queueJunk(env.DB, "SELECT value FROM json_each(?1)", JSON.stringify(ids), false, T0 + 1)]);
    await mirror(on, T0 + 1);
    // the one already in Spam is Gmail's own verdict, and stays
    expect([g.labels(ME, a), g.labels(ME, archived), g.labels(ME, spam)]).toEqual([["UNREAD", "INBOX"], [], ["SPAM"]]);
    // taking back what was never reported asks nothing
    const asked = g.asked.length;
    await env.DB.batch([queueJunk(env.DB, "SELECT value FROM json_each(?1)", JSON.stringify(ids), false, T0 + 2)]);
    expect(await mirror(on, T0 + 2)).toBe(0);
    expect(g.asked.length).toBe(asked);
  });
});
