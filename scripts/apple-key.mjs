// Whether Apple takes a key for this app's notifications: `node scripts/apple-key.mjs FILE KEYID` says ok, refused or
// unreached. It asks to notify a device that does not exist: with a good key Apple complains of the device, with another
// one of the key. Nobody is notified.
import { createPrivateKey, sign } from "node:crypto";
import { readFileSync } from "node:fs";
import { connect } from "node:http2";

const TEAM = "YOUR_APPLE_TEAM_ID";
const TOPIC = "com.example.mailvault";
const url64 = (x) => Buffer.from(x).toString("base64url");

/** What an answer says of the key. */
export const verdict = (status, reason) => (status === 403 ? "refused" : status === 400 && /^(BadDeviceToken|DeviceTokenNotForTopic)$/.test(reason) ? "ok" : status === 200 || status === 410 ? "ok" : "unreached");

export function token(pem, id, now = Date.now()) {
  const said = `${url64(JSON.stringify({ alg: "ES256", kid: id }))}.${url64(JSON.stringify({ iss: TEAM, iat: Math.floor(now / 1000) }))}`;
  return `${said}.${sign("sha256", Buffer.from(said), { key: createPrivateKey(pem), dsaEncoding: "ieee-p1363" }).toString("base64url")}`;
}

async function ask(pem, id) {
  let bearer;
  try {
    bearer = token(pem, id);
  } catch {
    return "refused";
  }
  return new Promise((done) => {
    const c = connect("https://api.push.apple.com");
    const stop = (v) => (c.close(), done(v));
    c.on("error", () => stop("unreached"));
    c.setTimeout(15_000, () => stop("unreached"));
    const r = c.request({ ":method": "POST", ":path": `/3/device/${"0".repeat(64)}`, authorization: `bearer ${bearer}`, "apns-topic": TOPIC, "apns-push-type": "alert" });
    let status = 0;
    let body = "";
    r.on("response", (h) => (status = h[":status"])).on("data", (d) => (body += d)).on("error", () => stop("unreached"));
    r.on("end", () => {
      let reason = "";
      try { reason = JSON.parse(body).reason ?? ""; } catch {}
      stop(verdict(status, reason));
    });
    r.end('{"aps":{"alert":"New mail"}}');
  });
}

if (process.argv[1]?.endsWith("apple-key.mjs")) console.log(await ask(readFileSync(process.argv[2], "utf8"), process.argv[3] ?? ""));
