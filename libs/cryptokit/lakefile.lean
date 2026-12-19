import Lake
open Lake DSL System

/-! CryptoKit for Lean. `lake test` runs the vectors. On the Mac the Swift file is compiled here; an iOS app compiles it,
and `native/cryptokit_lean.c`, in its own Xcode target (README.md). -/

package cryptokit

/-- What `cmd` prints, or the empty string. -/
def said (cmd : String) (args : Array String) : IO String := do
  let out ← IO.Process.output { cmd, args }
  return if out.exitCode == 0 then out.stdout.trimAscii.toString else ""

/-- Where the linker finds the system's Swift: the SDK's stubs, and the toolchain's own for the compatibility ones. -/
def swiftLinkArgs : IO (Array String) := do
  let sdk ← said "xcrun" #["--sdk", "macosx", "--show-sdk-path"]
  let swiftc ← said "xcrun" #["--find", "swiftc"]
  let lib := ((FilePath.mk swiftc).parent.bind (·.parent)).getD "" / "lib" / "swift" / "macosx"
  -- Lean's own linker cannot read the stubs of SDK 27; Apple's reads them
  let ld ← said "xcrun" #["--find", "ld"]
  return #["--ld-path=" ++ ld, "-L" ++ sdk ++ "/usr/lib/swift", "-L" ++ lib.toString, "-F" ++ sdk ++ "/System/Library/Frameworks",
    "-L" ++ sdk ++ "/usr/lib", "-Wl,-rpath,/usr/lib/swift", "-framework", "CryptoKit", "-framework", "Foundation",
    "-framework", "Security"]

target bridge.o pkg : FilePath := do
  let src ← inputTextFile <| pkg.dir / "native" / "CryptoKitBridge.swift"
  let o := pkg.buildDir / "native" / "CryptoKitBridge.o"
  buildFileAfterDep o src fun f => do
    createParentDirs o
    proc { cmd := "xcrun", args := #["swiftc", "-O", "-parse-as-library", "-module-name", "CryptoKitBridge",
      "-target", "arm64-apple-macosx14.0", "-emit-object", "-o", o.toString, f.toString] }

target glue.o pkg : FilePath := do
  let src ← inputTextFile <| pkg.dir / "native" / "cryptokit_lean.c"
  let header ← inputTextFile <| pkg.dir / "native" / "cryptokit.h"
  let o := pkg.buildDir / "native" / "cryptokit_lean.o"
  let lean ← getLeanIncludeDir
  buildFileAfterDep o (src.mix header) fun _ => do
    createParentDirs o
    proc { cmd := "xcrun", args := #["clang", "-O2", "-Wall", "-Wextra", "-Werror", "-target", "arm64-apple-macosx14.0",
      "-I", lean.toString, "-c", (pkg.dir / "native" / "cryptokit_lean.c").toString, "-o", o.toString] }

extern_lib cryptokitnative pkg := do
  buildStaticLib (pkg.staticLibDir / nameToStaticLib "cryptokitnative") #[← bridge.o.fetch, ← glue.o.fetch]

@[default_target]
lean_lib CryptoKit

lean_lib CryptoKitVectors

@[test_driver]
lean_exe vectors where
  root := `Tests.Vectors
  moreLinkArgs := (unsafe unsafeBaseIO (swiftLinkArgs.toBaseIO.map (·.toOption.getD #[])))
