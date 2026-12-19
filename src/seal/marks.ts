// Scrambled marks, for recognising what comes again. They are made with MARK_SECRET, which is in the Worker's secrets
// and never in D1 or R2: whoever copies the stored data cannot test a guess against them (SEAL-05).

export class NotConfigured extends Error {
  constructor() {
    super("not-configured");
  }
}

export interface Marker {
  /** A message's id: the same for every copy of the same message. */
  message(identity: Uint8Array): Promise<string>;
  /** What a copy of a sent message is recognised by, when it comes back. */
  echo(echo: Uint8Array): Promise<string>;
  /** What a Message-ID is recognised by. */
  claim(messageId: string): Promise<string>;
  /** What a sender is recognised by, or a whole domain of them (`@domain`). */
  sender(sender: string): Promise<string>;
  /** What an invitation's event is recognised by, in its later versions. */
  event(uid: string): Promise<string>;
}

export async function marker(secret: string | undefined): Promise<Marker> {
  // Refusing is the only safe answer: an empty secret would make marks that anyone can compute.
  if (!secret || secret.length < 32) throw new NotConfigured();
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mark = async (purpose: string, bytes: Uint8Array): Promise<string> => {
    const head = new TextEncoder().encode(`${purpose}\n`);
    const all = new Uint8Array(head.length + bytes.length);
    all.set(head);
    all.set(bytes, head.length);
    const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, all));
    return [...mac.subarray(0, 16)].map((b) => b.toString(16).padStart(2, "0")).join("");
  };
  return { message: (identity) => mark("message", identity), sender: (s) => mark("sender", new TextEncoder().encode(s)), echo: (bytes) => mark("echo", bytes), claim: (id) => mark("claim", new TextEncoder().encode(id)), event: (uid) => mark("event", new TextEncoder().encode(uid)) };
}
