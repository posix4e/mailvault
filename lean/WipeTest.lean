import Vault.Keys
import Vault.Mail

/-! # What is left in memory: `lake exe wipetest`

Each operation here is run on a secret made for it, and then this process's own memory is searched for that secret
(native/probe.c). `table` says what is found today, and which phase of the wiping work ends each find. The phases
are listed in docs/VAULT.md, under "Tests and the spec", in the paragraph "The wiping work"; this test is a part of
Phase 0. The test fails when memory and the table differ, either way: a find that is gone has its row changed to
clean by whoever ended it, and a new one is caught.

How a search is kept honest:
- A secret is made at run time from a seed, and the test holds it masked. The copies it does make in the clear (what
  it hands the operation, a key in a handle) are named to the probe by address, and a find there is not counted.
- What preparing a run leaves is overwritten before the operation, and the test checks that nothing is left.
- With every search goes a control for each form looked for: an object from Lean's allocator, of that size, made
  before the operation and freed unwiped just after it. If a control is not found where it was, the probe is blind
  and the test fails.
- Memory is copied aside at once after the operation, and searched there. Nothing the test does later can write over
  what a freed block held.
- Before the operation the allocator is given a long list of free blocks of every size from 16 to 512 bytes, so that
  what the operation frees is not handed out again while it runs (`wipe_probe_settle_heap`). That leans on how the
  allocator happens to work, so it is checked each time: a freed block is not the next one handed out, the allocator
  did turn to the list made ready, and at every picture that list had not run out. Without that, a row could say
  clean of a copy that was only written over. It is so checked for freed blocks of 16 to 512 bytes only: a bigger
  one that the operation freed may have been handed out again and written over, and the test would not know.
  `wipetest shaken` runs it all on a heap in another state each time, to show that the rows do not hang on that state.
- A row says how many copies are left, and which of them is the operation's own result once the caller has dropped
  it, apart from the ones made on the way. One more or one fewer of either fails, like one that is new or gone.
- The seed the secrets are made from is printed first, and `wipetest seed N` (or `shaken N`) makes them again.

Only what is in Lean's heap or in untagged memory is held against the table. A find on a stack or in the system
allocator's memory is printed. What cannot be seen at all is said at the end of what is printed. -/

open Vault CryptoKit

namespace Probe
@[extern "wipe_probe_needle"] opaque needle (masked : @& ByteArray) (mask : UInt8) (window : USize) : IO UInt32
@[extern "wipe_probe_account_bytes"] opaque accountBytes (b : @& ByteArray) : IO UInt32
@[extern "wipe_probe_account_string"] opaque accountString (s : @& String) : IO UInt32
@[extern "wipe_probe_account_key"] opaque accountPrivate (k : @& PrivateKey) : IO UInt32
@[extern "wipe_probe_account_key"] opaque accountSymmetric (k : @& SymmetricKey) : IO UInt32
@[extern "wipe_probe_bytes"] opaque bytes (masked : @& ByteArray) (mask : UInt8) : IO ByteArray
@[extern "wipe_probe_string"] opaque string (masked : @& ByteArray) (mask : UInt8) : IO String
@[extern "wipe_probe_masked_bytes"] opaque maskedBytes (b : @& ByteArray) (mask : UInt8) : IO ByteArray
@[extern "wipe_probe_masked_string"] opaque maskedString (s : @& String) (mask : UInt8) : IO ByteArray
@[extern "wipe_probe_wipe_bytes"] opaque wipeBytes (b : @& ByteArray) : IO Unit
@[extern "wipe_probe_wipe_string"] opaque wipeString (s : @& String) : IO Unit
@[extern "wipe_probe_touch"] opaque touch {α : Type} (a : @& α) : IO Unit
@[extern "wipe_probe_control"] opaque control (masked : @& ByteArray) (mask : UInt8) (window : USize) (text : Bool) (group : UInt32) : IO UInt32
@[extern "wipe_probe_controls_free"] opaque controlsFree (group : UInt32) : IO Unit
@[extern "wipe_probe_control_at"] opaque controlAt (id : UInt32) : IO UInt64
@[extern "wipe_probe_malloc_free"] opaque mallocFree (masked : @& ByteArray) (mask : UInt8) : IO Unit
@[extern "wipe_probe_snapshot"] opaque snapshot (slot : UInt32) : IO UInt32
@[extern "wipe_probe_snapshot_drop"] opaque snapshotDrop (slot : UInt32) : IO Unit
@[extern "wipe_probe_scan"] opaque scan (slot : UInt32) (scrub : Bool) : IO UInt32
@[extern "wipe_probe_hit"] opaque hit (i : UInt32) (field : UInt8) : IO UInt64
@[extern "wipe_probe_reset"] opaque reset (u : Unit) : IO Unit
@[extern "wipe_probe_settle_heap"] opaque settleHeap (u : Unit) : IO UInt32
@[extern "wipe_probe_ran_out"] opaque ranOut (slot : UInt32) : IO UInt32
@[extern "wipe_probe_dropped"] opaque dropped (range : UInt32) : IO UInt32
@[extern "wipe_probe_shake"] opaque shake (seed : UInt64) (n : UInt32) : IO Unit
end Probe

/-- Every pattern the test holds is XORed with this, so that the test's own copy is never the secret. -/
def MASK : UInt8 := 0xA5

/-- This many bytes of a pattern in a row count as a copy of it. Twelve, and no more: the smaller the window, the
smaller the piece that is still caught, and a freed block that had 20 of a key's 32 bytes written over still shows
12. It is also the least that every form can bear: in hex 12 characters are 48 bits, and the chance that
some 12 of them stand anywhere in 100 MB by accident is about one in a million; with 8 it would happen every run. A
passphrase's beginning of 12 bytes or more is caught the same way, and a shorter one cannot be told from chance. -/
def WINDOW : Nat := 12

