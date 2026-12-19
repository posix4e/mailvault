// The move from today's vault (v1) into this one: `mvault import` runs it (lean/Mvault/Import.lean) and gives it, on
// standard input, where the vault is and a credential that can add mail and nothing else.
//
//   v1 ──sealed──▶ v1-reader ──a message, in memory──▶ workerd (worker.ts) ──sealed──▶ the vault
//
// Nothing readable is written to disk or sent anywhere. It asks v1 only for what it has (GET), newest first. Stopped at
// any point it goes on where it was: the vault knows what became of each message (the table `moved`). Run again later it
// brings what came or changed since, and never undoes what the owner did here meanwhile.
//
// With `try`, it reads that many messages from all over the years, seals them with a key nobody keeps, and says how
// large and how fast it was. Nothing is sent.
import { spawn, execFileSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { existsSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { request } from "node:http";
import { availableParallelism, tmpdir } from "node:os";
import { build } from "esbuild";
import workerd from "workerd";

const HERE = dirname(fileURLToPath(import.meta.url));
const DAY = 86_400_000;
const WORKERD = workerd.default ?? workerd;
const said = (s) => process.stderr.write(`${s}\n`);
const wait = (ms) => new Promise((r) => setTimeout(r, ms));

export class Stop extends Error {}

/** At most `n` at a time, in the order they were asked for. */
export function gate(n) {
  let busy = 0;
  const line = [];
  const next = () => {
    if (busy >= n || line.length === 0) return;
    busy++;
    const { work, ok, no } = line.shift();
    work().then(ok, no).finally(() => (busy--, next()));
  };
  return (work) => new Promise((ok, no) => (line.push({ work, ok, no }), next()));
}

// ---- v1 ----

/** The reader's answers: a line of JSON each, some with bytes after it. */
export class Reader {
  #n = 0;
  #asked = new Map();
  #left = [];
  #size = 0;
  #head = null;
  constructor(command, args, env) {
    this.child = spawn(command, args, { stdio: ["pipe", "pipe", "inherit"], env });
    this.child.stdout.on("data", (b) => (this.#left.push(b), (this.#size += b.length), this.#read()));
    this.child.on("exit", (code) => {
      this.ended = true;
      for (const { no } of this.#asked.values()) no(new Stop(code === 3 || code === 4 ? "signed-out" : "The program that reads today's vault ended."));
      this.#asked.clear();
    });
    this.child.stdin.on("error", () => {});
  }
  #take(n) {
    const all = this.#left.length === 1 ? this.#left[0] : Buffer.concat(this.#left);
    this.#left = all.length > n ? [all.subarray(n)] : [];
    this.#size = all.length - n;
    return all.subarray(0, n);
  }
  #read() {
    for (;;) {
      if (!this.#head) {
        let at = 0;
        let found = -1;
        for (const b of this.#left) {
          const i = b.indexOf(10);
          if (i >= 0) { found = at + i; break; }
          at += b.length;
        }
        if (found < 0) return;
        this.#head = JSON.parse(this.#take(found + 1).toString("utf8"));
      }
      const want = this.#head.bytes ?? 0;
      if (this.#size < want) return;
      const bytes = want ? this.#take(want) : null;
      const head = this.#head;
      this.#head = null;
      const a = this.#asked.get(head.n);
      this.#asked.delete(head.n);
      a?.ok({ ...head, body: bytes });
    }
  }
  ask(q) {
    if (this.ended) return Promise.reject(new Stop("The program that reads today's vault ended."));
    const n = ++this.#n;
    return new Promise((ok, no) => {
      this.#asked.set(n, { ok, no });
      this.child.stdin.write(`${JSON.stringify({ n, ...q })}\n`);
    });
  }
  /** Asked again if v1 was busy or out of reach. What a message itself is the cause of is an answer. */
  async get(q) {
    for (let i = 0; ; i++) {
      const a = await this.ask(q);
      if (!a.error) return a;
      if (a.code === 3 || a.code === 4) throw new Stop("signed-out");
      if (i === 8) throw new Stop(`Today's vault did not answer: ${a.error}`);
      await wait(Math.min(120_000, 2000 * 2 ** i));
    }
  }
  close() {
    this.child.stdin.end();
    this.child.kill();
  }
}

// ---- working out and sealing ----

/** The vault's code in workerd, one for each of `n`, each behind a socket that is a file only the owner can open. */
export class Sealer {
  static async start(secret, n) {
    const s = new Sealer();
    s.dir = mkdtempSync(join(tmpdir(), "mailvault-import-"));
    await build({ entryPoints: [join(HERE, "worker.ts")], bundle: true, format: "esm", outfile: join(s.dir, "main.js"), target: "es2022", logLevel: "error" });
    s.free = Array.from({ length: n }, (_, i) => join(s.dir, `${i}.sock`));
    s.all = s.free.map((socket, i) => {
      const file = join(s.dir, `${i}.capnp`);
      writeFileSync(file, `using Workerd = import "/workerd/workerd.capnp";
const config :Workerd.Config = (services = [(name = "main", worker = .w)], sockets = [(name = "s", address = "unix:${socket}", http = (), service = "main")]);
const w :Workerd.Worker = (modules = [(name = "main.js", esModule = embed "main.js")], compatibilityDate = "2026-08-15",
  bindings = [(name = "MARK_SECRET", fromEnvironment = "MARK_SECRET")]);
`);
      return spawn(WORKERD, ["serve", file], { stdio: ["ignore", "ignore", "ignore"], env: { MARK_SECRET: secret } });
    });
    s.gate = gate(n);
    for (const socket of s.free) {
      for (let i = 0; !existsSync(socket); i++) {
        if (i === 200) throw new Stop("What seals the mail did not start on this Mac.");
        await wait(50);
      }
    }
    return s;
  }
  async #ask(asked, body = "") {
    return this.gate(async () => {
      const socketPath = this.free.pop();
      try {
        const all = await new Promise((ok, no) => {
          const q = request({ socketPath, path: "/", method: "POST", headers: { "x-asked": encodeURIComponent(JSON.stringify(asked)), "content-length": Buffer.byteLength(body) } }, (r) => {
            const got = [];
            r.on("data", (b) => got.push(b)).on("error", no).on("end", () => (r.statusCode === 200 ? ok(Buffer.concat(got)) : no(new Error("not-worked-out"))));
          });
          q.on("error", no).end(body);
        });
        const n = all.readUInt32BE(0);
        return { ...JSON.parse(all.subarray(4, 4 + n).toString("utf8")), object: all.subarray(4 + n) };
      } finally {
        this.free.push(socketPath);
      }
    });
  }
  message(epoch, m, raw, cardOnly = false) {
    return this.#ask({ what: "message", epoch, at: m.at, folder: m.folder, addresses: m.addresses, missing: m.missing, expires: m.marks.expires, gmail: m.gmail, cardOnly }, raw);
  }
  piece(epoch, id, cards) {
    return this.#ask({ what: "piece", epoch, id }, cards.join("\n"));
  }
  gone(old, messageId) {
    return this.#ask({ what: "gone", id: old, messageId });
  }
  stop() {
    for (const p of this.all) p.kill("SIGKILL");
    rmSync(this.dir, { recursive: true, force: true });
  }
}

// ---- the vault ----

export class Vault {
  constructor(origin, credential) {
    this.origin = origin;
    this.credential = credential;
    this.here = /^http:\/\/(localhost|127\.0\.0\.1):\d+$/.test(origin);
  }
  /** The owner's sign-in is cloudflared's to keep. */
  #access(again) {
    if (this.here) return {};
    if (again || !this.token) {
      try {
        this.token = execFileSync("cloudflared", ["access", "token", `-app=${this.origin}`], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
      } catch {
        this.token = "";
      }
      if (this.token.split(".").length !== 3) throw new Stop("signed-out-here");
    }
    return { "cf-access-token": this.token };
  }
  async ask(method, path, body) {
    let again = false;
    for (let i = 0; ; i++) {
      let r;
      try {
        r = await fetch(this.origin + path, { method, body, redirect: "manual", headers: { "x-mailvault-credential": `Vault ${this.credential}`, ...this.#access(again) }, signal: AbortSignal.timeout(300_000) });
      } catch (e) {
        if (e instanceof Stop) throw e;
        if (i === 10) throw new Stop("The new vault cannot be reached.");
        await wait(Math.min(120_000, 1000 * 2 ** i));
        continue;
      }
      const text = await r.text();
      let j = null;
      try { j = JSON.parse(text); } catch { /* Cloudflare's own page, not the vault's */ }
      if (j && typeof j.ok === "boolean" && (j.ok || (r.status < 500 && r.status !== 429))) return j;
      if (r.status === 302 || r.status === 401 || r.status === 403) {
        if (again) throw new Stop("signed-out-here");
        again = true;
        continue;
      }
      if (i === 10) throw new Stop(`The new vault answered ${r.status}.`);
      await wait(Math.min(120_000, 1000 * 2 ** i));
    }
  }
  send(note, objects = []) {
    const j = Buffer.from(JSON.stringify(note));
    const head = Buffer.alloc(4);
    head.writeUInt32BE(j.length);
    return this.ask("POST", "/api/import", Buffer.concat([head, j, ...objects]));
  }
}

// ---- a message of v1's ----

const b64 = (s) => `=?utf-8?B?${Buffer.from(s).toString("base64")}?=`;
const person = (p) => (p.name ? `${b64(p.name)} <${p.address}>` : p.address);

/** The headers of a message whose body v1 never had, from what its envelope says. */
export function headersOf(e) {
  const list = (ps) => (ps ?? []).filter((p) => p?.address).map(person).join(", ");
  const lines = [
    ["From", e.from ? person(e.from) : ""], ["To", list(e.to)], ["Cc", list(e.cc)], ["Subject", e.subject ? b64(e.subject) : ""], ["Date", e.date ? new Date(e.date).toUTCString() : ""],
    ["Message-ID", e.message_id ? `<${e.message_id}>` : ""], ["List-Id", e.list_id ?? ""],
  ].filter(([, v]) => v).map(([k, v]) => `${k}: ${String(v).replace(/[\r\n]+/g, " ")}`);
  return Buffer.from(`${lines.join("\r\n")}\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n${e.text ?? ""}\r\n`);
}

export function plan(r) {
  // v1 marks junk done as well; here junk is only junk, and goes back to the Inbox if it was none.
  const done = r.junk_at !== null && r.archived_at !== null && Math.abs(r.archived_at - r.junk_at) < 1000 ? null : r.archived_at;
  return {
    old: r.id, seen: r.updated_at, at: r.received_at, folder: r.folder === "sent" ? "sent" : "in", addresses: (r.rcpts ?? []).map((a) => String(a).toLowerCase()).slice(0, 200),
    missing: r.body_state !== null ? r.size : undefined, env: r.env, size: r.size, messageId: r.message_id,
    // v1 fetched it from Gmail, in its drain or with the history
    gmail: r.source === "sweep" || r.source === "import",
    marks: {
      done, snooze: r.snoozed_until, toread: r.to_read_at, junk: r.junk_at === null ? null : String(r.junk_kind ?? "spam").toLowerCase().replace(/[^a-z0-9-]/g, "-").slice(0, 40) || "spam",
      // v1 has no mark of its own for kept: it is what expires later than usual, or never
      kept: r.expires_at === null || r.expires_at > r.received_at + 91 * DAY, expires: r.expires_at,
    },
  };
}

const gb = (n) => (n < 1e9 ? `${Math.round(n / 1e6)} MB` : `${(n / 1e9).toFixed(1)} GB`);
const span = (ms) => (ms < 90_000 ? "about a minute" : ms < 5_400_000 ? `about ${Math.round(ms / 60_000)} minutes` : `about ${Math.round(ms / 3_600_000)} hours`);

/** How many messages' search words go into one piece, and how few are left as loose cards instead. */
export const PIECE = 4000;
const FEW = 500;
/** v1 tells what changed in the last 60 days, not further back. */
const FEED = 59 * DAY;

// How many at once. All of the time is waiting for answers, and none of it this Mac's work or the line's (measured
// with a fast line): today's vault takes half a second for a message, and the new one eight seconds for
// 25, since it writes them to R2 one after the other.
const READING = 48;
const SENDING = 24;

export async function move({ vault, reader, sealer, at = Date.now(), reading = READING, sending = SENDING, pieceOf = PIECE, few = FEW, slow = 0, tell = said }) {
  let epoch;
  tell("Looking up what is in the new vault already.");
  const known = new Map();
  let before = null;
  for (let after = ""; after !== null; ) {
    const p = await vault.ask("GET", `/api/import?after=${after}`);
    if (!p.ok) throw new Stop(p.error === "no-credential" || p.error === "revoked" ? "The import's credential was ended. Start the import again." : `The new vault refused: ${p.error}.`);
    epoch = { epoch: p.epoch, public: p.public };
    before = p.until ?? null;
    for (const [old, seen, how] of p.items) known.set(old, [seen, how]);
    after = p.next;
  }

  const here = known.size;
  const count = { new: 0, changed: 0, words: 0, left: 0, headers: 0, unreadable: 0, bytes: 0 };
  const started = Date.now();
  let total = 0;
  let lastSaid = 0;
  const progress = (now = false) => {
    if (!now && Date.now() - lastSaid < 10_000) return;
    lastSaid = Date.now();
    const n = count.new + count.unreadable;
    const rest = Math.max(0, total - here);
    tell(`${(here + n).toLocaleString("en")} of ${Math.max(total, here + n).toLocaleString("en")} messages · ${gb(count.bytes)} sent${n > 200 && rest > n ? ` · ${span(((Date.now() - started) / n) * (rest - n))} left` : ""}`);
  };

  const read = gate(reading);
  const send = gate(sending);
  const must = async (r) => {
    const a = await r;
    if (slow) await wait(slow); // for a test that stops it at many points
    if (a.ok) return;
    // someone was shut out meanwhile, so mail is sealed to another key now: the run begins again and finds its place
    if (a.error === "raced") throw new Stop("raced");
    throw new Stop(`The new vault refused: ${a.error}.`);
  };

  /** One message: read, worked out and sealed. Null: it cannot be read, and is written down as that. */
  async function make(m, cardOnly) {
    const a = m.missing !== undefined ? await reader.get({ headers: m.old, env: m.env }) : await reader.get({ raw: m.old });
    let raw = a.body;
    if (a.envelope) raw = headersOf(a.envelope);
    else if (a.ok && !raw) raw = Buffer.alloc(0);
    if (!raw) return { passed: { old: m.old, seen: m.seen, why: a.missing ? "no-object" : "unreadable", claim: null, id: null } };
    try {
      return await sealer.message(epoch, m, raw, cardOnly);
    } catch {
      return { passed: { old: m.old, seen: m.seen, why: "not-worked-out", claim: null, id: null } };
    }
  }

  /** Some messages, and afterwards the piece with their search words; or, when they are few, loose cards. */
  async function bring(ms, loose) {
    const half = ms.filter((m) => known.get(m.old)?.[1] === 1).length;
    if (half > 100) tell(`Finishing ${half.toLocaleString("en")} messages that came before it was stopped: their search words. The count stands still meanwhile.`);
    const cards = [];
    let batch = [];
    let size = 0;
    const sent = [];
    const flush = () => {
      if (batch.length === 0) return;
      const now = batch;
      const bytes = size;
      batch = [];
      size = 0;
      sent.push(send(async () => {
        await must(vault.send({ brought: now.filter((b) => b.row).map(({ object, ...b }) => ({ ...b, bytes: object.length })), passed: now.filter((b) => !b.row) }, now.filter((b) => b.row).map((b) => b.object)));
        for (const b of now) known.set(b.old, [b.seen, b.row ? 2 : 0]);
        count.bytes += bytes;
        count.new += now.filter((b) => b.row).length;
        count.headers += now.filter((b) => b.why).length;
        count.unreadable += now.filter((b) => !b.row).length;
        progress();
      }));
      sent.at(-1).catch(() => {});
    };
    await Promise.all(ms.map((m) => read(async () => {
      const cardOnly = known.get(m.old)?.[1] === 1;
      const k = await make(m, cardOnly);
      if (k.passed) {
        if (!cardOnly) batch.push(k.passed);
        return;
      }
      if (k.card) cards.push([m, k.card]);
      if (!cardOnly) {
        batch.push({ old: m.old, seen: m.seen, why: m.missing !== undefined ? "headers-only" : null, marks: m.marks, row: k.row, piece: !loose, object: k.object });
        size += k.object.length;
        if (batch.length >= (slow ? 2 : 25) || size > 8_000_000) {
          flush();
          // sealed mail waits in memory only while a few requests are on their way
          if (sent.length > sending * 2) await sent.at(-sending * 2);
        }
      }
    })));
    flush();
    await Promise.all(sent);
    if (loose || cards.length === 0) return;
    const id = randomBytes(16).toString("hex");
    const { object } = await sealer.piece(epoch, id, cards.map(([, c]) => c));
    const times = cards.map(([m]) => m.at);
    await must(vault.send({ piece: { id, low: Math.min(...times), high: Math.max(...times), count: cards.length, epoch: epoch.epoch, replaces: [], cards: [] }, bytes: object.length, of: cards.map(([m]) => m.old) }, [object]));
    count.words += cards.length;
    count.bytes += object.length;
  }

  const changes = async (cs) => {
    for (let i = 0; i < cs.length; i += 100) await must(vault.send({ changed: cs.slice(i, i + 100).map((m) => ({ old: m.old, seen: m.seen, marks: m.marks })) }));
    count.changed += cs.length;
  };
  // Mail that is kept for ever and mail that expires go into pieces of their own: the second kind is tidied as it goes.
  const heaps = { kept: [], going: [] };
  const sort = async (rows) => {
    const changed = [];
    for (const r of rows) {
      const m = plan(r);
      const k = known.get(m.old);
      if (k && k[1] === 2) {
        if (k[0] < m.seen) changed.push(m);
        continue;
      }
      heaps[m.marks.expires === null ? "kept" : "going"].push(m);
    }
    await changes(changed);
  };

  // All of v1, newest first, unless a run has reached the end before and v1 can still say what changed since.
  if (before === null || before < at - FEED) {
    let place = {};
    while (place) {
      const p = await reader.get({ page: place });
      if (typeof p.live === "number") total = Math.max(p.live, here);
      await sort(p.rows);
      for (const heap of Object.values(heaps)) while (heap.length >= pieceOf) await bring(heap.splice(0, pieceOf), false);
      place = p.next;
    }
  }
  for (let place = { since: Math.max(at - FEED, (before ?? 0) - 3_600_000), after: "" }; place; ) {
    const p = await reader.get({ feed: place });
    const left = p.rows.filter((r) => r.deleted && known.get(r.id)?.[0] !== r.updated_at);
    await sort(p.rows.filter((r) => !r.deleted && !Object.values(heaps).some((h) => h.some((m) => m.old === r.id))));
    for (let i = 0; i < left.length; i += 100) {
      const passed = await Promise.all(left.slice(i, i + 100).map(async (r) => {
        const { id, claim } = await sealer.gone(r.id, r.message_id);
        return { old: r.id, seen: r.updated_at, why: "left", id, claim };
      }));
      await must(vault.send({ passed }));
      count.left += passed.length;
    }
    place = p.next && (p.next.since !== place.since || p.next.after !== place.after) ? p.next : null;
  }
  for (const heap of Object.values(heaps)) if (heap.length > 0) await bring(heap, heap.length < few);
  await must(vault.send({ until: at }));
  progress(true);
  return count;
}

// ---- trying ----

/** Messages from all over the years, worked out and sealed, and nothing sent. */
export async function attempt({ reader, sealer, n, tell = said }) {
  const { publicKey } = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]);
  const epoch = { epoch: 1, public: Buffer.from(await crypto.subtle.exportKey("raw", publicKey)).toString("base64") };
  const back = [0, 30, 90, 180, 365, 730, 1460, 2190, 2920, 4380];
  const rows = new Map();
  let live = 0;
  for (const d of back) {
    const p = await reader.get({ page: d === 0 ? { limit: Math.ceil(n / back.length) } : { limit: Math.ceil(n / back.length), before: Date.now() - d * DAY } });
    if (typeof p.live === "number") live = p.live;
    for (const r of p.rows) rows.set(r.id, plan(r));
  }
  // few or young messages: the rest from the newest on
  for (let place = {}; place && rows.size < n; ) {
    const p = await reader.get({ page: place });
    for (const r of p.rows) rows.set(r.id, plan(r));
    place = p.next;
  }
  const ms = [...rows.values()].slice(0, n);
  const sum = { n: 0, raw: 0, sealed: 0, cards: 0, unreadable: 0, headers: 0, slowest: 0 };
  const cards = [];
  const read = gate(READING);
  const started = Date.now();
  await Promise.all(ms.map((m) => read(async () => {
    const a = m.missing !== undefined ? await reader.get({ headers: m.old, env: m.env }) : await reader.get({ raw: m.old });
    const raw = a.envelope ? headersOf(a.envelope) : a.body;
    if (!raw) return void sum.unreadable++;
    const t = Date.now();
    try {
      const k = await sealer.message(epoch, m, raw);
      sum.n++;
      sum.raw += raw.length;
      sum.sealed += k.object.length + k.row.envelope.length * 0.75;
      sum.headers += m.missing !== undefined ? 1 : 0;
      sum.slowest = Math.max(sum.slowest, Date.now() - t);
      cards.push(k.card);
    } catch {
      sum.unreadable++;
    }
    if (sum.n % 100 === 0) tell(`${sum.n} of ${ms.length}`);
  })));
  const took = Date.now() - started;
  const { object } = await sealer.piece(epoch, "0".repeat(32), cards);
  const all = live || ms.length;
  const per = all / Math.max(1, sum.n);
  return {
    tried: ms.length, unreadable: sum.unreadable, headersOnly: sum.headers, inTodaysVault: live,
    estimate: { toDownload: gb(sum.raw * per), toUpload: gb(sum.sealed * per), searchIndex: gb(object.length * per), readingAndSealing: span(took * per) },
    measured: { seconds: Math.round(took / 1000), averageMessage: `${Math.round(sum.raw / Math.max(1, sum.n) / 1000)} KB`, searchCard: `${Math.round(object.length / Math.max(1, sum.n))} bytes`, slowestToSeal: `${sum.slowest} ms` },
  };
}

async function main() {
  const given = JSON.parse(await new Promise((ok) => {
    let s = "";
    process.stdin.on("data", (d) => (s += d)).on("end", () => ok(s));
  }));
  const readerOf = () => new Reader(given.reader ?? join(HERE, "reader/.lake/build/bin/v1-reader"), ["serve", "--origin", given.from], process.env);
  const n = Math.max(2, Math.min(6, availableParallelism() - 2));
  // The mark secret makes the same message the same one by every way; trying needs none that counts.
  const secret = given.try ? randomBytes(32).toString("hex") : given.secret;
  const why = {
    "signed-out": "The sign-in to today's MailVault has run out. Open Import my mail again: it signs you in and goes on where it was.",
    "signed-out-here": `The sign-in to the new vault has run out. Open Import my mail again: it signs you in and goes on where it was.`,
  };
  let code = 0;
  let reader;
  let sealer;
  try {
    sealer = await Sealer.start(secret, n);
    reader = readerOf();
    for (const s of ["SIGINT", "SIGTERM", "SIGHUP"]) process.on(s, () => (reader.close(), sealer.stop(), process.exit(130)));
    if (given.try) {
      process.stdout.write(`${JSON.stringify({ ok: true, ...(await attempt({ reader, sealer, n: given.try })) }, null, 2)}\n`);
    } else {
      const vault = new Vault(given.origin, given.credential);
      for (let again = 0; ; again++) {
        try {
          const count = await move({ vault, reader, sealer, ...JSON.parse(process.env.MAILVAULT_IMPORT_TEST ?? "{}") });
          const { account } = await vault.ask("GET", "/api/import/account");
          if (!given.keep) await vault.ask("POST", "/api/import/end", "{}");
          process.stdout.write(`${JSON.stringify({ ok: true, thisRun: count, everything: account })}\n`);
          break;
        } catch (e) {
          if (!(e instanceof Stop) || e.message !== "raced" || again === 5) throw e;
        }
      }
    }
  } catch (e) {
    code = 1;
    // Its own words only when they are this program's: another error's can quote mail.
    process.stdout.write(`${JSON.stringify({ ok: false, error: "stopped", advice: e instanceof Stop ? (why[e.message] ?? `${e.message} Run the import again: it goes on where it was.`) : "Something went wrong on this Mac. Run the import again: it goes on where it was." })}\n`);
    if (process.env.MAILVAULT_IMPORT_DEBUG) console.error(e);
  }
  reader?.close();
  sealer?.stop();
  process.exit(code);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) await main();
