import CryptoKit

/-! Published vectors for every function, and what must not open. A module of its own, so that an app can run them on the
device it is on (`probe/`). -/

namespace CryptoKit.Vectors
open CryptoKit

def digit? (c : Char) : Option UInt8 :=
  if '0' ≤ c ∧ c ≤ '9' then some (c.toNat - 48).toUInt8 else if 'a' ≤ c ∧ c ≤ 'f' then some (c.toNat - 87).toUInt8 else none

/-- Hex, with spaces and line ends left out. -/
def hex (s : String) : ByteArray := go (s.toList.filterMap digit?) .empty
where
  go : List UInt8 → ByteArray → ByteArray
    | a :: b :: rest, out => go rest (out.push (a * 16 + b))
    | _, out => out

def shown (b : ByteArray) : String :=
  let d (n : UInt8) : Char := "0123456789abcdef".toList.getD n.toNat '?'
  b.toList.foldl (fun s x => (s.push (d (x / 16))).push (d (x % 16))) ""

/-- Where the results go: each line, and how many failed. -/
structure Report where
  say : String → IO Unit := (IO.println ·)
  failed : IO.Ref Nat

def check (what : String) (ok : Bool) : ReaderT Report IO Unit := do
  (← read).say s!"{if ok then "ok  " else "FAIL"} {what}"
  unless ok do (← read).failed.modify (· + 1)

def same (what : String) (got : Option ByteArray) (want : String) : ReaderT Report IO Unit := do
  let ok := got == some (hex want)
  check what ok
  unless ok do (← read).say s!"     got  {(got.map shown).getD "nothing"}\n     want {shown (hex want)}"

def changed (b : ByteArray) (i : Nat) : ByteArray := b.set! i (b.get! i ^^^ 1)

-- RFC 9180, appendix A.3.1: DHKEM(P-256, HKDF-SHA256), HKDF-SHA256, AES-128-GCM, base mode
def skRm := hex "f3ce7fdae57e1a310d87f1ebbde6f328be0a99cdbcadf4d6589cf29de4b8ffd2"
def pkRm := "04fe8c19ce0905191ebc298a9245792531f26f0cece2460639e8bc39cb7f706a826a779b4cf969b8a0e539c7f62fb3d30ad6aa8f80e30f1d128aafd68a2ce72ea0"
def enc := hex "04a92719c6195d5085104f469a8b9814d5838ff72b60501e2c4466e5e67b325ac98536d7b61a1af4b78e5b7f951c0900be863c403ce65c9bfcb9382657222d18c4"
def info := hex "4f6465206f6e2061204772656369616e2055726e"
def aad0 := hex "436f756e742d30"
def ct0 := hex "5ad590bb8baa577f8619db35a36311226a896e7342a6d836d8b7bcd2f20b6c7f9076ac232e3ab2523f39513434"
/-- The same message sealed by MailVault's Worker on WebCrypto in the vault's suite, AES-256-GCM, for which the RFC has no
vector with this curve (`test/fixtures/hpke-worker.json`). -/
def sealedOnWebCrypto := hex "04a92719c6195d5085104f469a8b9814d5838ff72b60501e2c4466e5e67b325ac98536d7b61a1af4b78e5b7f951c0900be863c403ce65c9bfcb9382657222d18c4518c46e6810fbc55362f7d5995b0f54339d93664ca44e5c74d0f289c4f7983b4781b193de04ad3319f177244de"
def pt := "4265617574792069732074727574682c20747275746820626561757479"

