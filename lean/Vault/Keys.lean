import CryptoKit
import Vault.Bytes
import Vault.Words

/-! # Keys: what a person knows, and what is made of it

docs/VAULT.md, "Keys". Everything here happens on the device. The vault is given public halves, locked halves, and a
proof that checks the passphrase and opens nothing. -/

namespace Vault
open CryptoKit

/-! ## The passphrase -/

def ROUNDS : Nat := 600000
/-- Fewer, said by a vault, would be a vault that wants the passphrase guessed. -/
def FEWEST_ROUNDS : Nat := 600000

/-- The passphrase as it is used: without the spaces around it, and only of characters that every keyboard and every
system writes as the same bytes (KEY-05). -/
def settle (typed : String) : Except String String :=
  let p := typed.trimAscii.toString
  if p.isEmpty then .error "There is no passphrase."
  else if p.toList.all fun c => 32 ≤ c.toNat ∧ c.toNat ≤ 126 then .ok p
  else .error "Use only plain letters, digits, spaces and signs: an accented letter can be typed as different bytes on another device."

private def run? (a b : Char) : Bool := a == b || a.toNat + 1 == b.toNat || b.toNat + 1 == a.toNat

/-- A low guess at how many bits a passphrase of the owner's own is worth. A word of the list is worth its choice, 11
bits, once however often it comes. Other letters are taken for a word of a language: 2 bits each. Digits and signs, 3
each. A letter that repeats the one before it, or is next to it in the alphabet, nothing. -/
def worth (p : String) : Nat := Id.run do
  let known := words
  let mut seen : List String := []
  let mut bits := 0
  for w in (p.toLower.splitOn " ").filter (!·.isEmpty) do
    if seen.contains w then continue
    seen := w :: seen
    if known.contains w then bits := bits + 11
    else
      let mut before : Option Char := none
      for c in w.toList do
        unless before.any (run? · c) do bits := bits + (if c.isAlpha then 2 else 3)
        before := some c
  return bits

def LEAST_WORTH : Nat := 60

/-- A whole number below `n`, each as likely: what would favour some is thrown away. -/
partial def below (n : Nat) : IO Nat := do
  let x := ofBe32 (← random 4) 0
  let most := 4294967296 / n * n
  if x < most then return x % n else below n

/-- Six words at random: 66 bits. -/
def generated : IO String := do
  let mut w := #[]
  for _ in [0:6] do w := w.push words[← below words.size]!
  return " ".intercalate w.toList

/-! ## The recovery kit -/

/-- No I, L, O or U, which are read as something else on paper. -/
private def kitLetters : Array Char := "0123456789ABCDEFGHJKMNPQRSTVWXYZ".toList.toArray

private def groups (n : Nat) (s : List Char) : List String :=
  if n = 0 ∨ s.isEmpty then [] else String.ofList (s.take 4) :: groups (n - 1) (s.drop 4)

/-- 160 bits in eight groups of four letters, and one group to catch a slip in copying. -/
def kitText (k : ByteArray) : String := Id.run do
  let mut n := 0
  for b in (k ++ (sha256 k).extract 0 3).toList.take 22 do n := n * 256 + b.toNat
  -- 176 bits, of which the last 16 check: 180 in 36 letters
  let mut s : List Char := []
  let mut m := n * 16
  for _ in [0:36] do
    s := kitLetters[m % 32]! :: s
    m := m / 32
  return "-".intercalate (groups 9 s)

/-- The kit from paper: in capitals or not, with or without its lines, and O, I and L read as the digits they were. -/
def kitOf? (typed : String) : Option ByteArray := do
  let letters := typed.toUpper.toList.filter fun c => c != '-' && c != ' '
  guard (letters.length == 36)
  let mut n := 0
  for c in letters do
    let c := if c == 'O' then '0' else if c == 'I' || c == 'L' then '1' else c
    n := n * 32 + (← kitLetters.idxOf? c)
  guard (n % 16 == 0)
  n := n / 16
  let mut out : List UInt8 := []
  for _ in [0:22] do
    out := (n % 256).toUInt8 :: out
    n := n / 256
  let all := ByteArray.mk out.toArray
  let k := all.extract 0 20
  guard (all.extract 20 22 == (sha256 k).extract 0 2)
  return k

/-! ## What is made of them -/

/-- What opens the vault for a person: the key that the vault's keys are locked to, and the proof. -/
structure Opener where
  /-- "passphrase" or "kit" -/
  by' : String
  key : PrivateKey
  proof : ByteArray

/-- Nearly every 32 bytes are a P-256 key. For the few that are not, the next. -/
private def keyFrom (master : SymmetricKey) (tries : Nat := 8) : Option PrivateKey :=
  (List.range tries).findSome? fun i => PrivateKey.ofBytes? (master.derive s!"MailVault 3 holder {i}".toUTF8).toBytes

private def opener (by' : String) (master : SymmetricKey) : Option Opener := do
  return { by', key := ← keyFrom master, proof := (master.derive "MailVault 3 proof".toUTF8).toBytes }

def Opener.ofPassphrase (settled : String) (salt : ByteArray) (rounds : Nat) : Option Opener := do
  opener "passphrase" (← SymmetricKey.ofPassword? settled.toUTF8 salt rounds)

def Opener.ofKit (k : ByteArray) : Option Opener := do
  opener "kit" (← SymmetricKey.ofBytes? (← hkdf k .empty "MailVault 3 kit".toUTF8 32))

/-! ## Epochs: the keys mail is sealed to -/

structure Epoch where
  number : Nat
  key : PrivateKey

private def lockInfo : ByteArray := "MailVault 3 key".toUTF8
private def lockedTo (epoch : Nat) (holder : String) : ByteArray := s!"{epoch}\n{holder}".toUTF8

/-- An epoch's private half, locked to one holder: only that holder opens it, and only as that epoch's. -/
def Epoch.lock (e : Epoch) (holder : String) (to : PublicKey) : IO (Option ByteArray) :=
  to.seal lockInfo (lockedTo e.number holder) e.key.toBytes

/-- `none` too when the key is not the private half of the public one it came with. Who locked it cannot be told: a
dishonest vault could offer a key it made, and would learn only the mail that arrives, which it sees anyway. -/
def Epoch.unlock (number : Nat) (pub : PublicKey) (holder : String) (by' : PrivateKey) (locked : ByteArray) : Option Epoch := do
  let key ← PrivateKey.ofBytes? (← by'.open lockInfo (lockedTo number holder) locked)
  guard (key.publicKey == pub)
  return { number, key }

end Vault
