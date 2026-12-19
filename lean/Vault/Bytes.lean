/-! Bytes as text. -/

namespace Vault

private def digits : Array Char := "0123456789abcdef".toList.toArray

def hexOf (b : ByteArray) : String :=
  b.foldl (init := "") fun s x => (s.push (digits[(x / 16).toNat]!)).push (digits[(x % 16).toNat]!)

private def b64 : Array Char := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".toList.toArray

def toBase64 (b : ByteArray) : String := Id.run do
  let mut s := ""
  let at' (i : Nat) : Nat := if h : i < b.size then b[i].toNat else 0
  for j in [0:(b.size + 2) / 3] do
    let i := 3 * j
    let n := at' i * 65536 + at' (i + 1) * 256 + at' (i + 2)
    s := (s.push b64[n / 262144]!).push b64[n / 4096 % 64]!
    s := s.push (if i + 1 < b.size then b64[n / 64 % 64]! else '=')
    s := s.push (if i + 2 < b.size then b64[n % 64]! else '=')
  return s

private def sextet (c : UInt8) : Option Nat :=
  let n := c.toNat
  if 65 ≤ n ∧ n ≤ 90 then some (n - 65) else if 97 ≤ n ∧ n ≤ 122 then some (n - 71)
  else if 48 ≤ n ∧ n ≤ 57 then some (n + 4) else if n = 43 then some 62 else if n = 47 then some 63 else none

/-- `none` for anything but base64 with its padding. -/
def ofBase64? (text : String) : Option ByteArray := do
  let t := text.toUTF8
  guard (t.size % 4 == 0)
  let pad := if t.size > 0 && t.get! (t.size - 1) == 61 then (if t.get! (t.size - 2) == 61 then 2 else 1) else 0
  let mut out := ByteArray.emptyWithCapacity (t.size / 4 * 3)
  for j in [0:t.size / 4] do
    let last := 4 * (j + 1) == t.size
    let mut n := 0
    for k in [0:4] do
      let c := t.get! (4 * j + k)
      n := n * 64 + (← if last && k ≥ 4 - pad then (if c == 61 then some 0 else none) else sextet c)
    out := out.push (n / 65536).toUInt8
    if !(last && pad == 2) then out := out.push (n / 256 % 256).toUInt8
    if !(last && pad ≥ 1) then out := out.push (n % 256).toUInt8
  return out

/-- Four bytes, big-endian. -/
def be32 (n : Nat) : ByteArray := ⟨#[(n / 16777216).toUInt8, (n / 65536).toUInt8, (n / 256).toUInt8, n.toUInt8]⟩

def ofBe32 (b : ByteArray) (i : Nat) : Nat :=
  let g (k : Nat) := if h : i + k < b.size then b[i + k].toNat else 0
  g 0 * 16777216 + g 1 * 65536 + g 2 * 256 + g 3

end Vault
