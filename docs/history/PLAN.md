> Finished plans, kept for their reasons. What holds now is in [SPEC.md](../SPEC.md), [VAULT.md](../VAULT.md) and [APP.md](../APP.md).

# MailVault v3: an app spec, then a rebuild from first principles

## Context

MailVault works, but its foundations were found by trial. Search was rebuilt at least five times. Sync broke because it ran on wall-clock times. Device storage went through two formats and about 15 iCloud changes. Every rule was ported to JS, Swift and Lean. `docs/SPEC.md` (2,467 lines) is generated from tests, so it records what the code does, not what the product should do.

The `v2` branch (Nov 17, stopped after phase 0) planned a rewrite with a server that can read mail. **That premise is now reversed**, so this plan replaces `docs/PLAN.md` on `v2`.

Outcome: a short spec you have approved, a new server, app and CLI built to it, and a switch that cannot lose mail.

**Since 2026-12-17 [REST.md](REST.md) is the newer plan** for phases 4, 5 and the import, and leaves out a calendar, routing, work shared between devices, and assistants' requests to send. Where this file speaks of those, it no longer holds.

**Phases 2 and 3 are under way.** On 2026-12-16 the owner approved [TESTFLIGHT.md](TESTFLIGHT.md), which takes them to a first TestFlight build and moves the import (part of phase 6) right after it. Where the two differ, that file is the newer.

## Your decisions

| Question | Decision |
|---|---|
| Encryption | End to end. Only your devices hold the key. |
| Scope | New server and new app, with migration and cutover. `main` keeps running until then. |
| Spec | Short prose, an ID on every behaviour; journeys and tests cite the IDs. |
| Carried over from v1 | Nothing: new code, formats, keys and stores. Your mail and its marks are data, and do move. |
| Required before switching | Core mail, AI CLI, Gmail drain and mirror, calendar and invitations, boxes, junk, unsubscribe, formatted HTML mail. |
| AI assistants | Can read, draft and do undoable actions when granted. Anything that leaves the vault needs your approval on the phone. |
| Web app | None. |

Defaults I chose; change any of them when reviewing the spec:
- Platform stays Cloudflare (TypeScript Worker, D1, R2), with app and CLI in Lean on LeanNative. LeanNative is a dependency, not v1 code.
- The passphrase stays, but setup generates a strong one, plus a printed recovery kit.
- Drafts are kept in the vault. Expired mail does **not** allow the Gmail purge to remove Gmail's copy.
- **Dropped:** iCloud restore, hosted MCP, server-stored AI verdicts, third-party group inboxes, and unsubscribing through links found in message bodies.
- **After the switch:** Gmail purge, contacts, on-device models, sender names in notifications.

## The spec (phase 1)

One hand-written file, `docs/SPEC.md`, at most 640 lines. Sections: what it is and is not; threat model; words; then behaviours by area; limits; what is dropped and why.

- **IDs:** `SEAL KEY LST SRCH ACT LIFE SEND CAL BOX JUNK UNS GML RTE SET HLT NTF OFF CLI`, as `ACT-02`. Never reused; a dropped entry stays, marked withdrawn.
- **Entry form:** one to three sentences about what a person can observe, and a phase tag. No implementation.
  > **ACT-02** "Done all" shows the count before changing anything. It leaves alone mail marked to read, mail that arrived after the count, and boxed mail. One Undo reverses all of it.
- **Proof:** journeys and tests cite IDs in their titles. `scripts/spec-lint` fails on an unknown ID, or on an uncited entry whose phase is finished. It writes `docs/COVERAGE.md`, so you can see what is unproven.
- **Sources, as a checklist only:** v1's `docs/SPEC.md`, `docs/lean-app.md`, `LeanApp/JOURNEYS_SPEC*.md`, theorem names in `Proofs.lean`, and incidents in `HANDOFF.md`. Each v1 behaviour gets an ID or a line under "dropped".

## Architecture

**Threat model.** Stolen storage reveals only the listed clear fields. Whoever controls the Worker can see *new* mail as it arrives, is sent or is drained, and could tamper with records, but cannot open the archive. The spec says this plainly.

