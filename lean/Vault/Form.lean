import Vault.Bytes

/-! # Addresses and forms of a sign-in, written and read (RFC 3986, and the form encoding of OAuth) -/

namespace Vault.Form

def url64 (b : ByteArray) : String := (((toBase64 b).replace "+" "-").replace "/" "_").replace "=" ""

private def safe (c : Char) : Bool := c.isAlphanum || c == '-' || c == '.' || c == '_' || c == '~'
def encode (s : String) : String :=
  s.toUTF8.foldl (init := "") fun acc b =>
    let c := Char.ofNat b.toNat
    if b < 128 && safe c then acc.push c else acc ++ "%" ++ (hexOf ⟨#[b]⟩).toUpper

def form (fields : List (String × String)) : String := "&".intercalate (fields.map fun (k, v) => s!"{encode k}={encode v}")

private def hexValue (c : Char) : Option Nat :=
  if c.isDigit then some (c.toNat - 48) else if 'a' ≤ c ∧ c ≤ 'f' then some (c.toNat - 87) else if 'A' ≤ c ∧ c ≤ 'F' then some (c.toNat - 55) else none

def decode (s : String) : String :=
  let rec go : List Char → List UInt8 → List UInt8
    | [], out => out.reverse
    | '%' :: a :: b :: cs, out => match hexValue a, hexValue b with
      | some x, some y => go cs ((x * 16 + y).toUInt8 :: out)
      | _, _ => go cs ((b.toString.toUTF8.toList ++ a.toString.toUTF8.toList ++ [37]) ++ out)
    | '+' :: cs, out => go cs (32 :: out)
    | c :: cs, out => go cs (c.toString.toUTF8.toList.reverse ++ out)
  (String.fromUTF8? ⟨(go s.toList []).toArray⟩).getD ""

def query (url : String) : List (String × String) :=
  (((url.splitOn "?").getD 1 "").splitOn "#").headD "" |>.splitOn "&" |>.filterMap fun p => match p.splitOn "=" with
    | k :: v => some (decode k, decode ("=".intercalate v))
    | _ => none

end Vault.Form
