// The only changes MailVault makes in Gmail (GML-07): with "Archive in Gmail" on, a message marked done leaves Gmail's
// inbox (GML-08); with the other switch on, so does each message once it is here (GML-14); a message reported as junk
// is marked spam there (JUNK-04); and with "Move to Gmail's Trash what I expire" on as well, what the owner expires
// goes to Gmail's Trash (GML-16). Each is written to gmail_queue in the batch of the act that asks for it, so none is
// lost if the Worker stops, and done from there, at once after the act and again by each tick while Google does not
// answer. What MailVault changed is written down in gmail_did before Google is asked, and taking a change back undoes
// that and nothing else. Many at a time: labels are read in Gmail's HTTP batch, and changed with batchModify (GML-15).
import { accounts, tokenFor, type Account } from "./accounts";
import { askOf, BATCH_MOST, Budget, GoogleError, labelsOf, MODIFY_MOST, relabel, relabelMany, trashMany, type Ask, type GmailEnv } from "./google";
import { LISTED, nextTry } from "./drain";

/** Claimed in one round. A label read costs 5 of Google's units and Gmail allows 15,000 a minute for each account, so
    three rounds of 500 leave room for fetching. */
const AT_ONCE = 500;
const LEASE = 2 * 60_000;
/** Google asked for less: what it refused is asked again after this, and that is not counted as a try. */
const SLOWED_WAIT = 60_000;
/** Rounds one run makes while it holds the lease, and for how long at most (in real time). */
const ROUNDS = 3;
const ROUNDS_FOR = 20_000;
/** Requests one round may make: a token for each account, a few batches, and one by one where a batch was refused. */
const REQUESTS = 200;
/** An account that needs reconnecting keeps its changes until it is reconnected (GML-09). */
const RECONNECT_WAIT = 5 * 60_000;

const UPSERT = `ON CONFLICT (msg, what) DO UPDATE SET want = excluded.want, ver = ver + 1, tries = 0, first_at = excluded.first_at, next_at = excluded.next_at`;
const on = (name: string) => `EXISTS (SELECT 1 FROM prefs WHERE name = '${name}' AND value = 'true')`;

/**
 * In the batch of an act, after its op_items are written: Gmail mail marked done, while the switch is on, is to leave
 * Gmail's inbox; mail marked not done is to come back, if MailVault took it out or was about to. Mail marked before
 * the switch was on is never asked for, so it is never touched. Likewise, with "Move to Gmail's Trash what I expire"
 * and "Archive in Gmail" both on, mail the owner expires is to go to Gmail's Trash, and mail that comes back by Undo or
 * Restore is to come out of it, if MailVault put it there or was about to (GML-16).
 */
export function queueArchive(db: D1Database, op: string): D1PreparedStatement {
  return db
    .prepare(
      `INSERT INTO gmail_queue (msg, what, want, first_at, next_at)
       SELECT i.msg, 'archive', i.a_done IS NOT NULL, o.at, o.at FROM op_items i JOIN ops o ON o.id = i.op
       WHERE i.op = ?1 AND (i.b_done IS NULL) <> (i.a_done IS NULL) AND EXISTS (SELECT 1 FROM gmail_ids g WHERE g.msg = i.msg)
         AND CASE WHEN i.a_done IS NOT NULL THEN ${on("gmail_archive")}
           -- what leaves Gmail's inbox for being here stays out of it, done or not (GML-14)
           ELSE NOT ${on("gmail_arrive")}
             AND (EXISTS (SELECT 1 FROM gmail_did d WHERE d.msg = i.msg AND d.what = 'archive')
               OR EXISTS (SELECT 1 FROM gmail_queue q WHERE q.msg = i.msg AND q.what = 'archive')) END
       UNION ALL
       SELECT i.msg, 'trash', i.a_state = 'expired', o.at, o.at FROM op_items i JOIN ops o ON o.id = i.op
       WHERE i.op = ?1 AND i.b_state IN ('live', 'expired') AND i.a_state IN ('live', 'expired') AND i.b_state <> i.a_state
         AND EXISTS (SELECT 1 FROM gmail_ids g WHERE g.msg = i.msg)
         AND CASE WHEN i.a_state = 'expired' THEN ${on("gmail_trash")} AND ${on("gmail_archive")}
           ELSE EXISTS (SELECT 1 FROM gmail_did d WHERE d.msg = i.msg AND d.what = 'trash')
             OR EXISTS (SELECT 1 FROM gmail_queue q WHERE q.msg = i.msg AND q.what = 'trash') END
       ${UPSERT}`,
    )
    .bind(op);
}

