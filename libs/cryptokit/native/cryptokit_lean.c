// CryptoKit for Lean: byte arrays in and out, and keys as objects of their own.
//
// A key is 32 bytes outside Lean's heap behind an external object, so no Lean code can read, compare or print one; it is
// overwritten when the last reference to it goes. The only ways to a key's bytes are `cryptokit_key_export`, for the
// Keychain, and `cryptokit_key_import` back.
#include <CommonCrypto/CommonCryptoError.h>
#include <CommonCrypto/CommonKeyDerivation.h>
#include <lean/lean.h>
#include <stdlib.h>
#include <string.h>
#include "cryptokit.h"

#define KEY_BYTES 32
typedef struct { uint8_t bytes[KEY_BYTES]; } ck_key;

static void key_finalize(void *p) {
  volatile uint8_t *b = ((ck_key *)p)->bytes;
  for (size_t i = 0; i < KEY_BYTES; i++) b[i] = 0;
  free(p);
}
static void key_foreach(void *p, b_lean_obj_arg f) { (void)p; (void)f; }
static lean_external_class *key_class(void) {
  static lean_external_class *volatile c = NULL;
  lean_external_class *have = __atomic_load_n(&c, __ATOMIC_ACQUIRE);
  if (have) return have;
  lean_external_class *made = lean_register_external_class(key_finalize, key_foreach), *none = NULL;
  return __atomic_compare_exchange_n(&c, &none, made, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE) ? made : none;
}
static ck_key *key_new(void) {
  ck_key *k = malloc(sizeof *k);
  if (!k) lean_internal_panic_out_of_memory();
  return k;
}
static lean_object *key_object(ck_key *k) { return lean_alloc_external(key_class(), k); }
static const uint8_t *key_of(b_lean_obj_arg o) { return ((ck_key *)lean_get_external_data(o))->bytes; }

static const uint8_t *ptr(b_lean_obj_arg a) { return lean_sarray_cptr(a); }
static ptrdiff_t len(b_lean_obj_arg a) { return (ptrdiff_t)lean_sarray_size(a); }
static lean_object *bytes_new(size_t n) { return lean_alloc_sarray(1, n, n); }
static lean_object *some(lean_object *x) {
  lean_object *o = lean_alloc_ctor(1, 1, 0);
  lean_ctor_set(o, 0, x);
  return o;
}
static lean_object *option(int32_t status, lean_object *x) {
  if (status == 0) return some(x);
  lean_dec(x);
  return lean_box(0);
}

// -- IO ------------------------------------------------------------------------------------------------------

LEAN_EXPORT lean_obj_res cryptokit_random(size_t n) {
  lean_object *out = bytes_new(n);
  if (n && ck_random(lean_sarray_cptr(out), (ptrdiff_t)n) != 0) {
    lean_dec(out);
    return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("the system gave no random bytes")));
  }
  return lean_io_result_mk_ok(out);
}
LEAN_EXPORT lean_obj_res cryptokit_key_random(void) {
  ck_key *k = key_new();
  if (ck_random(k->bytes, KEY_BYTES) != 0) {
    free(k);
    return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("the system gave no random bytes")));
  }
  return lean_io_result_mk_ok(key_object(k));
}
LEAN_EXPORT lean_obj_res cryptokit_p256_generate(void) {
  ck_key *k = key_new();
  ck_p256_generate(k->bytes);
  return lean_io_result_mk_ok(key_object(k));
}
LEAN_EXPORT lean_obj_res cryptokit_hpke_seal(b_lean_obj_arg pub, b_lean_obj_arg info, b_lean_obj_arg aad, b_lean_obj_arg pt) {
  lean_object *out = bytes_new((size_t)len(pt) + 65 + 16);
  return lean_io_result_mk_ok(option(
      ck_hpke_seal(ptr(pub), len(pub), ptr(info), len(info), ptr(aad), len(aad), ptr(pt), len(pt), lean_sarray_cptr(out)), out));
}

// -- pure ----------------------------------------------------------------------------------------------------

