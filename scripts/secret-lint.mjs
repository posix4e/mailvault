// npm run secrets:lint                 fails when a key's bytes leave their wiped handle at a place nobody listed
// npm run secrets:lint -- --require lean,cryptokit,app
//                                      the same, and fails when one of those build trees is not there to be read
//
// The Lean sources are always read. The generated C is read where it has been built: a tree that is not there was not
// checked, and this says so. The trees are lean, cryptokit, app and ios. The last is LeanNative's copy for Xcode, which
// scripts/journeys makes: the same files as the other three's, gathered flat, for the modules the app is made of.
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { join, relative, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { asked, lintC, lintSource, skipped } from "./secret-lib.mjs";

const ROOT = fileURLToPath(new URL("..", import.meta.url));
/**
 * Where MailVault's Lean is. `skipped` says what is left out below these: the packages Lake fetches (.lake), and the
 * old vault's sources that migrate/build unpacks, are not MailVault's to change.
 */
const PLACES = ["lean", "libs", "app", "app-tests", "migrate"];
const TREES = [
  { tree: "lean", path: "lean/.lake/build/ir", build: "(cd lean && lake build)" },
  { tree: "cryptokit", path: "libs/cryptokit/.lake/build/ir", build: "(cd libs/cryptokit && lake build)" },
  { tree: "app", path: "app/.lake/build/ir", build: "(cd app-tests && lake build apptest)" },
  { tree: "ios", path: "app/ios/build/lean-c", build: "scripts/journeys" },
];

/** Every file below `dir` whose name fits. `skip` is asked of each path, written from the repository's root. */
function* walk(dir, pattern, skip) {
  if (!existsSync(dir)) return;
  for (const item of readdirSync(dir, { withFileTypes: true })) {
    const path = join(dir, item.name);
    if (skip(relative(ROOT, path).split(sep).join("/"))) continue;
    if (item.isDirectory()) yield* walk(path, pattern, skip);
    else if (pattern.test(item.name)) yield path;
  }
}
const read = (dir, pattern, skip) => [...walk(dir, pattern, skip)]
  .map((path) => ({ path: relative(dir, path), source: readFileSync(path, "utf8") }))
  .sort((a, b) => a.path.localeCompare(b.path));

const { required, problems: misunderstood } = asked(process.argv.slice(2), TREES.map((t) => t.tree));
if (misunderstood.length > 0) {
  for (const p of misunderstood) console.error(`secrets: ${p}`);
  process.exit(2);
}
const list = JSON.parse(readFileSync(join(ROOT, "scripts/secret-allow.json"), "utf8"));

const sources = PLACES.flatMap((place) => read(join(ROOT, place), /\.lean$/, skipped).map((f) => ({ ...f, path: `${place}/${f.path}` })));
const source = lintSource(sources, list.source ?? []);
const trees = TREES.map((t) => ({ ...t, files: existsSync(join(ROOT, t.path)) ? read(join(ROOT, t.path), /\.c$/, () => false) : null }));
const c = lintC(trees, list, required);

console.log(`secrets: Lean sources: ${sources.length} files in ${PLACES.join(", ")}; ${source.sites.length} places, ${(list.source ?? []).length} entries`);
for (const line of c.read) console.log(`secrets: generated C: ${line}`);
if (required.length > 0) console.log(`secrets: required: ${required.join(", ")}`);
const problems = [...source.problems, ...c.problems];
for (const p of problems) console.error(`secrets: ${p}`);
if (problems.length > 0) process.exit(1);
console.log("secrets: ok");
