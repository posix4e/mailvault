// Writing and sending, with a stand-in for Cloudflare's Email Sending and test/support/google.ts for Gmail.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { api } from "../../src/api";
import { derive } from "../../src/derive";
import { drain } from "../../src/gmail/drain";
import { tick } from "../../src/jobs/tick";
import { importPublicKey, seal } from "../../src/seal/hpke";
import { pieceNonce } from "../../src/seal/item";
import { A_DAY } from "../../src/send/send";
import { PIECE } from "../../src/send/drafts";
import { compose, quoted, word } from "../../src/send/mime";
import { DAY, fromBase64, ingest, toBase64 } from "../../src/store/ingest";
import { Holder, lock, owner, setUpVault, type Answer, type Set } from "../support/client";
import { CLIENT, Google, REDIRECT, SECRET, VERIFIER } from "../support/google";
import { openItem, openObject } from "../support/open";
import { empty, letter, stores, T0, unreliable } from "../support/vault";

const utf8 = (s: string) => new TextEncoder().encode(s);
const hex = () => [...crypto.getRandomValues(new Uint8Array(16))].map((b) => b.toString(16).padStart(2, "0")).join("");
const ME = "owner@mine.example";
const GMAIL = "owner@gmail.example";

type Built = { from: unknown; to?: unknown[]; cc?: unknown[]; bcc?: unknown[]; subject: string; text: string; headers: Record<string, string>; attachments?: { filename: string; type: string; content: Uint8Array }[] };
/** Cloudflare's side: what it was given, and how it answers. */
class Mailer {
  got: Built[] = [];
  how: (() => Promise<void>) | null = null;
  send = async (m: unknown) => {
    const how = this.how;
    this.how = null;
    if (how) await how();
    this.got.push(m as Built);
    return { messageId: `<wire-${this.got.length}@cloudflare-smtp.example>` } as EmailSendResult;
  };
  /** What arrives at a recipient: Cloudflare writes the message itself, with a Message-ID of its own. */
  arrived(i = 0, change: (text: string) => string = (t) => t): Uint8Array {
    const m = this.got[i]!;
    const address = (p: unknown) => (typeof p === "string" ? p : `"${(p as { name: string }).name}" <${(p as { email: string }).email}>`);
    const files = m.attachments ?? [];
    const text = `Content-Type: text/plain; charset="utf-8"\r\nContent-Transfer-Encoding: base64\r\n\r\n${toBase64(utf8(change(m.text)))}\r\n`;
    const head = [`From: ${address(m.from)}`, `To: ${(m.to ?? []).map(address).join(", ")}`, `Subject: ${word(m.subject)}`, "Date: Wed, 16 Dec 2026 12:00:07 +0000", `Message-ID: <wire-${i + 1}@cloudflare-smtp.example>`, ...Object.entries(m.headers).map(([k, v]) => `${k}: ${v}`), "MIME-Version: 1.0"].join("\r\n");
    if (files.length === 0) return utf8(`${head}\r\n${text}`);
    return utf8(`${head}\r\nContent-Type: multipart/mixed; boundary=XX\r\n\r\n--XX\r\n${text}${files.map((f) => `--XX\r\nContent-Type: ${f.type}; name="${f.filename}"\r\nContent-Disposition: attachment; filename="${f.filename}"\r\nContent-Transfer-Encoding: base64\r\n\r\n${toBase64(f.content)}\r\n`).join("")}--XX--\r\n`);
  }
}

let v: Set;
let g: Google;
let mail: Mailer;
let db: D1Database;
const on = () => ({ ...stores, DB: db, MAIL: env.MAIL, EMAIL: mail, GMAIL_SECRET: "a gmail secret for the tests and nothing else", GOOGLE: g.ask });

async function ask(method: string, path: string, body?: unknown, now = T0, as: Holder = v.phone): Promise<Answer> {
  const request = new Request(`https://vault.example${path}`, {
    method, headers: { "x-mailvault-credential": `Vault ${toBase64(as.secret)}` }, ...(body === undefined ? {} : { body: body instanceof Uint8Array ? (body as Uint8Array<ArrayBuffer>) : JSON.stringify(body) }),
  });
  const r = await api(request, new URL(request.url), on(), owner, now);
  return { status: r.status, ...((await r.json()) as object) } as Answer;
}

