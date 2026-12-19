// Apple's CryptoKit behind a C interface (cryptokit.h): the one Swift file of this package, and of any app that uses
// it. Every function takes bytes and lengths and answers a status; none keeps anything, logs or allocates for its
// caller. Output goes to memory the caller made, of the length the header names.
import Compression
import CryptoKit
import Foundation

private typealias Bytes = UnsafePointer<UInt8>
private typealias Out = UnsafeMutablePointer<UInt8>

private let OK: Int32 = 0
/// The input is not what the function takes: a key, a point or a length.
private let BAD_INPUT: Int32 = 1
/// It did not open: another key, another record, or changed bytes. Which of them is not said.
private let REFUSED: Int32 = 2

private let SUITE = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256
/// The suite of RFC 9180's published vectors for this curve (appendix A.3), for the test alone.
private let TEST_SUITE = HPKE.Ciphersuite(kem: .P256_HKDF_SHA256, kdf: .HKDF_SHA256, aead: .AES_GCM_128)

private func data(_ p: UnsafePointer<UInt8>?, _ n: Int) -> Data {
  guard n > 0, let p else { return Data() }
  return Data(bytes: p, count: n)
}

private func put(_ d: some DataProtocol, _ out: UnsafeMutablePointer<UInt8>) {
  var i = 0
  for region in d.regions { region.withUnsafeBytes { b in for x in b { out[i] = x; i += 1 } } }
}

@_cdecl("ck_random")
public func ck_random(_ out: UnsafeMutablePointer<UInt8>, _ n: Int) -> Int32 {
  SecRandomCopyBytes(kSecRandomDefault, n, out) == errSecSuccess ? OK : BAD_INPUT
}

@_cdecl("ck_sha256")
public func ck_sha256(_ p: UnsafePointer<UInt8>?, _ n: Int, _ out: UnsafeMutablePointer<UInt8>) -> Int32 {
  put(Data(SHA256.hash(data: data(p, n))), out)
  return OK
}

@_cdecl("ck_hmac_sha256")
public func ck_hmac_sha256(_ key: UnsafePointer<UInt8>?, _ keyLen: Int, _ p: UnsafePointer<UInt8>?, _ n: Int,
                           _ out: UnsafeMutablePointer<UInt8>) -> Int32 {
  put(Data(HMAC<SHA256>.authenticationCode(for: data(p, n), using: SymmetricKey(data: data(key, keyLen)))), out)
  return OK
}

@_cdecl("ck_hkdf_sha256")
public func ck_hkdf_sha256(_ ikm: UnsafePointer<UInt8>?, _ ikmLen: Int, _ salt: UnsafePointer<UInt8>?, _ saltLen: Int,
                           _ info: UnsafePointer<UInt8>?, _ infoLen: Int, _ out: UnsafeMutablePointer<UInt8>, _ outLen: Int) -> Int32 {
  guard outLen > 0, outLen <= 255 * 32 else { return BAD_INPUT }
  let k = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: data(ikm, ikmLen)), salt: data(salt, saltLen),
                                 info: data(info, infoLen), outputByteCount: outLen)
  k.withUnsafeBytes { b in for (i, x) in b.enumerated() { out[i] = x } }
  return OK
}

/// A new P-256 key: 32 bytes of it.
@_cdecl("ck_p256_generate")
public func ck_p256_generate(_ priv: UnsafeMutablePointer<UInt8>) -> Int32 {
  put(P256.KeyAgreement.PrivateKey().rawRepresentation, priv)
  return OK
}

/// The 65 bytes of its public key (uncompressed, X9.63).
@_cdecl("ck_p256_public")
public func ck_p256_public(_ priv: UnsafePointer<UInt8>, _ pub: UnsafeMutablePointer<UInt8>) -> Int32 {
  guard let k = try? P256.KeyAgreement.PrivateKey(rawRepresentation: data(priv, 32)) else { return BAD_INPUT }
  put(k.publicKey.x963Representation, pub)
  return OK
}

/// HPKE (RFC 9180), base mode, one message: `out` is the 65 bytes of the encapsulated key, then the ciphertext,
/// `ptLen` + 16.
@_cdecl("ck_hpke_seal")
public func ck_hpke_seal(_ pub: UnsafePointer<UInt8>, _ pubLen: Int, _ info: UnsafePointer<UInt8>?, _ infoLen: Int,
                         _ aad: UnsafePointer<UInt8>?, _ aadLen: Int, _ pt: UnsafePointer<UInt8>?, _ ptLen: Int,
                         _ out: UnsafeMutablePointer<UInt8>) -> Int32 {
  guard let k = try? P256.KeyAgreement.PublicKey(x963Representation: data(pub, pubLen)),
        var sender = try? HPKE.Sender(recipientKey: k, ciphersuite: SUITE, info: data(info, infoLen)),
        let ct = try? sender.seal(data(pt, ptLen), authenticating: data(aad, aadLen)),
        sender.encapsulatedKey.count == 65, ct.count == ptLen + 16 else { return BAD_INPUT }
  put(sender.encapsulatedKey, out)
  put(ct, out + 65)
  return OK
}

