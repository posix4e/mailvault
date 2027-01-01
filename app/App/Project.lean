import LeanNativeShell.Manifest

/-! The app's Xcode project, from LeanNative's manifest. The app never imports this module.

v3 takes v1's place: the same App Store record, so the same bundle id. Its folder (`mailvault-v3`) and its Keychain
service (`com.example.mailvault.v3`) are its own, so v1 installed again finds everything as it left it. -/

open LeanNativeShell Lean

def manifest (id : String) (signed : Bool := false) (shown : String := "MailVault") : Manifest where
  name := "MailVault"
  displayName := shown
  bundleId := id
  team := if id == "com.example.mailvault" then some "YOUR_APPLE_TEAM_ID" else none
  version := .settings "0.3.0" "1"
  deploymentTarget := "18.0"
  icon := some "Assets.xcassets"
  mac := .catalyst
  menuBar := true
  -- TestFlight takes a Mac app only in the App Sandbox: its folder is then in ~/Library/Containers/<its id>/Data
  macSandbox := some {}
  macCategory := some "public.app-category.productivity"
  orientations := some ([.portrait], [.portrait, .portraitUpsideDown, .landscapeLeft, .landscapeRight])
  nativeSources := ["../../libs/cryptokit/native/cryptokit_lean.c", "../../libs/cryptokit/native/cryptokit.h"]
  -- CryptoKit, and Apple's language models behind app.invoke (JunkJudge.swift: is a message spam or phishing?)
  swiftSources := ["../../libs/cryptokit/native/CryptoKitBridge.swift", "JunkJudge.swift"]
  uses := ["app.invoke", "http.*", "keychain.*", "auth.*", "webauth", "document.*", "paths", "build", "exclude-from-backup", "timezone", "device", "conditions", "open", "clipboard.set", "pick.*", "calendar.*", "mac.*", "push.*"]
  push := true
  usage := [("NSFaceIDUsageDescription", "Removing a device, and allowing what an assistant asks, ask for you first.")]
  -- the browser's way back from the owner's sign-in: app.example.com names this app; and a phone's judge of junk asks
  -- Private Cloud Compute (granted to the team, for this id alone)
  entitlements := if id == "com.example.mailvault" then [("com.apple.developer.associated-domains", Json.arr #["webcredentials:app.example.com"]),
    ("com.apple.developer.private-cloud-compute", Json.bool true)] else []
  -- a Mac runs no build that claims Apple's push service without Apple's signature
  -- a file the person chooses to attach is all the sandbox lets it read
  -- the Mac judges junk on the device alone, so it does not claim Private Cloud Compute
  macEntitlements := [("com.apple.security.files.user-selected.read-only", Json.bool true)] ++ if id == "com.example.mailvault" then [("com.apple.developer.private-cloud-compute", .null)] else [("com.apple.developer.aps-environment", .null)] ++
    -- and gives the Keychain only to one that asks for it and is signed by a team (scripts/mac-check --signed)
    (if signed then [("keychain-access-groups", Json.arr #[s!"$(AppIdentifierPrefix){id}"])] else [])
  -- FoundationModels ends an app that asks Private Cloud Compute without the entitlement, so JunkJudge.swift asks
  -- only when this says the build has it (the Mac never does)
  info := [("ITSAppUsesNonExemptEncryption", Json.bool false), ("LNTextWrap", Json.str "words")] ++
    if id == "com.example.mailvault" then [("MVPrivateCloudCompute", Json.bool true)] else []
  uiTests := some { sources := [] }
  -- the Mac app carries `mvault`, the command, signed and in the sandbox as the app is (CLI-30): scripts/bundle-mvault
  -- which reads the command that lean/ built and runs it once, so that phase is not shut in by Xcode
  settings := [("ENABLE_USER_SCRIPT_SANDBOXING", Json.str "NO")]
  spec := Json.mkObj [("targets", Json.mkObj [("MailVault", Json.mkObj [("postBuildScripts", Json.arr #[Json.mkObj
    [("name", "mvault, the command"), ("script", "\"$SRCROOT/../../scripts/bundle-mvault\""), ("basedOnDependencyAnalysis", Json.bool false)]])])])]

/-- `MAILVAULT_BUNDLE_ID` builds it under another id: a Mac with MailVault installed runs a build of its own only so. -/
def main (args : List String) : IO UInt32 := do
  (manifest ((← IO.getEnv "MAILVAULT_BUNDLE_ID").getD "com.example.mailvault") (← IO.getEnv "MAILVAULT_SIGNED").isSome
    ((← IO.getEnv "MAILVAULT_SHOWN_NAME").getD "MailVault")).main args
