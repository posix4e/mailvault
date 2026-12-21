import App

/-! # The app with all the mail there is

A vault of 400,000 messages. What is done at every keystroke, tap and minute may not go through them all. -/

open MV Lean

namespace LoadTest
def HOUR : Nat := 3600000
def T0 : Nat := 1797530000000
def N : Nat := 400000

def hexId (n : Nat) : String := let s := String.ofList (Nat.toDigits 16 n); String.ofList (List.replicate (32 - s.length) '0') ++ s
def row (n : Nat) : Row :=
  { id := hexId n, seq := n, sent := n % 50 == 0, arrived := T0 - n * 600000, size := 5000, addresses := [if n % 3 == 0 then "me@mine.example" else "hub@mine.example"]
    marks := { done := if n % 4 == 0 then some T0 else none, toread := if n % 1000 == 1 then some T0 else none, snooze := if n % 5000 == 2 then some (T0 + HOUR) else none, expires := if n < 5000 then some (T0 + n * HOUR) else none, kept := n ≥ 5000 }
    env := some { sender := { name := s!"Person {n % 3000}", address := s!"p{n % 3000}@x.example" }, to := [{ name := "Me", address := "me@mine.example" }], cc := [], more := 0, subject := s!"Subject {n}", preview := "Words of a message, as they begin.", attachments := [], unparsed := false } }

def size (m : Model) : Nat := (view m).toWire.toJson.compress.length

