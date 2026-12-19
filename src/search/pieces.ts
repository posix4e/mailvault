// Search looks through cards: a loose one for each recent message (the table `cards`), and pieces, each the cards of
// many messages in one sealed object. A piece never changes. A better one takes the place of those it names, in one
// step, so of two devices that tidy the same ones the second is refused and nothing is lost or counted twice (SRCH-08).
import { currentEpoch, toBase64, type Stores } from "../store/ingest";

export const pieceKey = (id: string): string => `i/${id}`;
/** The most messages in one piece. */
export const LARGEST_PIECE = 10_000;

export interface PieceNote {
  id: string;
  low: number;
  high: number;
  count: number;
  epoch: number;
  /** Pieces this one stands for from now on. */
  replaces: string[];
  /** Messages whose loose cards are in it. */
  cards: string[];
}

const isId = (s: unknown): s is string => typeof s === "string" && /^[0-9a-f]{32}$/.test(s);
const isTime = (n: unknown): n is number => typeof n === "number" && Number.isSafeInteger(n) && n >= 0;

export function readPiece(v: unknown): PieceNote | null {
  const p = (v ?? {}) as Record<string, unknown>;
  if (!isId(p.id) || !isTime(p.low) || !isTime(p.high) || p.low > p.high || !isTime(p.count) || p.count < 1 || p.count > LARGEST_PIECE || !isTime(p.epoch)) return null;
  const list = (x: unknown, most: number): x is string[] => Array.isArray(x) && x.length <= most && x.every(isId);
  if (!list(p.replaces, 1000) || !list(p.cards, LARGEST_PIECE)) return null;
  return p as unknown as PieceNote;
}

/** A piece as a device hands it over: a line of JSON, its note, and then the object. A request of a device's is at most
    1 MiB, so a piece it makes is of a few hundred messages; the import's are larger. */
export async function tidy(env: Stores, body: ReadableStream<Uint8Array> | null, length: number, now: number): Promise<{ ok: true } | { ok: false; error: string }> {
  if (!body || !(length > 0 && length <= LARGEST_BODY)) return { ok: false, error: body ? "too-large" : "bad-request" };
  const all = new Uint8Array(await new Response(body).arrayBuffer());
  const cut = all.indexOf(10);
  let p: PieceNote | null = null;
  try {
    p = cut > 0 ? readPiece(JSON.parse(new TextDecoder().decode(all.subarray(0, cut)))) : null;
  } catch {
    // not JSON
  }
  if (!p || p.cards.length + p.replaces.length === 0) return { ok: false, error: "bad-request" };
  if (p.epoch !== (await currentEpoch(env.DB)).epoch) return { ok: false, error: "raced" };
  const object = all.subarray(cut + 1);
  if (object.length < 200) return { ok: false, error: "bad-request" };
  // Each device makes an id of its own; this one is taken only by the same request again.
  if (!(await env.MAIL.head(pieceKey(p.id)))) await env.MAIL.put(pieceKey(p.id), object);
  // All its loose cards must still be there: if another device put them in a piece meanwhile, this one is of no use.
  const there = env.DB.prepare("INSERT INTO refuse (because) SELECT NULL WHERE (SELECT count(*) FROM cards WHERE msg IN (SELECT value FROM json_each(?1))) <> ?2").bind(JSON.stringify(p.cards), new Set(p.cards).size);
  return (await putPiece(env, p, object.length, now, [], [there])) ? { ok: true } : { ok: false, error: "raced" };
}
const LARGEST_BODY = 1024 * 1024;

/** What there is to search: the pieces, newest first, and how many loose cards. */
export async function index(db: D1Database): Promise<{ pieces: Omit<PieceNote, "replaces" | "cards">[]; loose: number }> {
  const [pieces, loose] = (await db.batch([
    db.prepare("SELECT id, low, high, count, bytes, epoch FROM pieces ORDER BY high DESC, id LIMIT 5000"),
    // a device puts them together when there are some hundreds, so these are few
    db.prepare("SELECT count(*) AS n FROM (SELECT 1 FROM cards INDEXED BY cards_at ORDER BY at LIMIT 100000)"),
  ])) as [D1Result<Omit<PieceNote, "replaces" | "cards">>, D1Result<{ n: number }>];
  return { pieces: pieces.results, loose: loose.results[0]!.n };
}

/** Loose cards, newest first, from where the last page ended. */
export async function cards(db: D1Database, after: string | null, limit = 500): Promise<{ cards: { id: string; at: number; epoch: number; card: string }[]; next: string | null } | null> {
  const place = after === null ? null : /^(\d{1,15})\.([0-9a-f]{32})$/.exec(after);
  if (after !== null && !place) return null;
  const { results } = await db
    .prepare(`SELECT msg, at, epoch, sealed FROM cards INDEXED BY cards_at ${place ? "WHERE (at, msg) < (?2, ?3)" : ""} ORDER BY at DESC, msg DESC LIMIT ?1`)
    .bind(limit, ...(place ? [Number(place[1]), place[2]!] : []))
    .all<{ msg: string; at: number; epoch: number; sealed: number[] }>();
  const last = results.at(-1);
  return { cards: results.map((r) => ({ id: r.msg, at: r.at, epoch: r.epoch, card: toBase64(new Uint8Array(r.sealed)) })), next: last && results.length === limit ? `${last.at}.${last.msg}` : null };
}

/** The object is stored already. False: something it replaces is there no more, and the maker looks again. */
export async function putPiece({ DB, MAIL }: Stores, p: PieceNote, bytes: number, now: number, also: D1PreparedStatement[] = [], first: D1PreparedStatement[] = []): Promise<boolean> {
  const replaces = JSON.stringify(p.replaces);
  try {
    await DB.batch([
      ...first,
      DB.prepare("INSERT INTO refuse (because) SELECT NULL WHERE (SELECT count(*) FROM pieces WHERE id IN (SELECT value FROM json_each(?1))) <> ?2").bind(replaces, new Set(p.replaces).size),
      DB.prepare("INSERT INTO pieces (id, low, high, count, bytes, epoch, made) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)").bind(p.id, p.low, p.high, p.count, bytes, p.epoch, now),
      DB.prepare("DELETE FROM pieces WHERE id IN (SELECT value FROM json_each(?1))").bind(replaces),
      DB.prepare("DELETE FROM cards WHERE msg IN (SELECT value FROM json_each(?1))").bind(JSON.stringify(p.cards)),
      ...also,
    ]);
  } catch {
    // Written, and the answer lost? Then it is there.
    const there = await DB.prepare("SELECT 1 FROM pieces WHERE id = ?1").bind(p.id).first();
    if (!there) {
      await MAIL.delete(pieceKey(p.id));
      return false;
    }
  }
  if (p.replaces.length > 0) await MAIL.delete(p.replaces.map(pieceKey)).catch(() => {});
  return true;
}
