import { describe, expect, it } from "vitest";
import { AES_128_OF_THE_VECTORS, SEAL_OVERHEAD, importPublicKey, seal } from "../../src/seal/hpke";
import fixture from "../fixtures/hpke-worker.json";

const hex = (s: string) => Uint8Array.from(s.replace(/\s/g, "").match(/../g) ?? [], (x) => parseInt(x, 16));
const shown = (b: Uint8Array) => [...b].map((x) => x.toString(16).padStart(2, "0")).join("");
const b64u = (b: Uint8Array) => btoa(String.fromCharCode(...b)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=/g, "");

// RFC 9180, appendix A.3.1 and A.3.1.1, sequence number 0
const V = {
  info: "4f6465206f6e2061204772656369616e2055726e",
  skEm: "4995788ef4b9d6132b249ce59a77281493eb39af373d236a1fe415cb0c2d7beb",
  pkEm: "04a92719c6195d5085104f469a8b9814d5838ff72b60501e2c4466e5e67b325ac98536d7b61a1af4b78e5b7f951c0900be863c403ce65c9bfcb9382657222d18c4",
  pkRm: "04fe8c19ce0905191ebc298a9245792531f26f0cece2460639e8bc39cb7f706a826a779b4cf969b8a0e539c7f62fb3d30ad6aa8f80e30f1d128aafd68a2ce72ea0",
  pt: "4265617574792069732074727574682c20747275746820626561757479",
  aad: "436f756e742d30",
  ct: "5ad590bb8baa577f8619db35a36311226a896e7342a6d836d8b7bcd2f20b6c7f9076ac232e3ab2523f39513434",
};

async function ephemeral(): Promise<CryptoKeyPair> {
  const pub = hex(V.pkEm);
  const jwk = { kty: "EC", crv: "P-256", x: b64u(pub.slice(1, 33)), y: b64u(pub.slice(33)), d: b64u(hex(V.skEm)) };
  const ecdh = { name: "ECDH", namedCurve: "P-256" };
  return {
    privateKey: await crypto.subtle.importKey("jwk", jwk, ecdh, true, ["deriveBits"]),
    publicKey: await importPublicKey(pub),
  };
}

describe("HPKE in the Worker", () => {
  it("seals as RFC 9180's published vector for this curve says", async () => {
    const got = await seal(await importPublicKey(hex(V.pkRm)), hex(V.info), hex(V.aad), hex(V.pt), {
      ephemeral: await ephemeral(),
      aead: AES_128_OF_THE_VECTORS,
    });
    expect(shown(got)).toBe(V.pkEm + V.ct);
  });

  it("seals in the vault's suite what CryptoKit's test opens (libs/cryptokit, \"what the Worker sealed\")", async () => {
    const got = await seal(await importPublicKey(hex(V.pkRm)), hex(V.info), hex(V.aad), hex(V.pt), { ephemeral: await ephemeral() });
    expect(shown(got)).toBe(fixture.sealed);
  });

  it("uses a new ephemeral key each time, and adds 81 bytes", async () => {
    const to = await importPublicKey(hex(V.pkRm));
    const [a, b] = await Promise.all([seal(to, hex(V.info), hex(V.aad), hex(V.pt)), seal(to, hex(V.info), hex(V.aad), hex(V.pt))]);
    expect(a.length).toBe(hex(V.pt).length + SEAL_OVERHEAD);
    expect(shown(a!.slice(0, 65))).not.toBe(shown(b!.slice(0, 65)));
    expect((await seal(to, hex(V.info), hex(V.aad), new Uint8Array(0))).length).toBe(SEAL_OVERHEAD);
  });

  it("takes no key that is not a point of the curve", async () => {
    await expect(importPublicKey(new Uint8Array(65))).rejects.toThrow();
    const off = hex(V.pkRm);
    off[40]! ^= 1;
    await expect(importPublicKey(off)).rejects.toThrow();
    await expect(importPublicKey(hex(V.pkRm).slice(0, 64))).rejects.toThrow();
  });
});
