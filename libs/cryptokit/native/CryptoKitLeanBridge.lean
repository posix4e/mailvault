/-
  Copyright (c) 2026 Alex Newman. All rights reserved.
  SPDX-License-Identifier: AGPL-3.0-or-later
-/
import Init.Data.MutByteSlice
import Init.System.Volatile

/-!
  # CryptoKitLeanBridge

  Self-contained pure Lean 4 native ARM64 Mach-O replacement for `native/cryptokit_lean.c`
  (165 LOC -> 0). Wraps `native/CryptoKitBridge.swift` (`@_cdecl("ck_*")`) and Apple's
  CommonCrypto `CCKeyDerivationPBKDF` directly into Lean 4's `ByteArray` / `External` /
  `Option` / `IO` object ABI using `Init.Data.MutByteSlice`, `Init.System.Volatile`, and
  `lean-silicon`'s generic `ImpureBridge` FFI primitives.

  Compiled directly via:
    `lean-silicon --arch arm64 --format macho64 --platform <ios|iossim|maccatalyst> --minos 17.0
      --no-init --no-main --no-boxed compile-file native/CryptoKitLeanBridge.lean cryptokit_lean.o`

  Zero dependency on `leannative` or Clang; keeps `CryptoKitBridge.swift` intact as the thin
  Swift-only framework adapter for Apple CryptoKit / Compression.
-/

namespace CryptoKitLeanBridge

/-! ## Generic `lean-silicon` `ImpureBridge` Intrinsics -/

@[extern "__ls_cstr"]         opaque cstr       (s : @& String) : BaseIO UInt64
@[extern "__ls_sym_addr"]     opaque symAddr    (sym : @& String) : BaseIO UInt64
@[extern "__ls_sgt"]          opaque sgt        (a b : UInt64) : BaseIO Bool
@[extern "__ls_trap"]         opaque trap       : BaseIO Unit
@[extern "__ls_lean_dec"]     opaque leanDec    (obj : UInt64) : BaseIO Unit

/-! ## Lean Runtime, POSIX, CommonCrypto & Swift `@_cdecl("ck_*")` Externs -/

