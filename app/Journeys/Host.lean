import Journeys.Words

/-! # A vault of each journey's own, and mail handed to it -/

namespace Day
open LeanNative LeanNative.Journey

def env! (name : String) : IO String := do
  let some v ← IO.getEnv name | throw (IO.userError s!"{name} is not set: run this with scripts/journeys")
  return v

def query (s : String) : String := s.replace "@" "%40" |>.replace "+" "%2B"

/-- v3's app on a throwaway vault, with the fifteen messages in it or with none. -/
def v3 (name : String) (empty : Bool := false) : IO System := do
  let out ← env! "MAILVAULT_UI_OUT"
  let r ← IO.Process.output { cmd := ← env! "MAILVAULT_UI_FIXTURE", args := #["vault", out, name] ++ (if empty then #["--empty"] else #[]) }
  if r.exitCode != 0 then throw (IO.userError s!"no vault for {name}: {r.stderr}")
  let pairs := (r.stdout.splitOn "\n").filterMap fun l => match l.splitOn "=" with | k :: v => some (k, "=".intercalate v) | _ => none
  let some origin := pairs.lookup "MAILVAULT_TEST_ORIGIN" | throw (IO.userError "the vault named no address")
  let some passphrase := pairs.lookup "MAILVAULT_TEST_PASSPHRASE" | throw (IO.userError "the vault named no passphrase")
  return { passphrase
           openOn := fun p => launch <| [("MAILVAULT_TEST_ORIGIN", origin)] ++ (if p.new then [("MAILVAULT_TEST_RESET", "1")] else []) ++
             (match p.chooses with | some f => [("LEANNATIVE_PICK", f)] | none => []) ++
             (if p.person then [("MAILVAULT_TEST_PERSON", "1")] else []) ++
             (if p.slowDownload then [("MAILVAULT_TEST_PAGE", "4"), ("MAILVAULT_TEST_HOLD", "1")] else [])
           deliver := fun _ to mail => do
             let file := (System.FilePath.mk out) / s!"{name}-{← IO.monoMsNow}.eml"
             IO.FS.writeFile file mail
             let r ← IO.Process.output { cmd := "/usr/bin/curl", args := #["-sS", "-f", "-X", "POST", "--data-binary", s!"@{file}", s!"{origin}/local/arrive?to={query to}"] }
             if r.exitCode != 0 then throw (IO.userError "the vault did not take the mail")
           outbox := curl s!"{origin}/local/mail"
           nextSending := fun how => discard (curl s!"{origin}/local/mail?next={how}")
           browserInFront := return false
           leaveBrowser := pure ()
           lose := do recordAction "the connection is lost"; hook "off" out
           regain := do recordAction "the connection is back"; hook "on" out
           owner := fun args => do
             let r ← IO.Process.run { cmd := "/bin/bash", args := #["-c", "printf '%s\\n' \"$0\" | \"$@\" 2>/dev/null", passphrase,
               (System.FilePath.mk (← env! "MAILVAULT_UI_FIXTURE")).parent.get!.parent.get! / "lean/.lake/build/bin/mvault" |>.toString, "--origin", origin, "--stdin"] ++ args.toArray }
             return r.trimAscii.toString
           asker := fun who args => do
             let mvault := (System.FilePath.mk (← env! "MAILVAULT_UI_FIXTURE")).parent.get!.parent.get! / "lean/.lake/build/bin/mvault" |>.toString
             let child ← IO.Process.spawn { cmd := mvault, args := #["--origin", origin, "--stdin", "--as", who, "ask"] ++ args.toArray, stdin := .null, stdout := .piped, stderr := .null }
             return do
               let said ← child.stdout.readToEnd
               discard child.wait
               return said.trimAscii.toString }
where
  curl (url : String) : IO String := IO.Process.run { cmd := "/usr/bin/curl", args := #["-sS", "-f", url] }
  hook (what out : String) : UI Unit := do
    let r ← IO.Process.output { cmd := ← env! "MAILVAULT_UI_FIXTURE", args := #[what, s!"{out}/vaults/{name}"] }
    if r.exitCode != 0 then failure s!"local-vault {what}: {r.stderr}"

end Day
