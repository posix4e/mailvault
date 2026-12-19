// A stand-in for Google: its token endpoint and the few Gmail calls the vault makes, with mailboxes that mail can be
// delivered to, and answers that can be made to fail, come late, or be lost after the work is done.
import type { Ask } from "../../src/gmail/google";

export const CLIENT = ["123456789012", "abcdefghijklmnop"].join("-") + ".apps." + "googleusercontent.com";
export const SECRET = ["GOCSPX", "client-secret-for-tests-only"].join("-");
export const REDIRECT = "http://127.0.0.1:53682/";
export const VERIFIER = "v".repeat(43);

interface Message {
  raw: Uint8Array;
  labels: string[];
  at: number;
  size: number;
}
interface Box {
  history: number;
  /** History before this is gone, as Gmail forgets it after about a week. */
  oldest: number;
  records: { id: number; gid: string; labels: string[] }[];
  messages: Map<string, Message>;
}
type Fault = "500" | "429" | "403-rate" | "403-scope" | "drop" | "lose" | "invalid_grant" | "late";

export interface Asked {
  method: string;
  url: string;
  body: string;
  /** One call carried in a batch, which is itself asked as well. */
  part?: true;
}

export const BATCH = "https://gmail.googleapis.com/batch/gmail/v1";

const b64url = (b: Uint8Array) => {
  let s = "";
  for (let i = 0; i < b.length; i += 0x8000) s += String.fromCharCode(...b.subarray(i, i + 0x8000));
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=/g, "");
};
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

export class Google {
  boxes = new Map<string, Box>();
  codes = new Map<string, { account: string; verifier: string; redirect: string; scope: string }>();
  grants = new Map<string, { account: string; revoked: boolean }>();
  tokens = new Map<string, string>();
  asked: Asked[] = [];
  faults: { match: RegExp; how: Fault; times: number }[] = [];
  pageSize = 500;
  private n = 0;

  box(account: string): Box {
    let b = this.boxes.get(account);
    if (!b) this.boxes.set(account, (b = { history: 1000, oldest: 0, records: [], messages: new Map() }));
    return b;
  }

  /** A sign-in finished in a browser: the code that Google gives back. */
  code(account: string, o: { verifier?: string; redirect?: string; scope?: string } = {}): string {
    const code = `4/code-${++this.n}`;
    this.codes.set(code, { account, verifier: o.verifier ?? VERIFIER, redirect: o.redirect ?? REDIRECT, scope: o.scope ?? "https://www.googleapis.com/auth/gmail.modify" });
    this.box(account);
    return code;
  }

  deliver(account: string, raw: Uint8Array, labels: string[] = ["INBOX", "UNREAD"], at = Date.UTC(2026, 11, 16, 12), size?: number): string {
    const b = this.box(account);
    const gid = `g${(++this.n).toString(16).padStart(15, "0")}`;
    b.messages.set(gid, { raw, labels: [...labels], at, size: size ?? raw.length });
    b.records.push({ id: ++b.history, gid, labels: [...labels] });
    return gid;
  }

  /** The history before now is forgotten, as after a week without asking. */
  forget(account: string): void {
    const b = this.box(account);
    b.oldest = b.history;
  }

  refuse(account: string): void {
    for (const g of this.grants.values()) if (g.account === account) g.revoked = true;
  }

  fail(match: RegExp, how: Fault, times = 1): void {
    this.faults.push({ match, how, times });
  }

  labels(account: string, gid: string): string[] {
    return this.box(account).messages.get(gid)!.labels;
  }

  /** Requests that change something in Gmail, as opposed to reading it or asking for a token. A batch is not one: the
      calls it carries are each counted. */
  changes(): Asked[] {
    return this.asked.filter((a) => !(a.method === "GET" || a.url === BATCH || a.url.startsWith("https://oauth2.googleapis.com/")));
  }

