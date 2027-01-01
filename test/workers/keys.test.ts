import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import type { Envelope } from "../../src/derive";
import { ROUTES } from "../../src/api";
import { fromBase64, toBase64 } from "../../src/store/ingest";
import type { Item } from "../../src/sync/log";
import { ask, enrol, Holder, lock, machine, nextEpoch, owner, raw, recipeOf, setupBody, setUpVault, type Set } from "../support/client";
import { openItem, openObject } from "../support/open";
import { arrive, empty, T0 } from "../support/vault";

let v: Set;
const b64 = (h: Holder) => toBase64(h.secret);
const read = (h: Holder, i: Item) => openItem<Envelope>(h.epochs.get(i.epoch!)!, "envelope", i.id, i.epoch!, fromBase64(i.envelope!));
const mail = async (h: Holder): Promise<Item[]> => (await h.ask("GET", "/api/mail")).items as Item[];
async function shutOut(by: Holder, ids: string[]) {
  const next = await nextEpoch((await by.ask("GET", "/api/holders")) as never, ids);
  return { next, got: await by.ask("POST", "/api/revoke", { ids, epoch: next.epoch, keys: next.keys }) };
}
async function helper(abilities: string[]): Promise<Holder> {
  const h = await Holder.make("Helper");
  const keys = abilities.includes("read") ? await Promise.all([...v.phone.epochs].map(([e, pair]) => lock(e, pair, h))) : [];
  expect(await v.phone.ask("POST", "/api/assistants", { assistant: h.note(), abilities, keys })).toMatchObject({ status: 200, ok: true });
  return h;
}

beforeEach(async () => {
  await empty();
});

describe("setting up", () => {
  it("KEY-01: is done once, and a lost answer can be asked again", async () => {
    expect((await ask("GET", "/api/vault")).setUp).toBe(false);
    expect(await ask("GET", "/api/recipe")).toMatchObject({ status: 409, error: "not-set-up" });
    const { body } = await setupBody();
    expect(await ask("POST", "/api/setup", body)).toMatchObject({ ok: true });
    expect(await ask("POST", "/api/setup", body)).toMatchObject({ ok: true });
    expect(await ask("POST", "/api/setup", (await setupBody()).body)).toMatchObject({ status: 409, error: "already-set-up" });
    expect(await ask("GET", "/api/recipe")).toMatchObject({ ok: true, ...recipeOf });
  });

  it("two at the same moment make one vault, whole", async () => {
    const two = await Promise.all([setupBody(), setupBody()]);
    const got = await Promise.all(two.map((t) => ask("POST", "/api/setup", t.body)));
    expect(got.map((g) => g.status).sort()).toEqual([200, 409]);
    expect((await env.DB.prepare("SELECT count(*) AS n FROM holders").first<{ n: number }>())!.n).toBe(3);
  });

  it("refuses a vault that someone could not open: a key missing for the kit, or one locked to nobody", async () => {
    const { body, set } = await setupBody();
    const keys = body.keys as { holder: string }[];
    expect((await ask("POST", "/api/setup", { ...body, keys: keys.filter((k) => k.holder !== set.kit.id) })).ok).toBe(false);
    expect((await ask("POST", "/api/setup", { ...body, keys: [...keys, { ...keys[0]!, holder: "0".repeat(32) }] })).ok).toBe(false);
    for (const gone of ["epoch", "passphrase", "kit", "keys"]) expect((await ask("POST", "/api/setup", { ...body, [gone]: undefined })).status).toBe(400);
    expect((await ask("GET", "/api/vault")).setUp).toBe(false);
  });

  it("SEAL-03: no request of setup, unlocking or enrolling carries a key that opens mail", async () => {
    v = await setUpVault();
    const d = new Set<string>();
    for (const [, pair] of v.phone.epochs) d.add(((await crypto.subtle.exportKey("jwk", pair.privateKey)) as JsonWebKey).d!);
    const { results } = await env.DB.prepare("SELECT hex(k.sealed) AS s, hex(h.public_key) AS p, h.check_hash AS c FROM epoch_keys k JOIN holders h ON h.id = k.holder").all<{ s: string; p: string; c: string }>();
    const hexOf = (s: string) => [...fromBase64(s.replace(/-/g, "+").replace(/_/g, "/") + "=")].map((b) => b.toString(16).padStart(2, "0")).join("").toUpperCase();
    for (const k of d) for (const r of results) expect((r.s + r.p + r.c).toUpperCase()).not.toContain(hexOf(k));
    const dump = JSON.stringify((await env.DB.prepare("SELECT * FROM holders").all()).results);
    for (const h of [v.phone, v.words, v.kit]) expect(dump).not.toContain(b64(h)); // what checks it, never the thing itself
  });
});

