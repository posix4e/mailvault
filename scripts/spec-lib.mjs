// Reads docs/SPEC.md, finds the tests and journeys which cite its entries, and says what is wrong.
// Pure functions over text, so test/node/spec-lint.test.ts can hold each rule to an example.
//
// An entry is one list item:    - **ACT-02** `p4` Text of one to three sentences.
// One that no longer holds:     - **ACT-09** `withdrawn` Why.
// A test proves an entry by naming it in its title:   it("counts first [ACT-02]", …)   step "… [ACT-02]"
// One that shows only a part of it begins with it, and does not count:   it("ACT-02: the server's half", …)

export const AREAS = [
  "SEAL", "KEY", "LST", "SRCH", "ACT", "LIFE", "SEND", "CAL", "BOX", "JUNK",
  "UNS", "GML", "RTE", "SET", "HLT", "NTF", "OFF", "WORK", "CLI", "MIG",
  "BULK", "RULE", "QCK", "SPL",
];
export const MAX_LINES = 720;
export const MAX_SENTENCES = 3;

const ID = /[A-Z]{2,5}-\d{2,}/;
const ENTRY = new RegExp(`^- \\*\\*(${ID.source})\\*\\* \`(p\\d|withdrawn)\` (.*)$`);
const LOOKS_LIKE_ENTRY = /^\s*[-*] \*\*[A-Za-z]+-\d+/;
const CITATION = new RegExp(`\\[(${ID.source}(?:, ?${ID.source})*)\\]`, "g");
/** What opens a test or a journey step that runs. `it.skip`, `it.todo` and `it.fails` prove nothing. */
const TITLE = /(?:\bcheck(?:\(|(?=\s+"))|\b(?:it|test|describe)(?:\.(?:each|concurrent|only)\b[^"'`]*)?\(|\b(?:step|journey)\s+)\s*(["'`])((?:\\.|(?!\1).)*)\1/g;

/** @typedef {{ id: string, area: string, phase: number | null, text: string, line: number }} Entry */

/** Sentences in an entry. Full stops inside quotes, code, numbers and "e.g." do not end one. */
export function sentences(text) {
  const plain = text
    .replace(/`[^`]*`/g, "x")
    // A quotation ends the sentence only when the next word starts one: "Mark 15 done?" first.
    .replace(/"[^"]*"(?=(\s+[A-Z]|\s*$)?)/g, (quoted, next) => (/[.?!]"$/.test(quoted) && next !== undefined ? "x." : "x"))
    .replace(/\b(?:e\.g|i\.e|vs)\./g, "x")
    .trim();
  return plain.split(/[.?!](?:\s+|$)/).filter((part) => part.trim() !== "").length;
}

/** @returns {{ entries: Entry[], finished: Set<number>, problems: string[] }} */
export function parseSpec(markdown) {
  const problems = [];
  /** @type {Entry[]} */
  const entries = [];
  const seen = new Map();
  const lines = markdown.replace(/\n$/, "").split("\n");
  if (lines.length > MAX_LINES) problems.push(`the spec is ${lines.length} lines; ${MAX_LINES} is the most`);

  const marks = lines.filter((l) => /^Phases finished:/.test(l));
  const finished = new Set();
  if (marks.length !== 1) problems.push(`"Phases finished:" must appear on exactly one line, not ${marks.length}`);
  else {
    const value = marks[0].slice("Phases finished:".length).trim().replace(/\.$/, "");
    if (value !== "none") {
      for (const part of value.split(/,\s*/)) {
        if (/^\d$/.test(part)) finished.add(Number(part));
        else problems.push(`"Phases finished:" lists "${part}", which is not a phase`);
      }
    }
  }

  for (let i = 0; i < lines.length; i++) {
    const at = `line ${i + 1}`;
    const m = ENTRY.exec(lines[i]);
    if (!m) {
      if (LOOKS_LIKE_ENTRY.test(lines[i])) problems.push(`${at}: an entry must read - **AREA-01** \`p2\` Text.`);
      continue;
    }
    let text = m[3];
    while (i + 1 < lines.length && /^ {2,}\S/.test(lines[i + 1])) text += ` ${lines[++i].trim()}`;
    const [, id, tag] = m;
    const area = id.split("-")[0];
    if (!AREAS.includes(area)) problems.push(`${at}: ${id} is in no known area`);
    if (seen.has(id)) problems.push(`${at}: ${id} is already used on line ${seen.get(id)}`);
    else seen.set(id, Number(at.slice(5)));
    const phase = tag === "withdrawn" ? null : Number(tag.slice(1));
    if (phase !== null && sentences(text) > MAX_SENTENCES) {
      problems.push(`${at}: ${id} has ${sentences(text)} sentences; ${MAX_SENTENCES} is the most`);
    }
    entries.push({ id, area, phase, text, line: Number(at.slice(5)) });
  }

  // An entry may point at another, which must exist and still hold.
  const byId = new Map(entries.map((e) => [e.id, e]));
  const pointer = new RegExp(`\\b(?:${AREAS.join("|")})-\\d{2,}\\b`, "g");
  lines.forEach((line, i) => {
    const own = ENTRY.exec(line)?.[1];
    for (const [id] of line.matchAll(pointer)) {
      if (id === own) continue;
      const target = byId.get(id);
      if (!target) problems.push(`line ${i + 1}: points at ${id}, which does not exist`);
      else if (target.phase === null && own !== undefined) problems.push(`line ${i + 1}: points at ${id}, which is withdrawn`);
    }
  });
  return { entries, finished, problems };
}

/** Every entry named in the title of a test that runs. @returns {{ id: string, title: string, line: number }[]} */
export function citations(source) {
  const found = [];
  for (const m of source.matchAll(TITLE)) {
    const line = source.slice(0, m.index).split("\n").length;
    for (const [, ids] of m[2].matchAll(CITATION)) {
      for (const id of ids.split(/, ?/)) found.push({ id, title: m[2], line });
    }
  }
  return found;
}

/**
 * @param {string} markdown
 * @param {{ path: string, source: string }[]} files tests and journeys
 */
export function lint(markdown, files) {
  const { entries, finished, problems } = parseSpec(markdown);
  const byId = new Map(entries.map((e) => [e.id, e]));
  /** @type {Map<string, Set<string>>} */
  const proofs = new Map(entries.map((e) => [e.id, new Set()]));
  for (const { path, source } of files) {
    for (const { id, line } of citations(source)) {
      const entry = byId.get(id);
      if (!entry) problems.push(`${path}:${line}: cites ${id}, which is not in the spec`);
      else if (entry.phase === null) problems.push(`${path}:${line}: cites ${id}, which is withdrawn`);
      else proofs.get(id).add(path);
    }
  }
  for (const e of entries) {
    if (e.phase !== null && finished.has(e.phase) && proofs.get(e.id).size === 0) {
      problems.push(`${e.id}: phase ${e.phase} is finished, and no test or journey cites it`);
    }
  }
  return { entries, finished, proofs, problems };
}

/** docs/COVERAGE.md: which entries something proves, and which nothing does. */
export function coverage({ entries, finished, proofs }) {
  const live = entries.filter((e) => e.phase !== null);
  const phases = [...new Set(live.map((e) => e.phase))].sort((a, b) => a - b);
  const proven = (list) => list.filter((e) => proofs.get(e.id).size > 0).length;
  const out = [
    "# What proves the spec",
    "",
    "Written by `npm run spec` from [SPEC.md](SPEC.md) and the titles of the tests and journeys. Do not edit.",
    "A file here names the entry in a title. Whether it passes is for CI to say.",
    "",
    `${proven(live)} of ${live.length} entries are cited.`,
    "",
    "| Phase | Entries | Cited | Finished |",
    "|---|---|---|---|",
    ...phases.map((p) => {
      const list = live.filter((e) => e.phase === p);
      return `| ${p} | ${list.length} | ${proven(list)} | ${finished.has(p) ? "yes" : "no"} |`;
    }),
  ];
  for (const area of AREAS) {
    const list = live.filter((e) => e.area === area);
    if (list.length === 0) continue;
    out.push("", `## ${area}`, "", "| Entry | Phase | Proof |", "|---|---|---|");
    for (const e of list) {
      const files = [...proofs.get(e.id)].sort().map((f) => `\`${f}\``).join(", ");
      out.push(`| ${e.id} | ${e.phase} | ${files || "none"} |`);
    }
  }
  return `${out.join("\n")}\n`;
}