const pair = () => v.phone.epochs.get(1)!;
const sealed = async (id: string, what: string) => toBase64(await seal(await importPublicKey(new Uint8Array((await crypto.subtle.exportKey("raw", pair().publicKey)) as ArrayBuffer)), utf8("MailVault 3"), utf8(`draft\n${id}\n1`), utf8(what)));
async function draft(what = "words", now = T0, as: Holder = v.phone): Promise<string> {
  const id = hex();
  expect(await ask("POST", "/api/drafts", { id, was: 0, epoch: 1, sealed: await sealed(id, what) }, now, as)).toMatchObject({ ok: true, version: 1 });
  return id;
}
const message = (d: string, more: object = {}) => ({
  id: hex(), draft: d, was: 1, from: { name: "Owner", address: ME }, to: [{ name: "Maya Lindqvist", address: "maya@press.example" }], cc: [], bcc: [], subject: "Proof pages", text: "They look right.\nOwner",
  inReplyTo: "", references: [], files: [], ...more,
});
const list = async () => (await ask("GET", "/api/drafts")).drafts as { id: string; state: string; version: number; sealed: string; send?: { id: string; state: string; code: string | null } }[];
const items = async () => (await ask("GET", "/api/mail")).items as { id: string; folder: string; envelope: string; returned?: true; state: string; addresses: string[] }[];
const open = async (m: { id: string; envelope: string }) => openItem<{ messageId: string; subject: string }>(pair(), "envelope", m.id, 1, fromBase64(m.envelope));
async function assistant(abilities: string[]): Promise<Holder> {
  const h = await Holder.make("Claude");
  const keys = abilities.includes("read") ? [await lock(1, pair(), h)] : [];
  expect(await v.phone.ask("POST", "/api/assistants", { assistant: h.note(), abilities, keys })).toMatchObject({ ok: true });
  return h;
}

beforeEach(async () => {
  await empty();
  v = await setUpVault();
  g = new Google();
  mail = new Mailer();
  db = env.DB;
  await env.DB.prepare("INSERT INTO owned (name, kind, sends) VALUES ('mine.example', 'domain', 1)").run();
});