/-- The time of one update and of drawing the screen after it, the best of a few. -/
def timed (what : String) (most : Nat) (m : Model) (msgs : List Msg) : IO (Model × Bool) := do
  let mut m := m
  let mut best := 1000000
  for msg in msgs do
    let t ← IO.monoMsNow
    let (m', _) := stepAll msg m
    let n := size m'
    if n == 0 then IO.println "nothing drawn"
    let took := (← IO.monoMsNow) - t
    best := min best took
    m := m'
  let ok := best ≤ most
  IO.println s!"{if ok then "ok  " else "FAIL"} {what}: {best} ms (at most {most})"
  return (m, ok)
end LoadTest

open LoadTest in
def main (args : List String) : IO UInt32 := do
  let most (n : Nat) : Nat := if args.contains "--only-show" then 1000000 else n
  let held := (List.range N).foldl (init := ({} : Held)) fun h i => h.put (row (i + 1))
  let me : Senders := { domains := ["mine.example"], addresses := ["me@mine.example", "hub@mine.example"], accounts := [] }
  let m : Model := { (default : Model) with phase := .opened, idiom := "mac", now := T0, net := .ok, held, senders := me, prefs := { sender := "me@mine.example" }, me := "x", gen := 1, counts := Lst.every.map fun l => (l.key, 1000) }
  let mut bad := 0
  let letters := (List.range 6).map fun i => String.ofList (List.replicate (i + 1) 'a')
  let (m, _) ← timed "first drawing" 1000000 m [.dismiss]
  let (w, ok0) ← timed "a new message" (most 900) m [.write]
  for (what, part) in [("a letter in To", Part.to), ("a letter in the subject", .subject), ("a letter in the text", .text)] do
    let (_, ok) ← timed what (most 60) w (letters.map (Msg.type part))
    unless ok do bad := bad + 1
  let (l, _) ← timed "sender's name open" 1000000 w [.lines]
  let (_, ok1) ← timed "a letter in the name" (most 60) l (letters.map (Msg.type .name))
  let (o, ok2) ← timed "a message opened" (most 200) m [.select (hexId 1), .select (hexId 3), .select (hexId 5)]
  let (_, ok3) ← timed "the next one, by its key" (most 200) o [.move true, .move true, .move true]
  let (_, ok4) ← timed "marked done" (most 200) m [.act .done [hexId 1], .act .done [hexId 3], .act .done [hexId 5]]
  let (_, ok5) ← timed "another list" (most 900) m [.goTo .toread, .goTo .inbox, .goTo .sent, .goTo .inbox]
  let (_, ok6) ← timed "a minute passing" (most 60) m [.host (.front (T0 + 60000)), .host (.front (T0 + 120000))]
  for ok in [ok0, ok1, ok2, ok3, ok4, ok5, ok6] do unless ok do bad := bad + 1
  -- what waits, looked up for each message: 40 parts of 500 waiting offline, and one part on its way (BULK-10)
  for (what, parts, most') in [("20,000 ids waiting", 40, 500), ("one part on its way", 1, 500)] do
    let ops : List Op := (List.range parts).map fun p => { id := s!"op-{p}", what := .act .done ((List.range 500).map fun i => hexId (p * 500 + i + 1)), made := T0, usual := T0 }
    let t ← IO.monoMsNow
    let h ← IO.lazyPure fun _ => m.held.setOps ops []
    let built := (← IO.monoMsNow) - t
    let t ← IO.monoMsNow
    let marked ← IO.lazyPure fun _ => h.rows.fold (init := 0) fun n _ r => if (h.marks r).done.isSome then n + 1 else n
    let tMarks := (← IO.monoMsNow) - t
    let t ← IO.monoMsNow
    let counted ← IO.lazyPure fun _ => Lst.every.foldl (fun n l => n + ({ m with held := h } : Model).count l) 0
    let tCount := (← IO.monoMsNow) - t
    let ok := marked > 0 && counted > 0 && built ≤ most 200 && tMarks ≤ most most' && tCount ≤ most 200
    IO.println s!"{if ok then "ok  " else "FAIL"} {what}: made ready in {built} ms, every message's marks in {tMarks} ms, every count in {tCount} ms (at most 200, {most'}, 200)"
    unless ok do bad := bad + 1
  -- a device that holds all of it on disk, as the owner's did before devices kept only recent mail
  let dir := System.FilePath.mk s!"/tmp/loadtest-{← IO.monoMsNow}"
  IO.FS.createDirAll dir
  MV.folder.set (dir, dir / "scratch")
  let line (n : Nat) : String := (Json.mkObj [("row", Json.mkObj [("id", hexId n), ("state", "live"), ("epoch", toJson (1 : Nat)), ("envelope", "AAAA"), ("seq", toJson n),
    ("folder", "in"), ("arrived", toJson (T0 - n * 600000)), ("size", toJson (5000 : Nat)), ("addresses", toJson ["me@mine.example"]), ("done", toJson T0),
    ("expires", if n % 20 == 0 then toJson (T0 + 90 * 86400000) else Json.null), ("kept", toJson (n % 20 != 0))])]).compress
  let h ← IO.FS.Handle.mk (dir / "journal") .write
  for n in List.range N do h.putStrLn (line (n + 1))
  h.flush
  let t ← IO.monoMsNow
  let k ← MV.load [] T0
  let took := (← IO.monoMsNow) - t
  let left := (← IO.FS.readFile (dir / "journal")).splitOn "\n" |>.length
  -- what expires is not held for that: Expiring pages from the vault (BULK-10)
  let ok := k.held.rows.size == 3000 && left < 30000
  IO.println s!"{if ok then "ok  " else "FAIL"} starting with {N} messages on disk keeps {k.held.rows.size} and its journal {left - 1} lines: {took} ms"
  unless ok do bad := bad + 1
  let t ← IO.monoMsNow
  let k2 ← MV.load [] T0
  let again := (← IO.monoMsNow) - t
  let ok := k2.held.rows.size == k.held.rows.size && again ≤ most 5000
  IO.println s!"{if ok then "ok  " else "FAIL"} and the next start: {again} ms (at most {most 5000})"
  unless ok do bad := bad + 1
  IO.FS.removeDirAll dir
  -- real mail, really sealed, three lines of the journal for each message: a start, the rest opened, and the next start (LST-21)
  let dir := System.FilePath.mk s!"/tmp/loadtest-start-{← IO.monoMsNow}"
  IO.FS.createDirAll dir
  MV.folder.set (dir, dir / "scratch")
  let M := 600
  let e ← (Vault.Epoch.begin 1 : IO _)
  let d : Vault.Device := { id := "dev", secret := .empty, key := ← CryptoKit.PrivateKey.generate, ring := [e] }
  let h ← IO.FS.Handle.mk (dir / "journal") .write
  for n in List.range M do
    let id := hexId (n + 1)
    let plain := (Json.mkObj [("from", Json.mkObj [("name", s!"Person {n}"), ("address", s!"p{n}@x.example")]), ("subject", s!"Subject {n}"), ("preview", "Words of a message")]).compress.toUTF8
    let some sealed ← e.key.publicKey.seal "MailVault 3".toUTF8 s!"envelope\n{id}\n1".toUTF8 plain | IO.println "FAIL sealing"; return 1
    let line := (Json.mkObj [("row", Json.mkObj [("id", id), ("state", "live"), ("epoch", toJson (1 : Nat)), ("envelope", Vault.toBase64 sealed), ("seq", toJson (n + 1)),
      ("folder", "in"), ("arrived", toJson (T0 - n * 600000)), ("size", toJson (5000 : Nat)), ("addresses", toJson ["me@mine.example"])])]).compress
    for _ in [0, 1, 2] do h.putStrLn line
  h.flush
  MV.mine.set (some { origin := "", device := d })
  let whole (h : Held) : Nat := h.rows.fold (init := 0) fun n _ r => if r.env.isSome then n + 1 else n
  let t ← IO.monoMsNow
  let k ← MV.load d.ring T0 (← MV.readOpened d.key)
  let first := (← IO.monoMsNow) - t
  let ok := k.held.rows.size == M && whole k.held == MV.FIRST && k.later.size == M - MV.FIRST && k.news
  IO.println s!"{if ok then "ok  " else "FAIL"} a first start with {M} sealed messages, three lines each, opens {whole k.held} and leaves {k.later.size} for afterwards: {first} ms [LST-21]"
  unless ok do bad := bad + 1
  let got ← IO.mkRef ((0 : Nat), false)
  let t ← IO.monoMsNow
  MV.openRest d k fun rows w => got.modify fun (n, _) => (n + (rows.filter (·.env.isSome)).length, w)
  let rest := (← IO.monoMsNow) - t
  let ok := (← got.get) == (M - MV.FIRST, true) && (← (dir / "rows").pathExists)
  IO.println s!"{if ok then "ok  " else "FAIL"} the rest, each opened once, and kept in one sealed file: {rest} ms [LST-21]"
  unless ok do bad := bad + 1
  let t ← IO.monoMsNow
  let k2 ← MV.load d.ring T0 (← MV.readOpened d.key)
  let next := (← IO.monoMsNow) - t
  let ok := whole k2.held == M && k2.later.isEmpty && !k2.news && next ≤ most 2000
  IO.println s!"{if ok then "ok  " else "FAIL"} the next start has all {whole k2.held} from that file and opens none: {next} ms (at most {most 2000}) [LST-21]"
  unless ok do bad := bad + 1
  let other ← MV.readOpened (← CryptoKit.PrivateKey.generate)
  let text := String.fromUTF8? (← IO.FS.readBinFile (dir / "rows"))
  let shows : Bool := match text with | some t => decide ((t.splitOn "Subject").length > 1) | none => false
  let ok := other.isEmpty && !shows
  IO.println s!"{if ok then "ok  " else "FAIL"} without this device's key the file says nothing [LST-21, KEY-08]"
  unless ok do bad := bad + 1
  -- the senders ruled on are written to the journal again at every sync: 200 lines of 50 sealed senders are 50 opens, not 10,000
  let mut sealedSenders : Array Json := #[]
  for n in List.range 50 do
    let mark := s!"mark{n}"
    let some sealed ← e.key.publicKey.seal "MailVault 3".toUTF8 s!"sender\n{mark}\n1".toUTF8 s!"s{n}@x.example".toUTF8 | IO.println "FAIL sealing"; return 1
    sealedSenders := sealedSenders.push (Json.mkObj [("mark", mark), ("epoch", toJson (1 : Nat)), ("sealed", Vault.toBase64 sealed), ("what", "block")])
  let h ← IO.FS.Handle.mk (dir / "journal") .append
  for _ in List.range 200 do h.putStrLn (Json.mkObj [("rulings", Json.arr sealedSenders)]).compress
  h.flush
  let t ← IO.monoMsNow
  let k4 ← MV.load d.ring T0 (← MV.readOpened d.key)
  let took := (← IO.monoMsNow) - t
  let ok := k4.rulings.length == 50 && whole k4.held == M && took ≤ most 600
  IO.println s!"{if ok then "ok  " else "FAIL"} 200 journal lines of 50 senders ruled on: the last is opened, {k4.rulings.length} senders, {took} ms (at most {most 600}) [LST-21]"
  unless ok do bad := bad + 1
  -- an old journal is mostly lines that say nothing any more, and the vault's answers are among them: a start writes it
  -- again with a line for each message, and what was answered is in that line (LST-21)
  let op : Op := { id := "op-1", what := .act .done [hexId 1, hexId 2], made := T0, usual := T0 }
  let h ← IO.FS.Handle.mk (dir / "journal") .append
  h.putStrLn op.line.compress
  h.putStrLn (Json.mkObj [("acked", Json.mkObj [("op", "op-1"), ("changed", toJson [hexId 1, hexId 2])])]).compress
  let waits : Op := { id := "op-2", what := .act .toread [hexId 3], made := T0, usual := T0 }
  h.putStrLn waits.line.compress
  for n in List.range 1500 do h.putStrLn (Json.mkObj [("seq", toJson (M + n))]).compress
  h.flush
  let count : IO Nat := do return ((← IO.FS.readFile (dir / "journal")).splitOn "\n").filter (!·.isEmpty) |>.length
  let was ← count
  let k5 ← MV.load d.ring T0 (← MV.readOpened d.key)
  let now ← count
  let t ← IO.monoMsNow
  let k6 ← MV.load d.ring T0 (← MV.readOpened d.key)
  let took := (← IO.monoMsNow) - t
  let done (k : MV.Kept) (n : Nat) : Bool := ((k.held.rows[hexId n]?).bind (·.marks.done)).isSome
  let same := k6.held.rows.fold (init := true) fun ok id r => ok && (k5.held.rows[id]?).map (·.marks) == some r.marks
  let ok := was > 2000 && now ≤ M + 10 && done k5 1 && done k6 1 && done k6 2 && !done k6 3 && same && k6.held.rows.size == M && whole k6.held == M
    && k6.held.ops.map (·.id) == ["op-2"] && k6.rulings.length == 50 && took ≤ most 2000
  IO.println s!"{if ok then "ok  " else "FAIL"} a journal of {was} lines is written again as {now}, what the vault answered is still so, what waits still waits, and the start after it takes {took} ms (at most {most 2000}) [LST-21]"
  unless ok do bad := bad + 1
  -- the search words are put together once in an hour, also when the app was ended and started in between (LST-21)
  let d1 ← MV.tidyDue T0
  let d2 ← MV.tidyDue (T0 + 60000)
  MV.tidied'.set 0
  let d3 ← MV.tidyDue (T0 + 120000)
  let d4 ← MV.tidyDue (T0 + MV.HOUR + 1)
  let ok := d1 && !d2 && !d3 && d4
  IO.println s!"{if ok then "ok  " else "FAIL"} a start within the hour does not put the search words together again [LST-21, SRCH-08]"
  unless ok do bad := bad + 1
  MV.began.set (← IO.monoMsNow)
  MV.note "a part" 12 (some 3)
  let log := (← IO.FS.readFile (dir / "start.log"))
  let ok := (log.splitOn "a part: 12 ms, 3").length == 2
  IO.println s!"{if ok then "ok  " else "FAIL"} what a start did is written with its time and its count, and nothing else [LST-21, SEAL-07]"
  unless ok do bad := bad + 1
  MV.mine.set none
  let k3 ← MV.load d.ring T0
  MV.openRest d k3 fun _ _ => got.set (0, false)
  let ok := (← got.get) == (M - MV.FIRST, true)
  IO.println s!"{if ok then "ok  " else "FAIL"} a device that was locked meanwhile opens nothing more [LST-21, KEY-08]"
  unless ok do bad := bad + 1
  IO.FS.removeDirAll dir
  IO.println (if bad == 0 then "loadtest: all hold" else s!"loadtest: {bad} FAILED")
  return if bad == 0 then 0 else 1