/**
 * In the batch that writes down that a fetched message is here: while that switch is on, it is to leave Gmail's inbox
 * (GML-14). Never for one of which only the headers are here: the rest is in Gmail alone.
 */
export function queueArrived(db: D1Database, msg: string, now: number): D1PreparedStatement {
  return db
    .prepare(
      `INSERT INTO gmail_queue (msg, what, want, first_at, next_at)
       SELECT ?1, 'archive', 1, ?2, ?2 WHERE ${on("gmail_arrive")}
       ${UPSERT}`,
    )
    .bind(msg, now);
}

/**
 * For the junk action, in its own batch (JUNK-04): `spam` true marks these messages spam in Gmail, false takes back what
 * a report did there. Reporting is the owner's act on a message, so no switch is needed (GML-07).
 */
export function queueJunk(db: D1Database, which: string, bind: string, spam: boolean, now: number): D1PreparedStatement {
  return db
    .prepare(
      `INSERT INTO gmail_queue (msg, what, want, first_at, next_at)
       SELECT DISTINCT g.msg, 'spam', ?2, ?3, ?3 FROM gmail_ids g WHERE g.msg IN (${which})
         AND (?2 = 1 OR EXISTS (SELECT 1 FROM gmail_did d WHERE d.msg = g.msg AND d.what = 'spam')
           OR EXISTS (SELECT 1 FROM gmail_queue q WHERE q.msg = g.msg AND q.what = 'spam'))
       ${UPSERT}`,
    )
    .bind(bind, spam ? 1 : 0, now);
}

type What = "archive" | "spam" | "trash";
interface Row {
  msg: string;
  what: What;
  want: number;
  ver: number;
  tries: number;
  first_at: number;
}
interface Did {
  msg: string;
  what: What;
  account: string;
  gid: string;
  state: "sending" | "done";
  inbox: number;
}

/**
 * What became of a claimed row. `made`: changed, and gmail_did says so. `undone`: taken back, and its gmail_did row
 * goes. `left`: nothing to do. `gone`: Gmail has it no more, so nothing to take back either. `wait`: the account needs
 * reconnecting. `slowed`: Google answered 429. `later`: Google's not-now, counted as a try. A row with no outcome was not
 * reached, and keeps the two minutes it was claimed for, uncounted.
 */
type Outcome = "made" | "undone" | "left" | "gone" | "wait" | "slowed" | "later";

/** A change to send, for one message in one account. `inbox`: whether it takes INBOX off, or puts it back. `sent`: it
    was asked before and its answer not heard. */
interface Change {
  row: Row;
  gid: string;
  inbox: boolean;
  sent?: boolean;
}

interface Work {
  account: Account;
  /** Not asked before: its labels are read first. */
  look: Change[];
  make: Change[];
  undo: Change[];
}

interface Session {
  env: GmailEnv;
  ask: Ask;
  now: number;
  out: Map<Row, Outcome>;
  budget: Budget;
  /** Google answered 429: nothing more is read, and no new round. */
  slowed: boolean;
  /** Nothing more is asked of Google in this round. */
  stopped: boolean;
}

/** Makes the changes that are due, unless another run is at it: one run at a time asks Google, so a burst of acts does
    not start a burst of runs. @returns how many were made in Gmail */
export async function mirror(env: GmailEnv, now: number, ask: Ask = askOf(env)): Promise<number> {
  const { DB } = env;
  const holder = crypto.randomUUID();
  const held = await DB.prepare(
    `INSERT INTO leases (name, holder, until) VALUES ('gmail-changes', ?1, ?2 + ${LEASE})
     ON CONFLICT (name) DO UPDATE SET holder = excluded.holder, until = excluded.until WHERE leases.until <= ?2 RETURNING holder`,
  )
    .bind(holder, now)
    .first<{ holder: string }>();
  if (!held) return 0;
  try {
    // A run that found the lease held asked nothing, so what was queued meanwhile is looked for again here before the
    // lease goes, a few rounds at most: a second act's change does not wait for the cron.
    let made = 0;
    const began = Date.now();
    for (let round = 0; round < ROUNDS; round++) {
      const r = await changeSome(env, now, ask);
      made += r.made;
      if (r.asked === 0 || r.slowed || Date.now() - began > ROUNDS_FOR) break;
    }
    return made;
  } finally {
    await DB.prepare("DELETE FROM leases WHERE name = 'gmail-changes' AND holder = ?1").bind(holder).run().catch(() => {});
  }
}

