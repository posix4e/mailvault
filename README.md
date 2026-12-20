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

**What it does, in pictures:** every run of CI makes a page of its features out of what the journeys did (the run's
artifact `features-page`), and each push to main puts it on the features host (`features/wrangler.jsonc`). Here:
`scripts/journeys && scripts/journeys --pad && node scripts/features-page.mjs app/ios/build/features`.

Four files are for double-clicking on the maintainer's Mac: `Import my mail.command`, `Connect my Gmail.command`,
`Add Apple key.command` and `Turn on sending.command`. They act on the vault the map below names.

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

## Running your own

The repository holds placeholders where a deployment needs its own values: `YOUR_CLOUDFLARE_ACCOUNT_ID`,
`vault.example.com`, `app.example.com`, `features.example.com`, `your-team` and `YOUR_ACCESS_AUD` (Cloudflare Access),
the D1 ids `00000000-…-000000000001` and `…-000000000002`, `YOUR_APPLE_TEAM_ID`, `com.example.mailvault` and
`YOUR_SEND_DOMAINS`. `.gitattributes` lists the files that hold them.

- **The map.** `.own.json` at the top of a clone (ignored by git) is a JSON object of placeholder to value. A key that
  starts with `!` is only checked for, never written in: a domain that no tracked file may name, say.
- **Your clone.** `scripts/own setup` adds a git filter, so those files show your values and commits keep the
  placeholders, and pre-commit and commit-msg hooks that refuse a commit with one of your values in it (`scripts/own guard`).
  Without a map every command says so and does nothing.
- **CI.** The repository secret `OWN_CONFIG` holds the same JSON. A job that deploys runs `scripts/own mask` (GitHub hides
  each value in the log) and `scripts/own apply` (writes them in) before anything else; a job on each push runs the guard.
- **TestFlight.** LeanNative's release workflow cannot be given a secret for this, so the repository variables
  `MAILVAULT_BUNDLE_ID` and `APPLE_TEAM_ID` give it the app's id and team (a public repository's logs show them), and
  its `prepare` step reads the map from `~/.config/mailvault/own.json` on the self-hosted runner.

## Branches, deploying, releasing

- **`main`** is this version. CI runs on every push and pull request: this repository's own on the maintainer's
  self-hosted runners (label `laptop`), a fork's pull request on GitHub's runners, with no secret. The jobs' fork guard
  is not enough by itself, since a pull request runs its own copy of the workflow: the repository's Actions settings must
  require approval for every outside collaborator's run (never approve one that changes `.github/`), or the runners must
  be in an organization's runner group limited to these workflows on `refs/heads/main`.
- **Deploying** is by hand, and only a commit that CI has passed: `gh workflow run deploy.yml --ref main`.
- **TestFlight**, also by hand: `gh workflow run app-release.yml --ref main -f upload=true` (with `-f mac=also` for the Mac).
- Secrets: `OWN_CONFIG`, `CLOUDFLARE_API_TOKEN` (staging's is in the environment `staging`), and for TestFlight
  `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY`, `DEV_CERT_P12`, `DEV_CERT_P12_PASSWORD`. Variables:
  `MAILVAULT_BUNDLE_ID`, `APPLE_TEAM_ID`, and `STAGING_ORIGIN` if staging is to be checked.

| | Worker | Stores |
|---|---|---|
| The vault | `mailvault-v3` | D1 `mailvault-v3-db`, R2 `mailvault-v3` |
| Staging | `mailvault-staging` | D1 `mailvault-staging-db`, R2 `mailvault-staging` |
| The version before (branch `v1`) | `mailvault` | D1 `mailvault-db`, R2 `mailvault-raw` |

Nothing on `main` may have the third row's names or stores: `npm run guard` fails if it does. Who may reach a vault is the secret `ACCESS_ALLOWED_EMAILS`, an explicit list with no wildcard, and `ACCESS_AUD`, the audience tags of its Access applications. Without them, no one.
