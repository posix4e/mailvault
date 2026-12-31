// Two lints that keep keys where they are wiped, and say what is wrong. scripts/secret-allow.json is their list.
// Pure functions over text, so test/node/secret-lint.test.ts can hold each rule to an example.
//
// A key is wiped only inside CryptoKit's handle (libs/cryptokit/native/cryptokit_lean.c). Its bytes in a `ByteArray`,
// a `String` or a C struct are freed as they are, and stay readable.
//
// 1. The Lean sources. Each place where key bytes leave a handle or are made outside one is on the list, with why,
//    and what removes it. A place that is not listed fails. So does an entry that matches nothing any more: the list
//    only shrinks.
// 2. The C that Lean generates. Under this toolchain a function may hand its answer back as a plain C struct of
//    numbers, which nobody wipes: its name ends `___unbox` and its type begins `_lean_ur_`. In the modules that hold
//    keys each one is listed, with why it is harmless. A new one fails until somebody has read it.
//
// Both go by text, and so neither is a proof. What they do not see:
// - A key's `toBytes` from another type's, or where bytes go once they are out of the handle.
// - `random` with a length that is not written beside it is refused, whatever it is for. With a written length under
//   20 it passes, as a salt, a nonce or an id: a key that short would pass too. `random` under another name, and one
//   inside a string that is not interpolated (`s!"…{…}"`), are not seen. `SymmetricKey.random` makes its key in a
//   handle, and passes by that name alone.
// - A string is taken to compute what stands between its braces only when it is written `s!"…"`, `m!"…"` or `f!"…"`.
//   One given to a macro that reads braces without the mark, as `throwError "…{…}"`, is read as a plain string, and
//   a quote between its braces then ends it early. Nothing in these sources does that.
// - `@[secret` is looked for inside any attribute list, so `@[export secret]` is refused as well, and an attribute
//   given by a macro is not seen.
// - The generated C has no types in it. A secret declaration is known there by its name inside the function's name,
//   so the list must name every function or namespace that hands the type back; an entry may also give the struct
//   (`returns`), and then every unlisted function with that struct fails, which is wide for a common one. The check
//   that knows types is one over Lean's own environment (no declaration that returns a secret type may be unpacked):
//   it belongs with the work that brings `@[secret]` in, and until then "secret_declarations" is empty.
// - Only `_lean_ur_` answers are read. A loop's state passed as a `_lean_sroa_t_` struct is on the stack as well,
//   wiped by nobody, and is not examined: the loop of `Vault.ofBase64?` holds three decoded bytes in one.

/**
 * What an entry's `removed_by` may say: the phase of the wiping work that ends it, or that it stays. The phases are
 * listed in docs/VAULT.md, under "Tests and the spec".
 */
export const REMOVED_BY = ["Phase 1", "Phase 2", "Phase 3", "Phase 4", "Phase 5", "kept"];

const WORD = "[A-Za-z0-9_]";
const LNPP4 = "toolchain v4.38.0-lnpp.4";
/** What stands before the quote of a string that is taken as written: `r`, and as many `#` as close it again. */
const RAW = new RegExp(`(?<!${WORD})r(#*)$`);
/**
 * Where key bytes leave a handle, or are made outside one. `own`: looked for in CryptoKit's own files too.
 * `bare`: looked for with the words inside strings blanked, since a title or a message may say "random".
 */