describe("the passphrase", () => {
  beforeEach(async () => void (v = await setUpVault()));
  const guess = (now: number, secret = new Uint8Array(32)) => ask("POST", "/api/unlock", { by: "passphrase", proof: toBase64(secret) }, owner, now);

  it("KEY-06: three wrong are free, then each waits: 2 seconds, doubling to an hour, whoever tries", async () => {
    let now = T0;
    for (let i = 0; i < 3; i++) expect((await guess(now)).error).toBe("wrong");
    const waits: number[] = [];
    for (let i = 0; i < 14; i++) {
      const refused = await ask("POST", "/api/unlock", { by: "kit", proof: b64(v.kit) }, owner, now); // the right one waits too
      expect([refused.status, refused.error]).toEqual([429, "wait"]);
      waits.push((refused.until - now) / 1000);
      now = refused.until;
      expect((await guess(now)).error).toBe("wrong");
    }
    expect(waits).toEqual([2, 4, 8, 16, 32, 64, 128, 256, 512, 1024, 2048, 3600, 3600, 3600]);
    now += 3600_000;
    expect((await guess(now, v.words.secret)).ok).toBe(true);
    for (let i = 0; i < 3; i++) expect((await guess(now)).error).toBe("wrong");
    expect((await guess(now)).error).toBe("wait");
  });

  it("KEY-06: a hundred guesses at the same moment are three", async () => {
    const got = await Promise.all(Array.from({ length: 100 }, () => guess(T0)));
    expect(got.filter((g) => g.error === "wrong")).toHaveLength(3);
    expect(got.filter((g) => g.error === "wait")).toHaveLength(97);
  });

  it("a request that is no guess is not counted as one", async () => {
    for (const proof of ["", "x", 4, null, toBase64(new Uint8Array(31))]) {
      for (let i = 0; i < 3; i++) expect((await ask("POST", "/api/unlock", { by: "passphrase", proof })).status).toBe(400);
    }
    expect((await guess(T0, v.words.secret)).ok).toBe(true);
    expect((await ask("POST", "/api/unlock", { by: "passphrase", proof: b64(v.kit) })).error).toBe("wrong"); // the kit is not the passphrase
  });

  it("a new device with it reads all the mail, and so does one with the kit alone", async () => {
    const { id } = await arrive({ subject: "Before" });
    for (const [by, h] of [["passphrase", v.words], ["kit", v.kit]] as const) {
      const { device, got } = await enrol(by, h, `by ${by}`);
      expect(got.ok).toBe(true);
      expect((await read(device, (await mail(device))[0]!)).subject).toBe("Before");
      const object = await raw("GET", `/api/mail/${id}`, undefined, { "x-mailvault-credential": `Vault ${b64(device)}` });
      expect((await openObject(device.epochs.get(1)!, id, new Uint8Array(await object.arrayBuffer()))).length).toBe(2);
    }
  });

  it("KEY-08: a device that was locked comes back as itself: one entry in the list, and no new key", async () => {
    const { device: before } = await enrol("passphrase", v.words, "Tablet");
    const back = await Holder.make("Tablet");
    const body = { by: "passphrase", proof: b64(v.words), device: back.note(), keys: await Promise.all([...before.epochs].map(([e, pair]) => lock(e, pair, back))), was: before.id };
    expect((await ask("POST", "/api/devices", body)).ok).toBe(true);
    expect((await ask("POST", "/api/devices", body)).ok).toBe(true); // a lost answer, asked again
    const { holders, epoch } = await back.ask("GET", "/api/holders");
    expect([(holders as { name: string }[]).filter((h) => h.name === "Tablet").length, epoch]).toEqual([1, 1]);
    // the credential it destroyed is unknown, and not "revoked", which would make a copy of the device erase itself
    expect((await before.ask("GET", "/api/mail")).error).toBe("no-credential");
    // and the kit cannot be put out this way
    const other = await Holder.make("Other");
    const keys = await Promise.all([...before.epochs].map(([e, pair]) => lock(e, pair, other)));
    await ask("POST", "/api/devices", { ...body, device: other.note(), keys, was: v.kit.id });
    expect((await enrol("kit", v.kit, "Mac")).got.ok).toBe(true);
  });

  it("KEY-12: changed: devices go on, mail stays readable, the old one is refused and opens nothing new", async () => {
    await arrive({ id: "old@x", subject: "Before" });
    const proof = { by: "passphrase", proof: b64(v.words) };
    const list = await ask("POST", "/api/holders", proof);
    const next = await Holder.make("Passphrase");
    await v.words.take((await ask("POST", "/api/unlock", proof)).keys);
    const e = await nextEpoch(list as never, [v.words.id], [next]);
    const older = await Promise.all([...v.words.epochs].map(([n, pair]) => lock(n, pair, next)));
    const change = { ...proof, what: "passphrase", next: next.note({ ...recipeOf, rounds: 700_000 }), epoch: e.epoch, keys: [...e.keys, ...older] };
    expect((await ask("POST", "/api/replace", { ...change, keys: e.keys })).error).toBe("raced"); // the new one could not open the old mail
    expect((await ask("POST", "/api/replace", change)).ok).toBe(true);
    await arrive({ id: "new@x", subject: "After" }, undefined, T0 + 1);

    expect((await ask("POST", "/api/unlock", proof)).error).toBe("wrong");
    expect((await ask("GET", "/api/recipe")).rounds).toBe(700_000);
    await v.phone.take((await v.phone.ask("GET", "/api/keys")).keys);
    expect(await Promise.all((await mail(v.phone)).map(async (i) => (await read(v.phone, i)).subject))).toEqual(["After", "Before"]);
    expect((await mail(v.phone))[0]!.epoch).toBe(2);
    expect(v.words.epochs.has(2)).toBe(false);
    const { device } = await enrol("passphrase", next, "New phone");
    expect((await read(device, (await mail(device))[1]!)).subject).toBe("Before");
    expect((await enrol("kit", v.kit, "Mac")).got.ok).toBe(true); // the kit goes on working
  });
});