LEAN_EXPORT lean_obj_res cryptokit_sha256(b_lean_obj_arg x) {
  lean_object *out = bytes_new(32);
  ck_sha256(ptr(x), len(x), lean_sarray_cptr(out));
  return out;
}
LEAN_EXPORT lean_obj_res cryptokit_hmac(b_lean_obj_arg key, b_lean_obj_arg x) {
  lean_object *out = bytes_new(32);
  ck_hmac_sha256(key_of(key), KEY_BYTES, ptr(x), len(x), lean_sarray_cptr(out));
  return out;
}
LEAN_EXPORT lean_obj_res cryptokit_hkdf_key(b_lean_obj_arg key, b_lean_obj_arg salt, b_lean_obj_arg info) {
  ck_key *k = key_new();
  ck_hkdf_sha256(key_of(key), KEY_BYTES, ptr(salt), len(salt), ptr(info), len(info), k->bytes, KEY_BYTES);
  return key_object(k);
}
LEAN_EXPORT lean_obj_res cryptokit_hkdf(b_lean_obj_arg ikm, b_lean_obj_arg salt, b_lean_obj_arg info, size_t n) {
  if (n == 0 || n > 255 * 32) return lean_box(0);
  lean_object *out = bytes_new(n);
  return option(ck_hkdf_sha256(ptr(ikm), len(ikm), ptr(salt), len(salt), ptr(info), len(info), lean_sarray_cptr(out), (ptrdiff_t)n), out);
}
/// PBKDF2 is in CommonCrypto, not CryptoKit. `none` for no password, no salt or no rounds.
LEAN_EXPORT lean_obj_res cryptokit_pbkdf2(b_lean_obj_arg password, b_lean_obj_arg salt, uint32_t rounds) {
  if (len(password) == 0 || len(salt) == 0 || rounds == 0) return lean_box(0);
  ck_key *k = key_new();
  if (CCKeyDerivationPBKDF(kCCPBKDF2, (const char *)ptr(password), (size_t)len(password), ptr(salt), (size_t)len(salt),
                           kCCPRFHmacAlgSHA256, rounds, k->bytes, KEY_BYTES) != kCCSuccess) {
    key_finalize(k);
    return lean_box(0);
  }
  return some(key_object(k));
}
LEAN_EXPORT lean_obj_res cryptokit_key_import(b_lean_obj_arg x) {
  if (len(x) != KEY_BYTES) return lean_box(0);
  ck_key *k = key_new();
  memcpy(k->bytes, ptr(x), KEY_BYTES);
  return some(key_object(k));
}
LEAN_EXPORT lean_obj_res cryptokit_key_export(b_lean_obj_arg key) {
  lean_object *out = bytes_new(KEY_BYTES);
  memcpy(lean_sarray_cptr(out), key_of(key), KEY_BYTES);
  return out;
}
/// `none` when the 32 bytes are no P-256 key.
LEAN_EXPORT lean_obj_res cryptokit_p256_public(b_lean_obj_arg key) {
  lean_object *out = bytes_new(65);
  return option(ck_p256_public(key_of(key), lean_sarray_cptr(out)), out);
}
LEAN_EXPORT lean_obj_res cryptokit_hpke_open(b_lean_obj_arg key, b_lean_obj_arg info, b_lean_obj_arg aad, b_lean_obj_arg sealed) {
  if (len(sealed) < 65 + 16) return lean_box(0);
  lean_object *out = bytes_new((size_t)len(sealed) - 65 - 16);
  return option(ck_hpke_open(key_of(key), ptr(info), len(info), ptr(aad), len(aad), ptr(sealed), len(sealed), lean_sarray_cptr(out)), out);
}
LEAN_EXPORT lean_obj_res cryptokit_test_hpke_open_128(b_lean_obj_arg key, b_lean_obj_arg info, b_lean_obj_arg aad, b_lean_obj_arg sealed) {
  if (len(sealed) < 65 + 16) return lean_box(0);
  lean_object *out = bytes_new((size_t)len(sealed) - 65 - 16);
  return option(ck_test_hpke_open_128(key_of(key), ptr(info), len(info), ptr(aad), len(aad), ptr(sealed), len(sealed), lean_sarray_cptr(out)), out);
}
LEAN_EXPORT lean_obj_res cryptokit_aes_seal(b_lean_obj_arg key, b_lean_obj_arg nonce, b_lean_obj_arg aad, b_lean_obj_arg pt) {
  if (len(nonce) != 12) return lean_box(0);
  lean_object *out = bytes_new((size_t)len(pt) + 16);
  return option(ck_aes_seal(key_of(key), ptr(nonce), ptr(aad), len(aad), ptr(pt), len(pt), lean_sarray_cptr(out)), out);
}
LEAN_EXPORT lean_obj_res cryptokit_aes_open(b_lean_obj_arg key, b_lean_obj_arg nonce, b_lean_obj_arg aad, b_lean_obj_arg ct) {
  if (len(nonce) != 12 || len(ct) < 16) return lean_box(0);
  lean_object *out = bytes_new((size_t)len(ct) - 16);
  return option(ck_aes_open(key_of(key), ptr(nonce), ptr(aad), len(aad), ptr(ct), len(ct), lean_sarray_cptr(out)), out);
}

// Packed or unpacked bytes, at most `most` of them; none when it is not deflate or more than that.
LEAN_EXPORT lean_obj_res cryptokit_deflate(uint8_t pack, b_lean_obj_arg x, size_t most) {
  size_t n = (size_t)len(x), room = pack ? n + n / 8 + 64 : n * 6 + 64;
  for (;;) {
    if (room > most + 1) room = most + 1;
    lean_object *out = bytes_new(room);
    ptrdiff_t done = ck_deflate(pack, ptr(x), (ptrdiff_t)n, lean_sarray_cptr(out), (ptrdiff_t)room);
    if (done > 0) {
      lean_sarray_set_size(out, (size_t)done);
      return some(out);
    }
    lean_dec(out);
    if (room > most) return lean_box(0);
    room *= 3;
  }
}
