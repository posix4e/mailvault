// Fetching new Gmail mail, each five minutes (GML-01). Gmail's history says what was added since the cursor; each id is
// written down in gmail_todo before the cursor moves past it, and taken from there. So the cursor never passes a message
// that is neither stored nor written down, and one that fails waits in its own row without holding up the rest
// (GML-02). A run is bounded by requests, bytes and time, and what is left goes on at the next.
import { came } from "../health";
import { LARGEST } from "../receive";
import { queueArrived } from "./mirror";
import { queueRuled } from "../sort/ruled";
import { DAY, ingest, type Outcome } from "../store/ingest";
import { accounts, GIVE_UP, noteError, tokenFor, type Account } from "./accounts";
import { askOf, Budget, facts, GoogleError, headersOf, historyPage, listSince, profile, rawOf, TooOld, type Ask, type GmailEnv } from "./google";

/** Workers allow 1,000 subrequests to a scheduled run; the rest are for the other jobs and Gmail's changes. */
const REQUESTS = 600;
/** Fetched in a run, all accounts together: a message is held whole while it is stored, one at a time. */
const BYTES = 96 * 1024 * 1024;
const SECONDS = 60;
const HISTORY_PAGES = 5;
const GAP_PAGES = 4;
/** Taken in a run, from each account. */
const MESSAGES = 100;
/** Larger than this is kept as its headers, with the rest left in Gmail (LST-16): what the Worker takes directly. */
export const WHOLE = LARGEST;
/** A claimed message is not claimed again for this long, so two runs at once do not fetch it twice. */
const LEASE = 2 * 60_000;
/** A message that waits for the owner is never due by itself. */
export const LISTED = 8_640_000_000_000_000;
const FIRST_WAIT = 15 * 60_000;
const LONGEST_WAIT = 6 * 3_600_000;

/** When a message that failed `tries` times is tried again: waits that double from a quarter of an hour to six hours,
    and past five days from the first failure, never by itself (GML-02). */
export const nextTry = (tries: number, firstAt: number, now: number): number =>
  now - firstAt >= GIVE_UP ? LISTED : now + Math.min(FIRST_WAIT * 2 ** Math.max(0, tries - 1), LONGEST_WAIT);

/** @returns how many messages were taken */
export async function drain(env: GmailEnv, now: number, ask: Ask = askOf(env)): Promise<number> {
  const all = (await accounts(env.DB)).filter((a) => a.state === "on");
  if (all.length === 0) return 0;
  let took = 0;
  for (const a of all) {
    // Each account its share, so one with a great backlog does not starve another.
    const budget = new Budget(Math.floor(REQUESTS / all.length), Math.floor(BYTES / all.length), Date.now() + (SECONDS * 1000) / all.length);
    try {
      const token = await tokenFor(env, a, budget, ask);
      await follow(env, a, token, now, budget, ask);
      took += await takeDue(env, a.address, token, now, budget, ask);
      await env.DB.prepare("UPDATE gmail_accounts SET ok_at = ?2, error = NULL WHERE address = ?1").bind(a.address, now).run();
    } catch (e) {
      // One account's trouble is that account's: the others go on (HLT-03).
      const code = e instanceof GoogleError ? e.code : "failed";
      await noteError(env.DB, a.address, code, e instanceof GoogleError && e.how === "refused").catch(() => {});
      console.log(JSON.stringify({ event: "gmail-account-failed", code }));
    }
  }
  return took;
}

/** Writes down ids to fetch, skipping those already known here, in the same batch as the cursor that passes them. */
function writeDown(db: D1Database, account: string, gids: string[], now: number): D1PreparedStatement {
  return db
    .prepare(
      `INSERT OR IGNORE INTO gmail_todo (account, gid, first_at, next_at) SELECT ?1, value, ?2, ?2 FROM json_each(?3)
       WHERE NOT EXISTS (SELECT 1 FROM gmail_ids g WHERE g.account = ?1 AND g.gid = value)
         AND NOT EXISTS (SELECT 1 FROM gmail_doubts d WHERE d.account = ?1 AND d.gid = value)`,
    )
    .bind(account, now, JSON.stringify([...new Set(gids)]));
}

