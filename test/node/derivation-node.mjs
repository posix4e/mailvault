// For derivation.test.ts: Node's own PBKDF2, HKDF, SHA-256 and P-256, and the Lean file the same vectors stand in.
// Bytes go in and come out as hex, so that the test needs none of Node's types.
import { createECDH, createHash, hkdfSync, pbkdf2Sync } from "node:crypto";
import { readFileSync } from "node:fs";

const bytes = (hex) => Buffer.from(hex, "hex");

/** PBKDF2-HMAC-SHA256 of words as UTF-8: 32 bytes. */
export const pbkdf2 = (words, saltHex, rounds) => pbkdf2Sync(Buffer.from(words, "utf8"), bytes(saltHex), rounds, 32, "sha256").toString("hex");

/** HKDF-SHA256 with no salt: 32 bytes for the purpose that `info` names. */
export const hkdf = (keyHex, info) => Buffer.from(hkdfSync("sha256", bytes(keyHex), new Uint8Array(0), info, 32)).toString("hex");

export const sha256 = (hex) => createHash("sha256").update(bytes(hex)).digest("hex");

/** The public half of a P-256 key, as 04, x, y. */
export function publicOf(privateHex) {
  const pair = createECDH("prime256v1");
  pair.setPrivateKey(bytes(privateHex));
  return pair.getPublicKey("hex");
}

/** lean/Mvault/SelfTest.lean, as it is written. */
export const selftestSource = () => readFileSync(new URL("../../lean/Mvault/SelfTest.lean", import.meta.url), "utf8");