describe("drafts", () => {
  it("SEND-03: what is written is kept sealed, changed from the version the writer had, and told to every device", async () => {
    const at = (await ask("GET", "/api/log?after=0")).next as number;
    const id = await draft("Dear Maya, the plates");
    const log = await ask("GET", `/api/log?after=${at}`);
    expect(log.drafts).toBe(true);
    expect((await ask("GET", `/api/log?after=${log.next}`)).drafts).toBeUndefined();
    expect(await ask("POST", "/api/drafts", { id, was: 1, epoch: 1, sealed: await sealed(id, "Dear Maya, the plates are here") }, T0 + 1)).toMatchObject({ ok: true, version: 2 });
    const [d] = await list();
    expect(d).toMatchObject({ id, state: "draft", version: 2 });
    const { open: openRaw } = await import("../support/open");
    expect(new TextDecoder().decode(await openRaw(pair(), utf8("MailVault 3"), utf8(`draft\n${id}\n1`), fromBase64(d!.sealed)))).toBe("Dear Maya, the plates are here");
    // no word of it in the stores, and it is there long after mail would have expired
    expect(JSON.stringify((await env.DB.prepare("SELECT * FROM drafts").all()).results)).not.toContain("plates");
    await tick(on(), T0 + 400 * DAY);
    expect(await list()).toHaveLength(1);
  });

  it("SEND-04: changed in two places, the second is told and nothing is written over; a repeat after a lost answer is the same answer", async () => {
    const id = await draft("one");
    const mine = { id, was: 1, epoch: 1, sealed: await sealed(id, "from the phone") };
    const theirs = { id, was: 1, epoch: 1, sealed: await sealed(id, "from the pad") };
    expect(await ask("POST", "/api/drafts", mine)).toMatchObject({ ok: true, version: 2 });
    expect(await ask("POST", "/api/drafts", mine)).toMatchObject({ ok: true, version: 2 });
    expect(await ask("POST", "/api/drafts", theirs)).toMatchObject({ status: 409, error: "changed", version: 2 });
    expect((await list())[0]!.sealed).toBe(mine.sealed);
    expect(await ask("POST", "/api/drafts/drop", { id, was: 1 })).toMatchObject({ error: "changed" });
    expect(await ask("POST", "/api/drafts/drop", { id, was: 2 })).toMatchObject({ ok: true });
    expect(await ask("POST", "/api/drafts/drop", { id, was: 2 })).toMatchObject({ ok: true });
    expect(await list()).toEqual([]);
    expect(await ask("POST", "/api/drafts", { ...theirs, was: 3 })).toMatchObject({ error: "gone" });
  });

  it("an assistant makes drafts, and changes or deletes only its own that the owner has not touched [CLI-04]", async () => {
    const claude = await assistant(["read", "draft"]);
    const owners = await draft("the owner's");
    expect(await ask("POST", "/api/drafts", { id: owners, was: 1, epoch: 1, sealed: await sealed(owners, "x") }, T0, claude)).toMatchObject({ status: 403, error: "not-yours" });
    expect(await ask("POST", "/api/drafts/drop", { id: owners, was: 1 }, T0, claude)).toMatchObject({ error: "not-yours" });
    const id = hex();
    const first = { id, was: 0, epoch: 1, sealed: await sealed(id, "a suggestion") };
    expect(await ask("POST", "/api/drafts", first, T0, claude)).toMatchObject({ ok: true, version: 1 });
    expect(await ask("POST", "/api/drafts", first, T0, claude)).toMatchObject({ ok: true, version: 1 });
    expect(await list()).toHaveLength(2);
    expect(await ask("POST", "/api/drafts", { ...first, was: 1, sealed: await sealed(id, "a better one") }, T0, claude)).toMatchObject({ ok: true, version: 2 });
    expect(await ask("POST", "/api/drafts", { ...first, was: 2, sealed: await sealed(id, "the owner's hand") })).toMatchObject({ ok: true, version: 3 });
    expect(await ask("POST", "/api/drafts", { ...first, was: 3, sealed: await sealed(id, "again") }, T0, claude)).toMatchObject({ error: "not-yours" });
    expect(await ask("POST", "/api/drafts/drop", { id, was: 3 }, T0, claude)).toMatchObject({ error: "not-yours" });
    for (let i = 1; i < 50; i++) await draft(`${i}`, T0, claude);
    const more = hex();
    expect(await ask("POST", "/api/drafts", { id: more, was: 0, epoch: 1, sealed: await sealed(more, "one too many") }, T0, claude)).toMatchObject({ status: 429, error: "wait" });
  });

  it("CLI-06: no assistant can send, whatever it was given", async () => {
    const claude = await assistant(["read", "draft", "act"]);
    const d = await draft("its own", T0, claude);
    for (const [path, body] of [["/api/send", message(d)], ["/api/send/settle", { id: hex(), sent: true }], ["/api/senders", { domain: "mine.example", sends: true }]] as const) {
      expect(await ask("POST", path, body, T0, claude)).toMatchObject({ status: 403, error: "not-allowed" });
    }
    expect(await ask("POST", "/api/ops", { op: hex(), do: { act: "expire", ids: [hex()] } }, T0, claude)).toMatchObject({ status: 403, error: "not-allowed" });
    expect(mail.got).toEqual([]);
    // what it did, and when, is the owner's to see (CLI-14)
    const { id } = await ingest(on(), { raw: letter(), address: ME, folder: "in", at: T0 });
    await ask("POST", "/api/ops", { op: hex(), do: { act: "toread", ids: [id] } }, T0 + 5, claude);
    expect((await ask("GET", `/api/did?who=${claude.id}`)).did).toMatchObject([{ at: T0 + 5, act: "toread", n: 1, ids: [id] }, { at: T0, act: "draft", n: 1, ids: [d] }]);
    // the owner sends it as their own
    expect(await ask("POST", "/api/send", message(d))).toMatchObject({ state: "sent" });
  });
});