def all : ReaderT Report IO Unit := do
  same "SHA-256 of abc (FIPS 180-4)" (some (sha256 "abc".toUTF8)) "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  same "SHA-256 of nothing" (some (sha256 .empty)) "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
  same "HKDF-SHA256 (RFC 5869, case 1)"
    (hkdf (hex (String.join (List.replicate 22 "0b"))) (hex "000102030405060708090a0b0c") (hex "f0f1f2f3f4f5f6f7f8f9") 42)
    "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"
  let words (p salt : String) (n : Nat) := (SymmetricKey.ofPassword? p.toUTF8 salt.toUTF8 n).map (·.toBytes)
  same "PBKDF2-HMAC-SHA256 (RFC 7914, section 11, 1 round)" (words "passwd" "salt" 1) "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc"
  same "PBKDF2-HMAC-SHA256 (RFC 7914, section 11, 80,000 rounds)" (words "Password" "NaCl" 80000) "4ddcd8f60b98be21830cee5ef22701f9641a4418d04c0414aeff08876b34ab56"
  check "PBKDF2 refuses no password, no salt and no rounds"
    ((words "" "salt" 1).isNone && (words "p" "" 1).isNone && (words "p" "salt" 0).isNone && (words "p" "salt" (2 ^ 32)).isNone)
  -- cut to 32 bits, 2^32 + 1 would be the single round of the vector above
  check "PBKDF2 refuses rounds that do not fit 32 bits, and takes them for no smaller number"
    ((words "passwd" "salt" (2 ^ 32)).isNone && (words "passwd" "salt" (2 ^ 32 + 1)).isNone && (words "passwd" "salt" (2 ^ 64 + 1)).isNone)
  check "HKDF refuses no length, and more than 255 blocks" ((hkdf pkRm.toUTF8 .empty .empty 0).isNone && (hkdf pkRm.toUTF8 .empty .empty 8161).isNone)

  let some k := SymmetricKey.ofBytes? (hex "feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308") | throw (IO.userError "key")
  let iv := hex "cafebabefacedbaddecaf888"
  let a := hex "feedfacedeadbeeffeedfacedeadbeefabaddad2"
  let p := hex "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39"
  let c := "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662 76fc6ece0f4e1768cddf8853bb2d551b"
  same "AES-256-GCM seals (McGrew and Viega, test case 16)" (k.seal iv a p) c
  check "and opens" (k.open iv a (hex c) == some p)
  check "not with other data beside it, another nonce, or a nonce of another length"
    ((k.open iv .empty (hex c)).isNone && (k.open (changed iv 0) a (hex c)).isNone && (k.open (iv.push 0) a (hex c)).isNone && (k.seal (iv.push 0) a p).isNone)
  check "nor with any one byte changed" ((List.range (hex c).size).all fun i => (k.open iv a (changed (hex c) i)).isNone)
  check "nor cut short" ((List.range (hex c).size).all fun n => (k.open iv a ((hex c).extract 0 n)).isNone)

  let some r := PrivateKey.ofBytes? skRm | throw (IO.userError "skRm")
  same "P-256: the public key of RFC 9180 A.3.1's recipient" (some r.publicKey.bytes) pkRm
  same "HPKE opens RFC 9180 A.3.1.1, sequence 0" (r.openWithSuiteOfRFC9180A3 info aad0 (enc ++ ct0)) pt
  same "HPKE, the vault's suite, opens what the Worker sealed on WebCrypto" (r.open info aad0 sealedOnWebCrypto) pt
  check "not with another info, another record beside it, or the other suite"
    ((r.openWithSuiteOfRFC9180A3 .empty aad0 (enc ++ ct0)).isNone && (r.openWithSuiteOfRFC9180A3 info .empty (enc ++ ct0)).isNone &&
     (r.open info aad0 (enc ++ ct0)).isNone)

  let me ← PrivateKey.generate
  let other ← PrivateKey.generate
  let words := "Proof pages for the autumn catalogue".toUTF8
  for (what, m) in [("a message", words), ("an empty one", .empty), ("a megabyte", ByteArray.mk (Array.replicate 1048576 7))] do
    let some s ← me.publicKey.seal info aad0 m | check s!"HPKE seals {what}" false
    check s!"HPKE, the vault's suite: {what} sealed opens again, and weighs 81 bytes more" (me.open info aad0 s == some m && s.size == m.size + 81)
  let some s ← me.publicKey.seal info aad0 words | throw (IO.userError "seal")
  let some s' ← me.publicKey.seal info aad0 words | throw (IO.userError "seal")
  check "the same message sealed twice is not the same bytes" (s != s')
  check "another key does not open it, nor this one as another record"
    ((other.open info aad0 s).isNone && (me.open info .empty s).isNone && (me.open .empty aad0 s).isNone)
  check "nor with any one byte changed, or cut short"
    ((List.range s.size).all fun i => (me.open info aad0 (changed s i)).isNone && (me.open info aad0 (s.extract 0 i)).isNone)
  check "nothing is sealed to what is no point of the curve"
    ((← (PublicKey.mk (changed me.publicKey.bytes 40)).seal info aad0 words).isNone && (← (PublicKey.mk .empty).seal info aad0 words).isNone)
  check "32 zero bytes, or 31, are no private key" ((PrivateKey.ofBytes? (ByteArray.mk (Array.replicate 32 0))).isNone && (PrivateKey.ofBytes? (skRm.extract 0 31)).isNone)
  -- the order of P-256 (FIPS 186-4, D.1.2.3): a private key is a number below it
  let below := "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc6325"
  check "the order of P-256, and what is above it, are no private key"
    ([below ++ "51", below ++ "52", String.join (List.replicate 32 "ff")].all fun x => (PrivateKey.ofBytes? (hex x)).isNone)
  same "P-256: one below the order is a key, and its public key is the base point's, mirrored"
    ((PrivateKey.ofBytes? (hex (below ++ "50"))).map (·.publicKey.bytes))
    "046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296b01cbd1c01e58065711814b583f061e9d431cca994cea1313449bf97c840ae0a"
  check "a key goes to the Keychain and back" ((PrivateKey.ofBytes? me.toBytes).any fun k => k.open info aad0 s == some words)
  let n1 ← SymmetricKey.random
  check "keys derived for two purposes differ, and one for the same purpose does not"
    ((n1.derive "a".toUTF8).toBytes != (n1.derive "b".toUTF8).toBytes && (n1.derive "a".toUTF8).toBytes == (n1.derive "a".toUTF8).toBytes &&
     (n1.derive "a".toUTF8).toBytes != n1.toBytes)
  check "HMAC is the key's" (n1.hmac words == n1.hmac words && n1.hmac words != (n1.derive "a".toUTF8).hmac words && (n1.hmac words).size == 32)
  check "random bytes are as many as asked, and not the same twice" ((← random 16).size == 16 && (← random 16) != (← random 16) && (← random 0).size == 0)

  -- zero-copy ByteSpan & pre-sized MutByteSlice chunking
  let pad := "prefix!".toUTF8
  let tail := "!suffix".toUTF8
  let framedIv := pad ++ iv ++ tail
  let framedPt := pad ++ p ++ tail
  let ivSpan := ByteSpan.ofOffLen framedIv pad.usize 12
  let ptSpan := ByteSpan.ofOffLen framedPt pad.usize p.usize
  same "AES-256-GCM sealSpan from borrowed sub-spans" (k.sealSpan framedIv ivSpan a framedPt ptSpan) c
  let ctBytes := hex c
  let framedCt := pad ++ ctBytes ++ tail
  let ctSpan := ByteSpan.ofOffLen framedCt pad.usize ctBytes.usize
  check "AES-256-GCM openSpan from borrowed sub-spans" (k.openSpan framedIv ivSpan a framedCt ctSpan == some p)
  check "AES-256-GCM openSpan refuses wrong nonce span length"
    ((k.openSpan framedIv (ByteSpan.ofOffLen framedIv pad.usize 11) a framedCt ctSpan).isNone)
  let framedHpke := pad ++ s ++ tail
  check "HPKE openSpan from borrowed sub-span"
    (me.openSpan info aad0 framedHpke (ByteSpan.ofOffLen framedHpke pad.usize s.usize) == some words)
  let chunkSz : USize := 1024
  for total in [0, 1, 1023, 1024, 1025, 2048, 2500] do
    let sample ← random total
    let count := max 1 ((total + 1023) / 1024)
    let mut combined := pad
    let mut okAll := true
    for idx in [0:count] do
      let sp := ByteSpan.ofOffLen sample (idx * 1024).toUSize chunkSz
      match n1.sealPiece 7 idx.toUInt32 (idx + 1 == count) a sample sp with
      | some piece => combined := combined ++ piece
      | none => okAll := false
    let sealedLen := combined.size - pad.size
    combined := combined ++ tail
    let spAll := ByteSpan.ofOffLen combined pad.usize sealedLen.toUSize
    let opened := n1.openPieces a combined spAll 7 chunkSz
    let badPart := n1.openPieces a combined spAll 8 chunkSz
    let tampered := changed combined (pad.size + sealedLen - 1)
    let badTag := n1.openPieces a tampered spAll 7 chunkSz
    check s!"MutByteSlice openPieces round-trips {total} bytes and rejects wrong part or tag"
      (okAll && opened == some sample && badPart.isNone && badTag.isNone)
  let rep := (String.join (List.replicate 64 "MailVault deflate round-trip. ")).toUTF8
  check "raw deflate packs and unpacks (and refuses above `most`)"
    ((packed rep).bind (unpacked ·) == some rep && ((packed rep).bind (unpacked · 16)).isNone)

  -- what a device does all day: a list's envelopes
  let env := ByteArray.mk (Array.replicate 2500 65)
  let some one ← me.publicKey.seal info aad0 env | throw (IO.userError "seal")
  let t0 ← IO.monoNanosNow
  let mut good := 0
  for _ in [0:2000] do if (me.open info aad0 one).isSome then good := good + 1
  let t1 ← IO.monoNanosNow
  (← read).say s!"     2,000 envelopes of 2.5 KB opened in {(t1 - t0) / 1000000} ms"
  check "all of them" (good == 2000)

/-- Runs them all; how many failed. -/
def run (say : String → IO Unit := (IO.println ·)) : IO Nat := do
  let failed ← IO.mkRef 0
  all.run { say, failed }
  failed.get

end CryptoKit.Vectors
