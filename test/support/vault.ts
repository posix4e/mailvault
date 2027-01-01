import { env } from "cloudflare:test";
import { ingest, type Outcome, type Stores } from "../../src/store/ingest";
import { newKey } from "./open";

export const T0 = Date.UTC(2026, 11, 16, 12);
export const stores = env as unknown as Stores;

/** A vault set up with a key the test holds, and nothing in it. */
export async function freshVault(): Promise<CryptoKeyPair> {
  await empty();
  const { pair, point } = await newKey();
  await env.DB.prepare("INSERT INTO epochs (epoch, public_key, started_at) VALUES (1, ?1, ?2)").bind(point, T0).run();
  return pair;
}

/** Nothing at all: a vault nobody has set up. */
export async function empty(): Promise<void> {
  const tables = ["sessions", "notices", "notified", "epoch_keys", "holders", "epochs", "messages", "claims", "changes", "ops", "op_items", "prefs", "jobs", "cards", "events", "owned", "gmail_ids", "moved", "pieces", "in_box", "gmail_accounts", "gmail_todo", "gmail_doubts", "gmail_queue", "gmail_did", "gmail_starts", "drafts", "draft_files", "sends", "echoes", "rulings", "caught", "boxes", "came", "told", "leases", "rules", "ruled", "lists", "list_of", "left_lists", "splits", "asks", "fronts"];
  // each delete below goes round the triggers, so the tallies are set back by hand
  await env.DB.prepare("UPDATE tallies SET every = 0, inbox = 0, toread = 0, done = 0, sent = 0, junk = 0").run();
  await env.DB.batch(tables.map((t) => env.DB.prepare(`DELETE FROM ${t}`)));
  await env.DB.prepare("UPDATE tries SET wrong = 0, next_at = 0").run();
  for (;;) {
    const { objects } = await env.MAIL.list();
    if (objects.length === 0) break;
    await env.MAIL.delete(objects.map((o) => o.key));
  }
}

export interface Letter {
  subject?: string;
  from?: string;
  text?: string;
  id?: string | null;
  received?: string;
  extra?: string;
}

export function letter(l: Letter = {}): Uint8Array {
  const lines = [
    `Received: from ${l.received ?? "one.example"} by two.example; Wed, 16 Dec 2026 12:00:00 +0000`,
    `From: ${l.from ?? "Maya Lindqvist <maya@press.example>"}`,
    "To: Owner <owner@mine.example>",
    `Subject: ${l.subject ?? "Proof pages"}`,
    "Date: Wed, 16 Dec 2026 11:59:00 +0000",
    ...(l.id === null ? [] : [`Message-ID: <${l.id ?? "proofs-1@press.example"}>`]),
    ...(l.extra ? [l.extra] : []),
    "Content-Type: text/plain; charset=utf-8",
    "",
    l.text ?? "The proof pages are attached to nothing at all.",
    "",
  ];
  return new TextEncoder().encode(lines.join("\r\n"));
}

export const arrive = (l: Letter = {}, address = "owner@mine.example", at = T0, on: Stores = stores): Promise<Outcome> =>
  ingest(on, { raw: letter(l), address, folder: "in", at });

/** A D1 that can be made to fail, or to write and then lose its answer, at the next batch. */
export function unreliable(db: D1Database): { db: D1Database; next: (how: "refuse" | "lose-the-answer") => void } {
  let how: "refuse" | "lose-the-answer" | null = null;
  const proxy = new Proxy(db, {
    get(target, name) {
      if (name === "batch") {
        return async (statements: D1PreparedStatement[]) => {
          const now = how;
          how = null;
          if (now === "refuse") throw new Error("D1_ERROR: overloaded");
          const result = await target.batch(statements);
          if (now === "lose-the-answer") throw new Error("D1_ERROR: network connection lost");
          return result;
        };
      }
      const value = Reflect.get(target, name) as unknown;
      return typeof value === "function" ? (value as (...a: unknown[]) => unknown).bind(target) : value;
    },
  });
  return { db: proxy, next: (h) => (how = h) };
}
