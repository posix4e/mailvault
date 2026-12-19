import CryptoKitVectors
import Vault
import Mvault.Commands

/-! What can be checked without a vault: the published vectors, and this library's own texts. -/

namespace Mvault
open Vault CryptoKit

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
  IO.println (if bad == 0 then "selftest: all hold" else s!"selftest: {bad} FAILED")
  return if bad == 0 then 0 else 1

end Mvault