export const PATTERNS = [
  { pattern: "toBytes", find: new RegExp(`(?<!${WORD})toBytes(?!${WORD}|[?!'])`, "g"),
    why: "a key's bytes leave its wiped handle for a ByteArray that nobody wipes" },
  { pattern: "ofBytes?", find: new RegExp(`(?<!${WORD})ofBytes\\?`, "g"),
    why: "a key is made from bytes that were in a ByteArray first, which nobody wipes" },
  // Not `random 16`: a written length under 20. A length on the next line counts as written.
  { pattern: "random", bare: true, find: new RegExp(`(?<!${WORD})(?<!SymmetricKey\\.)random(?!${WORD}|[?!'])(?!\\s+(?:[0-9]|1[0-9])(?!${WORD}|\\.))`, "g"),
    why: "20 random bytes or more, or as many as this lint cannot read, may be a key or a credential, made in a ByteArray that nobody wipes" },
  { pattern: "hkdf", find: new RegExp(`(?<!${WORD})hkdf(?!${WORD}|[?!'])`, "g"),
    why: "derived key bytes come back in a ByteArray that nobody wipes" },
  { pattern: "exportRaw", find: new RegExp(`(?<!${WORD})exportRaw(?!${WORD}|[?!'])`, "g"),
    why: "a key's bytes leave its wiped handle for a ByteArray that nobody wipes" },
  // What the toolchain offers for secrets, and does not yet keep. These hold in CryptoKit's own files as well.
  { pattern: "@[secret", own: true, bare: true, find: new RegExp(`(?:(?<!${WORD})@|(?<!${WORD})attribute\\s*)\\[[^\\]]*(?<!${WORD})secret(?!${WORD})`, "g"),
    why: `on ${LNPP4} a @[secret] structure that an ordinary function returns is unpacked into a stack struct that nobody wipes, and one inside a plain structure is freed without its wipe: no @[secret] until a toolchain that mends both is tagged` },
  { pattern: "SecretBuffer", own: true, find: new RegExp(`(?<!${WORD})SecretBuffer(?!${WORD})`, "g"),
    why: `on ${LNPP4} its bytes have no public C accessor, so native code cannot use it: no SecretBuffer until a toolchain that mends @[secret] is tagged` },
  { pattern: "set_option compiler.", own: true, find: new RegExp(`(?<!${WORD})set_option\\s+compiler\\.`, "g"),
    why: `a compiler option for one file or one definition protects nothing, and on ${LNPP4} it can make callers and callees disagree about how an answer is passed` },
];

/** Folders that hold what is fetched or built, and no source of MailVault's: left alone wherever they are. */
const NOT_SOURCE = ["node_modules", ".lake", "build", ".git", ".wrangler"];
/**
 * The old vault's own Lean, which migrate/build unpacks there to read a vault of that kind. It is not MailVault's to
 * change, and git ignores it. By path: a folder called v1 anywhere else is read.
 */
const NOT_OURS = ["migrate/reader/v1", "migrate/reader/v1.new"];

/**
 * Whether the walk for Lean sources leaves a file or a folder alone.
 * @param {string} path from the repository's root, with `/` between its parts
 */
export function skipped(path) {
  return path.split("/").some((part) => NOT_SOURCE.includes(part))
    || NOT_OURS.some((p) => path === p || path.startsWith(`${p}/`));
}

/** CryptoKit's own definitions and vectors: there `toBytes` is the function itself, or a test of it. */
export const OWN = /^libs\/cryptokit\/(?:CryptoKit\.lean|CryptoKitVectors\.lean|Tests\/)/;

/**
 * Lean source with its comments blanked, line for line. Strings stay: `s!"{k.toBytes}"` is code.
 * With `strings: false` what a string says is blanked too, but for what an interpolated one computes between braces.
 */