describe("a session of the owner's `mvault`", () => {
  beforeEach(async () => void (v = await setUpVault()));
  const begin = async (h: Holder, by: string, now = T0) => {
    const s = await Holder.make("session");
    const got = await ask("POST", "/api/unlock", { by, proof: b64(h), session: b64(s) }, owner, now);
    return { s, got };
  };

  it("CLI-13: needs the passphrase or the kit each time, acts as the owner, and ends after ten minutes", async () => {
    const { s: none, got: refused } = await begin(await Holder.make("guess"), "passphrase");
    expect([refused.error, (await none.ask("GET", "/api/holders")).error]).toEqual(["wrong", "no-credential"]);
    for (const [h, by] of [[v.words, "passphrase"], [v.kit, "kit"]] as const) {
      const { s, got } = await begin(h, by);
      expect(got.until).toBe(T0 + 600_000);
      expect((await s.ask("GET", "/api/holders", undefined, owner, T0 + 599_999)).holders).toHaveLength(3);
      expect((await s.ask("GET", "/api/holders", undefined, owner, T0 + 600_000)).error).toBe("no-credential");
    }
  });

  it("KEY-12: ends with the passphrase it began with", async () => {
    const { s } = await begin(v.words, "passphrase");
    const { s: byKit } = await begin(v.kit, "kit");
    await env.DB.prepare("UPDATE holders SET revoked_at = 1 WHERE id = ?").bind(v.words.id).run();
    expect((await s.ask("GET", "/api/mail")).error).toBe("no-credential");
    expect((await byKit.ask("GET", "/api/mail")).ok).toBe(true);
  });
});