/-! ## Patterns, made masked -/

/-- `n` bytes from a seed, masked as they are made: the clear bytes are never together anywhere. -/
@[noinline] def gen (seed n : Nat) (letters := false) : ByteArray := Id.run do
  let mut b := ByteArray.emptyWithCapacity n
  let mut x : UInt64 := (seed.toUInt64 ^^^ 0x9e3779b97f4a7c15) * 0xbf58476d1ce4e5b9
  for _ in [0:n] do
    x := x * 6364136223846793005 + 1442695040888963407
    let c := (x >>> 56).toUInt8
    b := b.push ((if letters then 97 + c % 26 else c) ^^^ MASK)
  return b

def masked (clear : String) : ByteArray := ⟨clear.toUTF8.data.map (· ^^^ MASK)⟩

/-- Hex of masked bytes, masked: one byte is in the clear at a time. As `Vault.hexOf` writes it. -/
def hexM (m : ByteArray) : ByteArray := Id.run do
  let d := "0123456789abcdef".toUTF8
  let mut o := ByteArray.emptyWithCapacity (2 * m.size)
  for i in [0:m.size] do
    let b := m[i]! ^^^ MASK
    o := (o.push (d[(b / 16).toNat]! ^^^ MASK)).push (d[(b % 16).toNat]! ^^^ MASK)
  return o

/-- Base64 of masked bytes, masked: three bytes are in the clear at a time. As `Vault.toBase64` writes it. -/
def base64M (m : ByteArray) : ByteArray := Id.run do
  let d := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".toUTF8
  let clear (i : Nat) : UInt32 := if i < m.size then (m[i]! ^^^ MASK).toUInt32 else 0
  let mut o := ByteArray.emptyWithCapacity ((m.size + 2) / 3 * 4)
  for j in [0:(m.size + 2) / 3] do
    let i := 3 * j
    let n := (clear i <<< 16) ||| (clear (i + 1) <<< 8) ||| clear (i + 2)
    o := (o.push (d[(n >>> 18).toNat]! ^^^ MASK)).push (d[((n >>> 12) &&& 63).toNat]! ^^^ MASK)
    o := o.push ((if i + 1 < m.size then d[((n >>> 6) &&& 63).toNat]! else 61) ^^^ MASK)
    o := o.push ((if i + 2 < m.size then d[(n &&& 63).toNat]! else 61) ^^^ MASK)
  return o

/-- The bytes read as one number, highest first, as Lean keeps a big number: lowest byte first, moved up by `shift`
bits. The kit's letters are made by dividing by 32, so the number is in memory at every one of the eight shifts. -/
def numberM (m : ByteArray) (shift : Nat) : ByteArray := Id.run do
  let low (i : Nat) : UInt32 := if i < m.size then (m[m.size - 1 - i]! ^^^ MASK).toUInt32 else 0
  let mut o := ByteArray.emptyWithCapacity (m.size + 1)
  for i in [0:if shift == 0 then m.size else m.size + 1] do
    let under := if i == 0 then 0 else low (i - 1)
    o := o.push ((((low i <<< shift.toUInt32) ||| (under >>> (8 - shift).toUInt32)) &&& 255).toUInt8 ^^^ MASK)
  return o

/-- The bytes as an `Array UInt8` holds them: each in a word of its own, as the number `2b + 1`. -/
def boxedM (m : ByteArray) : ByteArray := Id.run do
  let mut o := ByteArray.emptyWithCapacity (8 * m.size)
  for i in [0:m.size] do
    let w := 2 * (m[i]! ^^^ MASK).toUInt32 + 1
    o := (o.push ((w &&& 255).toUInt8 ^^^ MASK)).push ((w >>> 8).toUInt8 ^^^ MASK)
    for _ in [0:6] do o := o.push MASK
  return o

/-! ## What is looked for, and what is found -/

/-- One secret in one form. `patterns` is empty until the secret is known: `sealObject` makes its key itself. -/
structure Want where
  secret : String
  form : String
  patterns : Array ByteArray
  size : Nat
  text : Bool := false
  window : Nat := WINDOW

