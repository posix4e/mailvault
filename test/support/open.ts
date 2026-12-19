// The other end of sealing, for the tests only: the Worker itself has nothing that opens.
import { concat } from "../../src/seal/hpke";
import { boundTo, HEAD, INFO, MAGIC, PIECE, pieceNonce, sealedLength } from "../../src/seal/item";

type Bytes = Uint8Array<ArrayBuffer>;
const utf8 = (s: string) => new TextEncoder().encode(s) as Bytes;
const ecdh = { name: "ECDH", namedCurve: "P-256" };

async function hmac(key: Bytes, data: Bytes): Promise<Bytes> {
  const k = await crypto.subtle.importKey("raw", key.length ? key : new Uint8Array(32), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return new Uint8Array(await crypto.subtle.sign("HMAC", k, data));
}
const none = new Uint8Array(0);
const extract = (suite: Bytes, salt: Bytes, label: string, ikm: Bytes) => hmac(salt, concat(utf8("HPKE-v1"), suite, utf8(label), ikm));
const expand = async (suite: Bytes, prk: Bytes, label: string, info: Bytes, n: number) =>
  (await hmac(prk, concat(new Uint8Array([0, n]), utf8("HPKE-v1"), suite, utf8(label), info, new Uint8Array([1])))).slice(0, n);

export async function newKey(): Promise<{ pair: CryptoKeyPair; point: Bytes }> {
  const pair = (await crypto.subtle.generateKey(ecdh, true, ["deriveBits"])) as CryptoKeyPair;
  return { pair, point: new Uint8Array((await crypto.subtle.exportKey("raw", pair.publicKey)) as ArrayBuffer) };
}

export async function open(pair: CryptoKeyPair, info: Uint8Array, aad: Uint8Array, sealed: Uint8Array): Promise<Bytes> {
  const enc = sealed.slice(0, 65) as Bytes;
  const from = await crypto.subtle.importKey("raw", enc, ecdh, true, []);
  const to = new Uint8Array((await crypto.subtle.exportKey("raw", pair.publicKey)) as ArrayBuffer);
  const dh = new Uint8Array(await crypto.subtle.deriveBits({ name: "ECDH", public: from } as never, pair.privateKey, 256));
  const kem = concat(utf8("KEM"), new Uint8Array([0, 0x10]));
  const shared = await expand(kem, await extract(kem, none, "eae_prk", dh), "shared_secret", concat(enc, to), 32);
  const suite = concat(utf8("HPKE"), new Uint8Array([0, 0x10, 0, 1, 0, 2]));
  const context = concat(new Uint8Array([0]), await extract(suite, none, "psk_id_hash", none), await extract(suite, none, "info_hash", info as Bytes));
  const secret = await extract(suite, shared, "secret", none);
  const key = await crypto.subtle.importKey("raw", await expand(suite, secret, "key", context, 32), "AES-GCM", false, ["decrypt"]);
  const iv = await expand(suite, secret, "base_nonce", context, 12);
  return new Uint8Array(await crypto.subtle.decrypt({ name: "AES-GCM", iv, additionalData: aad as Bytes }, key, sealed.slice(65) as Bytes));
}

export const openItem = async <T>(pair: CryptoKeyPair, kind: "envelope" | "card", id: string, epoch: number, sealed: Uint8Array): Promise<T> =>
  JSON.parse(new TextDecoder().decode(await open(pair, INFO, boundTo(kind, id, epoch), sealed))) as T;

export async function openObject(pair: CryptoKeyPair, id: string, object: Uint8Array): Promise<{ name: string; type: string; bytes: Bytes }[]> {
  const head = object.slice(0, 12) as Bytes;
  if (!MAGIC.every((b, i) => head[i] === b)) throw new Error("not an object");
  const view = new DataView(head.buffer);
  const raw = await open(pair, INFO, boundTo("object", id, view.getUint32(4)), object.slice(12, HEAD));
  const key = await crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["decrypt"]);
  let at = HEAD;
  const part = async (n: number, sealed: number): Promise<Bytes> => {
    const out: Bytes[] = [];
    const end = at + sealed;
    if (end > object.length) throw new Error("cut short");
    for (let i = 0; at < end; i++) {
      const size = Math.min(PIECE + 16, end - at);
      const iv = pieceNonce(n, i, at + size === end);
      out.push(new Uint8Array(await crypto.subtle.decrypt({ name: "AES-GCM", iv, additionalData: head }, key, object.slice(at, at + size) as Bytes)));
      at += size;
    }
    return concat(...out);
  };
  const table = JSON.parse(new TextDecoder().decode(await part(0, view.getUint32(8)))) as { parts: { name: string; type: string; bytes: number }[] };
  const parts = [];
  for (const [i, p] of table.parts.entries()) parts.push({ name: p.name, type: p.type, bytes: await part(i + 1, sealedLength(p.bytes)) });
  if (at !== object.length) throw new Error("more than it says");
  return parts;
}
