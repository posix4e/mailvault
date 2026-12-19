import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { tick } from "../../src/jobs/tick";
import { act, GRACE, readAct, sweepCount, type Act, type Answer } from "../../src/ops/act";
import { DAY } from "../../src/store/ingest";
import { counts, LISTS, page, type Counts } from "../../src/sync/lists";
import { newest, since } from "../../src/sync/log";
import { arrive, freshVault, stores, T0 } from "../support/vault";

const phone = { id: "phone", assistant: false };
let n = 0;
const op = () => `operation-${String(n++).padStart(8, "0")}`;
const run = (a: Act, now = T0, id = op()) => act(env.DB, phone, id, a, now);
const changed = (a: Answer) => (a.ok ? a.changed.length : a.error);
const ids = async (name: string, now = T0) => {
  const out: string[] = [];
  let after: string | null = null;
  do {
    const p: Awaited<ReturnType<typeof page>> = await page(env.DB, name, after, 2, now);
    out.push(...p!.items.map((i) => i.id));
    after = p!.next;
  } while (after);
  return out;
};
const usual = T0 + 90 * DAY;

beforeEach(async () => void (await freshVault()));

/** What each list is, said another way: by going through everything. The lists and the counts must agree with it. */
async function truth(now: number): Promise<Record<keyof Counts, string[]>> {
  const { results } = await env.DB.prepare("SELECT * FROM messages").all<Record<string, any>>();
  const live = results.filter((m) => m.state === "live");
  const by = (list: any[], key: string, up = false) =>
    [...list].sort((a, b) => (up ? 1 : -1) * (a[key] - b[key] || (a.id < b.id ? -1 : 1))).map((m) => m.id as string);
  const waits = (m: any) => m.snooze_until !== null && m.snooze_until > now;
  return {
    inbox: by(live.filter((m) => (m.folder === "in" || m.returned === 1) && m.boxed === 0 && m.done_at === null && m.junk === null && !waits(m)), "arrived_at"),
    toread: by(live.filter((m) => m.toread_at !== null), "arrived_at"),
    done: by(live.filter((m) => m.done_at !== null), "arrived_at"),
    sent: by(live.filter((m) => m.folder === "sent"), "arrived_at"),
    junk: by(live.filter((m) => m.junk !== null), "arrived_at"),
    all: by(live, "arrived_at"),
    snoozed: by(live.filter(waits), "snooze_until", true),
    expiring: by(live.filter((m) => m.expires_at !== null && m.expires_at <= now + 7 * DAY), "expires_at", true),
    expired: by(results.filter((m) => m.state === "expired"), "left_at"),
  };
}

describe("the lists", () => {
  it("LST-03, LST-04: after 400 acts at random, every list holds each message once, in order, and its count is right", async () => {
    let seed = 7;
    const pick = (k: number) => (seed = (seed * 1103515245 + 12345) % 2147483648) % k;
    const all: string[] = [];
    // several of the same instant, so that a page ends between two of them
    for (let i = 0; i < 25; i++) all.push((await arrive({ id: `m${i}@x` }, undefined, T0 - (i >> 2) * DAY)).id);
    await env.DB.prepare("UPDATE messages SET folder = 'sent' WHERE id IN (SELECT value FROM json_each(?1))").bind(JSON.stringify(all.slice(0, 3))).run();
    await env.DB.prepare("UPDATE messages SET junk = 'spam' WHERE id = ?1").bind(all[5]).run();
    // one the owner sent to themself, and two that are only in a box
    await env.DB.prepare("UPDATE messages SET returned = 1 WHERE id = ?1").bind(all[1]).run();
    await env.DB.prepare("UPDATE messages SET boxed = 1 WHERE id IN (?1, ?2)").bind(all[7], all[8]).run();
    const done: string[] = [];
    let now = T0;
    for (let i = 0; i < 400; i++) {
      now += pick(8) * 3_600_000;
      const some = Array.from({ length: 1 + pick(3) }, () => all[pick(25)]!);
      const acts: Act[] = [
        { act: "done", ids: some }, { act: "undone", ids: some }, { act: "toread", ids: some }, { act: "untoread", ids: some }, { act: "unsnooze", ids: some },
        { act: "snooze", ids: some, until: now + pick(5) * DAY + 1 }, { act: "keep", ids: some, until: now + pick(200) * DAY + 1 }, { act: "unkeep", ids: some },
        { act: "expire", ids: some }, { act: "restore", ids: some }, { act: "undo", of: done[pick(done.length || 1)] ?? op() },
      ];
      const id = op();
      await run(acts[pick(acts.length)]!, now, id);
      done.push(id);
      if (i % 40 === 0) await tick(stores, now);
      if (i % 10 === 0 || i > 390) {
        const want = await truth(now);
        const got = await counts(env.DB, now);
        for (const name of Object.keys(LISTS) as (keyof Counts)[]) {
          expect([i, name, await ids(name, now)]).toEqual([i, name, want[name]]);
          if (name !== "expired") expect([i, name, got[name]]).toEqual([i, name, want[name].length]);
        }
      }
    }
  });

  it("LST-04: mail that arrives between two pages makes nothing appear twice or go missing", async () => {
    for (let i = 0; i < 5; i++) await arrive({ id: `m${i}@x` }, undefined, T0 + i);
    const first = (await page(env.DB, "inbox", null, 2, T0 + 9))!;
    await arrive({ id: "new@x" }, undefined, T0 + 9);
    const second = (await page(env.DB, "inbox", first.next, 50, T0 + 9))!;
    expect([...first.items, ...second.items].map((i) => i.arrived! - T0)).toEqual([4, 3, 2, 1, 0]);
    expect(second.next).toBeNull();
  });

  it("refuses a list or a place that is none", async () => {
    for (const [name, after] of [["nothing", null], ["constructor", null], ["inbox", "x"], ["inbox", "1.2"]] as const) expect(await page(env.DB, name, after, 5, T0)).toBeNull();
  });
});

