// Every way into the vault, in one table, with who may use each. Cloudflare Access has already let the caller through
// (src/access.ts); this is the second check, by the credential that each device and assistant has of its own. A route
// that is not in the table does not exist, and one whose row does not name the caller refuses (CLI-02).
import type { Identity } from "./access";
import {
  addAssistant, addDevice, beginSession, callerOf, epochNow, isSetUp, keysOf, leave, listHolders, prove, recipe, replace, revoke, setUp, type Ability, type Caller, type Refused,
} from "./keys/holders";
import { connect, disconnect, finishReconnect, health, startReconnect } from "./gmail/accounts";
import { doubts, failures, retry, takeDoubt } from "./gmail/drain";
import { mirror, stuck } from "./gmail/mirror";
import { act, did, isOpId, readAct, sweepCount } from "./ops/act";
import { objectKey, type Stores } from "./store/ingest";
import { readPrefs, writePrefs } from "./store/prefs";
import { account, bring, movedSoFar } from "./move";
import { drafts, drop, dropFile, getFile, putFile, save } from "./send/drafts";
import { mayStart, send, senders, settleOne } from "./send/send";
import { boxes, boxPage, moveSome, setBox } from "./sort/boxes";
import { caughtBy, knowMany, rule, rulings, RULINGS_PAGE } from "./sort/senders";
import { judge } from "./sort/verdicts";
import { keepList, leave as leaveList, lists, opened } from "./sort/lists";
import { setSplit, splits } from "./sort/splits";
import { returnRuled, ruledBy, rules, RULED_PAGE, RULES_PAGE, setRule } from "./sort/rules";
import { health as healthOf } from "./health";
import { tell } from "./notify/devices";
import { send as notify } from "./notify/apple";
import { answer, aside, asked, decide, fetchAnswer, make, stateOf, waiting } from "./ask/asks";
import { counts, page } from "./sync/lists";
import { newest, PAGE, since, these } from "./sync/log";
import { cards, index, pieceKey, tidy } from "./search/pieces";

export function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });
}

/**
 * `person`: the owner's own sign-in, with no credential yet: setting up, and giving the passphrase.
 * `owner`: one of the owner's devices. An ability: the owner's devices, and an assistant that was given it.
 * `any`: any device or assistant.
 */
export type Who = "person" | "owner" | "any" | Ability;

interface Asked {
  env: Stores;
  db: D1Database;
  request: Request;
  url: URL;
  now: number;
  /** What the path's {id} was. */
  id: string;
  body: Record<string, unknown>;
  caller: Caller;
  /** The owner's address at the sign-in, on a `person` route. */
  person: string;
  /** Work that goes on after the answer, such as telling Gmail of a mark (HLT-06). */
  after: (work: () => Promise<unknown>) => void;
}

interface Route {
  method: "GET" | "POST";
  path: string;
  who: Who;
  /** Its body is not JSON but is read as it comes. */
  raw?: true;
  run: (a: Asked) => Promise<Response>;
}

const STATUS: Record<string, number> = {
  "bad-request": 400, "not-set-up": 409, "already-set-up": 409, raced: 409, "op-reused": 409, "count-changed": 409, wrong: 403, "not-yours": 403, unknown: 404, "unknown-op": 404, wait: 429, "not-allowed": 403,
  // Gmail's: Google refused the code or the grant, or did not answer; the account signed in is not the one asked for.
  refused: 422, scope: 422, later: 503, "wrong-account": 409, reconnect: 409, gone: 404, "not-configured": 409,
  // Writing: src/send.
  undescribed: 400, changed: 409, already: 409, "too-large": 413, "cannot-send-as": 403, "file-missing": 409, shared: 409, own: 409, "not-mine": 409, "too-many": 409, "too-many-today": 429, unavailable: 503,
};
const said = (r: object & ({ ok: true } | { ok: false; error: string })): Response => json(r, r.ok ? 200 : (STATUS[r.error] ?? 400));

