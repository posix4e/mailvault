import { readFileSync } from "node:fs";

/** What TestFlight shows as "What to Test", as the release tool sends it. */
export const releaseNotes = () => readFileSync(new URL("../../docs/testflight-what-to-test.txt", import.meta.url), "utf8").trim();
