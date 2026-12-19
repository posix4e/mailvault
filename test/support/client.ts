// A device, as the vault sees one: it makes keys, locks them to others and opens what it is given. What the app and
// `mvault` do with CryptoKit, here with WebCrypto.
import { env } from "cloudflare:test";
import type { Identity } from "../../src/access";
import { api } from "../../src/api";
import { importPublicKey, seal } from "../../src/seal/hpke";
import { fromBase64, toBase64 } from "../../src/store/ingest";
import { newKey, open } from "./open";
import { stores, T0 } from "./vault";

export const owner: Identity = { kind: "person", email: "owner@example.com" };
export const machine: Identity = { kind: "service", clientId: "tools.access" };

const utf8 = (s: string) => new TextEncoder().encode(s);
const LOCK = utf8("MailVault 3 key");
const hex = () => [...crypto.getRandomValues(new Uint8Array(16))].map((b) => b.toString(16).padStart(2, "0")).join("");
const ecdh = { name: "ECDH", namedCurve: "P-256" };

export type Answer = { status: number; ok: boolean; error?: string } & Record<string, any>;

export class Holder {
  id = hex();
  secret = crypto.getRandomValues(new Uint8Array(32));
  epochs = new Map<number, CryptoKeyPair>();
  constructor(readonly name: string, readonly pair: CryptoKeyPair, readonly point: Uint8Array) {}
  static async make(name: string): Promise<Holder> {
    const { pair, point } = await newKey();
    return new Holder(name, pair, point);
  }
  note(more: object = {}) {
    return { id: this.id, name: this.name, public: toBase64(this.point), secret: toBase64(this.secret), ...more };
  }
  /** Opens the keys the vault holds for it. */
  async take(keys: { epoch: number; public: string; sealed: string }[]) {
    for (const k of keys) {
      const jwk = JSON.parse(new TextDecoder().decode(await unpack(await open(this.pair, LOCK, utf8(`${k.epoch}\n${this.id}`), fromBase64(k.sealed)), k.public)));
      this.epochs.set(k.epoch, { privateKey: await crypto.subtle.importKey("jwk", jwk, ecdh, true, ["deriveBits"]), publicKey: await crypto.subtle.importKey("raw", fromBase64(k.public), ecdh, true, []) });
    }
  }
  async ask(method: string, path: string, body?: unknown, as: Identity = owner, now = T0): Promise<Answer> {
    const r = await raw(method, path, body, { "x-mailvault-credential": `Vault ${toBase64(this.secret)}` }, as, now);
    return { status: r.status, ...((await r.json()) as object) } as Answer;
  }
}

const b64u = (b: Uint8Array) => toBase64(b).replace(/\+/g, "-").replace(/\//g, "_").replace(/=/g, "");
const unpack = async (d: Uint8Array, pub: string): Promise<Uint8Array> => {
  const p = fromBase64(pub);
  return utf8(JSON.stringify({ kty: "EC", crv: "P-256", x: b64u(p.slice(1, 33)), y: b64u(p.slice(33)), d: b64u(d) }));
};
const scalar = async (pair: CryptoKeyPair): Promise<Uint8Array> => {
  const d = ((await crypto.subtle.exportKey("jwk", pair.privateKey)) as JsonWebKey).d!;
  return fromBase64(d.replace(/-/g, "+").replace(/_/g, "/") + "=");
};

export async function raw(method: string, path: string, body: unknown, headers: Record<string, string>, as: Identity = owner, now = T0): Promise<Response> {
  const request = new Request(`https://vault.example${path}`, { method, headers, ...(body === undefined ? {} : { body: typeof body === "string" ? body : JSON.stringify(body) }) });
  return api(request, new URL(request.url), { ...stores, DB: env.DB, MAIL: env.MAIL }, as, now);
}
export async function ask(method: string, path: string, body?: unknown, as: Identity = owner, now = T0): Promise<Answer> {
  const r = await raw(method, path, body, {}, as, now);
  return { status: r.status, ...((await r.json()) as object) } as Answer;
}

/** An epoch's private key, locked to a holder. */
export async function lock(epoch: number, pair: CryptoKeyPair, to: { id: string; point: Uint8Array }) {
  const sealed = await seal(await importPublicKey(to.point), LOCK, utf8(`${epoch}\n${to.id}`), await scalar(pair));
  return { epoch, holder: to.id, sealed: toBase64(sealed) };
}

export interface Set {
  phone: Holder;
  words: Holder;
  kit: Holder;
}
export const recipeOf = { salt: toBase64(new Uint8Array(16).fill(7)), rounds: 600_000 };

/** What setup sends: the first key, locked to the passphrase, the kit and the first device. */
export async function setupBody(): Promise<{ body: Record<string, unknown>; set: Set }> {
  const [phone, words, kit] = await Promise.all([Holder.make("Phone"), Holder.make("Passphrase"), Holder.make("Kit")]);
  const { pair, point } = await newKey();
  const keys = await Promise.all([phone, words, kit].map((h) => lock(1, pair, h)));
  return {
    set: { phone, words, kit },
    body: { epoch: { epoch: 1, public: toBase64(point) }, passphrase: words.note(recipeOf), kit: kit.note(), device: phone.note(), keys },
  };
}

export async function setUpVault(): Promise<Set> {
  const { body, set } = await setupBody();
  const got = await ask("POST", "/api/setup", body);
  if (!got.ok) throw new Error(`setup: ${got.error}`);
  await set.phone.take((await set.phone.ask("GET", "/api/keys")).keys);
  return set;
}

/** A further device: the passphrase opens the keys, and the device gets each locked to itself. */
export async function enrol(by: "passphrase" | "kit", holder: Holder, name: string, now = T0): Promise<{ device: Holder; got: Answer }> {
  const proof = { by, proof: toBase64(holder.secret) };
  const unlocked = await ask("POST", "/api/unlock", proof, owner, now);
  const device = await Holder.make(name);
  if (!unlocked.ok) return { device, got: unlocked };
  await holder.take(unlocked.keys);
  const keys = await Promise.all([...holder.epochs].map(([e, pair]) => lock(e, pair, device)));
  const got = await ask("POST", "/api/devices", { ...proof, device: device.note(), keys }, owner, now);
  if (got.ok) await device.take((await device.ask("GET", "/api/keys")).keys);
  return { device, got };
}

/** A new key for everyone who remains. `holders` as the vault lists them. */
export async function nextEpoch(list: { epoch: number; holders: { id: string; kind: string; public: string; abilities: string[] }[] }, leaving: string[], and: { id: string; point: Uint8Array }[] = []) {
  const { pair, point } = await newKey();
  const epoch = list.epoch + 1;
  const stay = list.holders.filter((h) => !leaving.includes(h.id) && (h.kind !== "assistant" || h.abilities.includes("read")));
  const to = [...stay.map((h) => ({ id: h.id, point: fromBase64(h.public) })), ...and];
  return { pair, epoch: { epoch, public: toBase64(point) }, keys: await Promise.all(to.map((h) => lock(epoch, pair, h))) };
}
