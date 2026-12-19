// What a message yields besides its row: search words, invitations, and whose mail it was.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import foldTable from "../../lean/Vault/fold.txt?raw";
import letterTable from "../../lean/Vault/letters.txt?raw";
import { derive, type Envelope } from "../../src/derive";
import { card, fold, letters, own, SEARCHED, table, words, type Card } from "../../src/derive/card";
import { tick } from "../../src/jobs/tick";
import { GRACE } from "../../src/ops/act";
import { DAY, fromBase64, ingest, replayPending } from "../../src/store/ingest";
import { newest } from "../../src/sync/log";
import { openItem } from "../support/open";
import { arrive, freshVault, letter, stores, T0, unreliable } from "../support/vault";

let key: CryptoKeyPair;
beforeEach(async () => void (key = await freshVault()));
const bytes = (...lines: string[]) => new TextEncoder().encode(lines.join("\r\n"));
const invite = (uid: string, how: string[], id = `${uid}@x`) =>
  bytes("From: Nadia <nadia@arch.example>", "To: owner@mine.example", "Subject: Site walk", `Message-ID: <${id}>`, "MIME-Version: 1.0", 'Content-Type: multipart/mixed; boundary="x"', "",
    "--x", "Content-Type: text/plain", "", "Thursday", "--x", ...how, "", "BEGIN:VCALENDAR", "BEGIN:VEVENT", `UID:${uid.slice(0, 9)}`, ` ${uid.slice(9)}`, "SUMMARY:Walk", "END:VEVENT", "END:VCALENDAR", "--x--", "");
const cards = async () => (await env.DB.prepare("SELECT msg, at, epoch, sealed FROM cards ORDER BY msg").all<{ msg: string; at: number; epoch: number; sealed: number[] }>()).results;

describe("the search card", () => {
  it("folds case, accents and width, the same a character at a time, as Lean's table has it", () => {
    expect(["Ünïcödé", "ＦＵＬＬ　ｗｉｄｔｈ", "Straße", "ΟΔΟΣ οδος", "Ёлка", "한국어", "ﬁne ②"].map(words)).toEqual(["unicode", "full width", "strasse", "οδοσ οδοσ", "елка", "한국어", "fine 2"]);
    expect(table()).toBe(foldTable);
    expect(letters()).toBe(letterTable);
    const all = "Crème Brûlée ﷺ 한글 ΆΈ ǅ İstanbul";
    expect([...all].map(fold).join("")).toBe(fold(all));
  });

  it("takes the writer's own words: not what they quote, nor how they sign", () => {
    const text = ["I agree.", "", "On Tue, 15 Dec 2026 at 10:00, Maya wrote:", "> The old plan", ">> older", "And one thing more:", "bring the keys.", "-- ", "Alex, Chief of Chairs"].join("\r\n");
    expect(words(own(text))).toBe("i agree and one thing more bring the keys");
  });

  it("holds the people, the subject, the list, the files and the beginning of the text", async () => {
    const d = await derive(bytes(
      "From: =?utf-8?q?Ana_Mar=C3=ADa?= <Ana@Press.example>", "To: Owner <owner@mine.example>", "Cc: Bo <bo@x.example>", "Subject: Proofs, round 2", "List-Id: Press list <press.lists.example>", "MIME-Version: 1.0",
      'Content-Type: multipart/mixed; boundary="x"', "", "--x", "Content-Type: text/plain; charset=utf-8", "", `Début ${"mot ".repeat(2000)}fin`, "--x", "Content-Type: application/pdf", 'Content-Disposition: attachment; filename="Final_proof.pdf"', "", "x", "--x--", ""));
    expect(d.card.p).toEqual([["f", "ana maria", "ana@press.example"], ["t", "owner", "owner@mine.example"], ["t", "bo", "bo@x.example"]]);
    expect([d.card.s, d.card.f, d.card.l.includes("press lists example"), d.card.t.startsWith("debut mot"), d.card.t.includes("fin"), d.card.t.length <= SEARCHED, d.card.i]).toEqual(["proofs round 2", ["final proof pdf"], true, true, false, true, undefined]);
    expect(d.envelope.auto).toBe(true);
  });

  it("is stored sealed with a new message, once, also when D1 wrote it only later", async () => {
    const { db, next } = unreliable(env.DB);
    next("refuse");
    const { id } = await arrive({ subject: "Zanzibar" }, undefined, T0, { ...stores, DB: db });
    expect(await cards()).toEqual([]);
    await replayPending({ ...stores, DB: env.DB });
    await arrive({ subject: "Zanzibar" }, "other@mine.example");
    const [c, more] = await cards();
    expect([c!.msg, c!.at, more]).toEqual([id, T0, undefined]);
    expect((await openItem<Card>(key, "card", id, 1, new Uint8Array(c!.sealed))).s).toBe("zanzibar");
    await expect(openItem(key, "envelope", id, 1, new Uint8Array(c!.sealed))).rejects.toThrow();
    // a device has made a piece of it: a copy that comes again does not bring it back
    await env.DB.prepare("DELETE FROM cards").run();
    await arrive({ subject: "Zanzibar" }, "third@mine.example");
    expect(await cards()).toEqual([]);
  });

  it("goes with the message when that is erased", async () => {
    await ingest(stores, { raw: invite("walk-1234567", ["Content-Type: text/calendar"]), address: "owner@mine.example", folder: "in", at: T0 });
    await tick(stores, T0 + 91 * DAY);
    expect(await cards()).toHaveLength(1);
    await tick(stores, T0 + 91 * DAY + GRACE);
    expect([await cards(), (await env.DB.prepare("SELECT * FROM events").all()).results]).toEqual([[], []]);
  });
});