/** Drafts are not copied (GML-06); history says which they are, so they are not even asked for. */
const wanted = (labels: string[] | null) => !labels?.includes("DRAFT");

/** Reads the history from the cursor, or, when Gmail no longer has it, lists what came since the cursor was last good
    and fills the gap from that (GML-03). */
async function follow(env: GmailEnv, a: Account, token: string, now: number, budget: Budget, ask: Ask): Promise<void> {
  const { DB } = env;
  let cursor = a.cursor;
  let page: string | null = null;
  for (let i = 0; i < HISTORY_PAGES && !budget.spent; i++) {
    let got: Awaited<ReturnType<typeof historyPage>>;
    try {
      got = await historyPage(ask, token, cursor, page, budget);
    } catch (e) {
      if (!(e instanceof TooOld)) throw e;
      // Where the mailbox is now, and the gap from a day before the cursor was last good: whatever that reaches that
      // is here already is skipped. The cursor moves last, in the batch that starts the gap.
      const p = await profile(ask, token, budget);
      const from = Math.min(a.gap_from ?? Infinity, a.cursor_at - DAY);
      await DB.prepare("UPDATE gmail_accounts SET cursor = ?2, gap_from = ?3, gap_page = NULL WHERE address = ?1").bind(a.address, p.history, from).run();
      console.log(JSON.stringify({ event: "gmail-gap" }));
      a.gap_from = from;
      a.gap_page = null;
      break;
    }
    const gids = got.added.filter((m) => wanted(m.labels)).map((m) => m.gid);
    // The mailbox's own id may be taken only after the last page; before that, only the last record read. Read
    // again from there, a record is written down twice at most, and that is the same as once.
    const done = got.next === null;
    const to = done ? (got.now ?? got.last ?? cursor) : (got.last ?? cursor);
    await DB.batch([
      writeDown(DB, a.address, gids, now),
      DB.prepare(`UPDATE gmail_accounts SET cursor = ?2${done ? ", cursor_at = ?3" : ""} WHERE address = ?1`).bind(...[a.address, to, ...(done ? [now] : [])]),
    ]);
    if (done) break;
    // The next page is asked for from the same start; the cursor written is for the next run.
    page = got.next;
  }
  if (a.gap_from !== null) await fillGap(env, a, token, now, budget, ask);
}

async function fillGap(env: GmailEnv, a: Account, token: string, now: number, budget: Budget, ask: Ask): Promise<void> {
  const { DB } = env;
  let page = a.gap_page;
  for (let i = 0; i < GAP_PAGES && !budget.spent; i++) {
    const got = await listSince(ask, token, a.gap_from!, page, budget);
    await DB.batch([
      writeDown(DB, a.address, got.gids, now),
      got.next
        ? DB.prepare("UPDATE gmail_accounts SET gap_page = ?2 WHERE address = ?1").bind(a.address, got.next)
        : DB.prepare("UPDATE gmail_accounts SET gap_from = NULL, gap_page = NULL WHERE address = ?1").bind(a.address),
    ]);
    if (!got.next) {
      console.log(JSON.stringify({ event: "gmail-gap-filled" }));
      a.gap_from = null;
      return;
    }
    page = got.next;
  }
}

export type Took = { kind: "stored"; outcome: Outcome; whole: boolean } | { kind: "doubt"; at: number } | { kind: "skipped" } | { kind: "wait" };

/**
 * Takes one message from Gmail into the vault. Drafts, and mail already in Trash, are not copied; mail only in Sent is
 * filed in Sent, and mail in Spam in Junk (GML-06). A message too large to hold is kept as its headers (LST-16).
 * `wait`: not in this run, without counting as a failure.
 */