| Part | Design |
|---|---|
| **Sealing** | HPKE (RFC 9180: P-256, HKDF-SHA256, AES-256-GCM), which has published test vectors and native support in WebCrypto's primitives and Apple's CryptoKit. Large objects use a chunked AEAD with the key sealed by HPKE. Record id, kind and key epoch are authenticated. |
| **Keys** | A keyring of epochs. Each device has a key pair of its own, and so do the passphrase and the recovery kit (derived from them): a new epoch is sealed to every one that remains, so any unlocked device can start one without asking for the passphrase. Each device and assistant has its own revocable, scoped credential; the server keeps its hash. Revoking one, replacing the kit, or changing the passphrase starts a new epoch. What it already held stays readable to it. |
| **In the clear** | The clear facts listed in [SPEC.md](../SPEC.md), and nothing else. |
| **Deriving** | One module, `derive/`, parses a message into envelope, body, attachments, events, search card and content fingerprint. Ingest, the Gmail drain and the migration all run this same code in workerd, so results never differ between runtimes. |
| **Ingest** | Route; derive; store the sealed message in R2 (durable point); insert the row. If the insert fails, a `pending/` record is replayed. Bodies are never deleted to undo a failure. A repeat needs both the same Message-ID and the same content. |
| **Sync** | A `changes` table with an increasing `seq`, written in the same D1 batch as the row. A new device loads about 500 recent messages (roughly 2.5 MB) and follows the log. It never downloads the archive. |
| **Device store** | The server's sealed bytes plus clear flags, opened in memory. Nothing is stored unsealed. |
| **Search** | Ingest emits a small sealed card of search terms, stored in R2, not D1 ([SPIKES.md](SPIKES.md)). A Mac in the background merges cards into sealed index segments; without one, a charging phone does a share, so no particular Mac is needed. Phones fetch segments on demand. A bounded search says so. |
| **Two builds** | One codebase, one App Store record: iOS for iPhone and iPad, Mac Catalyst for the Mac. See "What the Mac does" below. |
| **Actions** | One endpoint, idempotent by operation id, with Undo of exactly that operation. Bulk actions count first and are bound to that count. |
| **Background jobs** | One jobs table and runner for Gmail, expiry and cleanup. Every failure is recorded and shown in Health. A Gmail change is queued in the same batch as your mark. |
| **HTML mail** | A LeanNative web view: scripts off, no network, remote images only on request, links shown with their host and opened in the browser. |
| **Calendar** | Events are sealed at ingest. Recurrence and time zones expand on the device. An answer to an invitation is an ordinary send. |
| **Push** | Generic text and an id only. None for boxed or junk mail. |

**AI CLI (`mvault`).** Each assistant gets its own credential with scopes the **server** enforces: `read`, `draft`, `act`, `index`. Output is JSON, with text from mail under `untrusted`. It never follows links and never prints keys. Owner commands (setup, recovery, devices, routing, Gmail) need Touch ID.

**Phone approval.** There is no send scope. An assistant files a request pinned to one draft revision; the phone shows that exact revision, and **the phone sends it** with its own credential after Face ID. Invitation replies and unsubscribes work the same way.

## What the Mac does

Agreed with the owner on 2026-12-15: the Mac and the phone differ. The Mac runs in the background and takes work off the phone, and must not thrash. The spec's area is `WORK`.

**The build.** Mac Catalyst, not the iPad app on a Mac: macOS suspends that one about a minute after its window is hidden, and it cannot start at login. The menu bar icon comes from a small AppKit plug-in inside the app, and needs no helper app and no Swift ([SPIKES.md](SPIKES.md)).

**The scheduler** is one pure Lean function: the state in, the next job or none out. State is what is new, power, heat, what runs, the hour's use and past failures. So these are theorems, not only tests:

- nothing new, no job; on battery or hot, no job; never two jobs at once;
- the wait after a failure never shrinks until a success;
- a merge at least doubles every piece in it, so a message is rewritten at most 14 times on its way to a piece of 10,000.

**The rules of a job.** It names the range it reads before it starts, and that range is new mail or a run of small pieces, never the archive or the whole list. It runs on one thread at background priority. Its processor time and bytes are measured by the job itself and recorded. Over its limit, it stops between two steps.

**Lending.** The vault holds one row for each piece of work: its range, who has it, and until when (10 minutes, renewed at each step). Putting up the result names what it replaces and takes effect in one step, so a late result from a device that slept is refused. A phone is lent work only when no Mac has asked for 24 hours.

**What v1 taught, measured 2026-12-15** at 400,000 messages on an M5 Max:

| v1 did | Cost | In v3 |
|---|---|---|
| Read the whole log twice each hour to index a few new messages | 4.7 s | Reads what is new |
| Built the newest index piece again each hour | 766 KB for every device to fetch | Merges that double |
| Went through every message for each iCloud save, each half hour, with nothing new | 11 s | Dropped with iCloud |
| Held every row in memory | 1.8 GB resident | Holds recent mail |

