// Boxes: the owner's addresses set aside, whose mail is in the box's own list and not in the Inbox (BOX-01). A message
// is in boxes when every address it reached is one (BOX-02). No message is changed: `boxed` says which list it is in.
import { isAddress } from "../send/send";
import { COLUMNS, itemOf, type Item, type Row } from "../sync/log";

export const MOST_BOXES = 50;
const AT_ONCE = 500;

/** Whether the addresses in `list`, a JSON array in SQL, are all boxes. */
export const allBoxed = (list: string): string =>
  `(json_array_length(${list}) > 0 AND NOT EXISTS (SELECT 1 FROM json_each(${list}) a WHERE a.value NOT IN (SELECT address FROM boxes WHERE state = 'on')))`;

/** `mine`: the owner's own word that it is theirs, as the import has it before any mail is here. */
export async function setBox(db: D1Database, body: Record<string, unknown>, now: number, owner = false): Promise<{ ok: true; working: boolean } | { ok: false; error: string }> {
  const address = typeof body.address === "string" ? body.address.trim().toLowerCase() : "";
  if (!isAddress(address) || typeof body.on !== "boolean") return { ok: false, error: "bad-request" };
  if (body.on) {
    const mine = await db
      .prepare("SELECT 1 FROM in_box WHERE address = ?1 UNION ALL SELECT 1 FROM owned WHERE name IN (?1, ?2) LIMIT 1")
      .bind(address, address.slice(address.lastIndexOf("@") + 1))
      .first();
    if (!mine && !(owner && body.mine === true)) return { ok: false, error: "not-mine" };
    const { n } = (await db.prepare("SELECT count(*) AS n FROM boxes WHERE address <> ?1").bind(address).first<{ n: number }>())!;
    if (n >= MOST_BOXES) return { ok: false, error: "too-many" };
    await db.prepare("INSERT INTO boxes (address, state, made_at, place) VALUES (?1, 'on', ?2, '') ON CONFLICT (address) DO UPDATE SET state = 'on', place = '' WHERE state = 'going'").bind(address, now).run();
  } else await db.prepare("UPDATE boxes SET state = 'going', place = '' WHERE address = ?1 AND state = 'on'").bind(address).run();
  // Most addresses have some hundreds of messages, and those are moved before this answers.
  for (let i = 0; i < 6; i++) if (!(await moveSome(db))) return { ok: true, working: false };
  return { ok: true, working: true };
}

/** Moves the next five hundred messages of a box that was made or is being released. @returns whether there may be more. */
export async function moveSome(db: D1Database): Promise<boolean> {
  const b = await db.prepare("SELECT address, state, place FROM boxes WHERE place IS NOT NULL ORDER BY address LIMIT 1").first<{ address: string; state: string; place: string }>();
  if (!b) return false;
  const at = /^(\d+)\.([0-9a-f]{32})$/.exec(b.place);
  const { results } = await db
    .prepare(`SELECT at, msg FROM in_box WHERE address = ?1 ${at ? "AND (at, msg) < (?3, ?4)" : ""} ORDER BY at DESC, msg DESC LIMIT ?2`)
    .bind(b.address, AT_ONCE, ...(at ? [Number(at[1]), at[2]!] : []))
    .all<{ at: number; msg: string }>();
  const last = results.at(-1);
  const ids = JSON.stringify(results.map((r) => r.msg));
  const wrong = `m.boxed <> ${allBoxed("m.addresses")}`;
  await db.batch([
    // told of in the log first, while it can still be seen which are to change
    db.prepare(`INSERT OR REPLACE INTO changes (kind, id) SELECT 'msg', m.id FROM json_each(?1) j CROSS JOIN messages m ON m.id = j.value WHERE m.state IN ('live', 'expired') AND ${wrong}`).bind(ids),
    db.prepare(`UPDATE messages AS m SET boxed = ${allBoxed("m.addresses")} WHERE m.id IN (SELECT value FROM json_each(?1)) AND m.state IN ('live', 'expired') AND ${wrong}`).bind(ids),
    last && results.length === AT_ONCE
      ? db.prepare("UPDATE boxes SET place = ?2 WHERE address = ?1 AND place = ?3").bind(b.address, `${last.at}.${last.msg}`, b.place)
      : b.state === "going"
        ? db.prepare("DELETE FROM boxes WHERE address = ?1 AND state = 'going' AND place = ?2").bind(b.address, b.place)
        : db.prepare("UPDATE boxes SET place = NULL WHERE address = ?1 AND place = ?2").bind(b.address, b.place),
  ]);
  return true;
}

export async function boxes(db: D1Database): Promise<{ address: string; made: number; working: boolean }[]> {
  const { results } = await db.prepare("SELECT address, made_at AS made, place FROM boxes WHERE state = 'on' ORDER BY address").all<{ address: string; made: number; place: string | null }>();
  return results.map((r) => ({ address: r.address, made: r.made, working: r.place !== null }));
}

/** A page of a box: what is in it and not dealt with, newest first. It goes through a bounded piece of the address's mail,
    so a page can be short, or empty, and still not be the last. */
export async function boxPage(db: D1Database, address: string, after: string | null, limit: number): Promise<{ items: Item[]; next: string | null } | null> {
  const place = after === null ? null : /^(\d{1,15})\.([0-9a-f]{32})$/.exec(after);
  if (after !== null && !place) return null;
  const n = Math.min(200, Math.max(1, Math.floor(limit) || 200));
  const { results } = await db
    .prepare(
      `SELECT i.at AS place, i.msg AS pid, ${COLUMNS} FROM (SELECT at, msg FROM in_box WHERE address = ?1 ${place ? "AND (at, msg) < (?3, ?4)" : ""} ORDER BY at DESC, msg DESC LIMIT ?2) i
       CROSS JOIN messages m ON m.id = i.msg CROSS JOIN changes c ON c.kind = 'msg' AND c.id = m.id ORDER BY i.at DESC, i.msg DESC`,
    )
    .bind(address.toLowerCase(), n, ...(place ? [Number(place[1]), place[2]!] : []))
    .all<Row & { place: number; pid: string }>();
  const last = results.at(-1);
  return {
    items: results.filter((r) => r.state === "live" && r.boxed === 1 && r.done_at === null && r.junk === null).map(itemOf),
    next: last && results.length === n ? `${last.place}.${last.pid}` : null,
  };
}

/** Every address of the owner's that mail has come to, from the index, one step for each. */
export async function reachedAddresses(db: D1Database): Promise<string[]> {
  const { results } = await db
    .prepare(
      `WITH RECURSIVE a(x) AS (SELECT min(address) FROM in_box UNION ALL SELECT (SELECT min(address) FROM in_box WHERE address > a.x) FROM a WHERE a.x IS NOT NULL LIMIT 2001)
       SELECT x FROM a WHERE x IS NOT NULL`,
    )
    .all<{ x: string }>();
  return results.map((r) => r.x);
}
