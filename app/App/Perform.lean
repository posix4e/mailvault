import LeanNative.Native.Client.Auth
import LeanNative.Native.Client.Calendar
import LeanNative.Native.Client.Document
import LeanNative.Native.Client.HttpRequest
import LeanNative.Native.Client.Keychain
import LeanNative.Native.Client.Mac
import LeanNative.Native.Client.Pick
import LeanNative.Native.Client.Push
import LeanNative.Native.Client.WebAuth
import App.Access
import App.Judge
import Vault.Ask
import App.Letter
import App.View
import Std.Time

/-! # What the app does in the world

Each command runs here, the slow ones on a thread of their own, and says what came of it with a `Host` message. What is
kept: this device's key and credential in the Keychain; everything else in one folder, where mail is as the vault sent
it, sealed (SEAL-06). Nothing that went wrong is written out with its own words: they can hold mail (SEAL-07). -/

namespace MV
open Lean LeanNative LeanNative.Native Vault

abbrev Fx := Effects Host

def SERVICE : String := "com.example.mailvault.v3"
def RECENT : Nat := 500

/-- What only a Debug build listens to, for the journeys. -/
structure Test where
  origin : Option String := none
  page : Nat := 100
  hold : Bool := false
  /-- A folder of the test's own, inside the app's: a Mac's sandbox lets it write nowhere else. -/
  home : Option System.FilePath := none
  /-- Files in that folder in place of the Keychain: a build that no team has signed is given none. -/
  noKeychain : Bool := false
  /-- A Debug build's journey stands for the person where Allow asks for Face ID, Touch ID or the passcode: the
  system's own sheet cannot be typed in by a test. -/
  person : Bool := false
  deriving Inhabited

structure Mine where
  origin : String
  device : Device

initialize mine : IO.Ref (Option Mine) ← IO.mkRef none
initialize signed : IO.Ref (Option Access.Tokens) ← IO.mkRef none
initialize test : IO.Ref Test ← IO.mkRef {}
/-- Whether the vault was given the address for notices since the app started, or since this device was made. -/
initialize announced : IO.Ref Bool ← IO.mkRef false
initialize folder : IO.Ref (System.FilePath × System.FilePath) ← IO.mkRef (("" : System.FilePath), ("" : System.FilePath))
/-- The last edit of each draft that waits to settle. A letter's wait ends quietly when another letter came after it: a
message from each would draw the whole screen again, one per letter, while the person is still typing. -/
initialize settling : IO.Ref (List (String × Nat)) ← IO.mkRef []

/-! ## The shell's things -/

/-- What came of a request, to go on from either way. (Not an `Except`: in `Ask` that would be a request again.) -/
inductive Came (α : Type) where
  | got (a : α)
  | not (f : Failure)
def attempt (x : Vault.Ask α) : IO (Came α) := do
  match ← x.run with
  | .ok a => return .got a
  | .error f => return .not f

def call (fx : Fx) (r : Client.Request α) : IO (Client.Result α) := do return r.read (← IO.wait (← fx.ask r.capability r.args))

def now : IO Nat := do return (← Std.Time.Timestamp.now).toMillisecondsSinceUnixEpoch.val.toNat

/-- How far the device's clock is ahead of UTC, now or at a time to come: a clock changes twice a year. -/
def zoneAt (fx : Fx) (t : Option Nat := none) : IO Int := do
  let j ← IO.wait (← fx.ask "timezone" (Json.mkObj ((t.map fun t => ("at", toJson (t / 1000))).toList)))
  return ((j.getObjValAs? Int "offset").toOption.getD 0) * 1000

def http (fx : Fx) : Access.Http := fun method url headers body => do
  let pairs := (List.range (headers.size / 2)).map fun i => (headers[2 * i]!, headers[2 * i + 1]!)
  let sent := if body.isEmpty then none else some body
  match ← call fx (Client.Http.send { url, httpMethod := method, headers := pairs, body := sent, maxBytes := 60000000, timeout := some 60 }) with
  | .ok r =>
    -- a 401 that is not the vault's own words is Cloudflare Access saying that the sign-in has run out
    let ours := (String.fromUTF8? r.body).any (·.startsWith "{\"ok\":")
    return (if r.status == 401 && !ours then 302 else r.status, r.body)
  | .error e => throw (IO.userError e.name)

def item (key : String) : Client.Keychain.Item := { key, service := some SERVICE }
def standIn (key : String) : IO (Option System.FilePath) := do let t ← test.get; return if t.noKeychain then t.home.map (· / s!"keychain-{key}") else none
def readItem (fx : Fx) (key : String) : IO (Option Json) := do
  if let some f ← standIn key then return (← (try some <$> IO.FS.readFile f catch _ => pure none)).bind fun t => (Json.parse t).toOption
  match ← call fx (Client.Keychain.getText (item key)) with
  | .ok (some t) => return (Json.parse t).toOption
  | _ => return none
/-- Whether the Keychain gives what it has. It does not while the phone's screen is locked, and a notice wakes the app
then too (NTF-04). -/
def keysOpen (fx : Fx) : IO Bool := do
  if (← standIn "device").isSome then return true
  match ← call fx (Client.Keychain.getText (item "device")) with
  | .error e => return e.code != some Client.Keychain.errSecInteractionNotAllowed
  | .ok _ => return true
def writeItem (fx : Fx) (key : String) (j : Json) : IO Unit := do
  if let some f ← standIn key then IO.FS.writeFile f j.compress; return
  match ← call fx (Client.Keychain.set (item key) j.compress.toUTF8) with
  | .ok _ => pure ()
  | .error _ => throw (IO.userError "the Keychain refused")
def dropItem (fx : Fx) (key : String) : IO Unit := do
  if let some f ← standIn key then (try IO.FS.removeFile f catch _ => pure ()); return
  discard <| call fx (Client.Keychain.delete (item key))

/-! ## Files -/

def root : IO System.FilePath := return (← folder.get).1
def scratch : IO System.FilePath := return (← folder.get).2

def readJson (f : System.FilePath) : IO (Option Json) := do
  try return (Json.parse (← IO.FS.readFile f)).toOption catch _ => return none

/-- Whole or not at all: written beside, then put in its place. -/
def writeWhole (f : System.FilePath) (b : ByteArray) : IO Unit := do
  let beside := f.addExtension "new"
  IO.FS.writeBinFile beside b
  IO.FS.rename beside f

def clear (dir : System.FilePath) : IO Unit := do
  try IO.FS.removeDirAll dir catch _ => pure ()
  IO.FS.createDirAll dir

/-! ## What a start did, and how long each part took (LST-21)

`start.log`, beside the journal, begun anew at each start: for each part, the milliseconds since the start, its name,
how long it took, and how many things it dealt with. Names are this file's own words and the rest is numbers: nothing
of any mail is in it (SEAL-07). The same lines go to the standard error, for a start from a terminal. -/

initialize began : IO.Ref Nat ← IO.mkRef 0
initialize notes : IO.Ref Nat ← IO.mkRef 0

def note (what : String) (took : Nat) (count : Option Nat := none) : IO Unit := do
  try
    if (← notes.get) ≥ 400 then return
    notes.modify (· + 1)
    let line := s!"{(← IO.monoMsNow) - (← began.get)} {what}: {took} ms" ++ (match count with | some n => s!", {n}" | none => "")
    IO.eprintln s!"mailvault start: {line}"
    let h ← IO.FS.Handle.mk ((← root) / "start.log") .append
    h.putStrLn line
  catch _ => pure ()

def timed (what : String) (work : IO α) (count : α → Option Nat := fun _ => none) : IO α := do
  let t ← IO.monoMsNow
  let a ← work
  note what ((← IO.monoMsNow) - t) (count a)
  return a

/-- The lines of the journal, less a last one that was cut short. -/
def journal : IO (Array Json) := do
  let text ← try IO.FS.readBinFile ((← root) / "journal") catch _ => return #[]
  let mut out := #[]
  for l in ((String.fromUTF8? text).getD "").splitOn "\n" do
    unless l.isEmpty do if let .ok j := Json.parse l then out := out.push j
  return out

/-- Held while the sign-in is renewed. -/
initialize renewing : Std.BaseMutex ← Std.BaseMutex.new
/-- One writer at a time: mail is put down by the screen's thread and drafts by it too, but also by others. -/
initialize writing : Std.Mutex Unit ← Std.Mutex.new ()

def append (lines : List Json) : IO Unit := writing.atomically do
  let h ← IO.FS.Handle.mk ((← root) / "journal") .append
  h.putStr (String.join (lines.map fun l => l.compress ++ "\n"))
  h.flush

/-- The journal without its mail and how far the log was followed: what waits, drafts and the rest stay. -/
def forgetMail : IO Unit := writing.atomically do
    let lines ← journal
    let keep := lines.filter fun l => !["row", "seq", "floor"].any fun k => (l.getObjVal? k).toOption.isSome
    writeWhole ((← root) / "journal") (String.join (keep.toList.map fun l => l.compress ++ "\n")).toUTF8

/-- The journal again with only what still counts: a message's last line, and the last of each other kind. Operations that
the vault has answered go, with their answers. -/
def tidied (lines : Array Json) (held : Held) : Array Json := Id.run do
  let mut seen : Std.HashSet String := {}
  let mut out : List Json := []
  for l in lines.reverse do
    -- a draft that was sent or thrown away is told of by its last line
    if let some id := (l.getObjValAs? String "nopaper").toOption then seen := seen.insert ("paper " ++ id); continue
    -- an action on many messages: its first line, its last of how far it came, and each of the marks it found, while it is kept
    let bulk := ["bulk", "bulkAt", "bulkWas", "bulkMore"].findSome? fun k => (l.getObjVal? k).toOption.bind fun b => do
      let id ← (b.getObjValAs? String "id").toOption
      return (k, id, (b.getObjValAs? String "op").toOption.getD "")
    if let some (k, id, op) := bulk then
      let key := s!"{k} {id} {op}"
      unless seen.contains key || !held.bulks.any (·.id == id) do
        seen := seen.insert key
        out := l :: out
      continue
    let key := if let some id := ((l.getObjVal? "paper").toOption.bind fun r => (r.getObjValAs? String "id").toOption) then some ("paper " ++ id) else if let some id := ((l.getObjVal? "row").toOption.bind fun r => (r.getObjValAs? String "id").toOption) then
        (if held.rows.contains id then some ("row " ++ id) else none)
      else ["seq", "floor", "counts", "prefs", "senders", "dropped", "rulings", "boxes", "splits", "splitCounts"].find? fun k => (l.getObjVal? k).toOption.isSome
    match key with
    | some k => unless seen.contains k do
        seen := seen.insert k
        -- a row's marks as they are now: what the vault answered since the line was written goes with its answer, so the
        -- line says it itself
        let now := do
          let item ← (l.getObjVal? "row").toOption
          let r ← held.rows[(← (item.getObjValAs? String "id").toOption)]?
          return Json.mkObj [("row", Row.itemNow item r.marks)]
        out := now.getD l :: out
    | none => pure ()
  return out.toArray ++ (held.ops.map (·.line)).toArray

structure Kept where
  held : Held := {}
  counts : List (String × Nat) := []
  prefs : Prefs := {}
  papers : List Paper := []
  dropped : List (String × Nat) := []
  senders : Senders := {}
  rulings : List Ruling := []
  boxes : List String := []
  splits : List Split := []
  splitCounts : List (String × Nat × Nat) := []
  /-- What the vault said of the messages that are held but not opened yet, in the order to open them (LST-21). -/
  later : Array Json := #[]
  /-- What the vault said of every message held, and what is opened of them so far: kept for the next start. -/
  items : Array Json := #[]
  had : Had := {}
  /-- Something was opened that the file of opened rows does not have. -/
  news : Bool := false

/-- How many messages a start opens before it shows its list: more than a screen holds. -/
def FIRST : Nat := 60

def countsOf (j : Json) : List (String × Nat) := Lst.every.filterMap fun l => (j.getObjValAs? Nat l.key).toOption.map (l.key, ·)

def prefsOf (j : Json) : Prefs :=
  { expiryDays := (j.getObjValAs? Nat "expiryDays").toOption.getD 90, swipeLeft := (j.getObjValAs? String "swipeLeft").toOption.getD "snooze",
    swipeRight := (j.getObjValAs? String "swipeRight").toOption.getD "done", gmailArchive := (j.getObjValAs? Bool "gmailArchive").toOption.getD false, gmailArrive := (j.getObjValAs? Bool "gmailArrive").toOption.getD false
    junkCheck := (j.getObjValAs? Bool "junkCheck").toOption.getD true, junkAuto := (j.getObjValAs? Bool "junkAuto").toOption.getD true, sender := (j.getObjValAs? String "sender").toOption.getD ""
    afterLeave := (j.getObjValAs? String "afterLeave").toOption.getD "done", gmailTrash := (j.getObjValAs? Bool "gmailTrash").toOption.getD false
    undoSeconds := (j.getObjValAs? Nat "undoSeconds").toOption.getD 8, sendDone := (j.getObjValAs? Bool "sendDone").toOption.getD false }

/-! ## Drafts on disk: sealed, as mail is, by the device itself -/

def fateJson : Fate → Json
  | .draft => .null
  | .leaving s _ => Json.arr #["leaving", s] | .asked s => Json.arr #["asked", s] | .unknown s => Json.arr #["unknown", s]

def fateOf (j : Json) : Fate :=
  let a := j.getArr?.toOption.getD #[]
  let s := (a.getD 1 .null).getStr?.toOption.getD ""
  match (a.getD 0 .null).getStr?.toOption with
  | some "leaving" => .leaving s true | some "asked" => .asked s | some "unknown" => .unknown s | _ => .draft

