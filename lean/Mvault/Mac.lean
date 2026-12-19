import Vault

/-! # What the command has from the Mac: native/mac.m -/

namespace Mvault.Mac
open Vault

@[extern "mvault_http"] private opaque httpRaw (method url : @& String) (headers : @& Array String) (body : @& ByteArray) : IO ByteArray
@[extern "mvault_read_secret"] private opaque readSecretRaw (prompt : @& String) : IO String
@[extern "mvault_keychain_put"] opaque keychainPut (service account : @& String) (value : @& ByteArray) : IO Unit
@[extern "mvault_keychain_get"] private opaque keychainGetRaw (service account : @& String) : IO ByteArray
@[extern "mvault_keychain_delete"] opaque keychainDelete (service account : @& String) : IO Unit

def http (method url : String) (headers : Array String) (body : ByteArray) : IO (Nat × ByteArray) := do
  let b ← httpRaw method url headers body
  return ((b.get! 0).toNat * 256 + (b.get! 1).toNat, b.extract 2 b.size)

def keychainGet (service account : String) : IO (Option ByteArray) := do
  let b ← keychainGetRaw service account
  return if b.isEmpty then none else some b

/-- Typed without being shown. With `stdin`, a line of standard input instead, for a script of the owner's. -/
def readSecret (stdin : Bool) (prompt : String) : IO String := do
  if stdin then
    IO.eprint prompt
    let line ← (← IO.getStdin).getLine
    if line.isEmpty then throw (IO.userError "nothing more on standard input")
    return (line.dropEndWhile fun c => c == '\n' || c == '\r').toString
  readSecretRaw prompt

end Mvault.Mac
