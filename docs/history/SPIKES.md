# Spikes

Questions from [PLAN.md](PLAN.md) whose answers could change the design. Run on 2026-12-15 on the
owner's Mac unless said otherwise. The code was thrown away; what it showed is here.

| # | Question | State |
|---|---|---|
| 1 | Which crypto runs on the device? | Decided: CryptoKit, called from Lean. Works on the Mac and in an app on a simulator; a phone is not tried |
| 2 | What must LeanNative gain? | Read, not built |
| 3 | What does a sender see when `email()` throws? | Needs a staging address |
| 4 | Do the planned queries hold at 400,000 rows? | Answered for SQLite. D1 itself is not tried |
| 5 | Can one Worker hand another a 25 MiB message? | Answered locally. Deployed Workers are not tried |
| 6 | How large are search cards and segments? | Needs the owner's mail, unlocked |
| 7 | How fast is the export, and what cannot be read? | Needs the owner's mail, unlocked |
| 8 | Can a Catalyst app be the Mac's background worker? | Yes, as far as tried: icon, quiet start and 8 hours with the window closed, on power and kept awake. A signed export, an idle Mac, battery and sleep remain |

## 1. Crypto on the device: Lean calls CryptoKit directly

Accepted by the owner on 2026-12-15.

- **The two ends agree.** A message sealed with HPKE (P-256, HKDF-SHA256, AES-256-GCM) written
  on WebCrypto opened in CryptoKit's own `HPKE.Recipient`. With another record's id as the
  associated data it was refused.
- **Opening a 5 KB envelope takes 86 µs** in CryptoKit. WebCrypto in Node seals one in 224 µs.
- **Lean calls it through a C function.** A Lean 4.35.0 program linked with a small Swift file
  (`@_cdecl`) opened 1,000 MiB of AES-256-GCM in 142 ms. v1's AES in Lean ran at 28 MiB/s.
- The program links only system Swift libraries. The link needs the toolchain's own `lib` on the path.

So: one small Swift file with a C interface, used by the app and by `mvault`, and no cipher written
in Lean.

**Inside a LeanNative app, 2026-12-16** (`libs/cryptokit/probe`, iPhone 17 Pro simulator, iOS 27.2). The app's target
compiles the Swift file (`swiftSources`) and the C beside it (`nativeSources`), both straight from the library's
folder. All 25 checks of `lake test` pass in the app: RFC 9180's vector for this curve, the published ones for
AES-GCM, SHA-256 and HKDF, and nothing altered opens. Bytes go from Lean to CryptoKit by a direct call, not through
`app.invoke`. `check-no-swift` accepts the app: one declared file, the system's Swift libraries, none bundled. A Debug
build opened 2,000 envelopes of 2.5 KB in 0.9 s; the Mac's optimised one takes 0.3 s.

**On the Mac, the same day:** the same app built for Mac Catalyst, for both processors, passed every check there and
opened the 2,000 envelopes in 0.3 s. For a phone it builds in Release, unsigned. A Mac build needs Lean's Intel
libraries (`LEAN_X86_64_PREFIX`); without them it fails at the link with no word of why.

Not tried: running on a phone, and a signed release. RFC 9180's appendix has no vector for AES-256-GCM with this curve,
so the vector is of the AES-128 suite, the same code with another constant. For the 256 one the two ends check each
other: the Worker's `src/seal/hpke.ts` reproduces the RFC's vector, and CryptoKit opens what it seals in the vault's suite.

Found on the way: LeanNative 9e0d2de writes a shell that does not compile for a manifest with no capability; fixed on
its branch `empty-capabilities`.

## 4. Queries at 400,000 rows

Local SQLite 3.54, 400,000 messages with 5 KB envelopes, 2 GB.

| Query | Time | Index used |
|---|---|---|
| A page of 500 changes with their rows | 4.9 ms | yes |
| The newest 200 messages; a page of Done | 0.3 ms | yes |
| Inbox count | 0.1 ms | yes, a partial index over mail that is not done |
| What has expired; a duplicate; a Gmail id | under 0.1 ms | yes |