/** The device's own credential. Not `Authorization`: that one is Cloudflare Access's, for the owner's sign-in. */
const CREDENTIAL = "x-mailvault-credential";

/** What an act needs first: the passphrase or the kit. */
async function proved(a: Asked, then: (holder: string) => Promise<Response>): Promise<Response> {
  const p = await prove(a.db, a.body.by, a.body.proof, a.now);
  return p.ok ? then(p.id) : said(p as Refused);
}

/** The keys locked to the passphrase or the kit, and, when `session` is given, ten minutes as the owner. */
async function unlocked(a: Asked, holder: string): Promise<Response> {
  let until: number | undefined;
  if (a.body.session !== undefined) {
    const s = await beginSession(a.db, holder, a.body.session, a.now);
    if (!s.ok) return said(s);
    until = s.until;
  }
  return json({ ok: true, holder, keys: await keysOf(a.db, holder), ...(until ? { until } : {}) });
}

const whole = (s: string | null): number => (s !== null && /^\d{1,15}$/.test(s) ? Number(s) : NaN);

export const ROUTES: Route[] = [
  // The address the owner signed in with is told back to them: setup looks at where its codes would go (KEY-03).
  { method: "GET", path: "/api/vault", who: "person", run: async (a) => json({ ok: true, setUp: await isSetUp(a.db), signIn: a.person }) },
  { method: "POST", path: "/api/setup", who: "person", run: async (a) => said(await setUp(a.db, a.body, a.now)) },
  { method: "GET", path: "/api/recipe", who: "person", run: async (a) => said(await recipe(a.db)) },
  { method: "POST", path: "/api/unlock", who: "person", run: (a) => proved(a, (holder) => unlocked(a, holder)) },
  { method: "POST", path: "/api/devices", who: "person", run: (a) => proved(a, async () => said(await addDevice(a.db, a.body, a.now))) },
  { method: "POST", path: "/api/replace", who: "person", run: (a) => proved(a, async () => said(await replace(a.db, a.body, a.now))) },
  // To lock a new key to everyone who remains, whoever proved the passphrase must know who they are.
  { method: "POST", path: "/api/holders", who: "person", run: (a) => proved(a, async () => json({ ok: true, ...(await listHolders(a.db)) })) },

  { method: "GET", path: "/api/me", who: "any", run: async (a) => json({ ok: true, ...a.caller }) },
  // The key to seal a draft to, for an assistant that can write and not read.
  { method: "GET", path: "/api/epoch", who: "draft", run: async (a) => json({ ok: true, ...(await epochNow(a.db)) }) },
  {
    method: "GET",
    path: "/api/did",
    who: "owner",
    run: async (a) => {
      const who = a.url.searchParams.get("who") ?? "";
      // with what it asked to read, and what became of each request (CLI-26)
      return /^[0-9a-f]{32}$/.test(who) ? json({ ok: true, did: await did(a.db, who), asked: await asked(a.db, who, a.now) }) : json({ ok: false, error: "bad-request" }, 400);
    },
  },
  { method: "GET", path: "/api/keys", who: "read", run: async (a) => json({ ok: true, keys: await keysOf(a.db, a.caller.id) }) },
  { method: "GET", path: "/api/holders", who: "owner", run: async (a) => json({ ok: true, ...(await listHolders(a.db)) }) },
  { method: "POST", path: "/api/assistants", who: "owner", run: async (a) => said(await addAssistant(a.db, a.caller.id, a.body, a.now)) },
  { method: "POST", path: "/api/revoke", who: "owner", run: async (a) => said(await revoke(a.db, a.body, a.now)) },

  // An assistant that asks (docs/VAULT.md, "Asking"): it holds no key, and reads only what a device answered it
  // (CLI-19). What it seals its request to is public.
  { method: "GET", path: "/api/asks/key", who: "ask", run: async (a) => json({ ok: true, ...(await epochNow(a.db)) }) },
  {
    method: "POST",
    path: "/api/asks",
    who: "ask",
    run: async (a) => {
      const made = await make(a.db, a.caller, a.body, a.now);
      if (made.ok && made.told) a.after(() => notify(a.env, a.now));
      return made.ok ? json({ ok: true, id: made.id, until: made.until }) : said(made);
    },
  },
  {
    method: "GET",
    path: "/api/asks/{id}",
    who: "ask",
    run: async (a) => {
      const s = await stateOf(a.db, a.caller, a.id, a.now);
      if (s.ok && s.told) a.after(() => notify(a.env, a.now));
      return s.ok ? json({ ok: true, state: s.state, until: s.until }) : said(s);
    },
  },
  { method: "GET", path: "/api/answers/{id}", who: "ask", run: async (a) => (await fetchAnswer(a.env, a.caller, a.id, a.now)) ?? json({ ok: false, error: "gone" }, 404) },
  // The owner's devices: what waits (?front=1: this one is in use, CLI-23), allowing or denying, and the answer.
  {
    method: "GET",
    path: "/api/asks",
    who: "owner",
    run: async (a) => {
      const front = a.url.searchParams.get("front");
      if (front === "0") await aside(a.db, a.caller.id);
      return json({ ok: true, now: a.now, asks: await waiting(a.db, a.caller.id, front === "1", a.now) });
    },
  },
  { method: "POST", path: "/api/asks/decide", who: "owner", run: async (a) => said(await decide(a.db, a.caller.id, a.body, a.now)) },
  { method: "POST", path: "/api/answers", who: "owner", raw: true, run: async (a) => said(await answer(a.env, a.caller.id, a.url.searchParams.get("id"), a.request.body, Number(a.request.headers.get("content-length") ?? 0), a.now)) },

  // The move from v1. Its own credential can do this and nothing else.
  { method: "GET", path: "/api/import", who: "import", run: async (a) => json({ ok: true, ...(await epochNow(a.db)), ...(await movedSoFar(a.db, a.url.searchParams.get("after") ?? "")) }) },
  { method: "GET", path: "/api/import/account", who: "import", run: async (a) => json({ ok: true, account: await account(a.db) }) },
  { method: "POST", path: "/api/import", who: "import", raw: true, run: async (a) => said(await bring(a.env, a.request, a.now)) },
  { method: "POST", path: "/api/import/end", who: "import", run: async (a) => said(await leave(a.db, a.caller.id)) },

  // In words it is the device's; here are codes, numbers and times (HLT-01 to HLT-04).
  { method: "GET", path: "/api/health", who: "read", run: async (a) => json({ ok: true, ...(await healthOf(a.db, a.now)) }) },
  { method: "POST", path: "/api/notify", who: "owner", run: async (a) => said(await tell(a.db, a.caller.id, a.body, a.now)) },

  { method: "GET", path: "/api/prefs", who: "owner", run: async (a) => json({ ok: true, ...(await readPrefs(a.db)) }) },
  {
    method: "POST",
    path: "/api/prefs",
    who: "owner",
    run: async (a) => ((await writePrefs(a.db, a.body)) ? json({ ok: true, ...(await readPrefs(a.db)) }) : json({ ok: false, error: "bad-request" }, 400)),
  },

  { method: "GET", path: "/api/mail", who: "read", run: async (a) => json({ ok: true, ...(await newest(a.db, whole(a.url.searchParams.get("limit")))) }) },
  {
    method: "GET",
    path: "/api/log",
    who: "read",
    run: async (a) => {
      const after = whole(a.url.searchParams.get("after"));
      if (Number.isNaN(after)) return json({ ok: false, error: "bad-request" }, 400);
      return json({ ok: true, ...(await since(a.db, after, whole(a.url.searchParams.get("limit")) || PAGE)) });
    },
  },
  { method: "GET", path: "/api/counts", who: "read", run: async (a) => json({ ok: true, ...(await counts(a.db, a.now)) }) },
  {
    method: "GET",
    path: "/api/list",
    who: "read",
    run: async (a) => {
      const q = a.url.searchParams;
      const p = q.get("name") === "box"
        ? await boxPage(a.db, q.get("address") ?? "", q.get("after"), whole(q.get("limit")))
        : await page(a.db, q.get("name") ?? "", q.get("after"), whole(q.get("limit")), a.now);
      return p ? json({ ok: true, ...p }) : json({ ok: false, error: "bad-request" }, 400);
    },
  },
  {
    method: "GET",
    path: "/api/sweep",
    who: "act",
    run: async (a) => {
      const asOf = whole(a.url.searchParams.get("asOf"));
      return Number.isNaN(asOf) ? json({ ok: false, error: "bad-request" }, 400) : json({ ok: true, ...(await sweepCount(a.db, asOf, a.now, a.url.searchParams.get("box")?.toLowerCase())) });
    },
  },
  { method: "GET", path: "/api/mail/{id}", who: "read", run: object },
  {
    method: "POST",
    path: "/api/ops",
    who: "act",
    run: async (a) => {
      const wanted = readAct(a.body.do, a.now);
      if (!wanted || typeof a.body.op !== "string" || !isOpId(a.body.op)) return json({ ok: false, error: "bad-request" }, 400);
      const done = await act(a.db, { id: a.caller.id, assistant: a.caller.kind === "assistant" }, a.body.op, wanted, a.now);
      // A mark that Gmail is to follow is made there within moments, after the answer (GML-08).
      if (done.ok && done.changed.length > 0) a.after(() => mirror(a.env, a.now).catch(() => console.log(JSON.stringify({ event: "gmail-mirror-failed" }))));
      return said(done);
    },
  },

  // Senders and boxes (docs/VAULT.md, "Junk, blocks and boxes"). No assistant sees whom the owner blocked (CLI-03).
  // In pages, newest first; without `after` the first page, as before there were pages
  {
    method: "GET",
    path: "/api/rulings",
    who: "owner",
    run: async (a) => {
      const q = a.url.searchParams;
      const limit = q.get("limit") === null ? RULINGS_PAGE : whole(q.get("limit"));
      const p = Number.isNaN(limit) ? null : await rulings(a.db, q.get("after"), limit);
      return p ? json({ ok: true, ...p }) : json({ ok: false, error: "bad-request" }, 400);
    },
  },
  // what a device judged each message to be, for every device to show alike (JUNK-01)
  { method: "POST", path: "/api/verdicts", who: "owner", run: async (a) => said(await judge(a.db, a.body)) },
  { method: "POST", path: "/api/rulings", who: "owner", run: async (a) => said(await rule(a.env, a.body, a.now)) },
  { method: "POST", path: "/api/known", who: "owner", run: async (a) => said(await knowMany(a.env, a.body, a.now)) },
  // lists: leaving one with a tap, and those never opened (UNS-02, UNS-05, UNS-07)
  { method: "POST", path: "/api/leave", who: "owner", run: async (a) => said(await leaveList(a.env, a.body, a.now)) },
  { method: "POST", path: "/api/seen", who: "owner", run: async (a) => (typeof a.body.id === "string" && /^[0-9a-f]{32}$/.test(a.body.id) ? (await opened(a.db, a.body.id).run(), said({ ok: true })) : said({ ok: false, error: "bad-request" })) },
  // only what came since lists were counted, at most 500 of them, and what came of each one-tap request (UNS-09)
  { method: "GET", path: "/api/lists", who: "owner", run: async (a) => json({ ok: true, ...(await lists(a.db, a.now)) }) },
  { method: "POST", path: "/api/lists", who: "owner", run: async (a) => said(await keepList(a.db, a.body, a.now)) },
  {
    method: "GET",
    path: "/api/caught/{id}",
    who: "owner",
    run: async (a) => json({ ok: true, items: await caughtBy(a.db, a.id) }),
  },
  // Rules for future mail (docs/VAULT.md, "Rules"). Like rulings, the owner's alone (RULE-03, CLI-03).
  {
    method: "GET",
    path: "/api/rules",
    who: "owner",
    run: async (a) => {
      const q = a.url.searchParams;
      const limit = q.get("limit") === null ? RULES_PAGE : whole(q.get("limit"));
      // ?caught=no: without what each caught, for a sync (RULE-04)
      const p = Number.isNaN(limit) ? null : await rules(a.db, q.get("after"), limit, q.get("caught") !== "no");
      return p ? json({ ok: true, ...p }) : json({ ok: false, error: "bad-request" }, 400);
    },
  },
  { method: "POST", path: "/api/rules", who: "owner", run: async (a) => said(await setRule(a.env, a.body, a.now)) },
  {
    method: "GET",
    path: "/api/ruled/{id}",
    who: "owner",
    run: async (a) => {
      const q = a.url.searchParams;
      const limit = q.get("limit") === null ? RULED_PAGE : whole(q.get("limit"));
      const p = Number.isNaN(limit) ? null : await ruledBy(a.db, a.id, q.get("after"), limit);
      return p ? json({ ok: true, ...p }) : json({ ok: false, error: "bad-request" }, 400);
    },
  },
  // "Return them": an operation, so that every device sees it and Undo takes it back (RULE-03)
  {
    method: "POST",
    path: "/api/ruled/return",
    who: "owner",
    run: async (a) => {
      const done = await returnRuled(a.db, { id: a.caller.id, assistant: false }, a.body, a.now);
      if (done.ok && done.changed.length > 0) a.after(() => mirror(a.env, a.now).catch(() => console.log(JSON.stringify({ event: "gmail-mirror-failed" }))));
      return said(done);
    },
  },
  // searches pinned beside the Inbox, sealed by the device that pinned them (SPL-01, SPL-03)
  { method: "GET", path: "/api/splits", who: "owner", run: async (a) => json({ ok: true, splits: await splits(a.db) }) },
  { method: "POST", path: "/api/splits", who: "owner", run: async (a) => said(await setSplit(a.db, a.body, a.now)) },
  { method: "GET", path: "/api/boxes", who: "read", run: async (a) => json({ ok: true, boxes: await boxes(a.db) }) },
  {
    method: "POST",
    path: "/api/boxes",
    who: "act",
    run: async (a) => {
      const r = await setBox(a.db, a.body, a.now, a.caller.kind === "device");
      if (r.ok && r.working) a.after(async () => {
        while (await moveSome(a.db));
      });
      return said(r);
    },
  },
  // Every message about the same event as this one: later versions, and a cancellation (CAL-01).
  {
    method: "GET",
    path: "/api/events/{id}",
    who: "read",
    run: async (a) => {
      const { results } = await a.db.prepare("SELECT DISTINCT o.msg FROM events e CROSS JOIN events o ON o.mark = e.mark WHERE e.msg = ?1 LIMIT 100").bind(a.id).all<{ msg: string }>();
      return json({ ok: true, items: await these(a.db, results.map((r) => r.msg)) });
    },
  },

  // Search is a device's own work: here are only the sealed words it looks through, and the rows of what it found.
  { method: "GET", path: "/api/index", who: "read", run: async (a) => json({ ok: true, ...(await index(a.db)) }) },
  {
    method: "GET",
    path: "/api/cards",
    who: "read",
    run: async (a) => {
      const p = await cards(a.db, a.url.searchParams.get("after"));
      return p ? json({ ok: true, ...p }) : json({ ok: false, error: "bad-request" }, 400);
    },
  },
  {
    method: "GET",
    path: "/api/pieces/{id}",
    who: "read",
    run: async (a) => {
      const o = await a.env.MAIL.get(pieceKey(a.id));
      return o ? new Response(o.body, { headers: { "content-type": "application/octet-stream", "cache-control": "no-store", "content-length": String(o.size) } }) : json({ ok: false, error: "unknown" }, 404);
    },
  },
  { method: "POST", path: "/api/pieces", who: "owner", raw: true, run: async (a) => said(await tidy(a.env, a.request.body, Number(a.request.headers.get("content-length") ?? 0), a.now)) },
  {
    method: "POST",
    path: "/api/rows",
    who: "read",
    run: async (a) => {
      const ids = a.body.ids;
      if (!Array.isArray(ids) || ids.length > 200 || !ids.every((i) => typeof i === "string" && /^[0-9a-f]{32}$/.test(i))) return json({ ok: false, error: "bad-request" }, 400);
      if (a.body.expired !== undefined && typeof a.body.expired !== "boolean") return json({ ok: false, error: "bad-request" }, 400);
      if (a.body.marks !== undefined && typeof a.body.marks !== "boolean") return json({ ok: false, error: "bad-request" }, 400);
      return json({ ok: true, items: await these(a.db, [...new Set(ids as string[])], a.body.expired === true, a.body.marks === true) });
    },
  },

  // Writing (docs/VAULT.md, "Drafts and sending"). Only the owner sends (CLI-06).
  { method: "GET", path: "/api/drafts", who: "read", run: async (a) => json({ ok: true, drafts: await drafts(a.db) }) },
  { method: "POST", path: "/api/drafts", who: "draft", run: async (a) => said(await save(a.env, a.caller, a.body, a.now)) },
  { method: "POST", path: "/api/drafts/drop", who: "draft", run: async (a) => said(await drop(a.env, a.caller, a.body, a.now)) },
  { method: "GET", path: "/api/files", who: "read", run: async (a) => (await getFile(a.env, a.url.searchParams)) ?? json({ ok: false, error: "unknown" }, 404) },
  { method: "POST", path: "/api/files", who: "draft", raw: true, run: async (a) => said(await putFile(a.env, a.caller, a.url.searchParams, a.request.body)) },
  { method: "POST", path: "/api/files/drop", who: "draft", run: async (a) => said(await dropFile(a.env, a.caller, a.body)) },
  { method: "GET", path: "/api/senders", who: "owner", run: async (a) => json({ ok: true, ...(await senders(a.env)) }) },
  { method: "POST", path: "/api/senders", who: "owner", run: async (a) => said(await mayStart(a.db, a.body)) },
  { method: "POST", path: "/api/send", who: "owner", run: async (a) => said(await send(a.env, a.body, a.now)) },
  { method: "POST", path: "/api/send/settle", who: "owner", run: async (a) => said(await settleOne(a.env, a.body, a.now)) },

  // Gmail (docs/VAULT.md, "Gmail"). The credential goes in and never comes out (SEAL-08).
  { method: "GET", path: "/api/gmail", who: "owner", run: async (a) => json({ ok: true, accounts: await health(a.db, a.now), changesStuck: await stuck(a.db) }) },
  { method: "POST", path: "/api/gmail/connect", who: "owner", run: async (a) => said(await connect(a.env, a.body, a.now)) },
  { method: "POST", path: "/api/gmail/disconnect", who: "owner", run: async (a) => said(await disconnect(a.env, a.body)) },
  { method: "POST", path: "/api/gmail/reconnect", who: "owner", run: async (a) => said(await startReconnect(a.env, a.body, a.now)) },
  { method: "POST", path: "/api/gmail/reconnected", who: "owner", run: async (a) => said(await finishReconnect(a.env, a.body, a.now)) },
  { method: "GET", path: "/api/gmail/failures", who: "owner", run: async (a) => json({ ok: true, failures: await failures(a.db, a.now) }) },
  { method: "POST", path: "/api/gmail/retry", who: "owner", run: async (a) => said(await retry(a.db, a.body, a.now)) },
  { method: "GET", path: "/api/gmail/doubts", who: "owner", run: async (a) => json({ ok: true, doubts: await doubts(a.db) }) },
  { method: "POST", path: "/api/gmail/take", who: "owner", run: async (a) => said(await takeDoubt(a.env, a.body, a.now)) },
];

