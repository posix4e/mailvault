/-! # Apple's CryptoKit for Lean

Typed functions over one Swift file (`native/CryptoKitBridge.swift`) and a thin C layer (`native/cryptokit_lean.c`).
Apple platforms only. No cipher is written here. Nothing in this package knows what it is used for. -/

namespace CryptoKit

private opaque KeyPointed : NonemptyType
/-- Thirty-two secret bytes. They are outside Lean's heap: a key cannot be printed, compared or turned into text, and
its memory is overwritten when the last reference to it goes. -/
private def Secret : Type := KeyPointed.type
private instance : Nonempty Secret := KeyPointed.property

/-- A key for AES-256-GCM, HMAC-SHA256 and HKDF. -/
structure SymmetricKey where private mk ::
  private secret : Secret
/-- A P-256 key that opens what was sealed to its public key. -/
structure PrivateKey where private mk ::
  private secret : Secret
/-- A P-256 public key: 65 bytes, uncompressed (X9.63). -/
structure PublicKey where
  bytes : ByteArray
  deriving BEq

instance : Nonempty SymmetricKey := ⟨⟨Classical.choice inferInstance⟩⟩
instance : Nonempty PrivateKey := ⟨⟨Classical.choice inferInstance⟩⟩

@[extern "cryptokit_random"] private opaque randomRaw (n : USize) : IO ByteArray
@[extern "cryptokit_key_random"] private opaque keyRandomRaw : IO Secret
@[extern "cryptokit_p256_generate"] private opaque p256GenerateRaw : IO Secret
@[extern "cryptokit_sha256"] private opaque sha256Raw (x : @& ByteArray) : ByteArray
@[extern "cryptokit_hmac"] private opaque hmacRaw (k : @& Secret) (x : @& ByteArray) : ByteArray
@[extern "cryptokit_hkdf_key"] private opaque hkdfKeyRaw (k : @& Secret) (salt info : @& ByteArray) : Secret
@[extern "cryptokit_hkdf"] private opaque hkdfRaw (ikm salt info : @& ByteArray) (n : USize) : Option ByteArray
@[extern "cryptokit_pbkdf2"] private opaque pbkdf2Raw (password salt : @& ByteArray) (rounds : UInt32) : Option Secret
@[extern "cryptokit_key_import"] private opaque importRaw (x : @& ByteArray) : Option Secret
@[extern "cryptokit_key_export"] private opaque exportRaw (k : @& Secret) : ByteArray
@[extern "cryptokit_p256_public"] private opaque publicRaw (k : @& Secret) : Option ByteArray
@[extern "cryptokit_hpke_seal"] private opaque hpkeSealRaw (pub info aad pt : @& ByteArray) : IO (Option ByteArray)
@[extern "cryptokit_hpke_open"] private opaque hpkeOpenRaw (k : @& Secret) (info aad sealed : @& ByteArray) : Option ByteArray
@[extern "cryptokit_test_hpke_open_128"] private opaque hpkeOpen128Raw (k : @& Secret) (info aad sealed : @& ByteArray) : Option ByteArray
@[extern "cryptokit_aes_seal"] private opaque aesSealRaw (k : @& Secret) (nonce aad pt : @& ByteArray) : Option ByteArray
@[extern "cryptokit_aes_open"] private opaque aesOpenRaw (k : @& Secret) (nonce aad ct : @& ByteArray) : Option ByteArray

@[extern "cryptokit_deflate"] private opaque deflateRaw (pack : Bool) (x : @& ByteArray) (most : USize) : Option ByteArray

/-- Raw deflate (RFC 1951). `most`: the largest answer that is taken, so that a small thing cannot fill the memory. -/
def packed (x : ByteArray) : Option ByteArray := deflateRaw true x (x.size + x.size / 8 + 64).toUSize
def unpacked (x : ByteArray) (most : Nat := 256 * 1024 * 1024) : Option ByteArray := deflateRaw false x most.toUSize

