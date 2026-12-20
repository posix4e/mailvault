import { afterEach, describe, expect, it } from "vitest";
import { ambiguities, clean, findIn, parseMap, smudge } from "../../scripts/own-lib.mjs";
import { repo, runIn } from "./own-run.mjs";

// made-up values: nothing here is anybody's
const MAP = {
  YOUR_ACCOUNT_ID: "acct-1111",
  "vault.example.com": "vault.owner.test",
  "com.example.app": "test.owner.app",
  "!domain-1": "owner.test",
};
const json = JSON.stringify(MAP);
const config = "id = YOUR_ACCOUNT_ID\nhost = vault.example.com\nservice = com.example.app.v3\n";
const real = "id = acct-1111\nhost = vault.owner.test\nservice = test.owner.app.v3\n";

describe("the map", () => {
  const map = parseMap(json);
  it("puts real values in, and takes them out again, in one pass", () => {
    expect(smudge(config, map)).toBe(real);
    expect(clean(real, map)).toBe(config);
    expect(clean(smudge(config, map), map)).toBe(config);
  });
  it("never writes a value that is only for the guard", () => {
    expect(smudge("owner.test", map)).toBe("owner.test");
    expect(findIn("a\nmail at owner.test\nb", map)).toEqual([["!domain-1", 2]]);
  });
  it.each([
    ["a placeholder inside another", { AB: "x1", ABC: "y2" }, /placeholder AB is inside placeholder ABC/],
    ["a value inside another", { A_ONE: "same", A_TWO: "samesame" }, /value of A_ONE is inside the value of A_TWO/],
    ["a value that holds a placeholder", { A_ONE: "has A_TWO in it", A_TWO: "z" }, /value of A_ONE contains placeholder A_TWO/],
    ["an empty value", { A_ONE: "" }, /A_ONE has no value/],
  ])("refuses %s", (_, m, message) => {
    expect(() => parseMap(JSON.stringify(m))).toThrow(message);
  });
  it("says what is wrong by placeholder, never by value", () => {
    expect(ambiguities([{ placeholder: "P1", real: "secret" }, { placeholder: "P2", real: "secret-2" }]).join()).not.toMatch(/secret/);
    expect(() => parseMap('{"P": "secret"')).toThrow(/^the map is not JSON$/);
  });
});

