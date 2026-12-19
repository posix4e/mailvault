// npm run spec:lint   fails when docs/SPEC.md, the tests that cite it and docs/COVERAGE.md disagree
// npm run spec        the same, and writes docs/COVERAGE.md
import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join, relative } from "node:path";
import { fileURLToPath } from "node:url";
import { coverage, lint } from "./spec-lib.mjs";

const ROOT = fileURLToPath(new URL("..", import.meta.url));
const SPEC = join(ROOT, "docs/SPEC.md");
const COVERAGE = join(ROOT, "docs/COVERAGE.md");
const SKIP = new Set(["node_modules", ".lake", "build", ".git", ".wrangler"]);
/** Where proofs live, and which files hold them. The linter's own examples cite entries that do not exist. */
const PLACES = [["test", /\.test\.ts$/], ["lean", /\.lean$/], ["libs", /\.lean$/], ["app", /\.lean$/], ["app-tests", /\.lean$/], ["migrate", /\.test\.ts$/], ["scripts", /^(?:mvault|mac)-check$/]];
const OWN = "test/node/spec-lint.test.ts";

function* walk(dir, pattern) {
  if (!existsSync(dir)) return;
  for (const item of readdirSync(dir, { withFileTypes: true })) {
    if (SKIP.has(item.name)) continue;
    const path = join(dir, item.name);
    if (item.isDirectory()) yield* walk(path, pattern);
    else if (pattern.test(item.name)) yield path;
  }
}

const files = PLACES.flatMap(([dir, pattern]) => [...walk(join(ROOT, dir), pattern)])
  .map((path) => ({ path: relative(ROOT, path), source: readFileSync(path, "utf8") }))
  .filter((f) => f.path !== OWN)
  .sort((a, b) => a.path.localeCompare(b.path));
const result = lint(readFileSync(SPEC, "utf8"), files);
const text = coverage(result);
const problems = [...result.problems];
if (process.argv.includes("--write")) writeFileSync(COVERAGE, text);
else if (!existsSync(COVERAGE) || readFileSync(COVERAGE, "utf8") !== text) {
  problems.push("docs/COVERAGE.md is out of date: run npm run spec");
}
for (const p of problems) console.error(`spec: ${p}`);
if (problems.length > 0) process.exit(1);
const live = result.entries.filter((e) => e.phase !== null);
console.log(`spec: ok, ${live.length} entries, ${live.filter((e) => result.proofs.get(e.id).size > 0).length} cited`);
