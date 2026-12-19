import { describe, expect, it } from "vitest";
import { arrivalJunk, siteOf, type Via } from "../../src/sort/auth";
import casesText from "../fixtures/auth-cases.json?raw";

interface Case { name: string; via: Via; from: string; own: string[]; headers: [string, string][]; junk: "auth" | null }
// the same cases lean/JunkTest.lean reads: the server and the devices read findings alike
const cases = JSON.parse(casesText) as Case[];

describe("mail that fails its sender's own checks [JUNK-11]", () => {
  it.each(cases.map((c) => [c.name, c] as const))("%s", (_, c) => {
    expect(arrivalJunk(c.via, c.headers, c.from, c.own)).toBe(c.junk);
  });
  it("reads a registered name as Links.lean does", () => {
    expect([siteOf("a.b.example.com"), siteOf("x.shop.co.uk"), siteOf("co.uk"), siteOf("10.0.0.1")]).toEqual(["example.com", "shop.co.uk", "co.uk", "10.0.0.1"]);
  });
});
