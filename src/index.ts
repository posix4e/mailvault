import { api, json } from "./api";
import { receive } from "./receive";
import { tick } from "./jobs/tick";
import { accessConfig, verifyAssertion, type KeyLoader } from "./access";

/** The Worker, with the source of Access's keys as a parameter so a test can stand in for Access. */
export function makeWorker(loadKeys?: KeyLoader): ExportedHandler<Env> {
  return {
    async fetch(request, env, ctx): Promise<Response> {
      const url = new URL(request.url);

      // The one route that needs no identity. It says which Worker answered and nothing else.
      if (url.pathname === "/health") {
        return json({ worker: `mailvault-${env.ENVIRONMENT}`, v: 3 });
      }

      const verdict = await verifyAssertion(
        request.headers.get("Cf-Access-Jwt-Assertion"),
        accessConfig(env),
        loadKeys,
      );
      if (!verdict.ok) {
        // The reason is for the owner's log alone: whoever is refused learns only that a vault answers here (KEY-14).
        // 401 is a sign-in that is missing or has run out, 403 one that is not on the list.
        console.log(JSON.stringify({ event: "refused", why: verdict.why }));
        return json({ ok: false, error: "refused" }, verdict.why === "not-allowed" ? 403 : 401);
      }

      return api(request, url, env, verdict.who, Date.now(), (work) => ctx.waitUntil(work()));
    },

    email: (message, env, ctx) => receive(message, env, Date.now(), (work) => ctx.waitUntil(work)),

    scheduled: (event, env) => tick(env, event.scheduledTime),
  };
}

export default makeWorker();