/** A message's sealed object, whole or the bytes a Range asks for. */
async function object(a: Asked): Promise<Response> {
  // Its row decides, not the bucket: what is being erased is already gone.
  const row = await a.db.prepare("SELECT state FROM messages WHERE id = ?1").bind(a.id).first<{ state: string }>();
  if (!row || (row.state !== "live" && row.state !== "expired")) return json({ ok: false, error: "unknown" }, 404);
  // the owner opened it, which a judge's look is not: its list was read (UNS-07)
  if (a.url.searchParams.get("seen") === "1" && a.caller.kind === "device" && !a.request.headers.get("range")) await opened(a.db, a.id).run();
  const range = /^bytes=(\d{1,12})-(\d{0,12})$/.exec(a.request.headers.get("range") ?? "");
  const from = range ? Number(range[1]) : 0;
  if (range?.[2] && Number(range[2]) < from) return json({ ok: false, error: "bad-request" }, 400);
  let got: R2ObjectBody | null;
  try {
    got = await a.env.MAIL.get(objectKey(a.id), range ? { range: { offset: from, ...(range[2] ? { length: Number(range[2]) - from + 1 } : {}) } } : {});
  } catch {
    const head = await a.env.MAIL.head(objectKey(a.id));
    return head && from >= head.size
      ? new Response(null, { status: 416, headers: { "content-range": `bytes */${head.size}` } })
      : json({ ok: false, error: "unavailable" }, 503);
  }
  if (!got) return json({ ok: false, error: "unknown" }, 404);
  const length = range ? Math.min(got.size - from, range[2] ? Number(range[2]) - from + 1 : Infinity) : got.size;
  return new Response(got.body, {
    status: range ? 206 : 200,
    headers: {
      "content-type": "application/octet-stream",
      "cache-control": "no-store",
      "content-length": String(length),
      etag: got.httpEtag,
      ...(range ? { "content-range": `bytes ${from}-${from + length - 1}/${got.size}` } : {}),
    },
  });
}