describe("revoking", () => {
  beforeEach(async () => void (v = await setUpVault()));

  it("KEY-10: a device that is shut out is refused at once, told so, and has no key to what arrives next", async () => {
    const { device: lost } = await enrol("passphrase", v.words, "Lost phone");
    const { next, got } = await shutOut(v.phone, [lost.id]);
    expect(got.ok).toBe(true);
    for (const [m, p] of [["GET", "/api/mail"], ["GET", "/api/keys"], ["GET", "/api/log?after=0"]] as const) {
      expect(await lost.ask(m, p)).toEqual({ status: 401, ok: false, error: "revoked" });
    }
    await arrive({ subject: "Afterwards" });
    const [i] = await mail(v.phone);
    expect([i!.epoch, lost.epochs.has(2)]).toEqual([2, false]);
    await v.phone.take((await v.phone.ask("GET", "/api/keys")).keys);
    expect((await read(v.phone, i!)).subject).toBe("Afterwards");
    expect((await env.DB.prepare("SELECT count(*) AS n FROM epoch_keys WHERE holder = ?").bind(lost.id).first<{ n: number }>())!.n).toBe(0);
    expect((await v.phone.ask("POST", "/api/revoke", { ids: [lost.id], epoch: next.epoch, keys: next.keys })).ok).toBe(true); // asked again
    expect((await v.phone.ask("GET", "/api/holders")).epoch).toBe(2);
  });

  it("leaves nobody out by mistake: a device that joined meanwhile makes it start again", async () => {
    const { device: lost } = await enrol("passphrase", v.words, "Lost phone");
    const next = await nextEpoch((await v.phone.ask("GET", "/api/holders")) as never, [lost.id]);
    const { device: joined } = await enrol("passphrase", v.words, "Joined meanwhile");
    expect(await v.phone.ask("POST", "/api/revoke", { ids: [lost.id], epoch: next.epoch, keys: next.keys })).toMatchObject({ status: 409, error: "raced" });
    expect((await lost.ask("GET", "/api/mail")).ok).toBe(true); // nothing was half done
    expect((await shutOut(v.phone, [lost.id])).got.ok).toBe(true);
    expect((await joined.ask("GET", "/api/keys")).keys).toHaveLength(2);
  });

  it("refuses to give the key to one who is leaving, and to shut out the passphrase or the kit", async () => {
    const { device: lost } = await enrol("passphrase", v.words, "Lost phone");
    const list = (await v.phone.ask("GET", "/api/holders")) as never;
    const all = await nextEpoch(list, []);
    expect((await v.phone.ask("POST", "/api/revoke", { ids: [lost.id], epoch: all.epoch, keys: all.keys })).error).toBe("raced");
    const noKit = await nextEpoch(list, [v.kit.id]);
    expect((await v.phone.ask("POST", "/api/revoke", { ids: [v.kit.id], epoch: noKit.epoch, keys: noKit.keys })).status).toBe(400);
    const skipped = await nextEpoch({ ...(list as object), epoch: 4 } as never, [lost.id]);
    expect((await v.phone.ask("POST", "/api/revoke", { ids: [lost.id], epoch: skipped.epoch, keys: skipped.keys })).error).toBe("raced");
  });

  it("CLI-01: an assistant that is withdrawn opens nothing that arrives afterwards", async () => {
    const h = await helper(["read"]);
    expect((await h.ask("GET", "/api/mail", undefined, machine)).ok).toBe(true);
    expect((await shutOut(v.phone, [h.id])).got.ok).toBe(true);
    expect((await h.ask("GET", "/api/mail", undefined, machine)).error).toBe("revoked");
  });

  it("removing a Mac withdraws the assistants set up on it, also after it was locked and opened again, and no other", async () => {
    const { device: mac } = await enrol("passphrase", v.words, "Mac");
    const make = async (on?: string) => {
      const h = await Holder.make("Helper");
      const got = await v.phone.ask("POST", "/api/assistants", { assistant: h.note(), abilities: ["read"], keys: [await lock(1, v.phone.epochs.get(1)!, h)], ...(on === undefined ? {} : { on }) });
      return { h, got };
    };
    const its = await make(mac.id);
    const other = await make();
    expect([its.got.ok, other.got.ok]).toEqual([true, true]);
    for (const on of [v.words.id, its.h.id, "0".repeat(32), 5 as never]) expect((await make(on)).got).toMatchObject({ ok: false, error: "unknown" });
    // locked and opened again it has another id, and they are still its own
    const again = await Holder.make("Mac");
    const keys = [await lock(1, v.phone.epochs.get(1)!, again)];
    expect((await ask("POST", "/api/devices", { by: "passphrase", proof: b64(v.words), device: again.note(), keys, was: mac.id })).ok).toBe(true);
    // who asks did not know of the assistant, and made it a key too: it gets none
    const { got } = await shutOut(v.phone, [again.id]);
    expect(got.ok).toBe(true);
    expect((await its.h.ask("GET", "/api/mail", undefined, machine)).error).toBe("revoked");
    expect((await env.DB.prepare("SELECT count(*) AS n FROM epoch_keys WHERE holder = ?").bind(its.h.id).first<{ n: number }>())!.n).toBe(0);
    expect((await other.h.ask("GET", "/api/mail", undefined, machine)).ok).toBe(true);
  });
});

