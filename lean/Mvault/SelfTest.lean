import CryptoKitVectors
import Vault
import Mvault.Commands

/-! What can be checked without a vault: the published vectors, and this library's own texts. -/

namespace Mvault
open Vault CryptoKit

/-! ## What a passphrase and a kit are made into

Vectors that must stay as they are: an owner who types the same passphrase, or the same kit, after any change to this code
must get the same key and the same proof, or the vault no longer opens. The same values stand in
`test/fixtures/derivation.json`, where `test/node/derivation.test.ts` works each of them out again with Node's own PBKDF2,
HKDF and P-256, and fails when one of them is not in this file. -/

/-- As typed, the vault's salt, its rounds; which of the eight tries gave the holder's key, its public key, and the
SHA-256 of the proof. No passphrase is known whose first try is no key: one in four thousand million is, and each costs
its rounds to try. `keyFrom` is the same for a passphrase and for a kit, and the third kit below is at its second try. -/
private def fromPassphrases : List (String × String × Nat × Nat × String × String) := [
  ("olive kitten ribbon anchor meadow lantern", "000102030405060708090a0b0c0d0e0f", 600000, 0,
    "04f76d048653c175874a2bf7f991a0aa1901f0c3eff22ca51ceb541ce902d8caaed0721ed46b128a1905300edee230d69ebcc292a8cab01e12006c83fb8d826ec2",
    "4584a9928b91b18c4a84d32f8f793e2b036fb92bc72243821deb948b18172dab"),
  ("  Tr0ub4dor&3 ~ {plain} \"signs\" \\ and  two spaces\t", "a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebf", 1000000, 0,
    "04369ff084dc60db68b28f6fd685fe07c741964c85419a2894af218e632132da15de1e455f79b5a8bb984fc5152d43ce7e0c37108270e4ecf409ecfcad6abe5fff",
    "e55da981aca618c457612529662645e1e4da14fc4dba61658e56704a54ed7f9a")]

/-- The kit's 20 bytes, its text, which of the eight tries gave the holder's key, its public key, and the SHA-256 of the
proof. Last, the tries passed over: the holder's key is the first try that is a P-256 key, and about one first try in
four thousand million is none. -/
private def fromKits : List (String × String × Nat × String × String × List String) := [
  ("000102030405060708090a0b0c0d0e0f10111213", "000G-40R4-0M30-E209-185G-R38E-1W81-24GK-WYQ0", 0,
    "040fff289a36b653e713e25b9c3a18cd4dabfca4c970a840a4d0ce1bc832c899ad1c6a6bea3c6e6ecfb8357b871c6367f0541c108e04d9940320b96f957ca192c0",
    "520671ac3e9796f86efc632bd5f4e6e984d2e834d0473b3838479a9be22c0e6c", []),
  ("ffffffffffffffffffffffffffffffffffffffff", "ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-KA6G", 0,
    "04b883b2509b01773373731872a3712d61bc64164964699c51a1853d4efafc4b14e43ab32f1bc3fb5a6342873e601cd0cef29d523f59f2ec07238c10babf9afebd",
    "ca317c5616e198c8eb864345000bb6b6d1d0e8aec950708a4cb3a7c0babeee4e", []),
  -- found by trying kits, a counter in the last 8 bytes, until the first try of one was no key
  ("00000000000000000000000000000000922c3b02", "0000-0000-0000-0000-0000-0000-0292-RER2-VB50", 1,
    "04094669912614c6981745234f2d5e670cdfb9ac038f1a316a14233bdaa3cfd75b818e107362a3e55fbdb92e4d63999fa4a08ab634615d396160dccc8989c55af8",
    "d6f6840a2fe5c2ebb52060f7d1a7d803cc995b250dfecca9d66eacee34885490", ["ffffffff5574b7677ae49793d5e5c0dd5175cb96de775c60736ee527fe5340ea"])]

/-- A kit as somebody typed it from paper, and the bytes it is read as: `none` when it is refused. -/
private def kitsRead : List (String × Option String) := [
  ("000G-40R4-0M30-E209-185G-R38E-1W81-24GK-WYQ0", some "000102030405060708090a0b0c0d0e0f10111213"),
  ("000g 40r4 0m30 e209 185g r38e 1w81 24gk wyq0", some "000102030405060708090a0b0c0d0e0f10111213"),
  ("OOOG-4OR4-OM3O-E2O9-I85G-R38E-LW8I-24GK-WYQO", some "000102030405060708090a0b0c0d0e0f10111213"),
  ("ooog4or4om3oe2o9l85gr38eiw8l24gkwyqo", some "000102030405060708090a0b0c0d0e0f10111213"),
  ("  000G-40R4-0M30-E209-185G - R38E-1W81-24GK-WYQ0  ", some "000102030405060708090a0b0c0d0e0f10111213"),
  ("000G-40R4-0M30-E209-185G-R38E-1W81-24GK-WYQ0\n", none),
  ("000G\t40R4-0M30-E209-185G-R38E-1W81-24GK-WYQ0", none),
  ("100G-40R4-0M30-E209-185G-R38E-1W81-24GK-WYQ0", none),
  ("000G-40R4-0M30-E209-185G-R38E-1W81-24GK-WYQ1", none),
  ("000G-40R4-0M30-E209-185G-R38E-1W81-24GK-WYQ", none),
  ("000G-40R4-0M30-E209-185G-R38E-1W81-24GK-WYQ0-0", none),
  ("U00G-40R4-0M30-E209-185G-R38E-1W81-24GK-WYQ0", none),
  ("000G-40R4-0M30-E209-\u013185G-R38E-1W81-24GK-WYQ0", none),
  ("0000-0000-0000-0000-0000-0000-0000-0000-KA6G", none),
  ("", none)]

