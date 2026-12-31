import { describe, expect, it } from "vitest";
import fixture from "../fixtures/derivation.json";
import { hkdf, pbkdf2, publicOf, selftestSource, sha256 } from "./derivation-node.mjs";

// What a passphrase and a recovery kit are made into, worked out a second time. `mvault selftest` checks the same values
// with CryptoKit (lean/Mvault/SelfTest.lean); here they are made with Node's own PBKDF2, HKDF and P-256, and with a kit
// codec that counts bits where the Lean one counts in a large number. Neither side reads the other's answer.
// Bytes are hex all the way. Node's modules are in derivation-node.mjs, which is not type-checked: to name Node's types
// here would let the Worker's source use them too, since one tsconfig.json checks both.

/** The order of P-256: 32 bytes are a private key when they are a number from 1 to one below it. */
const ORDER = 0xffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551n;
const isKey = (d: string) => BigInt(`0x${d}`) > 0n && BigInt(`0x${d}`) < ORDER;

/** The holder's key and the proof, from the 32 bytes a passphrase or a kit gave. */
function made(master: string) {
  const tried: string[] = [...Array(8).keys()].map((i) => hkdf(master, `MailVault 3 holder ${i}`));
  const index = tried.findIndex(isKey);
  return { index, public: publicOf(tried[index]!), proofSha256: sha256(hkdf(master, "MailVault 3 proof")), passedOver: tried.slice(0, index) };
}

/** Space, tab and the two line ends are taken from around it; then only the space to the tilde may be in it. */
function settle(typed: string): string | null {
  const around = [" ", "\t", "\n", "\r"];
  let from = 0;
  let to = typed.length;
  while (from < to && around.includes(typed[from]!)) from++;
  while (to > from && around.includes(typed[to - 1]!)) to--;
  const p = typed.slice(from, to);
  return p.length > 0 && [...p].every((c) => c.codePointAt(0)! >= 32 && c.codePointAt(0)! <= 126) ? p : null;
}

const LETTERS = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
const bitsOf = (h: string) => [...h].map((x) => parseInt(x, 16).toString(2).padStart(4, "0")).join("");
const hexOf = (bits: string) => [...Array(bits.length / 4).keys()].map((i) => parseInt(bits.slice(4 * i, 4 * i + 4), 2).toString(16)).join("");

/** 20 bytes and the first 2 of their SHA-256 are 176 bits; 4 more that are 0 make 36 letters of 5 bits. */
function kitText(kit: string): string {
  const bits = bitsOf(kit) + bitsOf(sha256(kit).slice(0, 4)) + "0000";
  const letters = [...Array(36).keys()].map((i) => LETTERS[parseInt(bits.slice(5 * i, 5 * i + 5), 2)]!);
  return [...Array(9).keys()].map((g) => letters.slice(4 * g, 4 * g + 4).join("")).join("-");
}

function kitOf(typed: string): string | null {
  const capital = (c: string) => (c >= "a" && c <= "z" ? String.fromCharCode(c.charCodeAt(0) - 32) : c);
  const letters = [...typed].map(capital).filter((c) => c !== "-" && c !== " ").map((c) => (c === "O" ? "0" : c === "I" || c === "L" ? "1" : c));
  if (letters.length !== 36 || letters.some((c) => !LETTERS.includes(c))) return null;
  const bits = letters.map((c) => LETTERS.indexOf(c).toString(2).padStart(5, "0")).join("");
  if (bits.slice(176) !== "0000") return null;
  const kit = hexOf(bits.slice(0, 160));
  return hexOf(bits.slice(160, 176)) === sha256(kit).slice(0, 4) ? kit : null;
}

describe("what a passphrase is made into", () => {
  it.each(fixture.passphrases)("the holder's key and the proof of $typed at $rounds rounds are the ones written down", (v) => {
    const settled = settle(v.typed);
    expect(settled).not.toBeNull();
    expect(made(pbkdf2(settled!, v.salt, v.rounds))).toEqual({ index: v.index, public: v.public, proofSha256: v.proofSha256, passedOver: [] });
  });

  it("one of them is at the 600,000 rounds a vault is set up with", () => {
    expect(fixture.passphrases.map((v) => v.rounds)).toContain(600_000);
  });

  it.each(fixture.settlings)("settles %j as written down", ({ typed, settled }) => {
    expect(settle(typed)).toBe(settled);
  });

  it("the settled cases have spaces around, a tab, an accent, nothing, and only spaces among them", () => {
    const typed = fixture.settlings.map((s) => s.typed);
    for (const one of ["  six words  ", "\tsix words\t", "six\twords", "caf\u00e9", "", "   "]) expect(typed).toContain(one);
  });

  // no code is run here: that they are refused is checked in Lean, and that Lean has these two, further down
  it("the fixture names 2^32 and 2^32+1, which 32 bits would cut to none and to one, as the rounds that are refused", () => {
    expect(fixture.roundsRefused).toEqual([2 ** 32, 2 ** 32 + 1]);
    expect(fixture.roundsRefused.map((r) => r >>> 0)).toEqual([0, 1]);
  });
});

