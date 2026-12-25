import Lake
open Lake DSL System

/-! The app's core, tested on the Mac with no simulator. A package apart because linking needs Apple's linker and the
system's Swift, which only a `lakefile.lean` can look up, and LeanNative reads the app's own `lakefile.toml`. -/

package apptests

require app from ".." / "app"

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

lean_lib Desk
lean_lib BulkTest
lean_lib QuickTest
lean_lib SplitTest
lean_lib WinsTest

@[default_target]
lean_exe apptest where
  root := `Core
  moreLinkArgs := (unsafe unsafeBaseIO (linkArgs.toBaseIO.map (·.toOption.getD #[])))

/-- The same with a large vault (400,000 messages): how long a keystroke takes. -/
lean_exe loadtest where
  root := `Load
  moreLinkArgs := (unsafe unsafeBaseIO (linkArgs.toBaseIO.map (·.toOption.getD #[])))