/** One round: the rows due, each account's in a few requests, then what became of each, written in one batch. */
async function changeSome(env: GmailEnv, now: number, ask: Ask): Promise<{ made: number; asked: number; slowed: boolean }> {
  const { DB } = env;
  const { results: rows } = await DB.prepare(
    `UPDATE gmail_queue SET next_at = ?1 + ${LEASE}
     WHERE (msg, what) IN (SELECT msg, what FROM gmail_queue WHERE next_at <= ?1 ORDER BY next_at LIMIT ${AT_ONCE})
     RETURNING msg, what, want, ver, tries, first_at`,
  )
    .bind(now)
    .all<Row>();
  if (rows.length === 0) return { made: 0, asked: 0, slowed: false };
  const [dids, ids] = await DB.batch<Record<string, unknown>>([
    DB.prepare(
      `SELECT d.msg, d.what, d.account, d.gid, d.state, d.inbox FROM json_each(?1) j
       JOIN gmail_did d ON d.msg = json_extract(j.value, '$[0]') AND d.what = json_extract(j.value, '$[1]')`,
    ).bind(JSON.stringify(rows.map((r) => [r.msg, r.what]))),
    DB.prepare("SELECT g.msg, g.account, g.gid FROM gmail_ids g JOIN gmail_accounts a ON a.address = g.account WHERE g.msg IN (SELECT value FROM json_each(?1))").bind(
      JSON.stringify([...new Set(rows.map((r) => r.msg))]),
    ),
  ]);
  const didOf = new Map((dids!.results as unknown as Did[]).map((d) => [`${d.msg} ${d.what}`, d]));
  const where = new Map<string, { account: string; gid: string }[]>();
  for (const g of ids!.results as unknown as { msg: string; account: string; gid: string }[]) where.set(g.msg, [...(where.get(g.msg) ?? []), g]);
  const connected = new Map((await accounts(DB)).map((a) => [a.address, a]));

  const out = new Map<Row, Outcome>();
  const work = new Map<string, Work>();
  const of = (a: Account) => {
    if (!work.has(a.address)) work.set(a.address, { account: a, look: [], make: [], undo: [] });
    return work.get(a.address)!;
  };
  for (const row of rows) {
    const did = didOf.get(`${row.msg} ${row.what}`);
    if (row.want === 0) {
      const a = did && connected.get(did.account);
      // Nothing was done, or its account is gone and with it what could be taken back.
      if (!did) out.set(row, "left");
      else if (!a) out.set(row, "undone");
      else if (a.state !== "on") out.set(row, "wait");
      else of(a).undo.push({ row, gid: did.gid, inbox: did.inbox === 1 });
    } else if (did?.state === "done") out.set(row, "left");
    else if (did) {
      // Asked before and the answer not heard: asked again, the same, without looking first.
      const a = connected.get(did.account);
      if (!a) out.set(row, "left");
      else if (a.state !== "on") out.set(row, "wait");
      else of(a).make.push({ row, gid: did.gid, inbox: did.inbox === 1, sent: true });
    } else {
      // In two connected accounts, which one the owner meant is not the vault's to guess: left alone in both (GML-08).
      const here = where.get(row.msg) ?? [];
      const a = here.length === 1 ? connected.get(here[0]!.account) : undefined;
      if (!a) out.set(row, "left");
      else if (a.state !== "on") out.set(row, "wait");
      else of(a).look.push({ row, gid: here[0]!.gid, inbox: false });
    }
  }

  const s: Session = { env, ask, now, out, budget: new Budget(REQUESTS), slowed: false, stopped: false };
  for (const w of work.values()) {
    if (s.stopped) break;
    await account(s, w);
  }
  await settle(DB, rows, out, now);
  const count = (...o: Outcome[]) => [...out.values()].filter((x) => o.includes(x)).length;
  console.log(JSON.stringify({ event: "gmail-mirrored", asked: rows.length, made: count("made", "undone"), later: count("later", "slowed") }));
  return { made: count("made", "undone"), asked: rows.length, slowed: s.slowed };
}

