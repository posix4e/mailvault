import Init.Data.ByteSpan
import Init.Data.MutByteSlice

/-! # Apple's CryptoKit for Lean

Typed functions over one Swift file (`native/CryptoKitBridge.swift`) and a thin native bridge
(`native/cryptokit_lean.c` or `native/CryptoKitLeanBridge.lean`).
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

@[extern "cryptokit_buf_alloc"] private opaque bufAllocRaw (n : USize) : BaseIO UInt64
@[extern "cryptokit_buf_free"] private opaque bufFreeRaw (buf : UInt64) : BaseIO Unit
@[extern "cryptokit_buf_finish"] private opaque bufFinishRaw (buf : UInt64) (ok : Bool) : BaseIO (Option ByteArray)
@[extern "cryptokit_copy_span_into"] private opaque copySpanIntoRaw (src : @& ByteArray) (srcOff n : USize) (dstPtr : UInt64) : BaseIO Bool
@[extern "cryptokit_hpke_open_span"] private opaque hpkeOpenSpanRaw (k : @& Secret) (info aad sealed : @& ByteArray) (off n : USize) : Option ByteArray
@[extern "cryptokit_aes_open_span"] private opaque aesOpenSpanRaw (k : @& Secret) (nonce : @& ByteArray) (nonceOff : USize) (aad ct : @& ByteArray) (ctOff ctLen : USize) : Option ByteArray
@[extern "cryptokit_aes_seal_span"] private opaque aesSealSpanRaw (k : @& Secret) (nonce : @& ByteArray) (nonceOff : USize) (aad pt : @& ByteArray) (ptOff ptLen : USize) : Option ByteArray
@[extern "cryptokit_aes_open_ptr_into"] private opaque aesOpenPtrIntoRaw (k : @& Secret) (nonce12Ptr : UInt64) (aad ct : @& ByteArray) (ctOff ctLen : USize) (dstPtr : UInt64) : BaseIO Bool
@[extern "cryptokit_aes_seal_ptr_into"] private opaque aesSealPtrIntoRaw (k : @& Secret) (nonce12Ptr : UInt64) (aad pt : @& ByteArray) (ptOff ptLen : USize) (dstPtr : UInt64) : BaseIO Bool
@[extern "cryptokit_aes_seal_span_into"] private opaque aesSealSpanIntoRaw (k : @& Secret) (nonce : @& ByteArray) (nonceOff : USize) (aad pt : @& ByteArray) (ptOff ptLen : USize) (dstPtr : UInt64) : BaseIO Bool

@[extern "cryptokit_deflate"] private opaque deflateRaw (pack : Bool) (x : @& ByteArray) (most : USize) : Option ByteArray

/-- Allocates a fresh uninitialized `ByteArray` of `n` bytes (`n < 2^32`) and returns its handle with a `MutByteSlice` view. -/
@[inline] def allocMutBuf (n : USize) : BaseIO (UInt64 × MutByteSlice) := do
  let buf ← bufAllocRaw n
  pure (buf, MutByteSlice.fromRawAddr (buf + 24) n.toUInt32)

/-- Releases an allocated buffer handle without materializing a `ByteArray`. -/
@[inline] def freeMutBuf (buf : UInt64) : BaseIO Unit :=
  bufFreeRaw buf

/-- Finishes an allocated buffer handle: returns `some bytes` when `ok`, or frees it and returns `none`. -/
@[inline] def finishMutBuf (buf : UInt64) (ok : Bool) : BaseIO (Option ByteArray) :=
  bufFinishRaw buf ok

/-- Copies `span` out of borrowed `src` into `dst` at `dstOff`, returning `false` on out-of-bounds. -/
@[inline] def copySpanInto (src : @& ByteArray) (span : @& ByteSpan) (dst : @& MutByteSlice) (dstOff : USize) : BaseIO Bool := do
  let cap := dst.len.toUSize
  if dstOff > cap || span.len > cap - dstOff then return false
  copySpanIntoRaw src span.off span.len (dst.ptr + dstOff.toUInt64)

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

/-- Zero-copy AES-256-GCM open directly from borrowed `nonce` and `sealed` spans without `ByteArray.extract`. -/
@[inline] def openSpan (k : @& SymmetricKey) (nonce : @& ByteArray) (nonceSpan : @& ByteSpan)
    (aad : @& ByteArray) (sealed : @& ByteArray) (sealedSpan : @& ByteSpan) : Option ByteArray :=
  if nonceSpan.len != 12 then none
  else aesOpenSpanRaw k.secret nonce nonceSpan.off aad sealed sealedSpan.off sealedSpan.len

