import { came } from "./health";
import { send } from "./notify/apple";
import { learn } from "./sort/senders";
import { ingest, type Stores } from "./store/ingest";

/** The largest message that is taken (docs/SPEC.md, Limits). */
export const LARGEST = 25 * 1024 * 1024;

/** One arriving message. It is either stored when this returns, or this throws and the sender's server is told that
    it was not taken (RTE-02). Nothing about it is logged (SEAL-07). */
export async function receive(message: ForwardableEmailMessage, env: Stores, now: number, after: (work: Promise<unknown>) => void): Promise<void> {
  if (message.rawSize > LARGEST) {
    message.setReject("552 5.3.4 This message is larger than 25 MiB.");
    return;
  }
  const raw = new Uint8Array(await new Response(message.raw).arrayBuffer());
  if (raw.length !== message.rawSize) throw new Error("cut-short");
  try {
    const { kept } = await ingest(env, { raw, address: message.to, folder: "in", at: now });
    console.log(JSON.stringify({ event: "arrived", kept }));
    // The sender's server does not wait for Apple (HLT-06).
    if (kept === "new") after(send(env, now));
    after(learn(env.DB, [message.to]).run().catch(() => {}));
    after(came(env.DB, kept === "new" || kept === "later" ? "direct" : "again", now));
  } catch {
    console.log(JSON.stringify({ event: "not-stored" }));
    after(came(env.DB, "failed", now));
    // Its own text stays here: an error can quote what was being written.
    throw new Error("not-stored");
  }
}
