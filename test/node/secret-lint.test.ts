import { describe, expect, it } from "vitest";
import { asked, belongsTo, code, lintC, lintSource, mangled, sites, skipped, unboxed } from "../../scripts/secret-lib.mjs";

const KEYS = "lean/Vault/Keys.lean";
const lean = (source: string, path = KEYS) => [{ path, source }];
const allow = (within: string, pattern: string, more: object = {}) => ({ file: KEYS, in: within, pattern, reason: "Sealed to a holder.", removed_by: "Phase 1", ...more });
const LOCK = "namespace Vault\ndef Epoch.lock (e : Epoch) : ByteArray :=\n  e.key.toBytes\nend Vault\n";

describe("finding where key bytes leave their handle", () => {
  it("names the declaration a use stands in, with its namespace, and not only the line", () => {
    const source = "namespace Vault\n\nprivate def keyFrom (m : SymmetricKey) :=\n  PrivateKey.ofBytes? (m.derive x).toBytes\n\nend Vault\ndef other := random 32\ndef last (k : Key) := k.toBytes\n";
    expect(sites(KEYS, source)).toEqual([
      { file: KEYS, in: "Vault.keyFrom", pattern: "toBytes", line: 4 },
      { file: KEYS, in: "Vault.keyFrom", pattern: "ofBytes?", line: 4 },
      { file: KEYS, in: "other", pattern: "random", line: 7 },
      { file: KEYS, in: "last", pattern: "toBytes", line: 8 },
    ]);
  });

  it("finds each pattern, and an instance with no name by what it is an instance of", () => {
    const source = "instance : ToJson Device where\n  toJson d := toBase64 (hkdf d.key.toBytes salt info 32)\n@[inline] def raw (k : Secret) := exportRaw k\n";
    expect(sites(KEYS, source).map((s) => `${s.in}: ${s.pattern}`)).toEqual(["instance ToJson Device: toBytes", "instance ToJson Device: hkdf", "raw: exportRaw"]);
  });

  it("does not take a longer name, or a word in a comment", () => {
    const source = "/-- `toBytes` is not used here. /- nor `hkdf` -/ -/\ndef a := (k.toBytesX, intoBytes k, k.toBytes?, hkdfRaw y, myhkdf y, randomRaw 32, exportRawly k, noexportRaw k) -- ofBytes?\n";
    expect(sites(KEYS, source)).toEqual([]);
  });

  it("goes on blanking a comment until the comment inside it and the comment itself have both ended", () => {
    expect(sites(KEYS, "/- a /- b -/ k.toBytes -/\ndef a := 1\n")).toEqual([]);
    expect(sites(KEYS, "/- a /- b -/ c -/\ndef a := k.toBytes\n").map((s) => s.line)).toEqual([2]);
  });

  it("takes random bytes of 20 or more for a key, and fewer for a salt, a nonce or an id", () => {
    const found = (source: string) => sites(KEYS, `def a := do\n  ${source}\n`).map((s) => s.pattern);
    for (const few of ["random 4", "(random 16 : IO _)", "hexOf (← CryptoKit.random 8)", "random 19", "random\n    16"]) expect(found(few), few).toEqual([]);
    for (const many of ["random 20", "random 24", "(random 32 : IO _)", "CryptoKit.random 48", "random 160", "random 320"]) expect(found(many), many).toEqual(["random"]);
  });

  it("takes a length it cannot read for a key: a name, brackets, another base, the next line", () => {
    const found = (source: string) => sites(KEYS, `def a := do\n  ${source}\n`).map((s) => s.pattern);
    for (const unread of ["random n", "random (32)", "random <| 32", "random 0x20", "random\n    32", "xs.mapM random", "random 1_6", "random 16.5"]) expect(found(unread), unread).toEqual(["random"]);
  });

  it("lets a key made in its handle pass, and a word that only says random", () => {
    const source = "def a := do\n  let k ← SymmetricKey.random\n  check \"random bytes are as many as asked\" (randomly 32, nonrandom 32)\n  fail \"Use six or more random words.\"\n";
    expect(sites(KEYS, source)).toEqual([]);
  });

  it("sees what an interpolated string computes, and not what a string only says", () => {
    expect(sites(KEYS, 'def a := do\n  tell s!"random 32: {hexOf (← random 32)} random 32"\n').map((s) => s.pattern)).toEqual(["random"]);
    expect(sites(KEYS, 'def a := do\n  tell "random 32: {hexOf (← random 32)}"\n')).toEqual([]);
    expect(code('s!"a{b}c" ++ "d{e}"', { strings: false })).toBe('s!"  b  " ++ "    "');
  });

  it("reads a string as code, and is not misled by a quote or a comment sign inside one", () => {
    expect(code('def a := "-- not a comment" ++ s!"{k.toBytes}" -- a comment')).toBe(`def a := "-- not a comment" ++ s!"{k.toBytes}"${" ".repeat(13)}`);
    expect(sites(KEYS, "def a (by' : Key) (c : Char) := c == '\"' && by'.toBytes == x -- \"\n").map((s) => s.pattern)).toEqual(["toBytes"]);
  });

  it("does not take a quote that is a character for the start of a string", () => {
    // were '"' to open a string, it would close at the next quote, and ` -- y".toBytes` would be a comment
    expect(sites(KEYS, "def a (c : Char) := c == '\"' && \"x -- y\".toBytes == z\n").map((s) => s.pattern)).toEqual(["toBytes"]);
    expect(code("def a := c == '\"' -- gone")).toBe(`def a := c == '"'${" ".repeat(8)}`);
  });

  it("reads a string inside an interpolated one's braces as a string, so a comment sign in it hides nothing", () => {
    const leak = 'def Vault.leak (k : CryptoKit.PrivateKey) (x : String) : String := s!"{x.replace "--" "-"}{Vault.toBase64 k.toBytes}"\n';
    expect(sites(KEYS, leak)).toEqual([{ file: KEYS, in: "Vault.leak", pattern: "toBytes", line: 1 }]);
    expect(code(leak)).toBe(leak);
    const rest = 'def Vault.note (x : String) : String := s!"{x.replace "/-" "-"}"\ndef Vault.leak2 (k) := k.toBytes\n';
    expect(sites(KEYS, rest)).toEqual([{ file: KEYS, in: "Vault.leak2", pattern: "toBytes", line: 2 }]);
    expect(code(rest)).toBe(rest);
  });

  it("goes as deep as the strings go: one in the braces of one in the braces of another", () => {
    const deep = 'def a (k : Key) := s!"{f s!"{g "--"}/-"}{k.toBytes}" ++ s!"{f s!"{g "{"}"}" -- gone\ndef b (k : Key) := exportRaw k\n';
    expect(sites(KEYS, deep).map((s) => `${s.in}: ${s.pattern}`)).toEqual(["a: toBytes", "b: exportRaw"]);
    expect(code(deep)).toBe(deep.replace("-- gone", "       "));
    const said = 'def a := do\n  tell s!"random 32 {f s!"random 32 {hexOf (← random 32)} random 32" "random 32"} random 32"\n';
    expect(sites(KEYS, said)).toEqual([{ file: KEYS, in: "a", pattern: "random", line: 2 }]);
    expect(code('s!"a{f "b" s!"c{d}e" g}h"', { strings: false })).toBe('s!"  f " " s!"  d  " g  "');
  });

  it("takes a string after `!` alone, or after another name's `!`, as a plain one whose brace opens nothing", () => {
    const not = 'def a (x : String) : Bool := !"{".isEmpty && x != "/-"\ndef b (k : PrivateKey) := k.toBytes\n';
    expect(code(not).split("\n")[1]).toBe("def b (k : PrivateKey) := k.toBytes");
    const other = 'def a := xs!"{" ++ "/-"\ndef b (k : PrivateKey) := k.toBytes\n';
    expect(code(other).split("\n")[1]).toBe("def b (k : PrivateKey) := k.toBytes");
    for (const mark of ["s", "m", "f"]) expect(code(`def a := ${mark}!"{k.toBytes}"`, { strings: false })).toContain("k.toBytes");
    expect(code('def a := !"{k.toBytes}"', { strings: false })).not.toContain("toBytes");
  });

  it("ends an interpolated string's braces at their own brace, not one of a structure or a character inside", () => {
    const source = 'def a (k : Key) := s!"{({ fst := 1, snd := \'}\' } : Nat × Char).1} random 32 {k.toBytes} random 32"\ndef b := random 32\n';
    expect(sites(KEYS, source).map((s) => `${s.in}: ${s.pattern}`)).toEqual(["a: toBytes", "b: random"]);
    expect(code('s!"a{ {b} }c{d}e"', { strings: false })).toBe('s!"   {b}    d  "');
  });

  it("blanks a comment between an interpolated string's braces, and a quote in it opens nothing", () => {
    const source = 'def a (k : Key) := s!"{k.size -- not k.toBytes "\n} {k.size /- nor "exportRaw k } -/ }"\ndef b (k : Key) := k.toBytes\n';
    expect(sites(KEYS, source).map((s) => `${s.in}: ${s.pattern}`)).toEqual(["b: toBytes"]);
  });

  it("takes a closing brace with none open, and a brace after a backslash, for what the string says", () => {
    const found = (source: string) => sites(KEYS, `def a := do\n  tell ${source}\n`).map((s) => s.pattern);
    expect(found('s!"a}{(← random 32).size}"')).toEqual(["random"]);
    expect(found('s!"a}}{(← random 32).size} random 32"')).toEqual(["random"]);
    expect(found('s!"\\{(← random 32)}"')).toEqual([]);
    expect(found('s!"\\{\\"salt\\":{(← random 32)}}"')).toEqual(["random"]);
    expect(code('s!"a}{b}\\{c}{d}"', { strings: false })).toBe('s!"   b      d "');
    expect(code('s!"a\\"{b}" -- gone', { strings: false })).toBe(`s!"    b "${" ".repeat(8)}`);
  });

  it("takes a string marked r as written: a backslash escapes nothing, and it ends at its own quote and hashes", () => {
    // were the backslash to escape the quote, the string would run on to the next line's, and `/-` would open a comment
    const source = 'def a := r"\\"\ndef b := "/-"\ndef c (k : Key) := k.toBytes\n';
    expect(sites(KEYS, source).map((s) => `${s.in}: ${s.pattern}`)).toEqual(["c: toBytes"]);
    const hashed = 'def a := r#"a "/-" random 32 \\"# ++ r##"b "# c"## -- gone\ndef b (k : Key) := (k.toBytes, random 32)\n';
    expect(sites(KEYS, hashed).map((s) => `${s.in}: ${s.pattern}`)).toEqual(["b: toBytes", "b: random"]);
    expect(code(hashed)).toBe(hashed.replace("-- gone", "       "));
    // a name that ends in r is not the mark
    expect(sites(KEYS, 'def a (xr : String → Nat) := xr"\\" ++ random 32 -- "\n')).toEqual([]);
  });

  it("keeps its place in a comment, a string or a character that is odd or never ends", () => {
    // `/-/` opens a comment and does not close it; `-/-` closes one and does not open the next
    expect(sites(KEYS, "/-/ k.toBytes -/\ndef a := 1\n")).toEqual([]);
    expect(sites(KEYS, "/- /- a -/- b -/\ndef a (k : Key) := k.toBytes /- -/\n").map((s) => s.line)).toEqual([2]);
    expect(code("def a := 1 /- never ends\n")).toBe(`def a := 1 ${" ".repeat(13)}\n`);
    expect(code('def a := "never ends')).toBe('def a := "never ends');
    expect(code('def a := s!"never {ends')).toBe('def a := s!"never {ends');
    expect(code('def a := r#"never ends"', { strings: false })).toBe(`def a := r#"${" ".repeat(11)}`);
    expect(code('r"\\" -- gone')).toBe(`r"\\"${" ".repeat(8)}`);
    // a character written with a backslash, one that a comment follows at once, and a name's mark at a line's end
    expect(sites(KEYS, "def a (c : Char) := c == '\\\"' && \"x -- y\".toBytes == z\n").map((s) => s.pattern)).toEqual(["toBytes"]);
    expect(code("def a := 'a'-- gone")).toBe(`def a := 'a'${" ".repeat(7)}`);
    expect(sites(KEYS, "def a (f' : Nat) := f'\n'\"' == (← random 32) -- \"\n").map((s) => s.pattern)).toEqual(["random"]);
    // a closing brace that nothing opened does not end the reading of the file
    expect(sites(KEYS, "def a := 1 }\ndef b (k : Key) := k.toBytes\n").map((s) => s.in)).toEqual(["b"]);
  });

  it("names what else starts at the left margin, so a use after it is not put down to the declaration before", () => {
    const source = [
      "namespace MV", "def a := 1", "initialize cache : IO.Ref ByteArray ← do IO.mkRef (← key).toBytes", "def b := 1", "initialize", "  discard k.toBytes",
      "local instance : ToJson Key := ⟨fun k => toJson k.toBytes⟩", "#guard (k.toBytes).size == 32", "scoped macro \"raw\" : term => `(k.toBytes)", "end MV",
      "attribute [local simp] Key.toBytes in", "export Vault (toBytes)",
    ].join("\n");
    expect(sites(KEYS, source).map((s) => s.in)).toEqual(["MV.cache", "MV.initialize", "MV.instance ToJson Key", "MV.#guard", "MV.macro", "attribute", "export"]);
  });

  it("does not take a line of a long string for a declaration or the end of a namespace", () => {
    const source = "namespace Vault\ndef words := \"abandon \\\nend Vault \\\ndef other\"\ndef key (k : Key) := k.toBytes\nend Vault\n";
    expect(sites(KEYS, source).map((s) => s.in)).toEqual(["Vault.key"]);
  });

  it("leaves CryptoKit's own definitions and vectors alone, and nothing else of its", () => {
    const source = "def toBytes (k : SymmetricKey) : ByteArray := exportRaw k.secret\n";
    expect(sites("libs/cryptokit/CryptoKit.lean", source)).toEqual([]);
    expect(sites("libs/cryptokit/Tests/Vectors.lean", source)).toEqual([]);
    expect(sites("libs/cryptokit/native/CryptoKitLeanBridge.lean", source)).toHaveLength(2);
  });
});