  /** The messages each change was asked for, in order, as `how gid`: `modify`, `trash` or `untrash`. */
  changed(): string[] {
    return this.changes().flatMap((a) => {
      if (a.url.endsWith("/messages/batchModify")) return (JSON.parse(a.body) as { ids: string[] }).ids.map((gid) => `modify ${gid}`);
      const one = /\/messages\/([^/]+)\/(modify|trash|untrash)$/.exec(a.url);
      return one ? [`${one[2]} ${decodeURIComponent(one[1]!)}`] : [];
    });
  }

  /** Batches asked, each as the number of calls it carried. */
  batches(): number[] {
    return this.asked.filter((a) => a.url === BATCH).map((a) => (a.body.match(/Content-Type: application\/http/g) ?? []).length);
  }

  ask: Ask = async (url, init) => {
    const method = init.method ?? "GET";
    const body = typeof init.body === "string" ? init.body : "";
    this.asked.push({ method, url, body });
    const fault = await this.fault(method, url, body, init);
    if (fault) return fault;
    if (url === BATCH && method === "POST") return this.batch(body, init);
    return this.answer(method, url, body, init);
  };

  /** The fault asked for, if one matches. A batch's calls each meet the faults on their own. */
  private async fault(method: string, url: string, body: string, init: RequestInit): Promise<Response | null> {
    const f = this.faults.find((x) => x.match.test(`${method} ${url}`) && x.times > 0);
    if (f) {
      f.times--;
      if (f.how === "drop") throw new TypeError("network connection lost");
      if (f.how === "500") return json({ error: { code: 500, message: "owner@gmail.example backend error" } }, 500);
      if (f.how === "429") return json({ error: { code: 429 } }, 429);
      if (f.how === "403-rate") return json({ error: { code: 403, errors: [{ reason: "userRateLimitExceeded" }] } }, 403);
      if (f.how === "403-scope") return json({ error: { code: 403, errors: [{ reason: "insufficientPermissions" }] } }, 403);
      if (f.how === "invalid_grant") return json({ error: "invalid_grant", error_description: "Token has been expired or revoked." }, 400);
      if (f.how === "lose") {
        await this.answer(method, url, body, init);
        throw new TypeError("network connection lost");
      }
      if (f.how === "late") {
        const r = await this.answer(method, url, body, init);
        await new Promise((ok) => setTimeout(ok, 5));
        return r;
      }
    }
    return null;
  }

  /** Gmail's HTTP batch: each call carried is answered alone, in a part of its own, and may fail alone. */
  private async batch(body: string, init: RequestInit): Promise<Response> {
    const h = new Headers(init.headers);
    const b = /boundary=(.+)$/.exec(h.get("content-type") ?? "")?.[1];
    if (!b) return json({ error: { code: 400 } }, 400);
    const calls = body.split(`--${b}`).slice(1, -1);
    if (calls.length > 100) return json({ error: { code: 400, message: "too many calls" } }, 400);
    const out = "batch_answer";
    let text = "";
    for (const c of calls) {
      const id = /Content-ID: <([^>]+)>/.exec(c)![1]!;
      const [method, path] = /\r\n\r\n(GET|POST) (\S+)/.exec(c)!.slice(1) as [string, string];
      const url = `https://gmail.googleapis.com${path}`;
      this.asked.push({ method, url, body: "", part: true });
      let r: Response;
      try {
        r = (await this.fault(method, url, "", init)) ?? (await this.answer(method, url, "", init));
      } catch {
        r = json({ error: { code: 500 } }, 500);
      }
      text += `--${out}\r\nContent-Type: application/http\r\nContent-ID: <response-${id}>\r\n\r\nHTTP/1.1 ${r.status} ${r.status === 200 ? "OK" : "Error"}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n${await r.text()}\r\n`;
    }
    return new Response(`${text}--${out}--\r\n`, { headers: { "content-type": `multipart/mixed; boundary=${out}` } });
  }