describe("sending", () => {
  it("the message a list asks for to unsubscribe goes out as any other, and does not make the list a contact [UNS-10]", async () => {
    const known = async () => (await env.DB.prepare("SELECT count(*) AS n FROM rulings WHERE what = 'known'").first<{ n: number }>())!.n;
    const leaving = message(await draft("unsubscribe"), { to: [{ name: "", address: "leave-1234@lists.shop.example" }], subject: "unsubscribe", text: "", unsubscribe: true });
    expect(await ask("POST", "/api/send", leaving)).toMatchObject({ ok: true, state: "sent" });
    expect(mail.got[0]).toMatchObject({ to: ["leave-1234@lists.shop.example"], subject: "unsubscribe" });
    expect(await known()).toBe(0);
    // an ordinary message to the same address does, as before
    expect(await ask("POST", "/api/send", message(await draft(), { to: [{ name: "", address: "leave-1234@lists.shop.example" }] }))).toMatchObject({ state: "sent" });
    expect(await known()).toBe(1);
    expect((await ask("POST", "/api/send", message(await draft(), { unsubscribe: "yes" }))).error).toBe("bad-request");
  });

  it("the sealed copy is in Sent before the message leaves, with the Bcc that nobody else gets [SEND-12]", async () => {
    const d = await draft();
    let there: string[] = [];
    mail.how = async () => void (there = (await items()).map((m) => m.folder));
    const got = await ask("POST", "/api/send", message(d, { cc: [{ name: "", address: "print@press.example" }], bcc: [{ name: "Quiet", address: "quiet@mine.example" }, { name: "", address: "MAYA@press.example" }] }));
    expect(got).toMatchObject({ ok: true, state: "sent" });
    expect(there).toEqual(["sent"]);
    // whoever it went to is someone the owner knows; the Bcc is not named to the vault (JUNK-10)
    expect((await env.DB.prepare("SELECT count(*) AS n FROM rulings WHERE what = 'known'").first<{ n: number }>())!.n).toBe(2);
    expect(mail.got[0]).toMatchObject({ from: { name: "Owner", email: ME }, to: [{ name: "Maya Lindqvist", email: "maya@press.example" }], cc: ["print@press.example"], bcc: [{ name: "Quiet", email: "quiet@mine.example" }], subject: "Proof pages", text: "They look right.\nOwner" });
    expect(JSON.stringify(mail.got[0]!.headers)).not.toContain("quiet");
    const object = new Uint8Array(await (await env.MAIL.get(`m/${got.msg}`))!.arrayBuffer());
    const original = new TextDecoder().decode((await openObject(pair(), got.msg as string, object)).find((p) => p.name === "original")!.bytes);
    expect(original).toContain('Bcc: "Quiet" <quiet@mine.example>');
    // a later reply to it names the id that really went out
    expect((await open((await items())[0]!)).messageId).toBe("<wire-1@cloudflare-smtp.example>");
    // it left Drafts everywhere, with nothing of it staying
    expect(await list()).toEqual([]);
    expect(await env.DB.prepare("SELECT state, sealed FROM drafts").first()).toEqual({ state: "gone", sealed: null });
  });

  it("sent at most once: asked again, from two devices, and with the answer lost at each step [SEND-11]", async () => {
    const d = await draft();
    const m = message(d);
    const [a, b] = await Promise.all([ask("POST", "/api/send", m), ask("POST", "/api/send", { ...m, id: hex() })]);
    expect([a, b].filter((x) => x.ok)).toHaveLength(1);
    expect([a, b].find((x) => !x.ok)).toMatchObject({ error: "already" });
    expect(mail.got).toHaveLength(1);
    // the same request again, at the same time and later
    const d2 = await draft();
    const m2 = message(d2);
    const same = await Promise.all([ask("POST", "/api/send", m2), ask("POST", "/api/send", m2), ask("POST", "/api/send", m2)]);
    expect(same.every((x) => x.ok)).toBe(true);
    expect(await ask("POST", "/api/send", m2)).toMatchObject({ state: "sent" });
    expect(mail.got).toHaveLength(2);
    expect(await items()).toHaveLength(2);
    // each D1 batch on the way refused, or done and its answer lost; then the device asks again until it is told
    for (const how of ["refuse", "lose-the-answer"] as const) {
      for (let step = 0; step < 4; step++) {
        const id = await draft(`${how} ${step}`);
        const ms = message(id);
        const u = unreliable(env.DB);
        let n = 0;
        db = new Proxy(u.db, { get: (t, k) => (k === "batch" ? (s: D1PreparedStatement[]) => (n++ === step && u.next(how), (t as D1Database).batch(s)) : ((x) => (typeof x === "function" ? (x as Function).bind(t) : x))(Reflect.get(t, k))) });
        const before = mail.got.length;
        await ask("POST", "/api/send", ms);
        db = env.DB;
        for (let i = 0; i < 3; i++) await ask("POST", "/api/send", ms);
        await tick(on(), T0 + 20 * 60_000);
        const end = await ask("POST", "/api/send", ms);
        const went = mail.got.length - before;
        expect(went, `${how} at ${step}`).toBeLessThanOrEqual(1);
        // never sent and called refused, and never unsent and called sent
        if (end.state === "refused") expect(went, `${how} at ${step}`).toBe(0);
        if (end.state === "sent") expect(went, `${how} at ${step}`).toBe(1);
        expect(["sent", "refused", "unknown"]).toContain(end.state);
        const still = (await list()).find((x) => x.id === id);
        expect(still?.state ?? "gone", `${how} at ${step}`).toBe(end.state === "sent" ? "gone" : end.state === "refused" ? "draft" : "sending");
      }
    }
  });

  it("SEND-13: refused, it is a draft again with the reason and not in Sent; unknown, it is never sent again by itself, and the owner says", async () => {
    const d = await draft();
    mail.how = () => Promise.reject(Object.assign(new Error("maya@press.example is suppressed"), { code: "E_RECIPIENT_SUPPRESSED" }));
    expect(await ask("POST", "/api/send", message(d))).toMatchObject({ ok: true, state: "refused", code: "E_RECIPIENT_SUPPRESSED" });
    expect(await items()).toEqual([]);
    expect(await list()).toMatchObject([{ id: d, state: "draft", version: 2, send: { state: "refused", code: "E_RECIPIENT_SUPPRESSED" } }]);
    await tick(on(), T0 + 60_000);
    expect((await env.MAIL.list({ prefix: "m/" })).objects).toEqual([]);
    // no answer: it may have gone
    mail.how = () => Promise.reject(new TypeError("network connection lost"));
    const m = message(d, { was: 2 });
    expect(await ask("POST", "/api/send", m, T0 + 1000)).toMatchObject({ state: "unknown", code: "no-answer" });
    for (let i = 1; i < 5; i++) await tick(on(), T0 + i * 3_600_000);
    expect(await ask("POST", "/api/send", m)).toMatchObject({ state: "unknown" });
    expect(await ask("POST", "/api/send", { ...m, id: hex() })).toMatchObject({ error: "already" });
    expect(mail.got).toHaveLength(0);
    expect(await list()).toMatchObject([{ state: "sending", send: { state: "unknown" } }]);
    // "send again" makes it a draft once more; "it was sent" ends it
    expect(await ask("POST", "/api/send/settle", { id: m.id, sent: false })).toMatchObject({ state: "refused", code: "again" });
    expect(await list()).toMatchObject([{ state: "draft", version: 3 }]);
    expect(await items()).toEqual([]);
    mail.how = () => Promise.reject(Object.assign(new Error(), { code: "E_INTERNAL_SERVER_ERROR" }));
    const last = message(d, { was: 3 });
    expect(await ask("POST", "/api/send", last)).toMatchObject({ state: "unknown", code: "E_INTERNAL_SERVER_ERROR" });
    expect(await ask("POST", "/api/send/settle", { id: last.id, sent: true })).toMatchObject({ state: "sent" });
    expect(await list()).toEqual([]);
    expect(await items()).toHaveLength(1);
  });

  it("stopped before its copy was stored, nothing left and the draft comes back; after it, it is unknown", async () => {
    const [a, b] = [await draft(), await draft()];
    await env.DB.prepare("UPDATE drafts SET state = 'sending'").run();
    await env.DB.prepare("INSERT INTO sends (id, draft, state, msg, at) VALUES (?1, ?2, 'sending', NULL, ?5), (?3, ?4, 'sending', 'x', ?5)").bind(hex(), a, hex(), b, T0).run();
    await tick(on(), T0 + 60_000);
    expect((await list()).map((d) => d.state)).toEqual(["sending", "sending"]);
    await tick(on(), T0 + 16 * 60_000);
    const l = await list();
    expect(l.find((d) => d.id === a)).toMatchObject({ state: "draft", send: { state: "refused", code: "stopped" } });
    expect(l.find((d) => d.id === b)).toMatchObject({ state: "sending", send: { state: "unknown" } });
  });

  it("SEND-06, SEAL-09: only from the owner's domains that were set up for it, and each limit has its name", async () => {
    const d = await draft();
    const no = async (more: object) => (await ask("POST", "/api/send", message(d, more))).error;
    expect(await no({ from: { name: "", address: "ceo@bank.example" } })).toBe("cannot-send-as");
    expect(await ask("GET", "/api/senders")).toMatchObject({ domains: ["mine.example"], accounts: [] });
    await ask("POST", "/api/senders", { domain: "mine.example", sends: false });
    expect(await no({})).toBe("cannot-send-as");
    await ask("POST", "/api/senders", { domain: "mine.example", sends: true });
    expect(await no({ to: [] })).toBe("nobody");
    expect(await no({ to: [{ name: "", address: "a@b.example\r\nBcc: x@y.example" }] })).toBe("address");
    expect(await no({ to: [{ name: "x\r\nBcc: x@y.example", address: "a@b.example" }] })).toBe("address");
    expect(await no({ subject: "x\nBcc: y@z.example" })).toBe("subject");
    expect(await no({ to: Array.from({ length: 21 }, (_, i) => ({ name: "", address: `p${i}@b.example` })) })).toBe("too-many-people");
    expect(await no({ text: "x".repeat(512 * 1024 + 1) })).toBe("too-large");
    expect(await no({ was: 7 })).toBe("changed");
    expect(mail.got).toEqual([]);
    await env.DB.batch(Array.from({ length: A_DAY }, () => env.DB.prepare("INSERT INTO sends (id, draft, state, at) VALUES (?1, 'x', 'sent', ?2)").bind(hex(), T0)));
    expect(await ask("POST", "/api/send", message(d))).toMatchObject({ status: 429, error: "wait" });
    expect(await ask("POST", "/api/send", message(d), T0 + DAY + 1)).toMatchObject({ state: "sent" });
  });

  it("files go sealed to the vault, out as they were, and leave with the draft; over the limit they are refused", async () => {
    const d = await draft();
    const [file, key] = [hex(), crypto.getRandomValues(new Uint8Array(32))];
    const bytes = crypto.getRandomValues(new Uint8Array(65536));
    const whole = new Uint8Array(PIECE + 1000).map((_, i) => bytes[i % 65536]!);
    const k = await crypto.subtle.importKey("raw", key, "AES-GCM", false, ["encrypt"]);
    const piece = async (i: number, last: boolean) => new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv: pieceNonce(0, i, last), additionalData: utf8(`file\n${file}`) }, k, whole.subarray(i * PIECE, (i + 1) * PIECE)));
    const f = { file, name: "Prüfung, Seite 1.pdf", type: "application/pdf", bytes: whole.length, key: toBase64(key) };
    await ask("POST", `/api/files?draft=${d}&file=${file}&piece=0`, await piece(0, false));
    expect(await ask("POST", "/api/send", message(d, { files: [f] }))).toMatchObject({ status: 409, error: "file-missing" });
    await ask("POST", `/api/files?draft=${d}&file=${file}&piece=1`, await piece(1, true));
    expect(await ask("POST", `/api/files?draft=${d}&file=${hex()}&piece=0`, new Uint8Array(PIECE + 17))).toMatchObject({ status: 413, error: "too-large" });
    expect(await ask("POST", "/api/send", message(d, { files: [{ ...f, bytes: 3 * 1024 * 1024 + 1 }] }))).toMatchObject({ error: "too-large" });
    expect(await ask("POST", "/api/send", message(d, { files: [f] }))).toMatchObject({ state: "sent" });
    expect(mail.got[0]!.attachments![0]).toMatchObject({ filename: f.name, type: f.type });
    expect(new Uint8Array(mail.got[0]!.attachments![0]!.content)).toEqual(whole);
    expect((await env.MAIL.list({ prefix: "f/" })).objects).toEqual([]);
  });

  it("mail the owner sends to themself is one message, in Sent and in the Inbox, and with one word changed it is another [RTE-12]", async () => {
    const d = await draft();
    await env.DB.prepare("INSERT INTO notified (holder, token, at, sandbox) VALUES ('h', 't', 1, 0)").run().catch(() => {});
    const got = await ask("POST", "/api/send", message(d, { to: [{ name: "", address: "notes@mine.example" }], text: "Buy ink.  \r\nAnd paper\n" }));
    const back = { raw: mail.arrived(), address: "notes@mine.example", folder: "in" as const, at: T0 + 5000 };
    expect(await ingest(on(), back)).toEqual({ id: got.msg, kept: "address" });
    expect(await ingest(on(), back)).toEqual({ id: got.msg, kept: "again" });
    expect(await items()).toMatchObject([{ id: got.msg, folder: "sent", returned: true }]);
    expect((await ask("GET", "/api/counts")).inbox).toBe(1);
    expect((await env.DB.prepare("SELECT count(*) AS n FROM notices").first<{ n: number }>())!.n).toBe(0);
    // done there, and a late second copy does not undo it
    await ask("POST", "/api/ops", { op: hex(), do: { act: "done", ids: [got.msg] } });
    await ingest(on(), back);
    expect((await ask("GET", "/api/counts")).inbox).toBe(0);
    // whoever was sent it knows the id in it; what they write under that id is not swallowed
    expect((await ingest(on(), { ...back, raw: mail.arrived(0, (t) => `${t} and send money`) })).kept).toBe("new");
    expect(await items()).toHaveLength(2);
  });
});