private func open(_ suite: HPKE.Ciphersuite, _ priv: UnsafePointer<UInt8>, _ info: Data, _ aads: [Data], _ enc: Data,
                  _ cts: [Data]) -> (Int32, Data) {
  guard let k = try? P256.KeyAgreement.PrivateKey(rawRepresentation: data(priv, 32)) else { return (BAD_INPUT, Data()) }
  guard var r = try? HPKE.Recipient(privateKey: k, ciphersuite: suite, info: info, encapsulatedKey: enc) else { return (REFUSED, Data()) }
  var last = Data()
  for (aad, ct) in zip(aads, cts) {
    guard let pt = try? r.open(ct, authenticating: aad) else { return (REFUSED, Data()) }
    last = pt
  }
  return (OK, last)
}

/// Opens what `ck_hpke_seal` made: `out` is `n` - 65 - 16 bytes.
@_cdecl("ck_hpke_open")
public func ck_hpke_open(_ priv: UnsafePointer<UInt8>, _ info: UnsafePointer<UInt8>?, _ infoLen: Int,
                         _ aad: UnsafePointer<UInt8>?, _ aadLen: Int, _ sealed: UnsafePointer<UInt8>, _ n: Int,
                         _ out: UnsafeMutablePointer<UInt8>) -> Int32 {
  guard n >= 65 + 16 else { return REFUSED }
  let (status, pt) = open(SUITE, priv, data(info, infoLen), [data(aad, aadLen)], data(sealed, 65), [data(sealed + 65, n - 65)])
  if status == OK { put(pt, out) }
  return status
}

/// The same with the suite of RFC 9180's appendix A.3, for its vectors.
@_cdecl("ck_test_hpke_open_128")
public func ck_test_hpke_open_128(_ priv: UnsafePointer<UInt8>, _ info: UnsafePointer<UInt8>?, _ infoLen: Int,
                                  _ aad: UnsafePointer<UInt8>?, _ aadLen: Int, _ sealed: UnsafePointer<UInt8>, _ n: Int,
                                  _ out: UnsafeMutablePointer<UInt8>) -> Int32 {
  guard n >= 65 + 16 else { return REFUSED }
  let (status, pt) = open(TEST_SUITE, priv, data(info, infoLen), [data(aad, aadLen)], data(sealed, 65), [data(sealed + 65, n - 65)])
  if status == OK { put(pt, out) }
  return status
}

/// AES-256-GCM under a nonce of 12 bytes the caller answers for: `out` is the ciphertext, then 16 bytes of tag.
@_cdecl("ck_aes_seal")
public func ck_aes_seal(_ key: UnsafePointer<UInt8>, _ nonce: UnsafePointer<UInt8>, _ aad: UnsafePointer<UInt8>?, _ aadLen: Int,
                        _ pt: UnsafePointer<UInt8>?, _ ptLen: Int, _ out: UnsafeMutablePointer<UInt8>) -> Int32 {
  guard let n = try? AES.GCM.Nonce(data: data(nonce, 12)),
        let box = try? AES.GCM.seal(data(pt, ptLen), using: SymmetricKey(data: data(key, 32)), nonce: n, authenticating: data(aad, aadLen))
  else { return BAD_INPUT }
  box.ciphertext.copyBytes(to: out, count: ptLen)
  box.tag.copyBytes(to: out + ptLen, count: 16)
  return OK
}

@_cdecl("ck_aes_open")
public func ck_aes_open(_ key: UnsafePointer<UInt8>, _ nonce: UnsafePointer<UInt8>, _ aad: UnsafePointer<UInt8>?, _ aadLen: Int,
                        _ ct: UnsafePointer<UInt8>, _ n: Int, _ out: UnsafeMutablePointer<UInt8>) -> Int32 {
  guard n >= 16 else { return REFUSED }
  guard let iv = try? AES.GCM.Nonce(data: data(nonce, 12)),
        let box = try? AES.GCM.SealedBox(nonce: iv, ciphertext: data(ct, n - 16), tag: data(ct + (n - 16), 16)),
        let pt = try? AES.GCM.open(box, using: SymmetricKey(data: data(key, 32)), authenticating: data(aad, aadLen))
  else { return REFUSED }
  pt.copyBytes(to: out, count: n - 16)
  return OK
}

/// Raw deflate (RFC 1951), in and out: what the vault packs sealed lists with. `pack` != 0 packs. How many bytes were
/// written, or 0: it is not deflate, or `outLen` was too small.
@_cdecl("ck_deflate")
public func ck_deflate(_ pack: Int32, _ p: UnsafePointer<UInt8>?, _ n: Int, _ out: UnsafeMutablePointer<UInt8>, _ outLen: Int) -> Int {
  guard n > 0, outLen > 0, let p else { return 0 }
  let done = pack != 0 ? compression_encode_buffer(out, outLen, p, n, nil, COMPRESSION_ZLIB) : compression_decode_buffer(out, outLen, p, n, nil, COMPRESSION_ZLIB)
  // a buffer that was filled to its end may have been too small for the rest
  return done == outLen ? 0 : done
}
