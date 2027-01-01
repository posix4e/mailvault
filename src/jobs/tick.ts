// What the vault does by itself. Each job does a bounded piece and stops, works from an index and never from the whole
// table, and one that fails does not stop the others. Nobody waits for any of this (HLT-06).
import { forgetAnswers, forgetAsks } from "../ask/asks";
import { drain } from "../gmail/drain";
import { mirror } from "../gmail/mirror";
import { send } from "../notify/apple";
import { GRACE } from "../ops/act";
import { tellOfProblems } from "../health";
import { moveSome } from "../sort/boxes";
import { settleStuck } from "../send/send";
import { DAY, objectKey, replayPending, type Stores } from "../store/ingest";

/** At 500 a tick and a tick each five minutes, 144,000 messages expire in a day (LIFE-03). */
const AT_ONCE = 500;
const OPS_KEPT = 400 * DAY;

type Job = (env: Stores, now: number) => Promise<number>;

const each = (what: string) => `INSERT OR REPLACE INTO changes (kind, id) SELECT 'msg', value FROM json_each(${what})`;

async function rows(db: D1Database, sql: string, ...bind: (string | number)[]): Promise<string[]> {
  const { results } = await db.prepare(sql).bind(...bind).all<{ id: string }>();
  return results.map((r) => r.id);
}

/** Takes mail whose date has come out of every list. The date is looked at again in the update, so a keep that
    arrives meanwhile wins. */
const expire: Job = async ({ DB }, now) => {
  const due = JSON.stringify(
    await rows(DB, `SELECT id FROM messages WHERE state = 'live' AND expires_at IS NOT NULL AND expires_at <= ?1 ORDER BY expires_at LIMIT ${AT_ONCE}`, now),
  );
  if (due === "[]") return 0;
  const [, wrote] = await DB.batch([
    DB.prepare(
      `UPDATE messages SET state = 'expired', left_at = ?1
       WHERE id IN (SELECT value FROM json_each(?2)) AND state = 'live' AND expires_at IS NOT NULL AND expires_at <= ?1`,
    ).bind(now, due),
    DB.prepare(each("?1")).bind(due),
  ]);
  return (wrote!.meta.changes ?? 0) > 0 ? (JSON.parse(due) as string[]).length : 0;
};

/** Erases what expired more than seven days ago: first no one can have it, then its object goes, then its row keeps
    only the mark. Stopped anywhere, the next tick goes on. */
const erase: Job = async ({ DB, MAIL }, now) => {
  const old = await rows(DB, `SELECT id FROM messages WHERE state = 'expired' AND left_at <= ?1 ORDER BY left_at LIMIT ${AT_ONCE}`, now - GRACE);
  if (old.length > 0) {
    await DB.prepare(
      "UPDATE messages SET state = 'erasing' WHERE id IN (SELECT value FROM json_each(?1)) AND state = 'expired' AND left_at <= ?2",
    )
      .bind(JSON.stringify(old), now - GRACE)
      .run();
  }
  const going = await rows(DB, `SELECT id FROM messages WHERE state = 'erasing' ORDER BY id LIMIT ${AT_ONCE}`);
  if (going.length === 0) return 0;
  await MAIL.delete(going.map(objectKey));
  const list = JSON.stringify(going);
  await DB.batch([
    DB.prepare(
      `UPDATE messages SET state = 'gone', folder = NULL, arrived_at = NULL, size = NULL, addresses = NULL, epoch = NULL,
         envelope = NULL, usual_expiry = NULL, expires_at = NULL, left_at = NULL, done_at = NULL, snooze_until = NULL,
         toread_at = NULL, junk = NULL, kept = 0, kept_by = NULL, via = NULL, returned = 0, boxed = 0, cleared = 0,
         verdict = NULL, verdict_how = NULL, verdict_sure = 0, verdict_epoch = NULL, verdict_why = NULL
       WHERE id IN (SELECT value FROM json_each(?1)) AND state = 'erasing'`,
    ).bind(list),
    DB.prepare("DELETE FROM cards WHERE msg IN (SELECT value FROM json_each(?1))").bind(list),
    DB.prepare("DELETE FROM in_box WHERE msg IN (SELECT value FROM json_each(?1))").bind(list),
    DB.prepare("DELETE FROM caught WHERE msg IN (SELECT value FROM json_each(?1))").bind(list),
    // what a rule caught, and which list it came from: nothing is said of mail that is gone (RULE-03, UNS-07)
    DB.prepare("DELETE FROM ruled WHERE msg IN (SELECT value FROM json_each(?1))").bind(list),
    DB.prepare("DELETE FROM list_of WHERE msg IN (SELECT value FROM json_each(?1))").bind(list),
    DB.prepare("DELETE FROM events WHERE msg IN (SELECT value FROM json_each(?1))").bind(list),
    DB.prepare(each("?1")).bind(list),
  ]);
  return going.length;
};

/** Forgets operations so old that no device can still ask for them again. */
const forget: Job = async ({ DB }, now) => {
  const old = JSON.stringify(await rows(DB, "SELECT id FROM ops WHERE at < ?1 ORDER BY at LIMIT 100", now - OPS_KEPT));
  // and what assistants asked to read that long ago (CLI-26)
  await forgetAsks(DB, now - OPS_KEPT).run();
  if (old === "[]") return 0;
  await DB.batch([
    DB.prepare("DELETE FROM op_items WHERE op IN (SELECT value FROM json_each(?1))").bind(old),
    DB.prepare("DELETE FROM ops WHERE id IN (SELECT value FROM json_each(?1))").bind(old),
  ]);
  return (JSON.parse(old) as string[]).length;
};

const JOBS: [string, Job][] = [
  ["pending", (env) => replayPending(env)],
  ["sends", (env, now) => settleStuck(env, now)],
  ["boxes", async ({ DB }) => {
    let n = 0;
    while (n < 20 && (await moveSome(DB))) n++;
    return n;
  }],
  ["health", ({ DB }, now) => tellOfProblems(DB, now)],
  ["notify", (env, now) => send(env, now)],
  ["gmail", (env, now) => drain(env, now)],
  ["gmail-changes", (env, now) => mirror(env, now)],
  ["expire", expire],
  ["erase", erase],
  ["answers", (env, now) => forgetAnswers(env, now)],
  ["forget", forget],
];

export async function tick(env: Stores, now: number): Promise<void> {
  for (const [name, job] of JOBS) {
    let did = 0;
    let error: string | null = null;
    try {
      did = await job(env, now);
    } catch {
      // Its name is all that is kept: an error's own text can hold what was being written (SEAL-07).
      error = "failed";
      console.log(JSON.stringify({ event: "job-failed", job: name }));
    }
    await env.DB.prepare(
      `INSERT INTO jobs (name, tried_at, ok_at, did, error, failures)
       VALUES (?1, ?2, CASE WHEN ?4 IS NULL THEN ?2 END, ?3, ?4, CASE WHEN ?4 IS NULL THEN 0 ELSE 1 END)
       ON CONFLICT (name) DO UPDATE SET tried_at = ?2, ok_at = coalesce(excluded.ok_at, ok_at), did = ?3, error = ?4,
         failures = CASE WHEN ?4 IS NULL THEN 0 ELSE failures + 1 END`,
    )
      .bind(name, now, did, error)
      .run()
      .catch(() => console.log(JSON.stringify({ event: "job-unrecorded", job: name })));
  }
}