describe("what a recovery kit is made into", () => {
  it.each(fixture.kits)("the text, the holder's key and the proof of the kit $kit are the ones written down", (v) => {
    expect(kitText(v.kit)).toBe(v.text);
    expect(made(hkdf(v.kit, "MailVault 3 kit"))).toEqual({ index: v.index, public: v.public, proofSha256: v.proofSha256, passedOver: v.passedOver });
  });

  it("one kit's first 32 bytes are no P-256 key, so that its holder's key is the second try", () => {
    const later = fixture.kits.filter((v) => v.index > 0);
    expect(later.length).toBeGreaterThan(0);
    for (const v of later) expect(v.passedOver.map((d) => BigInt(`0x${d}`) >= ORDER)).toEqual(Array(v.index).fill(true));
  });

  it.each(fixture.kitsRead)("reads %j as written down", ({ typed, kit }) => {
    expect(kitOf(typed)).toBe(kit);
  });

  it("the kits read have O, I and L where the digits were, in capitals and in small letters", () => {
    const taken = fixture.kitsRead.filter((r) => r.kit !== null).map((r) => r.typed);
    for (const slip of ["O", "I", "L", "o", "i", "l"]) expect(taken.some((t) => t.includes(slip))).toBe(true);
  });
});

describe("the same vectors in mvault selftest", () => {
  const lean: string = selftestSource();
  /** A string as Lean writes it. */
  const text = (s: string) =>
    `"${[...s].map((c) => {
      const n = c.codePointAt(0)!;
      if (c === '"' || c === "\\") return `\\${c}`;
      if (c === "\t") return "\\t";
      if (c === "\n") return "\\n";
      if (c === "\r") return "\\r";
      return n >= 32 && n <= 126 ? c : `\\u${n.toString(16).padStart(4, "0")}`;
    }).join("")}"`;
  const perhaps = (s: string | null) => (s === null ? "none" : `some ${text(s)}`);
  /** The lines of one list in the Lean file: from its name to the line that closes it. */
  const list = (name: string) => {
    const from = lean.indexOf(`private def ${name} :`);
    expect(from).toBeGreaterThan(-1);
    return lean.slice(from, lean.indexOf("]\n", from) + 1);
  };
  const entries = (source: string) => source.split("\n").filter((l) => l.startsWith("  (")).length;

  it("every passphrase vector is in it, and no other", () => {
    const source = list("fromPassphrases");
    for (const v of fixture.passphrases) expect(source.replace(/\n\s+/g, " ")).toContain(`(${text(v.typed)}, "${v.salt}", ${v.rounds}, ${v.index}, "${v.public}", "${v.proofSha256}")`);
    expect(entries(source)).toBe(fixture.passphrases.length);
  });

  it("every kit vector is in it, and no other", () => {
    const source = list("fromKits");
    for (const v of fixture.kits) expect(source.replace(/\n\s+/g, " ")).toContain(`("${v.kit}", "${v.text}", ${v.index}, "${v.public}", "${v.proofSha256}", [${v.passedOver.map((d) => `"${d}"`).join(", ")}])`);
    expect(entries(source)).toBe(fixture.kits.length);
  });

  it("every kit as typed is in it, and no other", () => {
    const source = list("kitsRead");
    for (const r of fixture.kitsRead) expect(source).toContain(`(${text(r.typed)}, ${perhaps(r.kit)})`);
    expect(entries(source)).toBe(fixture.kitsRead.length);
  });

  it("every passphrase as typed is in it, and no other", () => {
    const source = list("settlings");
    for (const s of fixture.settlings) expect(source).toContain(`(${text(s.typed)}, ${perhaps(s.settled)})`);
    expect(entries(source)).toBe(fixture.settlings.length);
  });

  it("the rounds that are refused are in it", () => {
    expect(lean).toContain(`private def roundsRefused : List Nat := [${fixture.roundsRefused.join(", ")}]`);
  });
});