export function code(source, { strings = true } = {}) {
  let out = "";
  let i = 0;
  const blank = (text) => text.replace(/[^\n]/g, " ");
  /** What a string says, as against what it computes. */
  const say = (text) => { out += strings ? text : blank(text); };

  // From `/-` to the `-/` that ends it, and a comment inside has to end first.
  const comment = () => {
    let depth = 0;
    do {
      const two = source.slice(i, i + 2);
      if (two === "/-") { depth++; out += "  "; i += 2; }
      else if (two === "-/") { depth--; out += "  "; i += 2; }
      else { out += blank(source[i]); i++; }
    } while (depth > 0 && i < source.length);
  };

  // A string, from its opening quote to the quote that closes it. In `s!"…"`, `m!"…"`, `f!"…"` what stands
  // between braces is code, and a quote there opens a string of its own: `s!"{f "a"}"` is one string with another in it.
  // A `}` outside braces and a `\{` are only said. `r"…"` and `r#"…"#` have no `\` and no braces.
  const string = () => {
    const hashes = RAW.exec(source.slice(Math.max(0, i - 80), i))?.[1];
    // `!"{"` is `not` of a plain string, and its brace opens nothing
    const interpolated = /(?<![A-Za-z0-9_])[smf]!$/.test(source.slice(Math.max(0, i - 3), i));
    out += '"';
    i++;
    if (hashes !== undefined) {
      const close = source.indexOf(`"${hashes}`, i);
      const stop = close < 0 ? source.length : close;
      say(source.slice(i, stop));
      i = stop;
    } else while (i < source.length && source[i] !== '"') {
      if (source[i] === "\\") { say(source.slice(i, i + 2)); i += 2; }
      // The code stops at the brace that closes it, which is then said like any other.
      else if (interpolated && source[i] === "{") { say("{"); i++; lean(true); }
      else { say(source[i]); i++; }
    }
    if (i < source.length) { out += '"'; i++; }
  };

  // Code: to the end of the source, or between a string's braces to the brace that closes them.
  const lean = (braced) => {
    let braces = 0;
    while (i < source.length) {
      const two = source.slice(i, i + 2);
      if (two === "/-") comment();
      else if (two === "--") {
        const end = source.indexOf("\n", i);
        const stop = end < 0 ? source.length : end;
        out += blank(source.slice(i, stop));
        i = stop;
      } else if (source[i] === '"') string();
      else {
        // A character, as in '"', '-' or '}': not the start of a string or a comment, nor a brace. The mark that
        // ends a name, as in `by'`, has no second one two places on.
        const char = /^'(?:\\.|[^\\'\n])'/.exec(source.slice(i, i + 4));
        if (char) { out += char[0]; i += char[0].length; continue; }
        if (braced && source[i] === "}" && braces === 0) return;
        if (source[i] === "{") braces++;
        if (source[i] === "}") braces--;
        out += source[i];
        i++;
      }
    }
  };
  lean(false);
  return out;
}

/** What starts something new at the left margin. The last line's kinds have no name of their own: the word is the name. */
const DECLARATION = new RegExp("^(?:@\\[[^\\]]*\\]\\s*)*(?:(?:private|protected|partial|noncomputable|unsafe|nonrec|local|scoped)\\s+)*"
  + "(def|theorem|abbrev|instance|structure|inductive|class|opaque|axiom|example|initialize|builtin_initialize"
  + "|attribute|macro|macro_rules|syntax|elab|elab_rules|notation|export|#[a-z_]+)(?:\\s+(.*))?$");
const NAMED = new Set(["def", "theorem", "abbrev", "instance", "structure", "inductive", "class", "opaque", "axiom", "example"]);

/**
 * Every use of a pattern, and the declaration it stands in: its full name, as `Vault.Opener.ofKit`. A declaration
 * starts at the left margin; a line before the first one is in "(top of file)". A name moves less than a line number.
 * @returns {{ file: string, in: string, pattern: string, line: number }[]}
 */