describe("what else a message says of itself", () => {
  it("an invitation is found inline, attached, or under a name alone, and its event by the same mark in each", async () => {
    const ways = [["Content-Type: text/calendar; method=REQUEST"], ["Content-Type: application/ics", "Content-Disposition: attachment; filename=invite.ics"], ["Content-Type: application/octet-stream", 'Content-Disposition: attachment; filename="Invite.ICS"']];
    for (const [i, how] of ways.entries()) {
      const { id } = await ingest(stores, { raw: invite("walk-1234567", how, `${i}@x`), address: "owner@mine.example", folder: "in", at: T0 + i });
      const item = (await newest(env.DB)).items.find((x) => x.id === id)!;
      const e = await openItem<Envelope>(key, "envelope", id, 1, fromBase64(item.envelope!));
      expect([i, e.invite, e.attachments[e.invite!]!.bytes > 50]).toEqual([i, 0, true]);
    }
    await ingest(stores, { raw: invite("other-7654321", ways[0]!), address: "owner@mine.example", folder: "in", at: T0 });
    const { results } = await env.DB.prepare("SELECT mark, count(*) AS n FROM events GROUP BY mark ORDER BY n").all<{ mark: string; n: number }>();
    expect(results.map((r) => r.n)).toEqual([1, 3]);
    expect(results.map((r) => r.mark).join()).not.toContain("walk");
  });

  it("a broken calendar hides nothing", async () => {
    const d = await derive(bytes("From: a@b.example", "Subject: x", "MIME-Version: 1.0", "Content-Type: text/calendar", "", "BEGIN:VCAL\u0000", "UID", "UID:", `UID:${"x".repeat(5000)}`));
    expect([d.envelope.subject, d.events]).toEqual(["x", []]);
  });

  it("mail fetched from an account is the address's that its headers name; with none, the account's", async () => {
    await env.DB.prepare("INSERT INTO owned (name, kind) VALUES ('mine.example', 'domain'), ('me@elsewhere.example', 'address'), ('owner@gmail.example', 'gmail')").run();
    const fetched = async (id: string, ...headers: string[]) => {
      const raw = bytes("From: GitHub <noreply@github.example>", ...headers, `Message-ID: <${id}>`, "Subject: x", "", id);
      const got = await ingest(stores, { raw, address: "Owner@gmail.example", folder: "in", at: T0, fetched: true });
      return (await newest(env.DB)).items.find((i) => i.id === got.id)!.addresses;
    };
    expect(await fetched("1", "To: project <project@noreply.github.example>", "Delivered-To: owner@gmail.example", "X-Forwarded-To: ci@mine.example")).toEqual(["ci@mine.example"]);
    expect(await fetched("2", "To: me@elsewhere.example, stranger@elsewhere.example", "Cc: Bills <bills@mine.example>")).toEqual(["me@elsewhere.example", "bills@mine.example"]);
    expect(await fetched("3", "To: owner@gmail.example")).toEqual(["owner@gmail.example"]);
    expect(await fetched("4", "Received: from a by b for <box@mine.example>; Wed, 16 Dec 2026 12:00:00 +0000", "To: list@other.example")).toEqual(["box@mine.example"]);
    // a workflow run's notice says whose it is only in GitHub's header; and an address in a box is the owner's, whatever its domain
    await env.DB.prepare("INSERT INTO boxes (address, state, made_at) VALUES ('colleague@their.example', 'on', 1), ('gone@their.example', 'going', 1)").run();
    expect(await fetched("5", "To: repo <repo@noreply.github.example>", "Cc: CI activity <ci_activity@noreply.github.example>", "X-GitHub-Recipient-Address: Colleague@their.example")).toEqual(["colleague@their.example"]);
    expect(await fetched("6", "To: someone@their.example", "X-GitHub-Recipient-Address: gone@their.example")).toEqual(["owner@gmail.example"]);
    // the same message, come directly: what it names is not where it went
    await ingest(stores, { raw: letter({ id: "d@x" }), address: "direct@mine.example", folder: "in", at: T0 });
    expect((await newest(env.DB)).items.some((i) => i.addresses?.join() === "direct@mine.example")).toBe(true);
  });

  it("one whose body is elsewhere is kept as its headers, with the size of the whole", async () => {
    const { id } = await ingest(stores, { raw: bytes("From: a@b.example", "Subject: Huge", "Message-ID: <h@x>", "", ""), address: "owner@mine.example", folder: "in", at: T0, missing: 48_000_000 });
    const item = (await newest(env.DB)).items.find((i) => i.id === id)!;
    const e = await openItem<Envelope>(key, "envelope", id, 1, fromBase64(item.envelope!));
    expect([e.subject, e.missing, item.size]).toEqual(["Huge", 48_000_000, 48_000_000]);
    expect(card(e, "").s).toBe("huge");
  });
});
