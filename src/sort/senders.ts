// Senders the owner has ruled on: blocked ones, whose mail goes to Junk and is never refused or lost (JUNK-07), and known
// ones. The vault keeps a scrambled mark of each, to know its mail by, and the sender sealed, for the owner's devices to
// read. So a copy of the stores does not say whom the owner knows or shuts out.
import { sealItem } from "../seal/item";
import type { Marker } from "../seal/marks";
import { marker } from "../seal/marks";
import { currentEpoch, toBase64, type Stores } from "../store/ingest";
import { isAddress } from "../send/send";
import { itemOf, COLUMNS, type Item, type Row } from "../sync/log";

/** Providers where a domain is everybody. Their addresses can be blocked and ruled, they cannot be as a whole (JUNK-06,
    RULE-02). The same list as `Vault.Bulk.SHARED` (lean/Vault/Bulk.lean), which the app and mvault offer domains by. */
export const SHARED = new Set([
  "gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "hotmail.co.uk", "live.com", "msn.com", "yahoo.com", "yahoo.co.uk", "ymail.com", "rocketmail.com",
  "icloud.com", "me.com", "mac.com", "aol.com", "proton.me", "protonmail.com", "pm.me", "gmx.com", "gmx.de", "gmx.net", "web.de", "fastmail.com", "fastmail.fm",
  "mail.com", "yandex.com", "yandex.ru", "mail.ru", "zoho.com", "qq.com", "163.com", "126.com", "hey.com", "tutanota.com", "tuta.io", "duck.com", "mailbox.org",
  "posteo.de", "comcast.net", "att.net", "verizon.net", "t-online.de", "orange.fr", "free.fr", "libero.it", "seznam.cz", "privaterelay.appleid.com",
]);

/** A whole domain that would take strangers' mail: a shared provider, or a domain above or under one, as `@co.uk` is
    above yahoo.co.uk and `@appleid.com` above Apple's relay (RULE-02, `Vault.Bulk.apart`). */
export const nearShared = (domain: string): boolean => {
  const d = domain.trim().toLowerCase();
  for (const s of SHARED) if (d === s || d.endsWith(`.${s}`) || s.endsWith(`.${d}`)) return true;
  return false;
};

const domainOf = (a: string) => a.slice(a.lastIndexOf("@") + 1);

/** The marks a message's sender may be ruled on by: the address, its domain, and each domain above that. */
export async function marksOf(marks: Marker, sender: string): Promise<string[]> {
  const a = sender.trim().toLowerCase();
  if (!isAddress(a)) return [];
  const labels = domainOf(a).split(".");
  return Promise.all([a, ...labels.slice(0, -1).slice(0, 6).map((_, i) => `@${labels.slice(i).join(".")}`)].map((s) => marks.sender(s)));
}

/** Mail that reached the vault directly came to a domain of the owner's: what Gmail fetched is sorted by that (BOX-01). */
export const learn = (db: D1Database, addresses: string[]) =>
  db.prepare("INSERT OR IGNORE INTO owned (name, kind) SELECT value, 'domain' FROM json_each(?1)").bind(JSON.stringify([...new Set(addresses.map((a) => domainOf(a.trim().toLowerCase())))].filter((d) => isAddress(`a@${d}`) && !SHARED.has(d))));

/** `sender`: an address, or `@domain` for all of it. `what` null takes back what was said. */
export async function rule(env: Stores, body: Record<string, unknown>, now: number): Promise<{ ok: true } | { ok: false; error: string }> {
  const sender = typeof body.sender === "string" ? body.sender.trim().toLowerCase() : "";
  const whole = sender.startsWith("@");
  if (!isAddress(whole ? `a${sender}` : sender) || (body.what !== null && body.what !== "block" && body.what !== "known")) return { ok: false, error: "bad-request" };
  const mark = await (await marker(env.MARK_SECRET)).sender(sender);
  if (body.what === null) {
    // What it caught stays where it is (JUNK-06).
    await env.DB.batch([env.DB.prepare("DELETE FROM rulings WHERE mark = ?1").bind(mark), env.DB.prepare("DELETE FROM caught WHERE mark = ?1").bind(mark)]);
    return { ok: true };
  }
  const domain = domainOf(sender);
  if (body.what === "block") {
    if (whole && nearShared(domain)) return { ok: false, error: "shared" };
    const own = await env.DB.prepare("SELECT 1 FROM owned WHERE name IN (?1, ?2) LIMIT 1").bind(whole ? domain : sender, domain).first();
    if (own) return { ok: false, error: "own" };
  }
  const epoch = await currentEpoch(env.DB);
  await env.DB.prepare("INSERT INTO rulings (mark, what, whole, epoch, sealed, made_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6) ON CONFLICT (mark) DO UPDATE SET what = ?2")
    .bind(mark, body.what, whole ? 1 : 0, epoch.epoch, await sealItem(epoch, "sender", mark, new TextEncoder().encode(sender)), now)
    .run();
  return { ok: true };
}