/-- Zero-copy AES-256-GCM seal directly from borrowed `nonce` and `plain` spans without `ByteArray.extract`. -/
@[inline] def sealSpan (k : @& SymmetricKey) (nonce : @& ByteArray) (nonceSpan : @& ByteSpan)
    (aad : @& ByteArray) (plain : @& ByteArray) (plainSpan : @& ByteSpan) : Option ByteArray :=
  if nonceSpan.len != 12 then none
  else aesSealSpanRaw k.secret nonce nonceSpan.off aad plain plainSpan.off plainSpan.len

/-- Seals `plainSpan` directly into `dst` at `dstOff` (`plainSpan.len + 16` bytes) without intermediate allocation. -/
@[inline] def sealSpanInto (k : @& SymmetricKey) (nonce : @& ByteArray) (nonceSpan : @& ByteSpan)
    (aad : @& ByteArray) (plain : @& ByteArray) (plainSpan : @& ByteSpan)
    (dst : @& MutByteSlice) (dstOff : USize) : BaseIO Bool := do
  if nonceSpan.len != 12 then return false
  let outLen := plainSpan.len + 16
  let cap := dst.len.toUSize
  if outLen < 16 || dstOff > cap || outLen > cap - dstOff then return false
  aesSealSpanIntoRaw k.secret nonce nonceSpan.off aad plain plainSpan.off plainSpan.len (dst.ptr + dstOff.toUInt64)

/-- Opens one `(part, piece, last)` chunk from `sealedSpan` directly into `dst` at `dstOff`. -/
@[inline] def openPieceInto (k : @& SymmetricKey) (nonce12 : @& MutByteSlice) (part piece last : UInt32)
    (aad : @& ByteArray) (sealed : @& ByteArray) (sealedSpan : @& ByteSpan)
    (dst : @& MutByteSlice) (dstOff : USize) : BaseIO Bool := do
  if nonce12.len < 12 || sealedSpan.len < 16 then return false
  let plainLen := sealedSpan.len - 16
  let cap := dst.len.toUSize
  if dstOff > cap || plainLen > cap - dstOff then return false
  nonce12.setU32BE 0 part
  nonce12.setU32BE 4 piece
  nonce12.setU32BE 8 last
  aesOpenPtrIntoRaw k.secret nonce12.ptr aad sealed sealedSpan.off sealedSpan.len (dst.ptr + dstOff.toUInt64)

/-- Seals one `(part, piece, last)` chunk from `plainSpan` directly into `dst` at `dstOff`. -/
@[inline] def sealPieceInto (k : @& SymmetricKey) (nonce12 : @& MutByteSlice) (part piece last : UInt32)
    (aad : @& ByteArray) (plain : @& ByteArray) (plainSpan : @& ByteSpan)
    (dst : @& MutByteSlice) (dstOff : USize) : BaseIO Bool := do
  if nonce12.len < 12 then return false
  let outLen := plainSpan.len + 16
  let cap := dst.len.toUSize
  if outLen < 16 || dstOff > cap || outLen > cap - dstOff then return false
  nonce12.setU32BE 0 part
  nonce12.setU32BE 4 piece
  nonce12.setU32BE 8 last
  aesSealPtrIntoRaw k.secret nonce12.ptr aad plain plainSpan.off plainSpan.len (dst.ptr + dstOff.toUInt64)

private def sealPieceIO (k : @& SymmetricKey) (part piece : UInt32) (last : Bool)
    (aad : @& ByteArray) (plain : @& ByteArray) (plainSpan : ByteSpan) : BaseIO (Option ByteArray) := do
  let outLen := plainSpan.len + 16
  if outLen < 16 || outLen.toNat ≥ UInt32.size then return none
  let (nBuf, nonce12) ← allocMutBuf 12
  let (oBuf, dst) ← allocMutBuf outLen
  let ok ← sealPieceInto k nonce12 part piece (if last then 1 else 0) aad plain plainSpan dst 0
  freeMutBuf nBuf
  finishMutBuf oBuf ok

private unsafe def sealPieceImp (k : @& SymmetricKey) (part piece : UInt32) (last : Bool)
    (aad : @& ByteArray) (plain : @& ByteArray) (plainSpan : ByteSpan) : Option ByteArray :=
  match (sealPieceIO k part piece last aad plain plainSpan) (unsafeCast Unit.unit) with
  | .mk res _ => res

/-- Seals one `(part, piece, last)` chunk directly from borrowed `plainSpan` into a single output `ByteArray`. -/
@[implemented_by sealPieceImp]
def sealPiece (k : @& SymmetricKey) (part piece : UInt32) (last : Bool)
    (aad : @& ByteArray) (plain : @& ByteArray) (plainSpan : ByteSpan) : Option ByteArray :=
  let nonce := ByteArray.mk #[
    (part >>> 24).toUInt8, (part >>> 16).toUInt8, (part >>> 8).toUInt8, part.toUInt8,
    (piece >>> 24).toUInt8, (piece >>> 16).toUInt8, (piece >>> 8).toUInt8, piece.toUInt8,
    0, 0, 0, if last then 1 else 0
  ]
  sealSpan k nonce (ByteSpan.whole nonce) aad plain plainSpan

