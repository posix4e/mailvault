// Gmail: connecting, fetching, gaps and failures, with test/support/google.ts standing in for Google.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { api } from "../../src/api";
import { health } from "../../src/gmail/accounts";
import { drain, nextTry, WHOLE } from "../../src/gmail/drain";
import { tick } from "../../src/jobs/tick";
import { act } from "../../src/ops/act";
import { DAY, ingest, toBase64 } from "../../src/store/ingest";
import { setUpVault, owner, type Answer, type Set } from "../support/client";
import { CLIENT, Google, REDIRECT, SECRET, VERIFIER } from "../support/google";
import { arrive, empty, letter, stores, T0 } from "../support/vault";

const ME = "owner@gmail.example";
const WORK = "work@gmail.example";
let v: Set;
let g: Google;
let on: typeof stores & { GMAIL_SECRET: string; GOOGLE: Google["ask"] };

export async function call(method: string, path: string, body?: unknown, now = T0, after?: (w: () => Promise<unknown>) => void): Promise<Answer> {
  const request = new Request(`https://vault.example${path}`, {
    method,
    headers: { "x-mailvault-credential": `Vault ${toBase64(v.phone.secret)}` },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
  const r = await api(request, new URL(request.url), on, owner, now, after);
  return { status: r.status, ...((await r.json()) as object) } as Answer;
}
const connectBody = (account = ME, o: { verifier?: string } = {}) => ({ client: CLIENT, secret: SECRET, code: g.code(account, o), verifier: VERIFIER, redirect: REDIRECT });
const rows = async () =>
  (await env.DB.prepare("SELECT id, folder, junk, addresses, size, state FROM messages ORDER BY arrived_at, id").all<{ id: string; folder: string; junk: string | null; addresses: string; size: number; state: string }>()).results;
const count = async (sql: string, ...bind: unknown[]) => (await env.DB.prepare(sql).bind(...bind).first<{ n: number }>())!.n;
const todo = () => count("SELECT count(*) AS n FROM gmail_todo");

beforeEach(async () => {
  await empty();
  await env.DB.batch(["gmail_accounts", "gmail_todo", "gmail_doubts", "gmail_queue", "gmail_did", "gmail_starts"].map((t) => env.DB.prepare(`DELETE FROM ${t}`)));
  v = await setUpVault();
  g = new Google();
  on = { ...stores, DB: env.DB, MAIL: env.MAIL, GMAIL_SECRET: "a gmail secret for the tests and nothing else", GOOGLE: g.ask };
});

describe("connecting", () => {
  it("GML-01: the code from `mvault` connects an account, Google says whose it is, and new mail is in the vault after one run", async () => {
    const before = g.deliver(ME, letter({ id: "before@x" }));
    expect(await call("POST", "/api/gmail/connect", connectBody())).toEqual({ status: 200, ok: true, address: ME });
    expect(await env.DB.prepare("SELECT name, kind FROM owned").all().then((r) => r.results)).toEqual([{ name: ME, kind: "gmail" }]);
    const gid = g.deliver(ME, letter({ id: "new@x", subject: "Hello" }));
    expect(await drain(on, T0 + 60_000)).toBe(1);
    const [m] = await rows();
    expect(m).toMatchObject({ folder: "in", junk: null, addresses: JSON.stringify([ME]), state: "live" });
    expect(await env.DB.prepare("SELECT account, gid, msg FROM gmail_ids").all().then((r) => r.results)).toEqual([{ account: ME, gid, msg: m!.id }]);
    // what Gmail had before connecting comes with the import, not from here (GML-04 withdrawn)
    expect(await count("SELECT count(*) AS n FROM gmail_ids WHERE gid = ?1", before)).toBe(0);
    // a second account, at the same time
    expect((await call("POST", "/api/gmail/connect", connectBody(WORK))).address).toBe(WORK);
    g.deliver(WORK, letter({ id: "work@x" }));
    g.deliver(ME, letter({ id: "new2@x" }));
    expect(await drain(on, T0 + 120_000)).toBe(2);
    expect((await call("GET", "/api/gmail")).accounts.map((a: { address: string; state: string; okAt: number }) => [a.address, a.state, a.okAt])).toEqual([
      [ME, "on", T0 + 120_000], [WORK, "on", T0 + 120_000],
    ]);
  });

  it("refuses what is not a grant, and says whether Google refused or did not answer", async () => {
    for (const bad of [{}, { ...connectBody(), client: "someone" }, { ...connectBody(), redirect: "https://elsewhere.example/" }, { ...connectBody(), verifier: "short" }, { ...connectBody(), code: "" }]) {
      expect((await call("POST", "/api/gmail/connect", bad)).status).toBe(400);
    }
    expect(await call("POST", "/api/gmail/connect", { ...connectBody(), code: "4/not-a-code" })).toEqual({ status: 422, ok: false, error: "refused" });
    expect(await call("POST", "/api/gmail/connect", connectBody(ME, { verifier: "w".repeat(43) }))).toMatchObject({ status: 422, error: "refused" });
    expect(await call("POST", "/api/gmail/connect", { ...connectBody(), secret: "wrong" })).toMatchObject({ status: 422, error: "refused" });
    g.fail(/oauth2.*token/, "500");
    expect(await call("POST", "/api/gmail/connect", connectBody())).toMatchObject({ status: 503, error: "later" });
    // Google took the code and its answer was lost: the code is spent, and `mvault` signs in again
    g.fail(/oauth2.*token/, "lose");
    expect(await call("POST", "/api/gmail/connect", connectBody())).toMatchObject({ status: 503, error: "later" });
    // a grant without the scope that is needed
    const narrow = { client: CLIENT, secret: SECRET, code: g.code(ME, { scope: "https://www.googleapis.com/auth/gmail.readonly" }), verifier: VERIFIER, redirect: REDIRECT };
    expect(await call("POST", "/api/gmail/connect", narrow)).toMatchObject({ status: 422, error: "scope" });
    on = { ...on, GMAIL_SECRET: "short" };
    expect(await call("POST", "/api/gmail/connect", connectBody())).toMatchObject({ status: 409, error: "not-configured" });
    expect(await count("SELECT count(*) AS n FROM gmail_accounts")).toBe(0);
    on = { ...on, GMAIL_SECRET: "a gmail secret for the tests and nothing else" };
    expect((await call("POST", "/api/gmail/connect", connectBody())).ok).toBe(true);
  });

  it("SEAL-08: the credential is never given back, logged or kept in the clear, and does not open for another account", async () => {
    const logged: string[] = [];
    const spy = vi.spyOn(console, "log").mockImplementation((s: string) => void logged.push(String(s)));
    try {
      const body = connectBody();
      const answers = [JSON.stringify(await call("POST", "/api/gmail/connect", body))];
      const refresh = [...g.grants.keys()][0]!;
      g.deliver(ME, letter({ id: "a@x" }));
      g.fail(/format=raw/, "500");
      await drain(on, T0);
      for (const [m, p] of [["GET", "/api/gmail"], ["GET", "/api/gmail/failures"], ["GET", "/api/gmail/doubts"]] as const) answers.push(JSON.stringify(await call(m, p)));
      answers.push(JSON.stringify(await call("POST", "/api/gmail/reconnect", { address: ME, redirect: REDIRECT })));
      g.refuse(ME);
      await drain(on, T0 + DAY);
      answers.push(JSON.stringify(await call("GET", "/api/gmail")));
      let stored = "";
      for (const t of ["gmail_accounts", "gmail_starts", "owned", "jobs", "gmail_todo"]) stored += JSON.stringify((await env.DB.prepare(`SELECT * FROM ${t}`).all()).results.map((r) => Object.values(r).map((x) => (Array.isArray(x) ? new TextDecoder("latin1").decode(new Uint8Array(x)) : x))));
      for (const secret of [refresh, SECRET, "refresh-", "GOCSPX"]) {
        for (const [what, text] of [["answers", answers.join()], ["logs", logged.join()], ["stored", stored]] as const) expect([what, text.includes(secret)]).toEqual([what, false]);
      }
      expect(logged.join()).not.toMatch(/gmail\.example|backend error/);
      expect(answers.join()).toContain(ME);
    } finally {
      spy.mockRestore();
    }
    // moved to another account's row, it opens nothing
    await call("POST", "/api/gmail/connect", connectBody(WORK));
    await env.DB.prepare("UPDATE gmail_accounts SET sealed = (SELECT sealed FROM gmail_accounts WHERE address = ?1), state = 'on' WHERE address = ?2").bind(WORK, ME).run();
    g.deliver(ME, letter({ id: "b@x" }));
    await drain(on, T0 + 2 * DAY);
    expect(await count("SELECT count(*) AS n FROM gmail_ids WHERE account = ?1", ME)).toBe(0);
    expect((await health(env.DB, T0)).map((h) => [h.address, h.state, h.error])).toEqual([[ME, "reconnect", "credential"], [WORK, "on", null]]);
    // without the secret at all nothing is fetched, and nobody is asked to reconnect for it
    on = { ...on, GMAIL_SECRET: "" };
    await drain(on, T0 + 3 * DAY);
    expect((await health(env.DB, T0))[1]).toMatchObject({ state: "on", error: "not-configured" });
  });

  it("GML-09: when Google refuses the grant the account says so; reconnected from the phone, nothing that came meanwhile is lost", async () => {
    await call("POST", "/api/gmail/connect", connectBody());
    // Google's own trouble is not a refusal
    for (const how of ["500", "429", "drop"] as const) {
      g.fail(/oauth2.*token/, how);
      await drain(on, T0);
      expect((await health(env.DB, T0))[0]).toMatchObject({ state: "on" });
    }
    g.refuse(ME);
    g.deliver(ME, letter({ id: "meanwhile@x" }));
    await drain(on, T0 + 60_000);
    expect((await health(env.DB, T0))[0]).toMatchObject({ state: "reconnect", error: "invalid_grant" });
    // and no more is asked of Google until then
    const asked = g.asked.length;
    await tick(on, T0 + 120_000);
    expect(g.asked.length).toBe(asked);

    for (const bad of [{}, { address: ME }, { address: ME, redirect: "https://vault.example/back" }]) expect((await call("POST", "/api/gmail/reconnect", bad)).status).toBe(400);
    expect((await call("POST", "/api/gmail/reconnect", { address: "nobody@gmail.example", redirect: REDIRECT })).status).toBe(404);
    const start = await call("POST", "/api/gmail/reconnect", { address: ME, redirect: REDIRECT });
    const url = new URL(start.url);
    expect([url.origin + url.pathname, url.searchParams.get("client_id"), url.searchParams.get("redirect_uri"), url.searchParams.get("code_challenge_method"), url.searchParams.get("login_hint"), url.searchParams.get("state")]).toEqual([
      "https://accounts.google.com/o/oauth2/v2/auth", CLIENT, REDIRECT, "S256", ME, start.state,
    ]);
    expect(url.searchParams.get("scope")).toBe("https://www.googleapis.com/auth/gmail.modify");
    // Google checks the verifier against the challenge; the stand-in is told what the verifier was
    const verifier = await challenged(url.searchParams.get("code_challenge")!);
    // someone signs in to another account: refused, and that grant is ended
    const other = await call("POST", "/api/gmail/reconnect", { address: ME, redirect: REDIRECT });
    const wrong = g.code(WORK, { verifier: await challenged(new URL(other.url).searchParams.get("code_challenge")!) });
    expect(await call("POST", "/api/gmail/reconnected", { state: other.state, code: wrong })).toMatchObject({ status: 409, error: "wrong-account" });
    expect([...g.grants.values()].filter((x) => x.account === WORK).every((x) => x.revoked)).toBe(true);

    const code = g.code(ME, { verifier });
    expect(await call("POST", "/api/gmail/reconnected", { state: start.state, code }, T0 + 2 * 60_000)).toEqual({ status: 200, ok: true, address: ME });
    // a state is used once
    expect((await call("POST", "/api/gmail/reconnected", { state: start.state, code })).status).toBe(404);
    expect((await health(env.DB, T0))[0]).toMatchObject({ state: "on", error: null });
    expect(await drain(on, T0 + 180_000)).toBe(1);
    // too late, a start is forgotten
    const old = await call("POST", "/api/gmail/reconnect", { address: ME, redirect: REDIRECT });
    expect((await call("POST", "/api/gmail/reconnected", { state: old.state, code: g.code(ME) }, T0 + 20 * 60_000)).status).toBe(404);
  });

  it("GML-10: disconnecting ends the grant at Google and keeps the mail", async () => {
    await call("POST", "/api/gmail/connect", connectBody());
    g.deliver(ME, letter({ id: "kept@x" }));
    await drain(on, T0);
    expect((await call("POST", "/api/gmail/disconnect", {})).status).toBe(400);
    expect((await call("POST", "/api/gmail/disconnect", { address: WORK })).status).toBe(404);
    expect(await call("POST", "/api/gmail/disconnect", { address: ME })).toEqual({ status: 200, ok: true, revoked: true });
    expect([...g.grants.values()].every((x) => x.revoked)).toBe(true);
    expect((await rows()).map((r) => r.state)).toEqual(["live"]);
    expect([await count("SELECT count(*) AS n FROM gmail_accounts"), await count("SELECT count(*) AS n FROM owned")]).toEqual([0, 0]);
    g.deliver(ME, letter({ id: "after@x" }));
    expect(await drain(on, T0 + 60_000)).toBe(0);
    // Google out of reach: disconnected all the same, and told that the grant may still stand
    await call("POST", "/api/gmail/connect", connectBody());
    g.fail(/revoke/, "drop");
    expect(await call("POST", "/api/gmail/disconnect", { address: ME })).toEqual({ status: 200, ok: true, revoked: false });
  });
});

/** Gives the stand-in a verifier for the challenge the vault made, as Google would check it. The vault keeps its
    verifier sealed, so the test finds it by trying: it is the one whose SHA-256 is the challenge. */
async function challenged(challenge: string): Promise<string> {
  const { openFor } = await import("../../src/gmail/accounts");
  const { results } = await env.DB.prepare("SELECT address, sealed FROM gmail_starts").all<{ address: string; sealed: number[] }>();
  for (const row of results) {
    const verifier = await openFor<string>(on, "verifier", row.address, new Uint8Array(row.sealed));
    const hash = toBase64(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier)))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=/g, "");
    if (hash === challenge) return verifier;
  }
  throw new Error("no verifier has that challenge");
}

