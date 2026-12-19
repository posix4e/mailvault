// The page that explains MailVault: what the journeys did, in their own words, with the pictures they took. Nothing on it is
// written by hand but its frame, so it shows what this build does and nothing else.
//
//   scripts/features-page.mjs OUT [JOURNEYS...]     after scripts/journeys and scripts/journeys --pad
//
// JOURNEYS are the folders those leave; without any, the two of this checkout. OUT gets index.html and img/. The mail in the
// pictures is made up (app/Journeys). A journey that did not pass ends it: there is no page of a build that fails.
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { escape, page, passed, plain } from "./features-lib.mjs";

const ROOT = join(fileURLToPath(import.meta.url), "../..");
const WIDTH = { phone: 560, pad: 1100 };

const figure = (out) => (journey, step, shot, first) => {
  const from = join(journey.dir, "screenshots", `${shot.name}.png`);
  if (!existsSync(from)) return "";
  const name = `${journey.name}-${shot.name}.jpg`;
  const size = execFileSync("sips", ["-g", "pixelWidth", "-g", "pixelHeight", from], { encoding: "utf8" });
  const [w, h] = [/pixelWidth: (\d+)/, /pixelHeight: (\d+)/].map((r) => Number(r.exec(size)[1]));
  const kind = w / h > 0.6 ? "pad" : "phone";
  execFileSync("sips", ["-s", "format", "jpeg", "-s", "formatOptions", "72", "--resampleWidth", String(WIDTH[kind]), from, "--out", join(out, "img", name)], { stdio: "ignore" });
  const alt = escape(plain(shot.claim ?? step.title));
  return `<button class="shot ${kind}" type="button" aria-label="Enlarge: ${alt}"><img src="img/${name}" width="${WIDTH[kind]}" height="${Math.round((WIDTH[kind] * h) / w)}" alt="${alt}"${first ? "" : ' loading="lazy"'}></button>`;
};

function main([out, ...dirs]) {
  if (!out) throw new Error("say where the page goes");
  const from = dirs.length > 0 ? dirs : ["journeys", "journeys-pad"].map((d) => join(ROOT, "app/ios/build", d));
  const journeys = passed(from.flatMap((dir) => JSON.parse(readFileSync(join(dir, "journeys.json"), "utf8")).map((j) => ({ ...j, dir }))));
  rmSync(join(out, "img"), { recursive: true, force: true });
  mkdirSync(join(out, "img"), { recursive: true });
  const git = (...a) => execFileSync("git", ["-C", ROOT, ...a], { encoding: "utf8" }).trim();
  const day = new Date().toLocaleDateString("en-GB", { day: "numeric", month: "long", year: "numeric" });
  writeFileSync(join(out, "index.html"), page(journeys, `Made on ${day} from build ${git("rev-parse", "--short", "HEAD")}.`, figure(out)));
  console.log(`features page: ${journeys.length} journeys in ${join(out, "index.html")}`);
}

main(process.argv.slice(2));
