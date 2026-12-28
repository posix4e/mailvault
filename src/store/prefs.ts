/** What a swipe can do (ACT-09). "bulk": opens Everything from… its sender (BULK-01). */
export const SWIPES = ["snooze", "done", "toread", "keep", "expire", "nothing", "bulk"] as const;
type Swipe = (typeof SWIPES)[number];
/** What unsubscribing also does with the sender's mail already here (UNS-08). */
export const AFTER_LEAVE = ["done", "expire", "ask"] as const;
type AfterLeave = (typeof AFTER_LEAVE)[number];

export interface Prefs {
  expiryDays: number;
  swipeLeft: Swipe;
  swipeRight: Swipe;
  /** "Archive in Gmail": marking done takes a message out of Gmail's inbox. Off until the owner turns it on (GML-07). */
  gmailArchive: boolean;
  /** Mail fetched from Gmail leaves Gmail's inbox once it is here, whole. Off until the owner turns it on (GML-14). */
  gmailArrive: boolean;
  /** "Move to Gmail's Trash what I expire": with "Archive in Gmail" also on, what the owner expires goes to Gmail's Trash,
      and Undo or Restore takes it back out (GML-16). Off until the owner turns it on; only `true` itself turns it on, under
      a name no earlier build knew, so no older build can turn it on. */
  gmailTrash: boolean;
  /** Inbox mail is looked at for spam and phishing, on the device (JUNK-01). On until the owner turns it off. */
  junkCheck: boolean;
  /** Mail a judge is sure is spam goes to Junk by itself (JUNK-01). On until the owner turns it off. */
  junkAuto: boolean;
  /** What unsubscribing also does: mark the sender's mail done, which is the default, expire it, or ask (UNS-08). */
  afterLeave: AfterLeave;
  /** How many seconds a sent message waits, during which Undo takes it back (SEND-10). Never none. */
  undoSeconds: number;
  /** "Send and mark done": what a reply or a forward answers is marked done once it was sent (SEND-19). Off until the owner turns it on. */
  sendDone: boolean;
  /** The address a new message comes from; "" when none was chosen. */
  sender: string;
  /** What the import has brought besides mail, so that a second run does not bring back what was let go here. */
  broughtBefore: string[];
}

const isUndo = (v: unknown): boolean => typeof v === "number" && Number.isInteger(v) && v >= 5 && v <= 30;
/** What is waited when nobody says otherwise. */
const UNDO = 8;

const CHECKS: Record<keyof Prefs, { name: string; ok: (v: unknown) => boolean }> = {
  expiryDays: { name: "expiry_days", ok: (v) => typeof v === "number" && Number.isInteger(v) && v >= FEWEST && v <= MOST },
  swipeLeft: { name: "swipe_left", ok: (v) => SWIPES.includes(v as Swipe) },
  swipeRight: { name: "swipe_right", ok: (v) => SWIPES.includes(v as Swipe) },
  gmailArchive: { name: "gmail_archive", ok: (v) => typeof v === "boolean" },
  gmailArrive: { name: "gmail_arrive", ok: (v) => typeof v === "boolean" },
  gmailTrash: { name: "gmail_trash", ok: (v) => typeof v === "boolean" },
  junkCheck: { name: "junk_check", ok: (v) => typeof v === "boolean" },
  junkAuto: { name: "junk_auto", ok: (v) => typeof v === "boolean" },
  afterLeave: { name: "after_leave", ok: (v) => AFTER_LEAVE.includes(v as AfterLeave) },
  undoSeconds: { name: "undo_seconds", ok: isUndo },
  sendDone: { name: "send_done", ok: (v) => typeof v === "boolean" },
  broughtBefore: { name: "brought", ok: (v) => Array.isArray(v) && v.length <= 5000 && v.every((x) => typeof x === "string" && x.length <= 300) },
  sender: { name: "sender", ok: (v) => v === "" || (typeof v === "string" && v.length <= 254 && /^[^\s@<>,;"]+@[^\s@<>,;"]+$/.test(v)) },
};

/** The same on every device (SET-03). */
export async function readPrefs(db: D1Database): Promise<Prefs> {
  const { results } = await db.prepare("SELECT name, value FROM prefs").all<{ name: string; value: string }>();
  const v = new Map(results.map((r) => [r.name, r.value]));
  const swipe = (name: string, first: Swipe): Swipe => (SWIPES.includes(v.get(name) as Swipe) ? (v.get(name) as Swipe) : first);
  return { expiryDays: await days(db), swipeLeft: swipe("swipe_left", "snooze"), swipeRight: swipe("swipe_right", "done"), gmailArchive: v.get("gmail_archive") === "true", gmailArrive: v.get("gmail_arrive") === "true", gmailTrash: v.get("gmail_trash") === "true", junkCheck: v.get("junk_check") !== "false", junkAuto: v.get("junk_auto") !== "false", afterLeave: AFTER_LEAVE.includes(v.get("after_leave") as AfterLeave) ? (v.get("after_leave") as AfterLeave) : "done", undoSeconds: isUndo(Number(v.get("undo_seconds"))) ? Number(v.get("undo_seconds")) : UNDO, sendDone: v.get("send_done") === "true", sender: v.get("sender") ?? "", broughtBefore: JSON.parse(v.get("brought") ?? "[]") as string[] };
}

/** Settings sent together are kept all or none (SET-04). A new number of days is for mail still to come. */
export async function writePrefs(db: D1Database, body: Record<string, unknown>): Promise<boolean> {
  const set = Object.entries(body);
  if (set.length === 0 || !set.every(([k, v]) => Object.hasOwn(CHECKS, k) && CHECKS[k as keyof Prefs].ok(v))) return false;
  await db.batch(
    set.map(([k, v]) =>
      db.prepare("INSERT INTO prefs (name, value) VALUES (?1, ?2) ON CONFLICT (name) DO UPDATE SET value = ?2").bind(CHECKS[k as keyof Prefs].name, typeof v === "object" ? JSON.stringify(v) : String(v)),
    ),
  );
  return true;
}

const FEWEST = 1;
const MOST = 3650;

/** How many days mail is kept when nobody says otherwise (LIFE-01). */
export async function days(db: D1Database): Promise<number> {
  const row = await db.prepare("SELECT value FROM prefs WHERE name = 'expiry_days'").first<{ value: string }>();
  return daysOf(row?.value);
}

/** The number of days a stored `expiry_days` says, or 90. */
export function daysOf(value: string | undefined): number {
  const n = Number(value);
  return Number.isInteger(n) && n >= FEWEST && n <= MOST ? n : 90;
}

/** How many rules there are, kept beside the settings so that arriving mail asks for rules only when there are some,
    in the look it makes for the days anyway (src/store/ingest.ts). Not a setting: no device sends or reads it. */
export const RULES_COUNT = "rules";