describe("what the walk for sources leaves alone", () => {
  it("leaves what is fetched or built, wherever it is", () => {
    for (const path of ["lean/.lake", "libs/cryptokit/.lake/packages/x", "app/ios/build", "node_modules", "app/node_modules/x", ".git", "migrate/.wrangler", "migrate/build"]) expect(skipped(path), path).toBe(true);
  });

  it("leaves the old vault's sources that migrate/build unpacks, and reads a folder of that name anywhere else", () => {
    for (const path of ["migrate/reader/v1", "migrate/reader/v1/Vault/Keys.lean", "migrate/reader/v1.new", "migrate/reader/v1.new/Vault.lean"]) expect(skipped(path), path).toBe(true);
    for (const path of ["migrate/reader", "migrate/reader/Reader.lean", "migrate/reader/v1.lean", "migrate/reader/v10", "migrate/reader/v1.newer/A.lean", "migrate/v1/A.lean", "lean/v1/A.lean", "lean/migrate/reader/v1/A.lean", "v1", "lean/Vault/Keys.lean", "lean/builder/A.lean", "app/App/Build.lean"]) expect(skipped(path), path).toBe(false);
  });
});

describe("holding the sources to the list", () => {
  it("passes a place that is listed", () => {
    expect(lintSource(lean(LOCK), [allow("Vault.Epoch.lock", "toBytes")]).problems).toEqual([]);
  });

  it("refuses a place that is not listed, and says why and what to do", () => {
    expect(lintSource(lean(LOCK), []).problems).toEqual([
      "lean/Vault/Keys.lean:3: toBytes in Vault.Epoch.lock: a key's bytes leave its wiped handle for a ByteArray that nobody wipes. Keep it in the handle, or add it to scripts/secret-allow.json with the reason and the phase that removes it.",
    ]);
  });

  it("does not take an entry for another declaration, another file or another pattern as leave", () => {
    for (const entry of [allow("Vault.Epoch.unlock", "toBytes"), allow("Vault.Epoch.lock", "ofBytes?"), allow("Vault.Epoch.lock", "toBytes", { file: "lean/Vault/Mail.lean" })]) {
      const { problems } = lintSource(lean(LOCK), [entry]);
      expect(problems.join("\n")).toMatch(/Keys\.lean:3: toBytes in Vault\.Epoch\.lock/);
      expect(problems.join("\n")).toMatch(/stale, nothing matches it any more: delete this entry/);
    }
  });

  it("refuses an entry that matches nothing any more, so the list only shrinks", () => {
    const gone = LOCK.replace("e.key.toBytes", "e.key.sealed");
    expect(lintSource(lean(gone), [allow("Vault.Epoch.lock", "toBytes")]).problems).toEqual([
      "scripts/secret-allow.json: lean/Vault/Keys.lean, Vault.Epoch.lock, toBytes: stale, nothing matches it any more: delete this entry",
    ]);
  });

  it("counts: a second use in a listed declaration is refused, and a count that is too high is stale", () => {
    const twice = LOCK.replace("e.key.toBytes", "e.key.toBytes ++\n  e.old.toBytes");
    expect(lintSource(lean(twice), [allow("Vault.Epoch.lock", "toBytes")]).problems).toEqual([
      "lean/Vault/Keys.lean:4: toBytes in Vault.Epoch.lock: 2 uses, and scripts/secret-allow.json allows 1. a key's bytes leave its wiped handle for a ByteArray that nobody wipes.",
    ]);
    expect(lintSource(lean(twice), [allow("Vault.Epoch.lock", "toBytes", { count: 2 })]).problems).toEqual([]);
    expect(lintSource(lean(LOCK), [allow("Vault.Epoch.lock", "toBytes", { count: 2 })]).problems.join()).toMatch(/stale, it allows 2 uses and 1 is left: lower "count"/);
  });

  it.each([
    ["no reason", { reason: " " }, /say why, in "reason"/],
    ["no phase that removes it", { removed_by: "soon" }, /"removed_by" must be one of Phase 1, .*, kept/],
    ["a pattern the lint does not look for", { pattern: "toBytez" }, /"toBytez" is not a pattern this lint looks for/],
    ["a count of nothing", { count: 0 }, /"count" must be a whole number above 0/],
  ])("refuses an entry with %s", (_, more, message) => {
    expect(lintSource(lean(LOCK), [allow("Vault.Epoch.lock", "toBytes", more)]).problems.join("\n")).toMatch(message);
  });

  it("refuses an entry given twice", () => {
    const entry = allow("Vault.Epoch.lock", "toBytes");
    expect(lintSource(lean(LOCK), [entry, entry]).problems.join()).toMatch(/listed twice/);
  });

  it.each([
    ["@[secret] on a structure", "@[secret] structure Kit where\n  bytes : ByteArray\n", "@[secret", /toolchain v4\.38\.0-lnpp\.4 a @\[secret\] structure .* unpacked into a stack struct that nobody wipes.* no @\[secret\] until/],
    ["secret among other attributes", "@[inline, secret]\ndef kit := 1\n", "@[secret", /no @\[secret\] until/],
    ["secret among attributes on two lines", "@[inline,\n  secret]\ndef kit := 1\n", "@[secret", /no @\[secret\] until/],
    ["secret under its namespace", "@[Lean.secret] structure Kit where\n  bytes : ByteArray\n", "@[secret", /no @\[secret\] until/],
    ["secret given afterwards", "def kit := 1\nattribute [secret] kit\n", "@[secret", /no @\[secret\] until/],
    ["a SecretBuffer", "def kit : IO SecretBuffer := make 20\n", "SecretBuffer", /its bytes have no public C accessor, so native code cannot use it: no SecretBuffer until/],
    ["a compiler option for a file", "set_option compiler.unboxScalars false\ndef kit := 1\n", "set_option compiler.", /protects nothing, and on toolchain v4\.38\.0-lnpp\.4 it can make callers and callees disagree/],
    ["a compiler option for one definition", "def a := 1\nset_option compiler.extract_closed false in\ndef kit := 1\n", "set_option compiler.", /protects nothing/],
  ])("refuses %s, in CryptoKit's own files too", (_, source, pattern, message) => {
    for (const path of [KEYS, "libs/cryptokit/CryptoKit.lean"]) {
      const { sites: found, problems } = lintSource(lean(source, path), []);
      expect(found.map((s) => s.pattern)).toContain(pattern);
      expect(problems.join("\n")).toMatch(message);
    }
  });

  it("does not take another option, an attribute that only names the word, or a comment for one", () => {
    const source = "set_option maxHeartbeats 400000\n@[extern \"secret\"] opaque a : Nat\n@[extern \"my secret\"] opaque c : Nat\n@[secretive] def b := 1\n@[nosecret] def d := 1\n@[inline] def secret (xs : List Nat) := xs matches all@[secret]\n-- @[secret] and set_option compiler.x are not for lnpp.4\n";
    expect(lintSource(lean(source), []).problems).toEqual([]);
  });

  it("refuses an entry that does not say where: no file, no declaration or no pattern", () => {
    for (const missing of ["file", "in", "pattern"]) {
      const { problems } = lintSource(lean(LOCK), [{ ...allow("Vault.Epoch.lock", "toBytes"), [missing]: undefined } as never]);
      expect(problems.join("\n"), missing).toMatch(/an entry needs file, in and pattern: \{/);
      expect(problems.join("\n"), missing).toMatch(/Keys\.lean:3: toBytes in Vault\.Epoch\.lock/);
    }
  });

  it("lets one through only by the list, which then says why", () => {
    const source = "set_option compiler.extract_closed false\n";
    expect(lintSource(lean(source), [{ file: KEYS, in: "(top of file)", pattern: "set_option compiler.", reason: "A measurement.", removed_by: "kept" }]).problems).toEqual([]);
  });
});

const LOOP = "lp_mailvault___private_Init_While_0__repeatM_erased___at___00Vault_openBeginning_spec__0___unbox";
const C = [
  "typedef struct { size_t f0; uint8_t f1; } _lean_ur_us_u8;",
  `LEAN_EXPORT _lean_ur_us_u8 ${LOOP}(size_t, lean_object*);`,
  "LEAN_EXPORT lean_object* lp_mailvault_Vault_openBeginning(lean_object* v_r_1_){",
  "}",
  `LEAN_EXPORT _lean_ur_us_u8 ${LOOP}(size_t v_n_1_, lean_object* v_object_2_){`,
  "_lean_ur_us_u8 _ur_ret;",
  "return _ur_ret;",
  "}",
  `_lean_ur_us_u8 _ur_res = ${LOOP}(v_n_1_, v_object_2_);`,
].join("\n");
const KEY = "LEAN_EXPORT _lean_ur_u64_u64_u64_u64 lp_mailvault_Vault_Kit_make___unbox(lean_object* v_x_1_){\n}\n";
const tree = (files: { path: string; source: string }[] | null, name = "lean") => ({ tree: name, path: `${name}/.lake/build/ir`, build: `(cd ${name} && lake build)`, files });
const list = (more: object = {}) => ({
  secret_declarations: [] as { declaration: string; reason: string }[],
  key_modules: { lean: ["Vault.Mail", "Vault.Keys"] } as Record<string, string[]>,
  unboxed: [{ module: "Vault.Mail", function: LOOP, returns: "_lean_ur_us_u8", reason: "A count and a yes or no." }],
  ...more,
});
const MAIL = { path: "Vault/Mail.c", source: C };
const KEYS_C = { path: "Vault/Keys.c", source: "" };

describe("reading the generated C", () => {
  it("finds a function that returns a plain struct, and its type: a definition, not a declaration or a call", () => {
    expect(unboxed(C)).toEqual([{ function: LOOP, returns: "_lean_ur_us_u8", line: 5 }]);
  });

  it("writes a Lean name as the C symbol has it", () => {
    expect(mangled("Vault.Opener.ofKit")).toBe("Vault_Opener_ofKit");
    expect(mangled("CryptoKit.Vectors.digit?")).toBe("CryptoKit_Vectors_digit_x3f");
    expect(mangled("Std.Range.forIn'.loop")).toBe("Std_Range_forIn_x27_loop");
    expect(mangled("MV.rows_key")).toBe("MV_rows__key");
  });

  it("knows a declaration's own function, one in its namespace and a copy made for it, and not a longer name", () => {
    expect(belongsTo("lp_mailvault_Vault_Kit_make___unbox", "Vault.Kit")).toBe(true);
    expect(belongsTo("lp_mailvault___private_Vault_Keys_0__Vault_Kit_make___unbox", "Vault.Kit.make")).toBe(true);
    expect(belongsTo(LOOP, "Vault.openBeginning")).toBe(true);
    expect(belongsTo("lp_mailvault_Vault_Kitchen_make___unbox", "Vault.Kit")).toBe(false);
  });
});

describe("holding the generated C to the list", () => {
  it("passes what is listed, and says what it read", () => {
    const { read, problems } = lintC([tree([MAIL, KEYS_C, { path: "Vault/Links.c", source: KEY }]), tree(null, "app")], list());
    expect(problems).toEqual([]);
    expect(read).toEqual(["lean/.lake/build/ir: 3 files, 2 unboxed functions, 2 of the modules that hold keys", "app/.lake/build/ir: not there, nothing checked"]);
  });

  it("refuses a new one in a module that holds keys, until somebody lists it with a reason", () => {
    const { problems } = lintC([tree([MAIL, { path: "Vault/Keys.c", source: KEY }])], list());
    expect(problems).toHaveLength(1);
    expect(problems[0]).toMatch(/^lean\/\.lake\/build\/ir\/Vault\/Keys\.c:1: lp_mailvault_Vault_Kit_make___unbox is new in Vault\.Keys, which holds keys, and returns the plain struct _lean_ur_u64_u64_u64_u64/);
    const listed = list({ unboxed: [...list().unboxed, { module: "Vault.Keys", function: "lp_mailvault_Vault_Kit_make___unbox", returns: "_lean_ur_u64_u64_u64_u64", reason: "Four counts." }] });
    expect(lintC([tree([MAIL, { path: "Vault/Keys.c", source: KEY }])], listed).problems).toEqual([]);
  });

  it("leaves one in a module that holds no keys alone", () => {
    expect(lintC([tree([MAIL, { path: "Vault/Links.c", source: KEY }])], list()).problems).toEqual([]);
  });

  it("refuses one that belongs to a secret declaration, in any module and listed or not", () => {
    const secret = list({ secret_declarations: [{ declaration: "Vault.Kit", reason: "The recovery kit." }] });
    expect(lintC([tree([{ path: "Vault/Links.c", source: KEY }])], secret).problems).toEqual([
      "lean/.lake/build/ir/Vault/Links.c:1: lp_mailvault_Vault_Kit_make___unbox returns Vault.Kit unpacked into the plain struct _lean_ur_u64_u64_u64_u64, which nobody wipes. A secret lives only in an object whose finalizer wipes it.",
    ]);
    const own = list({ secret_declarations: [{ declaration: "Vault.openBeginning", reason: "An example." }] });
    expect(lintC([tree([MAIL])], own).problems.join()).toMatch(/returns Vault\.openBeginning unpacked/);
  });

  it("does not know a secret type that a function outside its namespace hands back, but by the struct when the entry gives it", () => {
    const elsewhere = { path: "Vault/Links.c", source: KEY.replace("Vault_Kit_make", "Vault_newKit") };
    const named = list({ secret_declarations: [{ declaration: "Vault.Kit", reason: "The recovery kit." }] });
    expect(lintC([tree([elsewhere])], named).problems).toEqual([]);
    const shaped = list({ secret_declarations: [{ declaration: "Vault.Kit", returns: "_lean_ur_u64_u64_u64_u64", reason: "The recovery kit." }] });
    expect(lintC([tree([elsewhere])], shaped).problems).toEqual([
      'lean/.lake/build/ir/Vault/Links.c:1: lp_mailvault_Vault_newKit___unbox returns the plain struct _lean_ur_u64_u64_u64_u64, which is what Vault.Kit is unpacked into, and nobody wipes it. Read it: if it cannot be one, list its module among "key_modules" and the function in "unboxed" in scripts/secret-allow.json, with the reason.',
    ]);
    // another struct is not it, and one that somebody has read and listed passes
    expect(lintC([tree([MAIL])], shaped).problems).toEqual([]);
    const read = list({ secret_declarations: [{ declaration: "Vault.Kit", returns: "_lean_ur_us_u8", reason: "An example." }] });
    expect(lintC([tree([MAIL])], read).problems).toEqual([]);
    expect(lintC([tree([{ path: "Vault/Links.c", source: C }])], read).problems.join()).toMatch(/which is what Vault\.Kit is unpacked into/);
  });

  it("takes a listed function as listed only in its own module", () => {
    const { problems } = lintC([tree([{ path: "Vault/Mail.c", source: "" }, { path: "Vault/Keys.c", source: C }])], list());
    expect(problems.join("\n")).toMatch(/Vault\/Keys\.c:5: \S+ is new in Vault\.Keys, which holds keys/);
    expect(problems.join("\n")).toMatch(/Vault\.Mail, \S+: stale, the generated C has no such function any more/);
  });

  it("refuses a listed one whose struct has changed", () => {
    const wider = C.replaceAll("_lean_ur_us_u8", "_lean_ur_us_u64");
    expect(lintC([tree([{ path: "Vault/Mail.c", source: wider }])], list()).problems.join()).toMatch(/now returns _lean_ur_us_u64, and scripts\/secret-allow\.json says _lean_ur_us_u8/);
  });

  it("refuses an entry the generated C no longer has, but not while its module has not been built", () => {
    expect(lintC([tree([{ path: "Vault/Mail.c", source: "" }])], list()).problems).toEqual([
      `scripts/secret-allow.json: Vault.Mail, ${LOOP}: stale, the generated C has no such function any more: delete this entry`,
    ]);
    expect(lintC([tree(null)], list()).problems).toEqual([]);
    expect(lintC([tree([KEYS_C])], list()).problems).toEqual([]);
  });

  it("knows a module in LeanNative's flat copy, and takes an entry as live when either tree has its function", () => {
    const flat = { tree: "ios", path: "app/ios/build/lean-c", build: "scripts/journeys", files: [{ path: "Vault_Mail.c", source: C }] };
    expect(lintC([flat], list()).problems).toEqual([]);
    expect(lintC([tree([{ path: "Vault/Mail.c", source: "" }]), flat], list()).problems).toEqual([]);
    expect(lintC([{ ...flat, files: [{ path: "Vault_Keys.c", source: KEY }] }], list()).problems.join()).toMatch(/is new in Vault\.Keys/);
  });

  it("fails when a tree it was told to require is not there, or lacks a module that holds keys", () => {
    expect(lintC([tree(null)], list(), ["lean"]).problems).toEqual([
      "generated C: lean/.lake/build/ir is not there, so nothing in it was checked. Build it first: (cd lean && lake build)",
    ]);
    expect(lintC([tree([MAIL])], list(), ["lean"]).problems).toEqual([
      "generated C: lean/.lake/build/ir has no Vault.Keys, so it was not checked. Build it first: (cd lean && lake build)",
    ]);
    expect(lintC([tree([MAIL, KEYS_C])], list(), ["lean"]).problems).toEqual([]);
    expect(lintC([tree([MAIL, KEYS_C])], list(), ["leen"]).problems).toEqual(['generated C: there is no tree called "leen"']);
  });

  it("fails when a required tree has no modules named for it, since that would check nothing", () => {
    const flat = { tree: "ios", path: "app/ios/build/lean-c", build: "scripts/journeys", files: [] as { path: string; source: string }[] };
    expect(lintC([flat], list(), ["ios"]).problems).toEqual(['scripts/secret-allow.json: "key_modules" names no module for "ios", so to require it is to check nothing']);
    expect(lintC([flat], list()).problems).toEqual([]);
    const named = list({ key_modules: { lean: ["Vault.Mail", "Vault.Keys"], ios: ["Vault.Mail"] } });
    expect(lintC([flat], named, ["ios"]).problems).toEqual(["generated C: app/ios/build/lean-c has no Vault.Mail, so it was not checked. Build it first: scripts/journeys"]);
    expect(lintC([{ ...flat, files: [{ path: "Vault_Mail.c", source: C }] }], named, ["ios"]).problems).toEqual([]);
  });

  it.each([
    ["no reason", { unboxed: [{ module: "Vault.Mail", function: LOOP, returns: "_lean_ur_us_u8", reason: "" }] }, /say why it is harmless/],
    ["a module that is not among those that hold keys", { unboxed: [{ module: "Vault.Links", function: LOOP, returns: "_lean_ur_us_u8", reason: "A count." }] }, /Vault\.Links is not among "key_modules"/],
    ["a secret declaration with no reason", { secret_declarations: [{ declaration: "Vault.Kit", reason: "" }] }, /a secret declaration needs declaration and reason/],
    ["a secret declaration whose struct is not one", { secret_declarations: [{ declaration: "Vault.Kit", returns: "four numbers", reason: "The kit." }] }, /Vault\.Kit: "returns" must be the struct/],
    ["a function listed twice", { unboxed: [list().unboxed[0], list().unboxed[0]] }, /Vault\.Mail, \S+: listed twice/],
    ["a function with no module", { unboxed: [{ function: LOOP, returns: "_lean_ur_us_u8", reason: "A count." }] }, /an unboxed function needs module, function and returns: \{/],
    ["a function with no name", { unboxed: [{ module: "Vault.Mail", returns: "_lean_ur_us_u8", reason: "A count." }] }, /an unboxed function needs module, function and returns: \{/],
    ["a function with no struct", { unboxed: [{ module: "Vault.Mail", function: LOOP, reason: "A count." }] }, /an unboxed function needs module, function and returns: \{/],
  ])("refuses a list with %s", (_, more, message) => {
    expect(lintC([tree([MAIL, KEYS_C])], list(more)).problems.join("\n")).toMatch(message);
  });
});

describe("what the runner is asked", () => {
  const TREES = ["lean", "cryptokit", "app", "ios"];

  it("takes the trees to require, in either spelling, and nothing asked as nothing required", () => {
    expect(asked([], TREES)).toEqual({ required: [], problems: [] });
    expect(asked(["--require", "lean,cryptokit"], TREES)).toEqual({ required: ["lean", "cryptokit"], problems: [] });
    expect(asked(["--require=app", "--require", "ios,app"], TREES)).toEqual({ required: ["app", "ios"], problems: [] });
  });

  it.each([
    ["--require with no tree", ["--require"], /--require names no tree: one or more of lean,cryptokit,app,ios/],
    ["--require= with no tree", ["--require="], /--require names no tree/],
    ["a misspelt option, which would otherwise require nothing and pass", ["--requre", "lean"], /"--requre" is not understood/],
    ["a tree there is not", ["--require", "lean,leen"], /there is no tree called "leen"/],
    ["a word on its own", ["lean"], /"lean" is not understood/],
  ])("refuses %s", (_, args, message) => {
    expect(asked(args, TREES).problems.join("\n")).toMatch(message);
  });
});