describe("scripts/own", () => {
  let r: ReturnType<typeof repo> | undefined;
  afterEach(() => r?.done());

  it("does nothing, and says so, without a map; --require makes that a failure", () => {
    r = repo({ "a.conf": config, ".gitattributes": "a.conf filter=own\n" });
    expect(r.own(["smudge"], { input: config }).stdout).toBe(config);
    const applied = r.own(["apply"]);
    expect([applied.status, applied.stderr]).toEqual([0, expect.stringMatching(/no map/)]);
    expect(r.own(["apply", "--require"]).status).toBe(1);
    expect(r.read("a.conf")).toBe(config);
  });

  it("passes a large file through whole without a map, as the filter does for a clone whose map has gone", () => {
    r = repo();
    const big = "x = 1\n".repeat(25_000); // 150,000 bytes, more than one pipe's worth
    for (const cmd of ["clean", "smudge"]) {
      const out = r.own([cmd], { input: big });
      expect([out.status, out.stdout.length]).toEqual([0, big.length]);
    }
    expect(r.own(["clean", "--require"], { input: big }).status).toBe(1);
  });

  it("names every hit, however many, before it fails", () => {
    r = repo({ "many.md": "acct-1111\n".repeat(3_000) });
    const caught = r.own(["guard"], { env: { OWN_CONFIG: json } });
    expect(caught.status).toBe(1);
    expect(caught.stderr.split("\n").filter((l: string) => l.includes("holds the real value")).length).toBe(3_000);
    expect(caught.stderr).toMatch(/own: 3000 real value\(s\)/);
  });

  it("smudges and cleans stdin, from OWN_CONFIG as JSON or as a path, or from .own.json", () => {
    r = repo();
    expect(r.own(["smudge"], { input: config, env: { OWN_CONFIG: json } }).stdout).toBe(real);
    expect(r.own(["clean"], { input: real, env: { OWN_CONFIG: json } }).stdout).toBe(config);
    r.write("elsewhere.json", json);
    expect(r.own(["smudge"], { input: config, env: { OWN_CONFIG: "elsewhere.json" } }).stdout).toBe(real);
    r.write(".own.json", json);
    expect(r.own(["smudge"], { input: config }).stdout).toBe(real);
  });

  it("applies to exactly the files .gitattributes gives filter=own, spaces in names too, and prints no value", () => {
    r = repo({ "a.conf": config, "b c.command": config, "left.conf": config, ".gitattributes": "a.conf filter=own\nb[[:space:]]c.command filter=own\n" });
    const out = r.own(["apply"], { env: { OWN_CONFIG: json } });
    expect(out.status).toBe(0);
    expect([r.read("a.conf"), r.read("b c.command"), r.read("left.conf")]).toEqual([real, real, config]);
    expect(out.stdout + out.stderr).not.toMatch(/acct-1111|owner\.test|owner\.app/);
  });

  it("guards what is tracked and staged, naming file and line and not the value", () => {
    r = repo({ "a.conf": config, "docs.md": "one\ntwo\n" });
    expect(r.own(["guard"], { env: { OWN_CONFIG: json } }).status).toBe(0);
    r.write("docs.md", "one\nwrite to me at someone@OWNER.test\n");
    expect(r.own(["guard"], { env: { OWN_CONFIG: json } }).status).toBe(0); // not staged yet
    r.git("add", "docs.md");
    const caught = r.own(["guard"], { env: { OWN_CONFIG: json } });
    expect(caught.status).toBe(1);
    expect(caught.stderr).toMatch(/docs\.md:2: holds the real value of !domain-1/);
    expect(caught.stdout + caught.stderr).not.toMatch(/owner\.test/i);
    r.write("msg", "Deploy to vault.owner.test\n");
    expect(r.own(["guard", "--message", "msg"], { env: { OWN_CONFIG: json } }).stderr).toMatch(/commit message:1: holds the real value of vault\.example\.com/);
  });

  it("masks for GitHub Actions only", () => {
    r = repo();
    expect(r.own(["mask"], { env: { OWN_CONFIG: json } }).status).toBe(1);
    const out = r.own(["mask"], { env: { OWN_CONFIG: json, GITHUB_ACTIONS: "true" } }).stdout.trim().split("\n");
    expect(out).toEqual(["::add-mask::acct-1111", "::add-mask::vault.owner.test", "::add-mask::test.owner.app", "::add-mask::owner.test"]);
  });

  it("sets up a clone: real values in the files, placeholders in commits, hooks that stop a leak", () => {
    r = repo({ "a.conf": config, ".gitattributes": "a.conf filter=own\n" });
    r.write(".own.json", json);
    r.write(".gitignore", ".own.json\n");
    r.git("add", ".gitignore");
    r.git("commit", "-q", "-m", "ignore");
    const out = r.own(["setup"]);
    expect(out.status).toBe(0);
    expect(r.git("config", "filter.own.clean").stdout.trim()).toMatch(/scripts\/own"; if .* exec "\$f" clean; else exec cat; fi/);
    expect(r.git("config", "filter.own.required").stdout.trim()).toBe("true");
    expect(r.read("a.conf")).toBe(real);
    expect(r.git("status", "--porcelain").stdout).toBe("");
    r.write("a.conf", real + "more = 1\n");
    r.git("add", "a.conf");
    expect(r.git("commit", "-q", "-m", "more").status).toBe(0);
    expect(r.git("show", "HEAD:a.conf").stdout).toBe(config + "more = 1\n");
    r.write("leak.md", "acct-1111\n");
    r.git("add", "leak.md");
    const blocked = r.git("commit", "-q", "-m", "leak");
    expect(blocked.status).not.toBe(0);
    expect(blocked.stderr).toMatch(/leak\.md:1: holds the real value of YOUR_ACCOUNT_ID/);
    r.git("rm", "-q", "--cached", "leak.md");
    expect(r.git("commit", "-q", "--allow-empty", "-m", "Moved to vault.owner.test").status).not.toBe(0);
    // a new worktree checks out before scripts/own is there: the filter passes files through, with their placeholders
    const wt = r.git("worktree", "add", "-q", "wt");
    expect(wt.status, wt.stderr).toBe(0);
    expect(r.read("wt/a.conf")).toBe(config + "more = 1\n");
    expect(r.git("-C", "wt", "status", "--porcelain").stdout).toBe("");
  });

  it("will not set up a linked worktree, whose config and hooks every worktree shares", () => {
    r = repo({ "a.conf": config });
    r.git("worktree", "add", "-q", "linked");
    const out = runIn(`${r.dir}/linked`, ["setup"], { OWN_CONFIG: json });
    expect(out.status).toBe(1);
    expect(out.stderr).toMatch(/linked worktree/);
    expect(r.git("config", "filter.own.clean").stdout).toBe("");
  });
});
