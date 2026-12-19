// One message in, everything the vault keeps of it out. Arriving mail, the Gmail drain and the import all run this
// same code in workerd, so a message is the same message whichever way it came. Nothing here stores or logs.
import PostalMime, { type Address, type Email } from "postal-mime";
import { card, type Card } from "./card";

export interface Person {
  name: string;
  address: string;
}

export interface AttachmentNote {
  name: string;
  type: string;
  bytes: number;
  /** For a picture shown inside the message: what the HTML calls it. */
  cid?: string;
}

/** What a list shows of a message, and what marks on it need. Sealed, in the row. Bounded, whatever was sent. */
export interface Envelope {
  v: 1;
  from: Person;
  to: Person[];
  cc: Person[];
  /** How many more people there were than `to` and `cc` hold. */
  more: number;
  replyTo: Person[];
  subject: string;
  /** The sender's own date, as they wrote it. Never used for order or expiry. */
  date: string;
  preview: string;
  messageId: string;
  inReplyTo: string;
  references: string[];
  listId: string;
  attachments: AttachmentNote[];
  /** Which attachment is an invitation (CAL-06). A device reads it; here it is only found. */
  invite?: number;
  /** Nobody wrote it: a list, a notice, an automatic reply (SEND-05, SEND-08). */
  auto?: true;
  /** Only its headers are here: how large the whole is, where it still is (LST-16). */
  missing?: number;
  /** The message could not be parsed: the original is kept, and this is what could be read of it. */
  unparsed?: true;
}

export interface Body {
  v: 1;
  text: string;
  html: string;
  headers: [string, string][];
}

export interface Derived {
  envelope: Envelope;
  body: Body;
  attachments: { note: AttachmentNote; bytes: Uint8Array }[];
  /** Everything that makes it this message, in a fixed form. Two copies of one message have the same. */
  identity: Uint8Array<ArrayBuffer>;
  /** Its Message-ID, if it has one, without the brackets and in small letters, as v1 and Gmail's search have it. */
  claims: string;
  /** What search looks through. */
  card: Card;
  /** What makes it a copy of something the vault itself sent: its X-MailVault-Id and everything it says. Whoever got that
      message could send it on again, but not with one word of it changed (RTE-12). */
  echo: Uint8Array<ArrayBuffer> | null;
  /** What an invitation calls its event: later versions of it say the same (CAL-01). */
  events: string[];
  /** Every address its headers say it was for. Mail fetched from Gmail names the owner's address only here (BOX-01). */
  named: string[];
}

/** In everything the vault sends, with an id of that sending: Cloudflare puts a Message-ID of its own on it, and only
    says which afterwards. */
export const SENT_HEADER = "X-MailVault-Id";

const PEOPLE = 50;
const REFERENCES = 50;
const PREVIEW = 200;

const cut = (s: string | undefined | null, n: number): string => {
  const t = (s ?? "").replace(/[\u0000-\u001f\u007f]+/g, " ").trim();
  // not through the middle of a surrogate pair
  return t.length <= n ? t : t.slice(0, n).replace(/[\ud800-\udbff]$/, "");
};

function people(list: Address[] | undefined): Person[] {
  const out: Person[] = [];
  for (const a of list ?? []) {
    if (a.group) out.push(...people(a.group as Address[]));
    else if (a.address) out.push({ name: cut(a.name, 200), address: cut(a.address, 320) });
  }
  return out;
}

const ENTITIES: Record<string, string> = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " ", zwnj: "", zwj: "" };

