// What the owner's devices made of each message, kept with the message so that every device shows the same thing
// (JUNK-01). A device judges and says so here; the level is clear, the reasons in words come sealed by that device.
// Moving confident spam to Junk is an ordinary operation the device sends after this, so that Undo and "Not junk"
// work on it as on any other.
import { fromBase64 } from "../store/ingest";

const LEVELS = ["clean", "off", "spam", "phishing"];
const HOWS = ["rules", "model", "pcc"];
const MOST = 100;
const isId = (s: unknown): s is string => typeof s === "string" && /^[0-9a-f]{32}$/.test(s);

interface Verdict { id: string; level: string; how: string; sure: boolean; epoch: number; why: Uint8Array }

function verdictOf(x: unknown): Verdict | null {
  if (typeof x !== "object" || x === null) return null;
  const v = x as Record<string, unknown>;
  if (!isId(v.id) || !LEVELS.includes(v.level as string) || !HOWS.includes(v.how as string) || typeof v.sure !== "boolean") return null;
  if (!Number.isSafeInteger(v.epoch) || (v.epoch as number) < 1 || typeof v.why !== "string" || v.why.length > 16_384) return null;
  try {
    return { id: v.id, level: v.level as string, how: v.how as string, sure: v.sure, epoch: v.epoch as number, why: fromBase64(v.why) };
  } catch {
    return null;
  }
}

/** Keeps each verdict that is the first for its message, or a model's where only the rules had spoken. Says which were
    kept: the others were judged already, and that one stands. */
export async function judge(db: D1Database, body: Record<string, unknown>): Promise<{ ok: true; kept: string[] } | { ok: false; error: "bad-request" }> {
  const items = Array.isArray(body.items) ? body.items.map(verdictOf) : null;
  if (!items || items.length === 0 || items.length > MOST || items.some((v) => v === null)) return { ok: false, error: "bad-request" };
  const kept: string[] = [];
  for (const v of items as Verdict[]) {
    const [did] = await db.batch([
      db
        .prepare(
          `UPDATE messages SET verdict = ?2, verdict_how = ?3, verdict_sure = ?4, verdict_epoch = ?5, verdict_why = ?6
           WHERE id = ?1 AND state = 'live' AND (verdict IS NULL OR (verdict_how = 'rules' AND ?3 <> 'rules'))`,
        )
        .bind(v.id, v.level, v.how, v.sure ? 1 : 0, v.epoch, v.why),
      db.prepare("INSERT OR REPLACE INTO changes (kind, id) SELECT 'msg', ?1 WHERE changes() > 0").bind(v.id),
    ]);
    if ((did!.meta.changes ?? 0) > 0) kept.push(v.id);
  }
  return { ok: true, kept };
}
