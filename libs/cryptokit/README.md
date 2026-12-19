# CryptoKit for Lean

Apple's CryptoKit under typed Lean functions: HPKE (RFC 9180: P-256, HKDF-SHA256, AES-256-GCM), AES-256-GCM,
SHA-256, HMAC, HKDF, P-256 keys and secure random bytes. No cipher is written here. Apple platforms only, macOS 14
and iOS 17 or later.

- `native/CryptoKitBridge.swift`: the one Swift file, with a C interface (`cryptokit.h`).
- `native/cryptokit_lean.c`: Lean's byte arrays in and out, and keys. A key is 32 bytes outside Lean's heap. Lean code
  cannot print, compare or read it, and it is overwritten when the last reference goes. `toBytes` is the one way out,
  for the Keychain and for sealing a key to another key.
- `CryptoKit.lean`: what a program uses.

`lake test` runs the published vectors and checks that nothing altered opens. It needs Xcode: the Swift file is
compiled here, and Apple's linker is used, because Lean's own cannot read the stubs of SDK 27.

**In a LeanNative app** the app's Xcode target compiles both files: the manifest lists the Swift file in
`swiftSources` and the C file in `nativeSources`.

Opening 2,000 envelopes of 2.5 KB takes about 0.3 s on an M5 Max.
