import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { tick } from "../../src/jobs/tick";
import { act, GRACE, readAct, type Act, type Actor, type Answer } from "../../src/ops/act";
import { DAY, objectKey } from "../../src/store/ingest";
import { newest, since, type Item } from "../../src/sync/log";
import { arrive, freshVault, stores, T0, unreliable } from "../support/vault";

const phone: Actor = { id: "phone", assistant: false };
const helper: Actor = { id: "helper", assistant: true };
let n = 0;
const op = () => `operation-${String(n++).padStart(8, "0")}`;
const run = (a: Act, who = phone, now = T0, id = op()) => act(env.DB, who, id, a, now);
const changed = (a: Answer) => (a.ok ? a.changed : a.error);
const why = (a: Answer) => (a.ok ? a.skipped.map((s) => s.why) : a.error);

async function item(id: string): Promise<Item> {
  const all = await since(env.DB, 0);
  return all.items.find((i) => i.id === id)!;
}
const marks = async (id: string) => {
  const { state, done, snooze, toread, kept, expires } = await item(id);
  return { state, done, snooze, toread, kept, expires };
};
const head = async () => (await newest(env.DB, 1)).next;

let a: string;
let b: string;
beforeEach(async () => {
  await freshVault();
  a = (await arrive({ id: "a@x" })).id;
  b = (await arrive({ id: "b@x" })).id;
});

const usual = T0 + 90 * DAY;
const plain = { state: "live", done: null, snooze: null, toread: null, kept: false, expires: usual };

