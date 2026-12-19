// What needs the owner, and being told of it.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { came, needs, tellOfProblems } from "../../src/health";
import { tick } from "../../src/jobs/tick";
import { payload } from "../../src/notify/apple";
import { receive } from "../../src/receive";
import { DAY } from "../../src/store/ingest";
import { setUpVault, type Set } from "../support/client";
import { empty, letter, stores, T0 } from "../support/vault";

let v: Set;
const HOUR = 3_600_000;
const what = async (now: number) => (await needs(env.DB, now)).needs.map((n) => [n.what, n.which, n.n].filter((x) => x !== undefined).join(" "));
const mail = (raw: Uint8Array) => ({ raw: new Response(raw as Uint8Array<ArrayBuffer>).body!, rawSize: raw.length, to: "owner@mine.example", from: "x@y.example", setReject: () => {} }) as unknown as ForwardableEmailMessage;
const waiting = async () => (await env.DB.prepare("SELECT msg FROM notices").all<{ msg: string }>()).results.map((r) => r.msg);

beforeEach(async () => {
  await empty();
  v = await setUpVault();
});

describe("health", () => {
  it("an empty vault needs nothing, and says when that was looked at", async () => {
    await tick(stores, T0);
    expect(await needs(env.DB, T0 + 60_000)).toEqual({ needs: [], checked: T0 });
    expect(await v.phone.ask("GET", "/api/health", undefined, undefined, T0)).toMatchObject({ ok: true, needs: [], held: 0, week: {} });
  });

  it("says when mail is not stored, when none has come for twelve hours, when Gmail must be connected again, and what keeps failing, worst first [HLT-02]", async () => {
    await tick(stores, T0);
    // a vault that mail comes to: twenty in a week
    await came(env.DB, "direct", T0 - 13 * HOUR, 20);
    expect(await what(T0)).toEqual(["no-mail"]);
    await env.DB.prepare("INSERT INTO gmail_accounts (address, client, sealed, state, cursor, cursor_at, connected_at, ok_at) VALUES ('me@gmail.example', 'c', x'00', 'reconnect', '1', 1, 1, ?1)").bind(T0 - HOUR).run();
    await env.DB.prepare("UPDATE jobs SET failures = 3, error = 'failed' WHERE name = 'expire'").run();
    const after: Promise<unknown>[] = [];
    await expect(receive(mail(letter()), { ...stores, MARK_SECRET: "" }, T0, (w) => void after.push(w))).rejects.toThrow("not-stored");
    await Promise.all(after);
    expect(await what(T0 + 1000)).toEqual(["not-stored", "reconnect me@gmail.example", "no-mail", "job expire"]);
    // one that is taken settles that mail is stored again
    await receive(mail(letter()), stores, T0 + 2000, (w) => void after.push(w));
    await Promise.all(after);
    expect(await what(T0 + 3000)).toEqual(["reconnect me@gmail.example", "job expire"]);
    // and a vault whose clock has stopped says so itself
    expect(await what(T0 + HOUR)).toContain("not-running");
  });

  it("counts what is held, came by each way this week, was a duplicate and will expire [HLT-04]", async () => {
    const after: Promise<unknown>[] = [];
    for (let i = 0; i < 3; i++) await receive(mail(letter({ id: `${i % 2}@x` })), stores, T0, (w) => void after.push(w));
    await Promise.all(after);
    await came(env.DB, "direct", T0 - 8 * DAY, 50);
    await came(env.DB, "import", T0, 400);
    expect(await v.phone.ask("GET", "/api/health", undefined, undefined, T0)).toMatchObject({ held: 2, expiring: 0, week: { direct: 2, again: 1, import: 400 } });
    expect(await v.phone.ask("GET", "/api/health", undefined, undefined, T0 + 84 * DAY)).toMatchObject({ expiring: 2 });
  });

  it("a problem is told of once, then each day until it is put right, and says nothing of what it is [NTF-05]", async () => {
    await env.DB.prepare("INSERT INTO notified (holder, token, gateway, at) VALUES (?1, 't', 'production', 1)").bind(v.phone.id).run();
    await env.DB.prepare("INSERT INTO jobs (name, tried_at, failures) VALUES ('expire', ?1, 5)").bind(T0).run();
    const told = async (now: number) => {
      await env.DB.prepare("UPDATE jobs SET tried_at = ?1").bind(now).run();
      await env.DB.prepare("DELETE FROM notices").run();
      await tellOfProblems(env.DB, now);
      return waiting();
    };
    expect(await told(T0)).toEqual(["problem"]);
    expect(await told(T0 + HOUR)).toEqual([]);
    // another one, meanwhile
    await env.DB.prepare("INSERT INTO jobs (name, tried_at, failures) VALUES ('erase', ?1, 5)").bind(T0).run();
    expect(await told(T0 + 2 * HOUR)).toEqual(["problem"]);
    expect(await told(T0 + 25 * HOUR)).toEqual([]);
    expect(await told(T0 + 26 * HOUR)).toEqual(["problem"]);
    await env.DB.prepare("UPDATE jobs SET failures = 0").run();
    expect(await told(T0 + 27 * HOUR)).toEqual([]);
    await env.DB.prepare("UPDATE jobs SET failures = 3 WHERE name = 'erase'").run();
    expect(await told(T0 + 28 * HOUR)).toEqual(["problem"]);
    expect(payload("problem")).toEqual({ aps: { alert: "MailVault needs you", sound: "default" }, problem: true });
  });
});