/-- A passphrase as typed, and the one that is used: `none` when it is refused. Space, tab and the two line ends are
taken from around it, and nothing else is; inside it, only the 95 characters from the space to the tilde are taken. -/
private def settlings : List (String × Option String) := [
  ("six words", some "six words"),
  ("  six words  ", some "six words"),
  ("\tsix words\t", some "six words"),
  ("\n six words \r\n", some "six words"),
  ("six  words", some "six  words"),
  (" ~ ! ", some "~ !"),
  ("a", some "a"),
  ("six\twords", none),
  ("six\nwords", none),
  ("caf\u00e9", none),
  ("  caf\u00e9  ", none),
  ("cafe\u0301", none),
  ("\u00a0six words", none),
  ("six words\u00a0", none),
  ("\u000bsix words", none),
  ("six words\u000c", none),
  ("six words\u007f", none),
  ("six\u0000words", none),
  ("\u3000six words", none),
  ("six words\u2028", none),
  ("\uff53\uff49\uff58", none),
  ("", none),
  ("   ", none),
  (" \t\n\r ", none)]

/-- Rounds that do not fit 32 bits. Cut to 32 bits, the first would be no rounds and the second a single one. -/
private def roundsRefused : List Nat := [4294967296, 4294967297]

/-- A vault that answers every request with this recipe. -/
private def vaultAsking (rounds : Nat) : Server :=
  { origin := "https://vault.example.com", access := #[],
    http := fun _ _ _ _ => return (200, s!"\{\"salt\":\"AAECAwQFBgcICQoLDA0ODw==\",\"rounds\":{rounds}}".toUTF8) }