describe("fetching", () => {
  beforeEach(async () => void (await call("POST", "/api/gmail/connect", connectBody())));

  it("files mail only in Sent as sent and mail in Spam as junk, and copies no drafts and no new mail already in Trash [GML-06]", async () => {
    await env.DB.prepare("INSERT INTO notified (holder, token, gateway, at) VALUES (?1, ?2, 'production', ?3)").bind(v.phone.id, "ab".repeat(32), T0).run();
    g.deliver(ME, letter({ id: "sent@x" }), ["SENT"]);
    g.deliver(ME, letter({ id: "self@x" }), ["SENT", "INBOX"]);
    g.deliver(ME, letter({ id: "spam@x" }), ["SPAM", "UNREAD"]);
    g.deliver(ME, letter({ id: "draft@x" }), ["DRAFT"]);
    g.deliver(ME, letter({ id: "trash@x" }), ["TRASH"]);
    const archived = g.deliver(ME, letter({ id: "archived@x" }), []);
    // a draft that history did not say was one
    g.box(ME).messages.get(archived)!.labels = ["DRAFT"];
    expect(await drain(on, T0)).toBe(3);
    expect((await rows()).map((r) => [r.folder, r.junk]).sort()).toEqual([["in", null], ["in", "gmail"], ["sent", null]]);
    expect(await todo()).toBe(0);
    // what history said was a draft was never asked for
    expect(g.asked.filter((a) => a.url.includes("/messages/")).length).toBe(2 * 3 + 2);
    // Gmail's Spam is in Junk and not the Inbox, and tells no device; only what is in the Inbox does
    const t = await env.DB.prepare("SELECT inbox, junk, sent FROM tallies").first();
    expect(t).toEqual({ inbox: 1, junk: 1, sent: 1 });
    expect(await count("SELECT count(*) AS n FROM notices")).toBe(1);
  });

  it("GML-06: junk arrives in Junk through ingest, and a repeat by another way leaves it there", async () => {
    const raw = letter({ id: "j@x" });
    const { id } = await ingest(on, { raw, address: ME, fetched: true, folder: "in", at: T0, junk: "gmail" });
    expect(await rows()).toMatchObject([{ id, junk: "gmail", folder: "in" }]);
    expect(await env.DB.prepare("SELECT inbox, junk FROM tallies").first()).toEqual({ inbox: 0, junk: 1 });
    await ingest(on, { raw, address: "owner@mine.example", folder: "in", at: T0 });
    expect(await rows()).toMatchObject([{ id, junk: "gmail" }]);
  });

  it("the same message by Gmail, by the import and directly is stored once, and one Gmail knows is not fetched again", async () => {
    const raw = letter({ id: "thrice@x" });
    await arrive({ id: "thrice@x" }, "owner@mine.example");
    g.deliver(ME, raw);
    expect(await drain(on, T0)).toBe(1);
    expect((await rows()).map((r) => JSON.parse(r.addresses))).toEqual([["owner@mine.example", ME]]);
    // the import, as it takes what v1 holds, adds nothing more
    expect((await ingest(on, { raw, address: ME, fetched: true, folder: "in", at: T0 })).kept).toBe("again");
    // Gmail says so again, in its history and in a gap listing
    const gid = g.box(ME).records.at(-1)!.gid;
    g.box(ME).records.push({ id: ++g.box(ME).history, gid, labels: ["INBOX"] });
    const asked = g.asked.length;
    await drain(on, T0 + 1);
    expect(g.asked.slice(asked).filter((a) => a.url.includes(`/messages/${gid}`))).toEqual([]);
    expect(await rows()).toHaveLength(1);
  });

  it("an answer lost, refused, repeated or late is asked again and takes each message once", async () => {
    for (let i = 0; i < 6; i++) g.deliver(ME, letter({ id: `m${i}@x` }));
    // history read and its answer lost: the cursor stays, and the same ids come again
    g.fail(/\/history/, "lose");
    expect(await drain(on, T0)).toBe(0);
    g.fail(/format=minimal/, "500");
    g.fail(/format=raw/, "lose");
    g.fail(/format=raw/, "403-rate");
    g.fail(/format=raw/, "late");
    expect(await drain(on, T0 + 1)).toBe(3);
    expect(await count("SELECT count(*) AS n FROM gmail_todo WHERE tries = 1")).toBe(3);
    // two runs at once: each message is taken by one of them
    const later = T0 + DAY;
    const [a, b] = await Promise.all([drain(on, later), drain(on, later)]);
    expect(a + b).toBe(3);
    expect(await rows()).toHaveLength(6);
    expect(await todo()).toBe(0);
    expect(await count("SELECT count(*) AS n FROM gmail_ids")).toBe(6);
  });

  it("one that cannot be taken is tried again with growing waits for about five days, then listed, and holds up nothing [GML-02]", async () => {
    const bad = g.deliver(ME, letter({ id: "bad@x" }));
    g.fail(new RegExp(`${bad}\\?format=raw`), "500", 1000);
    g.deliver(ME, letter({ id: "good@x" }));
    expect(await drain(on, T0)).toBe(1);
    const cursor = async () => (await env.DB.prepare("SELECT cursor FROM gmail_accounts").first<{ cursor: string }>())!.cursor;
    expect(await cursor()).toBe(String(g.box(ME).history));
    // tries come at longer and longer waits: a run a moment before one is due does not try it, and other mail is
    // taken meanwhile
    const tries = () => g.asked.filter((a) => a.url.includes(`${bad}?format=raw`)).length;
    const due = async () => (await env.DB.prepare("SELECT next_at FROM gmail_todo WHERE gid = ?1").bind(bad).first<{ next_at: number }>())!.next_at;
    const times = [T0];
    for (let next = await due(); next < T0 + 30 * DAY; next = await due()) {
      const before = tries();
      if (times.length === 3) g.deliver(ME, letter({ id: "meanwhile@x" }));
      await drain(on, next - 1);
      expect(tries()).toBe(before);
      await drain(on, next);
      expect(tries()).toBe(before + 1);
      times.push(next);
    }
    const waits = times.slice(1).map((t, i) => t - times[i]!);
    expect(waits.slice(0, 5).map((w) => Math.round(w / 60_000))).toEqual([15, 30, 60, 120, 240]);
    expect(Math.max(...waits)).toBeLessThanOrEqual(6 * 3_600_000 + 5 * 60_000);
    expect(times.at(-1)! - T0).toBeGreaterThanOrEqual(5 * DAY);
    expect(times.at(-1)! - T0).toBeLessThan(5 * DAY + 6 * 3_600_000);
    expect(await rows()).toHaveLength(2);
    const listed = (await call("GET", "/api/gmail/failures", undefined, T0 + 6 * DAY)).failures;
    expect(listed).toEqual([{ account: ME, gid: bad, tries: times.length, code: "http_500", firstAt: T0, nextAt: null, listed: true }]);
    expect((await health(env.DB, T0 + 6 * DAY))[0]).toMatchObject({ failing: 0, listed: 1 });
    // the owner tries again, and Google answers now
    g.faults = [];
    expect((await call("POST", "/api/gmail/retry", { colour: "red" })).status).toBe(400);
    expect(await call("POST", "/api/gmail/retry", {}, T0 + 6 * DAY)).toEqual({ status: 200, ok: true, due: 1 });
    expect(await drain(on, T0 + 6 * DAY)).toBe(1);
    expect((await call("GET", "/api/gmail/failures")).failures).toEqual([]);
    expect(nextTry(1, T0, T0)).toBe(T0 + 15 * 60_000);
  });

  it("a gap of days that Gmail's history no longer covers is found and filled [GML-03]", async () => {
    g.pageSize = 7;
    g.deliver(ME, letter({ id: "first@x" }), ["INBOX"], T0);
    expect(await drain(on, T0)).toBe(1);
    // ten days without a run, and Gmail has forgotten that history
    const away: string[] = [];
    for (let i = 0; i < 40; i++) away.push(g.deliver(ME, letter({ id: `away${i}@x` }), i % 9 === 0 ? ["SPAM"] : ["INBOX"], T0 + DAY + i * 3_600_000));
    g.forget(ME);
    // and mail older than the gap, which it must not reach for
    g.box(ME).messages.set("old", { raw: letter({ id: "old@x" }), labels: ["INBOX"], at: T0 - 30 * DAY, size: 100 });
    let runs = 0;
    while (runs < 20 && (await count("SELECT count(*) AS n FROM gmail_ids")) < 41) await drain(on, T0 + 10 * DAY + runs++ * 300_000);
    expect(await count("SELECT count(*) AS n FROM gmail_ids")).toBe(41);
    expect(await count("SELECT count(*) AS n FROM gmail_accounts WHERE gap_from IS NULL")).toBe(1);
    expect(g.asked.some((a) => a.url.includes("/messages/old"))).toBe(false);
    expect(await count("SELECT count(*) AS n FROM messages WHERE junk = 'gmail'")).toBe(5);
    // and what comes next comes by the history again
    g.deliver(ME, letter({ id: "next@x" }));
    await drain(on, T0 + 11 * DAY);
    expect(await count("SELECT count(*) AS n FROM gmail_ids")).toBe(42);
  });

  it("a run is bounded, and what is left goes on at the next", async () => {
    for (let i = 0; i < 130; i++) g.deliver(ME, letter({ id: `bulk${i}@x` }));
    expect(await drain(on, T0)).toBe(100);
    expect(await todo()).toBe(30);
    expect(await drain(on, T0 + 300_000)).toBe(30);
  });

  it("LST-16: a message too large to hold is kept as its headers, with its size", async () => {
    g.deliver(ME, letter({ id: "huge@x", subject: "Huge" }), ["INBOX"], T0, WHOLE + 1);
    expect(await drain(on, T0)).toBe(1);
    expect(await rows()).toMatchObject([{ size: WHOLE + 1 }]);
    expect(g.asked.some((a) => a.url.includes("format=raw"))).toBe(false);
    expect(g.asked.some((a) => a.url.includes("format=metadata"))).toBe(true);
  });
});