/-- `n` bytes from the system's secure source. -/
def random (n : Nat) : IO ByteArray := randomRaw n.toUSize

def sha256 (x : ByteArray) : ByteArray := sha256Raw x

/-- HKDF-SHA256 over bytes that are no key yet (a passphrase's). `none` for a length of 0, or over 8,160. -/
def hkdf (ikm salt info : ByteArray) (length : Nat) : Option ByteArray :=
  if length = 0 ∨ length > 8160 then none else hkdfRaw ikm salt info length.toUSize

namespace SymmetricKey
def random : IO SymmetricKey := return ⟨← keyRandomRaw⟩
/-- `none` when they are not 32 bytes. -/
def ofBytes? (x : ByteArray) : Option SymmetricKey := (importRaw x).map (⟨·⟩)
/-- PBKDF2-HMAC-SHA256: a key out of words a person knows. Slow on purpose, by `rounds`. `none` for no password, no salt,
or a number of rounds that is 0 or does not fit 32 bits. -/
def ofPassword? (password salt : ByteArray) (rounds : Nat) : Option SymmetricKey :=
  if rounds < UInt32.size then (pbkdf2Raw password salt rounds.toUInt32).map (⟨·⟩) else none
/-- The key itself, for the Keychain and for sealing it to another key. Nowhere else. -/
def toBytes (k : SymmetricKey) : ByteArray := exportRaw k.secret
/-- A key of its own for one purpose, named by `info`. -/
def derive (k : SymmetricKey) (info : ByteArray) (salt : ByteArray := .empty) : SymmetricKey := ⟨hkdfKeyRaw k.secret salt info⟩
def hmac (k : SymmetricKey) (x : ByteArray) : ByteArray := hmacRaw k.secret x
/-- AES-256-GCM: the ciphertext, then its tag of 16 bytes. The caller answers for a nonce of 12 bytes that this key
never sees twice; `none` for a nonce of another length. -/
def «seal» (k : SymmetricKey) (nonce aad plain : ByteArray) : Option ByteArray := aesSealRaw k.secret nonce aad plain
/-- `none` when it was sealed under another key, nonce or `aad`, or was changed. -/
def «open» (k : SymmetricKey) (nonce aad sealed : ByteArray) : Option ByteArray := aesOpenRaw k.secret nonce aad sealed
end SymmetricKey

namespace PrivateKey
def generate : IO PrivateKey := return ⟨← p256GenerateRaw⟩
/-- `none` when they are not a P-256 key's 32 bytes. -/
def ofBytes? (x : ByteArray) : Option PrivateKey := do
  let s ← importRaw x
  discard <| publicRaw s
  return ⟨s⟩
/-- The key itself, for the Keychain and for sealing it to another key. Nowhere else. -/
def toBytes (k : PrivateKey) : ByteArray := exportRaw k.secret
def publicKey (k : PrivateKey) : PublicKey := ⟨(publicRaw k.secret).getD .empty⟩
/-- Opens what `PublicKey.seal` made with the same `info` and `aad`; `none` for anything else. -/
def «open» (k : PrivateKey) (info aad sealed : ByteArray) : Option ByteArray := hpkeOpenRaw k.secret info aad sealed
/-- With AES-128-GCM, the suite of RFC 9180's vectors for this curve. For the test alone. -/
def openWithSuiteOfRFC9180A3 (k : PrivateKey) (info aad sealed : ByteArray) : Option ByteArray := hpkeOpen128Raw k.secret info aad sealed
end PrivateKey

/-- HPKE (RFC 9180) in base mode, with P-256, HKDF-SHA256 and AES-256-GCM: the encapsulated key's 65 bytes, then the
ciphertext with its tag. `none` when the key is not a point of the curve. Only the private key's holder opens it, and
only with the same `info` and `aad`. -/
def PublicKey.seal (k : PublicKey) (info aad plain : ByteArray) : IO (Option ByteArray) := hpkeSealRaw k.bytes info aad plain

end CryptoKit
