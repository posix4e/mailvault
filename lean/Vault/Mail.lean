import CryptoKit
import Init.Data.ByteSpan
import Init.Data.MutByteSlice
import Lean.Data.Json
import Vault.Keys

/-! # Opening mail

The layout is in src/seal/item.ts. Whatever was changed, moved, or cut short does not open, and is `none` here: the mail
around it is not touched (SEAL-04). -/

namespace Vault
open CryptoKit Lean

private def info : ByteArray := "MailVault 3".toUTF8
private def boundTo (kind id : String) (epoch : Nat) : ByteArray := s!"{kind}\n{id}\n{epoch}".toUTF8

abbrev Ring := List Epoch
def Ring.at (r : Ring) (n : Nat) : Option Epoch := r.find? (·.number == n)

/-- What a list shows of a message. -/
def openEnvelope (r : Ring) (id : String) (epoch : Nat) (sealed : ByteArray) : Option Json := do
  let plain ← (← r.at epoch).key.open info (boundTo "envelope" id epoch) sealed
  (Json.parse (← String.fromUTF8? plain)).toOption

/-- A sender the owner ruled on or made a rule for (an address, or `@domain`), sealed by the vault as a "sender" item
bound to its mark (src/sort/senders.ts, src/sort/rules.ts). -/
def openSender (r : Ring) (mark : String) (epoch : Nat) (sealed : ByteArray) : Option String := do
  String.fromUTF8? (← (← r.at epoch).key.open info (boundTo "sender" mark epoch) sealed)

structure Part where
  name : String
  type : String
  bytes : Nat
  deriving FromJson, Repr

/-- A message's object, opened as far as its table: the parts, and what opens each. -/
structure Opened where
  head : ByteArray
  key : SymmetricKey
  object : ByteArray
  first : Nat
  parts : Array Part

def MAGIC : ByteArray := ⟨#[0x4d, 0x56, 0x33, 1]⟩
def PIECE : Nat := 1024 * 1024
def HEAD : Nat := 12 + 32 + 81
def sealedLength (n : Nat) : Nat := n + 16 * max 1 ((n + PIECE - 1) / PIECE)

/-- Part `part`, whose sealed bytes start at `start` and are `length` long, opened directly into one pre-sized buffer. -/
private def openPart (key : SymmetricKey) (head object : ByteArray) (part start length : Nat) : Option ByteArray := do
  guard (start + length ≤ object.size ∧ length ≥ 16)
  key.openPieces head object { off := start.toUSize, len := length.toUSize } part.toUSize PIECE.toUSize

/-- An object's beginning, opened: enough to know every part and where each is. `object` may stop anywhere after the
table; `part` then answers for what is there. -/
def openBeginning (r : Ring) (id : String) (object : ByteArray) : Option Opened := do
  guard (object.size > HEAD ∧ ByteSpan.eqBytes object (ByteSpan.ofOffLen object 0 4) MAGIC (ByteSpan.whole MAGIC))
  let head := ByteSpan.toByteArray object (ByteSpan.ofOffLen object 0 12)
  let epoch := ofBe32 head 4
  let first := ofBe32 head 8
  let lockedSpan := ByteSpan.ofOffLen object 12 (HEAD - 12).toUSize
  let key ← SymmetricKey.ofBytes? (← (← r.at epoch).key.openSpan info (boundTo "object" id epoch) object lockedSpan)
  let table ← openPart key head object 0 HEAD first
  let j ← (Json.parse (← String.fromUTF8? table)).toOption
  let parts ← (j.getObjValAs? (Array Part) "parts").toOption
  return { head, key, object, first, parts }

/-- Where part `i` is in the whole object: its first byte, and how many. -/
def Opened.span (o : Opened) (i : Nat) : Option (Nat × Nat) := do
  let p ← o.parts[i]?
  return (HEAD + o.first + (o.parts.extract 0 i).foldl (fun n p => n + sealedLength p.bytes) 0, sealedLength p.bytes)

def Opened.whole (o : Opened) : Nat := HEAD + o.first + o.parts.foldl (fun n p => n + sealedLength p.bytes) 0

/-- The whole object: one that was cut short or added to does not open. -/
def openObject (r : Ring) (id : String) (object : ByteArray) : Option Opened := do
  let o ← openBeginning r id object
  guard (object.size == o.whole)
  return o

def Opened.part (o : Opened) (i : Nat) : Option ByteArray := do
  let (start, length) ← o.span i
  openPart o.key o.head o.object (i + 1) start length

/-- Part `i` from its own sealed bytes alone, fetched by its span. -/
def Opened.partFrom (o : Opened) (i : Nat) (sealed : ByteArray) : Option ByteArray := do
  let p ← o.parts[i]?
  guard (sealed.size == sealedLength p.bytes)
  openPart o.key o.head sealed (i + 1) 0 sealed.size

/-- An object with these parts, as src/seal/item.ts makes one: what a device stores itself, such as a piece of the search
index, sealed directly from borrowed `ByteSpan`s into one pre-sized `MutByteSlice` buffer. `none`: CryptoKit refused. -/
def sealObject (e : Epoch) (id : String) (parts : List (String × String × ByteArray)) : IO (Option ByteArray) := do
  let table := (Json.mkObj [("parts", Json.arr (parts.map fun (name, type, b) => Json.mkObj [("name", name), ("type", type), ("bytes", b.size)]).toArray)]).compress.toUTF8
  let head := MAGIC ++ be32 e.number ++ be32 (sealedLength table.size)
  let raw ← random 32
  let some key := SymmetricKey.ofBytes? raw | return none
  let some locked ← e.key.publicKey.seal info (boundTo "object" id e.number) raw | return none
  let allParts := (table :: parts.map (·.2.2)).toArray
  let totalLen := head.size + locked.size + allParts.foldl (fun n b => n + sealedLength b.size) 0
  if totalLen ≥ UInt32.size then return none
  let (nBuf, nonce12) ← (CryptoKit.allocMutBuf 12 : BaseIO _)
  let (oBuf, dst) ← (CryptoKit.allocMutBuf totalLen.toUSize : BaseIO _)
  let mut ok ← (CryptoKit.copySpanInto head (ByteSpan.whole head) dst 0 : BaseIO _)
  if ok then
    ok ← (CryptoKit.copySpanInto locked (ByteSpan.whole locked) dst head.usize : BaseIO _)
  let mut dstOff : USize := head.usize + locked.usize
  let pieceSz : USize := PIECE.toUSize
  let mut partIdx : USize := 0
  while partIdx < allParts.usize && ok do
    let b := allParts[partIdx.toNat]!
    let count : USize := (max 1 ((b.size + PIECE - 1) / PIECE)).toUSize
    let part32 := partIdx.toUInt32
    let mut i : USize := 0
    while i < count && ok do
      let span := ByteSpan.ofOffLen b (i * pieceSz) pieceSz
      let last32 : UInt32 := if i + 1 == count then 1 else 0
      ok ← (key.sealPieceInto nonce12 part32 i.toUInt32 last32 head b span dst dstOff : BaseIO _)
      dstOff := dstOff + span.len + 16
      i := i + 1
    partIdx := partIdx + 1
  (CryptoKit.freeMutBuf nBuf : BaseIO _)
  (CryptoKit.finishMutBuf oBuf (ok && dstOff == totalLen.toUSize) : BaseIO _)

end Vault