/** Everyone the owner writes to is someone they know: a "known" ruling for each, unless the owner said otherwise of them
    before, or the address is the owner's own (JUNK-10). */
export async function knowAll(env: Stores, addresses: string[], now: number): Promise<D1PreparedStatement[]> {
  const all = [...new Set(addresses.map((a) => a.trim().toLowerCase()).filter(isAddress))].slice(0, MOST_KNOWN);
  if (all.length === 0) return [];
  const own = new Set((await env.DB.prepare("SELECT name FROM owned WHERE kind IN ('address', 'gmail')").all<{ name: string }>()).results.map((r) => r.name.toLowerCase()));
  const [marks, epoch] = [await marker(env.MARK_SECRET), await currentEpoch(env.DB)];
  const out: D1PreparedStatement[] = [];
  for (const a of all.filter((a) => !own.has(a))) {
    const mark = await marks.sender(a);
    out.push(env.DB.prepare("INSERT OR IGNORE INTO rulings (mark, what, whole, epoch, sealed, made_at) VALUES (?1, 'known', 0, ?2, ?3, ?4)")
      .bind(mark, epoch.epoch, await sealItem(epoch, "sender", mark, new TextEncoder().encode(a)), now));
  }
  return out;
}

const MOST_KNOWN = 500;

/** The owner's devices name people the owner wrote to before the vault learnt it by itself: their Sent mail (JUNK-10). */
export async function knowMany(env: Stores, body: Record<string, unknown>, now: number): Promise<{ ok: true; known: number } | { ok: false; error: string }> {
  const known = body.known;
  if (!Array.isArray(known) || known.length === 0 || known.length > MOST_KNOWN || !known.every((a) => typeof a === "string" && a.length <= 254)) return { ok: false, error: "bad-request" };
  const work = await knowAll(env, known as string[], now);
  const done = work.length ? await env.DB.batch(work) : [];
  return { ok: true, known: done.reduce((n, r) => n + (r.meta.changes ?? 0), 0) };
}

export interface Ruling {
  mark: string;
  what: string;
  whole: boolean;
  epoch: number;
  sealed: string;
  made: number;
  caught: number;
}

/** The most a page has, and what a request without `limit` gets: what the whole list was before it had pages. */
export const RULINGS_PAGE = 2000;

/** A page of rulings, newest first. `after` is where the last page ended, as that page said; none is the beginning.
    `next` is null on the last page. Null: `after` is not one. */
export async function rulings(db: D1Database, after: string | null = null, limit = RULINGS_PAGE): Promise<{ rulings: Ruling[]; next: string | null } | null> {
  const place = after === null ? null : /^(\d{1,15})\.([0-9a-f]{32})$/.exec(after);
  if (after !== null && !place) return null;
  const n = Math.min(RULINGS_PAGE, Math.max(1, Math.floor(limit) || RULINGS_PAGE));
  // One more than a page, so the last page says it is the last.
  const { results } = await db
    .prepare(
      `SELECT mark, what, whole, epoch, sealed, made_at AS made, (SELECT count(*) FROM caught c WHERE c.mark = r.mark) AS caught FROM rulings r
       ${place ? "WHERE (made_at, mark) < (?2, ?3)" : ""} ORDER BY made_at DESC, mark DESC LIMIT ?1`,
    )
    .bind(n + 1, ...(place ? [Number(place[1]), place[2]!] : []))
    .all<{ mark: string; what: string; whole: number; epoch: number; sealed: number[]; made: number; caught: number }>();
  const page = results.slice(0, n);
  const last = page.at(-1);
  return {
    rulings: page.map((r) => ({ ...r, whole: r.whole === 1, sealed: toBase64(new Uint8Array(r.sealed)) })),
    next: last && results.length > n ? `${last.made}.${last.mark}` : null,
  };
}

/** What a block has caught, newest first. */
export async function caughtBy(db: D1Database, mark: string): Promise<Item[]> {
  const { results } = await db
    .prepare(`SELECT ${COLUMNS} FROM caught k CROSS JOIN messages m ON m.id = k.msg CROSS JOIN changes c ON c.kind = 'msg' AND c.id = m.id WHERE k.mark = ?1 AND m.state = 'live' ORDER BY k.at DESC LIMIT 200`)
    .bind(mark)
    .all<Row>();
  return results.map(itemOf);
}
