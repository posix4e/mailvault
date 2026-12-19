// What search looks through: a message's words, folded so that case, accents and width do not matter (SRCH-02). Sealed
// like the rest; only a device ever compares them. `fold` is also written in Lean (lean/Vault/Fold.lean), for what a
// person types, from the table `table` writes (npm run fold).

/** Compatibility forms and accents go, capitals become small, and a syllable that fell apart is put together again. */
export const fold = (s: string): string =>
  s.normalize("NFKD").replace(/\p{Mn}+/gu, "").toLowerCase().replace(/ß/g, "ss").replace(/ς/g, "σ").normalize("NFC");

/** Every character that `fold` changes and that can stand in a word, for lean/Vault/fold.txt. A text folds a character at
    a time, so this is all of it. */
export function table(): string {
  let out = "";
  for (let c = 0; c < 0x110000; c++) {
    if (c >= 0xd800 && c < 0xe000) continue;
    const s = String.fromCodePoint(c);
    const f = fold(s);
    if (f !== s && /[\p{L}\p{N}\p{Mn}]/u.test(s + f)) out += `${s}${f}\n`;
  }
  return out;
}

/** Which characters words are made of, as ranges of code points, for lean/Vault/letters.txt. */
export function letters(): string {
  let out = "";
  let from = -1;
  for (let c = 0; c <= 0x110000; c++) {
    const yes = c < 0x110000 && !(c >= 0xd800 && c < 0xe000) && /[\p{L}\p{N}]/u.test(String.fromCodePoint(c));
    if (yes && from < 0) from = c;
    if (!yes && from >= 0) {
      out += `${from} ${c - 1}\n`;
      from = -1;
    }
  }
  return out;
}

/** Folded words with one space between: a phrase is found by looking for it whole (SRCH-03). */
export const words = (s: string): string => fold(s).replace(/[^\p{L}\p{N}]+/gu, " ").trim();

/** How much of a text is searched (SRCH-07). */
export const SEARCHED = 4096;

/** The writer's own words: what they quoted and how they sign are in other messages, or in all of them. */
export function own(text: string): string {
  const out: string[] = [];
  const lines = text.split(/\r\n?|\n/);
  for (const [i, line] of lines.entries()) {
    if (/^-- ?$/.test(line)) break;
    if (/^\s*>/.test(line)) continue;
    // "On Tuesday, Maya wrote:", in any language: a line that ends with a colon, just before what it quotes
    if (/:\s*$/.test(line) && /^\s*>/.test(lines.slice(i + 1, i + 4).find((l) => l.trim() !== "") ?? "")) continue;
    out.push(line);
  }
  return out.join("\n");
}

export interface Card {
  v: 1;
  /** From, to and cc: each its place ("f", "t"), the words of its name, and its address. */
  p: ["f" | "t", string, string][];
  /** The words of the subject, the list, each file's name, and the text. */
  s: string;
  l: string;
  f: string[];
  t: string;
  /** It carries an invitation. */
  i?: true;
}

export function card(e: { from: Person; to: Person[]; cc: Person[]; subject: string; listId: string; attachments: { name: string }[]; invite?: number }, text: string): Card {
  const person = (place: "f" | "t") => (p: Person): Card["p"][number] => [place, words(p.name), fold(p.address)];
  return {
    v: 1,
    p: [...(e.from.address || e.from.name ? [person("f")(e.from)] : []), ...[...e.to, ...e.cc].map(person("t"))],
    s: words(e.subject),
    l: words(e.listId),
    f: e.attachments.map((a) => words(a.name)),
    t: words(own(text).slice(0, SEARCHED)),
    ...(e.invite === undefined ? {} : { i: true as const }),
  };
}

interface Person {
  name: string;
  address: string;
}
