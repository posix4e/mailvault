import Vault.Access
import Vault.Form

/-! # The owner's sign-in in the app: `Vault/Access.lean`, coming back to an address that is this app's alone -/

namespace MV.Access
export Vault.Access (Http Tokens Tokens.stale Pending finish renew current)
export Vault.Form (url64 encode form decode query)

/-- The page the browser comes back to. Apple hands that address to this app and to no other (`Project.lean`). -/
def CALLBACK_HOST : String := "app.example.com"
def CALLBACK_PATH : String := "/oauth/callback"
def REDIRECT : String := s!"https://{CALLBACK_HOST}{CALLBACK_PATH}"

def start (http : Http) (origin : String) : IO Pending := Vault.Access.start http origin REDIRECT

end MV.Access
