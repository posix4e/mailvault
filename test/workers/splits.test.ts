// Splits: searches pinned beside the Inbox (SPL-01, SPL-03).
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { SPLIT_BYTES, SPLITS } from "../../src/sort/splits";
import { sealItem, type Kind } from "../../src/seal/item";
import { currentEpoch, toBase64 } from "../../src/store/ingest";
import { setUpVault, type Set } from "../support/client";
import { empty } from "../support/vault";

let v: Set;
const hex = (n: number) => n.toString(16).padStart(32, "0");
const ask = (method: string, body?: unknown) => v.phone.ask(method, "/api/splits", body);
const all = async () => (await ask("GET")).splits as { id: string; epoch: number; sealed: string }[];
/** As a device seals one; the vault has no such kind, since it never seals or opens a split. */
const sealed = async (id: string, words: string) => toBase64(await sealItem(await currentEpoch(env.DB), "split" as Kind, id, new TextEncoder().encode(words)));

beforeEach(async () => {
  await empty();
  v = await setUpVault();
});

describe("a split", () => {
  it("is kept as the device sealed it, once however often it is sent, for every device to read, and taken away [SPL-03]", async () => {
    const one = { id: hex(1), epoch: 1, sealed: await sealed(hex(1), "from:nadia@ferreira-arch.example") };
    const two = { id: hex(2), epoch: 1, sealed: await sealed(hex(2), "subject:invoice") };
    for (const s of [one, one, two]) expect(await ask("POST", s)).toMatchObject({ status: 200, ok: true });
    expect((await all()).map(({ id, epoch, sealed }) => ({ id, epoch, sealed }))).toEqual([one, two]);
    const kept = JSON.stringify((await env.DB.prepare("SELECT id, epoch, CAST(sealed AS TEXT) AS sealed, made_at FROM splits").all()).results);
    expect(kept).not.toMatch(/nadia|ferreira|invoice/i);
    expect(await ask("POST", { id: hex(1), sealed: null })).toMatchObject({ ok: true });
    expect(await ask("POST", { id: hex(1), sealed: null })).toMatchObject({ ok: true });
    expect((await all()).map((s) => s.id)).toEqual([hex(2)]);
  });

  it("is refused when it is none, too large, sealed to no key of this vault, or one too many", async () => {
    const good = await sealed(hex(1), "from:maya");
    for (const bad of [{}, { id: "x", epoch: 1, sealed: good }, { id: hex(1), epoch: 1 }, { id: hex(1), epoch: 1, sealed: "" }, { id: hex(1), epoch: 1, sealed: "%%%" }, { id: hex(1), epoch: "1", sealed: good },
      { id: hex(1), epoch: 9, sealed: good }, { id: hex(1), epoch: 1, sealed: toBase64(new Uint8Array(SPLIT_BYTES + 1)) }])
      expect([JSON.stringify(bad).slice(0, 80), (await ask("POST", bad)).status]).toEqual([JSON.stringify(bad).slice(0, 80), 400]);
    expect(await all()).toEqual([]);
    for (let i = 0; i < SPLITS; i++) await ask("POST", { id: hex(i), epoch: 1, sealed: good });
    expect((await ask("POST", { id: hex(999), epoch: 1, sealed: good })).error).toBe("splits-full");
    // one that is there already is no one more
    expect((await ask("POST", { id: hex(3), epoch: 1, sealed: good })).ok).toBe(true);
    expect((await all()).length).toBe(SPLITS);
  });
});