export function sites(file, source) {
  const kept = code(source);
  const bare = code(source, { strings: false });
  /** @type {(string | null)[]} */
  const open = [];
  let within = "(top of file)";
  // By the bare text: a line of a long string may begin with `end` or `def`.
  const withins = bare.split("\n").map((line) => {
    const space = /^namespace\s+(\S+)/.exec(line);
    const declared = DECLARATION.exec(line);
    if (space) open.push(space[1]);
    else if (/^(?:(?:noncomputable\s+)?section|mutual)\b/.test(line)) open.push(null);
    else if (/^end\b/.test(line)) open.pop();
    else if (declared) {
      const [, kind, after] = declared;
      const rest = (after ?? "").trim();
      const named = NAMED.has(kind) ? /^[^\s:({[⦃]+/.exec(rest)?.[0]
        : /initialize$/.test(kind) ? /^([^\s:({[⦃←]+)\s*(?::|←|<-)/.exec(rest)?.[1] ?? kind : kind;
      // An instance with no name is known by what it is an instance of.
      const name = named ?? `${kind} ${rest.replace(/^:\s*/, "").replace(/\s*(?:where|:=).*$/, "")}`.trim();
      within = [...open.filter((n) => n !== null), name.replace(/^_root_\./, "")].join(".");
    }
    return within;
  });
  const found = [];
  PATTERNS.forEach((p, order) => {
    if (!p.own && OWN.test(file)) return;
    const text = p.bare ? bare : kept;
    for (const m of text.matchAll(p.find)) {
      const line = text.slice(0, m.index).split("\n").length;
      found.push({ file, in: withins[line - 1], pattern: p.pattern, line, order });
    }
  });
  return found.sort((x, y) => x.line - y.line || x.order - y.order).map(({ order, ...site }) => site);
}

const LIST = "scripts/secret-allow.json";
const text = (value) => typeof value === "string" && value.trim() !== "";

/**
 * @param {{ path: string, source: string }[]} files the Lean sources
 * @param {{ file: string, in: string, pattern: string, count?: number, reason: string, removed_by: string }[]} allowed
 */
export function lintSource(files, allowed) {
  const problems = [];
  const found = files.flatMap((f) => sites(f.path, f.source));
  const key = (s) => `${s.file}\n${s.in}\n${s.pattern}`;
  /** @type {Map<string, typeof found>} */
  const groups = new Map();
  for (const s of found) groups.set(key(s), [...(groups.get(key(s)) ?? []), s]);

  const listed = new Map();
  for (const entry of allowed) {
    const name = `${LIST}: ${entry.file}, ${entry.in}, ${entry.pattern}`;
    if (![entry.file, entry.in, entry.pattern].every(text)) { problems.push(`${LIST}: an entry needs file, in and pattern: ${JSON.stringify(entry)}`); continue; }
    if (!PATTERNS.some((p) => p.pattern === entry.pattern)) problems.push(`${name}: "${entry.pattern}" is not a pattern this lint looks for`);
    if (!text(entry.reason)) problems.push(`${name}: say why, in "reason"`);
    if (!REMOVED_BY.includes(entry.removed_by)) problems.push(`${name}: "removed_by" must be one of ${REMOVED_BY.join(", ")}`);
    if (entry.count !== undefined && !(Number.isInteger(entry.count) && entry.count > 0)) problems.push(`${name}: "count" must be a whole number above 0`);
    if (listed.has(key(entry))) problems.push(`${name}: listed twice`);
    listed.set(key(entry), entry);
  }

  for (const [k, uses] of groups) {
    const entry = listed.get(k);
    const { file, in: within, pattern } = uses[0];
    const may = entry ? entry.count ?? 1 : 0;
    if (uses.length <= may) continue;
    const { why } = PATTERNS.find((p) => p.pattern === pattern);
    for (const use of uses.slice(may)) {
      problems.push(entry
        ? `${file}:${use.line}: ${pattern} in ${within}: ${uses.length} uses, and ${LIST} allows ${may}. ${why}.`
        : `${file}:${use.line}: ${pattern} in ${within}: ${why}. Keep it in the handle, or add it to ${LIST} with the reason and the phase that removes it.`);
    }
  }
  for (const [k, entry] of listed) {
    const left = groups.get(k)?.length ?? 0;
    const name = `${LIST}: ${entry.file}, ${entry.in}, ${entry.pattern}`;
    if (left === 0) problems.push(`${name}: stale, nothing matches it any more: delete this entry`);
    else if (left < (entry.count ?? 1)) problems.push(`${name}: stale, it allows ${entry.count} uses and ${left} ${left === 1 ? "is" : "are"} left: lower "count"`);
  }
  return { sites: found, problems };
}

/**
 * Every function in a generated C file that hands its answer back as a plain struct of numbers.
 * A declaration ends in `;` and is not one.
 * @returns {{ function: string, returns: string, line: number }[]}
 */
export function unboxed(c) {
  const found = [];
  for (const m of c.matchAll(/^(?:LEAN_EXPORT\s+|static\s+|inline\s+)*(_lean_ur_\w+)\s+(\w+)\s*\([^;{]*\)\s*\{/gm)) {
    found.push({ function: m[2], returns: m[1], line: c.slice(0, m.index).split("\n").length });
  }
  return found;
}

/** A Lean name as Lean writes it in a C symbol: `Vault.Opener.ofKit` is `Vault_Opener_ofKit`, `digit?` is `digit_x3f`. */
export function mangled(name) {
  return name.split(".").map((part) => [...part].map((ch) => {
    if (/[A-Za-z0-9]/.test(ch)) return ch;
    if (ch === "_") return "__";
    const point = ch.codePointAt(0);
    return point < 0x100 ? `_x${point.toString(16).padStart(2, "0")}` : point < 0x10000 ? `_u${point.toString(16).padStart(4, "0")}` : `_U${point.toString(16).padStart(8, "0")}`;
  }).join("")).join("_");
}

/**
 * Is this C function made from that declaration, or from one in its namespace, or a copy specialised for one?
 * By the name alone: a function elsewhere that hands the same type back is not known by it.
 */
export function belongsTo(symbol, declaration) {
  const m = mangled(declaration).replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  return new RegExp(`(?:_|00)${m}(?:_|$)`).test(symbol);
}

/** A generated file's module, from where it is: `Vault/Mail.c` in a Lake tree, `Vault_Mail.c` in LeanNative's flat one. */
const sameModule = (module, path) => {
  const stem = path.replace(/\.c$/, "");
  return stem.replaceAll("/", ".") === module || stem === module.replaceAll(".", "_");
};

/**
 * @param {{ tree: string, path: string, build: string, files: { path: string, source: string }[] | null }[]} trees
 *   each build tree with its generated C; `files: null` when the tree is not there
 * @param {{ secret_declarations: { declaration: string, returns?: string, reason: string }[], key_modules: Record<string, string[]>,
 *   unboxed: { module: string, function: string, returns: string, reason: string }[] }} list
 * @param {string[]} required trees that must be there
 */
export function lintC(trees, list, required = []) {
  const problems = [];
  const read = [];
  const secrets = list.secret_declarations ?? [];
  const modules = [...new Set(Object.values(list.key_modules ?? {}).flat())];
  const baseline = list.unboxed ?? [];
  for (const s of secrets) {
    if (!text(s.declaration) || !text(s.reason)) problems.push(`${LIST}: a secret declaration needs declaration and reason: ${JSON.stringify(s)}`);
    if (s.returns !== undefined && !/^_lean_ur_\w+$/.test(s.returns)) problems.push(`${LIST}: ${s.declaration}: "returns" must be the struct it would be unpacked into, as _lean_ur_u64_u64: ${JSON.stringify(s.returns)}`);
  }
  for (const b of baseline) {
    const name = `${LIST}: ${b.module}, ${b.function}`;
    if (![b.module, b.function, b.returns].every(text)) { problems.push(`${LIST}: an unboxed function needs module, function and returns: ${JSON.stringify(b)}`); continue; }
    if (!text(b.reason)) problems.push(`${name}: say why it is harmless, in "reason"`);
    if (!modules.includes(b.module)) problems.push(`${name}: ${b.module} is not among "key_modules"`);
    if (baseline.filter((o) => o.module === b.module && o.function === b.function).length > 1) problems.push(`${name}: listed twice`);
  }
  for (const name of required) if (!trees.some((t) => t.tree === name)) problems.push(`generated C: there is no tree called "${name}"`);

  /** module → the unboxed functions found, in every tree that has the module */
  const seen = new Map();
  for (const t of trees) {
    if (t.files === null) {
      if (required.includes(t.tree)) problems.push(`generated C: ${t.path} is not there, so nothing in it was checked. Build it first: ${t.build}`);
      else read.push(`${t.path}: not there, nothing checked`);
      continue;
    }
    let count = 0;
    let checked = 0;
    for (const f of t.files) {
      const module = modules.find((m) => sameModule(m, f.path));
      const found = unboxed(f.source);
      count += found.length;
      if (module) { checked++; seen.set(module, [...(seen.get(module) ?? []), ...found]); }
      for (const u of found) {
        const at = `${t.path}/${f.path}:${u.line}`;
        const secret = secrets.find((s) => text(s.declaration) && belongsTo(u.function, s.declaration));
        const known = module && baseline.find((b) => b.module === module && b.function === u.function);
        const shaped = secrets.find((s) => s.returns === u.returns);
        if (secret) problems.push(`${at}: ${u.function} returns ${secret.declaration} unpacked into the plain struct ${u.returns}, which nobody wipes. A secret lives only in an object whose finalizer wipes it.`);
        else if (shaped && !known) problems.push(`${at}: ${u.function} returns the plain struct ${u.returns}, which is what ${shaped.declaration} is unpacked into, and nobody wipes it. Read it: if it cannot be one, list its module among "key_modules" and the function in "unboxed" in ${LIST}, with the reason.`);
        if (!module) continue;
        if (!known) problems.push(`${at}: ${u.function} is new in ${module}, which holds keys, and returns the plain struct ${u.returns}, which nobody wipes. Read it: if no key's bytes can be in that struct, add it to "unboxed" in ${LIST} with the reason.`);
        else if (known.returns !== u.returns) problems.push(`${at}: ${u.function} now returns ${u.returns}, and ${LIST} says ${known.returns}. Read it again, and correct the entry.`);
      }
    }
    if (required.includes(t.tree)) {
      const own = list.key_modules?.[t.tree] ?? [];
      if (own.length === 0) problems.push(`${LIST}: "key_modules" names no module for "${t.tree}", so to require it is to check nothing`);
      for (const m of own) {
        if (!t.files.some((f) => sameModule(m, f.path))) problems.push(`generated C: ${t.path} has no ${m}, so it was not checked. Build it first: ${t.build}`);
      }
    }
    read.push(`${t.path}: ${t.files.length} files, ${count} unboxed functions, ${checked} of the modules that hold keys`);
  }
  for (const b of baseline) {
    if (seen.has(b.module) && !seen.get(b.module).some((u) => u.function === b.function)) {
      problems.push(`${LIST}: ${b.module}, ${b.function}: stale, the generated C has no such function any more: delete this entry`);
    }
  }
  return { read, problems };
}

/**
 * What the runner was asked: `--require lean,app` or `--require=lean,app`, and nothing else. A word it does not know
 * is refused, since a misspelt `--require` would otherwise require nothing and pass.
 * @param {string[]} args @param {string[]} trees the names there are
 */
export function asked(args, trees) {
  const required = [];
  const problems = [];
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (a !== "--require" && !a.startsWith("--require=")) { problems.push(`"${a}" is not understood: the one option is --require ${trees.join(",")}`); continue; }
    const names = (a === "--require" ? args[++i] ?? "" : a.slice("--require=".length)).split(",").filter((n) => n !== "");
    if (names.length === 0) problems.push(`--require names no tree: one or more of ${trees.join(",")}`);
    for (const n of names) {
      if (!trees.includes(n)) problems.push(`--require: there is no tree called "${n}": one or more of ${trees.join(",")}`);
      else if (!required.includes(n)) required.push(n);
    }
  }
  return { required, problems };
}
