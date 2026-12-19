// Mail made to be trouble. Each is kept, quickly, and the one after it arrives as if nothing had happened.
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { ingest } from "../../src/store/ingest";
import { newest } from "../../src/sync/log";
import { arrive, freshVault, stores, T0 } from "../support/vault";

const bytes = (s: string) => new TextEncoder().encode(s);
const head = "From: a@b.example\r\nTo: owner@mine.example\r\nSubject: x\r\nMIME-Version: 1.0\r\n";
const MB = 1024 * 1024;
const nested = (n: number) => Array.from({ length: n }, (_, i) => `Content-Type: multipart/mixed; boundary="b${i}"\r\n\r\n--b${i}\r\n`).join("");
const html = (s: string) => `${head}Content-Type: text/html\r\n\r\n${s}`;

const HOSTILE: Record<string, () => Uint8Array> = {
  "nothing at all": () => new Uint8Array(0),
  "one byte": () => new Uint8Array([0]),
  "every byte there is": () => new Uint8Array(MB).map((_, i) => (i * 7919) >> 5),
  "no headers, only lines": () => bytes("\r\n".repeat(500_000)),
  "one header of 2 MB": () => bytes(`${head}X: ${"a ".repeat(MB)}\r\n\r\nx`),
  "100,000 headers": () => bytes(`${head}${"Received: from a by b for <c@d.example>;\r\n".repeat(100_000)}\r\nx`),
  "50,000 people": () => bytes(`From: a@b.example\r\nTo: ${"Some One <some.one@x.example>, ".repeat(50_000)}z@x.example\r\nSubject: x\r\n\r\nx`),
  "parts inside parts, 5,000 deep": () => bytes(head + nested(5000) + "\r\nx"),
  "a part that never ends": () => bytes(`${head}Content-Type: multipart/mixed; boundary=x\r\n\r\n${"--x\r\n\r\ny\r\n".repeat(50_000)}`),
  "encoded words without an end": () => bytes(`${head.replace("Subject: x", `Subject: ${"=?utf-8?B?".repeat(20_000)}`)}\r\nx`),
  "a character set nobody has": () => bytes(`${head}Content-Type: text/plain; charset="${"x".repeat(5000)}"\r\n\r\nÿþ`),
  "base64 that is none": () => bytes(`${head}Content-Type: application/pdf\r\nContent-Transfer-Encoding: base64\r\n\r\n${"=*&".repeat(300_000)}`),
  "tags that never close": () => bytes(html("<".repeat(2 * MB))),
  "tags with a beginning": () => bytes(html("<br ".repeat(500_000))),
  "closing tags without an end": () => bytes(html("</p".repeat(700_000))),
  "titles inside titles": () => bytes(html("<title>".repeat(200_000) + "</title")),
  "line ends and blanks by turns": () => bytes(html(" \n \t".repeat(400_000))),
  "accents on one letter": () => bytes(`${head}Content-Type: text/plain; charset=utf-8\r\n\r\na${"\u0301".repeat(500_000)}`),
  "a subject of brackets": () => bytes(`${head.replace("Subject: x", `Subject: ${"<[(".repeat(100_000)}`)}\r\nx`),
  "a list of unsubscribes": () => bytes(`${head}List-Unsubscribe: ${"<mailto:a@b.example>, ".repeat(50_000)}\r\n\r\nx`),
  "words that end in a colon": () => bytes(`${head}\r\n${"On Monday wrote:\r\n\r\n\r\n".repeat(100_000)}`),
  "comments that never close": () => bytes(html("<!--".repeat(400_000))),
  "styles that never close": () => bytes(html("<style".repeat(200_000))),
  "entities without end": () => bytes(html("&#x".repeat(500_000))),
  "one line of 5 MB": () => bytes(`${head}\r\n${"a".repeat(5 * MB)}`),
  "blanks": () => bytes(`${head}\r\n${" \t".repeat(1_000_000)}`),
  "quotes and colons": () => bytes(`${head}\r\n${":\r\n\r\n".repeat(200_000)}> x`),
  "a calendar of 100,000 events": () => bytes(`${head}Content-Type: text/calendar\r\n\r\n${"BEGIN:VEVENT\r\nUID;X=\"\r\n :a\r\n".repeat(100_000)}`),
};

describe("mail made to be trouble", () => {
  beforeEach(async () => void (await freshVault()));
  for (const [what, make] of Object.entries(HOSTILE)) {
    it(`${what}: is kept, and the next message arrives [LST-14]`, async () => {
      const raw = make();
      const t = Date.now();
      const got = await ingest(stores, { raw, address: "owner@mine.example", folder: "in", at: T0 });
      const took = Date.now() - t;
      expect(got.kept).toBe("new");
      expect((await arrive({ id: "after@x" })).kept).toBe("new");
      expect((await newest(env.DB)).items).toHaveLength(2);
      const row = await env.DB.prepare("SELECT length(m.envelope) AS e, length(c.sealed) AS c FROM messages m JOIN cards c ON c.msg = m.id WHERE m.id = ?").bind(got.id).first<{ e: number; c: number }>();
      // what a list and a search load for it is bounded, whatever was sent
      expect([row!.e < 400_000, row!.c < 400_000]).toEqual([true, true]);
      expect(took).toBeLessThan(5000);
    }, 30_000);
  }
});
