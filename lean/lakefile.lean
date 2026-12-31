import Lake
open Lake DSL System

/-! MailVault's own Lean: `Vault`, what every device does (the app and the command), and `mvault`, the command. -/

package mailvault

require cryptokit from ".." / "libs" / "cryptokit"

def said (cmd : String) (args : Array String) : IO String := do
  let out ← IO.Process.output { cmd, args }
  return if out.exitCode == 0 then out.stdout.trimAscii.toString else ""

/-- As in libs/cryptokit: Apple's linker, and where the system's Swift is. -/
def linkArgs : IO (Array String) := do
  let sdk ← said "xcrun" #["--sdk", "macosx", "--show-sdk-path"]
  let swiftc ← said "xcrun" #["--find", "swiftc"]
  let lib := ((FilePath.mk swiftc).parent.bind (·.parent)).getD "" / "lib" / "swift" / "macosx"
  let ld ← said "xcrun" #["--find", "ld"]
  return #["--ld-path=" ++ ld, "-L" ++ sdk ++ "/usr/lib/swift", "-L" ++ lib.toString, "-F" ++ sdk ++ "/System/Library/Frameworks",
    "-L" ++ sdk ++ "/usr/lib", "-Wl,-rpath,/usr/lib/swift", "-framework", "CryptoKit", "-framework", "Foundation",
    "-framework", "Security", "-lobjc"]

target mac.o pkg : FilePath := do
  let src ← inputTextFile <| pkg.dir / "native" / "mac.m"
  let o := pkg.buildDir / "native" / "mac.o"
  let lean ← getLeanIncludeDir
  buildFileAfterDep o src fun f => do
    createParentDirs o
    proc { cmd := "xcrun", args := #["clang", "-O2", "-fobjc-arc", "-Wall", "-Wextra", "-Wno-unused-parameter", "-Werror",
      "-target", "arm64-apple-macosx14.0", "-I", lean.toString, "-c", f.toString, "-o", o.toString] }

extern_lib macnative pkg := do
  buildStaticLib (pkg.staticLibDir / nameToStaticLib "macnative") #[← mac.o.fetch]

/-- What the app and the command share. It asks the system for nothing: the network is given to it. -/
@[default_target]
lean_lib Vault

lean_lib Mvault

@[default_target]
lean_exe mvault where
  root := `Main
  moreLinkArgs := (unsafe unsafeBaseIO (linkArgs.toBaseIO.map (·.toOption.getD #[])))

/-- Invitations, read and answered, on made-up parts in the shapes Google, Outlook and Apple give them. -/
@[default_target]
lean_exe invitetest where
  root := `InviteTest
  moreLinkArgs := (unsafe unsafeBaseIO (linkArgs.toBaseIO.map (·.toOption.getD #[])))

/-- The junk check and Unsubscribe on made-up mail: `lake exe junktest`. -/
@[default_target]
lean_exe junktest where
  root := `JunkTest
  moreLinkArgs := (unsafe unsafeBaseIO (linkArgs.toBaseIO.map (·.toOption.getD #[])))

/-- Replies, forwards and drafts: `lake exe writetest`. -/
@[default_target]
lean_exe writetest where
  root := `WriteTest
  moreLinkArgs := (unsafe unsafeBaseIO (linkArgs.toBaseIO.map (·.toOption.getD #[])))

/-- Search: `lake exe searchtest`. -/
@[default_target]
lean_exe searchtest where
  root := `SearchTest
  moreLinkArgs := (unsafe unsafeBaseIO (linkArgs.toBaseIO.map (·.toOption.getD #[])))

/-- Everything from a sender: what is found, what an action changes, and its parts: `lake exe bulktest`. -/
@[default_target]
lean_exe bulktest where
  root := `BulkTest
  moreLinkArgs := (unsafe unsafeBaseIO (linkArgs.toBaseIO.map (·.toOption.getD #[])))

/-- For `wipetest` alone: it reads this process's own memory. It is handed to that one program as an object, and is in
no library, so `mvault` and the other tests never link it. -/
target probe.o pkg : FilePath := do
  let src ← inputTextFile <| pkg.dir / "native" / "probe.c"
  let o := pkg.buildDir / "native" / "probe.o"
  let lean ← getLeanIncludeDir
  buildFileAfterDep o src fun f => do
    createParentDirs o
    proc { cmd := "xcrun", args := #["clang", "-O2", "-Wall", "-Wextra", "-Werror", "-target", "arm64-apple-macosx14.0",
      "-I", lean.toString, "-c", f.toString, "-o", o.toString] }

/-- What an operation on a passphrase, a kit or a key leaves in memory: `lake build wipetest`. It is no default target:
a release builds every default target of this package, and has no use for a test that reads its own memory. -/
lean_exe wipetest where
  root := `WipeTest
  moreLinkObjs := #[probe.o]
  moreLinkArgs := (unsafe unsafeBaseIO (linkArgs.toBaseIO.map (·.toOption.getD #[])))