/** Words out of HTML, for a preview and for a message that has no plain text. Not for showing formatted mail. */
export function textOf(html: string): string {
  return html
    .replace(/<!--[\s\S]*?(?:-->|$)/g, " ")
    .replace(/<(style|script|title|head)\b[\s\S]*?(?:<\/\1\s*>|$)/gi, " ")
    // never past the next "<": with a million of them and no ">", looking on to the end from each took minutes (LST-14)
    .replace(/<(?:br|\/p|\/div|\/tr|\/li|\/h[1-6])\b[^<>]*>/gi, "\n")
    .replace(/<[^<>]*>/g, " ")
    .replace(/&(?:#(\d{1,7})|#x([0-9a-f]{1,6})|([a-z]+));/gi, (whole, dec?: string, hex?: string, name?: string) => {
      if (name) return ENTITIES[name.toLowerCase()] ?? whole;
      const code = dec ? parseInt(dec, 10) : parseInt(hex!, 16);
      return code > 0 && code <= 0x10ffff && !(code >= 0xd800 && code <= 0xdfff) ? String.fromCodePoint(code) : " ";
    })
    .replace(/[ \t ​-‍͏﻿]+/g, " ")
    .replace(/ *\n */g, "\n")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
}

/** Line ends and the blanks before them change on the way; words do not. */
const settled = (s: string): string => s.replace(/\r\n?/g, "\n").replace(/[ \t]+(?=\n|$)/g, "").replace(/\n+$/, "");

async function sha256(bytes: Uint8Array): Promise<Uint8Array> {
  return new Uint8Array(await crypto.subtle.digest("SHA-256", bytes as Uint8Array<ArrayBuffer>));
}

/** Each field with its length before it, so that no two lists of fields give the same bytes. */
function fields(...parts: (string | Uint8Array)[]): Uint8Array<ArrayBuffer> {
  const bytes = parts.map((p) => (typeof p === "string" ? new TextEncoder().encode(p) : p));
  const out = new Uint8Array(bytes.reduce((n, b) => n + 4 + b.length, 0));
  const view = new DataView(out.buffer);
  let at = 0;
  for (const b of bytes) {
    view.setUint32(at, b.length);
    out.set(b, at + 4);
    at += 4 + b.length;
  }
  return out;
}

const bytesOf = (content: ArrayBuffer | Uint8Array | string): Uint8Array =>
  typeof content === "string" ? new TextEncoder().encode(content) : content instanceof Uint8Array ? content : new Uint8Array(content);

const isInvite = (a: AttachmentNote): boolean => /^(?:text\/calendar|application\/ics)\b/i.test(a.type) || /\.ics$/i.test(a.name);

/** The UIDs in a calendar, whatever else is wrong with it. */
function uids(calendar: Uint8Array): string[] {
  const text = new TextDecoder().decode(calendar.subarray(0, 1024 * 1024)).replace(/\r?\n[ \t]/g, "");
  return [...new Set([...text.matchAll(/^UID(?:;[^:\r\n]*)?:(.{1,1000}?)\s*$/gim)].map((m) => m[1]!.trim()).filter(Boolean))].slice(0, 20);
}

const AUTOMATIC = /^(?:no-?reply|do-?not-?reply|notifications?|mailer-daemon|postmaster|bounces?)\b/i;

