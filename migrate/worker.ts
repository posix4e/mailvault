// The vault's own code for working out a message and sealing it, in a workerd on the owner's Mac (migrate/import.mjs). Nobody
// but that program asks it, over a socket of this Mac's. What goes in is a message in the clear; what comes out is sealed.
import { importPublicKey } from "../src/seal/hpke";
import { sealObject, type Epoch, type Part } from "../src/seal/item";
import { marker } from "../src/seal/marks";
import { fromBase64, know, partsOf, rowOf } from "../src/store/ingest";

interface Asked {
  what: "message" | "piece" | "gone";
  epoch: { epoch: number; public: string };
  at: number;
  folder: "in" | "sent";
  addresses: string[];
  missing?: number;
  expires: number | null;
  /** Its search words alone: the rest is at the vault already. */
  cardOnly?: boolean;
  gmail: boolean;
  id: string;
  messageId: string | null;
}

async function whole(to: Epoch, id: string, parts: Part[]): Promise<Uint8Array> {
  const o = await sealObject(to, id, parts);
  const out = new Uint8Array(o.length);
  let at = 0;
  for await (const piece of o.pieces) {
    out.set(piece, at);
    at += piece.length;
  }
  return out;
}

/** Four bytes with the length of the note, the note, then the sealed object. */
function answer(note: object, object: Uint8Array = new Uint8Array(0)): Response {
  const j = new TextEncoder().encode(JSON.stringify(note));
  const out = new Uint8Array(4 + j.length + object.length);
  new DataView(out.buffer).setUint32(0, j.length);
  out.set(j, 4);
  out.set(object, 4 + j.length);
  return new Response(out);
}

export default {
  async fetch(request: Request, env: { MARK_SECRET: string }): Promise<Response> {
    const q = JSON.parse(decodeURIComponent(request.headers.get("x-asked")!)) as Asked;
    const marks = await marker(env.MARK_SECRET);
    if (q.what === "gone") {
      // What left v1 has no words any more: its own mark is made from its id there, so it is the same each time.
      return answer({ id: await marks.message(new TextEncoder().encode(`left v1\n${q.id}`)), claim: q.messageId ? await marks.claim(q.messageId) : null });
    }
    const to: Epoch = { epoch: q.epoch.epoch, key: await importPublicKey(fromBase64(q.epoch.public)) };
    const bytes = new Uint8Array(await request.arrayBuffer());
    if (q.what === "piece") {
      const packed = new Uint8Array(await new Response(new Blob([bytes]).stream().pipeThrough(new CompressionStream("deflate-raw"))).arrayBuffer());
      return answer({ plain: bytes.length }, await whole(to, q.id, [{ name: "cards", type: "deflate-raw", bytes: packed }]));
    }
    const k = await know(marks, bytes, q.missing);
    const card = JSON.stringify({ id: k.id, at: q.at, ...(q.folder === "sent" ? { o: 1 } : {}), ...k.derived.card });
    if (q.cardOnly) return answer({ id: k.id, card });
    const row = await rowOf(marks, to, k, { raw: bytes, address: "", folder: q.folder, at: q.at, missing: q.missing, ...(q.gmail ? { fetched: true as const } : {}) }, q.addresses, q.expires);
    return answer({ row, card }, await whole(to, k.id, partsOf(k, bytes)));
  },
};