describe("Done all", () => {
  const head = async () => (await newest(env.DB, 1)).next;

  it("ACT-06: counts first, leaves to-read and snoozed mail and what came since, and one Undo restores it all", async () => {
    const m: string[] = [];
    for (let i = 0; i < 6; i++) m.push((await arrive({ id: `m${i}@x` }, undefined, T0 + i)).id);
    await run({ act: "toread", ids: [m[0]!] });
    await run({ act: "snooze", ids: [m[1]!], until: T0 + DAY });
    const asOf = await head();
    // since then: one arrived with an old date, and one came back from Done
    const late = (await arrive({ id: "late@x" }, undefined, T0 - 5 * DAY)).id;
    await run({ act: "toread", ids: [m[2]!] });
    await run({ act: "untoread", ids: [m[2]!] });
    expect(await sweepCount(env.DB, asOf, T0)).toEqual({ count: 3, toread: 1 });
    const sweep = op();
    expect(changed(await run({ act: "sweep", asOf, count: 3 }, T0, sweep))).toBe(3);
    expect(await ids("inbox")).toEqual([m[2], m[0], late]);
    expect(changed(await run({ act: "undo", of: sweep }))).toBe(3);
    expect(await ids("inbox")).toHaveLength(6);
    expect((await counts(env.DB, T0)).inbox).toBe(6);
  });

  it("ACT-06: does nothing when the number is no longer the one the person was told", async () => {
    for (let i = 0; i < 3; i++) await arrive({ id: `m${i}@x` });
    const asOf = await head();
    const id = op();
    expect(await run({ act: "sweep", asOf, count: 4 }, T0, id)).toEqual({ ok: false, error: "count-changed" });
    expect((await counts(env.DB, T0)).done).toBe(0);
    expect(changed(await run({ act: "sweep", asOf, count: 3 }, T0, id))).toBe(3);
    expect(changed(await run({ act: "sweep", asOf, count: 3 }, T0, id))).toBe(3); // and a repeat is told the same
    for (const bad of [{ act: "sweep" }, { act: "sweep", asOf: -1, count: 3 }, { act: "sweep", asOf: 1, count: 0 }]) expect(readAct(bad, T0)).toBeNull();
  });
});

describe("expire now, and back", () => {
  const state = async (id: string) => (await since(env.DB, 0)).items.find((i) => i.id === id)!;

  it("LIFE-04, LIFE-05: expired mail is in no list but Recently expired, and comes back to the list it left for 7 days", async () => {
    const id = (await arrive({})).id;
    await run({ act: "done", ids: [id] });
    expect(changed(await run({ act: "expire", ids: [id] }, T0 + 5))).toBe(1);
    for (const name of Object.keys(LISTS)) expect([name, await ids(name, T0 + 6)]).toEqual([name, name === "expired" ? [id] : []]);
    expect(changed(await run({ act: "restore", ids: [id] }, T0 + 6 * DAY))).toBe(1);
    expect(await state(id)).toMatchObject({ state: "live", done: T0, expires: T0 + 96 * DAY, left: null });
    await run({ act: "expire", ids: [id] }, T0 + 6 * DAY);
    const late = await run({ act: "restore", ids: [id] }, T0 + 6 * DAY + GRACE);
    expect(late).toMatchObject({ ok: true, changed: [], skipped: [{ id, why: "too-late" }] });
  });

  it("LIFE-09: Undo of Expire now brings it back with its date; undoing an old keep leaves at least 7 days", async () => {
    const id = (await arrive({})).id;
    const gone = op();
    await run({ act: "expire", ids: [id] }, T0 + 1, gone);
    expect(changed(await run({ act: "undo", of: gone }, T0 + 2))).toBe(1);
    expect(await state(id)).toMatchObject({ state: "live", expires: usual });
    const kept = op();
    await run({ act: "keep", ids: [id], until: null }, T0 + 3, kept);
    await run({ act: "undo", of: kept }, usual + 50 * DAY);
    expect((await state(id)).expires).toBe(usual + 50 * DAY + 90 * DAY);
  });
});