describe("dealing with mail", () => {
  it("Done takes off to read and the snooze, leaves the expiry, and Undo puts all of it back [ACT-01]", async () => {
    await run({ act: "toread", ids: [a] }, phone, T0 + 1);
    await run({ act: "snooze", ids: [a], until: T0 + DAY }, phone, T0 + 2);
    const before = await marks(a);
    expect(before).toEqual({ ...plain, toread: T0 + 1, snooze: T0 + DAY });
    const done = op();
    expect(changed(await run({ act: "done", ids: [a] }, phone, T0 + 3, done))).toEqual([a]);
    expect(await marks(a)).toEqual({ ...plain, done: T0 + 3 });
    expect(changed(await run({ act: "undo", of: done }, phone, T0 + 4))).toEqual([a]);
    expect(await marks(a)).toEqual(before);
    expect(await marks(b)).toEqual(plain);
  });

  it("snoozing what is done takes off done; Sent and Junk cannot be snoozed [ACT-01]", async () => {
    await run({ act: "done", ids: [a, b] });
    await env.DB.prepare("UPDATE messages SET folder = 'sent' WHERE id = ?").bind(b).run();
    const got = await run({ act: "snooze", ids: [a, b], until: T0 + DAY });
    expect([changed(got), why(got)]).toEqual([[a], ["cannot-snooze"]]);
    expect(await marks(a)).toEqual({ ...plain, snooze: T0 + DAY });
    await env.DB.prepare("UPDATE messages SET junk = 'spam' WHERE id = ?").bind(a).run();
    expect(why(await run({ act: "snooze", ids: [a], until: T0 + DAY }))).toEqual(["cannot-snooze"]);
  });

  it("ACT-02: Undo takes back that operation and nothing done since", async () => {
    const done = op();
    await run({ act: "toread", ids: [a] }, phone, T0 + 1);
    await run({ act: "done", ids: [a, b] }, phone, T0 + 2, done);
    await run({ act: "toread", ids: [a] }, phone, T0 + 3);
    await run({ act: "undone", ids: [b] }, phone, T0 + 4);
    const at = await head();
    expect(changed(await run({ act: "undo", of: done }, phone, T0 + 5))).toEqual([a]);
    expect(await marks(a)).toEqual({ ...plain, toread: T0 + 3 });
    expect((await since(env.DB, at)).items.map((i) => i.id)).toEqual([a]);
    expect(changed(await run({ act: "undo", of: done }, phone, T0 + 6))).toEqual([]);
  });

  it("the last to reach the vault wins, and every device hears of it [ACT-03]", async () => {
    const at = await head();
    await run({ act: "snooze", ids: [a], until: T0 + 5 * DAY });
    await run({ act: "snooze", ids: [a], until: T0 + 2 * DAY }, { id: "ipad", assistant: false });
    const heard = (await since(env.DB, at)).items;
    expect(heard.map((i) => [i.id, i.snooze])).toEqual([[a, T0 + 2 * DAY]]);
  });

  it("the same request twice, or ten times at once, is done once and answered the same [ACT-04]", async () => {
    const id = op();
    const all = await Promise.all(Array.from({ length: 10 }, () => run({ act: "done", ids: [a] }, phone, T0 + 1, id)));
    for (const x of all) expect(x).toEqual({ ok: true, changed: [a], skipped: [] });
    await run({ act: "undone", ids: [a] });
    const at = await head();
    expect(changed(await run({ act: "done", ids: [a] }, phone, T0 + 9, id))).toEqual([a]);
    expect((await marks(a)).done).toBeNull(); // it was not done a second time
    expect(await head()).toBe(at);
    expect(await run({ act: "done", ids: [b] }, phone, T0, id)).toEqual({ ok: false, error: "op-reused" });
    expect(await run({ act: "done", ids: [a] }, helper, T0, id)).toEqual({ ok: false, error: "op-reused" });
  });

  it("a lost answer is an answer, and a refusal changes nothing [ACT-04]", async () => {
    const d = unreliable(env.DB);
    d.next("lose-the-answer");
    expect(changed(await act(d.db, phone, op(), { act: "done", ids: [a] }, T0 + 1))).toEqual([a]);
    const at = await head();
    d.next("refuse");
    const id = op();
    await expect(act(d.db, phone, id, { act: "done", ids: [b] }, T0 + 2)).rejects.toThrow();
    expect([(await marks(b)).done, await head()]).toEqual([null, at]);
    expect(changed(await act(d.db, phone, id, { act: "done", ids: [b] }, T0 + 3))).toEqual([b]);
  });

  it("CLI-16: each mark can be taken back; an assistant takes back only a keep of its own, and only its own operations", async () => {
    for (const [on, off] of [["toread", "untoread"], ["done", "undone"]] as const) {
      await run({ act: on, ids: [a] }, helper);
      await run({ act: off, ids: [a] }, helper);
    }
    await run({ act: "snooze", ids: [a], until: T0 + DAY }, helper);
    await run({ act: "unsnooze", ids: [a] }, helper);
    expect(await marks(a)).toEqual(plain);
    const mine = op();
    await run({ act: "keep", ids: [a], until: null }, phone, T0, mine);
    await run({ act: "keep", ids: [b], until: null }, helper);
    const got = await run({ act: "unkeep", ids: [a, b] }, helper);
    expect([changed(got), why(got)]).toEqual([[b], ["not-yours"]]);
    expect(await run({ act: "undo", of: mine }, helper)).toEqual({ ok: false, error: "not-yours" });
    expect(changed(await run({ act: "undo", of: mine }))).toEqual([a]);
    expect(await marks(a)).toEqual(plain);
  });

  it("refuses what is not a request", () => {
    const id = "0".repeat(32);
    const bad: unknown[] = [
      null, [], {}, { act: "erase", ids: [id] }, { act: "done" }, { act: "done", ids: [] }, { act: "done", ids: ["x"] }, { act: "done", ids: [id, 4] },
      { act: "done", ids: Array.from({ length: 501 }, () => id) }, { act: "snooze", ids: [id] }, { act: "snooze", ids: [id], until: T0 + 6 * 366 * DAY },
      { act: "keep", ids: [id] }, { act: "keep", ids: [id], until: -1 }, { act: "undo", of: "'; --" },
    ];
    for (const v of bad) expect(readAct(v, T0)).toBeNull();
    expect(readAct({ act: "done", ids: [id, id], more: 1 }, T0)).toEqual({ act: "done", ids: [id] });
    expect(readAct({ act: "keep", ids: [id], until: null, made: T0 + DAY }, T0)).toMatchObject({ made: T0 });
  });

  it("five hundred at once, the most a part of a bulk action holds, are one operation and one Undo [BULK-04]", async () => {
    const ids = Array.from({ length: 500 }, (_, i) => i.toString(16).padStart(32, "0"));
    await env.DB.prepare(
      `INSERT INTO messages (id, state, folder, arrived_at, size, addresses, epoch, envelope, usual_expiry, expires_at)
       SELECT value, 'live', 'in', ${T0}, 1, '[]', 1, x'00', ${usual}, ${usual} FROM json_each(?1)`,
    ).bind(JSON.stringify(ids)).run();
    const id = op();
    expect(changed(await run({ act: "done", ids }, phone, T0, id))).toHaveLength(500);
    expect(changed(await run({ act: "undo", of: id }))).toHaveLength(500);
  });
});

