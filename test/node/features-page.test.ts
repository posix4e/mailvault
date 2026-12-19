import { describe, expect, it } from "vitest";
import { clock, page, passed, words } from "../../scripts/features-lib.mjs";

const step = (title: string, ok = true) => ({ title, startMs: 65_000, passed: ok, checkpoints: [{ name: "01-a", claim: "It says 'Yes'" }] });
const day = { name: "day", title: "A day", story: "Alex reads.", seconds: 60, passed: true, steps: [step("One"), step("Two")] };

describe("the page of features", () => {
  it("says a step in its own words: no numbers of the spec, and the screen's words apart", () => {
    expect(words("'Done' from a message's menu leaves '14 messages' [ACT-02, LST-01]")).toBe('<b class="ui">Done</b> from a message\'s menu leaves <b class="ui">14 messages</b>');
    expect(words("<script> & 'a <b>'")).toBe('&lt;script&gt; &amp; <b class="ui">a &lt;b&gt;</b>');
    expect(clock(65_999)).toBe("1:05");
  });
  it("is made of every step, in order, and not at all of a run that failed", () => {
    const html = page(passed([day]), "Today.", () => "<i>picture</i>");
    expect(html.indexOf("One")).toBeLessThan(html.indexOf("Two"));
    expect(html).toContain("2 steps, all passed");
    expect(html.split("<i>picture</i>").length).toBe(3);
    expect(() => passed([{ ...day, steps: [step("One", false)] }])).toThrow("did not pass: day");
    expect(() => passed([])).toThrow("no journey");
  });
});