**Not moved to the Mac:** the rules that label spam, which are cheap on each device. Checks with an on-device model come after the switch, and are the next shared work.

## Libraries of their own

Agreed with the owner on 2026-12-15. Each starts as a Lean package inside this branch, knows nothing of MailVault, and moves to its own repository once its interface stops changing.

| Package | Holds | Held to | Needed by |
|---|---|---|---|
| `libs/cryptokit` | Apple's CryptoKit for Lean: HPKE, AES-GCM, SHA-256, HMAC, HKDF, P-256, secure random; Secure Enclave keys later. One Swift file with a C interface under typed Lean functions. A key has its own type, which cannot be printed or turned into text. Apple platforms only. | Published vectors for every function. What CryptoKit is trusted to do is stated once, as axioms that proofs can use. | Phase 2 |
| `libs/calendar` | iCalendar, recurrence and time zones, as pure Lean. | RFC 5545 examples and invitations from Google, Outlook and Apple. Theorems: each occurrence is listed once; local time survives a clock change. | Phase 5 |

Not split out: the HTML view, larger uploads and file picker go into LeanNative. The offline queue and sync log may become a library once their design has settled. The search index stays here, and mail is parsed only in the Worker.

`libs/cryptokit` does not replace another project's secp256k1 crypto: CryptoKit has no secp256k1.

## Migration, and a switch that can be undone

v1's Worker, stores and key are not touched by v3 code. v1 gets three small additions on `main`: an export command on your Mac, a copy of each arriving message to v3, and the reverse for rollback.

1. **Parallel run.** After v1 has stored a message, it passes the raw copy to v3 through a private service binding. A failed copy never affects v1. v3 does not forward, notify or change Gmail yet.
2. **Archive.** On your Mac, v1's exporter opens each message and streams it to a local workerd running v3's `derive` and sealing. Only sealed results are uploaded; plaintext never reaches disk or the server. It is resumable, keeps message ids, and records every v1 row as done, headers only or lost. For a mailbox of several hundred thousand messages that is tens of gigabytes each way: expect a day or more, depending on the upload speed.
3. **Marks and deletions** move too, so deleted mail does not return through Gmail. Gmail ids move only if v1's `purge.stamps_reset` is `1`; otherwise they are re-proven.
4. **Compare** counts per month and folder, and open a random sample from every month on a device.
5. **Switch.** Freeze v1's Gmail writes, transfer the last marks, then deploy v3 under the name `mailvault`, because the Email Routing rules are bound to it. v1 moves to `mailvault-v1`.
6. **Soak, three weeks.** v3 passes every new raw message to v1, including mail sent and mail fetched from Gmail, so v1's mail stays current. Neither server can resend a copy later, because each keeps only sealed mail: a failed copy is listed and made again from your Mac. Rollback is redeploying v1 under its old name; only marks made in v3 are lost.
7. **Retire v1** on your word: an off-site copy and a restore drill first, then its stores.

## Phases

| # | Work | Done when |
|---|---|---|
| 0 | **Groundwork and spikes.** Branch `v3` from `v2`, removing v1 fixtures and the full-text database. Spec lint, staging, CI. Production deploys need your approval. | CI is green and each spike has a written answer |
| 1 | **The spec.** | **You sign it off** |
| 2 | **Vault core.** `libs/cryptokit` first. Keys, sealing, derive, ingest, sync, actions. CLI setup, read and act. | Mail to a staging address can be read and acted on from the CLI |
| 3 | **App core.** Enrol, lists, reading with HTML, actions, offline queue, push. The Mac build, its menu bar icon and login start. | TestFlight builds for iOS and Mac on staging pass their journeys |
| 4 | **Search and send.** Cards, the scheduler, lending, segments, drafts, attachments, forward, sending, phone approval. | An assistant's draft is approved and sent from the phone |
| 5 | `libs/calendar` first. **Gmail, calendar, boxes, junk, unsubscribe, routing, health.** | Every entry required for the switch is proven |
| 6 | **Migration rehearsal, parallel run, rollback drill.** | Every v1 row is accounted for |
| 7 | **Switch and soak.** | Three weeks with no lost mail |
| 8 | **Gmail purge**, dry run and then one message first. **Retire v1.** | You approve each step |

