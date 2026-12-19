import { describe, expect, it } from "vitest";
import { citations, coverage, lint, parseSpec, sentences } from "../../scripts/spec-lib.mjs";

const spec = (...entries: string[]) => ["# Spec", "", "Phases finished: none", "", ...entries, ""].join("\n");
const test = (source: string) => [{ path: "test/a.test.ts", source }];

describe("reading the spec", () => {
  it("reads an entry, its phase, and the lines it runs over", () => {
    const { entries, problems } = parseSpec(spec("- **ACT-02** `p4` Shows the count", "  before it changes anything.", "- **ACT-03** `withdrawn` Merged."));
    expect(problems).toEqual([]);
    expect(entries).toMatchObject([
      { id: "ACT-02", area: "ACT", phase: 4, text: "Shows the count before it changes anything.", line: 5 },
      { id: "ACT-03", phase: null },
    ]);
  });

  it.each([
    ["a number used twice", ["- **ACT-01** `p2` One.", "- **ACT-01** `p2` Two."], /ACT-01 is already used on line 5/],
    ["an area nobody declared", ["- **FOO-01** `p2` One."], /FOO-01 is in no known area/],
    ["an entry with no phase", ["- **ACT-01** One."], /an entry must read/],
    ["four sentences", ["- **ACT-01** `p2` One. Two. Three. Four."], /has 4 sentences/],
    ["a pointer to nothing", ["- **ACT-01** `p2` As in LST-09."], /points at LST-09, which does not exist/],
    ["a pointer to an entry that is withdrawn", ["- **ACT-01** `p2` As in ACT-02.", "- **ACT-02** `withdrawn` Gone."], /points at ACT-02, which is withdrawn/],
  ])("refuses %s", (_, entries, message) => {
    expect(parseSpec(spec(...entries)).problems.join("\n")).toMatch(message);
  });

  it("refuses a spec that has grown too long, or does not say which phases are finished", () => {
    expect(parseSpec(spec(...Array(721).fill("x"))).problems.join()).toMatch(/720 is the most/);
    expect(parseSpec("# Spec\n").problems.join()).toMatch(/exactly one line/);
    expect(parseSpec("Phases finished: soon\n").problems.join()).toMatch(/not a phase/);
  });

  it("counts sentences as a reader does", () => {
    expect(sentences("At 08:00. It asks \"Mark 15 done?\" first.")).toBe(2);
    expect(sentences("At most 3.5 MB, e.g. a photo, from `a.b. c`.")).toBe(1);
  });
});

describe("finding proofs", () => {
  it("takes an id from the title of a test, a describe, or a journey's step", () => {
    const source = 'describe("bulk [ACT-01]", () => { it("counts [ACT-02, ACT-03]", f); });\n  step "Undo brings it back [ACT-04]" do';
    expect(citations(source).map((c) => c.id)).toEqual(["ACT-01", "ACT-02", "ACT-03", "ACT-04"]);
  });

  it("takes one from a check in Lean and in Python", () => {
    const source = '  check "Done is on the screen [ACT-01]" (ids == [])\n    check("Quit ends it [ACT-02]", code == 0)\n-- check it [ACT-03]';
    expect(citations(source).map((c) => c.id)).toEqual(["ACT-01", "ACT-02"]);
  });

  it("does not take one that stands before the title: that test shows only a part of it", () => {
    expect(citations('it("ACT-01, ACT-02: the server counts", f);')).toEqual([]);
  });

  it("does not take one from a comment, a string in a body, or a test that does not run", () => {
    const source = '// [ACT-01]\nconst s = "[ACT-02]";\nit.skip("x [ACT-03]", f);\nit.todo("y [ACT-04]");';
    expect(citations(source)).toEqual([]);
  });

  it("refuses a test that cites an entry the spec does not have, or has withdrawn", () => {
    const { problems } = lint(spec("- **ACT-01** `withdrawn` Gone."), test('it("a [ACT-01]", f);\nit("b [ACT-07]", f);'));
    expect(problems).toEqual([
      "test/a.test.ts:1: cites ACT-01, which is withdrawn",
      "test/a.test.ts:2: cites ACT-07, which is not in the spec",
    ]);
  });

  it("refuses an unproven entry only once its phase is finished", () => {
    const open = spec("- **ACT-01** `p2` One.", "- **ACT-02** `p3` Two.");
    expect(lint(open, []).problems).toEqual([]);
    const closed = open.replace("finished: none", "finished: 1, 2");
    expect(lint(closed, []).problems).toEqual(["ACT-01: phase 2 is finished, and no test or journey cites it"]);
    expect(lint(closed, test('it("a [ACT-01]", f);')).problems).toEqual([]);
  });

  it("says what is proven and what is not", () => {
    const text = coverage(lint(spec("- **ACT-01** `p2` One.", "- **ACT-02** `p2` Two."), test('it("a [ACT-01]", f);')));
    expect(text).toContain("1 of 2 entries are cited.");
    expect(text).toContain("| ACT-01 | 2 | `test/a.test.ts` |");
    expect(text).toContain("| ACT-02 | 2 | none |");
  });
});
