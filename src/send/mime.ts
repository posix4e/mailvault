// A message as it goes out: plain text and files (RFC 5322, 2045, 2047, 2231). Bcc is in the copy that is kept and in
// nobody else's (SEND-12).
import { SENT_HEADER } from "../derive";
import { toBase64 } from "../store/ingest";

export interface Mailbox {
  name: string;
  address: string;
}
export interface File {
  name: string;
  type: string;
  bytes: Uint8Array;
}
export interface Outgoing {
  /** Its Message-ID, without the brackets. */
  id: string;
  /** This sending, as `SENT_HEADER` says it. */
  sending: string;
  at: number;
  from: Mailbox;
  to: Mailbox[];
  cc: Mailbox[];
  bcc: Mailbox[];
  subject: string;
  text: string;
  inReplyTo: string;
  references: string[];
  files: File[];
  /** An answer to an invitation, as a calendar says it (RFC 6047): beside the words, for the organizer's program. */
  calendar?: string;
}
export const CALENDAR_TYPE = "text/calendar; method=REPLY; charset=UTF-8";

const utf8 = (s: string) => new TextEncoder().encode(s);

/** What would end a header or start another never gets into one. */
export const headerSafe = (s: string): boolean => !/[\u0000-\u001f\u007f\u2028\u2029]/.test(s);

/** Text in a header: as it is when it is plain, else in encoded words of at most 75 characters, no letter cut in two. */
export function word(s: string): string {
  if (/^[\x20-\x7e]*$/.test(s) && !s.includes("=?")) return s;
  const out: string[] = [];
  let now = "";
  for (const c of s) {
    if (utf8(now + c).length > 45) {
      out.push(now);
      now = "";
    }
    now += c;
  }
  out.push(now);
  return out.map((w) => `=?UTF-8?B?${toBase64(utf8(w))}?=`).join("\r\n ");
}

const mailbox = (m: Mailbox): string => {
  const name = m.name.trim();
  if (!name) return m.address;
  return `${/^[\x20-\x7e]*$/.test(name) && !name.includes("=?") ? `"${name.replace(/(["\\])/g, "\\$1")}"` : word(name)} <${m.address}>`;
};
const people = (ms: Mailbox[]): string => ms.map(mailbox).join(",\r\n ");

/** Quoted-printable, lines of at most 76, and no line that a server on the way could change. */
export function quoted(text: string): string {
  return text
    .split(/\r\n|\r|\n/)
    .map((line) => {
      const out: string[] = [];
      let now = "";
      const bytes = utf8(line);
      for (const [i, b] of bytes.entries()) {
        const last = i === bytes.length - 1;
        const plain = (b >= 33 && b <= 126 && b !== 61) || ((b === 32 || b === 9) && !last);
        // a dot alone on a line ends a message, and "From " at its start is changed by old mailboxes
        const t = plain && !(now === "" && (b === 46 || b === 70)) ? String.fromCharCode(b) : `=${b.toString(16).toUpperCase().padStart(2, "0")}`;
        if (now.length + t.length > 75) {
          out.push(`${now}=`);
          now = "";
        }
        now += t;
      }
      return [...out, now].join("\r\n");
    })
    .join("\r\n");
}

const filename = (name: string): string => {
  if (/^[\x20-\x7e]*$/.test(name) && !/["\\%]/.test(name)) return `filename="${name}"`;
  const all = [...utf8(name)].map((b) => (/[A-Za-z0-9._-]/.test(String.fromCharCode(b)) ? String.fromCharCode(b) : `%${b.toString(16).toUpperCase().padStart(2, "0")}`)).join("");
  return `filename*=UTF-8''${all}`;
};

const lines76 = (s: string): string => s.replace(/.{76}(?!$)/g, "$&\r\n");

export function compose(m: Outgoing): Uint8Array<ArrayBuffer> {
  const head = [
    `From: ${mailbox(m.from)}`, ...(m.to.length ? [`To: ${people(m.to)}`] : []), ...(m.cc.length ? [`Cc: ${people(m.cc)}`] : []), ...(m.bcc.length ? [`Bcc: ${people(m.bcc)}`] : []),
    `Subject: ${word(m.subject)}`, `Date: ${new Date(m.at).toUTCString().replace("GMT", "+0000")}`, `Message-ID: <${m.id}>`, `${SENT_HEADER}: ${m.sending}`,
    ...(m.inReplyTo ? [`In-Reply-To: ${m.inReplyTo}`] : []), ...(m.references.length ? [`References: ${m.references.join("\r\n ")}`] : []), "MIME-Version: 1.0",
  ];
  const text = `Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n${quoted(m.text)}\r\n`;
  if (m.files.length === 0 && !m.calendar) return utf8(`${head.join("\r\n")}\r\n${text}`) as Uint8Array<ArrayBuffer>;
  // neither quoted-printable nor base64 can hold "=_"
  const b = `=_mv${m.id.replace(/[^A-Za-z0-9]/g, "").slice(0, 40)}`;
  const all = [...m.files, ...(m.calendar ? [{ name: "invite.ics", type: CALENDAR_TYPE, bytes: utf8(m.calendar) }] : [])];
  const files = all.map((f) => `--${b}\r\nContent-Type: ${f.type}\r\nContent-Disposition: attachment; ${filename(f.name)}\r\nContent-Transfer-Encoding: base64\r\n\r\n${lines76(toBase64(f.bytes))}\r\n`);
  return utf8(`${head.join("\r\n")}\r\nContent-Type: multipart/mixed; boundary="${b}"\r\n\r\n--${b}\r\n${text}${files.join("")}--${b}--\r\n`) as Uint8Array<ArrayBuffer>;
}