describe("expiry", () => {
  const ticks = (now: number) => tick(stores, now);

  it("LIFE-01: mail goes 90 days after it arrived unless it is kept, and another number is for mail still to come", async () => {
    await run({ act: "keep", ids: [b], until: null });
    await env.DB.prepare("INSERT INTO prefs (name, value) VALUES ('expiry_days', '30')").run();
    const c = (await arrive({ id: "c@x" })).id;
    expect((await item(c)).expires).toBe(T0 + 30 * DAY);
    await ticks(usual - 1);
    expect([(await marks(a)).state, (await marks(b)).state, (await marks(c)).state]).toEqual(["live", "live", "expired"]);
    await ticks(usual);
    expect([(await marks(a)).state, (await marks(b)).state]).toEqual(["expired", "live"]);
  });

  it("LIFE-03: a keep never shortens, wins up to the date, and one made offline in time brings the message back for 7 days", async () => {
    await run({ act: "keep", ids: [b], until: T0 + DAY });
    expect((await marks(b)).expires).toBe(usual);
    await ticks(usual + 1);
    expect((await marks(a)).state).toBe("expired");
    const late = await run({ act: "keep", ids: [a], until: null, made: usual + 5 }, phone, usual + DAY);
    expect(why(late)).toEqual(["too-late"]);
    const inTime = await run({ act: "keep", ids: [a], until: null, made: usual - 5 }, phone, usual + 6 * DAY);
    expect(changed(inTime)).toEqual([a]);
    expect(await marks(a)).toEqual({ ...plain, kept: true, expires: null });
    expect(why(await run({ act: "keep", ids: [b], until: null, made: usual - 5 }, phone, usual + 8 * DAY))).toEqual(["too-late"]);
  });

  it("LIFE-04: after 7 days it is erased: its object, its envelope and every fact but the mark, and it does not come back", async () => {
    await run({ act: "done", ids: [a] });
    await ticks(usual + 1);
    await ticks(usual + GRACE);
    expect((await env.MAIL.list()).objects).toHaveLength(2);
    const at = await head();
    await ticks(usual + 1 + GRACE);
    expect((await env.MAIL.list()).objects).toHaveLength(0);
    expect((await since(env.DB, at)).items).toEqual([a, b].sort().map((id) => expect.objectContaining({ id, state: "gone" })));
    const row = (await env.DB.prepare("SELECT * FROM messages WHERE id = ?").bind(a).first())!;
    expect(Object.entries(row).filter(([, v]) => v !== null && v !== 0)).toEqual([["id", a], ["state", "gone"]]);
    expect((await arrive({ id: "a@x" }, "new@mine.example")).kept).toBe("again");
    expect((await env.MAIL.list()).objects).toHaveLength(0);
    expect(why(await run({ act: "done", ids: [a] }))).toEqual(["expired"]);
  });

  it("LIFE-04: erasing that is stopped half way goes on at the next tick, and one failing job does not stop the others", async () => {
    await ticks(usual + 1);
    let broken = true;
    const mail = new Proxy(env.MAIL, {
      get: (t, name) => {
        if (broken && (name === "delete" || name === "list")) return async () => { throw new Error("R2"); };
        return (Reflect.get(t, name) as (...x: unknown[]) => unknown).bind(t);
      },
    });
    const c = (await arrive({ id: "c@x" })).id;
    await env.DB.prepare("UPDATE messages SET expires_at = ?1 WHERE id = ?2").bind(T0, c).run();
    await tick({ ...stores, DB: env.DB, MAIL: mail }, usual + GRACE + 1);
    expect((await marks(a)).state).toBe("gone"); // to everyone who asks, before its object is
    expect((await marks(c)).state).toBe("expired");
    const { results } = await env.DB.prepare("SELECT name, error, failures FROM jobs ORDER BY name").all();
    expect(results).toEqual([
      { name: "answers", error: null, failures: 0 },
      { name: "boxes", error: null, failures: 0 }, { name: "erase", error: "failed", failures: 1 }, { name: "expire", error: null, failures: 0 },
      { name: "forget", error: null, failures: 0 }, { name: "gmail", error: null, failures: 0 }, { name: "gmail-changes", error: null, failures: 0 },
      { name: "health", error: null, failures: 0 }, { name: "notify", error: null, failures: 0 }, { name: "pending", error: "failed", failures: 1 },
      { name: "sends", error: null, failures: 0 },
    ]);
    broken = false;
    await tick({ ...stores, DB: env.DB, MAIL: mail }, usual + GRACE + 2);
    expect((await env.MAIL.list()).objects.map((o) => o.key)).toEqual([objectKey(c)]);
  });
});