describe("who may do what", () => {
  it("every route with every credential: each refuses whoever its row does not name [CLI-02]", async () => {
    v = await setUpVault();
    const { id } = await arrive({});
    const who = { read: await helper(["read"]), draft: await helper(["draft"]), act: await helper(["act"]), all: await helper(["read", "draft", "act"]), move: await helper(["import"]), asks: await helper(["ask"]) };
    const may: Record<string, (string | null)[]> = {};
    for (const r of ROUTES) {
      const path = r.path.replace("{id}", id) + (r.path === "/api/log" ? "?after=0" : "");
      const body = r.method === "POST" ? {} : undefined;
      const key = `${r.method} ${r.path}`;
      may[key] = [];
      for (const [name, h] of Object.entries({ phone: v.phone, ...who })) {
        const got = await raw(r.method, path, body, { "x-mailvault-credential": `Vault ${b64(h)}` }, name === "phone" ? owner : machine);
        if (got.status !== 401 && got.status !== 403) may[key].push(name);
        await got.body?.cancel();
      }
      // With no credential, a wrong one, or one in another form, only what the owner's sign-in alone may do answers.
      for (const authorization of ["", "Vault ", `Bearer ${b64(v.phone)}`, `Vault ${toBase64(new Uint8Array(32))}`, `Vault ${b64(v.words)}`]) {
        const got = await raw(r.method, path, body, authorization ? { "x-mailvault-credential": authorization } : {});
        expect([key, got.status === 401], authorization.slice(0, 7)).toEqual([key, r.who !== "person"]);
        await got.body?.cancel();
      }
    }
    expect(may).toEqual({
      "GET /api/vault": ["phone"], "POST /api/setup": ["phone"], "GET /api/recipe": ["phone"], "POST /api/unlock": ["phone"],
      "POST /api/devices": ["phone"], "POST /api/replace": ["phone"], "POST /api/holders": ["phone"],
      "GET /api/me": ["phone", "read", "draft", "act", "all", "move", "asks"],
      "GET /api/asks/key": ["phone", "asks"], "POST /api/asks": ["asks"], "GET /api/asks/{id}": ["phone", "asks"], "GET /api/answers/{id}": ["phone", "asks"],
      "GET /api/asks": ["phone"], "POST /api/asks/decide": ["phone"], "POST /api/answers": ["phone"],
      "GET /api/keys": ["phone", "read", "all"], "GET /api/mail": ["phone", "read", "all"], "GET /api/log": ["phone", "read", "all"], "GET /api/mail/{id}": ["phone", "read", "all"],
      "GET /api/counts": ["phone", "read", "all"], "GET /api/list": ["phone", "read", "all"], "GET /api/sweep": ["phone", "act", "all"],
      "GET /api/prefs": ["phone"], "POST /api/prefs": ["phone"], "GET /api/holders": ["phone"], "POST /api/assistants": ["phone"], "POST /api/revoke": ["phone"], "POST /api/notify": ["phone"],
      "GET /api/import": ["phone", "move"], "GET /api/import/account": ["phone", "move"], "POST /api/import": ["phone", "move"], "POST /api/import/end": ["phone", "move"],
      "POST /api/ops": ["phone", "act", "all"],
      "GET /api/gmail": ["phone"], "POST /api/gmail/connect": ["phone"], "POST /api/gmail/disconnect": ["phone"], "POST /api/gmail/reconnect": ["phone"],
      "POST /api/gmail/reconnected": ["phone"], "GET /api/gmail/failures": ["phone"], "POST /api/gmail/retry": ["phone"], "GET /api/gmail/doubts": ["phone"],
      "POST /api/gmail/take": ["phone"],
      "GET /api/index": ["phone", "read", "all"], "GET /api/cards": ["phone", "read", "all"], "GET /api/pieces/{id}": ["phone", "read", "all"], "POST /api/pieces": ["phone"],
      "POST /api/rows": ["phone", "read", "all"],
      "GET /api/rulings": ["phone"], "POST /api/rulings": ["phone"], "POST /api/verdicts": ["phone"], "POST /api/known": ["phone"], "POST /api/leave": ["phone"], "POST /api/seen": ["phone"], "GET /api/lists": ["phone"], "POST /api/lists": ["phone"], "GET /api/caught/{id}": ["phone"],
      "GET /api/rules": ["phone"], "POST /api/rules": ["phone"], "GET /api/ruled/{id}": ["phone"], "POST /api/ruled/return": ["phone"], "GET /api/splits": ["phone"], "POST /api/splits": ["phone"], "GET /api/boxes": ["phone", "read", "all"], "POST /api/boxes": ["phone", "act", "all"],
      "GET /api/events/{id}": ["phone", "read", "all"],
      "GET /api/health": ["phone", "read", "all"],
      "GET /api/epoch": ["phone", "draft", "all"], "GET /api/did": ["phone"],
      "GET /api/drafts": ["phone", "read", "all"], "POST /api/drafts": ["phone", "draft", "all"], "POST /api/drafts/drop": ["phone", "draft", "all"],
      "GET /api/files": ["phone", "read", "all"], "POST /api/files": ["phone", "draft", "all"], "POST /api/files/drop": ["phone", "draft", "all"],
      "GET /api/senders": ["phone"], "POST /api/senders": ["phone"], "POST /api/send": ["phone"], "POST /api/send/settle": ["phone"],
    });
  });

  it("an assistant without `read` is given no key, and cannot be slipped one", async () => {
    v = await setUpVault();
    const h = await Holder.make("Helper");
    const keys = await Promise.all([...v.phone.epochs].map(([e, pair]) => lock(e, pair, h)));
    expect((await v.phone.ask("POST", "/api/assistants", { assistant: h.note(), abilities: ["act"], keys })).error).toBe("raced");
    expect((await v.phone.ask("POST", "/api/assistants", { assistant: h.note(), abilities: ["send"], keys: [] })).status).toBe(400);
    expect((await v.phone.ask("POST", "/api/assistants", { assistant: h.note(), abilities: [], keys: [] })).status).toBe(400);
  });

  it("acts for whoever asks, and answers a repeat the same", async () => {
    v = await setUpVault();
    const { id } = await arrive({});
    const h = await helper(["act"]);
    const body = { op: "operation-through-api", do: { act: "done", ids: [id] } };
    expect(await h.ask("POST", "/api/ops", body, machine)).toEqual({ status: 200, ok: true, changed: [id], skipped: [] });
    expect(await h.ask("POST", "/api/ops", body, machine)).toEqual({ status: 200, ok: true, changed: [id], skipped: [] });
    expect(await v.phone.ask("POST", "/api/ops", body)).toMatchObject({ status: 409, error: "op-reused" });
    for (const bad of [{}, { op: "x", do: body.do }, { op: "operation-through-api2", do: { act: "erase", ids: [id] } }, "not json", "[]"]) {
      expect((await v.phone.ask("POST", "/api/ops", bad)).status).toBe(400);
    }
  });

  it("the owner changes how long mail is kept, for mail still to come, and an assistant cannot [LIFE-01]", async () => {
    v = await setUpVault();
    const before = (await arrive({ id: "a@x" })).id;
    expect((await v.phone.ask("GET", "/api/prefs")).expiryDays).toBe(90);
    for (const bad of [0, 3651, 1.5, "30", null, undefined]) expect((await v.phone.ask("POST", "/api/prefs", { expiryDays: bad })).status).toBe(400);
    expect(await v.phone.ask("POST", "/api/prefs", { expiryDays: 30, swipeLeft: "keep" })).toMatchObject({ expiryDays: 30, swipeLeft: "keep", swipeRight: "done" });
    // together, all or none (SET-04)
    expect((await v.phone.ask("POST", "/api/prefs", { swipeRight: "nothing", swipeLeft: "erase" })).status).toBe(400);
    expect((await v.phone.ask("GET", "/api/prefs")).swipeRight).toBe("done");
    const after = (await arrive({ id: "b@x" })).id;
    const expires = Object.fromEntries((await mail(v.phone)).map((i) => [i.id, (i.expires! - T0) / 86_400_000]));
    expect(expires).toEqual({ [before]: 90, [after]: 30 });
  });

  it("a setting is the same on every device, and settings saved together are saved all or none [SET-03, SET-04]", async () => {
    v = await setUpVault();
    const pad = (await enrol("passphrase", v.words, "Pad")).device;
    const first = await pad.ask("GET", "/api/prefs");
    expect(await v.phone.ask("POST", "/api/prefs", { swipeLeft: "keep", swipeRight: "expire", expiryDays: 60 })).toMatchObject({ status: 200 });
    const set = await pad.ask("GET", "/api/prefs");
    expect(set).toMatchObject({ swipeLeft: "keep", swipeRight: "expire", expiryDays: 60 });
    expect(set).not.toEqual(first);
    for (const bad of [{ swipeLeft: "done", expiryDays: 0 }, { swipeLeft: "done", swipeRight: "erase" }, { swipeLeft: "done", colour: "red" }]) {
      expect((await pad.ask("POST", "/api/prefs", bad)).status).toBe(400);
      expect(await v.phone.ask("GET", "/api/prefs")).toEqual(set);
    }
  });

  it("UNS-08: what unsubscribing also does is a setting, mark done unless the owner chose expire or ask, the same on every device", async () => {
    v = await setUpVault();
    const pad = (await enrol("passphrase", v.words, "Pad")).device;
    expect((await pad.ask("GET", "/api/prefs")).afterLeave).toBe("done");
    for (const after of ["expire", "ask", "done"]) {
      expect((await v.phone.ask("POST", "/api/prefs", { afterLeave: after })).afterLeave).toBe(after);
      expect((await pad.ask("GET", "/api/prefs")).afterLeave).toBe(after);
    }
    for (const bad of ["never", "", null, true]) expect((await v.phone.ask("POST", "/api/prefs", { afterLeave: bad })).status).toBe(400);
    // and a swipe can open Everything from… its sender
    expect(await v.phone.ask("POST", "/api/prefs", { swipeLeft: "bulk" })).toMatchObject({ swipeLeft: "bulk" });
  });

  it("the time to take a sent message back is 5 to 30 seconds and 8 at first, and Send and mark done is off until turned on, the same on every device [SEND-10, SEND-19]", async () => {
    v = await setUpVault();
    const pad = (await enrol("passphrase", v.words, "Pad")).device;
    expect(await pad.ask("GET", "/api/prefs")).toMatchObject({ undoSeconds: 8, sendDone: false });
    for (const n of [5, 30, 10]) {
      expect(await v.phone.ask("POST", "/api/prefs", { undoSeconds: n })).toMatchObject({ undoSeconds: n });
      expect(await pad.ask("GET", "/api/prefs")).toMatchObject({ undoSeconds: n });
    }
    expect(await v.phone.ask("POST", "/api/prefs", { sendDone: true })).toMatchObject({ undoSeconds: 10, sendDone: true });
    for (const bad of [{ undoSeconds: 0 }, { undoSeconds: 4 }, { undoSeconds: 31 }, { undoSeconds: 7.5 }, { undoSeconds: "10" }, { undoSeconds: null }, { sendDone: "yes" }]) {
      expect((await v.phone.ask("POST", "/api/prefs", bad)).status).toBe(400);
    }
    expect(await pad.ask("GET", "/api/prefs")).toMatchObject({ undoSeconds: 10, sendDone: true });
  });

  it("gives a part of a message's object, and nothing of one that is gone", async () => {
    v = await setUpVault();
    const { id } = await arrive({});
    const auth = { "x-mailvault-credential": `Vault ${b64(v.phone)}` };
    const get = (range?: string) => raw("GET", `/api/mail/${id}`, undefined, range ? { ...auth, range } : auth);
    const all = new Uint8Array(await (await get()).arrayBuffer());
    const part = await get("bytes=10-29");
    expect([part.status, part.headers.get("content-range"), part.headers.get("content-length")]).toEqual([206, `bytes 10-29/${all.length}`, "20"]);
    expect(new Uint8Array(await part.arrayBuffer())).toEqual(all.slice(10, 30));
    expect(new Uint8Array(await (await get(`bytes=${all.length - 5}-`)).arrayBuffer())).toEqual(all.slice(-5));
    expect(new Uint8Array(await (await get(`bytes=${all.length - 5}-${all.length + 500}`)).arrayBuffer())).toEqual(all.slice(-5));
    expect((await get(`bytes=${all.length}-`)).status).toBe(416);
    expect((await get("bytes=9-3")).status).toBe(400);
    await env.DB.prepare("UPDATE messages SET state = 'erasing' WHERE id = ?").bind(id).run();
    expect((await get()).status).toBe(404);
    expect((await v.phone.ask("GET", "/api/mail/nothing")).status).toBe(404);
  });

  it("a seen device is written down once an hour at most, so that asking costs no write", async () => {
    v = await setUpVault();
    const seen = async () => ((await v.phone.ask("GET", "/api/holders", undefined, owner, T0 + 10)).holders as { id: string; seen: number }[]).find((h) => h.id === v.phone.id)!.seen;
    expect(await seen()).toBe(T0);
    await v.phone.ask("GET", "/api/mail", undefined, owner, T0 + 3_600_001);
    expect(await seen()).toBe(T0 + 3_600_001);
  });
});