const chunks = <T>(xs: T[], n: number): T[][] => Array.from({ length: Math.ceil(xs.length / n) }, (_, i) => xs.slice(i * n, i * n + n));

/** What went wrong for these rows. A 429 or a spent budget stops the round; the rest is each row's own. */
function failed(s: Session, changes: Change[], e: unknown): void {
  if (!(e instanceof GoogleError)) throw e;
  if (e.code === "budget") {
    s.stopped = true;
    return;
  }
  if (e.code === "http_429") s.slowed = s.stopped = true;
  for (const c of changes) s.out.set(c.row, e.how === "gone" ? "gone" : e.how === "refused" ? "wait" : e.code === "http_429" ? "slowed" : "later");
}

async function account(s: Session, w: Work): Promise<void> {
  let token: string;
  try {
    token = await tokenFor(s.env, w.account, s.budget, s.ask);
  } catch (e) {
    failed(s, [...w.look, ...w.make, ...w.undo], e);
    return;
  }

  // Each message's labels first, a hundred to a request. Only what is in Gmail's inbox is taken out of it; nothing in
  // Trash or Spam is touched; and an undo never adds INBOX to what did not have it.
  for (const part of chunks(w.look, BATCH_MOST)) {
    if (s.stopped || s.slowed) break;
    let labels: Awaited<ReturnType<typeof labelsOf>>;
    try {
      labels = await labelsOf(s.ask, token, part.map((c) => c.gid), s.budget);
    } catch (e) {
      failed(s, part, e);
      continue;
    }
    part.forEach((c, i) => {
      const l = labels[i]!;
      if (l instanceof GoogleError) {
        // One part refused for asking too much: it waits a minute, nothing more is read, and what was read is changed.
        if (l.code === "http_429") {
          s.out.set(c.row, "slowed");
          s.slowed = true;
        } else failed(s, [c], l);
        return;
      }
      const inbox = l.includes("INBOX");
      if (l.includes("TRASH") || l.includes("SPAM") || (c.row.what === "archive" && !inbox)) s.out.set(c.row, "left");
      else w.make.push({ ...c, inbox });
    });
  }
  if (s.stopped) return;
  // Mail archived in this round is not put back in the inbox when it comes out of the Trash.
  const archiving = new Set(w.make.filter((c) => c.row.what === "archive").map((c) => c.row.msg));
  for (const c of w.make) if (c.row.what === "trash" && !c.sent && archiving.has(c.row.msg)) c.inbox = false;

  // What is to be done is written down before Google is asked, so that an answer that is lost still counts.
  const fresh = w.make.filter((c) => !c.sent);
  if (fresh.length > 0) {
    await s.env.DB.prepare(
      `INSERT OR REPLACE INTO gmail_did (msg, what, account, gid, state, inbox, at)
       SELECT json_extract(value, '$[0]'), json_extract(value, '$[1]'), ?2, json_extract(value, '$[2]'), 'sending', json_extract(value, '$[3]'), ?3 FROM json_each(?1)`,
    )
      .bind(JSON.stringify(fresh.map((c) => [c.row.msg, c.row.what, c.gid, c.inbox ? 1 : 0])), w.account.address, s.now)
      .run();
  }
  const kind = (cs: Change[], what: What, inbox?: boolean) => cs.filter((c) => c.row.what === what && (inbox === undefined || c.inbox === inbox));

  await modify(s, token, kind(w.make, "archive"), { remove: ["INBOX"] }, "made");
  await modify(s, token, kind(w.make, "spam", true), { add: ["SPAM"], remove: ["INBOX"] }, "made");
  await modify(s, token, kind(w.make, "spam", false), { add: ["SPAM"] }, "made");
  await trash(s, token, kind(w.make, "trash"), false);
  await modify(s, token, kind(w.undo, "archive"), { add: ["INBOX"] }, "undone");
  await modify(s, token, kind(w.undo, "spam", true), { remove: ["SPAM"], add: ["INBOX"] }, "undone");
  await modify(s, token, kind(w.undo, "spam", false), { remove: ["SPAM"] }, "undone");
  // Out of the Trash, then back to the inbox only if it was there.
  const back = await trash(s, token, kind(w.undo, "trash"), true);
  await modify(s, token, back.filter((c) => c.inbox), { add: ["INBOX"] }, "undone");
  for (const c of back) if (!c.inbox) s.out.set(c.row, "undone");
}

