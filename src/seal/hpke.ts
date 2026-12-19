// HPKE (RFC 9180), base mode, one message, on WebCrypto: how the Worker seals to the owner's key.
//
// The suite is DHKEM(P-256, HKDF-SHA256), HKDF-SHA256, AES-256-GCM. The devices open with Apple's CryptoKit
// (libs/cryptokit), which has the same suite built in. What is sealed is the encapsulated key, 65 bytes, then the
// ciphertext with its tag of 16. The Worker only seals: there is no function here that opens, and no key that could.

/** Added to a message's length by sealing it. */
export const SEAL_OVERHEAD = 65 + 16;

const KEM = 0x0010;
const KDF = 0x0001;
const AES_256 = { id: 0x0002, keyBytes: 32 } as const;
/** The suite of RFC 9180's vectors for this curve (appendix A.3), for the test. */
export const AES_128_OF_THE_VECTORS = { id: 0x0001, keyBytes: 16 } as const;

type Bytes = Uint8Array<ArrayBuffer>;
const utf8 = (s: string): Bytes => new TextEncoder().encode(s) as Bytes;
const i2osp2 = (n: number): Bytes => new Uint8Array([n >> 8, n & 255]);
const EMPTY: Bytes = new Uint8Array(0);
const VERSION = utf8("HPKE-v1");

export function concat(...parts: Uint8Array[]): Bytes {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of parts) {
    out.set(p, at);
    at += p.length;
  }
  return out;
}

async function hmac(key: Bytes, data: Bytes): Promise<Bytes> {
  // WebCrypto refuses an empty HMAC key; HKDF's empty salt is a block of zeros.
  const raw = key.length === 0 ? new Uint8Array(32) : key;
  const k = await crypto.subtle.importKey("raw", raw, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return new Uint8Array(await crypto.subtle.sign("HMAC", k, data));
}

const labeledExtract = (suite: Bytes, salt: Bytes, label: string, ikm: Bytes): Promise<Bytes> =>
  hmac(salt, concat(VERSION, suite, utf8(label), ikm));

/** One block of HKDF-Expand is enough for every length used here. */
async function labeledExpand(suite: Bytes, prk: Bytes, label: string, info: Bytes, length: number): Promise<Bytes> {
  if (length > 32) throw new RangeError("one block only");
  const block = await hmac(prk, concat(i2osp2(length), VERSION, suite, utf8(label), info, new Uint8Array([1])));
  return block.slice(0, length);
}

/** A public key that messages can be sealed to: an uncompressed P-256 point. Throws for anything else. */
export async function importPublicKey(point: Uint8Array): Promise<CryptoKey> {
  if (point.length !== 65 || point[0] !== 4) throw new TypeError("not an uncompressed P-256 point");
  return crypto.subtle.importKey("raw", point as Bytes, { name: "ECDH", namedCurve: "P-256" }, true, []);
}

/** What a test fixes and nothing else may: the ephemeral key, and the suite of the published vectors. */
export interface ForTheVectors {
  ephemeral: CryptoKeyPair;
  aead?: typeof AES_256 | typeof AES_128_OF_THE_VECTORS;
}

/** `info` and `aad` are authenticated, not stored: whoever opens must give the same. */
export async function seal(
  recipient: CryptoKey,
  info: Uint8Array,
  aad: Uint8Array,
  plain: Uint8Array,
  fixed?: ForTheVectors,
): Promise<Bytes> {
  const aead = fixed?.aead ?? AES_256;
  const ephemeral =
    fixed?.ephemeral ?? ((await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"])) as CryptoKeyPair);
  const enc = new Uint8Array((await crypto.subtle.exportKey("raw", ephemeral.publicKey)) as ArrayBuffer);
  const to = new Uint8Array((await crypto.subtle.exportKey("raw", recipient)) as ArrayBuffer);
  const dh = new Uint8Array(
    await crypto.subtle.deriveBits({ name: "ECDH", public: recipient } as unknown as SubtleCryptoDeriveKeyAlgorithm, ephemeral.privateKey, 256),
  );

  const kem = concat(utf8("KEM"), i2osp2(KEM));
  const shared = await labeledExpand(kem, await labeledExtract(kem, EMPTY, "eae_prk", dh), "shared_secret", concat(enc, to), 32);

  const suite = concat(utf8("HPKE"), i2osp2(KEM), i2osp2(KDF), i2osp2(aead.id));
  const context = concat(
    new Uint8Array([0]), // base mode
    await labeledExtract(suite, EMPTY, "psk_id_hash", EMPTY),
    await labeledExtract(suite, EMPTY, "info_hash", info as Bytes),
  );
  const secret = await labeledExtract(suite, shared, "secret", EMPTY);
  const key = await crypto.subtle.importKey("raw", await labeledExpand(suite, secret, "key", context, aead.keyBytes), "AES-GCM", false, ["encrypt"]);
  // The first message's nonce is the base nonce, and there is only ever one message.
  const iv = await labeledExpand(suite, secret, "base_nonce", context, 12);
  const sealed = await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: aad as Bytes }, key, plain as Bytes);
  return concat(enc, new Uint8Array(sealed));
}