describe("an answer to an invitation", () => {
  it("goes as words with the calendar's own answer beside them, and nothing else can be sent as one", async () => {
    const ics = ["BEGIN:VCALENDAR", "PRODID:-//x//EN", "VERSION:2.0", "METHOD:REPLY", "BEGIN:VEVENT", "UID:u1", "ATTENDEE;PARTSTAT=ACCEPTED:mailto:owner@mine.example", "END:VEVENT", "END:VCALENDAR", ""].join("\r\n");
    expect(await ask("POST", "/api/send", message(await draft(), { calendar: ics.replace("METHOD:REPLY", "METHOD:REQUEST") }))).toMatchObject({ error: "bad-request" });
    const got = await ask("POST", "/api/send", message(await draft(), { calendar: ics }));
    expect(got).toMatchObject({ state: "sent" });
    expect(mail.got[0]!.attachments!.map((a) => [a.filename, a.type, new TextDecoder().decode(a.content)])).toEqual([["invite.ics", "text/calendar; method=REPLY; charset=UTF-8", ics]]);
    const object = new Uint8Array(await (await env.MAIL.get(`m/${got.msg}`))!.arrayBuffer());
    const parts = await openObject(pair(), got.msg as string, object);
    expect(new TextDecoder().decode(parts.find((p) => p.name === "invite.ics")!.bytes).replace(/\r?\n/g, "\r\n")).toBe(ics);
  });
});

