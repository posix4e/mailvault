// One verdict for each message, the same on every device, and confident spam moved by an ordinary operation (JUNK-01).
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { setUpVault, type Set } from "../support/client";
import { arrive, empty, T0 } from "../support/vault";

let v: Set;
const hex = () => [...crypto.getRandomValues(new Uint8Array(16))].map((b) => b.toString(16).padStart(2, "0")).join("");
const ask = (method: string, path: string, body?: unknown) => v.phone.ask(method, path, body);
const act = (what: string, ids: string[], more: object = {}) => ask("POST", "/api/ops", { op: hex(), do: { act: what, ids, ...more } });
const judged = (id: string, level: string, how = "rules", sure = false) => ({ id, level, how, sure, epoch: 1, why: btoa("sealed reasons") });
const item = async (id: string) => (await ask("GET", "/api/mail")).items.find((i: { id: string }) => i.id === id);

beforeEach(async () => {
  await empty();
  v = await setUpVault();
  await env.DB.prepare("INSERT INTO notified (holder, token, gateway, at) VALUES (?1, 't', 'production', 1)").bind(v.phone.id).run();
});

describe("verdicts", () => {
  it("the first verdict stands and every device gets it with the message; a model's takes a rules-only one's place [JUNK-01]", async () => {
    const { id } = await arrive({ from: "Deals <deals@shop.example>", id: "a@x" });
    expect(await ask("POST", "/api/verdicts", { items: [judged(id, "off")] })).toMatchObject({ ok: true, kept: [id] });
    expect(await ask("POST", "/api/verdicts", { items: [judged(id, "clean")] })).toMatchObject({ ok: true, kept: [] });
    expect((await item(id)).verdict).toEqual({ level: "off", how: "rules", sure: false, epoch: 1, why: btoa("sealed reasons") });
    expect((await ask("POST", "/api/verdicts", { items: [judged(id, "spam", "model", true)] })).kept).toEqual([id]);
    expect((await ask("POST", "/api/verdicts", { items: [judged(id, "clean", "pcc")] })).kept).toEqual([]);
    const log = await ask("GET", "/api/log?after=0");
    expect(log.items.find((i: { id: string }) => i.id === id).verdict).toMatchObject({ level: "spam", how: "model", sure: true });
  });

  it("refuses what is not a verdict", async () => {
    const { id } = await arrive({ from: "a@b.example", id: "b@x" });
    for (const bad of [{}, { items: [] }, { items: [{ ...judged(id, "bad") }] }, { items: [{ ...judged(id, "spam"), how: "guess" }] }, { items: [{ ...judged(id, "spam"), epoch: 0 }] }])
      expect((await ask("POST", "/api/verdicts", bad)).ok).toBe(false);
  });

  it("confident spam goes to Junk by the judge's operation, untold of, and Undo or Not junk bring it back for good [JUNK-01]", async () => {
    const { id } = await arrive({ from: "Deals <deals@shop.example>", id: "c@x" });
    expect((await env.DB.prepare("SELECT count(*) AS n FROM notices WHERE msg = ?1").bind(id).first<{ n: number }>())!.n).toBe(1);
    const op = await act("junk", [id], { as: "judged" });
    expect(op.changed).toEqual([id]);
    expect((await item(id)).junk).toBe("judged");
    expect((await env.DB.prepare("SELECT count(*) AS n FROM notices WHERE msg = ?1").bind(id).first<{ n: number }>())!.n).toBe(0);
    expect((await act("notjunk", [id])).changed).toEqual([id]);
    // what the owner kept out of Junk the judge does not move again
    expect((await act("junk", [id], { as: "judged" })).changed).toEqual([]);
    expect((await item(id)).junk).toBe(null);
  });

  it("the judge leaves alone what is done already", async () => {
    const { id } = await arrive({ from: "Deals <deals@shop.example>", id: "d@x", at: T0 } as never);
    await act("done", [id]);
    expect((await act("junk", [id], { as: "judged" })).changed).toEqual([]);
  });
});