private def made (o : Option Opener) (by' pub proof : String) : Bool :=
  o.any fun o => o.by' == by' && hexOf o.key.publicKey.bytes == pub && hexOf (sha256 o.proof) == proof

/-- The tries at the holder's key, worked out here from the 32 bytes a passphrase or a kit gave, and not by `keyFrom`:
each one before `index` is the one written down as passed over and is no key, and the one at `index` is the key. -/
private def triedTo (master : Option ByteArray) (index : Nat) (pub : String) (passedOver : List String) : Bool :=
  master.any fun master =>
    let tried (i : Nat) := hkdf master .empty s!"MailVault 3 holder {i}".toUTF8 32
    passedOver.length == index
      && ((List.range index).zip passedOver).all (fun (i, d) => (tried i).any fun t => hexOf t == d && (PrivateKey.ofBytes? t).isNone)
      && ((tried index).bind PrivateKey.ofBytes?).any (hexOf ·.publicKey.bytes == pub)

/-- How many of the checks on derivation failed. -/
private def derivation (check : String → Bool → IO Nat) : IO Nat := do
  let mut bad := 0
  bad := bad + (← check "a passphrase, a salt and rounds make the holder's key and the proof they always made"
    (fromPassphrases.all fun (typed, salt, rounds, _, pub, proof) =>
      made ((settle typed).toOption.bind (Opener.ofPassphrase · (Vectors.hex salt) rounds)) "passphrase" pub proof))
  bad := bad + (← check "a passphrase's holder key is the try that is written down"
    (fromPassphrases.all fun (typed, salt, rounds, index, pub, _) =>
      triedTo ((settle typed).toOption.bind fun p => (SymmetricKey.ofPassword? p.toUTF8 (Vectors.hex salt) rounds).map (·.toBytes)) index pub []))
  bad := bad + (← check "a kit's 20 bytes make the text, the holder's key and the proof they always made"
    (fromKits.all fun (kit, text, _, pub, proof, _) =>
      kitText (Vectors.hex kit) == text && kitOf? text == some (Vectors.hex kit) && made (Opener.ofKit (Vectors.hex kit)) "kit" pub proof))
  bad := bad + (← check "a kit whose first 32 bytes are no P-256 key has the next that are one, and those passed over are the ones written down"
    (fromKits.any (·.2.2.1 > 0) && fromKits.all fun (kit, _, index, pub, _, passedOver) =>
      triedTo (hkdf (Vectors.hex kit) .empty "MailVault 3 kit".toUTF8 32) index pub passedOver))
  bad := bad + (← check "a kit is read with O, I and L for the digits they were, and anything else that is not it is refused"
    (kitsRead.all fun (typed, kit) => kitOf? typed == kit.map Vectors.hex))
  bad := bad + (← check "a passphrase is settled as it always was: what is taken from around it, and what is refused"
    (settlings.all fun (typed, settled) => (settle typed).toOption == settled))
  bad := bad + (← check "rounds that do not fit 32 bits make no key, and are not taken for fewer"
    (roundsRefused.all fun rounds => (Opener.ofPassphrase "six words" (Vectors.hex "000102030405060708090a0b0c0d0e0f") rounds).isNone))
  let asked (rounds : Nat) : IO (Option Nat) := return ((← (recipe (vaultAsking rounds)).run).toOption.map (·.2))
  bad := bad + (← check "a vault's recipe of fewer than 600,000 rounds is not believed, and one of 600,000 is"
    ((← asked 599999).isNone && (← asked 1).isNone && (← asked 600000) == some 600000))
  -- How such rounds are refused may change: today `recipe` gives them on and `Opener.ofPassphrase`, above, makes no key
  -- of them. So this holds whether `recipe` refuses them or not: what it must never do is give on a smaller number.
  let kept ← roundsRefused.allM fun rounds => return (← asked rounds).all (· == rounds)
  bad := bad + (← check "rounds too large for 32 bits are never read from a recipe as fewer" kept)
  return bad

def selftest : IO UInt32 := do
  let mut bad ← CryptoKit.Vectors.run
  let check (what : String) (ok : Bool) : IO Nat := do
    IO.println s!"{if ok then "ok  " else "FAIL"} {what}"
    return if ok then 0 else 1
  bad := bad + (← check "the word list is BIP-39's" (hexOf (sha256 ("\n".intercalate words.toList ++ "\n").toUTF8) == "2f5eed53a4727b4bf8880d8f3f199efc90e58503646d9ff8eff3a2ed3b24dbda"))
  let mut texts := true
  let mut kits := true
  let mut slips := 0
  for n in [0:200] do
    let b ← random n
    texts := texts && ofBase64? (toBase64 b) == some b
    let k ← random 20
    let t := kitText k
    kits := kits && kitOf? t == some k && kitOf? (t.toLower.replace "-" " ") == some k && kitOf? (t.replace "0" "O" |>.replace "1" "l") == some k
    let i ← below 20
    let c := t.toList.toArray
    if c[i]! != '-' then
      let other := if c[i]! == '7' then '8' else '7'
      if (kitOf? (String.ofList (c.set! i other).toList)).isSome then slips := slips + 1
  bad := bad + (← check "bytes as base64 and back" texts)
  bad := bad + (← check "base64 of RFC 4648" (["", "Zg==", "Zm8=", "Zm9v", "Zm9vYg==", "Zm9vYmE=", "Zm9vYmFy"] == (List.range 7).map fun n => toBase64 ("foobar".toUTF8.extract 0 n)))
  bad := bad + (← check "and nothing else is taken for it" (["Zg=", "Zg", "Z===", "Zm9v\n", "Zm=v", "Z g="].all fun s => (ofBase64? s).isNone))
  bad := bad + (← check "a recovery kit is read back, in small letters, with spaces, with O for 0" kits)
  bad := bad + (← check "one wrong letter in it is noticed" (slips == 0))
  let strong ← (List.range 50).mapM fun _ => generated
  bad := bad + (← check "every passphrase made here is strong enough for the rule" (strong.all fun p => worth p ≥ 55))
  bad := bad + (← check "weak ones are not" (["password", "correct horse battery staple", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "abcdefghijklmnopqrstuvwxyz0123456789",
    "abandon abandon abandon abandon abandon abandon", "Tr0ub4dor&3"].all fun p => worth p < LEAST_WORTH))
  bad := bad + (← check "spaces around a passphrase do not matter, and an accent is refused"
    ((settle "  six words  ").toOption == some "six words" && (settle "café").toOption.isNone && (settle "   ").toOption.isNone))
  bad := bad + (← check "a sign-in whose mail would come to the vault is known by its MX records"
    (routedHere "10 route1.mx.cloudflare.net.\n20 route2.mx.cloudflare.net.\n" && !routedHere "1 smtp.google.com.\n" && !routedHere "0 .\n" && !routedHere ""
      && !routedHere "10 mx.cloudflare.net.example.com.\n"))
  bad := bad + (← derivation check)
  IO.println (if bad == 0 then "selftest: all hold" else s!"selftest: {bad} FAILED")
  return if bad == 0 then 0 else 1

end Mvault