export async function takeOne(env: GmailEnv, account: string, gid: string, token: string, now: number, budget: Budget, ask: Ask, unlessLeft: boolean): Promise<Took> {
  let f;
  try {
    f = await facts(ask, token, gid, budget);
  } catch (e) {
    if (e instanceof GoogleError && e.how === "gone") return { kind: "skipped" };
    throw e;
  }
  if (f.labels.includes("DRAFT") || f.labels.includes("TRASH")) return { kind: "skipped" };
  const whole = f.size <= WHOLE;
  if (whole && f.size > budget.bytes) return { kind: "wait" };
  let raw: Uint8Array;
  try {
    raw = whole ? await rawOf(ask, token, gid, budget) : await headersOf(ask, token, gid, budget);
  } catch (e) {
    if (e instanceof GoogleError && e.how === "gone") return { kind: "skipped" };
    throw e;
  }
  budget.bytes -= whole ? Math.max(raw.length, f.size) : raw.length;
  const at = f.at || now;
  const outcome = await ingest(env, {
    raw, address: account, fetched: true, at,
    folder: f.labels.includes("SENT") && !f.labels.includes("INBOX") ? "sent" : "in",
    ...(f.labels.includes("SPAM") ? { junk: "gmail" } : {}),
    ...(whole ? {} : { missing: Math.max(f.size, raw.length) }),
    ...(unlessLeft ? { unlessLeft: true as const } : {}),
  });
  return outcome.kept === "doubt" ? { kind: "doubt", at } : { kind: "stored", outcome, whole };
}

/** What a run does with one message's result, in one batch with taking it off the list. */
export function settle(db: D1Database, account: string, gid: string, took: Took, now: number): D1PreparedStatement[] {
  const off = db.prepare("DELETE FROM gmail_todo WHERE account = ?1 AND gid = ?2").bind(account, gid);
  if (took.kind === "stored") {
    const { id, kept } = took.outcome;
    const whole = took.whole && kept !== "later";
    return [
      db.prepare("INSERT OR IGNORE INTO gmail_ids (account, gid, msg) VALUES (?1, ?2, ?3)").bind(account, gid, id),
      // ruled mail leaves Gmail's inbox once its Gmail copy is known here, new or had already by another way (RULE-01);
      // a row that waits in pending/ is queued when it is written
      ...(whole ? [queueRuled(db, id, now, true), queueArrived(db, id, now)] : []),
      off,
    ];
  }
  if (took.kind === "doubt") return [db.prepare("INSERT OR IGNORE INTO gmail_doubts (account, gid, at) VALUES (?1, ?2, ?3)").bind(account, gid, took.at), off];
  return [off];
}

/** Takes what is due from one account's list, claimed first so that a run at the same moment leaves it alone. */
async function takeDue(env: GmailEnv, account: string, token: string, now: number, budget: Budget, ask: Ask): Promise<number> {
  const { DB } = env;
  const { results } = await DB.prepare(
    `UPDATE gmail_todo SET next_at = ?2 + ${LEASE}
     WHERE account = ?1 AND gid IN (SELECT gid FROM gmail_todo WHERE account = ?1 AND next_at <= ?2 ORDER BY next_at LIMIT ?3)
     RETURNING gid, tries, first_at`,
  )
    .bind(account, now, Math.min(MESSAGES, Math.floor(budget.requests / 2)))
    .all<{ gid: string; tries: number; first_at: number }>();
  let took = 0;
  let failed = 0;
  for (const row of results) {
    // Two requests for a message; what is not reached keeps its lease and is taken at the next run.
    if (budget.spent || budget.requests < 2) break;
    let t: Took;
    try {
      t = await takeOne(env, account, row.gid, token, now, budget, ask, true);
    } catch (e) {
      // The grant refused stops the account, and the run out of requests stops the run: neither is this message's.
      if (e instanceof GoogleError && (e.how === "refused" || e.code === "budget")) throw e;
      failed++;
      const code = e instanceof GoogleError ? e.code : "store";
      // The first try of a message is its first failure: the five days count from here.
      const first = row.tries === 0 ? now : row.first_at;
      await DB.prepare("UPDATE gmail_todo SET tries = tries + 1, code = ?3, first_at = ?4, next_at = ?5 WHERE account = ?1 AND gid = ?2")
        .bind(account, row.gid, code, first, nextTry(row.tries + 1, first, now))
        .run();
      continue;
    }
    if (t.kind === "wait") {
      await DB.prepare("UPDATE gmail_todo SET next_at = ?3 WHERE account = ?1 AND gid = ?2").bind(account, row.gid, now).run();
      break;
    }
    await DB.batch(settle(DB, account, row.gid, t, now));
    if (t.kind === "stored") took++;
  }
  if (took > 0) await came(DB, "gmail", now, took);
  if (results.length > 0) console.log(JSON.stringify({ event: "gmail-drained", asked: results.length, took, failed }));
  return took;
}

