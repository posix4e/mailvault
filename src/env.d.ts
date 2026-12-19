// Secrets, which `wrangler types` does not know of. Set with `wrangler secret put`.
interface Env {
  /** At least 32 characters. What makes the marks in docs/VAULT.md. Losing it means a message that comes again is
      stored again; changing it means the same. */
  MARK_SECRET?: string;
  /** The key Apple signs notices in by (a .p8 file's text), and its id. */
  APNS_KEY_P8?: string;
  APNS_KEY_ID?: string;
  /** At least 32 characters: what the Gmail accounts' credentials are sealed under (src/gmail/accounts.ts). Losing or
      changing it means connecting each account again; nothing else is lost. */
  GMAIL_SECRET?: string;
}