def paperLine (ring : Ring) (p : Paper) : IO (Option Json) := do
  let some e := ring.newest | return none
  let some sealed ← sealDraft e.number e.key.publicKey p.id p.draft | return none
  return some (Json.mkObj [("paper", Json.mkObj [("id", p.id), ("version", p.version), ("dirty", p.dirty), ("fate", fateJson p.fate), ("why", p.why), ("changed", p.changed),
    ("epoch", e.number), ("sealed", toBase64 sealed)])])

def paperOf? (ring : Ring) (j : Json) : Option Paper := do
  let get (α) [FromJson α] (k : String) : Option α := (j.getObjValAs? α k).toOption
  let id ← get String "id"
  let draft ← openDraft ring id (← get Nat "epoch") (← ofBase64? (← get String "sealed"))
  return { id, draft, version := ← get Nat "version", edits := if (get Bool "dirty").getD false then 1 else 0, fate := fateOf ((j.getObjVal? "fate").toOption.getD .null)
           why := (get String "why").getD "", changed := (get Nat "changed").getD 0 }

def sendersJson (s : Senders) : Json := Json.mkObj [("domains", toJson s.domains), ("accounts", toJson s.accounts), ("addresses", toJson s.addresses)]
def sendersOf (j : Json) : Senders := { domains := (j.getObjValAs? (List String) "domains").toOption.getD [], accounts := (j.getObjValAs? (List (String × Bool)) "accounts").toOption.getD [],
                                           addresses := (j.getObjValAs? (List String) "addresses").toOption.getD [] }

