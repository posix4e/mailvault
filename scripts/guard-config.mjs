// Fails when wrangler.jsonc would do something the vault must never do by accident.
// Run by CI before anything is deployed.
import { readFileSync } from "node:fs";
import { parse } from "jsonc-parser";

const config = parse(readFileSync(new URL("../wrangler.jsonc", import.meta.url), "utf8"));
const problems = [];

// Email Routing rules deliver to the Worker of this name.
if (config.name !== "mailvault-v3") problems.push(`the vault's Worker is named "${config.name}", not "mailvault-v3"`);

// The vault before this one is in use until it is retired. Its cleanup deletes objects it has no row for: a bucket shared
// with it would lose mail. Nothing in this file may have its name, its stores or its addresses.
const LEGACY = new Set(["mailvault-db", "mailvault-raw"]);
const OWN = ["vault.example.com"];
const seen = new Map();
for (const [name, scope] of [["the vault", config], ...Object.entries(config.env ?? {})]) {
  if (scope.name === "mailvault") problems.push(`${name} has the name of the vault before this one`);
  const stores = [...(scope.d1_databases ?? []).map((d) => ["d1", d.database_name]), ...(scope.r2_buckets ?? []).map((b) => ["r2", b.bucket_name])];
  for (const [kind, store] of stores) {
    if (LEGACY.has(store)) problems.push(`${name} binds the old store ${store}`);
    const key = `${kind}:${store}`;
    if (seen.has(key)) problems.push(`${key} is bound by both ${seen.get(key)} and ${name}`);
    seen.set(key, name);
  }
  const routes = (scope.routes ?? []).map((r) => r.pattern);
  if (scope === config) {
    if (routes.some((r) => !OWN.includes(r))) problems.push("the vault takes an address that is not its own");
    if ((scope.vars?.ACCESS_AUD ?? "") === "" || scope.workers_dev || scope.preview_urls) problems.push("the vault has an address that Access does not cover");
    for (const name of ["ACCESS_ALLOWED_EMAILS", "ACCESS_SERVICE_CLIENT_IDS"])
      if (name in (scope.vars ?? {})) problems.push(`${name} is a secret of the vault: written here it would take the secret's place`);
  } else if (!Array.isArray(scope.routes) || routes.length > 0) problems.push(`${name} takes routes`);
  if ((scope.vars?.ACCESS_ALLOWED_EMAILS ?? "").includes("*")) problems.push(`${name} lists a wildcard in ACCESS_ALLOWED_EMAILS`);
}

if (problems.length > 0) {
  for (const p of problems) console.error(`wrangler.jsonc: ${p}`);
  process.exit(1);
}
console.log("wrangler.jsonc: ok");
