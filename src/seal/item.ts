// What is sealed as what. A sealed thing opens only as the item it was made for: its kind, its id and the epoch of the
// key are authenticated beside it, and whoever opens it must say the same (SEAL-04).
import { concat, seal, SEAL_OVERHEAD } from "./hpke";

const utf8 = (s: string) => new TextEncoder().encode(s);
export const INFO = utf8("MailVault 3");

export type Kind = "envelope" | "object" | "card" | "sender";

/** The key mail is sealed to now. */
export interface Epoch {
  epoch: number;
  key: CryptoKey;
}

export const boundTo = (kind: Kind, id: string, epoch: number): Uint8Array => utf8(`${kind}\n${id}\n${epoch}`);

export const sealItem = (to: Epoch, kind: Kind, id: string, plain: Uint8Array): Promise<Uint8Array<ArrayBuffer>> =>
  seal(to.key, INFO, boundTo(kind, id, to.epoch), plain);

// A stored object: one for each message, so that keeping one and erasing one are each a single step.
//
//   "MV3\x01"   4 bytes
//   epoch       4, big-endian
//   first       4, the sealed length of part 0
//   key       113, a content key of 32 bytes made for this object, sealed as ("object", id, epoch)
//   part 0, part 1, ...
//
// A part is AES-256-GCM under the content key in pieces of 1 MiB, each with its tag of 16. A piece's nonce is its
// part, its place in the part, and whether it is the part's last, four bytes each: pieces that were reordered, moved
// to another part or cut off do not open. The twelve bytes before the key are authenticated with every piece.
//
// Part 0 is JSON, `{"parts": [{"name", "type", "bytes"}]}`, naming the parts after it, so a device can fetch one
// attachment by its range and leave the others.

export const MAGIC = new Uint8Array([0x4d, 0x56, 0x33, 0x01]);
export const PIECE = 1024 * 1024;
const TAG = 16;
export const HEAD = 12 + 32 + SEAL_OVERHEAD;

export interface Part {
  name: string;
  type: string;
  bytes: Uint8Array;
}

/** A part's length once sealed. An empty part is one empty piece, so that its absence shows. */
export const sealedLength = (bytes: number): number => bytes + TAG * Math.max(1, Math.ceil(bytes / PIECE));

export interface SealedObject {
  length: number;
  /** Seals a piece at a time, so that a large message is not in memory twice. */
  pieces: AsyncGenerator<Uint8Array<ArrayBuffer>>;
}

export async function sealObject(to: Epoch, id: string, parts: Part[]): Promise<SealedObject> {
  const table = utf8(JSON.stringify({ parts: parts.map((p) => ({ name: p.name, type: p.type, bytes: p.bytes.length })) }));
  const all = [table, ...parts.map((p) => p.bytes)];
  const head = new Uint8Array(12);
  head.set(MAGIC);
  const view = new DataView(head.buffer);
  view.setUint32(4, to.epoch);
  view.setUint32(8, sealedLength(table.length));

  const raw = crypto.getRandomValues(new Uint8Array(32));
  const lockedKey = await sealItem(to, "object", id, raw);
  const key = await crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt"]);

  async function* pieces() {
    yield concat(head, lockedKey);
    for (const [part, bytes] of all.entries()) {
      const count = Math.max(1, Math.ceil(bytes.length / PIECE));
      for (let i = 0; i < count; i++) {
        const piece = bytes.subarray(i * PIECE, (i + 1) * PIECE) as Uint8Array<ArrayBuffer>;
        yield new Uint8Array(
          await crypto.subtle.encrypt({ name: "AES-GCM", iv: pieceNonce(part, i, i === count - 1), additionalData: head }, key, piece),
        );
      }
    }
  }
  return { length: HEAD + all.reduce((n, b) => n + sealedLength(b.length), 0), pieces: pieces() };
}

export function pieceNonce(part: number, piece: number, last: boolean): Uint8Array<ArrayBuffer> {
  const iv = new Uint8Array(12);
  const view = new DataView(iv.buffer);
  view.setUint32(0, part);
  view.setUint32(4, piece);
  view.setUint32(8, last ? 1 : 0);
  return iv;
}
