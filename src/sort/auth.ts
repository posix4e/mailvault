// What the server that received a message found about its sender, read as lean/Vault/Junk.lean reads it (receiverFound,
// provenFor), so that the vault can put mail that fails its sender's own checks in Junk as it arrives (JUNK-11). The
// devices go on to judge everything else; this is only the part that needs no judgement. test/fixtures/auth-cases.json is
// checked by both this and lean/JunkTest.lean, so the two read every case the same way.

type Tok = { word: string } | { quoted: string } | { semi: true } | { eq: true } | { note: string };

const lowerAscii = (s: string): string => s.replace(/[A-Z]/g, (c) => c.toLowerCase());
const trim = (s: string): string => s.replace(/^[\x00-\x20]+|[\x00-\x20]+$/g, "");

/** A header's value as words, quoted strings, `;`, `=` and comments; a backslash quotes the next character. */
export function tokens(v: string): Tok[] {
  const out: Tok[] = [];
  let word = "";
  let depth = 0;
  let quoted: string | null = null;
  let note = "";
  let escaped = false;
  for (const c of [...v].slice(0, 8192)) {
    if (quoted !== null) {
      if (escaped) { quoted += c; escaped = false; }
      else if (c === "\\") escaped = true;
      else if (c === '"') { out.push({ quoted }); quoted = null; }
      else quoted += c;
    } else if (depth > 0) {
      if (escaped) { note += c; escaped = false; }
      else if (c === "\\") escaped = true;
      else if (c === "(") depth += 1;
      else if (c === ")") {
        depth -= 1;
        if (depth === 0) { out.push({ note }); note = ""; }
      } else note += c;
    } else {
      const special = c === ";" || c === "=" || c === "(" || c === '"' || c.codePointAt(0)! <= 32;
      if (special && word !== "") { out.push({ word }); word = ""; }
      if (c === ";") out.push({ semi: true });
      else if (c === "=") out.push({ eq: true });
      else if (c === "(") depth = 1;
      else if (c === '"') quoted = "";
      else if (!special) word += c;
    }
  }
  if (word !== "") out.push({ word });
  return out;
}

interface Method { name: string; result: string; props: Map<string, string>; notes: string }
interface Found { server: string; methods: Method[] }

const text = (t: Tok | undefined): string | null => (t && "word" in t ? t.word : t && "quoted" in t ? t.quoted : null);

function methodOf(ts: Tok[]): Method | null {
  const notes = ts.flatMap((t) => ("note" in t ? [lowerAscii(t.note)] : [])).join(" ");
  const rest = ts.filter((t) => !("note" in t));
  const [m, eq, r] = rest;
  if (!m || !("word" in m) || !eq || !("eq" in eq)) return null;
  const result = text(r);
  if (result === null) return null;
  const props = new Map<string, string>();
  for (let i = 3; i < rest.length; ) {
    const k = text(rest[i]), v = text(rest[i + 2]);
    if (rest[i + 1] && "eq" in rest[i + 1]! && k !== null && v !== null) {
      if (k.includes(".") && !props.has(lowerAscii(k))) props.set(lowerAscii(k), v);
      i += 3;
    } else i += 1;
  }
  return { name: lowerAscii(trim(m.word.split("/")[0]!)), result: lowerAscii(result), props, notes };
}

/** An `Authentication-Results` value, or an `ARC-Authentication-Results` one, which starts with its instance (`i=1;`). */
function parseFound(name: string, value: string): Found | null {
  const groups: Tok[][] = [[]];
  for (const t of tokens(value)) {
    if ("semi" in t) groups.push([]);
    else groups[groups.length - 1]!.push(t);
  }
  const gs = lowerAscii(name) === "arc-authentication-results" ? groups.slice(1) : groups;
  const server = (gs[0] ?? []).map(text).find((s) => s !== null);
  if (server === undefined || server === null) return null;
  return { server: lowerAscii(server), methods: gs.slice(1).map(methodOf).filter((m): m is Method => m !== null) };
}