/** `missing`: these are only its headers, and the whole has that many bytes. */
export async function derive(raw: Uint8Array, missing?: number): Promise<Derived> {
  let email: Email;
  try {
    email = await PostalMime.parse(raw, { attachmentEncoding: "arraybuffer" });
  } catch {
    return unparsed(raw, missing);
  }
  const header = (name: string) => email.headers.find((h) => h.key === name)?.value ?? "";
  const attachments = email.attachments.map((a, i) => {
    const bytes = bytesOf(a.content as ArrayBuffer | Uint8Array | string);
    const note: AttachmentNote = { name: cut(a.filename, 255) || `attachment ${i + 1}`, type: cut(a.mimeType, 127), bytes: bytes.length };
    const cid = cut(a.contentId, 255).replace(/^<|>$/g, "");
    if (cid) note.cid = cid;
    return { note, bytes };
  });

  const html = email.html ?? "";
  const text = email.text ?? (html ? textOf(html) : "");
  const to = people(email.to);
  const cc = people(email.cc);
  const messageId = cut(email.messageId, 998);
  const envelope: Envelope = {
    v: 1,
    from: people(email.from ? [email.from] : undefined)[0] ?? { name: "", address: "" },
    to: to.slice(0, PEOPLE),
    cc: cc.slice(0, PEOPLE),
    more: Math.max(0, to.length - PEOPLE) + Math.max(0, cc.length - PEOPLE),
    replyTo: people(email.replyTo).slice(0, PEOPLE),
    subject: cut(email.subject, 998),
    date: cut(header("date"), 100),
    preview: cut(text.slice(0, 4000).replace(/\s+/g, " "), PREVIEW),
    messageId,
    inReplyTo: cut(email.inReplyTo, 998),
    references: (email.references ?? "").split(/\s+/).filter(Boolean).slice(-REFERENCES).map((r) => cut(r, 998)),
    listId: cut(header("list-id"), 255),
    attachments: attachments.slice(0, 100).map((a) => a.note),
  };
  const invite = envelope.attachments.findIndex(isInvite);
  if (invite >= 0) envelope.invite = invite;
  const kind = header("auto-submitted").trim().toLowerCase();
  if (envelope.listId || header("list-unsubscribe") || (kind && kind !== "no") || /^(?:bulk|list|junk)$/i.test(header("precedence").trim()) || AUTOMATIC.test(envelope.from.address)) envelope.auto = true;
  if (missing !== undefined) envelope.missing = missing;
  const named = [...to, ...cc].map((p) => p.address);
  for (const h of email.headers) {
    // GitHub's says whose a notification of a workflow run is: it is sent To the repository and Cc a no-reply address
    if (/^(?:delivered-to|x-original-to|x-forwarded-to|x-delivered-to|envelope-to|x-github-recipient-address)$/.test(h.key)) named.push(...(h.value.match(/[^\s<>",;]+@[^\s<>",;]+/g) ?? []));
    if (h.key === "received") named.push(...[...h.value.matchAll(/\bfor\s+<?([^\s<>;]+@[^\s<>;]+)/gi)].map((m) => m[1]!));
  }

  const says = [
    envelope.from.address.toLowerCase(),
    (email.subject ?? "").replace(/\s+/g, " ").trim(),
    settled(email.text ?? ""),
    settled(html),
    ...(await Promise.all(attachments.map(async (a) => fields(a.note.name, await sha256(a.bytes))))),
  ] as const;
  const [from, ...rest] = says;
  const identity = fields("message", messageId, from, header("date").trim(), ...rest);
  const ours = header(SENT_HEADER.toLowerCase()).trim();
  return {
    envelope,
    body: { v: 1, text, html, headers: email.headers.map((h) => [h.key, h.value] as [string, string]) },
    attachments,
    identity,
    echo: /^[0-9a-f]{32}$/.test(ours) && missing === undefined ? fields("echo", ours, ...says) : null,
    claims: messageId.replace(/^\s*<|>\s*$/g, "").trim().toLowerCase(),
    card: card(envelope, text),
    events: invite >= 0 ? uids(attachments[invite]!.bytes) : [],
    named: [...new Set(named.map((a) => a.toLowerCase()))].slice(0, 200),
  };
}

/** Mail that no parser can read is still the owner's mail: the original is kept, and opens as its first lines. */
async function unparsed(raw: Uint8Array, missing?: number): Promise<Derived> {
  const start = new TextDecoder().decode(raw.subarray(0, 64 * 1024));
  const line = (name: string) => cut(new RegExp(`^${name}:(.*)$`, "im").exec(start)?.[1], 998);
  const envelope: Envelope = {
      v: 1,
      from: { name: "", address: cut(/[^\s<>"]+@[^\s<>"]+/.exec(line("from"))?.[0], 320) },
      to: [],
      cc: [],
      more: 0,
      replyTo: [],
      subject: line("subject"),
      date: line("date").slice(0, 100),
      preview: "",
      messageId: line("message-id"),
      inReplyTo: "",
      references: [],
      listId: "",
      attachments: [],
      unparsed: true,
      ...(missing === undefined ? {} : { missing }),
  };
  return {
    envelope,
    body: { v: 1, text: start, html: "", headers: [] },
    attachments: [],
    identity: fields("unparsed", await sha256(raw)),
    echo: null,
    claims: "",
    card: card(envelope, start),
    events: [],
    named: [],
  };
}