/** batchModify, up to 1000 at a time. One that Gmail refuses as a whole, as it may for a single id it no longer has, is
    asked again a message at a time. */
async function modify(s: Session, token: string, cs: Change[], change: { add?: string[]; remove?: string[] }, done: Outcome): Promise<void> {
  for (const part of chunks(cs, MODIFY_MOST)) {
    if (s.stopped) return;
    try {
      await relabelMany(s.ask, token, part.map((c) => c.gid), change, s.budget);
      for (const c of part) s.out.set(c.row, done);
    } catch (e) {
      if (!(e instanceof GoogleError) || !(e.how === "gone" || e.code === "http_400")) {
        failed(s, part, e);
        continue;
      }
      for (const c of part) {
        if (s.stopped) return;
        try {
          await relabel(s.ask, token, c.gid, change, s.budget);
          s.out.set(c.row, done);
        } catch (e) {
          failed(s, [c], e);
        }
      }
    }
  }
}

/** To Gmail's Trash, or out of it, a hundred to a request. @returns what came out, when `back` */
async function trash(s: Session, token: string, cs: Change[], back: boolean): Promise<Change[]> {
  const moved: Change[] = [];
  for (const part of chunks(cs, BATCH_MOST)) {
    if (s.stopped) break;
    let answers: Awaited<ReturnType<typeof trashMany>>;
    try {
      answers = await trashMany(s.ask, token, part.map((c) => c.gid), back, s.budget);
    } catch (e) {
      failed(s, part, e);
      continue;
    }
    part.forEach((c, i) => {
      const a = answers[i]!;
      if (a instanceof GoogleError) failed(s, [c], a);
      else if (back) moved.push(c);
      else s.out.set(c.row, "made");
    });
  }
  return moved;
}

/** What became of each row, in one batch. A row whose version moved on was asked again meanwhile, and is left as it is. */
async function settle(db: D1Database, rows: Row[], out: Map<Row, Outcome>, now: number): Promise<void> {
  const keyed = (...o: Outcome[]) => JSON.stringify(rows.filter((r) => o.includes(out.get(r)!)).map((r) => [r.msg, r.what, r.ver]));
  const KEYS = `SELECT json_extract(value, '$[0]') AS m, json_extract(value, '$[1]') AS w, json_extract(value, '$[2]') AS v FROM json_each(?1)`;
  const again = rows.flatMap((r) => {
    const o = out.get(r);
    if (o === "wait") return [[r.msg, r.what, r.ver, now + RECONNECT_WAIT, 0, r.first_at]];
    if (o === "slowed") return [[r.msg, r.what, r.ver, now + SLOWED_WAIT, 0, r.first_at]];
    if (o !== "later") return [];
    const first = r.tries === 0 ? now : r.first_at;
    return [[r.msg, r.what, r.ver, nextTry(r.tries + 1, first, now), 1, first]];
  });
  await db.batch([
    db.prepare(`UPDATE gmail_did SET state = 'done' WHERE (msg, what) IN (SELECT m, w FROM (${KEYS}))`).bind(keyed("made")),
    db.prepare(`DELETE FROM gmail_did WHERE (msg, what) IN (SELECT m, w FROM (${KEYS}))`).bind(keyed("undone", "gone")),
    db.prepare(`DELETE FROM gmail_queue WHERE (msg, what, ver) IN (${KEYS})`).bind(keyed("made", "undone", "left", "gone")),
    db
      .prepare(
        `UPDATE gmail_queue SET next_at = j.n, tries = tries + j.t, first_at = j.f
         FROM (SELECT json_extract(value, '$[0]') AS m, json_extract(value, '$[1]') AS w, json_extract(value, '$[2]') AS v,
           json_extract(value, '$[3]') AS n, json_extract(value, '$[4]') AS t, json_extract(value, '$[5]') AS f FROM json_each(?1)) AS j
         WHERE gmail_queue.msg = j.m AND gmail_queue.what = j.w AND gmail_queue.ver = j.v`,
      )
      .bind(JSON.stringify(again)),
  ]);
}

/** Changes that Google has not taken for five days, for health. */
export async function stuck(db: D1Database): Promise<number> {
  return (await db.prepare("SELECT count(*) AS n FROM gmail_queue WHERE next_at >= ?1").bind(LISTED).first<{ n: number }>())?.n ?? 0;
}