/** The owner's "try again": what waits for them, or one message, is due now and has five more days (GML-02). */
export async function retry(db: D1Database, body: Record<string, unknown>, now: number): Promise<{ ok: true; due: number } | { ok: false; error: string }> {
  const one = typeof body.account === "string" && typeof body.gid === "string";
  if (!one && Object.keys(body).length > 0) return { ok: false, error: "bad-request" };
  const r = one
    ? await db.prepare("UPDATE gmail_todo SET tries = 0, first_at = ?3, next_at = ?3 WHERE account = ?1 AND gid = ?2 AND tries > 0").bind(String(body.account).toLowerCase(), body.gid, now).run()
    : await db.prepare("UPDATE gmail_todo SET tries = 0, first_at = ?1, next_at = ?1 WHERE tries > 0 AND first_at <= ?2").bind(now, now - GIVE_UP).run();
  return { ok: true, due: r.meta.changes ?? 0 };
}

/** What could not be taken: being tried again, or waiting for the owner. Ids and codes, nothing of the message. */
export async function failures(db: D1Database, now: number): Promise<{ account: string; gid: string; tries: number; code: string | null; firstAt: number; nextAt: number | null; listed: boolean }[]> {
  const { results } = await db
    .prepare("SELECT account, gid, tries, code, first_at, next_at FROM gmail_todo INDEXED BY gmail_todo_failed WHERE tries > 0 ORDER BY first_at LIMIT 500")
    .all<{ account: string; gid: string; tries: number; code: string | null; first_at: number; next_at: number }>();
  return results.map((r) => ({
    account: r.account, gid: r.gid, tries: r.tries, code: r.code, firstAt: r.first_at,
    nextAt: r.next_at >= LISTED ? null : r.next_at, listed: now - r.first_at >= GIVE_UP || r.next_at >= LISTED,
  }));
}

/** Gmail's copies that may be mail that left the vault, for the owner (LIFE-08). With its Gmail id, the app can open it
    in Gmail to see what it is. */
export async function doubts(db: D1Database): Promise<{ account: string; gid: string; at: number }[]> {
  return (await db.prepare("SELECT account, gid, at FROM gmail_doubts ORDER BY at DESC LIMIT 500").all<{ account: string; gid: string; at: number }>()).results;
}

/** The owner takes one in: it is fetched now and stored as any new mail, whatever left the vault before. */
export async function takeDoubt(env: GmailEnv, body: Record<string, unknown>, now: number, ask: Ask = askOf(env)): Promise<{ ok: true; id: string } | { ok: false; error: string }> {
  if (typeof body.account !== "string" || typeof body.gid !== "string") return { ok: false, error: "bad-request" };
  const account = body.account.toLowerCase();
  const d = await env.DB.prepare("SELECT d.gid, a.client, a.state FROM gmail_doubts d JOIN gmail_accounts a ON a.address = d.account WHERE d.account = ?1 AND d.gid = ?2")
    .bind(account, body.gid)
    .first<{ gid: string; client: string; state: string }>();
  if (!d) return { ok: false, error: "unknown" };
  if (d.state !== "on") return { ok: false, error: "reconnect" };
  try {
    const budget = new Budget(4);
    const t = await takeOne(env, account, d.gid, await tokenFor(env, { address: account, client: d.client }, budget, ask), now, budget, ask, false);
    if (t.kind !== "stored") return { ok: false, error: t.kind === "skipped" ? "gone" : "later" };
    await env.DB.batch([...settle(env.DB, account, d.gid, t, now), env.DB.prepare("DELETE FROM gmail_doubts WHERE account = ?1 AND gid = ?2").bind(account, d.gid)]);
    return { ok: true, id: t.outcome.id };
  } catch (e) {
    if (e instanceof GoogleError) return { ok: false, error: e.how === "refused" ? "reconnect" : "later" };
    throw e;
  }
}