/** The largest request: five hundred ids, or the keys of a vault with many epochs. */
const LARGEST = 1024 * 1024;

async function bodyOf(request: Request): Promise<Record<string, unknown> | null> {
  if (Number(request.headers.get("content-length") ?? 0) > LARGEST) return null;
  const text = await request.text();
  if (text.length > LARGEST) return null;
  try {
    const v: unknown = JSON.parse(text);
    return v !== null && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : null;
  } catch {
    return null;
  }
}

export async function api(request: Request, url: URL, env: Stores, identity: Identity, now: number, after: (work: () => Promise<unknown>) => void = () => {}): Promise<Response> {
  let id = "";
  const route = ROUTES.find((r) => {
    if (r.method !== request.method) return false;
    if (!r.path.endsWith("/{id}")) return r.path === url.pathname;
    const start = r.path.slice(0, -4);
    const rest = url.pathname.startsWith(start) ? url.pathname.slice(start.length) : "";
    if (!/^[0-9a-f]{32}$/.test(rest)) return false;
    id = rest;
    return true;
  });
  try {
    let caller: Caller = { id: "", kind: "device", abilities: [] };
    if (route?.who === "person") {
      // An assistant's service token passes Access too, and is not the owner.
      if (identity.kind !== "person") return json({ ok: false, error: "not-allowed" }, 403);
    } else {
      const c = await callerOf(env.DB, request.headers.get(CREDENTIAL), now);
      if (!c.ok) return json(c, 401);
      caller = c.who;
      if (!route) return json({ ok: false, error: "not-found" }, 404);
      if (caller.kind === "assistant" && (route.who === "owner" || (route.who !== "any" && !caller.abilities.includes(route.who)))) {
        return json({ ok: false, error: "not-allowed" }, 403);
      }
    }
    const body = request.method === "POST" && !route.raw ? await bodyOf(request) : {};
    if (!body) return json({ ok: false, error: "bad-request" }, 400);
    return await route.run({ env, db: env.DB, request, url, now, id, body, caller, person: identity.kind === "person" ? identity.email : "", after });
  } catch {
    // Which route, by its pattern, and nothing of what was asked or of the error (SEAL-07).
    console.log(JSON.stringify({ event: "request-failed", route: route?.path ?? "none" }));
    return json({ ok: false, error: "unavailable" }, 503);
  }
}
