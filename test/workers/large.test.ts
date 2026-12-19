// A vault of 400,000 messages, about five years of mail: what each thing the vault does costs it. `rows read` is
// what D1 counts and limits. For the numbers: npx vitest run --disable-console-intercept test/workers/large.test.ts
import { env } from "cloudflare:test";
import { expect, it } from "vitest";
import { tick } from "../../src/jobs/tick";
import { act } from "../../src/ops/act";
import { setRule } from "../../src/sort/rules";
import { DAY } from "../../src/store/ingest";
import { counts, page } from "../../src/sync/lists";
import { newest, since } from "../../src/sync/log";
import { arrive, freshVault, stores, T0 } from "../support/vault";

const N = 400_000;

it(
  "at 400,000 messages nothing reads more than it needs [HLT-06]",
  async () => {
    await freshVault();
    for (let from = 0; from < N; from += 20_000) {
      await env.DB.batch([
        env.DB.prepare(
          `WITH RECURSIVE k(i) AS (SELECT ?1 UNION ALL SELECT i + 1 FROM k WHERE i + 1 < ?1 + 20000)
           INSERT INTO messages (id, state, folder, arrived_at, size, addresses, epoch, envelope, usual_expiry, expires_at, kept, done_at)
           SELECT printf('%032x', i), 'live', 'in', ${T0} - i * 400000, 5000, '["a@mine.example"]', 1, randomblob(1000), ${T0 + DAY} + i * 1000,
             CASE WHEN i % 50 = 0 THEN NULL ELSE ${T0 + DAY} + i * 1000 END, i % 50 = 0, CASE WHEN i % 20 = 0 THEN NULL ELSE ${T0} END FROM k`,
        ).bind(from),
        env.DB.prepare("INSERT INTO changes (kind, id) SELECT 'msg', id FROM messages WHERE id >= printf('%032x', ?1) ORDER BY id").bind(from),
      ]);
    }
    let rows = 0;
    const count = <T>(r: T): T => {
      for (const x of (Array.isArray(r) ? r : [r]) as D1Result[]) rows += x?.meta?.rows_read ?? 0;
      return r;
    };
    const wrap = (s: D1PreparedStatement): D1PreparedStatement =>
      new Proxy(s, {
        get(t, n) {
          if (n === "bind") return (...v: unknown[]) => wrap(t.bind(...v));
          if (n === "all" || n === "run") return async () => count(await t.all());
          if (n === "first") return async () => count(await t.all()).results[0] ?? null;
          if (n === "itself") return t;
          return Reflect.get(t, n);
        },
      });
    const db = new Proxy(env.DB, {
      get(t, n) {
        if (n === "prepare") return (sql: string) => wrap(t.prepare(sql));
        if (n === "batch") return async (s: { itself: D1PreparedStatement }[]) => count(await t.batch(s.map((x) => x.itself)));
        return Reflect.get(t, n);
      },
    });
    const table: [string, number, number][] = [];
    const cost = async (what: string, most: number, f: () => Promise<unknown>) => {
      rows = 0;
      const t = performance.now();
      await f();
      table.push([what, rows, Math.round(performance.now() - t)]);
      expect(rows, what).toBeLessThanOrEqual(most);
    };
    const ids = Array.from({ length: 500 }, (_, i) => (i * 700 + 1).toString(16).padStart(32, "0"));
    const on = { ...stores, DB: db, MAIL: env.MAIL };
    const who = { id: "phone", assistant: false };
    await cost("a message arrives", 40, () => arrive({}, "a@mine.example", T0, on));
    await cost("it arrives again", 10, () => arrive({}, "a@mine.example", T0, on));
    await cost("a new device: the newest 500", 2100, () => newest(db));
    await cost("a page of 500 changes", 1100, () => since(db, 200_000));
    await cost("nothing new", 5, () => since(db, 100_000_000));
    await cost("the count of every list", 30_000, () => counts(db, T0 - 20 * DAY));
    for (const name of ["inbox", "done", "all", "snoozed", "expiring"]) await cost(`a page of ${name}, far back`, 700, () => page(db, name, `${T0 - 100_000 * 400_000}.${"0".repeat(32)}`, 200, T0 - 20 * DAY));
    await cost("keep one", 60, () => act(db, who, "large-operation-one", { act: "keep", ids: [ids[0]!], until: null }, T0));
    await cost("not to read, 500", 4000, () => act(db, who, "large-operation-none", { act: "untoread", ids }, T0));
    await cost("to read, 500", 12_000, () => act(db, who, "large-operation-many", { act: "toread", ids }, T0));
    await cost("undo it", 16_000, () => act(db, who, "large-operation-undo", { act: "undo", of: "large-operation-many" }, T0));
    await cost("a tick with nothing due", 40, () => tick(on, T0));
    await cost("a tick with 392,000 due", 12_000, () => tick(on, T0 + 60 * DAY));
    // With no rule, arriving mail reads what it read before there were rules; with some, a few rows more (RULE-01)
    await setRule(on, { sender: "@press.example", goesTo: "done" }, T0);
    await setRule(on, { sender: "news@shop.example", goesTo: "expire30" }, T0);
    await cost("a message arrives under a rule", 40, () => arrive({ id: "ruled@x" }, "a@mine.example", T0, on));
    await cost("a message arrives, rules about others", 40, () => arrive({ id: "free@x", from: "Ola <ola@else.example>" }, "a@mine.example", T0, on));
    expect(table[0]![1], "a message arrives, before any rule").toBeLessThanOrEqual(20);
    console.log(`rows read, ms: ${JSON.stringify(table)}`);
  },
  600_000,
);