/-- Senders the owner ruled on, as the vault has them: sealed, also here on disk. -/
def rulingsOf (ring : Ring) (j : Json) : List Ruling := (j.getArr?.toOption.getD #[]).toList.filterMap fun r => do
  let mark ← (r.getObjValAs? String "mark").toOption
  let epoch ← (r.getObjValAs? Nat "epoch").toOption
  let plain ← (← ring.at epoch).key.open "MailVault 3".toUTF8 s!"sender\n{mark}\n{epoch}".toUTF8 (← ofBase64? (← (r.getObjValAs? String "sealed").toOption))
  return { mark, sender := ← String.fromUTF8? plain, block := (r.getObjValAs? String "what").toOption == some "block", caught := (r.getObjValAs? Nat "caught").toOption.getD 0 }

/-- The pinned splits, as the vault has them: sealed, also here on disk (SPL-03). -/
def splitsOf (ring : Ring) (j : Json) : List Split := (j.getArr?.toOption.getD #[]).toList.filterMap fun s => do
  let id ← (s.getObjValAs? String "id").toOption
  return { id, line := ← openSplit ring id (← (s.getObjValAs? Nat "epoch").toOption) (← ofBase64? (← (s.getObjValAs? String "sealed").toOption)) }

/-! ## What was opened, kept for the next start (LST-21)

One file, `rows`: every held message's envelope and findings as they were opened, packed and sealed once with a key
made from this device's own. A start opens that one file and not each message. The key is nowhere but in the device's
key, which goes from the Keychain at lock and sign out, so a locked device cannot read the file (KEY-08). The journal
stays the truth: a file that does not open, or lacks a message, only means that the message is opened as before. -/

def rowsKey (device : CryptoKit.PrivateKey) : Option CryptoKit.SymmetricKey :=
  (CryptoKit.hkdf device.toBytes .empty "MailVault 3 rows opened on this device".toUTF8 32).bind CryptoKit.SymmetricKey.ofBytes?

def ROWS_AAD : ByteArray := "MailVault 3 rows".toUTF8

def readOpened (device : CryptoKit.PrivateKey) : IO Had := do
  let some key := rowsKey device | return {}
  let bytes ← try IO.FS.readBinFile ((← root) / "rows") catch _ => return {}
  if bytes.size < 12 + 16 then return {}
  let nonceSpan := ByteSpan.ofOffLen bytes 0 12
  let ctSpan := ByteSpan.ofOffLen bytes 12 (bytes.usize - 12)
  let some text := ((key.openSpan bytes nonceSpan ROWS_AAD bytes ctSpan).bind (CryptoKit.unpacked ·)).bind String.fromUTF8? | return {}
  return (text.splitOn "\n").foldl (init := {}) fun had line => match Json.parse line with
    | .ok (.arr #[.str sealed, plain]) => had.insert sealed plain
    | _ => had

/-- Only what the held messages say: what has left the device leaves the file. -/
def writeOpened (device : CryptoKit.PrivateKey) (items : Array Json) (had : Had) : IO Unit := do
  let some key := rowsKey device | return
  let sealedOf (j : Json) : List String := ((j.getObjValAs? String "envelope").toOption.toList) ++
    (((j.getObjVal? "verdict").toOption.bind fun v => (v.getObjValAs? String "why").toOption).toList)
  let lines := items.toList.flatMap fun j => (sealedOf j).filterMap fun s => had[s]?.map fun plain => (Json.arr #[.str s, plain]).compress
  let nonce ← CryptoKit.random 12
  let some packed := CryptoKit.packed ("\n".intercalate lines).toUTF8 | return
  let totalLen := 12 + packed.size + 16
  if totalLen ≥ UInt32.size then return
  let (oBuf, dst) ← (CryptoKit.allocMutBuf totalLen.toUSize : BaseIO _)
  let okHead ← (CryptoKit.copySpanInto nonce (ByteSpan.whole nonce) dst 0 : BaseIO _)
  let okSeal ← if okHead then
    (key.sealSpanInto nonce (ByteSpan.whole nonce) ROWS_AAD packed (ByteSpan.whole packed) dst 12 : BaseIO _)
  else pure false
  let some out ← (CryptoKit.finishMutBuf oBuf okSeal : BaseIO _) | return
  writeWhole ((← root) / "rows") out

def load (ring : Ring) (now : Nat) (had : Had := {}) : IO Kept := do
  let size : IO UInt64 := do try return (← ((← root) / "journal").metadata).byteSize catch _ => return 0
  let before ← size
  let lines ← timed "journal read" journal fun l => some l.size
  -- which messages to keep, decided before any is unsealed: unsealing every one of 400,000 took a minute and a half
  let peek := lines.foldl (fun h l => h.line ring l (openIt := false)) ({} : Held)
  let trimmed := peek.trim now (room := 0)
  let keep : Option (Std.HashSet String) := trimmed.map fun h => h.rows.fold (init := {}) fun s id _ => s.insert id
  let cut : Option (Nat × String) := trimmed.bind (·.floor)
  let lines := match keep with
    | none => lines
    | some keep => lines.filter fun l => match ((l.getObjVal? "row").toOption.bind fun r => (r.getObjValAs? String "id").toOption) with
      | some id => keep.contains id
      | none => (l.getObjVal? "floor").toOption.isNone
  let lines := match cut with | some f => lines.push (Json.mkObj [("floor", floorJson (some f))]) | none => lines
  let mut k : Kept := {}
  -- each message's last word from the vault: a start opens no message more than once, and most of them later (LST-21)
  let mut last : Std.HashMap String Json := {}
  -- the senders ruled on and each draft are sealed too, and written again whenever they change: only the last of each
  -- says anything, so only that one is opened. Every line of them was opened once, at every start (LST-21)
  let mut lastRulings : Option Nat := none
  let mut lastSplits : Option Nat := none
  let mut lastPaper : Std.HashMap String Nat := {}
  for h : i in [0:lines.size] do
    let l := lines[i]
    if (l.getObjVal? "rulings").toOption.isSome then lastRulings := some i
    else if (l.getObjVal? "splits").toOption.isSome then lastSplits := some i
    else if let some id := ((l.getObjVal? "paper").toOption.bind fun p => (p.getObjValAs? String "id").toOption) then lastPaper := lastPaper.insert id i
  note "journal lines of senders ruled on" 0 (some (lines.foldl (fun n l => if (l.getObjVal? "rulings").toOption.isSome then n + 1 else n) 0))
  note "journal lines of drafts" 0 (some (lines.foldl (fun n l => if (l.getObjVal? "paper").toOption.isSome then n + 1 else n) 0))
  for h : i in [0:lines.size] do
    let l := lines[i]
    if let some item := (l.getObjVal? "row").toOption then
      if let some id := (item.getObjValAs? String "id").toOption then last := last.insert id item
    if let some c := (l.getObjVal? "counts").toOption then k := { k with counts := countsOf c }
    else if let some p := (l.getObjVal? "prefs").toOption then k := { k with prefs := prefsOf p }
    -- what a device's check once said, kept here before the vault kept one verdict for every device
    else if (l.getObjVal? "labels").toOption.isSome then pure ()
    else if let some r := (l.getObjVal? "rulings").toOption then k := if lastRulings == some i then { k with rulings := rulingsOf ring r } else k
    else if let some s := (l.getObjVal? "splits").toOption then k := if lastSplits == some i then { k with splits := splitsOf ring s } else k
    else if let some c := (l.getObjValAs? (List (String × Nat × Nat)) "splitCounts").toOption then k := { k with splitCounts := c }
    else if let some b := (l.getObjValAs? (List String) "boxes").toOption then k := { k with boxes := b }
    else if let some s := (l.getObjVal? "senders").toOption then k := { k with senders := sendersOf s }
    else if let some d := (l.getObjValAs? (List (String × Nat)) "dropped").toOption then k := { k with dropped := d }
    else if let some id := (l.getObjValAs? String "nopaper").toOption then k := { k with papers := k.papers.filter (·.id != id) }
    else if let some p := (l.getObjVal? "paper").toOption then
      if ((p.getObjValAs? String "id").toOption.bind (lastPaper[·]?)) == some i then
        if let some p := paperOf? ring p then k := { k with papers := p :: k.papers.filter (·.id != p.id) }
    else k := { k with held := k.held.line ring l (openIt := false) (had := had) }
  -- the Inbox's first screen is opened now, and the rest once the list is up, in the Inbox's order and then the others
  let inbox := (k.held.shown .inbox none now).map (·.1.id)
  let listed : Std.HashSet String := inbox.foldl (·.insert ·) {}
  let rest := k.held.rows.fold (init := (#[] : Array (Nat × String))) fun acc id r => if listed.contains id then acc else acc.push (r.arrived, id)
  let order := (inbox ++ (rest.qsort fun a b => a.1 > b.1).map (·.2)).filter fun id => ((k.held.rows[id]?).map (·.later)).getD false
  let first := (order.extract 0 FIRST).toList.filterMap (last[·]?)
  let had := first.foldl (fun had j => (Row.plain ring j had).foldl (fun had (s, p) => had.insert s p) had) had
  let opened := first.filterMap fun j => match Row.ofItem? ring j (had := had) with | some (.ok r) => some r | _ => none
  k := { k with held := k.held.opened opened, later := (order.extract FIRST order.size).filterMap (last[·]?)
                items := k.held.rows.fold (init := #[]) (fun acc id _ => match last[id]? with | some j => acc.push j | none => acc)
                had, news := !order.isEmpty }
  -- lines that say nothing any more are most of an old journal, and reading them was most of a start: 44,879 lines for
  -- 3,307 messages took 3 seconds. It waited for a journal with no answer of the vault's in it, which never came (LST-21)
  if lines.size > 2 * k.held.rows.size + 500 || keep.isSome then
    let fewer := tidied lines k.held
    -- not when a line was added since it was read: that line would be lost, and the next start tidies as well
    timed "journal tidied" (writing.atomically do
      if (← size) == before then writeWhole ((← root) / "journal") (String.join (fewer.toList.map fun l => l.compress ++ "\n")).toUTF8) fun _ => some fewer.size
  return k

/-- Opens what a start left unopened, some at a time on a thread of its own, and stops when the device is locked or signed
out: its key is used only while the device is unlocked with it (LST-21, KEY-08). -/
def openRest (d : Device) (k : Kept) (post : List Row → Bool → IO Unit) : IO Unit := do
  let items := k.later
  let mut had := k.had
  let mut i := 0
  while i < items.size do
    if (← mine.get).isNone then return
    let part := (items.extract i (i + 100)).toList
    for j in part do for (s, p) in Row.plain d.ring j had do had := had.insert s p
    let rows := part.filterMap fun j => match Row.ofItem? d.ring j (had := had) with | some (.ok r) => some r | _ => none
    i := i + 100
    post rows (i ≥ items.size)
  -- kept for the next start, by the device that is still unlocked with this key
  if (← mine.get).isSome then writeOpened d.key k.items had

def openLater (fx : Fx) (d : Device) (k : Kept) : IO Unit := do
  unless k.news do return
  discard <| IO.asTask (prio := .dedicated) (timed "rows opened afterwards" (openRest d k fun rows whole => fx.post (.opened rows whole)) fun _ => some k.later.size)

/-! ## The vault -/

def isHere (origin : String) : Bool :=
  let host := (origin.splitOn "://").getD 1 ""
  host.startsWith "localhost:" || host.startsWith "127.0.0.1:"

/-- The vault, with the owner's sign-in. `ask`: the person is there to sign in if it has run out. -/
def server (fx : Fx) (origin : String) (ask : Bool := false) : Ask Server := do
  let origin := (origin.trimAscii.toString.dropEndWhile (· == '/')).toString
  if isHere origin && (← test.get).origin == some origin then return { origin, http := http fx, access := #[] }
  unless origin.startsWith "https://" do Vault.fail "no-vault" "The vault's address begins with https://."
  let kept ← match ← signed.get with
    | some t => pure (some t)
    | none => pure ((← (readItem fx "sign-in" : IO _)).bind fun j => (fromJson? j : Except String Access.Tokens).toOption)
  let t ← (now : IO _)
  let offline {α : Type} : Ask α := Vault.fail "no-connection" "The sign-in server did not answer. Check the connection."
  -- behind a locked screen a sign-in cannot be read, which is not that there is none; and it is not renewed, since the
  -- new one could not be kept and the old one is no good afterwards
  if kept.all (·.stale t) then unless ← (keysOpen fx : IO _) do Vault.fail "no-connection" "This device's screen is locked."
  let keep (k : Access.Tokens) : IO Unit := do writeItem fx "sign-in" (toJson k); signed.set (some k)
  let fresh ← if kept.isNone then pure none else
    orElse (Access.current renewing (do return (← signed.get) <|> kept) keep (http fx) now) offline
  let tokens ← match fresh, ask with
    | some k, _ => pure k
    | none, false => Vault.fail "sign-in" "Your sign-in to the vault has run out. Sign in again: your mail stays here meanwhile."
    | none, true =>
      let p ← orElse (Access.start (http fx) origin) (Vault.fail "no-vault" "No vault answers at that address, or there is no connection.")
      match ← (call fx (Client.WebAuth.start { url := p.url, callback := .https Access.CALLBACK_HOST Access.CALLBACK_PATH }) : IO _) with
      | .ok back => orElse (do Access.finish (http fx) p back (← now)) (Vault.fail "sign-in" "The sign-in was not completed. Try again.")
      | .error e => if e.kind == .cancelled then Vault.fail "cancelled" "The sign-in was closed." else Vault.fail "sign-in" "The sign-in could not be shown."
  if fresh.isNone then keep tokens else signed.set (some tokens)
  return { origin, http := http fx, access := #["authorization", s!"Bearer {tokens.access}"] }

/-- Runs on a thread of its own. What fails is said with a code and advice, never with an error's own words. -/
def away (fx : Fx) (gen : Nat) (what : String) (work : Ask Unit) : IO Unit := do
  discard <| IO.asTask (prio := .dedicated) do
    match ← timed s!"job {what}" (try work.run catch _ => pure (.error ⟨"failed", "Something went wrong on this device."⟩)) with
    | .ok () => pure ()
    | .error f => if f.code == "revoked" then fx.post .revoked else fx.post (.failed gen what f.code f.advice)

/-- With this device's credential, if it still has one. -/
def vaulted (fx : Fx) (gen : Nat) (what : String) (work : Server → Session → Mine → Ask Unit) : IO Unit := do
  let some m ← mine.get | return
  away fx gen what do work (← server fx m.origin) { credential := m.device.secret, ring := m.device.ring } m

def ringOf (j : Json) (d : Device) : Ask Ring := openRing j d.id d.key

/-- Rows out of the vault's items. A message sealed to a key this device has not heard of means that a new one began:
the keys are fetched again, once. -/
def rowsOf (fx : Fx) (items : Array Json) : Ask (List (Except String Row)) := do
  let some m ← mine.get | return []
  let read (ring : Ring) := items.toList.filterMap (Row.ofItem? ring)
  let rows := read m.device.ring
  (note "rows from the vault, opened" 0 (some items.size) : IO _)
  let unknown := rows.any fun r => match r with | .ok { locked := some (e, _), .. } => (m.device.ring.at e).isNone | _ => false
  if !unknown then return rows
  let j ← keysOf (← server fx m.origin) m.device
  let ring ← ringOf j m.device
  mine.modify fun x => x.map fun x => { x with device := { x.device with ring } }
  writeWhole ((← root) / "keys.json") j.compress.toUTF8
  return read ring

def edgeOf (j : Json) : Edge := do
  match (← (j.getObjValAs? String "next").toOption).splitOn "." with
  | [p, id] => some (← p.toNat?, id)
  | _ => none

def listPage (s : Server) (me : Session) (name : String) (after : Edge) (limit : Nat) : Ask (Array Json × Edge) := do
  let j ← s.json "GET" (s!"/api/list?name={name}&limit={limit}" ++ (after.map fun (p, i) => s!"&after={p}.{i}").getD "") me.credential
  return (← field j "items", edgeOf j)

/-! ## Notices (NTF) -/

/-- There while "Tell me about new mail" is on. With the rest of this vault's on this device, so it goes when they go. -/
def switch : IO System.FilePath := return (← root) / "notices"

/-- Apple's address for this app on this device, given to the vault. -/
def giveAddress (fx : Fx) (s : Server) (me : Session) : Ask Unit := do
  match ← (call fx Client.Push.register : IO _) with
  | .ok t => discard <| s.json "POST" "/api/notify" me.credential (Json.mkObj [("token", t.hex), ("gateway", t.environment.name)]); announced.set true
  | .error _ => Vault.fail "no-address" "Apple did not say where to send notifications. Check the connection and try again."

/-- Once each time the app starts, since Apple may have changed the address; and nobody waits for it. -/
def announce (fx : Fx) (s : Server) (me : Session) : IO Unit := do
  if !(← announced.get) && (← (← switch).pathExists) then
    discard <| IO.asTask (prio := .dedicated) (discard (attempt (giveAddress fx s me)))

def shows (fx : Fx) : IO Bool := do
  match ← call fx Client.Push.permission with | .ok p => return p.shows | .error _ => return false

def tellMe (fx : Fx) (gen : Nat) (on : Bool) : IO Unit := vaulted fx gen "notices" fun s me _ => do
  if on then
    match ← (call fx (Client.Push.ask (badge := false)) : IO _) with
    | .ok true => giveAddress fx s me; IO.FS.writeFile (← switch) ""; fx.post (.notices true true)
    | .ok false => Vault.fail "not-allowed" "This device does not let MailVault show notifications. Allow them in its own Settings, under Notifications, and turn this on again."
    | .error _ => Vault.fail "no-address" "Notifications cannot be turned on here."
  else
    -- the vault first: without it the switch stays as it is, and says why
    discard <| s.json "POST" "/api/notify" me.credential (Json.mkObj [("token", .null)])
    (try IO.FS.removeFile (← switch) catch _ => pure () : IO _)
    discard <| (call fx Client.Push.unregister : IO _)
    announced.set false
    fx.post (.notices false false)

/-- The message a notice is about: its id at the vault, and nothing else is taken from what came. -/
def noticed? (payload : Json) : Option String := do
  let id ← (payload.getObjValAs? String "id").toOption
  if id.length == 32 && id.all (fun c => c.isDigit || ('a' ≤ c && c ≤ 'f')) then some id else none

/-- What can send: asked with the counts, since `mvault` may have set up another domain. -/
def sendersNow (fx : Fx) (gen : Nat) (s : Server) (me : Session) : Ask Unit := do
  let j ← s.json "GET" "/api/senders" me.credential
  let accounts := (← field (α := List Json) j "accounts").filterMap fun a => do return (← (a.getObjValAs? String "address").toOption, (a.getObjValAs? String "state").toOption == some "on")
  fx.post (.senders gen { domains := ← field j "domains", accounts, addresses := ← field j "addresses" })

/-- Every ruling, a page at a time: the vault gives 2,000 to a page, and an owner may know more people than that (BULK-03). -/
def allRulings (get : Option String → Ask Json) : Ask (Array Json) := do
  let mut out := #[]
  let mut after : Option String := none
  for _ in [0:1000] do
    let j ← get after
    out := out ++ (← field (α := Array Json) j "rulings")
    match (j.getObjValAs? String "next").toOption with
    | some n => if after == some n then break else after := some n
    | none => break
  return out

def sortedNow (fx : Fx) (gen : Nat) (s : Server) (me : Session) : Ask Unit := do
  let r := Json.arr (← allRulings fun after => s.json "GET" ("/api/rulings" ++ (after.map (s!"?after={·}")).getD "") me.credential)
  let b := (← field (α := List Json) (← s.json "GET" "/api/boxes" me.credential) "boxes").filterMap fun x => (x.getObjValAs? String "address").toOption
  append [Json.mkObj [("rulings", r)], Json.mkObj [("boxes", toJson b)]]
  fx.post (.sorted gen (rulingsOf me.ring r) b)

/-- The lists the owner gets mail from, each sender opened with this device's keys (UNS-07). -/
def listsNow (fx : Fx) (gen : Nat) (s : Server) (me : Session) : Ask Unit := do
  let all ← s.json "GET" "/api/lists" me.credential
  let ls := (← field (α := List Json) all "lists").filterMap fun j => do
    let get (α) [FromJson α] (k : String) : Option α := (j.getObjValAs? α k).toOption
    let mark ← get String "mark"
    let epoch ← get Nat "epoch"
    let plain ← (← me.ring.at epoch).key.open "MailVault 3".toUTF8 s!"sender\n{mark}\n{epoch}".toUTF8 (← ofBase64? (← get String "sealed"))
    return { mark, sender := ← String.fromUTF8? plain, came := (get Nat "came").getD 0, unopened := (get Nat "unopened").getD 0, last := (get Nat "last").getD 0,
             lastMsg := (get String "lastMsg").getD "", muted := (get Bool "muted").getD false, left := get Nat "left", accepted := get Bool "accepted"
             result := get String "result", goesTo := get String "goesTo" }
  fx.post (.lists gen ls ((all.getObjValAs? Bool "more").toOption.getD false))

/-- Every rule for future mail, newest first, page by page, each sender opened with this device's keys (RULE-03).
`counted` false leaves out what each caught, which the vault counts by reading all of it:
a sync needs only the rules, for what a message says (RULE-04); the Rules page counts. -/
def rulesNow (fx : Fx) (gen : Nat) (s : Server) (me : Session) (counted : Bool := true) : Ask Unit := do
  let mut out : Array Rule := #[]
  let mut after : Option String := none
  for _ in [0:100] do
    let q := (after.map (s!"after={·}")).toList ++ (if counted then [] else ["caught=no"])
    let j ← s.json "GET" ("/api/rules" ++ (if q.isEmpty then "" else "?" ++ "&".intercalate q)) me.credential
    let rs := (← field (α := List Json) j "rules").filterMap fun j => do
      let get (α) [FromJson α] (k : String) : Option α := (j.getObjValAs? α k).toOption
      let mark ← get String "mark"
      let epoch ← get Nat "epoch"
      let plain ← (← me.ring.at epoch).key.open "MailVault 3".toUTF8 s!"sender\n{mark}\n{epoch}".toUTF8 (← ofBase64? (← get String "sealed"))
      return { mark, sender := ← String.fromUTF8? plain, goesTo := (get String "goesTo").getD "done", whole := (get Bool "whole").getD false,
               made := (get Nat "made").getD 0, caught := (get Nat "caught").getD 0 }
    out := out ++ rs.toArray
    match (j.getObjValAs? String "next").toOption with
    | some n => if after == some n then break else after := some n
    | none => break
  fx.post (.rules gen out.toList counted)

/-- The pinned splits, each opened with this device's keys (SPL-01). -/
def splitsNow (fx : Fx) (gen : Nat) (s : Server) (me : Session) : Ask Unit := do
  let j ← field (α := Json) (← s.json "GET" "/api/splits" me.credential) "splits"
  append [Json.mkObj [("splits", j)]]
  fx.post (.splits gen (splitsOf me.ring j))

/-- How the vault is (HLT-01). Asked when Settings opens, and beside the mail once in ten minutes. -/
def healthNow (fx : Fx) (gen : Nat) (s : Server) (me : Session) : Ask Unit := do
  let j ← s.json "GET" "/api/health" me.credential
  let needs := (← field (α := List Json) j "needs").filterMap fun n => do
    return { what := ← (n.getObjValAs? String "what").toOption, which := (n.getObjValAs? String "which").toOption.getD "", since := (n.getObjValAs? Nat "since").toOption, n := (n.getObjValAs? Nat "n").toOption.getD 0 }
  let week := ["direct", "gmail", "import", "again"].filterMap fun k => ((j.getObjVal? "week").toOption.bind fun w => (w.getObjValAs? Nat k).toOption).map (k, ·)
  fx.post (.health gen { needs, week, checked := (j.getObjValAs? Nat "checked").toOption, asked := ← (now : IO _), held := ← field j "held", expiring := ← field j "expiring" })

initialize lastHealth : IO.Ref Nat ← IO.mkRef 0

def facts (fx : Fx) (gen : Nat) (s : Server) (me : Session) : Ask Unit := do
  sendersNow fx gen s me
  sortedNow fx gen s me
  discard <| (attempt (listsNow fx gen s me) : IO _)
  discard <| (attempt (rulesNow fx gen s me (counted := false)) : IO _)
  discard <| (attempt (splitsNow fx gen s me) : IO _)
  let t ← (now : IO _)
  if t > (← lastHealth.get) + 600000 then
    lastHealth.set t
    healthNow fx gen s me
  let c ← s.json "GET" "/api/counts" me.credential
  let p ← s.json "GET" "/api/prefs" me.credential
  fx.post (.facts gen (countsOf c) (prefsOf p))

/-! ## A letter -/

def openedHere (id : String) (ring : Ring) : IO (Option Opened) := do
  try return openBeginning ring id (← IO.FS.readBinFile ((← root) / "bodies" / id)) catch _ => return none

def opened (s : Unit → Ask Server) (me : Session) (id : String) : Ask Opened := do
  if let some o ← openedHere id me.ring then if (o.part 0).isSome then return o
  let o ← opening (← s ()) me id
  writeWhole ((← root) / "bodies" / id) o.object
  return o

def BODIES : Nat := 2000

/-- The oldest bodies go once there are very many: they are at the vault. -/
def trimBodies : IO Unit := do
  let files ← (try ((← root) / "bodies").readDir catch _ => pure #[])
  if files.size > BODIES then
    let dated ← files.mapM fun f => return (((← f.path.metadata).modified.sec), f.path)
    for (_, p) in (dated.qsort fun a b => a.1 < b.1).extract 0 (files.size - BODIES / 2) do try IO.FS.removeFile p catch _ => pure ()

/-! ## Drafts -/

def stash : IO System.FilePath := do
  let dir := (← root) / "files"
  IO.FS.createDirAll dir
  return dir

/-- A chosen file, sealed under a key of its own and put by, until the vault has it and as long as its draft is here. -/
def enclose (name type : String) (bytes : ByteArray) : IO (Option Enclosure) := do
  let file ← newId
  let key ← CryptoKit.random 32
  let some k := CryptoKit.SymmetricKey.ofBytes? key | return none
  let some sealed := sealFile k file bytes | return none
  for (b, i) in sealed.zipIdx do writeWhole ((← stash) / s!"{file}-{i}") b
  return some { file, name := plainName name, type, bytes := bytes.size, key := toBase64 key }

/-- Puts files with a draft one after the other while there is room, and says which were left out (SEND-02, SEND-09). -/
def encloseAll (d : Draft) (files : List (String × String × Nat × Ask ByteArray)) : Ask (List Enclosure × String) := do
  let mut d := d
  let mut out : List Enclosure := []
  let mut left : List String := []
  let mut why := ""
  for (name, type, size, read) in files do
    if let some w := d.room size then left := left ++ [s!"{name} ({sizeText size})"]; why := w; continue
    let bytes ← read
    if let some w := d.room bytes.size then left := left ++ [s!"{name} ({sizeText bytes.size})"]; why := w; continue
    -- a type is two plain words, or a server on the way may take it for something else
    let good := type.length < 120 && (type.splitOn "/").length == 2 && type.all fun c => c.isAlphanum || "/.+-_".toList.contains c
    if let some e ← (enclose name (if good then type else "application/octet-stream") bytes : IO _) then
      out := out ++ [e]
      d := { d with files := d.files ++ [e] }
  return (out, if left.isEmpty then "" else s!"Left out: {", ".intercalate left}. {why}")

/-- The files of a draft that the vault does not have under it yet, from this device or from the draft they were in before. -/
def sendFiles (s : Server) (me : Session) (p : Paper) : Ask Unit := do
  let dir ← (stash : IO _)
  for f in p.draft.files do
    let there := dir / s!"{f.file}.{p.id}"
    if ← (there.pathExists : IO _) then continue
    let mut whole := true
    for i in [0:pieceCount f.bytes] do
      let q := dir / s!"{f.file}-{i}"
      let bytes ← if ← (q.pathExists : IO _) then (some <$> IO.FS.readBinFile q : IO _)
        -- another device put it in this draft, so the vault has it
        else if f.home == p.id then pure none
        else some <$> s.raw "GET" s!"/api/files?draft={f.home}&file={f.file}&piece={i}" me.credential
      match bytes with
      | some b => discard <| s.raw "POST" s!"/api/files?draft={p.id}&file={f.file}&piece={i}" me.credential none #["content-type", "application/octet-stream"] b
      | none => whole := false
    if whole then (IO.FS.writeFile there "" : IO _)

def tossFiles (ps : List Paper) : IO Unit := do
  let names := ps.flatMap fun p => p.draft.files.map (·.file)
  if names.isEmpty then return
  for f in ← (← stash).readDir do
    if names.any fun n => f.fileName.startsWith n then try IO.FS.removeFile f.path catch _ => pure ()

def keepPapers (ps : List Paper) : IO Unit := do
  let some m ← mine.get | return
  append (← ps.filterMapM (paperLine m.device.ring))

/-- The vault has begun a new key since this device last looked: its keys are fetched again. -/
def newKeys (s : Server) (m : Mine) : Ask Ring := do
  let j ← keysOf s m.device
  let ring ← openRing j m.device.id m.device.key
  mine.modify fun x => x.map fun x => { x with device := { x.device with ring } }
  writeWhole ((← root) / "keys.json") j.compress.toUTF8
  return ring

def postDraft (fx : Fx) (gen : Nat) (p : Paper) : IO Unit := vaulted fx gen "post" fun s me m => do
  let d := { p.draft with files := p.draft.files.map fun f => { f with home := p.id } }
  let put (ring : Ring) : Ask Nat := do
    let some e := ring.newest | Vault.fail "damaged" "This device has no key of the vault."
    let some sealed ← (sealDraft e.number e.key.publicKey p.id d : IO _) | Vault.fail "damaged" "The draft could not be sealed."
    field (← s.json "POST" "/api/drafts" me.credential (Json.mkObj [("id", p.id), ("was", p.version), ("epoch", e.number), ("sealed", toBase64 sealed)])) "version"
  let version ← match ← (attempt (put me.ring) : IO _) with
    | .got v => pure v
    | .not f => if f.code == "raced" then put (← newKeys s m) else throw f
  sendFiles s me p
  fx.post (.posted gen p.id p.edits version)

def draftList (fx : Fx) (gen : Nat) : IO Unit := vaulted fx gen "drafts" fun s me m => do
  let items ← field (α := List Json) (← s.json "GET" "/api/drafts" me.credential) "drafts"
  let unknown := items.any fun j => match (j.getObjValAs? Nat "epoch").toOption with | some e => (me.ring.at e).isNone | none => false
  let ring ← if unknown then newKeys s m else pure me.ring
  fx.post (.drafts gen (items.filterMap (Theirs.ofJson? ring)))

/-- Asks the vault to send. Whatever comes back, or nothing, the same may be asked again: it sends a thing once. -/
def deliver (fx : Fx) (gen : Nat) (p : Paper) (sending : String) : IO Unit := vaulted fx gen "deliver" fun s me _ => do
  let j ← s.json "POST" "/api/send" me.credential (p.draft.request sending p.id p.version)
  fx.post (.sent gen p.id sending (← field j "state") ((j.getObjValAs? String "code").toOption.getD ""))

/-! ## Search -/

/-- The search that the person waits for now. An older one stops at its next part. -/
initialize looking : IO.Ref Nat ← IO.mkRef 0
initialize tidied' : IO.Ref Nat ← IO.mkRef 0

/-- Pieces of the search index, as the vault gave them, sealed. They never change, so each is fetched once; and the newest
two hundred are kept, which is some hundred megabytes at most. -/
def shelf : IO Shelf := do
  let dir := (← root) / "index"
  IO.FS.createDirAll dir
  return { piece := fun id => try some <$> IO.FS.readBinFile (dir / id) catch _ => pure none
           keep := fun id b => do if (← dir.readDir).size < 200 then writeWhole (dir / id) b
           only := fun ids => do for f in ← dir.readDir do unless ids.contains f.fileName do try IO.FS.removeFile f.path catch _ => pure () }

/-! ## What assistants ask (CLI-19 to CLI-26) -/

/-- Whether this device is in use: unlocked and in front. While it is, the vault is asked every five seconds which
requests wait, and that asking is what tells the vault so (CLI-23). -/
initialize inFront : IO.Ref Bool ← IO.mkRef false
/-- The requests that wait, as this device opened them; and those it has answered, which are not shown again. -/
initialize askedHere : IO.Ref (List Vault.Ask.Waiting) ← IO.mkRef []
initialize settledHere : IO.Ref (List String) ← IO.mkRef []
/-- Whose message each query of a waiting request names, looked up once for each request. -/
initialize aboutsHere : IO.Ref (List (String × List String)) ← IO.mkRef []

def ASKS_EVERY : UInt32 := 5000

private def sessionOf (m : Mine) : Session := { credential := m.device.secret, ring := m.device.ring }

/-- A time on this device's clock, as an answer's first line has it (SEND-01). -/
private def dated (zone : Int) (t : Nat) : String := let c := civil zone t; s!"{c.date} {c.year} at {c.clock}"

/-- Which requests wait. One that does not open, or is a batch that does not say what it is for, is denied here and
never shown (CLI-21). Nothing is said when the vault cannot be reached: it is asked again soon. -/
def askVault (fx : Fx) (gen : Nat) : IO Unit := do
  let some m ← mine.get | return
  let front ← inFront.get
  let work : Ask Unit := do
    let s ← server fx m.origin
    let mut me := sessionOf m
    let mut ws ← Vault.Ask.waiting s me (some front)
    -- sealed to a key this device has not heard of: the keys are fetched again, once
    if ws.any fun w => w.request.isNone && (me.ring.at w.epoch).isNone then
      let j ← keysOf s m.device
      let ring ← ringOf j m.device
      mine.modify fun x => x.map fun x => { x with device := { x.device with ring } }
      writeWhole ((← root) / "keys.json") j.compress.toUTF8
      me := { me with ring }
      ws ← Vault.Ask.waiting s me (some front)
    let settled ← settledHere.get
    let mut good := []
    for w in ws do
      if settled.contains w.id then continue
      match w.request with
      | some r => good := good ++ [(w, r)]
      | none =>
        settledHere.modify (w.id :: ·)
        Vault.Ask.decide s me w.id false
    askedHere.set (good.map (·.1))
    -- the message a query names, opened here for the owner to see whose it is (CLI-22): once for each request
    let mut known := (← aboutsHere.get).filter fun (id, _) => good.any (·.1.id == id)
    for (w, r) in good do
      if (known.lookup w.id).isNone then known := (w.id, ← Vault.Ask.abouts s me r) :: known
    aboutsHere.set known
    let zone ← (zoneAt fx : IO _)
    fx.post (.asks gen (← (now : IO _)) (good.map fun (w, r) => { id := w.id, who := w.who, name := w.name, why := r.why, queries := r.queries.map (·.inWords (dated zone)), abouts := (known.lookup w.id).getD [], changes := r.changes }))
  discard <| IO.asTask (prio := .dedicated) do discard <| (try work.run catch _ => pure (.ok ()))

/-- Allowed: the person first, unless this assistant is allowed for ten minutes; then the vault is told, so that one
device alone runs it; then it is run here and its answer sealed to the assistant (CLI-24, CLI-25). -/
def allowAsk (fx : Fx) (gen : Nat) (a : Asking) (person ten : Bool) : IO Unit := do
  let said (why : String) := fx.post (.allowed gen a.id false why)
  if person && !(← test.get).person then
    match ← call fx (Client.Auth.authenticate s!"Allow what {a.name} asks") with
    | .error e => return ← said (if e.kind == .cancelled then "Not allowed: nothing was answered." else "Allowing an assistant's request needs Face ID, Touch ID or this device's passcode.")
    | .ok _ => pure ()
  let some m ← mine.get | return ← said "This device is locked."
  let some w := (← askedHere.get).find? (·.id == a.id) | return ← said s!"What {a.name} asked is no longer waiting."
  let some r := w.request | return ← said s!"What {a.name} asked could not be opened."
  settledHere.modify (a.id :: ·)
  let work : Ask Unit := do
    let s ← server fx m.origin
    let me := sessionOf m
    Vault.Ask.decide s me a.id true (if a.verdict.isEmpty then "none" else a.verdict)
    let zone ← (zoneAt fx : IO _)
    Vault.Ask.fulfil s me w r zone (← (now : IO _)) (← (shelf : IO _)) (dated := dated zone)
  match ← (try work.run catch _ => pure (.error ⟨"failed", ""⟩)) with
  | .ok () => fx.post (.allowed gen a.id ten "")
  | .error f => said (match f.code with
    | "already" | "gone" | "unknown" => s!"What {a.name} asked was answered on another device, or waited too long."
    | _ => s!"What {a.name} asked could not be answered, so it got nothing. It may ask again.")

def denyAsk (fx : Fx) (id verdict : String) : IO Unit := do
  settledHere.modify (id :: ·)
  let some m ← mine.get | return
  discard <| (try (do Vault.Ask.decide (← server fx m.origin) (sessionOf m) id false verdict : Ask Unit).run catch _ => pure (.ok ()))

/-- A tapped notice that says an assistant is asking. Nothing else is taken from it. -/
def asking? (payload : Json) : Bool := (payload.getObjValAs? Bool "ask").toOption == some true

def searchMail (fx : Fx) (gen token : Nat) (line : String) (zone : Int) (now want : Nat) : IO Unit := do
  looking.set token
  vaulted fx gen "search" fun s me _ => do
    let tell (p : Progress) (ended : Bool) : IO Unit := do
      let rows := p.items.toList.filterMap fun i => match Row.ofItem? me.ring i with | some (.ok r) => some r | _ => none
      fx.post (.found gen token rows p.looked p.total p.oldest p.whole ended)
    let p ← Vault.search s me (Vault.parse zone line) now want (← (shelf : IO _)) fun p => do
      if (← looking.get) != token then return false
      tell p false
      return true
    if (← looking.get) == token then tell p true

/-- Whether an hour has passed since the search words were last put together. When that was is kept beside the journal:
kept only in memory it was forgotten at every start, and every start did the work again (LST-21). A clock that was set
back does not hold it off. -/
def tidyDue (t : Nat) : IO Bool := do
  if (← tidied'.get) == 0 then
    let kept ← try some <$> IO.FS.readFile ((← root) / "tidied") catch _ => pure none
    tidied'.set ((kept.bind (·.trimAscii.toString.toNat?)).getD 0)
  let last ← tidied'.get
  if last ≤ t && t < last + HOUR then return false
  tidied'.set t
  try IO.FS.writeFile ((← root) / "tidied") (toString t) catch _ => pure ()
  return true

/-- Puts loose search words together when there are many, if that costs the person nothing now (SRCH-08). Once in an hour. -/
def tidyIndex (fx : Fx) (s : Server) (me : Session) : IO Unit := do
  unless ← tidyDue (← now) do return
  discard <| IO.asTask (prio := .dedicated) do
    let c ← IO.wait (← fx.ask "conditions" .null)
    let no (k : String) : Bool := (c.getObjValAs? Bool k).toOption == some false
    if no "expensive" && no "constrained" && no "lowPower" then
      for _ in [0:10] do
        match ← timed "search cards put together" (attempt (tidyCards s me)) (fun c => match c with | .got n => some n | .not _ => none) with
        | .got n => if n == 0 then break
        | .not _ => break

/-! ## Commands -/

def wipe (fx : Fx) : IO Unit := do
  -- Apple too is told to send nothing more: the vault may not be reachable (NTF-03)
  if ← (← switch).pathExists then discard <| call fx Client.Push.unregister
  announced.set false
  mine.set none
  signed.set none
  for k in ["device", "sign-in"] do dropItem fx k
  clear (← root)
  IO.FS.createDirAll ((← root) / "bodies")
  clear (← scratch)

def restoreDevice (j keys : Json) : Ask Device := do
  let some key := CryptoKit.PrivateKey.ofBytes? (← bytesField j "key") | Vault.fail "damaged" "This device's key cannot be read."
  let d : Device := { id := ← field j "id", secret := ← bytesField j "secret", key, ring := [] }
  return { d with ring := ← ringOf keys d }

def loginNow (fx : Fx) : IO (Option Bool) := do
  match ← call fx Client.Mac.login with
  | .ok s => return some (s.status == .enabled || s.status == .requiresApproval)
  | .error _ => return none

/-- There once the owner was asked whether the login starts MailVault, or said so without being asked (WORK-01). -/
def askedLogin : IO System.FilePath := return (← root) / "asked-login"

/-- There when single-letter keys are off on this device (QCK-01): a setting of this device alone. -/
def noLetters : IO System.FilePath := return (← root) / "no-letters"

/-- Asks it on a Mac whose login does not start MailVault, if it was never asked. -/
def offerLogin (fx : Fx) : IO Unit := do
  if (← loginNow fx) == some false && !(← (← askedLogin).pathExists) then fx.post .offerLogin

/-- A Debug build on a Mac, tried with nobody there: it is told what to do, a line at a time, and says on its standard
output what its window then shows, or every file it has. (scripts/mac-check; XCUITest on a Mac takes the mouse and the
keyboard, and the sandbox keeps the app and the script out of each other's folders.) -/
def drive (fx : Fx) (lines : String) : IO Unit := do
  let say (name : String) (j : Json) : IO Unit := do
    IO.println s!"MAC-SAY {(Json.mkObj [(name, j)]).compress}"
    (← IO.getStdout).flush
  for l in lines.splitOn "\n" do
    match l.splitOn " " with
    | "wait" :: ms :: _ => IO.sleep (ms.toNat?.getD 1000).toUInt32
    | "say" :: name :: _ => say name (← IO.wait (← fx.ask "mac.state" (Json.mkObj [])))
    | "press" :: id :: _ => discard <| IO.wait (← fx.ask "mac.state" (Json.mkObj [("press", id)]))
    | "choose" :: title => discard <| IO.wait (← fx.ask "mac.state" (Json.mkObj [("choose", " ".intercalate title)]))
    | "window" :: w :: _ => discard <| call fx (Client.Mac.window (w == "1"))
    -- the sandbox's whole folder, not the part the app means to write: the system's own files of it are the app's too
    | "files" :: name :: _ =>
      let home : System.FilePath := (← IO.getEnv "HOME").getD "."
      -- only in a sandbox: otherwise this would be the person's whole home
      let mut at' : List System.FilePath := if (home.toString.splitOn "/Library/Containers/").length == 2 then [home] else []
      let mut found : Array Json := #[]
      while !at'.isEmpty do
        let dir := at'.headD home
        at' := at'.drop 1
        for e in ← (try dir.readDir catch _ => pure #[]) do
          -- never through a link: the sandbox's folder has some to the person's own
          let kind : Option IO.FS.FileType ← (try some <$> (·.type) <$> e.path.symlinkMetadata catch _ => pure none)
          match kind with
          | some .dir => at' := e.path :: at'
          | some .file => if let some b ← (try some <$> IO.FS.readBinFile e.path catch _ => pure none) then
              found := found.push (Json.arr #[e.path.toString, toBase64 b])
          | _ => pure ()
      say name (Json.arr found)
    | "remove" :: _ => if let some h := (← test.get).home then IO.FS.removeDirAll h
    | what :: rest => unless what.isEmpty do fx.post (.test what (" ".intercalate rest))
    | [] => pure ()

def boot (fx : Fx) : IO Unit := do
  let debug := ((← IO.wait (← fx.ask "build" .null)).getObjValAs? Bool "debug").toOption.getD false
  if debug then
    test.set { origin := ← IO.getEnv "MAILVAULT_TEST_ORIGIN", page := ((← IO.getEnv "MAILVAULT_TEST_PAGE").bind (·.toNat?)).getD 100,
               hold := (← IO.getEnv "MAILVAULT_TEST_HOLD").isSome, noKeychain := (← IO.getEnv "MAILVAULT_TEST_NO_KEYCHAIN").isSome,
               person := (← IO.getEnv "MAILVAULT_TEST_PERSON").isSome }
  let paths ← IO.wait (← fx.ask "paths" .null)
  let dir (k : String) := (paths.getObjValAs? String k).toOption.getD "."
  if debug then if let some name ← IO.getEnv "MAILVAULT_TEST_HOME" then test.modify ({ · with home := some ((dir "support" : System.FilePath) / name) })
  let home : System.FilePath := ((← test.get).home.getD (dir "support")) / "mailvault-v3"
  IO.FS.createDirAll (home / "bodies")
  discard <| fx.ask "exclude-from-backup" (Json.mkObj [("path", home.toString)])
  folder.set (home, ((← test.get).home.getD (dir "tmp")) / "mailvault-v3-shared")
  began.set (← IO.monoMsNow)
  try IO.FS.removeFile (home / "start.log") catch _ => pure ()
  -- what was opened for sharing and left when the app was ended
  clear (← scratch)
  if debug && (← IO.getEnv "MAILVAULT_TEST_RESET").isSome then wipe fx
  let idiom := ((← IO.wait (← fx.ask "device" .null)).getObjValAs? String "idiom").toOption.getD "phone"
  let config := (← readJson (home / "config.json")).getD .null
  let origin := (← test.get).origin.getD ((config.getObjValAs? String "origin").toOption.getD "")
  let name := (config.getObjValAs? String "name").toOption.getD (match idiom with | "mac" => "Mac" | "pad" => "iPad" | _ => "iPhone")
  let me := (config.getObjValAs? String "me").toOption.getD ""
  let nonce := hexOf (← CryptoKit.random 8)
  -- woken by a notice behind a locked screen: without its key this would look like a device that was never unlocked
  while !(← keysOpen fx) do IO.sleep 1000
  let device ← match ← readItem fx "device", ← readJson (home / "keys.json") with
    | some j, some keys => (do return (← restoreDevice j keys) : Ask Device).run
    | _, _ => pure (.error ⟨"", ""⟩)
  let (t, zone) := (← now, ← zoneAt fx)
  match device with
  | .ok d =>
    mine.set (some { origin, device := d })
    let had ← timed "rows kept from before" (readOpened d.key) fun h => some h.size
    let k ← timed "journal read, rows held" (load d.ring (← now) had) fun k => some k.held.rows.size
    note "rows left to open afterwards" 0 (some k.later.size)
    note "senders ruled on, opened" 0 (some k.rulings.length)
    note "drafts, opened" 0 (some k.papers.length)
    fx.post (.desk k.papers k.dropped k.senders)
    fx.post (.sortedBefore k.rulings k.boxes)
    fx.post (.splitsBefore k.splits k.splitCounts)
    fx.post (.booted idiom origin name me (← test.get).origin.isSome nonce (some k.held) k.counts k.prefs t zone)
    openLater fx d k
  | .error _ => fx.post (.booted idiom origin name me (← test.get).origin.isSome nonce none [] {} t zone)
  if ← (← switch).pathExists then fx.post (.notices true (← shows fx))
  if ← (← noLetters).pathExists then fx.post (.letters false)
  trimBodies
  if idiom == "mac" then
    -- in the Dock only while there is a window; and what the system says of starting at login
    discard <| call fx (Client.Mac.dock false)
    fx.post (.login (← loginNow fx))
    if device matches .ok _ then offerLogin fx
  if debug then if let some lines ← IO.getEnv "MAILVAULT_TEST_SAY" then discard <| IO.asTask (prio := .dedicated) (drive fx lines)
  -- while this device is in use, which requests wait; the model's generation is the step function's to check
  discard <| IO.asTask (prio := .dedicated) do
    repeat
      IO.sleep ASKS_EVERY
      if ← inFront.get then fx.post .pulse
  repeat
    IO.sleep 60000
    fx.post (.tick (← now) (← zoneAt fx))

def unlockHere (fx : Fx) (gen : Nat) (origin passphrase was name : String) : Ask Unit := do
  let s ← server fx origin (ask := true)
  let (salt, rounds) ← recipe s
  let o ← match settle passphrase with
    | .error e => Vault.fail "bad-passphrase" e
    | .ok p => match Opener.ofPassphrase p salt rounds with
      | some o => pure o
      | none => Vault.fail "unavailable" "The passphrase could not be worked into a key."
  let before := ((← (readJson ((← root) / "config.json") : IO _)).bind fun j => (j.getObjValAs? String "origin").toOption)
  let same := before == some s.origin
  let d ← enrol s o name (if same && !was.isEmpty then some was else none)
  -- another vault's mail is not this one's
  unless same do clear (← root)
  IO.FS.createDirAll ((← root) / "bodies")
  writeWhole ((← root) / "keys.json") (← keysOf s d).compress.toUTF8
  writeWhole ((← root) / "config.json") (Json.mkObj [("origin", s.origin), ("name", name), ("me", d.id)]).compress.toUTF8
  writeItem fx "device" (Json.mkObj [("id", d.id), ("secret", toBase64 d.secret), ("key", toBase64 d.key.toBytes)])
  mine.set (some { origin := s.origin, device := d })
  -- to the vault it is another device now, and says for itself whether it is told of new mail
  announced.set false
  fx.post (.notices (← (← switch).pathExists) true)
  let k ← (timed "journal read, rows held" (do load d.ring (← now) (← readOpened d.key)) (fun k => some k.held.rows.size) : IO _)
  (note "rows left to open afterwards" 0 (some k.later.size) : IO _)
  fx.post (.desk k.papers k.dropped k.senders)
  fx.post (.sortedBefore k.rulings k.boxes)
  fx.post (.splitsBefore k.splits k.splitCounts)
  fx.post (.unlocked gen d.id k.held)
  (openLater fx d k : IO _)
  (offerLogin fx : IO _)

/-- The newest mail at once, then the rest of the recent, a page at a time: never the whole archive (LST-02). -/
def newestFirst (fx : Fx) (gen : Nat) (s : Server) (me : Session) (why : String) : Ask Unit := do
  let page := (← test.get).page
  let j ← s.json "GET" s!"/api/mail?limit={page}" me.credential
  let items ← field (α := Array Json) j "items"
  let last : Edge := if items.size < page then none else items.back?.bind fun i => do return (← (i.getObjValAs? Nat "arrived").toOption, ← (i.getObjValAs? String "id").toOption)
  fx.post (.mail gen (← rowsOf fx items) items.toList (some (← field j "next")) (some last) last.isSome)
  facts fx gen s me
  let mut edge := last
  let mut have' := items.size
  while edge.isSome && have' < RECENT do
    if (← test.get).hold then IO.sleep 4000
    let (more, next) ← listPage s me "all" edge (min 200 page)
    have' := have' + more.size
    edge := next
    fx.post (.mail gen (← rowsOf fx more) more.toList none (some next) (next.isSome && have' < RECENT))
  fx.post (.synced gen { at' := ← (now : IO _), why, got := have', ended := "done" })
  announce fx s me

def firstMail (fx : Fx) (gen : Nat) : IO Unit := vaulted fx gen "first" fun s me _ => newestFirst fx gen s me "first mail"

/-- Changes this far behind the vault, and a device begins again from the newest mail, as a new one does, and does not
read every change since in order: after an import of 400,000, with the mail of today last of all (LST-07). -/
def FAR : Nat := 10000

def syncMail (fx : Fx) (gen : Nat) (why : String) (seq : Nat) : IO Unit := vaulted fx gen "sync" fun s me _ => do
  let mut at' := seq
  let mut got := 0
  repeat
    let j ← s.json "GET" s!"/api/log?after={at'}&limit=500" me.credential
    let items ← field (α := Array Json) j "items"
    let next ← field (α := Nat) j "next"
    -- a full first page: how far behind is said by the newest change, and only then asked
    if at' == seq && seq > 0 && (← field (α := Bool) j "more") then
      let head ← field (α := Nat) (← s.json "GET" "/api/mail?limit=1" me.credential) "next"
      if head > seq + FAR then
        fx.post (.anew gen)
        return ← newestFirst fx gen s me "far behind"
    got := got + items.size
    if items.size > 0 || next != at' then fx.post (.mail gen (← rowsOf fx items) items.toList (some next) none true)
    if (j.getObjValAs? Bool "drafts").toOption == some true then fx.post (.stale gen)
    at' := next
    unless ← field (α := Bool) j "more" do break
  facts fx gen s me
  fx.post (.synced gen { at' := ← (now : IO _), why, got, ended := "done" })
  announce fx s me
  tidyIndex fx s me

def whyText : String → String
  | "too-late" => "It expired more than 7 days ago, and is erased." | "expired" => "It has expired." | "cannot-snooze" => "Sent and Junk mail cannot be snoozed."
  | "unknown" => "It is gone from the vault." | "not-yours" => "It was kept by someone else."
  | "spared" => "It was left alone: it is kept, to read, snoozed or in a box." | _ => ""

def sendOp (fx : Fx) (gen : Nat) (o : Op) : IO Unit := vaulted fx gen "send" fun s me _ => do
  match ← (attempt (s.json "POST" "/api/ops" me.credential o.json) : IO _) with
  | .got j =>
    let skipped ← field (α := Array Json) j "skipped"
    let whys := (skipped.toList.filterMap fun k => (k.getObjValAs? String "why").toOption.map whyText).filter (!·.isEmpty)
    fx.post (.acked gen o.id (← field j "changed") whys.length (whys.headD ""))
  | .not f =>
    if waits f.code || f.code == "revoked" || f.code == "refused" || f.code == "no-credential" then throw f
    -- refused: said as that, and never taken for an answer that changed nothing
    fx.post (.refused gen o.id f.code f.advice)

/-! ### Invitations -/

/-- The device's clock at a moment, or another zone's: seconds ahead of UTC. `none`: it does not know that zone. -/
def clockAt (fx : Fx) (ms : Int) (zone : Option String := none) : IO (Option Int) := do
  let j ← IO.wait (← fx.ask "timezone" (Json.mkObj ([("at", toJson (ms.fdiv 1000))] ++ (zone.map fun z => ("zone", Json.str z)).toList)))
  return (j.getObjValAs? Int "offset").toOption.map (· * 1000)

/-- Asks the device for the clocks that an event needs: at most three times for each zone and time. -/
def clocksFor (fx : Fx) (c : Invite.Calendar) (e : Invite.Event) : IO Clocks := do
  let mut clocks : Clocks := []
  for _ in [0:8] do
    match asksOf clocks c e with
    | [] => break
    | (q, t) :: _ =>
      let some o ← clockAt fx t (some q.zone) | break
      clocks := (q, (clocks.lookup q).getD [] ++ [o]) :: clocks.filter (·.1 != q)
  return clocks

/-- A message's calendar part, read, with what says whose it is. -/
def inviteOf (s : Unit → Ask Server) (me : Session) (r : Row) (e : Env) : Ask (Option (Invite.Calendar × List Invite.Copy)) := do
  let some i := e.invite | return none
  let o ← opened s me r.id
  let some body := ((o.part 0).bind String.fromUTF8?).bind (Json.parse · |>.toOption) | return none
  let bytes ← partOf (← s ()) me r.id o (i + 1)
  let type := ((e.attachments[i]?).map (·.type)).getD ""
  let c := Invite.read bytes ((((type.toLower.splitOn "method=").getD 1 "").splitOn ";").headD "")
  let proven := provenSender r e body
  return some (c, c.events.toList.map fun v => { event := v, method := c.method, sender := e.sender.address, proven })

def findMeeting (fx : Fx) (gen : Nat) (s : Unit → Ask Server) (me : Session) (r : Row) (e : Env) (a : Around) : Ask Unit := do
  let some (c, _) ← inviteOf s me r e | return
  let some v := mainEvent c | return
  -- the others about the same event: without a connection, only that this one is shown
  let mut others : List (String × Invite.Copy) := []
  let mut looked := true
  match ← (attempt (do field (α := Array Json) (← (← s ()).json "GET" s!"/api/events/{r.id}" me.credential) "items") : IO _) with
  | .not _ => looked := false
  | .got items =>
    for x in (items.toList.filterMap (Row.ofItem? me.ring)).take 30 do
      if let .ok o := x then if o.id != r.id then if let some oe := o.env then
        match ← (attempt (inviteOf s me o oe) : IO _) with
        | .got (some (_, cs)) => others := others ++ (cs.filter (·.event.uid == v.uid)).map (o.id, ·)
        | _ => pure ()
  let self ← match ← (attempt (inviteOf s me r e) : IO _) with
    | .got (some (_, cs)) => pure ((cs.find? fun x => x.event.scope == v.scope).getD { event := v, method := c.method, sender := e.sender.address, proven := false })
    | _ => return
  let clocks ← (clocksFor fx c v : IO _)
  let moments := [(v.startAt c).bind (momentOf clocks), (v.endAt c).bind (momentOf clocks)].filterMap id
  let here ← (moments.mapM fun t => do return (t, (← clockAt fx t).getD 0) : IO _)
  fx.post (.meeting gen r.id (meetingOf clocks (fun t => (here.lookup t).getD 0) (r.addresses ++ a.senders.addresses ++ a.senders.accounts.map (·.1)) c self others looked))

/-- What the check makes of a message, and the way off its list. -/
def judged (a : Around) (r : Row) (e : Env) (body : Json) : Junk.Result × String × Option Unsubscribe.Offer :=
  let i := junkInput a.senders a.known a.wrote r e body
  let v := Junk.check i
  (v, (match Junk.labelOf i v with | some .spam => "spam" | some .phishing => "phishing" | none => ""), Unsubscribe.unsubscribe v.verdict i)

/-- The way off a found message's list, under its own verdict and what the vault keeps of it; and whether it looks off or
like phishing, which is never written to (BULK-07). -/
def offerOf (a : Around) (r : Row) (e : Env) (body : Json) : Option Unsubscribe.Offer × Bool :=
  let i := junkInput a.senders a.known a.wrote r e body
  let v := Junk.check i
  let stored := r.verdict.map (·.level)
  (Vault.Bulk.unsubscribeFor v.verdict i stored r.marks.junk,
   v.verdict == .phishing || v.verdict == .off || stored == some "phishing" || stored == some "off" || r.marks.junk == some "phishing")

def checkRows (fx : Fx) (gen : Nat) (rows : List (Row × Around)) : IO Unit := do
  let some m ← mine.get | return
  let me : Session := { credential := m.device.secret, ring := m.device.ring }
  discard <| IO.asTask (prio := .dedicated) do
    let mut out : List Judgment := []
    for (r, a) in rows do
      let some e := r.env | continue
      match ← attempt (opened (fun _ => server fx m.origin) me r.id) with
      | .got o => if let some body := ((o.part 0).bind String.fromUTF8? |>.bind (Json.parse · |>.toOption)) then
          let (v, label, offer) := judged a r e body
          -- what the rules alone are sure is spam goes to Junk; phishing is only labelled (JUNK-01)
          let move := label == "spam"
          -- and a proven list's one tap leaves it, which no stranger's mail can ask for (UNS-06)
          let leave := match offer with
            | some o => if move && (match o.way with | .oneClick _ => true | _ => false) then some { id := r.id, who := e.sender.address, offer := o } else none
            | none => none
          out := { id := r.id, level := (match v.verdict with | .clean => "clean" | .off => "off" | .spam => "spam" | .phishing => "phishing"),
                   label, reasons := v.words, move, leave } :: out
      -- without a connection there is no going on; one that cannot be opened now is judged another time
      | .not f => if waits f.code then break
    fx.post (.labels gen out)

/-- Tells the vault what the judge made of these, the reasons sealed to its newest key, for every device (JUNK-01). -/
def tellVerdicts (fx : Fx) (gen : Nat) (js : List Judgment) : IO Unit := vaulted fx gen "verdicts" fun s me _ => do
  let some e := me.ring.newest | return
  let mut items : Array Json := #[]
  for j in js.take 100 do
    let some why ← (sealWhy e.number e.key.publicKey j.id j.reasons : IO _) | continue
    items := items.push (Json.mkObj [("id", j.id), ("level", j.level), ("how", "rules"), ("sure", j.move), ("epoch", e.number), ("why", toBase64 why)])
  unless items.isEmpty do discard <| s.json "POST" "/api/verdicts" me.credential (Json.mkObj [("items", Json.arr items)])

def offersFor (fx : Fx) (gen : Nat) (rows : List (Row × Around)) : IO Unit := vaulted fx gen "offers" fun s me _ => do
  let mut out : List Leaving := []
  let mut left := 0
  for (r, a) in rows do
    let some e := r.env | continue
    -- reported as phishing, it is not written to, whatever it looks like (UNS-04)
    if r.marks.junk == some "phishing" then left := left + 1; continue
    if let .got o := ← (attempt (opened (fun _ => pure s) me r.id) : IO _) then
      if let some body := ((o.part 0).bind String.fromUTF8?).bind (Json.parse · |>.toOption) then
        let (v, _, offer) := judged a r e body
        match offer with
        | some x => unless out.any fun l => l.offer.goesTo == x.goesTo && l.who == e.sender.address do out := out ++ [{ id := r.id, who := e.sender.address, offer := x }]
        | none => if v.verdict == .phishing || v.verdict == .off then left := left + 1
  fx.post (.offers gen out left)

/-- Each list is left at the vault, which sends a one tap itself and remembers every way, so that what the list sends
later goes to Junk (UNS-02, UNS-05). -/
def leaveLists (fx : Fx) (ls : List Leaving) : IO Unit := do
  let some m ← mine.get | return
  let me : Session := { credential := m.device.secret, ring := m.device.ring }
  discard <| IO.asTask (prio := .dedicated) do
    for l in ls do
      let (how, url) := match l.offer.way with
        | .oneClick url => ("oneclick", url) | .page url => ("page", url) | .mail to _ _ => ("mail", to)
      let body := Json.mkObj ([("sender", Json.str l.who), ("how", Json.str how), ("goesTo", Json.str l.after)] ++ if how == "oneclick" then [("url", Json.str url)] else [])
      let later := match l.after with | "done" => "is marked done" | "expire30" => "is marked done and expires in 30 days" | _ => "goes to Junk"
      let said ← match ← attempt (do (← server fx m.origin).json "POST" "/api/leave" me.credential body) with
        | .got j => pure <| match (j.getObjValAs? String "result").toOption, (j.getObjValAs? Bool "accepted").toOption with
          | some "accepted", _ | none, some true => s!"Unsubscribed from {l.offer.goesTo}. It may still send for a few days; after that its mail {later}."
          | some "silent", _ => match l.offer.way with
            | .oneClick url => s!"{l.offer.goesTo} did not answer. Its page: {url}"
            | _ => s!"{l.offer.goesTo} did not answer. Open the message and try its page."
          | some _, _ | none, some false => match l.offer.way with
            | .oneClick url => s!"{l.offer.goesTo} did not take it. Its page: {url}"
            | _ => s!"{l.offer.goesTo} did not take it. Open the message and try its page."
          | none, none => s!"Unsubscribed from {l.offer.goesTo}. What it sends after a few days {later}."
        | .not f => pure s!"{l.offer.goesTo}: {f.advice}"
      fx.post (.leftList l.id said)

/-! ## Everything from a sender (BULK) -/

/-- The "Everything from…" the person waits for now. An older one stops at its next part. -/
initialize seeking : IO.Ref Nat ← IO.mkRef 0

/-- Looks through all mail for the targets, saying how far it came; then asks for the rows of what it found, 200 at a time.
No envelope is opened, and nothing comes to be held (BULK-01). -/
def findAll (fx : Fx) (gen token : Nat) (ts : List Vault.Bulk.Target) : IO Unit := do
  seeking.set token
  -- none: the one before is stopped, and nothing begins
  if ts.isEmpty then return
  vaulted fx gen "find" fun s me _ => do
    let p ← Vault.Bulk.scan s me ts (← (shelf : IO _)) fun p => do
      if (← seeking.get) != token then return false
      fx.post (.finding gen token p.looked p.total p.hits.size)
      return true
    if (← seeking.get) != token || !(p.whole || p.capped) then return
    -- what is in Recently expired is found too, so that the sheet says where all of it is (BULK-01)
    let ms ← Vault.Bulk.rows s me (p.hits.map (·.id)) (expired := true)
    if (← seeking.get) == token then fx.post (.foundAll gen token (Vault.Bulk.withMarks p.hits ms) p.looked p.total p.capped)

/-- All a search would find, up to 25,000, by the cards alone, saying how far it came; then the rows of what it found,
200 at a time, held to what only a row can say (`Vault.isFound`). No envelope is opened, and nothing comes to be held
(BULK-08). -/
def queryAll (fx : Fx) (gen token : Nat) (line : String) (zone : Int) (t : Nat) : IO Unit := do
  seeking.set token
  vaulted fx gen "find" fun s me _ => do
    let q := Vault.parse zone line
    let p ← Vault.Bulk.scanQuery s me q (← (shelf : IO _)) fun p => do
      if (← seeking.get) != token then return false
      fx.post (.finding gen token p.looked p.total p.hits.size)
      return true
    if (← seeking.get) != token || !(p.whole || p.capped) then return
    let ms ← Vault.Bulk.rows s me (p.hits.map (·.id)) (keep := Vault.isFound q t)
    if (← seeking.get) == token then fx.post (.foundAll gen token (Vault.Bulk.withMarks p.hits ms) p.looked p.total p.capped)

/-- Rows of messages this device may not hold, their envelopes opened: one request for each 200. -/
def rowsHere (fx : Fx) (s : Server) (me : Session) (ids : List String) : Ask (Std.HashMap String Row) := do
  let mut out : Std.HashMap String Row := {}
  for part in Vault.Bulk.chunks 200 ids do
    let items ← field (α := Array Json) (← s.json "POST" "/api/rows" me.credential (Json.mkObj [("ids", toJson part)])) "items"
    out := (← rowsOf fx items).foldl (init := out) fun acc r => match r with | .ok r => acc.insert r.id r | .error _ => acc
  return out

/-- The newest subjects found, and the way off each sender's newest message (BULK-07). -/
def looksFor (fx : Fx) (gen token : Nat) (subjects : List String) (picks : List (String × Around)) : IO Unit := vaulted fx gen "looks" fun s me _ => do
  let rows ← rowsHere fx s me (subjects ++ picks.map (·.1))
  let said := subjects.filterMap fun id => (rows[id]?).bind (·.env) |>.map fun e => if e.subject.isEmpty then "(no subject)" else e.subject
  let mut out : List Leaving := []
  let mut wrong := 0
  for (id, a) in picks do
    let some r := rows[id]? | continue
    let some e := r.env | continue
    if let .got o := ← (attempt (opened (fun _ => pure s) me id) : IO _) then
      if let some body := ((o.part 0).bind String.fromUTF8?).bind (Json.parse · |>.toOption) then
        match offerOf a r e body with
        -- lists that unsubscribe through the same host are each left: one per sender and host
        | (some x, _) => unless out.any (fun l => l.offer.goesTo == x.goesTo && Vault.sameAddress l.who e.sender.address) do out := out ++ [{ id, who := e.sender.address, offer := x }]
        | (none, bad) => if bad then wrong := wrong + 1
  fx.post (.looks gen token said out wrong)

/-- Each list's way off, from these messages, and each left at once (UNS-02). -/
def leaveRows (fx : Fx) (gen : Nat) (s : Server) (me : Session) (rows : List (Row × Around)) : Ask Unit := do
  let mut out : List Leaving := []
  for (r, a) in rows do
    let some e := r.env | continue
    if let .got o := ← (attempt (opened (fun _ => pure s) me r.id) : IO _) then
      if let some body := ((o.part 0).bind String.fromUTF8?).bind (Json.parse · |>.toOption) then
        if let (_, _, some x) := judged a r e body then out := out ++ [{ id := r.id, who := e.sender.address, offer := x }]
  fx.post (.leaveNow gen out)

/-- How often By sender's list so far is sent to be shown while it is counted, in milliseconds: it is sorted each time, so
never for each row, nor more than once a part. The first goes after the first part. -/
def SO_FAR_EVERY : Nat := 1000

/-- The whole Inbox at the vault, a page at a time, envelopes opened: whose each message is, up to the newest 25,000, and
whether it stopped there; and its senders so far, grouped here as it pages, after the first page and then about once a
second, to be shown meanwhile. Nothing comes to be held (BULK-09). -/
def wholeInbox (fx : Fx) (gen token : Nat) : IO Unit := vaulted fx gen s!"inbox:group:{token}" fun s me _ => do
  let mut out : Array (String × String × String × Nat) := #[]
  let mut by' : Std.HashMap String Group := {}
  let mut after : Edge := none
  let mut part := false
  let mut last := 0
  repeat
    let (items, next) ← listPage s me "inbox" after 200
    for r in ← rowsOf fx items do
      if let .ok r := r then if let some e := r.env then
        let row := (r.id, e.sender.address, e.sender.name, r.arrived)
        out := out.push row
        by' := Group.add by' row
    after := next
    if next.isNone || items.isEmpty then break
    if out.size ≥ Vault.Bulk.LIMIT then part := true; break
    if (← (IO.monoMsNow : IO _)) ≥ last + SO_FAR_EVERY then
      fx.post (.inboxSoFar gen token (Group.sorted by') out.size)
      last ← (IO.monoMsNow : IO _)
  fx.post (.inbox gen (.group token) out.toList part)

/-- These senders' mail in the Inbox at the vault, by the cards alone: no envelope is opened, nothing comes to be held,
and however large the Inbox is, all of theirs is found, up to 25,000 (UNS-03). -/
def senderInbox (fx : Fx) (gen : Nat) (bulk : String) (senders : List String) : IO Unit := vaulted fx gen "inbox" fun s me _ => do
  let p ← Vault.Bulk.scan s me (senders.map Vault.Bulk.Target.ofAddress) (← (shelf : IO _))
  let t ← now
  let ms ← Vault.Bulk.rows s me (p.hits.map (·.id))
  let rows := (Vault.Bulk.withMarks p.hits ms).filterMap fun (h, k) => if k.inInbox t then some (h.id, h.sender, "", h.at') else none
  fx.post (.inbox gen (.leave bulk senders) rows p.capped)

/-- The All mail by sender the person waits for now. An older one stops at its next request, and its failure is not said;
so does one under way when the app locks or forgets this device. -/
initialize groupingNow : IO.Ref (Option Nat) ← IO.mkRef none

/-- All mail by sender: every card, newest first, and the row of each that may be among the newest 25,000 that count
(not Junk, expired or Sent), only what can change about it, 200 at a time; saying after each part how far it came, and
counted by sender. The senders counted so far, the most first, are sent after the first part, then at most once a
second, a second after the last were sorted, so that sorting never holds the count up. No envelope is opened or
fetched, and nothing comes to be held (BULK-12). -/
def allSenders (fx : Fx) (gen token : Nat) : IO Unit := do
  groupingNow.set (some token)
  let current : IO Bool := return (← groupingNow.get) == some token && (← mine.get).isSome
  -- the first list so far goes after the first part
  let last ← IO.mkRef 0
  vaulted fx gen s!"group:{token}" fun s me _ => do
    try
      let t ← Vault.Bulk.scanSenders s me (← (shelf : IO _)) (told := fun t => do
        unless ← current do return false
        fx.post (.groupingAll gen token t.looked t.total t.counted.size)
        if (← IO.monoMsNow) ≥ (← last.get) + SO_FAR_EVERY then
          fx.post (.allSendersSoFar gen token (Vault.Bulk.bySender (← now) t.counted.toList).toList)
          last.set (← IO.monoMsNow)
        return true)
      if t.done && (← current) then
        fx.post (.allSenders gen token (Vault.Bulk.bySender (← now) t.counted.toList).toList t.capped)
    catch f => if ← current then throw f

/-- The owner opened it: its list was read (UNS-07). A judge's look at a message does not count. -/
def seen (fx : Fx) (id : String) : IO Unit := do
  let some m ← mine.get | return
  let me : Session := { credential := m.device.secret, ring := m.device.ring }
  discard <| IO.asTask (prio := .dedicated) (discard (attempt (do (← server fx m.origin).json "POST" "/api/seen" me.credential (Json.mkObj [("id", Json.str id)]))))

def fetchLetter (fx : Fx) (gen : Nat) (r : Row) (around : Around) : IO Unit := do
  let (id, env) := (r.id, r.env)
  let some m ← mine.get | return
  let me : Session := { credential := m.device.secret, ring := m.device.ring }
  away fx gen "letter" do
    let o ← opened (fun _ => server fx m.origin) me id
    (seen fx id : IO _)
    let some body := ((o.part 0).bind String.fromUTF8?).bind (Json.parse · |>.toOption) | Vault.fail "damaged" "This message could not be opened. The others are not touched."
    let (l, html) := letterOf id body
    let l := match env with | some e => let (v, label, offer) := judged around r e body; { l with looks := some v, label, offer } | none => l
    fx.post (.letter gen l)
    if let some e := env then if e.invite.isSome then
      -- an invitation that cannot be read never hides its message (CAL-06)
      discard <| IO.asTask (prio := .dedicated) (discard (attempt (findMeeting fx gen (fun _ => server fx m.origin) me r e around)))
    if html.isEmpty then return
    -- the pictures sent inside it; without a connection, the words still show
    let mut parts : List Client.Document.Part := []
    for (a, i) in ((env.map (·.attachments)).getD []).zipIdx do
      if let some cid := a.cid then
        if a.type.startsWith "image/" && !a.type.startsWith "image/svg" && a.bytes < 5_000_000 && (html.splitOn cid).length > 1 then
          match ← (attempt (do partOf (← server fx m.origin) me id o (i + 1)) : IO _) with
          | .got bytes => parts := { cid, type := a.type, bytes } :: parts
          | .not _ => pure ()
    match ← (call fx (Client.Document.put id html parts) : IO _) with
    | .ok _ => fx.post (.ready id)
    | .error _ => discard <| (call fx (Client.Document.put id html) : IO _); fx.post (.ready id)

def saveParts (fx : Fx) (gen : Nat) (id : String) (i : Nat) (name : String) : IO Unit := vaulted fx gen "save" fun s me _ => do
  let o ← opened (fun _ => pure s) me id
  let bytes ← partOf s me id o (if i == 100000 then o.parts.size - 1 else i + 1)
  let dir := (← scratch) / hexOf (← (CryptoKit.random 4 : IO _))
  IO.FS.createDirAll dir
  IO.FS.writeBinFile (dir / plainName name) bytes
  fx.post (.saved i (plainName name) (dir / plainName name).toString)

def deviceList (fx : Fx) (gen : Nat) : IO Unit := vaulted fx gen "devices" fun s me _ => do
  let (_, all) ← holders s me.credential
  fx.post (.devices (all.toList.map fun h => { id := h.id, kind := h.kind, name := h.name, seen := h.seen, abilities := h.abilities, on := h.madeBy }))

/-- The line that says how it is can be chosen when it needs the owner: it opens the window there. -/
def barItems (needs locked : Bool) (status : String) (login : Option Bool) : List Client.Mac.Item :=
  [ { id := "status", title := s!"MailVault: {status}", enabled := needs }, Client.Mac.line, { id := "show", title := "Open MailVault" },
    { id := "lock", title := "Lock", enabled := !locked } ] ++
  (match login with | some on => [{ id := "login", title := "Start at Login", checked := on }] | none => []) ++
  [ Client.Mac.line, { id := "quit", title := "Quit MailVault" } ]

def barSymbol (needs : Bool) (status : String) : String := if needs then "exclamationmark.triangle" else match status with
  | "Locked" => "lock" | "Working" => "arrow.triangle.2.circlepath" | "No connection" => "wifi.slash" | _ => "envelope"

def runCmd (c : Cmd) (fx : Fx) : IO Unit := do
  let slow (w : IO Unit) : IO Unit := discard <| IO.asTask (prio := .dedicated) w
  match c with
  | .boot => slow (boot fx)
  -- here and now: what the screen shows as done is on disk before the next thing happens (OFF-03)
  | .persist lines => append lines
  | .signIn origin => slow do
      match ← attempt (server fx origin (ask := true)) with
      | .got _ => fx.post .signedIn
      | .not f => fx.post (.said f.advice)
  | .unlock gen origin pass was name => away fx gen "unlock" (unlockHere fx gen origin pass was name)
  | .first gen => firstMail fx gen
  | .anew => forgetMail
  | .again gen tries seconds => slow do IO.sleep (seconds * 1000).toUInt32; fx.post (.again gen tries)
  | .sync gen why seq _ => syncMail fx gen why seq
  | .send gen op => sendOp fx gen op
  | .everyId gen l why => vaulted fx gen "everyId" fun s me _ => do
      -- ids only: nothing is opened, and nothing comes to be held
      let mut ids : Array String := #[]
      let mut after : Edge := none
      repeat
        let (items, next) ← listPage s me l.key after 200
        ids := ids ++ items.filterMap fun j => (j.getObjValAs? String "id").toOption
        after := next
        if next.isNone || items.isEmpty || ids.size ≥ Vault.Bulk.LIMIT then break
      fx.post (.everyId gen why (ids.toList.take Vault.Bulk.LIMIT))
  | .more gen l after => vaulted fx gen "more" fun s me _ => do
      let (items, next) ← listPage s me l.key after (min 200 (← test.get).page)
      fx.post (.paged gen l (← rowsOf fx items) items.toList next)
  | .fetch gen r a => fetchLetter fx gen r a
  | .check gen rows => checkRows fx gen rows
  | .verdicts gen js => tellVerdicts fx gen js
  | .leaveFrom gen rows => vaulted fx gen "offers" fun s me _ => leaveRows fx gen s me rows
  | .leaveLast gen picks => vaulted fx gen "offers" fun s me _ => do
      let rows ← rowsHere fx s me (picks.map (·.1))
      leaveRows fx gen s me (picks.filterMap fun (id, a) => (rows[id]?).map (·, a))
  | .findAll gen token ts => findAll fx gen token ts
  | .looks gen token subjects picks => looksFor fx gen token subjects picks
  | .inbox gen p => match p with
    | .leave b senders => senderInbox fx gen b senders
    | .group token => wholeInbox fx gen token
  | .findQuery gen token line zone t => queryAll fx gen token line zone t
  | .groupAll gen token => allSenders fx gen token
  | .rules gen => vaulted fx gen "rules" fun s me _ => rulesNow fx gen s me
  | .setRules gen rs => vaulted fx gen "rules" fun s me _ => do
      let mut refused : List String := []
      for (sender, goes) in rs do
        match ← (attempt (s.json "POST" "/api/rules" me.credential (Json.mkObj [("sender", Json.str sender), ("goesTo", toJson goes)])) : IO _) with
        | .got _ => pure ()
        | .not f =>
          if waits f.code then throw f
          refused := refused ++ [if f.code == "shared" then s!"{sender}: a shared provider is never ruled whole." else if f.code == "own" then s!"{sender}: your own addresses are never ruled." else s!"{sender}: {f.advice}"]
      fx.post (if refused.isEmpty then .closed else .said s!"Not every rule was made. {" ".intercalate refused}")
      rulesNow fx gen s me
  | .pinSplit gen line => vaulted fx gen "splits" fun s me _ => do
      let some e := me.ring.newest | Vault.fail "damaged" "This device has no key to seal it with."
      let id ← (newId : IO _)
      let some sealed ← (sealSplit e.number e.key.publicKey id line : IO _) | Vault.fail "damaged" "It could not be sealed."
      discard <| s.json "POST" "/api/splits" me.credential (Json.mkObj [("id", Json.str id), ("epoch", toJson e.number), ("sealed", Json.str (toBase64 sealed))])
      splitsNow fx gen s me
  | .unpinSplit gen id => vaulted fx gen "splits" fun s me _ => do
      discard <| s.json "POST" "/api/splits" me.credential (Json.mkObj [("id", Json.str id), ("sealed", .null)])
      splitsNow fx gen s me
  | .ruled gen mark after => vaulted fx gen "ruled" fun s me _ => do
      let j ← s.json "GET" (s!"/api/ruled/{mark}" ++ (after.map (s!"?after={·}")).getD "") me.credential
      let rows := (← rowsOf fx (← field (α := Array Json) j "items")).filterMap fun r => match r with | .ok r => some r | .error _ => none
      fx.post (.ruled gen mark after rows (j.getObjValAs? String "next").toOption)
  | .returnRuled gen mark sender ops => vaulted fx gen "return" fun s me _ => do
      let mut used : List String := []
      let mut changed : List String := []
      let mut trouble := ""
      let mut more := false
      -- each operation goes on below where the last reached, so the vault looks at each message once
      let mut after : Option String := none
      for op in ops do
        match ← (attempt (s.json "POST" "/api/ruled/return" me.credential (Json.mkObj ([("mark", Json.str mark), ("op", Json.str op)] ++ (after.map (("after", Json.str ·))).toList))) : IO _) with
        | .got j =>
          let these := (j.getObjValAs? (List String) "changed").toOption.getD []
          if !these.isEmpty then
            used := used ++ [op]
            changed := changed ++ these
          more := (j.getObjValAs? Bool "more").toOption.getD false
          after := (j.getObjValAs? String "next").toOption
          unless more do break
        -- what was returned stays so, with its Undo; the rest waits for another Return
        | .not f => trouble := f.advice; break
      fx.post (.returned gen sender used changed)
      unless trouble.isEmpty do fx.post (.said s!"Not all of it was returned. {trouble}")
      if trouble.isEmpty && more then fx.post (.said (returnsLeft changed.length))
  | .listPage gen id a => vaulted fx gen "page" fun s me _ => do
      let rows ← rowsHere fx s me [id]
      let mut url : Option String := none
      if let some r := rows[id]? then
        if let some e := r.env then
          if let .got o := ← (attempt (opened (fun _ => pure s) me r.id) : IO _) then
            if let some body := ((o.part 0).bind String.fromUTF8?).bind (Json.parse · |>.toOption) then
              -- never what looks off or like phishing (BULK-07)
              match offerOf a r e body with
              | (some x, false) => url := match x.way with | .oneClick u | .page u => some u | .mail .. => none
              | _ => pure ()
      fx.post (.listPage url)
  | .keepList gen mark => vaulted fx gen "lists" fun s me _ => do
      discard <| s.json "POST" "/api/lists" me.credential (Json.mkObj [("mark", Json.str mark)])
      listsNow fx gen s me
  | .knowSent gen people => vaulted fx gen "known" fun s me _ => do
      for i in List.range ((people.length + 499) / 500) do
        discard <| s.json "POST" "/api/known" me.credential (Json.mkObj [("known", toJson ((people.drop (i * 500)).take 500))])
  | .rule gen sender what => vaulted fx gen "rule" fun s me _ => do
      discard <| s.json "POST" "/api/rulings" me.credential (Json.mkObj [("sender", Json.str sender), ("what", toJson what)])
      fx.post .closed
      sortedNow fx gen s me
  | .setBox gen a on => vaulted fx gen "box" fun s me _ => do
      discard <| s.json "POST" "/api/boxes" me.credential (Json.mkObj [("address", Json.str a), ("on", Json.bool on)])
      fx.post .closed
      sortedNow fx gen s me
      fx.post (.nudge gen)
  | .caught gen mark => vaulted fx gen "caught" fun s me _ => do
      let items ← field (α := Array Json) (← s.json "GET" s!"/api/caught/{mark}" me.credential) "items"
      fx.post (.caught gen ((← rowsOf fx items).filterMap fun r => match r with | .ok r => some r | .error _ => none))
  | .offers gen rows => offersFor fx gen rows
  | .leaveLists ls => slow (leaveLists fx ls)
  | .addEvent mt => slow do
      let some (a, b) := (do return (← mt.start, ← mt.finish) : Option (Int × Int)) | fx.post (.said "The time of this event is not known, so it cannot be put in a calendar.")
      -- a day's end is the day after it, which an editor of days does not want
      let finish := if mt.event.allDay then max a (b - Invite.DAY) else b
      let rule := (mt.event.props.find? (·.name == "RRULE")).map (·.value)
      let zone := if mt.event.zone.isEmpty then none else some mt.event.zoneName
      match ← call fx (Client.Calendar.add { title := mt.title, start := a.fdiv 1000, finish := finish.fdiv 1000, allDay := mt.event.allDay, zone, place := some mt.place, notes := some mt.event.description, url := mt.links.head?, rule }) with
      | .ok r => if r.saved && r.ruleLeftOut then fx.post (.said "It is in your calendar once: how it repeats could not be put there.")
      | .error _ => fx.post (.said "Your calendar could not be opened.")
  | .save gen id i name => saveParts fx gen id i name
  | .forget => slow do clear (← scratch)
  | .times t zone => slow do
      let day := (civil zone t).weekday.toNat
      let at8 (days : Nat) : IO Nat := do
        let first := atHour zone t days 8
        return atHour (← zoneAt fx (some first)) t days 8
      fx.post (.times [("Tomorrow", ← at8 1), ("Saturday", ← at8 (daysTo 6 day)), ("Monday", ← at8 (daysTo 1 day))])
  | .sweepCount gen seq box => vaulted fx gen "count" fun s me _ => do
      let j ← s.json "GET" (s!"/api/sweep?asOf={seq}" ++ (box.map fun b => "&box=" ++ b.replace "+" "%2B").getD "") me.credential
      fx.post (.sweepable gen (← field j "count") (← field j "toread"))
  | .sweep gen op seq count box => vaulted fx gen "sweep" fun s me _ => do
      let j ← s.json "POST" "/api/ops" me.credential (Json.mkObj [("op", op), ("do", Json.mkObj ([("act", Json.str "sweep"), ("asOf", toJson seq), ("count", toJson count)] ++ (box.map fun b => ("box", Json.str b)).toList))])
      fx.post (.swept gen op (← field j "changed"))
  | .open' url => if (["http://", "https://", "mailto:"].any fun p => url.startsWith p) then discard <| fx.ask "open" (Json.mkObj [("url", url)])
  | .copy text => discard <| fx.ask "clipboard.set" (Json.mkObj [("text", text)])
  | .lock => do
      mine.set none
      groupingNow.set none
      slow do dropItem fx "device"; clear (← scratch)
  | .erase => slow (wipe fx)
  | .signOut me online => slow do
      let ended ← if !online then pure false else match ← mine.get with
        | some m => match ← attempt (do Vault.revoke (← server fx m.origin) m.device.secret [me]) with | .got _ => pure true | .not _ => pure false
        | none => pure true
      wipe fx
      unless ended do fx.post (.said "This device was signed out, but the vault could not be told. Remove it from another device.")
  | .keep ps => keepPapers ps
  | .toss ps => do append (ps.map fun p => Json.mkObj [("nopaper", p.id)]); slow (tossFiles ps)
  | .keepSenders s => append [Json.mkObj [("senders", sendersJson s)]]
  | .keepDropped ds => append [Json.mkObj [("dropped", toJson ds)]]
  | .settle id edits => do
      settling.modify fun l => (id, edits) :: l.filter (·.1 != id)
      slow do
        IO.sleep 1000
        let last ← settling.modifyGet fun l => match l.lookup id with
          | some e => if e == edits then (true, l.filter (·.1 != id)) else (false, l)
          | none => (false, l)
        if last then fx.post (.settled id edits)
  | .leave sending seconds => slow do IO.sleep (seconds * 1000).toUInt32; fx.post (.due sending)
  | .search gen token line zone t want => searchMail fx gen token line zone t want
  | .drafts gen => draftList fx gen
  | .post gen p => postDraft fx gen p
  | .drop gen id version => vaulted fx gen "drop" fun s me _ => do
      discard <| s.json "POST" "/api/drafts/drop" me.credential (Json.mkObj [("id", id), ("was", version)])
      fx.post (.dropped gen id)
  | .deliver gen p sending => deliver fx gen p sending
  | .say gen id sending sent => vaulted fx gen "say" fun s me _ => do
      let j ← s.json "POST" "/api/send/settle" me.credential (Json.mkObj [("id", sending), ("sent", sent)])
      fx.post .closed
      fx.post (.sent gen id sending (← field j "state") ((j.getObjValAs? String "code").toOption.getD ""))
  | .pick photos id d => slow do
      let most := MOST_FILES - d.files.length
      match ← call fx (if photos then Client.Pick.photos most (some 2048) else Client.Pick.files most) with
      | .error _ => fx.post (.enclosed id [] "Nothing could be chosen.")
      | .ok c =>
        let files := c.files.map fun f => (f.name, f.type, f.bytes, ((IO.FS.readBinFile f.path : IO _) : Ask ByteArray))
        let (es, left) ← match ← attempt (encloseAll d files) with | .got x => pure x | .not f => pure ([], f.advice)
        -- the copies in the clear go at once
        for f in c.files do if let some dir := (System.FilePath.mk f.path).parent then try IO.FS.removeDirAll dir catch _ => pure ()
        fx.post (.enclosed id es (if c.failed > 0 && left.isEmpty then s!"{plural c.failed "file" "files"} could not be read." else left))
  | .carry gen id msg d files => do
      -- what cannot be fetched is left out, and said
      let some m ← mine.get | return
      away fx gen "carry" do
        let s ← server fx m.origin
        let me : Session := { credential := m.device.secret, ring := m.device.ring }
        let o ← opened (fun _ => pure s) me msg
        let (es, left) ← encloseAll d (files.map fun (i, a) => (a.name, a.type, a.bytes, partOf s me msg o (i + 1)))
        fx.post (.enclosed id es left)
  | .health gen => vaulted fx gen "health" fun s me _ => healthNow fx gen s me
  | .gmail gen => vaulted fx gen "gmail" fun s me _ => do
      let j ← s.json "GET" "/api/gmail" me.credential
      fx.post (.gmail ((← field (α := List Json) j "accounts").filterMap fun a => do
        return { address := ← (a.getObjValAs? String "address").toOption, lapsed := (a.getObjValAs? String "state").toOption != some "on",
                 fetched := (a.getObjValAs? Nat "okAt").toOption, listed := (a.getObjValAs? Nat "listed").toOption.getD 0, doubts := (a.getObjValAs? Nat "doubts").toOption.getD 0 }))
  | .devices gen => deviceList fx gen
  | .did gen id => vaulted fx gen "did" fun s me _ => do
      let j ← s.json "GET" s!"/api/did?who={id}" me.credential
      let did : List Deed := (← field (α := List Json) j "did").filterMap fun d => do
        return { at' := ← (d.getObjValAs? Nat "at").toOption, act := ← (d.getObjValAs? String "act").toOption, n := (d.getObjValAs? Nat "n").toOption.getD 0, ids := (d.getObjValAs? (List String) "ids").toOption.getD [] }
      -- what it asked to read (CLI-26): its words are sealed at the vault, and opened here
      let mut asked : List Deed := []
      -- whose message a query names: at most fifty of them are looked up
      let mut looked := 0
      for d in (j.getObjValAs? (List Json) "asked").toOption.getD [] do
        let some id := (d.getObjValAs? String "id").toOption | continue
        let some at' := (d.getObjValAs? Nat "at").toOption | continue
        let some state := (d.getObjValAs? String "state").toOption | continue
        let r := do Vault.Ask.openRequest me.ring id (← (d.getObjValAs? Nat "epoch").toOption) (← ofBase64? (← (d.getObjValAs? String "sealed").toOption))
        let names := ((r.map (·.queries)).getD []).filter (·.message?.isSome) |>.length
        let abouts ← match r with
          | some r => if names > 0 && looked + names ≤ 50 then Vault.Ask.abouts s me r else pure []
          | none => pure []
        looked := looked + names
        asked := asked ++ [{ at', act := s!"asked-{state}", n := (d.getObjValAs? Nat "queries").toOption.getD 0, ids := [],
                             why := (r.map (·.why)).getD "", queries := ((r.map (·.queries)).getD []).map (·.inWords), abouts }]
      fx.post (.did (((did ++ asked).toArray.qsort (fun a b => a.at' > b.at')).toList.take 200))
  | .revoke gen id name => slow do
      -- the person, each time (KEY-18)
      match ← call fx (Client.Auth.authenticate s!"Remove {name} from the vault") with
      | .error e => fx.post (.said (if e.kind == .cancelled then "" else "Removing a device needs Face ID, Touch ID or this device's passcode. With `mvault revoke` on a Mac it needs the passphrase."))
      | .ok _ => vaulted fx gen "revoke" fun s me _ => do Vault.revoke s me.credential [id]; (deviceList fx gen : IO _)
  | .bar status needs locked login => slow do
      discard <| call fx (Client.Mac.menu (barSymbol needs status) s!"MailVault: {status}" (barItems needs locked status login))
  | .window => slow do discard <| call fx (Client.Mac.window true)
  | .atLogin on => slow do
      IO.FS.writeFile (← askedLogin) ""
      discard <| call fx (Client.Mac.startAtLogin on); fx.post (.login (← loginNow fx))
  | .offered => do IO.FS.writeFile (← askedLogin) ""
  | .presence front => do
      inFront.set front
      -- the vault is told at once that this device stepped aside: the next request goes to every device
      if !front then askVault fx 0
  | .asks gen => askVault fx gen
  | .judge a => slow do
      let c ← Judge.check fx a.why a.queries
      fx.post (.verdict a.id c.verdict c.reason)
  | .allow gen a person ten => slow (allowAsk fx gen a person ten)
  | .deny _ id verdict => slow (denyAsk fx id verdict)
  | .letters on => do if on then (try IO.FS.removeFile (← noLetters) catch _ => pure ()) else IO.FS.writeFile (← noLetters) ""
  | .tellMe gen on => tellMe fx gen on
  | .seeNotices => slow do fx.post (.notices (← (← switch).pathExists) (← shows fx))
  | .answer tags got => slow do for t in tags do discard <| call fx (Client.Push.complete t (if got then .newData else .noData))
  | .quit => slow do discard <| call fx Client.Mac.quit
  | .setPref gen j => vaulted fx gen "prefs" fun s me _ => do fx.post (.prefs (prefsOf (← s.json "POST" "/api/prefs" me.credential j)))

def app : Native.App Model Msg Cmd Host :=
  { cmdApp with
    perform := runCmd, boot := [.boot]
    system := fun j => if let some id := Client.Mac.chosen? j then some (.menu id) else if let some e := Client.Push.event? j then
      match e with
      | .received tag _ _ => some (.noticed (some tag))
      | .presented _ => some (.noticed none)
      | .expired tag => some (.overdue tag)
      | .opened p => if (p.getObjValAs? Bool "problem").toOption == some true then some .problem else if asking? p then some .askTapped else (noticed? p).map .tapped
      else match (j.getObjValAs? String "scene").toOption with
      | some "active" => some (.front 0)
      | some "background" => some .back
      | some "inactive" => some .aside
      | _ => none }

initialize Native.register app

end MV