  private async answer(method: string, url: string, body: string, init: RequestInit): Promise<Response> {
    const u = new URL(url);
    if (u.origin === "https://oauth2.googleapis.com") return this.oauth(u.pathname, new URLSearchParams(body));
    if (url.startsWith("https://gmail.googleapis.com/upload/gmail/v1/users/me/messages/send?uploadType=multipart")) return this.take(init);
    if (!url.startsWith("https://gmail.googleapis.com/gmail/v1/users/me/")) return json({ error: "not here" }, 404);
    const auth = new Headers(init.headers).get("authorization") ?? "";
    const account = this.tokens.get(auth.replace(/^Bearer /, ""));
    if (!account || this.grantOf(account)?.revoked) return json({ error: { code: 401 } }, 401);
    const b = this.box(account);
    const path = u.pathname.replace("/gmail/v1/users/me", "");
    const q = u.searchParams;
    if (method === "GET" && path === "/profile") return json({ emailAddress: account.replace(/^./, (c) => c.toUpperCase()), historyId: String(b.history) });
    if (method === "GET" && path === "/history") {
      const start = Number(q.get("startHistoryId"));
      if (start < b.oldest) return json({ error: { code: 404, message: "Requested entity was not found." } }, 404);
      const from = Number(q.get("pageToken") ?? 0);
      const all = b.records.filter((r) => r.id > start);
      const page = all.slice(from, from + this.pageSize);
      return json({
        history: page.map((r) => ({ id: String(r.id), messagesAdded: [{ message: { id: r.gid, labelIds: r.labels } }] })),
        historyId: String(b.history),
        ...(from + this.pageSize < all.length ? { nextPageToken: String(from + this.pageSize) } : {}),
      });
    }
    if (method === "GET" && path === "/messages") {
      const after = Number(/after:(\d+)/.exec(q.get("q") ?? "")?.[1] ?? 0) * 1000;
      const from = Number(q.get("pageToken") ?? 0);
      const all = [...b.messages].filter(([, m]) => m.at >= after && (q.get("includeSpamTrash") === "true" || !m.labels.some((l) => l === "SPAM" || l === "TRASH"))).reverse();
      const page = all.slice(from, from + this.pageSize);
      return json({ messages: page.map(([id]) => ({ id, threadId: id })), ...(from + this.pageSize < all.length ? { nextPageToken: String(from + this.pageSize) } : {}) });
    }
    const relabel = (m: Message, add: string[], remove: string[]) => {
      m.labels = [...new Set([...m.labels.filter((l) => !remove.includes(l)), ...add])];
    };
    if (method === "POST" && path === "/messages/batchModify") {
      // Gmail refuses the whole call for an id it does not have; the vault then asks one at a time.
      const change = JSON.parse(body) as { ids: string[]; addLabelIds: string[]; removeLabelIds: string[] };
      if (change.ids.length > 1000) return json({ error: { code: 400 } }, 400);
      if (change.ids.some((id) => !b.messages.has(id))) return json({ error: { code: 400, message: "Invalid id value" } }, 400);
      for (const id of change.ids) relabel(b.messages.get(id)!, change.addLabelIds, change.removeLabelIds);
      return new Response(null, { status: 204 });
    }
    const one = /^\/messages\/([^/]+)(\/modify|\/trash|\/untrash)?$/.exec(path);
    const m = one ? b.messages.get(decodeURIComponent(one[1]!)) : undefined;
    if (one && !m) return json({ error: { code: 404 } }, 404);
    if (one && m && method === "POST" && one[2] === "/modify") {
      const change = JSON.parse(body) as { addLabelIds: string[]; removeLabelIds: string[] };
      relabel(m, change.addLabelIds, change.removeLabelIds);
      return json({ id: one[1], labelIds: m.labels });
    }
    // In the Trash a message is in no inbox; out of it, it is where its other labels say.
    if (one && m && method === "POST" && one[2] === "/trash") relabel(m, ["TRASH"], ["INBOX"]);
    if (one && m && method === "POST" && one[2] === "/untrash") relabel(m, [], ["TRASH"]);
    if (one && m && method === "POST" && one[2]) return json({ id: one[1], labelIds: m.labels });
    if (one && m && method === "GET") {
      const format = q.get("format");
      if (format === "minimal") return json({ id: one[1], threadId: `t-${one[1]}`, labelIds: m.labels, sizeEstimate: m.size, internalDate: String(m.at) });
      if (format === "raw") return new Response(`{\n  "raw": "${b64url(m.raw)}"\n}`, { headers: { "content-type": "application/json" } });
      if (format === "metadata") {
        const head = new TextDecoder().decode(m.raw).split("\r\n\r\n")[0]!.split("\r\n");
        return json({ payload: { headers: head.map((l) => ({ name: l.slice(0, l.indexOf(":")), value: l.slice(l.indexOf(":") + 1).trim() })) } });
      }
    }
    return json({ error: "not here" }, 404);
  }