describe("mail that left the vault", () => {
  beforeEach(async () => void (await call("POST", "/api/gmail/connect", connectBody())));

  const leave = async (id: string) => {
    await act(env.DB, { id: "p", assistant: false }, `operation-leave-${id.slice(0, 8)}`, { act: "expire", ids: [id] }, T0);
  };

  it("does not come back by Gmail; what may be the same is listed for the owner, who can take it in, and a direct copy is kept [LIFE-08]", async () => {
    // the same message: known by its id, not stored again
    const same = (await arrive({ id: "same@x" })).id;
    await leave(same);
    g.deliver(ME, letter({ id: "same@x" }));
    // the same Message-ID with other words: it cannot be told whether it is the same
    const left = (await arrive({ id: "doubt@x", text: "As first sent." })).id;
    await leave(left);
    const doubt = g.deliver(ME, letter({ id: "doubt@x", text: "As Gmail has it." }));
    // deleted in v1: the import wrote down its Message-ID's mark, and no message
    const { marker } = await import("../../src/seal/marks");
    const { derive } = await import("../../src/derive");
    const v1 = await (await marker(stores.MARK_SECRET)).claim((await derive(letter({ id: "deleted@x" }))).claims);
    await env.DB.prepare("INSERT INTO claims (mark, msg) VALUES (?1, ?2)").bind(v1, "f".repeat(32)).run();
    const deleted = g.deliver(ME, letter({ id: "deleted@x" }));
    // and one that never left, with the same Message-ID as a live message: both kept (RTE-04)
    await arrive({ id: "live@x", text: "One." });
    g.deliver(ME, letter({ id: "live@x", text: "Two." }));
    // the same message is known and stays where it went; the other Message-ID's second message is stored
    expect(await drain(on, T0)).toBe(2);
    expect(await count("SELECT count(*) AS n FROM messages WHERE state = 'live'")).toBe(2);
    expect(await count("SELECT count(*) AS n FROM messages WHERE id = ?1 AND state = 'expired'", same)).toBe(1);
    const listed = (await call("GET", "/api/gmail/doubts")).doubts;
    expect(listed.map((d: { gid: string }) => d.gid).sort()).toEqual([doubt, deleted].sort());
    expect(listed[0]).toEqual({ account: ME, gid: expect.any(String), at: T0 });
    // asked again by Gmail, still only listed
    await drain(on, T0 + 1);
    expect(await count("SELECT count(*) AS n FROM gmail_doubts")).toBe(2);
    // a copy that comes directly is kept as new
    expect((await arrive({ id: "doubt@x", text: "As Gmail has it." })).kept).toBe("new");
    // the owner takes one in
    expect((await call("POST", "/api/gmail/take", {})).status).toBe(400);
    const took = await call("POST", "/api/gmail/take", { account: ME, gid: deleted });
    expect(took).toMatchObject({ status: 200, ok: true });
    expect(await count("SELECT count(*) AS n FROM messages WHERE id = ?1 AND state = 'live'", took.id)).toBe(1);
    expect((await call("GET", "/api/gmail/doubts")).doubts.map((d: { gid: string }) => d.gid)).toEqual([doubt]);
    expect((await call("POST", "/api/gmail/take", { account: ME, gid: deleted })).status).toBe(404);
  });
});