export type Via = "direct" | "gmail";
const SERVER: Record<Via, string> = { direct: "mx.cloudflare.net", gmail: "mx.google.com" };

/** What the server that received it found, when the topmost findings are that server's own. */
export function receiverFound(via: Via, headers: [string, string][]): Found | null {
  const h = headers.find(([k]) => ["authentication-results", "arc-authentication-results"].includes(lowerAscii(k)));
  const f = h ? parseFound(h[0], h[1]) : null;
  return f && f.server === SERVER[via] ? f : null;
}

const SECOND_LEVEL = ["co", "com", "net", "org", "ac", "gov", "edu", "ne", "or", "go", "gv", "ltd", "plc", "me"];
const numeric = (l: string): boolean => /^0x[0-9a-fA-F]*$/.test(l) || /^[0-9]+$/.test(l);

/** The name a host is registered under, near enough, as lean/Vault/Links.lean's siteOf has it. */
export function siteOf(host: string): string {
  const ls = lowerAscii(host).split(".").filter((l) => l !== "");
  if (host.startsWith("[") || numeric(ls.at(-1) ?? "") || ls.length <= 2) return ls.join(".");
  const tld = ls.at(-1)!;
  const n = tld.length === 2 && SECOND_LEVEL.includes(ls.at(-2) ?? "") ? 3 : 2;
  return ls.slice(ls.length - n).join(".");
}

export const within = (host: string, domain: string): boolean => {
  const h = lowerAscii(host), d = lowerAscii(domain);
  return d !== "" && (h === d || h.endsWith("." + d));
};

/** What follows the last `@`, lowercase, without a trailing dot. */
export function domainOf(address: string): string {
  const at = address.lastIndexOf("@");
  if (at < 0) return "";
  return lowerAscii(address.slice(at + 1)).replace(/[.> ]+$/, "");
}

const aligned = (d: string, sender: string): boolean => d !== "" && sender !== "" && siteOf(d) === siteOf(sender);
const prop = (m: Method, k: string): string => m.props.get(k) ?? "";

function dkimDomain(m: Method): string {
  const d = lowerAscii(prop(m, "header.d"));
  return d !== "" ? d : domainOf(prop(m, "header.i"));
}

/** The receiving server proved the mail is the sender domain's. */
export function provenFor(found: Found | null, domain: string): boolean {
  if (!found) return false;
  const mailfrom = (m: Method) => { const v = prop(m, "smtp.mailfrom"); return v.includes("@") ? domainOf(v) : lowerAscii(v); };
  return found.methods.some((m) =>
    (m.name === "dkim" && m.result === "pass" && aligned(dkimDomain(m), domain)) ||
    (m.name === "dmarc" && m.result === "pass" && (prop(m, "header.from") === "" || aligned(prop(m, "header.from"), domain))) ||
    (m.name === "spf" && m.result === "pass" && aligned(mailfrom(m), domain)));
}

/** "auth" when the mail fails its sender's own checks badly enough to need no judging, as Junk.lean's arrivalJunk has it:
    DMARC failed and the sender asks that such mail be refused or set aside, and no forwarder vouches for it; or it claims
    one of the owner's domains and nothing proves it. Only on the receiving server's own findings: with none, nothing. */
export function arrivalJunk(via: Via, headers: [string, string][], from: string, own: string[]): "auth" | null {
  const found = receiverFound(via, headers);
  if (!found) return null;
  const domain = domainOf(trim(from));
  const dmarc = found.methods.find((m) => m.name === "dmarc" && m.result === "fail");
  const strict = dmarc !== undefined && (["reject", "quarantine"].includes(lowerAscii(prop(dmarc, "policy.dmarc"))) || /p=(reject|quarantine)/.test(dmarc.notes));
  const forwarded = found.methods.some((m) => m.name === "arc" && m.result === "pass");
  if (strict && !forwarded) return "auth";
  const claimsOwn = domain !== "" && own.some((d) => within(domain, lowerAscii(d)));
  return claimsOwn && !provenFor(found, domain) ? "auth" : null;
}