def want (secret form : String) (m : ByteArray) (text := false) : Want := { secret, form, patterns := #[m], size := m.size, text }

/-- A key's 32 bytes, and the two texts they are written as anywhere in MailVault. -/
def keyForms (secret : String) (m : ByteArray) : Array Want :=
  #[want secret "bytes" m, want secret "base64" (base64M m) true, want secret "hex" (hexM m) true]

/-- A copy the test knows of. `held`: it is the operation's result, and is gone when that is dropped. `key`: it is in
a key's handle, which overwrites it when it goes. -/
structure Copy where
  range : UInt32
  what : String
  held : Bool := false
  key : Bool := false

structure Hit where
  pattern : UInt32
  addr : UInt64
  off : Nat
  len : Nat
  /-- The accounted copy it lies in, plus one; 0 in none. -/
  copy : Nat
  tag : Nat

structure Armed where
  op : String
  wants : Array Want
  /-- For each want, its patterns' numbers and sizes. -/
  ids : Array (Array (UInt32 × Nat))
  /-- A control's number, the picture it is for, and its size. -/
  controls : Array (UInt32 × UInt32 × Nat)

structure Finding where
  op : String
  secret : String
  form : String
  /-- Copies the operation made on the way and left, in Lean's heap or in untagged memory. -/
  made : Array String
  /-- What it gave back, where that still lies once the caller has dropped it. -/
  result : Array String
  /-- What of it is on a stack or in the system allocator's memory: printed, and held against nothing. -/
  outside : String := ""

structure Ctx where
  bad : IO.Ref Nat
  findings : IO.Ref (Array Finding)
  made : IO.Ref Nat
  seed : Nat

def listed (said : Array String) : String := s!"{said.size} {if said.size == 1 then "copy" else "copies"}: {"; ".intercalate said.toList}"

def Finding.found (f : Finding) : Bool := !(f.made.isEmpty && f.result.isEmpty)

def Finding.detail (f : Finding) : String :=
  "; ".intercalate ((if f.made.isEmpty then [] else [s!"made on the way, {listed f.made}"])
    ++ (if f.result.isEmpty then [] else [s!"the result itself, dropped unwiped, {listed f.result}"]))

def Ctx.check (c : Ctx) (what : String) (ok : Bool) : IO Unit := do
  IO.println s!"{if ok then "ok  " else "FAIL"} {what}"
  unless ok do c.bad.modify (· + 1)

/-- A seed nothing else here uses. -/
def Ctx.fresh (c : Ctx) : IO Nat := do
  c.made.modify (· + 1)
  return c.seed + 7919 * (← c.made.get)

/-- The system's own tags on memory (`mach/vm_statistics.h`): a stack's, and the ones its `malloc` uses. -/
def STACK : Nat := 30
def SYSTEM : List Nat := [1, 2, 3, 4, 6, 7, 8, 9, 11, 12]

/-- The kind of memory, by the system's tag on the region. The allocator in Lean's runtime, mimalloc, asks for its
memory under 100; the globals have no tag. -/
def place (tag : Nat) : String :=
  if tag == STACK then "on a stack" else if tag == 100 then "in Lean's heap"
  else if SYSTEM.contains tag then "in the system allocator's memory"
  else if tag == 0 then "in untagged memory" else s!"in memory tagged {tag}"

/-- A find here is printed and held against nothing. A stack: no phase of the wiping work (docs/VAULT.md) wipes a
stack frame, and what a system library leaves in a frame it has returned from changes with the system. The system allocator: whether a freed block of its
can be read at all changes with the system too, so a find there is no steady answer. -/
def outside (tag : Nat) : Bool := tag == STACK || SYSTEM.contains tag

def hex (n : UInt64) : String := String.ofList (Nat.toDigits 16 n.toNat)

def Hit.say (h : Hit) (size : Nat) : String :=
  s!"{if h.len == size then "whole" else s!"bytes {h.off} to {h.off + h.len} of {size}"} {place h.tag} at 0x{hex h.addr}"

def hits (slot : UInt32) (scrub := false) : IO (Array Hit) := do
  let n ← Probe.scan slot scrub
  if n == 0xffffffff then throw <| IO.userError "the probe could not search: no picture, or more finds than it keeps"
  let mut out := #[]
  for i in [0:n.toNat] do
    let f (k : UInt8) := Probe.hit i.toUInt32 k
    out := out.push { pattern := (← f 0).toUInt32, addr := ← f 1, off := (← f 2).toNat, len := (← f 3).toNat, copy := (← f 4).toNat, tag := (← f 5).toNat }
  return out

/-- Kilobytes copied. -/
def picture (slot : UInt32) : IO UInt32 := do
  let kb ← Probe.snapshot slot
  if kb == 0 then throw <| IO.userError "the probe could not copy this process's memory"
  return kb

def patternOf (m : ByteArray) (window : Nat) : IO UInt32 := do
  let id ← Probe.needle m MASK window.toUSize
  if id == 0xffffffff then throw <| IO.userError "the probe has no room for another pattern"
  return id

/-- Before an operation: its patterns are given to the probe, what preparing left is overwritten, and a control is made
for every form and every picture to come. The copies the test holds must be accounted for before this. -/
def arm (c : Ctx) (op : String) (wants : Array Want) (pictures : List UInt32) : IO Armed := do
  let mut ids := #[]
  for w in wants do
    let mut mine := #[]
    for m in w.patterns do mine := mine.push (← patternOf m w.window, m.size)
    ids := ids.push mine
  discard <| picture 0
  discard <| hits 0 (scrub := true)
  discard <| picture 0
  let left := (← hits 0).filter (·.copy == 0)
  Probe.snapshotDrop 0
  c.check s!"{op}: before it runs, its secrets are nowhere in memory but where the test holds them" left.isEmpty
  let mut controls := #[]
  for w in wants do
    for p in pictures do
      let id ← Probe.control (gen (← c.fresh) w.size w.text) MASK w.window.toUSize w.text p
      if id == 0xffffffff then throw <| IO.userError "the probe has no room for another control"
      controls := controls.push (id, p, w.size)
  -- a count of sizes in each byte: see `settled` in native/probe.c
  let settled ← Probe.settleHeap ()
  let (atOnce, short, notBack) := (settled &&& 255, (settled >>> 8) &&& 255, (settled >>> 16) &&& 255)
  c.check s!"{op}: the allocator does not hand a freed block out again at once, of any size from 16 to 512 bytes (heap settling still works with it)" (atOnce == 0)
  c.check (s!"{op}: of every such size, a run of free blocks was made ready as long as was asked, and the allocator came back to it"
    ++ (if short == 0 then "" else s!". For {short} sizes the run came out short")
    ++ (if notBack == 0 then "" else s!". For {notBack} sizes the allocator did not come back to the run: the check that free blocks were still left could not fail"))
    (short == 0 && notBack == 0)
  return { op, wants, ids, controls }

/-- A secret that was not known before the operation, given to the probe once the picture is taken. -/
def Armed.learn (a : Armed) (known : Array Want) : IO Armed := do
  let mut ids := #[]
  for w in a.wants, have' in a.ids do
    match known.find? fun k => k.secret == w.secret && k.form == w.form with
    | some k =>
      let mut mine := have'
      for m in k.patterns do mine := mine.push (← patternOf m w.window, m.size)
      ids := ids.push mine
    | none => ids := ids.push have'
  return { a with ids }

/-- The two moments a picture is taken at. Each frees its controls first. Both are calls into the probe and nothing
more, so nothing of any size is allocated in Lean's heap between an operation and its picture. -/
def whileHeld : IO Unit := do Probe.controlsFree 0; discard <| picture 0
def afterwards : IO Unit := do Probe.controlsFree 1; discard <| picture 1

/-- Reads one picture: the controls, the copies the test knows of, and then each secret in each form. Only the picture
taken after the result is dropped is held against the table. -/
def judge (c : Ctx) (a : Armed) (slot : UInt32) (copies : List Copy) : IO Unit := do
  let after := slot == 1
  let hs ← hits slot
  let when' := if after then "afterwards" else "while its result is held"
  let mut blind := 0
  let mut controls := 0
  for (id, p, size) in a.controls do
    if p == slot then
      controls := controls + 1
      let at' ← Probe.controlAt id
      unless hs.any fun h => h.pattern == id && at' ≤ h.addr && h.addr + h.len.toUInt64 ≤ at' + size.toUInt64 do blind := blind + 1
  c.check s!"{a.op}, {when'}: all {controls} controls, freed unwiped at that moment, are found where they were" (blind == 0 && controls > 0)
  -- without this a block the operation freed may have been handed out again, and a copy in it written over unseen
  let out ← Probe.ranOut slot
  c.check (s!"{a.op}, {when'}: of every size from 16 to 512 bytes, free blocks made ready beforehand were still left, so nothing the operation freed was handed out again"
    ++ (if out == 0 then "" else if out == 0xffffffff then ". The heap was not made ready at all"
      else s!". For {out} sizes none was left. If the operation has come to allocate more, the run length in lean/native/probe.c (`enough` in `wipe_probe_settle_heap`) may need raising"))
    (out == 0)
  for k in copies do
    let there := hs.any (·.copy == k.range.toNat + 1)
    if after && k.held then
      if k.key then c.check s!"{a.op}, {when'}: nothing is left where {k.what} was" (!there)
      -- else a result that is still alive would read just as one that was dropped and not wiped
      else c.check s!"{a.op}, {when'}: {k.what} was freed by then" ((← Probe.dropped k.range) == 1)
    else c.check s!"{a.op}, {when'}: {k.what} is seen where it is, and is not counted" there
  for w in a.wants, ids in a.ids do
    let mut made := #[]
    let mut result := #[]
    let mut out := #[]
    for h in hs do
      if let some (_, size) := ids.find? (·.1 == h.pattern) then
        match copies.find? fun k => h.copy != 0 && k.range.toNat + 1 == h.copy with
        -- what was the result's own while it was held is a stray copy once the result is dropped
        | some k => if after && k.held then result := result.push (h.say size)
        | none =>
          if h.copy != 0 then pure ()
          else if outside h.tag then out := out.push (h.say size) else made := made.push (h.say size)
    let finding : Finding := { op := a.op, secret := w.secret, form := w.form, made, result, outside := if out.isEmpty then "" else listed out }
    if after then c.findings.modify (·.push finding)
    else unless made.isEmpty && out.isEmpty do IO.println s!"     {a.op}, {when'}: {w.secret} as {w.form}, in nobody's hands: {listed (made ++ out)}"

/-- A pure operation, run when this is, and not sooner or later. -/
@[noinline] def now (f : Unit → α) : IO α := pure (f ())

/-- A secret the test was given in the clear: masked, and its clear bytes overwritten where they lie. -/
def take (b : ByteArray) : IO ByteArray := do
  let m ← Probe.maskedBytes b MASK
  Probe.wipeBytes b
  return m

/-- The test's own copy for the operation to read, and its account of it. -/
def bytesFor (m : ByteArray) (what : String) : IO (ByteArray × Copy) := do
  let b ← Probe.bytes m MASK
  return (b, { range := ← Probe.accountBytes b, what })

def textFor (m : ByteArray) (what : String) : IO (String × Copy) := do
  let s ← Probe.string m MASK
  return (s, { range := ← Probe.accountString s, what })

/-! ## What is found today

`found` names the phase of the wiping work that ends it; then its row becomes `clean`. It also says how many copies
there are: `made` on the way and left behind, and `result`, which is what the operation gave back, lying where it was
once the caller dropped it. The two end differently (one inside the operation, the other by what kind of thing it
gives back), so a phase that ends only one of them has a number to change. A row is `unstable` where this test can
give no steady answer, with the reason: it is printed, and held against nothing. -/

inductive Today where
  | found (endedBy : String) (made : Nat) (result : Nat := 0)
  | clean
  | unstable (why : String)

structure Row where
  op : String
  secret : String
  form : String
  today : Today

def rows (op secret : String) (forms : List (String × Today)) : List Row := forms.map fun (form, today) => { op, secret, form, today }

/-- A key that is left in no form. -/
def nowhere : List (String × Today) := [("bytes", .clean), ("base64", .clean), ("hex", .clean)]
/-- A key whose bytes are left in a freed `ByteArray`, and that is written as text nowhere here. -/
def asBytes (endedBy : String) (made := 1) (result := 0) : List (String × Today) :=
  [("bytes", .found endedBy made result), ("base64", .clean), ("hex", .clean)]

/-- Lean keeps a big number's digits in the system allocator's memory, and that reads as zero once freed on this
macOS with no wipe at all. The codec does make the number; this test cannot say what becomes of it. -/
def bigNumber : Today := .unstable "the codec makes this number in the system allocator's memory, where a freed block cannot be seen"

def table : List Row :=
  -- `p` is a copy without the spaces around it, and it is what `settle` gives back: nothing else is left
  rows "settle" "the passphrase" [("UTF-8", .found "Phase 3" 0 1)]
  -- `settled.toUTF8`. The master key is made inside a handle and never leaves it
  ++ rows "Opener.ofPassphrase" "the passphrase" [("UTF-8", .found "Phase 3" 1)]
  ++ rows "Opener.ofPassphrase" "the master key" nowhere
  -- `keyFrom` takes the bytes out of one handle to put them in another
  ++ rows "Opener.ofPassphrase" "the holder key" (asBytes "Phase 1")
  -- the proof is a `ByteArray` in the opener it gives back, and in Lean's heap it is nowhere else
  ++ rows "Opener.ofPassphrase" "the proof" (asBytes "Phase 1" 0 1)
  -- the kit is read where the caller has it; what `hkdf` makes of it is a `ByteArray`
  ++ rows "Opener.ofKit" "the kit" nowhere
  ++ rows "Opener.ofKit" "the kit's master key" (asBytes "Phase 1")
  ++ rows "Opener.ofKit" "the holder key" (asBytes "Phase 1")
  ++ rows "Opener.ofKit" "the proof" (asBytes "Phase 1" 0 1)
  -- `k ++ …` is a copy. The text is put together from pieces: one of them is left, and then the text it gives back
  ++ rows "kitText" "the kit" (asBytes "Phase 4" ++ [("its text", .found "Phase 4" 1 1), ("a big number", bigNumber)])
  -- `toUpper` is a copy of the text; the bytes come back as a list, an array of boxed bytes, 22 bytes, and then the
  -- 20 it gives back
  ++ rows "kitOf?" "the kit" (asBytes "Phase 4" 1 1 ++ [("its text", .found "Phase 4" 1), ("a big number", bigNumber),
    ("an array of boxed bytes", .found "Phase 4" 1)])
  -- `e.key.toBytes`, to seal it
  ++ rows "Epoch.lock" "the epoch key" (asBytes "Phase 1")
  -- what `open` gives, before it is a key again
  ++ rows "Epoch.unlock" "the epoch key" (asBytes "Phase 1")
  -- `random 32`, sealed to the epoch and made a key
  ++ rows "sealObject" "the epoch key" nowhere
  ++ rows "sealObject" "the object key" (asBytes "Phase 1")
  ++ rows "openBeginning" "the epoch key" nowhere
  ++ rows "openBeginning" "the object key" (asBytes "Phase 1")

/-! ## The probe itself -/

def probeItself (c : Ctx) : IO Unit := do
  Probe.reset ()
  let known := (gen 1 32).data.map (· ^^^ MASK)
  c.check "the test's own hex and base64 are the library's" (hexM (gen 1 32) == masked (hexOf ⟨known⟩) && base64M (gen 1 32) == masked (toBase64 ⟨known⟩)
    && base64M (gen 1 20) == masked (toBase64 ⟨(gen 1 20).data.map (· ^^^ MASK)⟩))
  let never ← patternOf (gen (← c.fresh) 32) WINDOW
  let liveM := gen (← c.fresh) 32
  let live ← patternOf liveM WINDOW
  let (mine, _) ← bytesFor liveM "a copy the test holds"
  -- a copy of a beginning only, and then something that is no letter: 12 bytes are caught, 11 are not
  let whole := gen (← c.fresh) 40 true
  let part ← patternOf whole WINDOW
  let begun ← Probe.control (whole.extract 0 12 ++ masked "." ++ gen (← c.fresh) 27 true) MASK 40 true 1
  let short ← Probe.control (whole.extract 0 11 ++ masked "." ++ gen (← c.fresh) 28 true) MASK 40 true 1
  let numberBytes := gen (← c.fresh) 22
  let number ← patternOf (numberM numberBytes 0) WINDOW
  let big ← now fun _ => (List.range 22).foldl (fun n i => n * 256 + (numberBytes[i]! ^^^ MASK).toNat) 0
  let small := gen (← c.fresh) 32
  let native ← patternOf small WINDOW
  Probe.mallocFree small MASK
  Probe.controlsFree 1
  let kb ← picture 1
  Probe.touch mine
  Probe.touch big
  let hs ← hits 1
  let begunAt ← Probe.controlAt begun
  let shortAt ← Probe.controlAt short
  c.check "a pattern that was never made is found nowhere, though the test holds it masked" (!hs.any (·.pattern == never))
  c.check "a copy the test holds is found once, at the address it gave, and is not counted" ((hs.filter (·.pattern == live)).map (·.copy) == #[1])
  c.check "a freed copy of only the first 12 bytes is found, as a part" (hs.any fun h => h.pattern == part && h.addr == begunAt && h.off == 0 && h.len == 12)
  c.check "and one of the first 11 is not: that is under the window" (!hs.any fun h => h.pattern == part && h.addr == shortAt)
  c.check s!"a big number the test holds is found as the kit's patterns write one ({match hs.find? (·.pattern == number) with | some h => h.say 22 | none => "not seen"})" (hs.any (·.pattern == number))
  IO.println s!"     a picture of this process's memory is {kb / 1024} MB"
  IO.println s!"     a freed 32-byte block of the system allocator, not wiped: {if hs.any (·.pattern == native) then "seen" else "not seen"} (reported, not required)"
  Probe.wipeBytes mine

/-! ## The operations

Each is run inside a function of its own that takes the first picture before it returns. Whatever the operation gave
back is a local of that function, so it has been dropped by the time the function has returned and the second picture
is taken. Between the operation and a picture there are only calls into the probe. -/

def failed (c : Ctx) (op : String) : IO Unit := c.check s!"{op}: it does what it is asked, so that there is something to search for" false

/-- What `Vault.opener` makes of a master key, masked: the holder key's 32 bytes, and the proof. -/
def madeOf (master : SymmetricKey) : IO (ByteArray × ByteArray) := do
  let mut holder := none
  for i in [0:8] do
    if holder.isNone then
      let b ← now fun _ => (master.derive s!"MailVault 3 holder {i}".toUTF8).toBytes
      let is ← now fun _ => (PrivateKey.ofBytes? b).isSome
      let m ← take b
      if is then holder := some m
  let some found := holder | throw <| IO.userError "no holder key from this master key"
  return (found, ← take (← now fun _ => (master.derive "MailVault 3 proof".toUTF8).toBytes))

/-- A P-256 key whose 32 bytes the test knows, masked. -/
def keyKnown (c : Ctx) : IO (ByteArray × PrivateKey) := do
  for _ in [0:8] do
    let m := gen (← c.fresh) 32
    let b ← Probe.bytes m MASK
    let k ← now fun _ => PrivateKey.ofBytes? b
    Probe.wipeBytes b
    if let some k := k then return (m, k)
  throw <| IO.userError "no P-256 key from eight seeds"

/-- The number of the first copy it accounted for plus one, or 0 when the operation gave nothing. -/
@[noinline] def settleRun (typed : @& String) : IO UInt32 := do
  match ← now fun _ => settle typed with
  | .ok s =>
    let mine ← Probe.accountString s
    whileHeld
    Probe.touch s
    return mine + 1
  | .error _ => return 0

def settleTest (c : Ctx) : IO Unit := do
  let op := "settle"
  Probe.reset ()
  let p := gen (← c.fresh) 28 true
  let (typed, mine) ← textFor (masked "  " ++ p ++ masked " ") "the text as it was typed"
  let a ← arm c op #[want "the passphrase" "UTF-8" p true] [0, 1]
  let r ← settleRun typed
  afterwards
  Probe.touch typed
  if r == 0 then failed c op else
    let copies := [mine, { range := r - 1, what := "the settled passphrase it gave", held := true }]
    judge c a 0 copies
    judge c a 1 copies
  Probe.wipeString typed

@[noinline] def openerRun (o : Option Opener) : IO UInt32 := do
  match o with
  | some o =>
    let key ← Probe.accountPrivate o.key
    discard <| Probe.accountBytes o.proof
    whileHeld
    Probe.touch o
    return key + 1
  | none => return 0

@[noinline] def ofPassphraseRun (settled : @& String) (salt : @& ByteArray) (rounds : Nat) : IO UInt32 := do
  openerRun (← now fun _ => Opener.ofPassphrase settled salt rounds)

@[noinline] def ofKitRun (k : @& ByteArray) : IO UInt32 := do
  openerRun (← now fun _ => Opener.ofKit k)

def openerCopies (r : UInt32) : List Copy :=
  [{ range := r - 1, what := "the holder key in the opener's handle", held := true, key := true },
   { range := r, what := "the proof in the opener", held := true }]

def ofPassphraseTest (c : Ctx) : IO Unit := do
  let op := "Opener.ofPassphrase"
  Probe.reset ()
  let p := gen (← c.fresh) 28 true
  let salt := gen (← c.fresh) 16
  -- few rounds: what is left does not depend on how many
  let rounds := 1000
  let clear ← Probe.bytes p MASK
  let master ← now fun _ => SymmetricKey.ofPassword? clear salt rounds
  Probe.wipeBytes clear
  let some master := master | failed c op
  let masterM ← take (← now fun _ => master.toBytes)
  let (holderM, proofM) ← madeOf master
  let (settled, mine) ← textFor p "the passphrase the test holds"
  let a ← arm c op (#[want "the passphrase" "UTF-8" p] ++ keyForms "the master key" masterM ++ keyForms "the holder key" holderM ++ keyForms "the proof" proofM) [0, 1]
  let r ← ofPassphraseRun settled salt rounds
  afterwards
  Probe.touch settled
  if r == 0 then failed c op else
    judge c a 0 (mine :: openerCopies r)
    judge c a 1 (mine :: openerCopies r)
  Probe.wipeString settled

def ofKitTest (c : Ctx) : IO Unit := do
  let op := "Opener.ofKit"
  Probe.reset ()
  let kM := gen (← c.fresh) 20
  let clear ← Probe.bytes kM MASK
  let made ← now fun _ => hkdf clear .empty "MailVault 3 kit".toUTF8 32
  Probe.wipeBytes clear
  let some made := made | failed c op
  let master ← now fun _ => SymmetricKey.ofBytes? made
  let masterM ← take made
  let some master := master | failed c op
  let (holderM, proofM) ← madeOf master
  let (k, mine) ← bytesFor kM "the kit the test holds"
  let a ← arm c op (keyForms "the kit" kM ++ keyForms "the kit's master key" masterM ++ keyForms "the holder key" holderM ++ keyForms "the proof" proofM) [0, 1]
  let r ← ofKitRun k
  afterwards
  Probe.touch k
  if r == 0 then failed c op else
    judge c a 0 (mine :: openerCopies r)
    judge c a 1 (mine :: openerCopies r)
  Probe.wipeBytes k

/-- The kit as the codec has it on the way: the 20 bytes and the two that check them, as one number. -/
def kitNumber (kM : ByteArray) (checks : ByteArray) : Array ByteArray :=
  ((List.range 8).map (numberM (kM ++ ⟨(checks.extract 0 2).data.map (· ^^^ MASK)⟩))).toArray

@[noinline] def kitTextRun (k : @& ByteArray) : IO UInt32 := do
  let t ← now fun _ => kitText k
  if t.length != 44 then return 0
  let mine ← Probe.accountString t
  whileHeld
  Probe.touch t
  return mine + 1

/-- The kit's forms that both ways of the codec are searched for, and its text masked. -/
def kitForms (kM : ByteArray) : IO (Array Want × ByteArray) := do
  let clear ← Probe.bytes kM MASK
  let checks ← now fun _ => sha256 clear
  let text ← now fun _ => kitText clear
  let textM ← Probe.maskedString text MASK
  Probe.wipeString text
  Probe.wipeBytes clear
  let number := kitNumber kM checks
  return (keyForms "the kit" kM ++ #[want "the kit" "its text" textM true,
    { secret := "the kit", form := "a big number", patterns := number, size := 22 }], textM)

def kitTextTest (c : Ctx) : IO Unit := do
  let op := "kitText"
  Probe.reset ()
  let kM := gen (← c.fresh) 20
  let (wants, _) ← kitForms kM
  let (k, mine) ← bytesFor kM "the kit the test holds"
  let a ← arm c op wants [0, 1]
  let r ← kitTextRun k
  afterwards
  Probe.touch k
  if r == 0 then failed c op else
    let copies := [mine, { range := r - 1, what := "the kit's text it gave", held := true }]
    judge c a 0 copies
    judge c a 1 copies
  Probe.wipeBytes k

@[noinline] def kitOfRun (text : @& String) : IO UInt32 := do
  match ← now fun _ => kitOf? text with
  | some k =>
    let mine ← Probe.accountBytes k
    whileHeld
    Probe.touch k
    return mine + 1
  | none => return 0

def kitOfTest (c : Ctx) : IO Unit := do
  let op := "kitOf?"
  Probe.reset ()
  let kM := gen (← c.fresh) 20
  let (wants, textM) ← kitForms kM
  -- the 22 bytes it reads back are for a moment an array of boxed bytes; twelve of its words are the window
  let clear ← Probe.bytes kM MASK
  let checks ← now fun _ => sha256 clear
  Probe.wipeBytes clear
  let boxed := boxedM (kM ++ ⟨(checks.extract 0 2).data.map (· ^^^ MASK)⟩)
  let (text, mine) ← textFor textM "the kit's text the test holds"
  let a ← arm c op (wants.push { secret := "the kit", form := "an array of boxed bytes", patterns := #[boxed], size := boxed.size, window := 96 }) [0, 1]
  let r ← kitOfRun text
  afterwards
  Probe.touch text
  if r == 0 then failed c op else
    let copies := [mine, { range := r - 1, what := "the kit it gave", held := true }]
    judge c a 0 copies
    judge c a 1 copies
  Probe.wipeString text

@[noinline] def lockRun (e : @& Epoch) (to : @& PublicKey) : IO Bool := do
  return (← Epoch.lock e "holder" to).isSome

def lockTest (c : Ctx) : IO Unit := do
  let op := "Epoch.lock"
  Probe.reset ()
  let (eM, key) ← keyKnown c
  let e : Epoch := { number := 7, key }
  let mine : Copy := { range := ← Probe.accountPrivate e.key, what := "the epoch key in the handle the test holds", key := true }
  let to := (← PrivateKey.generate).publicKey
  let a ← arm c op (keyForms "the epoch key" eM) [1]
  let did ← lockRun e to
  afterwards
  Probe.touch e
  if did then judge c a 1 [mine] else failed c op

@[noinline] def unlockRun (pub : @& PublicKey) (by' : @& PrivateKey) (locked : @& ByteArray) : IO UInt32 := do
  match ← now fun _ => Epoch.unlock 7 pub "holder" by' locked with
  | some e =>
    let mine ← Probe.accountPrivate e.key
    whileHeld
    Probe.touch e
    return mine + 1
  | none => return 0

def unlockTest (c : Ctx) : IO Unit := do
  let op := "Epoch.unlock"
  Probe.reset ()
  let eM := (← keyKnown c).1
  let holder ← PrivateKey.generate
  -- locked as `Epoch.lock` locks it, without that function's own copy of the key
  let clear ← Probe.bytes eM MASK
  let pub ← now fun _ => (PrivateKey.ofBytes? clear).map (·.publicKey)
  let locked ← holder.publicKey.seal "MailVault 3 key".toUTF8 "7\nholder".toUTF8 clear
  Probe.wipeBytes clear
  let (some pub, some locked) := (pub, locked) | failed c op
  let a ← arm c op (keyForms "the epoch key" eM) [0, 1]
  let r ← unlockRun pub holder locked
  afterwards
  Probe.touch holder
  if r == 0 then failed c op else
    let copies := [{ range := r - 1, what := "the epoch key in the handle it gave", held := true, key := true }]
    judge c a 0 copies
    judge c a 1 copies

def part : List (String × String × ByteArray) := [("note", "text/plain", "nothing secret: the test is after the key".toUTF8)]

@[noinline] def sealRun (e : @& Epoch) : IO (Option ByteArray) := sealObject e "0123456789abcdef" part

def sealTest (c : Ctx) : IO Unit := do
  let op := "sealObject"
  Probe.reset ()
  let (eM, key) ← keyKnown c
  let e : Epoch := { number := 7, key }
  let mine : Copy := { range := ← Probe.accountPrivate e.key, what := "the epoch key in the handle the test holds", key := true }
  -- the object's key is made inside: its patterns are given once the picture is taken
  let later := keyForms "the object key" (gen 0 32) |>.map ({ · with patterns := #[] })
  let a ← arm c op (keyForms "the epoch key" eM ++ later) [1]
  let object ← sealRun e
  afterwards
  Probe.touch e
  let some object := object | failed c op
  let some o := openBeginning [e] "0123456789abcdef" object | failed c op
  let a ← a.learn (keyForms "the object key" (← take o.key.toBytes))
  judge c a 1 [mine]

@[noinline] def openRun (ring : @& Ring) (object : @& ByteArray) : IO UInt32 := do
  match ← now fun _ => openBeginning ring "0123456789abcdef" object with
  | some o =>
    let mine ← Probe.accountSymmetric o.key
    whileHeld
    Probe.touch o
    return mine + 1
  | none => return 0

def openTest (c : Ctx) : IO Unit := do
  let op := "openBeginning"
  Probe.reset ()
  let (eM, key) ← keyKnown c
  let e : Epoch := { number := 7, key }
  let mine : Copy := { range := ← Probe.accountPrivate e.key, what := "the epoch key in the handle the test holds", key := true }
  let some object ← sealObject e "0123456789abcdef" part | failed c op
  let some o ← now fun _ => openBeginning [e] "0123456789abcdef" object | failed c op
  let keyM ← take (← now fun _ => o.key.toBytes)
  let ring : Ring := [e]
  let a ← arm c op (keyForms "the epoch key" eM ++ keyForms "the object key" keyM) [0, 1]
  let r ← openRun ring object
  afterwards
  Probe.touch ring
  if r == 0 then failed c op else
    let copies := [mine, { range := r - 1, what := "the object key in the handle it gave", held := true, key := true }]
    judge c a 0 copies
    judge c a 1 copies

/-- Every find against the table, both ways, and every row against what was measured. -/
def againstTable (c : Ctx) : IO Unit := do
  let fs ← c.findings.get
  let mut unasserted := 0
  let mut outside := 0
  for f in fs do
    match table.find? fun r => r.op == f.op && r.secret == f.secret && r.form == f.form with
    | none => c.check s!"{f.op}, {f.secret} as {f.form}: the table has a row for it ({if f.found then f.detail else "no copy"})" false
    | some r =>
      match r.today, f.found with
      | .found by' made result, true =>
        if f.made.size == made && f.result.size == result then c.check s!"{f.op} leaves {f.secret} as {f.form}, which {by'} is to end: {f.detail}" true
        else c.check s!"{f.op} leaves {f.secret} as {f.form}, the table says: {made} made on the way and {result} the result itself. It is not so: {f.detail}. If {by'} ended a part of it, its row is to say what is left" false
      | .found by' _ _, false => c.check s!"{f.op} leaves {f.secret} as {f.form}, the table says. It no longer does: if {by'} ended it, its row is to say clean" false
      | .clean, false => c.check s!"{f.op} leaves no copy of {f.secret} as {f.form}" true
      | .clean, true => c.check s!"{f.op} leaves no copy of {f.secret} as {f.form}. It does: {f.detail}" false
      | .unstable why, found =>
        unasserted := unasserted + 1
        IO.println s!"--   {f.op}, {f.secret} as {f.form}: {if found then f.detail else "no copy seen"}. Not held against the table: {why}"
    unless f.outside.isEmpty do
      outside := outside + 1
      IO.println s!"--   {f.op}, {f.secret} as {f.form}, outside Lean's heap: {f.outside}. Not held against the table: see below"
  for r in table do
    unless fs.any fun f => r.op == f.op && r.secret == f.secret && r.form == f.form do
      c.check s!"{r.op}, {r.secret} as {r.form}: the table's row was measured" false
  IO.println s!"     {fs.size} rows: {(fs.filter (·.found)).size} found and {(fs.filter (!·.found)).size} clean, of which {unasserted} are not held against the table"
  IO.println s!"     A copy on a stack or in the system allocator's memory is printed and held against nothing ({outside} this time):"
  IO.println "     no phase of the wiping work (docs/VAULT.md) wipes a stack frame, and what a system library leaves behind"
  IO.println "     changes with the system."
  IO.println "     Not seen at all, and so not shown clean: a block of the system allocator once it is freed (a key's handle,"
  IO.println "     Swift's and CryptoKit's own copies, a big number), registers, the kernel's and other processes' copies, and"
  IO.println "     a secret that is not in consecutive bytes, such as a list of characters."
  IO.println "     Not known of a block in Lean's heap of more than 512 bytes: whether it was handed out again and written over"
  IO.println "     after the operation freed it. That is checked for freed blocks of 16 to 512 bytes only."
  IO.println s!"     Passed over by the search itself: a copy of fewer than {WINDOW} bytes in a row; a partial copy that begins just where"
  IO.println "     the secret has two zero bytes in a row (about one 32-byte key in 2,000 has such a place); and a copy that lies"
  IO.println "     across the end of one region of memory and the start of the next."

def tests (c : Ctx) : IO Unit := do
  probeItself c
  settleTest c
  ofPassphraseTest c
  ofKitTest c
  kitTextTest c
  kitOfTest c
  lockTest c
  unlockTest c
  sealTest c
  openTest c
  againstTable c

/-- `wipetest`, or `wipetest shaken` to run it on a heap that is in another state each time: the rows must not hang
on where the allocator happens to put things. Either takes the seed of an earlier run, which that run printed first:
`wipetest seed N`, `wipetest shaken N`. -/
def main (args : List String) : IO UInt32 := do
  let drawn := ((← IO.monoNanosNow) + (ofBe32 (← random 4) 0) * 4294967296) % 9223372036854775808
  let asked : Option (Bool × Nat) := match args with
    | [] => some (false, drawn)
    | ["shaken"] => some (true, drawn)
    | ["seed", n] => n.toNat?.map (false, ·)
    | ["shaken", n] => n.toNat?.map (true, ·)
    | _ => none
  let some (shaken, seed) := asked
    | IO.eprintln "usage: wipetest [seed N | shaken [N]]"
      return 2
  let c : Ctx := { bad := ← IO.mkRef 0, findings := ← IO.mkRef #[], made := ← IO.mkRef 0, seed }
  IO.println s!"     seed {seed}: `wipetest {if shaken then "shaken" else "seed"} {seed}` makes the same passphrases, kits and epoch keys again."
  IO.println "     Not the same again: the keys CryptoKit makes itself, and where the system puts this process's memory"
  if shaken then
    let n := (((seed.toUInt64 * (0x9e3779b97f4a7c15 : UInt64)) >>> (40 : UInt64)).toNat) % 20000
    Probe.shake seed.toUInt64 n.toUInt32
    IO.println s!"     the heap was shaken first: {n} objects made, about half of them freed"
  tests c
  let bad ← c.bad.get
  IO.println (if bad == 0 then "wipetest: all hold" else s!"wipetest: {bad} FAILED")
  return if bad == 0 then 0 else 1