  /** What was sent, with the conversation it was put in. The sender's own copy is in Sent, and history tells of it. */
  sent: { account: string; raw: Uint8Array; thread: string | null }[] = [];
  private async take(init: RequestInit): Promise<Response> {
    const h = new Headers(init.headers);
    const account = this.tokens.get((h.get("authorization") ?? "").replace(/^Bearer /, ""));
    if (!account || this.grantOf(account)?.revoked) return json({ error: { code: 401 } }, 401);
    const b = /boundary=(.+)$/.exec(h.get("content-type") ?? "")![1]!;
    const body = new TextDecoder("latin1").decode(await new Response(init.body).arrayBuffer());
    const parts = body.split(`--${b}`).slice(1, -1).map((p) => p.slice(2, -2));
    const at = (p: string) => p.slice(p.indexOf("\r\n\r\n") + 4);
    const raw = Uint8Array.from(at(parts[1]!), (c) => c.charCodeAt(0));
    this.sent.push({ account, raw, thread: (JSON.parse(at(parts[0]!)) as { threadId?: string }).threadId ?? null });
    return json({ id: this.deliver(account, raw, ["SENT"]) });
  }

  private grantOf(account: string) {
    return [...this.grants.values()].filter((g) => g.account === account).at(-1);
  }

  private oauth(path: string, f: URLSearchParams): Response {
    if (path === "/revoke") {
      const g = this.grants.get(f.get("token") ?? "");
      if (!g) return json({ error: "invalid_token" }, 400);
      g.revoked = true;
      return json({});
    }
    if (f.get("client_id") !== CLIENT || f.get("client_secret") !== SECRET) return json({ error: "invalid_client" }, 401);
    if (f.get("grant_type") === "authorization_code") {
      const c = this.codes.get(f.get("code") ?? "");
      if (!c || c.verifier !== f.get("code_verifier") || c.redirect !== f.get("redirect_uri")) return json({ error: "invalid_grant" }, 400);
      this.codes.delete(f.get("code")!);
      const refresh = `1//refresh-${++this.n}-for-tests`;
      this.grants.set(refresh, { account: c.account, revoked: false });
      return json({ access_token: this.access(c.account), refresh_token: refresh, scope: c.scope, expires_in: 3599, token_type: "Bearer" });
    }
    if (f.get("grant_type") === "refresh_token") {
      const g = this.grants.get(f.get("refresh_token") ?? "");
      if (!g || g.revoked) return json({ error: "invalid_grant", error_description: "Token has been expired or revoked." }, 400);
      return json({ access_token: this.access(g.account), expires_in: 3599, token_type: "Bearer" });
    }
    return json({ error: "unsupported_grant_type" }, 400);
  }

  private access(account: string): string {
    const t = `ya29.access-${++this.n}`;
    this.tokens.set(t, account);
    return t;
  }
}
