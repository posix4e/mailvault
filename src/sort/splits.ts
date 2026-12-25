// Splits: searches pinned beside the Inbox (SPL-01). The device that pins one seals its words, and the vault keeps what it
// cannot read (SPL-03). No assistant sees them (CLI-03).
import { fromBase64, toBase64 } from "../store/ingest";

/** As many as may be pinned, and the most a sealed one takes. */
export const SPLITS = 50;
export const SPLIT_BYTES = 2048;

export interface Split {
  id: string;
  epoch: number;
  sealed: string;
  made: number;
}

/** All of them, the first pinned first. */
export async function splits(db: D1Database): Promise<Split[]> {
  const { results } = await db.prepare("SELECT id, epoch, sealed, made_at AS made FROM splits ORDER BY made_at, id").all<{ id: string; epoch: number; sealed: number[]; made: number }>();
  return results.map((r) => ({ ...r, sealed: toBase64(new Uint8Array(r.sealed)) }));
}

/** Pins one, or with `sealed` null takes it away. Its id is the device's, so asked again it is one split. */
export async function setSplit(db: D1Database, body: Record<string, unknown>, now: number): Promise<{ ok: true } | { ok: false; error: string }> {
  const bad = { ok: false, error: "bad-request" } as const;
  if (typeof body.id !== "string" || !/^[0-9a-f]{32}$/.test(body.id)) return bad;
  if (body.sealed === null) {
    await db.prepare("DELETE FROM splits WHERE id = ?1").bind(body.id).run();
    return { ok: true };
  }
  if (typeof body.sealed !== "string" || body.sealed.length > SPLIT_BYTES * 2 || !Number.isSafeInteger(body.epoch)) return bad;
  let sealed: Uint8Array;
  try {
    sealed = fromBase64(body.sealed);
  } catch {
    return bad;
  }
  if (sealed.length === 0 || sealed.length > SPLIT_BYTES) return bad;
  // sealed to a key of this vault, and counted in the same statement, so that two devices at once do not pass the most
  const done = await db
    .prepare(
      `INSERT INTO splits (id, epoch, sealed, made_at) SELECT ?1, ?2, ?3, ?4
       WHERE EXISTS (SELECT 1 FROM epochs WHERE epoch = ?2) AND (SELECT count(*) FROM splits) < ${SPLITS}
       ON CONFLICT (id) DO NOTHING`,
    )
    .bind(body.id, body.epoch, sealed, now)
    .run();
  if ((done.meta.changes ?? 0) > 0 || (await db.prepare("SELECT 1 AS yes FROM splits WHERE id = ?1").bind(body.id).first())) return { ok: true };
  return (await db.prepare("SELECT 1 AS yes FROM epochs WHERE epoch = ?1").bind(body.epoch).first()) ? { ok: false, error: "splits-full" } : bad;
}
