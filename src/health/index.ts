// What needs the owner, worst first (HLT-01), and how much there is (HLT-04). Every background failure is in `jobs` with its
// name until that job ends well again, and what Gmail could not give waits in its own list (HLT-03). Codes, numbers and
// times alone: the device has the words.
import { DAY } from "../store/ingest";
import { counts } from "../sync/lists";
import { GIVE_UP } from "../gmail/accounts";

const HOUR = 3_600_000;
export type How = "direct" | "gmail" | "import" | "again" | "failed";

/** Counts something that came. Never in the way of the mail itself: if it cannot be written, it is not. */
export async function came(db: D1Database, how: How, now: number, n = 1): Promise<void> {
  await db
    .prepare("INSERT INTO came (day, how, n, last) VALUES (?1, ?2, ?3, ?4) ON CONFLICT (day, how) DO UPDATE SET n = n + ?3, last = max(last, ?4)")
    .bind(Math.floor(now / DAY), how, n, now)
    .run()
    .catch(() => {});
}

export interface Need {
  what: "not-stored" | "not-running" | "reconnect" | "no-mail" | "job" | "not-fetched" | "gmail-changes" | "sends";
  /** Which account or job. */
  which?: string;
  since?: number;
  n?: number;
}

/** How long nothing may come before that is strange, for a vault that mail usually comes to. */
const SILENCE = 12 * HOUR;
/** A job is tried each five minutes: three failures are no accident. */
const FAILURES = 3;

export async function needs(db: D1Database, now: number): Promise<{ needs: Need[]; checked: number | null }> {
  const today = Math.floor(now / DAY);
  const [jobs, days, accounts, listed, stuck, sends] = (await db.batch([
    db.prepare("SELECT name, tried_at, ok_at, failures FROM jobs"),
    db.prepare("SELECT how, sum(n) AS n, max(last) AS last FROM came WHERE day >= ?1 GROUP BY how").bind(today - 7),
    db.prepare("SELECT address, ok_at FROM gmail_accounts WHERE state = 'reconnect' ORDER BY address"),
    db.prepare("SELECT account, count(*) AS n, min(first_at) AS since FROM gmail_todo INDEXED BY gmail_todo_failed WHERE tries > 0 AND first_at <= ?1 GROUP BY account").bind(now - GIVE_UP),
    db.prepare("SELECT count(*) AS n, min(first_at) AS since FROM gmail_queue INDEXED BY gmail_queue_failed WHERE tries > 0 AND first_at <= ?1").bind(now - DAY),
    db.prepare("SELECT count(*) AS n, min(s.at) AS since FROM sends s INDEXED BY sends_unknown CROSS JOIN drafts d ON d.id = s.draft WHERE s.state = 'unknown' AND s.at > 0 AND d.state = 'sending'"),
  ])) as [
    D1Result<{ name: string; tried_at: number; ok_at: number | null; failures: number }>, D1Result<{ how: How; n: number; last: number }>, D1Result<{ address: string; ok_at: number | null }>,
    D1Result<{ account: string; n: number; since: number }>, D1Result<{ n: number; since: number | null }>, D1Result<{ n: number; since: number | null }>,
  ];
  const out: Need[] = [];
  const how = new Map(days.results.map((d) => [d.how, d]));
  const last = Math.max(how.get("direct")?.last ?? 0, how.get("gmail")?.last ?? 0, how.get("again")?.last ?? 0);
  const failed = how.get("failed");
  const pending = jobs.results.find((j) => j.name === "pending");
  if ((failed && failed.last > last && failed.last > now - DAY) || (pending && pending.failures >= FAILURES)) out.push({ what: "not-stored", since: failed?.last ?? pending?.ok_at ?? now });
  const checked = jobs.results.reduce((a, j) => Math.max(a, j.tried_at), 0) || null;
  if (checked !== null && checked < now - 20 * 60_000) out.push({ what: "not-running", since: checked });
  for (const a of accounts.results) out.push({ what: "reconnect", which: a.address, ...(a.ok_at === null ? {} : { since: a.ok_at }) });
  const usual = (how.get("direct")?.n ?? 0) + (how.get("gmail")?.n ?? 0);
  if (usual >= 14 && last < now - SILENCE) out.push({ what: "no-mail", since: last });
  for (const j of jobs.results) if (j.failures >= FAILURES && j.name !== "pending") out.push({ what: "job", which: j.name, ...(j.ok_at === null ? {} : { since: j.ok_at }) });
  for (const l of listed.results) out.push({ what: "not-fetched", which: l.account, n: l.n, since: l.since });
  if (stuck.results[0]!.n > 0) out.push({ what: "gmail-changes", n: stuck.results[0]!.n, since: stuck.results[0]!.since! });
  if (sends.results[0]!.n > 0) out.push({ what: "sends", n: sends.results[0]!.n, since: sends.results[0]!.since! });
  return { needs: out, checked };
}

export async function health(db: D1Database, now: number) {
  const week = (await db.prepare("SELECT how, sum(n) AS n FROM came WHERE day > ?1 GROUP BY how").bind(Math.floor(now / DAY) - 7).all<{ how: How; n: number }>()).results;
  const c = await counts(db, now);
  return { ...(await needs(db, now)), held: c.all, expiring: c.expiring, week: Object.fromEntries(week.map((w) => [w.how, w.n])) as Partial<Record<How, number>> };
}

/** Tells the owner's devices of a problem: once, and then each day until it is put right (NTF-05). What only the editor
    can settle is not one. @returns how many are to be told */
export async function tellOfProblems(db: D1Database, now: number): Promise<number> {
  const all = (await needs(db, now)).needs.filter((n) => n.what !== "sends").map((n) => `${n.what} ${n.which ?? ""}`.trim());
  const { results } = await db.prepare("SELECT what, at FROM told").all<{ what: string; at: number }>();
  const before = new Map(results.map((r) => [r.what, r.at]));
  const over = results.filter((r) => !all.includes(r.what)).map((r) => r.what);
  if (over.length > 0) await db.prepare("DELETE FROM told WHERE what IN (SELECT value FROM json_each(?1))").bind(JSON.stringify(over)).run();
  const due = all.filter((w) => !before.has(w) || before.get(w)! <= now - DAY);
  if (due.length === 0) return 0;
  // All that is wrong is one notice, and all of it was told of now.
  const [, put] = await db.batch([
    db.prepare("INSERT OR REPLACE INTO told (what, at) SELECT value, ?2 FROM json_each(?1)").bind(JSON.stringify(all), now),
    db.prepare("INSERT OR REPLACE INTO notices (msg, holder, at) SELECT 'problem', holder, ?1 FROM notified").bind(now),
  ]);
  return put!.meta.changes ?? 0;
}