describe("the days that are left", () => {
  it("a keep taken back leaves at least 7 days; Undo and restore give back the list and the earlier expiry, or the usual days from then if that is later [LIFE-09]", async () => {
    // taken back early: the day it would have gone anyway; taken back late: seven days
    await run({ act: "keep", ids: [a, b], until: null });
    await run({ act: "unkeep", ids: [a] }, phone, T0 + DAY);
    expect((await marks(a)).expires).toBe(usual);
    await run({ act: "unkeep", ids: [b] }, phone, usual + 30 * DAY);
    expect((await marks(b)).expires).toBe(usual + 37 * DAY);

    // Undo of "Expire now", and restore: the list it left
    await run({ act: "done", ids: [a] });
    await run({ act: "toread", ids: [a] });
    const was = await marks(a);
    const gone = op();
    await run({ act: "expire", ids: [a] }, phone, T0 + 2 * DAY, gone);
    expect((await marks(a)).state).toBe("expired");
    await run({ act: "undo", of: gone }, phone, T0 + 2 * DAY);
    expect(await marks(a)).toEqual(was);
    await run({ act: "expire", ids: [a] }, phone, T0 + 3 * DAY);
    const back = await run({ act: "restore", ids: [a] }, phone, T0 + 4 * DAY);
    expect(changed(back)).toEqual([a]);
    const { expires, ...rest } = await marks(a);
    const { expires: before, ...same } = was;
    expect(rest).toEqual(same);
    // the usual number of days from then is later than what it had
    expect(expires).toBe(Math.max(before!, T0 + 94 * DAY));

    // one kept until long after then goes back to that
    await run({ act: "keep", ids: [a], until: usual + 400 * DAY });
    await run({ act: "expire", ids: [a] }, phone, T0 + 5 * DAY);
    await run({ act: "restore", ids: [a] }, phone, T0 + 6 * DAY);
    expect((await marks(a)).expires).toBe(usual + 400 * DAY);
  });
});

