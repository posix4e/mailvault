# MailVault

A private mail vault: an app for iPhone, iPad and Mac, and one Cloudflare Worker that stores mail it cannot open. One person, one vault.

| | |
|---|---|
| [docs/SPEC.md](docs/SPEC.md) | What MailVault does, one numbered entry per behaviour. Start here |
| [docs/COVERAGE.md](docs/COVERAGE.md) | Which entries a test or journey proves. Generated |
| [docs/VAULT.md](docs/VAULT.md) | How the server works, and why that way |
| [docs/APP.md](docs/APP.md) | How the app works |
| [docs/history](docs/history) | The plans this was built by, and where each behaviour of the version before went |

## Where things are

| Folder | What |
|---|---|
| `src`, `migrations` | The Worker, and its tables |
| `app`, `app-tests` | The app, in Lean on LeanNative; its journeys (`app/Journeys`); its core's tests |
| `lean` | `mvault`, the command line, and what it shares with the app |
| `libs/cryptokit` | Lean's way to Apple's CryptoKit |
| `migrate` | The import from the version before |
| `test` | The Worker's tests, and the local vault that the journeys use |

## Working on it

```bash
npm install
npm test             # workers (in workerd) and node
npm run typecheck
npm run guard        # what wrangler.jsonc must never do by accident
npm run spec         # the spec, its citations and COVERAGE.md agree; rewrites COVERAGE.md

cd lean && lake build                       # `mvault` and what it shares with the app
lean/.lake/build/bin/mvault selftest        # its encryption, against published vectors
scripts/mvault-check                        # `mvault` against the Worker, on a throwaway vault here
scripts/import-check                        # the import, between throwaway copies of both vaults

cd app-tests && lake build && .lake/build/bin/apptest   # the app's core, with no simulator
cd app-tests && lake build loadtest && .lake/build/bin/loadtest   # how long a keystroke takes with 400,000 messages
scripts/journeys; scripts/journeys --pad    # the app on an iPhone and an iPad simulator, each journey with a vault of its own
scripts/mac-check                           # the Mac app on this Mac, under another id, with nobody there
```

A behaviour changes in `docs/SPEC.md` first. A test or journey proves an entry by naming it at the end of its title,
`it("counts before it changes anything [ACT-02]", …)`.

## Branches, deploying, releasing

- Configure your own Cloudflare `account_id`, D1 database IDs, R2 bucket names, custom domain, Cloudflare Access team/AUD, and Apple Team ID in `wrangler.jsonc` before deploying.

| | Worker | Stores |
|---|---|---|
| The owner's vault | `mailvault-v3` | D1 `mailvault-v3-db`, R2 `mailvault-v3` |
| Staging | `mailvault-staging` | D1 `mailvault-staging-db`, R2 `mailvault-staging` |
| The version before (branch `v1`) | `mailvault` | D1 `mailvault-db`, R2 `mailvault-raw` |

Nothing on `main` may have the third row's names or stores: `npm run guard` fails if it does. Who may reach a vault is the secret `ACCESS_ALLOWED_EMAILS`, an explicit list with no wildcard, and `ACCESS_AUD`, the audience tags of its Access applications. Without them, no one.
