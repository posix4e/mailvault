// CryptoKitBridge.swift's functions. 0 is done, 1 an input that is not what the function takes, 2 refused to open.
#pragma once
#include <stddef.h>
#include <stdint.h>
int32_t ck_random(uint8_t *out, ptrdiff_t n);
int32_t ck_sha256(const uint8_t *p, ptrdiff_t n, uint8_t *out32);
int32_t ck_hmac_sha256(const uint8_t *key, ptrdiff_t key_len, const uint8_t *p, ptrdiff_t n, uint8_t *out32);
int32_t ck_hkdf_sha256(const uint8_t *ikm, ptrdiff_t ikm_len, const uint8_t *salt, ptrdiff_t salt_len,
                       const uint8_t *info, ptrdiff_t info_len, uint8_t *out, ptrdiff_t out_len);
int32_t ck_p256_generate(uint8_t *priv32);
int32_t ck_p256_public(const uint8_t *priv32, uint8_t *pub65);
int32_t ck_hpke_seal(const uint8_t *pub, ptrdiff_t pub_len, const uint8_t *info, ptrdiff_t info_len, const uint8_t *aad,
                     ptrdiff_t aad_len, const uint8_t *pt, ptrdiff_t pt_len, uint8_t *out);
int32_t ck_hpke_open(const uint8_t *priv32, const uint8_t *info, ptrdiff_t info_len, const uint8_t *aad, ptrdiff_t aad_len,
                     const uint8_t *sealed, ptrdiff_t n, uint8_t *out);
int32_t ck_test_hpke_open_128(const uint8_t *priv32, const uint8_t *info, ptrdiff_t info_len, const uint8_t *aad,
                              ptrdiff_t aad_len, const uint8_t *sealed, ptrdiff_t n, uint8_t *out);
int32_t ck_aes_seal(const uint8_t *key32, const uint8_t *nonce12, const uint8_t *aad, ptrdiff_t aad_len, const uint8_t *pt,
                    ptrdiff_t pt_len, uint8_t *out);
int32_t ck_aes_open(const uint8_t *key32, const uint8_t *nonce12, const uint8_t *aad, ptrdiff_t aad_len, const uint8_t *ct,
                    ptrdiff_t n, uint8_t *out);
ptrdiff_t ck_deflate(int32_t pack, const uint8_t *p, ptrdiff_t n, uint8_t *out, ptrdiff_t out_len);