describe("what a bulk action leaves alone", () => {
  let c: string;
  let d: string;
  let e: string;
  const all = () => [a, b, c, d, e];
  const spare = ["kept", "toread", "snoozed", "boxed"] as const;
  const sorted = (x: Answer) => (x.ok ? [...x.changed].sort() : x.error);
  const whyOf = (x: Answer) => (x.ok ? Object.fromEntries(x.skipped.map((s) => [s.id, s.why])) : x.error);

  beforeEach(async () => {
    c = (await arrive({ id: "c@x" })).id;
    d = (await arrive({ id: "d@x" })).id;
    e = (await arrive({ id: "e@x" })).id;
    // a kept, b to read, c snoozed, d boxed; e is none of them
    await run({ act: "keep", ids: [a], until: null });
    await run({ act: "toread", ids: [b] });
    await run({ act: "snooze", ids: [c], until: T0 + DAY });
    await env.DB.prepare("UPDATE messages SET boxed = 1 WHERE id = ?1").bind(d).run();
  });

  it("Done with spare changes only what is none of them, says which were spared, and Undo takes back that alone [BULK-03]", async () => {
    const before = await Promise.all(all().map(marks));
    const id = op();
    const got = await run({ act: "done", ids: all(), spare: [...spare] }, phone, T0 + 1, id);
    expect(changed(got)).toEqual([e]);
    expect(whyOf(got)).toEqual({ [a]: "spared", [b]: "spared", [c]: "spared", [d]: "spared" });
    expect(await Promise.all([a, b, c, d].map(marks))).toEqual(before.slice(0, 4));
    // asked again, it is answered the same
    expect(await run({ act: "done", ids: all(), spare: [...spare] }, phone, T0 + 5, id)).toEqual(got);
    // Undo puts back e and touches nothing else
    expect(changed(await run({ act: "undo", of: id }, phone, T0 + 3))).toEqual([e]);
    expect(await Promise.all(all().map(marks))).toEqual(before);
  });

  it("only what is named is spared, a snooze that is over spares nothing, and already done is said as such [BULK-03]", async () => {
    const got = await run({ act: "done", ids: all(), spare: ["kept"] });
    expect(sorted(got)).toEqual([b, c, d, e].sort());
    expect(whyOf(got)).toEqual({ [a]: "spared" });
    await run({ act: "done", ids: [a] });
    expect(whyOf(await run({ act: "done", ids: [a], spare: ["kept"] }))).toEqual({ [a]: "nothing-to-do" });
    const f = (await arrive({ id: "f@x" })).id;
    await run({ act: "snooze", ids: [f], until: T0 + DAY });
    expect(changed(await run({ act: "done", ids: [f], spare: ["snoozed"] }, phone, T0 + DAY))).toEqual([f]);
  });

  it("Expire with spare never takes kept mail, also when it was kept after the device looked, and Undo brings back only what it took [BULK-03]", async () => {
    // the device searched before e was kept on another device
    await run({ act: "keep", ids: [e], until: null }, { id: "ipad", assistant: false });
    const id = op();
    const got = await run({ act: "expire", ids: all(), spare: ["kept"] }, phone, T0 + 1, id);
    expect(sorted(got)).toEqual([b, c, d].sort());
    expect(whyOf(got)).toEqual({ [a]: "spared", [e]: "spared" });
    expect([(await marks(a)).state, (await marks(e)).state]).toEqual(["live", "live"]);
    const both = await run({ act: "expire", ids: all(), spare: [...spare] }, phone, T0 + 2);
    expect([changed(both), whyOf(both)]).toEqual([[], { [a]: "spared", [b]: "expired", [c]: "expired", [d]: "expired", [e]: "spared" }]);
    expect(sorted(await run({ act: "undo", of: id }, phone, T0 + 3))).toEqual([b, c, d].sort());
    expect((await Promise.all(all().map(marks))).map((m) => m.state)).toEqual(["live", "live", "live", "live", "live"]);
  });

  it("Junk with spare moves only what is none of them, done or not, and Undo brings back that alone [BULK-13, BULK-03]", async () => {
    const f = (await arrive({ id: "f@x" })).id;
    await run({ act: "done", ids: [f] });
    const before = await Promise.all([...all(), f].map(marks));
    const id = op();
    const got = await run({ act: "junk", ids: [...all(), f], as: "spam", spare: [...spare] }, phone, T0 + 1, id);
    expect(sorted(got)).toEqual([e, f].sort());
    expect(whyOf(got)).toEqual({ [a]: "spared", [b]: "spared", [c]: "spared", [d]: "spared" });
    expect((await Promise.all([e, f, a].map(item))).map((m) => m.junk ?? null)).toEqual(["spam", "spam", null]);
    expect(sorted(await run({ act: "undo", of: id }, phone, T0 + 2))).toEqual([e, f].sort());
    expect(await Promise.all([...all(), f].map(marks))).toEqual(before);
    // without spare all of them go, as before
    expect(sorted(await run({ act: "junk", ids: all(), as: "spam" }, phone, T0 + 3))).toEqual(all().sort());
  });

  it("without spare, Done and Expire take all, as before, for the builds that do not send it [BULK-03]", async () => {
    expect(sorted(await run({ act: "done", ids: all() }))).toEqual(all().sort());
    expect(sorted(await run({ act: "expire", ids: all() }))).toEqual(all().sort());
  });

  it("spare is only what it can be [BULK-03]", () => {
    const id = "0".repeat(32);
    for (const s of [["kept", "starred"], "kept", [1], null, {}]) {
      expect(readAct({ act: "done", ids: [id], spare: s }, T0)).toBeNull();
      expect(readAct({ act: "expire", ids: [id], spare: s }, T0)).toBeNull();
      expect(readAct({ act: "junk", ids: [id], as: "spam", spare: s }, T0)).toBeNull();
    }
    expect(readAct({ act: "expire", ids: [id], spare: ["boxed", "kept", "kept"] }, T0)).toEqual({ act: "expire", ids: [id], spare: ["kept", "boxed"] });
    expect(readAct({ act: "done", ids: [id] }, T0)).toEqual({ act: "done", ids: [id] });
  });
});