private def openPiecesIO (k : @& SymmetricKey) (aad : @& ByteArray)
    (sealed : @& ByteArray) (span : ByteSpan) (part pieceBytes : USize) : BaseIO (Option ByteArray) := do
  let length := span.len
  let step := pieceBytes + 16
  if pieceBytes == 0 || step < 16 || length < 16 || span.off > sealed.usize || length > sealed.usize - span.off then
    return none
  let count := (length - 1) / step + 1
  let prevBytes := (count - 1) * step
  if length < prevBytes + 16 then return none
  let plainLen := length - count * 16
  if plainLen.toNat ≥ UInt32.size then return none
  let (nBuf, nonce12) ← allocMutBuf 12
  let (oBuf, dst) ← allocMutBuf plainLen
  let part32 := part.toUInt32
  let mut i : USize := 0
  let mut ok : Bool := true
  while i < count && ok do
    let relOff := i * step
    let rem := length - relOff
    let ctLen := if rem < step then rem else step
    let chunkSpan : ByteSpan := { off := span.off + relOff, len := ctLen }
    let last32 : UInt32 := if i + 1 == count then 1 else 0
    ok ← openPieceInto k nonce12 part32 i.toUInt32 last32 aad sealed chunkSpan dst (i * pieceBytes)
    i := i + 1
  freeMutBuf nBuf
  finishMutBuf oBuf ok

private unsafe def openPiecesImp (k : @& SymmetricKey) (aad : @& ByteArray)
    (sealed : @& ByteArray) (span : ByteSpan) (part pieceBytes : USize) : Option ByteArray :=
  match (openPiecesIO k aad sealed span part pieceBytes) (unsafeCast Unit.unit) with
  | .mk res _ => res

/-- Decrypts all `(pieceBytes + 16)`-byte AEAD chunks in `span` directly into one pre-sized output buffer. -/
@[implemented_by openPiecesImp]
def openPieces (k : @& SymmetricKey) (aad : @& ByteArray)
    (sealed : @& ByteArray) (span : ByteSpan) (part pieceBytes : USize) : Option ByteArray := do
  let length := span.len.toNat
  let pBytes := pieceBytes.toNat
  let step := pBytes + 16
  guard (pBytes > 0 ∧ length ≥ 16 ∧ span.off.toNat + length ≤ sealed.size)
  let count := (length + pBytes + 15) / step
  let mut out := ByteArray.emptyWithCapacity length
  for i in [0:count] do
    let rel := i * step
    let ctLen := min step (length - rel)
    let chunkSpan : ByteSpan := { off := span.off + rel.toUSize, len := ctLen.toUSize }
    let p32 := part.toUInt32
    let i32 := i.toUInt32
    let nonce := ByteArray.mk #[
      (p32 >>> 24).toUInt8, (p32 >>> 16).toUInt8, (p32 >>> 8).toUInt8, p32.toUInt8,
      (i32 >>> 24).toUInt8, (i32 >>> 16).toUInt8, (i32 >>> 8).toUInt8, i32.toUInt8,
      0, 0, 0, if i + 1 == count then 1 else 0
    ]
    out := out ++ (← openSpan k nonce (ByteSpan.whole nonce) aad sealed chunkSpan)
  return out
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
/-- Zero-copy HPKE open directly from a borrowed `ByteSpan` without `ByteArray.extract`. -/
@[inline] def openSpan (k : @& PrivateKey) (info aad : @& ByteArray) (sealed : @& ByteArray) (span : @& ByteSpan) : Option ByteArray :=
  hpkeOpenSpanRaw k.secret info aad sealed span.off span.len
/-- With AES-128-GCM, the suite of RFC 9180's vectors for this curve. For the test alone. -/
def openWithSuiteOfRFC9180A3 (k : PrivateKey) (info aad sealed : ByteArray) : Option ByteArray := hpkeOpen128Raw k.secret info aad sealed
end PrivateKey

/-- HPKE (RFC 9180) in base mode, with P-256, HKDF-SHA256 and AES-256-GCM: the encapsulated key's 65 bytes, then the
ciphertext with its tag. `none` when the key is not a point of the curve. Only the private key's holder opens it, and
only with the same `info` and `aad`. -/
def PublicKey.seal (k : PublicKey) (info aad plain : ByteArray) : IO (Option ByteArray) := hpkeSealRaw k.bytes info aad plain

end CryptoKit