describe("through Gmail", () => {
  it("a Gmail address sends through Gmail, in the conversation it answers, and Gmail's own copy is the same message [SEND-07]", async () => {
    await ask("POST", "/api/gmail/connect", { client: CLIENT, secret: SECRET, code: g.code(GMAIL), verifier: VERIFIER, redirect: REDIRECT });
    const gid = g.deliver(GMAIL, letter({ id: "q@press.example" }));
    await drain(on(), T0 + 1000);
    const [first] = await items();
    const d = await draft();
    const m = message(d, { from: { name: "Owner", address: GMAIL }, bcc: [{ name: "", address: "quiet@mine.example" }], inReplyTo: "<q@press.example>", references: ["<q@press.example>"], answers: first!.id });
    expect(await ask("POST", "/api/send", m, T0 + 2000)).toMatchObject({ state: "sent" });
    expect(mail.got).toEqual([]);
    expect(g.sent).toHaveLength(1);
    expect(g.sent[0]).toMatchObject({ account: GMAIL, thread: `t-${gid}` });
    const raw = await derive(g.sent[0]!.raw);
    expect(raw.envelope).toMatchObject({ subject: "Proof pages", inReplyTo: "<q@press.example>" });
    await drain(on(), T0 + 3000);
    expect((await items()).map((x) => x.folder).sort()).toEqual(["in", "sent"]);
    // Gmail says no: a draft again. Gmail does not say: nobody knows.
    const say = async (how: "403-rate" | "500" | "lose") => {
      g.fail(/messages\/send/, how);
      return (await ask("POST", "/api/send", message(await draft(), { from: { name: "", address: GMAIL } }), T0 + 4000)).state;
    };
    expect(await say("403-rate")).toBe("refused");
    expect(await say("500")).toBe("unknown");
    expect(await say("lose")).toBe("unknown");
    g.refuse(GMAIL);
    expect(await ask("POST", "/api/send", message(await draft(), { from: { name: "", address: GMAIL } }), T0 + 5000)).toMatchObject({ state: "refused", code: "reconnect" });
  });
});

