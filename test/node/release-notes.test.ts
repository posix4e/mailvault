import { expect, it } from "vitest";
import { releaseNotes } from "./release-notes.mjs";

// App Store Connect takes at most 4000 characters, and the release tool says so only when a build is on its way
it("the What to Test notes fit in App Store Connect", () => {
  expect(releaseNotes().length).toBeGreaterThan(0);
  expect(releaseNotes().length).toBeLessThanOrEqual(4000);
});