A changed row moves to the head of the log with one statement, and the next insert takes the number
after it. Not shown: that D1 orders batches from concurrent requests this way, and D1's own times.
Both need staging.

**2 GB for envelopes alone** is a fifth of D1's 10 GB limit, and more than v1's whole database
(1.72 GB). Search cards must not be added to it: they go to R2, or are deleted once merged.

## 5. A message between Workers

A `WorkerEntrypoint` method took a 25 MiB stream over a service binding. Length and SHA-256 matched,
in 67 ms, in two local Workers. To check once deployed: memory, with the sender holding the message
at the same time.

## 8. The Mac in the background

**What indexing one new message costs at 400,000** (a made-up store, 5 KB envelopes, M5 Max, v1's code):

| | Time | What every device then fetches |
|---|---|---|
| v1 until now: the whole log read and sorted twice, then the newest piece of 6,000 built again | 4.9 s | 766 KB |
| The same pass reading only what is new | 45 ms | 1 KB |

**The doubling rule** (a merge only when the largest piece is at most half of the whole), simulated for a year of
hourly passes: with 4 messages an hour each was written 7 times and at most 16 pieces stood at once; with 40 an
hour, 5 times. It is in v1's `lean/MailVault/ColdBuild.lean` with its theorem, on a branch of its own.

**v1's iCloud save** took 11 s of one core at this size with nothing new. v3 has no such save.

**Known about Catalyst**, from Apple's headers and the Swift app: `NSStatusItem` and
`NSBackgroundActivityScheduler` are not available to it; `SMAppService`'s login items are. The Swift app shipped a
Catalyst build through TestFlight, with a separate helper for its menu bar icon and login start.

**A small sandboxed Catalyst app in Objective-C** (macOS 27.2, ad-hoc signed, no mail in it) did each of these:

- A menu bar icon with a menu, from an AppKit plug-in bundle inside the app. No Swift and no helper app.
- A start with no window, and no Dock icon when asked. Open in the menu brought a window back; Quit ended the app.
- Start at login (`SMAppService.mainAppService`) was registered and removed again. An actual login was not tried.
- With its window closed, it did a small job each minute for 8 hours: 480 of 480 ran, none more than 0.1 s late. Three
  copies ran at once: plain, with `beginActivityWithOptions`, and with a menu bar icon and no Dock icon. All did the
  same, so the activity call was not needed here. Each used 115 s of CPU, about 0.24 s a job. The Mac was on power,
  and other programs kept it and its display awake, so this says nothing about a Mac left to idle.
  One-off delays in another run came up to 4 s late.

**LeanNative's own shell** allows one window (`UIApplicationSupportsMultipleScenes` is false), and then iOS's calls can
neither close nor open one. Set to true, its demo app's window closed and came back with all its views, and the process
went on between. So a Mac build sets it to true, and the app keeps itself to one window. Not tried: the red close
button, which the calls above stand in for.

**Releasing it.** Done since, in LeanNative/leannative#134: the sandbox, `LSApplicationCategoryType`, entitlements of the
Mac's own, a Mac lane in `ios-release.yml` with a `.pkg`, and builds looked up by platform. Learned on the way, on
2026-12-17, with v3's app on macOS 27.2:

- **Keychain.** A signed, sandboxed app still gets none unless an entitlement makes Xcode embed a profile: without one the
  signature has no `application-identifier`, and every write is refused. Push and associated domains do that for v3.
- **Names.** Xcode signs a Catalyst app with the iOS names of its entitlements beside the Mac's.
- **LaunchServices.** An archive registers the archived app with the Mac that makes it, under its real id. The lane takes
  it out again, and removes the app.
- **Build numbers.** App Store Connect already has Mac builds of an earlier app under the same id.

Not tried: an upload, the Mac mini, sleep and waking, and the energy used on battery.
