// For own.test.ts: runs scripts/own, as a copy inside a throwaway git repository, with made-up values only.
import { execFileSync, spawnSync } from "node:child_process";
import { copyFileSync, mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync, chmodSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const HERE = new URL("../../scripts/", import.meta.url).pathname;

/** A git repository with scripts/own in it, and the files given. */
export function repo(files = {}) {
  const dir = mkdtempSync(join(tmpdir(), "own-test-"));
  const g = (...a) => execFileSync("git", a, { cwd: dir, encoding: "utf8" });
  g("init", "-q", "-b", "main");
  g("config", "user.email", "test@example.com");
  g("config", "user.name", "Test");
  g("config", "commit.gpgsign", "false");
  mkdirSync(join(dir, "scripts"));
  for (const f of ["own", "own-lib.mjs"]) copyFileSync(join(HERE, f), join(dir, "scripts", f));
  chmodSync(join(dir, "scripts/own"), 0o755);
  writeFileSync(join(dir, "package.json"), '{"type":"module"}\n');
  for (const [path, text] of Object.entries(files)) {
    mkdirSync(join(dir, path, ".."), { recursive: true });
    writeFileSync(join(dir, path), text);
  }
  g("add", "-A");
  g("commit", "-q", "-m", "start");
  return {
    dir,
    git: (...a) => spawnSync("git", a, { cwd: dir, encoding: "utf8" }),
    own: (args, { input = "", env = {} } = {}) =>
      spawnSync(join(dir, "scripts/own"), args, { cwd: dir, input, encoding: "utf8", env: { ...process.env, OWN_CONFIG: "", GITHUB_ACTIONS: "", ...env } }),
    read: (p) => readFileSync(join(dir, p), "utf8"),
    write: (p, t) => writeFileSync(join(dir, p), t),
    exists: (p) => existsSync(join(dir, p)),
    done: () => rmSync(dir, { recursive: true, force: true }),
  };
}

/** scripts/own as it is in another directory (a linked worktree's own copy, say). */
export const runIn = (dir, args, env = {}) =>
  spawnSync(join(dir, "scripts/own"), args, { cwd: dir, encoding: "utf8", env: { ...process.env, OWN_CONFIG: "", GITHUB_ACTIONS: "", ...env } });