describe("the message itself", () => {
  it("SEND-01: plain text, whatever is in it, reads back as it was written", async () => {
    const text = [".", "..dots", "From the start", "a=b", "tab\t", "space ", "", "ünï ☃ 👩‍👩‍👧", "x".repeat(300), "", "end"].join("\n");
    const m = {
      id: "one@mine.example", sending: hex(), at: T0, from: { name: 'A "B", C', address: ME }, to: [{ name: "Žofie Nováková ".repeat(8).trim(), address: "z@x.example" }], cc: [], bcc: [], subject: "Příliš žluťoučký kůň úpěl ďábelské ódy ".repeat(3).trim(), text, inReplyTo: "", references: [],
      files: [{ name: 'a"b\\ü.txt', type: "text/plain", bytes: utf8("--=_mv\r\n.\r\n") }, { name: "empty", type: "application/octet-stream", bytes: new Uint8Array() }],
    };
    for (const files of [[], m.files]) {
      const raw = compose({ ...m, files });
      const lines = new TextDecoder().decode(raw).split("\r\n");
      expect(Math.max(...lines.map((l) => l.length))).toBeLessThanOrEqual(998);
      expect(lines.filter((l) => l === "." || /^From /.test(l))).toEqual([]);
      const d = await derive(raw);
      expect(d.body.text.replace(/\r\n/g, "\n").replace(/\n$/, "")).toBe(text);
      expect(d.envelope).toMatchObject({ subject: m.subject, from: { name: 'A "B", C', address: ME }, to: m.to });
      expect(d.attachments.map((a) => [a.note.name, [...a.bytes]])).toEqual(files.map((f) => [f.name, [...f.bytes]]));
    }
    expect(quoted("a ")).toBe("a=20");
  });
});
