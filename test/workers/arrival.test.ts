// Mail that fails its sender's own checks is in Junk as it arrives, before any device judges it (JUNK-11).
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { ingest } from "../../src/store/ingest";
import { setUpVault, type Set } from "../support/client";
import { empty, stores, T0 } from "../support/vault";

let v: Set;
beforeEach(async () => {
  await empty();
  v = await setUpVault();
  await env.DB.prepare("INSERT OR IGNORE INTO owned (name, kind) VALUES ('mine.example', 'domain')").run();
  await env.DB.prepare("INSERT INTO notified (holder, token, gateway, at) VALUES (?1, 't', 'production', 1)").bind(v.phone.id).run();
});

const bytes = (...lines: string[]) => new TextEncoder().encode(lines.join("\r\n"));
const mail = (from: string, auth: string, id: string) =>
  bytes(`Authentication-Results: ${auth}`, `From: ${from}`, "To: owner@mine.example", "Subject: Your account", `Message-ID: <${id}@x>`, "", "Sign in now.");
const row = async (id: string) => env.DB.prepare("SELECT junk FROM messages WHERE id = ?1").bind(id).first<{ junk: string | null }>();
const told = async (id: string) => (await env.DB.prepare("SELECT 1 FROM notices WHERE msg = ?1").bind(id).all()).results.length > 0;

describe("mail that fails its sender's own checks [JUNK-11]", () => {
  it("is in Junk as it comes, with no notice, when DMARC fails and the sender asks for refusal", async () => {
    const { id } = await ingest(stores, { raw: mail("PayPal <service@paypa1.example>", "mx.cloudflare.net; spf=fail smtp.mailfrom=paypa1.example; dmarc=fail policy.dmarc=reject header.from=paypa1.example", "a"), address: "owner@mine.example", folder: "in", at: T0 });
    expect(await row(id)).toEqual({ junk: "auth" });
    expect(await told(id)).toBe(false);
  });

  it("and when it claims the owner's own domain with nothing to prove it", async () => {
    const { id } = await ingest(stores, { raw: mail("Boss <ceo@mine.example>", "mx.cloudflare.net; dkim=none; spf=fail smtp.mailfrom=evil.example; dmarc=none", "b"), address: "owner@mine.example", folder: "in", at: T0 });
    expect(await row(id)).toEqual({ junk: "auth" });
  });

  it("mail that passes, or whose sender asks nothing, is in the Inbox and told of", async () => {
    const pass = await ingest(stores, { raw: mail("Bank <statements@bank.example>", "mx.cloudflare.net; dkim=pass header.d=bank.example; dmarc=pass header.from=bank.example", "c"), address: "owner@mine.example", folder: "in", at: T0 });
    const loose = await ingest(stores, { raw: mail("Shop <news@shop.example>", "mx.cloudflare.net; dmarc=fail policy.dmarc=none header.from=shop.example", "d"), address: "owner@mine.example", folder: "in", at: T0 });
    expect([await row(pass.id), await row(loose.id)]).toEqual([{ junk: null }, { junk: null }]);
    expect(await told(pass.id)).toBe(true);
  });

  it("only the receiving server's findings count, and Gmail's own Spam keeps its reason", async () => {
    const written = await ingest(stores, { raw: mail("PayPal <service@paypa1.example>", "mx.google.com; dmarc=fail (p=REJECT) header.from=paypa1.example", "e"), address: "owner@mine.example", folder: "in", at: T0 });
    expect(await row(written.id)).toEqual({ junk: null });
    const gmail = await ingest(stores, { raw: mail("PayPal <service@paypa1.example>", "mx.google.com; dmarc=fail (p=REJECT) header.from=paypa1.example", "f"), address: "owner@mine.example", folder: "in", at: T0, fetched: true, junk: "gmail" });
    expect(await row(gmail.id)).toEqual({ junk: "gmail" });
  });
});
