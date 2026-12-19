// The side of rules that arriving mail meets (RULE-01, RULE-02): which rule a new message is under, and what that does
// to it. Apart from src/sort/rules.ts so that keeping a message needs nothing of operations.

const DAY = 86_400_000;

/** Where a rule sends new mail: to Done, or to Done and expiring 30 days after the vault received it. */
export const GOES_TO = ["done", "expire30"] as const;
export type GoesTo = (typeof GOES_TO)[number];
/** How long "expire30" gives mail, from when the vault received it. */
export const RULED_DAYS = 30;

const domainOf = (a: string) => a.slice(a.lastIndexOf("@") + 1);
/** The domain is one of the owner's, or under one. */
export const under = (domain: string, own: string[]) => own.some((d) => domain === d || domain.endsWith(`.${d}`));

/** Whether this sender claims one of the owner's domains: its mail is never ruled (RULE-02). */
export const claimsOwn = (sender: string, own: string[]): boolean => under(domainOf(sender.trim().toLowerCase()), own);

/**
 * The rule a new message is under, if any (RULE-01, RULE-02). `senders` are what it may be ruled on by, as marksOf
 * gives them: its address, then each domain above it, the nearest first. The address's own rule comes first, then the
 * nearest domain's, then `left`: a left list's choice for what it sends after (UNS-05). A block on any of them is Junk,
 * which beats every rule; and a contact's own address beats a rule on its domain. `onlyLeft`: the sender claims one of
 * the owner's domains, so no rule takes it, but the list the owner left still sends it where they chose. One look, from
 * the rules' and rulings' keys.
 */
export async function ruleFor(db: D1Database, senders: string[], left: { mark: string; goes: GoesTo } | null = null, onlyLeft = false): Promise<{ mark: string; goes: GoesTo } | null> {
  if (senders.length === 0 || (onlyLeft && !left)) return null;
  const r = await db
    .prepare(
      `SELECT mark, goes_to FROM (
         SELECT r.mark, r.goes_to, j.key AS k FROM json_each(?1) j CROSS JOIN rules r ON r.mark = j.value
         WHERE ?5 = 0 AND (j.key = 0 OR NOT EXISTS (SELECT 1 FROM rulings c WHERE c.mark = ?2 AND c.what = 'known'))
         UNION ALL SELECT ?3, ?4, 1000 WHERE ?3 IS NOT NULL)
       WHERE NOT EXISTS (SELECT 1 FROM rulings b WHERE b.what = 'block' AND b.mark IN (SELECT value FROM json_each(?1)))
       ORDER BY k LIMIT 1`,
    )
    .bind(JSON.stringify(senders), senders[0], left?.mark ?? null, left?.goes ?? null, onlyLeft ? 1 : 0)
    .first<{ mark: string; goes_to: GoesTo }>();
  return r ? { mark: r.mark, goes: r.goes_to } : null;
}

/**
 * In the batch that writes down that a message fetched from Gmail is here, whole: if a rule sent it to Done and
 * "Archive in Gmail" is on, it leaves Gmail's inbox, as mail marked done does (RULE-01, GML-08). As queueArrived. Also
 * when the vault had it first, by another way, and when its row waited in pending/ and is written later.
 */
export function queueRuled(db: D1Database, msg: string, now: number, linked = false): D1PreparedStatement {
  return db
    .prepare(
      // `linked`: right after the statement that links its Gmail copy, and only if that linked it now
      `INSERT INTO gmail_queue (msg, what, want, first_at, next_at)
       SELECT ?1, 'archive', 1, ?2, ?2 WHERE ${linked ? "changes() > 0 AND " : ""}EXISTS (SELECT 1 FROM prefs WHERE name = 'gmail_archive' AND value = 'true')
         AND EXISTS (SELECT 1 FROM gmail_ids g WHERE g.msg = ?1)
         AND EXISTS (SELECT 1 FROM ruled WHERE msg = ?1) AND EXISTS (SELECT 1 FROM messages WHERE id = ?1 AND state = 'live' AND done_at IS NOT NULL)
       ON CONFLICT (msg, what) DO UPDATE SET want = excluded.want, ver = ver + 1, tries = 0, first_at = excluded.first_at, next_at = excluded.next_at`,
    )
    .bind(msg, now);
}

/** When ruled mail is done, and when it expires: done when the vault received it, whatever date it carries, and for
    "expire30" 30 days after that, unless it was to expire sooner anyway (RULE-01). */
export function ruledMarks(goes: GoesTo, received: number, usual: number | null): { done: number; expires: number | null } {
  return { done: received, expires: goes === "expire30" ? Math.min(usual ?? Infinity, received + RULED_DAYS * DAY) : usual };
}
