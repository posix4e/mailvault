import Init.Data.ByteSpan

/-! Bytes as text. -/

namespace Vault

private def digits : Array Char := "0123456789abcdef".toList.toArray

def hexOf (b : ByteArray) : String :=
  b.foldl (init := "") fun s x => (s.push (digits[(x / 16).toNat]!)).push (digits[(x % 16).toNat]!)

private def b64 : Array Char := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".toList.toArray

@[inline] private def byteAt0 (b : @& ByteArray) (i : USize) : UInt8 :=
  if h : i < b.usize then
    b.uget i (Nat.lt_of_lt_of_le (USize.lt_iff_toNat_lt.mp h) (ByteSpan.usize_toNat_le_size b))
  else 0

def toBase64 (b : ByteArray) : String := Id.run do
  let sz := b.usize
  let groups := (sz + 2) / 3
  let mut s := ""
  let mut j : USize := 0
  while j < groups do
    let i := 3 * j
    let b0 := (byteAt0 b i).toUInt32
    let b1 := (byteAt0 b (i + 1)).toUInt32
    let b2 := (byteAt0 b (i + 2)).toUInt32
    let n := (b0 <<< 16) ||| (b1 <<< 8) ||| b2
    s := (s.push b64[(n >>> 18).toNat]!).push b64[((n >>> 12) &&& 63).toNat]!
    s := s.push (if i + 1 < sz then b64[((n >>> 6) &&& 63).toNat]! else '=')
    s := s.push (if i + 2 < sz then b64[(n &&& 63).toNat]! else '=')
    j := j + 1
  return s

/-- Unboxed `Option UInt32` (`_lean_ur_u8_u32`, 0 heap allocations under `compiler.unboxScalars`). -/
private def sextet (c : UInt8) : Option UInt32 :=
  if 65 ≤ c && c ≤ 90 then some (c - 65).toUInt32
  else if 97 ≤ c && c ≤ 122 then some (c - 71).toUInt32
  else if 48 ≤ c && c ≤ 57 then some (c + 4).toUInt32
  else if c == 43 then some 62
  else if c == 47 then some 63
  else none

/-- `none` for anything but base64 with its padding. -/
def ofBase64? (text : String) : Option ByteArray := Id.run do
  let t := text.toUTF8
  let sz := t.usize
  if sz % 4 != 0 then return none
  let pad : USize :=
    if sz > 0 && byteAt0 t (sz - 1) == 61 then
      if byteAt0 t (sz - 2) == 61 then 2 else 1
    else 0
  let groups := sz / 4
  let mut out := ByteArray.emptyWithCapacity ((groups * 3) - pad).toNat
  let mut j : USize := 0
  while j < groups do
    let last := j + 1 == groups
    let mut n : UInt32 := 0
    let mut k : USize := 0
    while k < 4 do
      let c := byteAt0 t (4 * j + k)
      let some v := (if last && k ≥ 4 - pad then (if c == 61 then some (0 : UInt32) else none) else sextet c)
        | return none
      n := (n <<< 6) ||| v
      k := k + 1
    out := out.push (n >>> 16).toUInt8
    if !(last && pad == 2) then out := out.push (n >>> 8).toUInt8
    if !(last && pad ≥ 1) then out := out.push n.toUInt8
    j := j + 1
  return some out

/-- Four bytes, big-endian. -/
def be32 (n : Nat) : ByteArray := ⟨#[(n / 16777216).toUInt8, (n / 65536).toUInt8, (n / 256).toUInt8, n.toUInt8]⟩

def ofBe32 (b : @& ByteArray) (i : Nat) : Nat :=
  ((ByteSpan.whole b).getU32BE b i.toUSize).toNat

end Vault