**Spikes in phase 0**, each able to change the design:
1. Crypto on the device. **Decided by the owner, 2026-12-15:** Lean calls CryptoKit directly, through one small Swift file with a C interface, in the app and in `mvault`. No cipher is written in Lean. Still to show: the same call inside the app on a phone ([SPIKES.md](SPIKES.md)).
2. LeanNative: the HTML view, uploads above its 1 MiB limit, and a document picker. These block phases 3 and 4.
3. What a sender sees when `email()` throws, refuses, or is stopped for CPU or memory, from Gmail and from another server. Never tested in v1. If any case drops mail silently, v1's backup address comes back.
4. D1: batch order of `seq`, and query plans on 400,000 rows.
5. Passing a 25 MiB message between Workers.
6. Search card and segment sizes on a sample of real mail, measured on your Mac; then first result, memory and a phrase search over the full archive on the oldest phone supported. The largest unmeasured cost in the design.
7. Exporter speed and unreadable rows, on 1,000 messages.
8. The Mac in the background: a Catalyst app working for hours with its window closed, a menu bar icon without Swift, starting at login with no window, and a signed Catalyst export from the release workflow.

**Before the phase that needs it:** the HTML view behind a DNS recorder, expecting no lookups (3); notifications and fetching on a phone locked overnight (3), which needs a LeanNative Keychain class for the fetch credential only; the owner's `mvault` credential attacked by another process of the same user (2); an invitation answered to Google, Outlook and Apple through Cloudflare and Gmail (5); a second Gmail account with its own Google project (5).

## Files

- **A new worktree**, branch `v3`: `docs/SPEC.md`, `docs/PLAN.md`, `scripts/spec-lint`, `src/{derive,ingest,seal,sync,ops,send,jobs,gmail,calendar,routing,push}/`, `libs/{cryptokit,calendar}/`, `lean/` (shared library and `mvault`), `app/`, `migrate/`, `test/`.
- **Reused from `v2`** (written after v1): `src/access.ts`, `scripts/guard-config.mjs`, the CI workflows and the staging setup.
- **v1 on `main`:** only the three migration additions, each its own pull request.
- **LeanNative:** the HTML view, larger uploads, document picker, start at login, menu bar icon, background-priority tasks, battery and heat state, and a Mac lane in its release workflow, each its own pull request.

## Only you can do

- Sign off the spec. Generate and store the new passphrase and recovery kit.
- Create the Cloudflare Access rules with an explicit allow list (no wildcard), and the GitHub production approval. v3 takes v1's place in TestFlight under the same app ID, with its own folder and keys (decided 2026-12-16).
- Unlock v1 on the Mac for the export. Reconnect Gmail.
- Approve merges, production deploys, the switch, each deletion and the purge.

**Please also decide:** freeze new v1 features once phase 2 starts. Otherwise the spec chases a moving target. An open v1 push pull request is the first case.

## Risks

- **Nothing reused means everything is re-proven**, including crypto and recurrence. Published vectors and v1 comparisons during the parallel run are the safety net.
- **LeanNative is on the critical path**, more so now that HTML mail is required before the switch.
- **With no web app, the CLI on a Mac is the only way to set up or recover.** The recovery drill must pass on a clean Mac before the switch.
- **An assistant with `read` can read your mail**, and whatever service runs it sees what it reads.

## Verification

- **Every push:** unit tests, Worker tests in workerd, HPKE vectors in both languages, spec lint, and Simulator journeys on a throwaway vault.
- **D1 tests** enforce the real 100-parameter limit and reject full scans on a 400,000-row fixture. Every query a timer runs is held to its plan, the index named: on 2026-12-16 two of v1's read every message and D1 refused the app meanwhile (HLT-06).
- **Sealing test:** dump staging D1 and R2 after a full journey, and fail if any known message text, address outside the listed fields or subject appears.
- **Scope test:** every route is tried with every credential; an assistant can never send.
- **Hostile mail:** oversized and malformed HTML, prompt injection and tracking images, with zero network requests from the reader.
- **Failure tests:** lost D1 answers, failed R2 writes, repeated and concurrent delivery; each message ends up stored exactly once.
- **The Mac's work, on 400,000 messages:** a quiet hour reads nothing of the archive and stays under its limit; a hundred messages arriving one at a time stay within the limit and the rewrite bound; two Macs never do one piece twice, and one put to sleep hands over; on battery nothing starts; with no Mac for a day a charging phone catches up within its limit.
- **Before the switch:** a week of each Mac's processor time, memory and bytes written, recorded daily; full ledger, random opens from every month, real mail to four test addresses, then a rollback and a recovery drill.
- **Phase 0 and 1 specifically:** `npm test`, `npm run typecheck` and `scripts/spec-lint` pass on `v3`, and every v1 behaviour maps to an ID or a "dropped" line.
