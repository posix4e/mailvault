// Which devices are told of new mail, and where (NTF-01, NTF-03). A device says so itself, each time it is opened: Apple
// may give it another token at any time.

/** Apple fixes no length: a phone's is 32 bytes today, a simulator's 80. */
const TOKEN = /^(?:[0-9a-f]{2}){16,100}$/;

/** `token` null: no more. */
export async function tell(db: D1Database, holder: string, body: Record<string, unknown>, now: number): Promise<{ ok: true } | { ok: false; error: string }> {
  if (body.token === null) {
    await db.batch([db.prepare("DELETE FROM notified WHERE holder = ?1").bind(holder), db.prepare("DELETE FROM notices WHERE holder = ?1").bind(holder)]);
    return { ok: true };
  }
  if (typeof body.token !== "string" || !TOKEN.test(body.token) || (body.gateway !== "development" && body.gateway !== "production")) {
    return { ok: false, error: "bad-request" };
  }
  const [, put] = await db.batch([
    db.prepare("DELETE FROM notified WHERE token = ?1 AND holder <> ?2").bind(body.token, holder),
    // Looked at again here: a device shut out meanwhile is not told. `mvault`, with the passphrase, is no device.
    db
      .prepare(
        `INSERT INTO notified (holder, token, gateway, at) SELECT id, ?2, ?3, ?4 FROM holders WHERE id = ?1 AND kind = 'device' AND revoked_at IS NULL
         ON CONFLICT (holder) DO UPDATE SET token = excluded.token, gateway = excluded.gateway, at = excluded.at`,
      )
      .bind(holder, body.token, body.gateway, now),
  ]);
  return (put!.meta.changes ?? 0) > 0 ? { ok: true } : { ok: false, error: "not-allowed" };
}