@[extern "malloc"]                           opaque c_malloc (sz : UInt64) : BaseIO UInt64
@[extern "free"]                             opaque c_free   (ptr : UInt64) : BaseIO Unit
@[extern "memcpy"]                           opaque c_memcpy (dst src n : UInt64) : BaseIO UInt64
@[extern "pthread_once"]                     opaque pthread_once (once initFn : UInt64) : BaseIO UInt32
@[extern "lean_alloc_object"]                opaque lean_alloc_object (sz : UInt64) : BaseIO UInt64
@[extern "lean_mk_string"]                   opaque lean_mk_string (cptr : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_user_error"]            opaque lean_mk_io_user_error (strObj : UInt64) : BaseIO UInt64
@[extern "lean_register_external_class"]     opaque lean_register_external_class (fin foreach : UInt64) : BaseIO UInt64
@[extern "lean_internal_panic_out_of_memory"] opaque lean_internal_panic_out_of_memory : BaseIO Unit

@[extern "CCKeyDerivationPBKDF"]
opaque CCKeyDerivationPBKDF (alg : UInt32) (pw pwLen salt saltLen : UInt64)
  (prf rounds : UInt32) (derived derivedLen : UInt64) : BaseIO UInt32

@[extern "ck_random"]        opaque ck_random        (out n : UInt64) : BaseIO UInt32
@[extern "ck_sha256"]        opaque ck_sha256        (p n out32 : UInt64) : BaseIO UInt32
@[extern "ck_hmac_sha256"]   opaque ck_hmac_sha256   (key keyLen p n out32 : UInt64) : BaseIO UInt32
@[extern "ck_hkdf_sha256"]   opaque ck_hkdf_sha256   (ikm ikmLen salt saltLen info infoLen out outLen : UInt64) : BaseIO UInt32
@[extern "ck_p256_generate"] opaque ck_p256_generate (priv32 : UInt64) : BaseIO UInt32
@[extern "ck_p256_public"]   opaque ck_p256_public   (priv32 pub65 : UInt64) : BaseIO UInt32
@[extern "ck_hpke_seal"]     opaque ck_hpke_seal     (pub pubLen info infoLen aad aadLen pt ptLen out : UInt64) : BaseIO UInt32
@[extern "ck_hpke_open"]     opaque ck_hpke_open     (priv32 info infoLen aad aadLen sealed n out : UInt64) : BaseIO UInt32
@[extern "ck_test_hpke_open_128"] opaque ck_test_hpke_open_128 (priv32 info infoLen aad aadLen sealed n out : UInt64) : BaseIO UInt32
@[extern "ck_aes_seal"]      opaque ck_aes_seal      (key32 nonce12 aad aadLen pt ptLen out : UInt64) : BaseIO UInt32
@[extern "ck_aes_open"]      opaque ck_aes_open      (key32 nonce12 aad aadLen ct n out : UInt64) : BaseIO UInt32
@[extern "ck_deflate"]       opaque ck_deflate       (pack : UInt32) (p n out outLen : UInt64) : BaseIO UInt64

/-! ## Module Globals (`pthread_once` for `lean_external_class`) -/

def __ls_globals : Array (String × Nat × Bool × Array UInt8) := #[
  ("ls_ck_key_cls",  8,  false, #[]),
  ("ls_ck_key_once", 16, false, #[0xBA, 0xBC, 0xB1, 0x30, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
]

/-! ## Lean 4 Object Layout Helpers (`Init.Data.MutByteSlice` + `Init.System.Volatile`) -/

@[always_inline] private def bytesPtr (arr : UInt64) : UInt64 := arr + 24
@[always_inline] private def bytesLen (arr : UInt64) : BaseIO UInt64 := MutByteSlice.rawLoadU64LE (arr + 8)
@[always_inline] private def keyBytes (obj : UInt64) : BaseIO UInt64 := MutByteSlice.rawLoadU64LE (obj + 16)

@[always_inline] private def allocBytes (n : UInt64) : BaseIO UInt64 := do
  let o ← lean_alloc_object (24 + n)
  MutByteSlice.rawStoreU32LE o 1
  MutByteSlice.rawStoreU8 (o + 6) 1
  MutByteSlice.rawStoreU8 (o + 7) 248
  MutByteSlice.rawStoreU64LE (o + 8) n
  MutByteSlice.rawStoreU64LE (o + 16) n
  pure o

@[always_inline] private def allocCtor1 (tag : UInt8) (field0 : UInt64) : BaseIO UInt64 := do
  let o ← lean_alloc_object 16
  MutByteSlice.rawStoreU32LE o 1
  MutByteSlice.rawStoreU8 (o + 6) 1
  MutByteSlice.rawStoreU8 (o + 7) tag
  MutByteSlice.rawStoreU64LE (o + 8) field0
  pure o

@[always_inline] private def mkSome (x : UInt64) : BaseIO UInt64 := allocCtor1 1 x
@[always_inline] private def mkIoOk (x : UInt64) : BaseIO UInt64 := allocCtor1 0 x

private def mkNoRandomErr : BaseIO UInt64 := do
  let s ← lean_mk_string (← cstr "the system gave no random bytes")
  let e ← lean_mk_io_user_error s
  allocCtor1 1 e

private def wrapOption (status : UInt32) (val : UInt64) : BaseIO UInt64 := do
  if status == 0 then
    mkSome val
  else
    leanDec val
    pure 1 -- lean_box(0) = Option.none

@[export ls_ck_key_finalize]
def keyFinalize (p : UInt64) : BaseIO Unit := do
  Volatile.store64 p 0
  Volatile.store64 (p + 8) 0
  Volatile.store64 (p + 16) 0
  Volatile.store64 (p + 24) 0
  Volatile.fence
  c_free p

@[export ls_ck_key_foreach]
def keyForeach (_p _f : UInt64) : BaseIO Unit := pure ()

@[export ls_ck_init_cls]
def initKeyClass : BaseIO Unit := do
  let c ← lean_register_external_class (← symAddr "ls_ck_key_finalize") (← symAddr "ls_ck_key_foreach")
  MutByteSlice.rawStoreU64LE (← symAddr "ls_ck_key_cls") c

private def keyClass : BaseIO UInt64 := do
  let _ ← pthread_once (← symAddr "ls_ck_key_once") (← symAddr "ls_ck_init_cls")
  MutByteSlice.rawLoadU64LE (← symAddr "ls_ck_key_cls")

private def keyNew : BaseIO UInt64 := do
  let p ← c_malloc 32
  if p == 0 then
    lean_internal_panic_out_of_memory
    trap
  pure p

private def keyObject (kPtr : UInt64) : BaseIO UInt64 := do
  let cls ← keyClass
  let o ← lean_alloc_object 24
  MutByteSlice.rawStoreU32LE o 1
  MutByteSlice.rawStoreU8 (o + 6) 0
  MutByteSlice.rawStoreU8 (o + 7) 254 -- LeanExternal
  MutByteSlice.rawStoreU64LE (o + 8) cls
  MutByteSlice.rawStoreU64LE (o + 16) kPtr
  pure o

/-! ## IO Entrypoints -/

@[export cryptokit_random]
def cryptokitRandom (n : UInt64) : BaseIO UInt64 := do
  let out ← allocBytes n
  if n != 0 then
    let rc ← ck_random (bytesPtr out) n
    if rc != 0 then
      leanDec out
      return (← mkNoRandomErr)
  mkIoOk out

@[export cryptokit_key_random]
def cryptokitKeyRandom : BaseIO UInt64 := do
  let k ← keyNew
  let rc ← ck_random k 32
  if rc != 0 then
    c_free k
    return (← mkNoRandomErr)
  mkIoOk (← keyObject k)

@[export cryptokit_p256_generate]
def cryptokitP256Generate : BaseIO UInt64 := do
  let k ← keyNew
  let _ ← ck_p256_generate k
  mkIoOk (← keyObject k)

@[export cryptokit_hpke_seal]
def cryptokitHpkeSeal (pub info aad pt : UInt64) : BaseIO UInt64 := do
  let ptLen ← bytesLen pt
  let out ← allocBytes (ptLen + 81)
  let rc ← ck_hpke_seal
    (bytesPtr pub) (← bytesLen pub)
    (bytesPtr info) (← bytesLen info)
    (bytesPtr aad) (← bytesLen aad)
    (bytesPtr pt) ptLen
    (bytesPtr out)
  mkIoOk (← wrapOption rc out)

/-! ## Pure Entrypoints -/

@[export cryptokit_sha256]
def cryptokitSha256 (x : UInt64) : BaseIO UInt64 := do
  let out ← allocBytes 32
  let _ ← ck_sha256 (bytesPtr x) (← bytesLen x) (bytesPtr out)
  pure out

@[export cryptokit_hmac]
def cryptokitHmac (key x : UInt64) : BaseIO UInt64 := do
  let out ← allocBytes 32
  let _ ← ck_hmac_sha256 (← keyBytes key) 32 (bytesPtr x) (← bytesLen x) (bytesPtr out)
  pure out

@[export cryptokit_hkdf_key]
def cryptokitHkdfKey (key salt info : UInt64) : BaseIO UInt64 := do
  let k ← keyNew
  let _ ← ck_hkdf_sha256
    (← keyBytes key) 32
    (bytesPtr salt) (← bytesLen salt)
    (bytesPtr info) (← bytesLen info)
    k 32
  keyObject k

@[export cryptokit_hkdf]
def cryptokitHkdf (ikm salt info n : UInt64) : BaseIO UInt64 := do
  if n == 0 || n > 8160 then
    return 1
  let out ← allocBytes n
  let rc ← ck_hkdf_sha256
    (bytesPtr ikm) (← bytesLen ikm)
    (bytesPtr salt) (← bytesLen salt)
    (bytesPtr info) (← bytesLen info)
    (bytesPtr out) n
  wrapOption rc out

@[export cryptokit_pbkdf2]
def cryptokitPbkdf2 (password salt : UInt64) (rounds : UInt32) : BaseIO UInt64 := do
  let pwLen ← bytesLen password
  let sLen ← bytesLen salt
  if pwLen == 0 || sLen == 0 || rounds == 0 then
    return 1
  let k ← keyNew
  -- kCCPBKDF2 = 2, kCCPRFHmacAlgSHA256 = 3, kCCSuccess = 0
  let rc ← CCKeyDerivationPBKDF 2 (bytesPtr password) pwLen (bytesPtr salt) sLen 3 rounds k 32
  if rc != 0 then
    keyFinalize k
    return 1
  mkSome (← keyObject k)

@[export cryptokit_key_import]
def cryptokitKeyImport (x : UInt64) : BaseIO UInt64 := do
  if (← bytesLen x) != 32 then
    return 1
  let k ← keyNew
  let _ ← c_memcpy k (bytesPtr x) 32
  mkSome (← keyObject k)

@[export cryptokit_key_export]
def cryptokitKeyExport (key : UInt64) : BaseIO UInt64 := do
  let out ← allocBytes 32
  let _ ← c_memcpy (bytesPtr out) (← keyBytes key) 32
  pure out

@[export cryptokit_p256_public]
def cryptokitP256Public (key : UInt64) : BaseIO UInt64 := do
  let out ← allocBytes 65
  let rc ← ck_p256_public (← keyBytes key) (bytesPtr out)
  wrapOption rc out

@[export cryptokit_hpke_open]
def cryptokitHpkeOpen (key info aad sealed : UInt64) : BaseIO UInt64 := do
  let sLen ← bytesLen sealed
  if sLen < 81 then
    return 1
  let out ← allocBytes (sLen - 81)
  let rc ← ck_hpke_open
    (← keyBytes key)
    (bytesPtr info) (← bytesLen info)
    (bytesPtr aad) (← bytesLen aad)
    (bytesPtr sealed) sLen
    (bytesPtr out)
  wrapOption rc out

@[export cryptokit_test_hpke_open_128]
def cryptokitTestHpkeOpen128 (key info aad sealed : UInt64) : BaseIO UInt64 := do
  let sLen ← bytesLen sealed
  if sLen < 81 then
    return 1
  let out ← allocBytes (sLen - 81)
  let rc ← ck_test_hpke_open_128
    (← keyBytes key)
    (bytesPtr info) (← bytesLen info)
    (bytesPtr aad) (← bytesLen aad)
    (bytesPtr sealed) sLen
    (bytesPtr out)
  wrapOption rc out

@[export cryptokit_aes_seal]
def cryptokitAesSeal (key nonce aad pt : UInt64) : BaseIO UInt64 := do
  if (← bytesLen nonce) != 12 then
    return 1
  let ptLen ← bytesLen pt
  let out ← allocBytes (ptLen + 16)
  let rc ← ck_aes_seal
    (← keyBytes key) (bytesPtr nonce)
    (bytesPtr aad) (← bytesLen aad)
    (bytesPtr pt) ptLen
    (bytesPtr out)
  wrapOption rc out

@[export cryptokit_aes_open]
def cryptokitAesOpen (key nonce aad ct : UInt64) : BaseIO UInt64 := do
  let ctLen ← bytesLen ct
  if (← bytesLen nonce) != 12 || ctLen < 16 then
    return 1
  let out ← allocBytes (ctLen - 16)
  let rc ← ck_aes_open
    (← keyBytes key) (bytesPtr nonce)
    (bytesPtr aad) (← bytesLen aad)
    (bytesPtr ct) ctLen
    (bytesPtr out)
  wrapOption rc out

/-! ## Zero-Copy Span & Pre-Sized `MutByteSlice` Entrypoints -/

@[export cryptokit_buf_alloc]
def cryptokitBufAlloc (n : UInt64) : BaseIO UInt64 :=
  allocBytes n

@[export cryptokit_buf_free]
def cryptokitBufFree (buf : UInt64) : BaseIO UInt64 := do
  leanDec buf
  pure 1

@[export cryptokit_buf_finish]
def cryptokitBufFinish (buf : UInt64) (ok : UInt8) : BaseIO UInt64 := do
  if ok != 0 then
    mkSome buf
  else
    leanDec buf
    pure 1

@[export cryptokit_copy_span_into]
def cryptokitCopySpanInto (src srcOff n dstPtr : UInt64) : BaseIO UInt8 := do
  let sLen ← bytesLen src
  if srcOff > sLen || n > sLen - srcOff then
    return 0
  if n != 0 then
    let _ ← c_memcpy dstPtr (bytesPtr src + srcOff) n
  pure 1

@[export cryptokit_hpke_open_span]
def cryptokitHpkeOpenSpan (key info aad sealed off n : UInt64) : BaseIO UInt64 := do
  let sLen ← bytesLen sealed
  if n < 81 || off > sLen || n > sLen - off then
    return 1
  let out ← allocBytes (n - 81)
  let rc ← ck_hpke_open
    (← keyBytes key)
    (bytesPtr info) (← bytesLen info)
    (bytesPtr aad) (← bytesLen aad)
    (bytesPtr sealed + off) n
    (bytesPtr out)
  wrapOption rc out

@[export cryptokit_aes_open_span]
def cryptokitAesOpenSpan (key nonce nonceOff aad ct ctOff ctLen : UInt64) : BaseIO UInt64 := do
  let nLen ← bytesLen nonce
  let cLen ← bytesLen ct
  if nonceOff > nLen || 12 > nLen - nonceOff || ctLen < 16 || ctOff > cLen || ctLen > cLen - ctOff then
    return 1
  let out ← allocBytes (ctLen - 16)
  let rc ← ck_aes_open
    (← keyBytes key) (bytesPtr nonce + nonceOff)
    (bytesPtr aad) (← bytesLen aad)
    (bytesPtr ct + ctOff) ctLen
    (bytesPtr out)
  wrapOption rc out

@[export cryptokit_aes_seal_span]
def cryptokitAesSealSpan (key nonce nonceOff aad pt ptOff ptLen : UInt64) : BaseIO UInt64 := do
  let nLen ← bytesLen nonce
  let pLen ← bytesLen pt
  if nonceOff > nLen || 12 > nLen - nonceOff || ptOff > pLen || ptLen > pLen - ptOff then
    return 1
  let out ← allocBytes (ptLen + 16)
  let rc ← ck_aes_seal
    (← keyBytes key) (bytesPtr nonce + nonceOff)
    (bytesPtr aad) (← bytesLen aad)
    (bytesPtr pt + ptOff) ptLen
    (bytesPtr out)
  wrapOption rc out

@[export cryptokit_aes_open_ptr_into]
def cryptokitAesOpenPtrInto (key nonce12Ptr aad ct ctOff ctLen dstPtr : UInt64) : BaseIO UInt8 := do
  let cLen ← bytesLen ct
  if ctLen < 16 || ctOff > cLen || ctLen > cLen - ctOff then
    return 0
  let rc ← ck_aes_open
    (← keyBytes key) nonce12Ptr
    (bytesPtr aad) (← bytesLen aad)
    (bytesPtr ct + ctOff) ctLen
    dstPtr
  pure (if rc == 0 then 1 else 0)

@[export cryptokit_aes_seal_ptr_into]
def cryptokitAesSealPtrInto (key nonce12Ptr aad pt ptOff ptLen dstPtr : UInt64) : BaseIO UInt8 := do
  let pLen ← bytesLen pt
  if ptOff > pLen || ptLen > pLen - ptOff then
    return 0
  let rc ← ck_aes_seal
    (← keyBytes key) nonce12Ptr
    (bytesPtr aad) (← bytesLen aad)
    (bytesPtr pt + ptOff) ptLen
    dstPtr
  pure (if rc == 0 then 1 else 0)

@[export cryptokit_aes_seal_span_into]
def cryptokitAesSealSpanInto (key nonce nonceOff aad pt ptOff ptLen dstPtr : UInt64) : BaseIO UInt8 := do
  let nLen ← bytesLen nonce
  let pLen ← bytesLen pt
  if nonceOff > nLen || 12 > nLen - nonceOff || ptOff > pLen || ptLen > pLen - ptOff then
    return 0
  let rc ← ck_aes_seal
    (← keyBytes key) (bytesPtr nonce + nonceOff)
    (bytesPtr aad) (← bytesLen aad)
    (bytesPtr pt + ptOff) ptLen
    dstPtr
  pure (if rc == 0 then 1 else 0)

@[export cryptokit_deflate]
def cryptokitDeflate (pack : UInt8) (x most : UInt64) : BaseIO UInt64 := do
  let n ← bytesLen x
  let mostP1 := most + 1
  let pack32 := pack.toUInt32
  let mut room : UInt64 := if pack != 0 then n + (n >>> 3) + 64 else n * 6 + 64
  let mut res : UInt64 := 1
  let mut going : Bool := true
  while going do
    let r := if room > mostP1 then mostP1 else room
    let out ← allocBytes r
    let done ← ck_deflate pack32 (bytesPtr x) n (bytesPtr out) r
    if ← sgt done 0 then
      MutByteSlice.rawStoreU64LE (out + 8) done
      res ← mkSome out
      going := false
    else
      leanDec out
      if r > most then
        res := 1
        going := false
      else
        room := r * 3
  pure res

end CryptoKitLeanBridge
