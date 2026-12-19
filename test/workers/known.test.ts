// Everyone the owner writes to is someone they know, and their mail is not called spam (JUNK-10).
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { ingest } from "../../src/store/ingest";
import { setUpVault, type Set } from "../support/client";
import { empty, stores, T0 } from "../support/vault";

let v: Set;
beforeEach(async () => {
  await empty();
  v = await setUpVault();
  await env.DB.prepare("INSERT OR IGNORE INTO owned (name, kind) VALUES ('owner@mine.example', 'address')").run();
});

const ask = (method: string, path: string, body?: unknown) => v.phone.ask(method, path, body);
const known = async () => ((await ask("GET", "/api/rulings")).rulings as { what: string }[]).filter((r) => r.what === "known").length;
const bytes = (...lines: string[]) => new TextEncoder().encode(lines.join("\r\n"));

describe("people the owner knows [JUNK-10]", () => {
  it("what the owner sent from Gmail makes its recipients known, and the owner's own address is not one of them", async () => {
    const raw = bytes("From: Owner <owner@mine.example>", "To: Maya <maya@press.example>, owner@mine.example", "Cc: bo@x.example", "Subject: Proofs", "Message-ID: <s1@x>", "", "Here.");
    await ingest(stores, { raw, address: "owner@mine.example", folder: "sent", at: T0, fetched: true });
    expect(await known()).toBe(2);
  });

  it("a device names people from Sent mail all at once, and nobody blocked becomes known", async () => {
    expect((await ask("POST", "/api/rulings", { sender: "spam@x.example", what: "block" })).ok).toBe(true);
    expect(await ask("POST", "/api/known", { known: ["Ana@Studio.example", "ana@studio.example", "spam@x.example", "not an address", "owner@mine.example"] })).toMatchObject({ ok: true, known: 1 });
    const rs = (await ask("GET", "/api/rulings")).rulings as { what: string }[];
    expect(rs.map((r) => r.what).sort()).toEqual(["block", "known"]);
    expect((await ask("POST", "/api/known", { known: [] })).ok).toBe(false);
  });
});
