import Mvault.Commands

/-! # Writing from the command: drafts, and which domains mail may be sent from

Nothing here sends. A draft waits in Drafts until the owner opens it in the app and sends it as their own (CLI-06). -/

namespace Mvault
open Lean Vault CryptoKit

structure Found where
  id : String
  version : Nat
  by' : String
  changed : Nat
  state : String
  draft : Option Draft

private def all (s : Server) (me : Session) : Ask (List Found) := do
  (← field (α := List Json) (← s.json "GET" "/api/drafts" me.credential) "drafts").mapM fun j => do
    let id ← field (α := String) j "id"
    return { id, version := ← field j "version", by' := ← field j "by", changed := ← field j "changed", state := ← field j "state"
             draft := openDraft me.ring id (← field j "epoch") (← bytesField j "sealed") }

/-- What a draft says may be quoted mail, so it is under `untrusted` like mail (CLI-11). -/
def drafts (s : Server) (o : Options) : Ask Json := do
  let me ← session s o
  let ds ← all s me
  return Json.mkObj [("ok", true), ("drafts", Json.arr (ds.map fun d => Json.mkObj <|
    [("id", Json.str d.id), ("version", toJson d.version), ("by", Json.str d.by'), ("changed", toJson d.changed), ("state", Json.str d.state)] ++ match d.draft with
      | some x => [("untrusted", Json.mkObj [("from", x.sender.text), ("to", x.to), ("cc", x.cc), ("bcc", x.bcc), ("subject", x.subject), ("text", (x.text.take 100000).toString), ("files", toJson (x.files.map (·.name)))])]
      | none => [("error", Json.str "could-not-be-opened")]).toArray)]

private def body (o : Options) : Ask (Option String) := do
  let text ← match o.written, o.values.lookup "--body" with
    | some t, _ => pure (some t)
    | none, none => pure none
    | none, some f => orElse (if f == "-" then do return some (← (← IO.getStdin).readToEnd) else do return some (← IO.FS.readFile f)) (fail "bad-request" "The file that --body names cannot be read as text.")
  if text.any (·.utf8ByteSize > MOST_TEXT) then fail "too-large" "The text of a message can be 512 KB."
  return text

private def line? (o : Options) (name : String) : Ask (Option String) := do
  match o.values.lookup name with
  | none => return none
  | some l => match people l with
    | .ok _ => return some l
    | .error p => fail "bad-request" s!"{name}: \"{p}\" is not an address."

/-- An answer to that message as the app begins one (SEND-01), and the owner's addresses it was for. -/
private def answering (s : Server) (me : Session) (id : String) (all : Bool) (sender : Option Mailbox) : Ask Draft := do
  if me.ring.isEmpty then fail "not-allowed" "To answer a message it has to be read first, and this assistant has no --read."
  let m ← message s me id
  let some b := ((m.part 0).bind String.fromUTF8?).bind (Json.parse · |>.toOption) | fail "damaged" "This message could not be opened."
  let some row := (← field (α := Array Json) (← s.json "POST" "/api/rows" me.credential (Json.mkObj [("ids", toJson [id])])) "items")[0]? | fail "unknown" "The vault has no such message."
  let some e := openEnvelope me.ring id (← field row "epoch") (← bytesField row "envelope") | fail "damaged" "This message could not be opened."
  let get {α} [FromJson α] (j : Json) (k : String) (d : α) : α := (j.getObjValAs? α k).toOption.getD d
  let box (j : Json) : Mailbox := ⟨get j "name" "", get j "address" ""⟩
  let boxes (k : String) : List Mailbox := (get e k ([] : List Json)).map box
  let date := (← (IO.Process.output { cmd := "/bin/date", args := #["-r", toString (get row "arrived" 0 / 1000), "+%-d %b %Y at %H:%M"] } : IO _)).stdout.trimAscii.toString
  let mine := get row "addresses" ([] : List String) ++ (sender.map (·.address)).toList
  let a : Answered := { id, sender := box (get e "from" Json.null), replyTo := boxes "replyTo", to := boxes "to", cc := boxes "cc", subject := get e "subject" "", messageId := get e "messageId" "",
                        references := get e "references" [], date, text := get b "text" "" }
  -- without one named the owner chooses in the app, unless it came to one address alone
  let from' := sender.getD (match get row "addresses" ([] : List String) with | [x] => ⟨"", x⟩ | _ => {address := ""})
  return reply a all (fun x => mine.any (sameAddress x)) from'

/-- Written again in the same words it is the same draft, and there is one (CLI-04): its id is made from them. -/
def draft (s : Server) (o : Options) (id : Option String) : Ask Json := do
  let (to, cc, text) := (← line? o "--to", ← line? o "--cc", ← body o)
  let sender ← (o.values.lookup "--from").mapM fun f => match mailboxOf f with | some m => pure m | none => fail "bad-request" "--from takes one address."
  let me ← session s o
  let was ← id.mapM fun i => do
    if me.ring.isEmpty then fail "not-allowed" "To change a draft it has to be read first, and this assistant has no --read."
    match (← all s me).find? (·.id == i) with
    | some { version, draft := some d, .. } => pure (version, d)
    | some _ => fail "damaged" "This draft could not be opened."
    | none => fail "unknown" "There is no such draft."
  let answers := o.values.lookup "--reply"
  if was.isSome && answers.isSome then fail "bad-request" "A draft is an answer from the start: write a new one."
  if was.isNone && ((to.isNone && answers.isNone) || text.isNone) then fail "bad-request" "Say whom it is for and what it says: --to WHO --body FILE."
  let (version, d) ← match was, answers with
    | some w, _ => pure w
    | none, none => pure (0, {})
    | none, some i => pure (0, ← answering s me i (o.flags.contains "--all") sender)
  -- what is said goes above what is quoted
  let text := if was.isNone && answers.isSome then text.map (· ++ d.text) else text
  if text.any (·.utf8ByteSize > MOST_TEXT) then fail "too-large" "The text of a message can be 512 KB, with what is quoted."
  let d := { d with to := to.getD d.to, cc := cc.getD d.cc, text := text.getD d.text, subject := (o.values.lookup "--subject").getD d.subject, sender := sender.getD d.sender }
  let e ← s.json "GET" "/api/epoch" me.credential
  let epoch ← field (α := Nat) e "epoch"
  let id := id.getD (hexOf ((sha256 (me.credential ++ (toJson d).compress.toUTF8)).extract 0 16))
  let some sealed ← (sealDraft epoch ⟨← bytesField e "public"⟩ id d : IO _) | fail "damaged" "The draft could not be sealed."
  let put : Ask Json := s.json "POST" "/api/drafts" me.credential (Json.mkObj [("id", id), ("was", version), ("epoch", epoch), ("sealed", toBase64 sealed)])
  let done (v : Nat) := Json.mkObj [("ok", true), ("draft", Json.str id), ("version", toJson v)]
  try
    return done (← field (← put) "version")
  catch f =>
    -- the same words were written before: that one it is
    if f.code == "changed" && was.isNone then return done 1 else throw f

def undraft (s : Server) (o : Options) (id : String) : Ask Json := do
  let me ← session s o
  let some d := (← all s me).find? (·.id == id) | fail "unknown" "There is no such draft."
  discard <| s.json "POST" "/api/drafts/drop" me.credential (Json.mkObj [("id", id), ("was", d.version)])
  return Json.mkObj [("ok", true), ("deleted", id)]

def did (s : Server) (o : Options) (name : String) : Ask Json := do
  let me ← session s o
  let some h := (← holders s me.credential).2.find? fun h => h.kind == "assistant" && (h.name == name || h.id == name) | fail "unknown" "There is no such assistant. `mvault devices` lists them."
  let j ← s.json "GET" s!"/api/did?who={h.id}" me.credential
  -- what it asked to read, opened here: its words are sealed at the vault (CLI-26)
  let mut asked := #[]
  -- whose message a query names, opened here; at most fifty of them are looked up
  let mut looked := 0
  for a in (j.getObjValAs? (List Json) "asked").toOption.getD [] do
    let opened := do
      let id ← (a.getObjValAs? String "id").toOption
      Ask.openRequest me.ring id (← (a.getObjValAs? Nat "epoch").toOption) (← ofBase64? (← (a.getObjValAs? String "sealed").toOption))
    let words ← match opened with
      | some r => do
        let names := (r.queries.filter (·.message?.isSome)).length
        let abouts ← if names > 0 && looked + names ≤ 50 then Ask.abouts s me r else pure []
        looked := looked + names
        pure ([("why", Json.str r.why), ("queries", toJson (r.queries.map (·.inWords)))] ++ (if abouts.all (·.isEmpty) then [] else [("untrusted", Json.mkObj [("about", toJson abouts)])]))
      | none => pure [("error", Json.str "could-not-be-opened")]
    asked := asked.push (Json.mkObj <| (["id", "at", "state", "by", "verdict"].filterMap fun k => (a.getObjVal? k).toOption.map (k, ·)) ++ words)
  return j.setObjVal! "asked" (Json.arr asked)

/-! ## Sending

Cloudflare can keep a week of the full text of what is sent from a domain ("Email preview"). For a vault whose stores hold
nothing readable that undoes the point, so a domain can send only after that is off (SEAL-09). -/

def CLOUDFLARE : String := "https://api.cloudflare.com/client/v4"

private def cloudflare (token method path : String) (body : Option Json := none) : Ask Json := do
  -- a test on this Mac has a stand-in; anything else goes to Cloudflare alone
  let base := match ← (IO.getEnv "MAILVAULT_CLOUDFLARE" : IO _) with | some t => if t.startsWith "http://localhost:" then t else CLOUDFLARE | none => CLOUDFLARE
  let (status, got) ← orElse (Mac.http method (base ++ path) #["authorization", "Bearer " ++ token, "content-type", "application/json"] ((body.map (·.compress.toUTF8)).getD .empty))
    (fail "no-connection" "Cloudflare did not answer.")
  if status == 401 || status == 403 then fail "cloudflare" "Cloudflare does not take this token for that. It needs, for the domain's zone: Zone, Read; and Email Sending, Edit."
  match (String.fromUTF8? got).bind (Json.parse · |>.toOption) with
  | some j => if status == 200 && (j.getObjValAs? Bool "success").toOption == some true then field j "result" else fail "cloudflare" "Cloudflare refused that."
  | none => fail "cloudflare" "Cloudflare answered in a form this version does not know."

/-- Each domain as it is at Cloudflare: its Email Sending set up, and "Email preview" off; turned off with the token. -/
private def previewOff (token domain : String) : Ask Unit := do
  -- the zone is the domain, or one it is under
  let labels := domain.splitOn "."
  let names := (List.range (labels.length - 1)).map fun i => ".".intercalate (labels.drop i)
  let mut zone : Option String := none
  for n in names do
    if zone.isNone then zone := ((← cloudflare token "GET" s!"/zones?name={n}").getArr?.toOption.getD #[])[0]?.bind fun z => (z.getObjValAs? String "id").toOption
  let some z := zone | fail "cloudflare" s!"This token sees no zone for {domain}."
  let path := s!"/zones/{z}/email/sending/subdomains"
  let here (j : Json) : Array Json := (j.getArr?.toOption.getD #[]).filter fun x => ((x.getObjValAs? String "name").toOption.getD "").toLower == domain
  let some it := (here (← cloudflare token "GET" path))[0]? | fail "cloudflare" s!"{domain} is not set up for Email Sending at Cloudflare. Do that first: Email, Email Sending, Onboard a domain."
  let on (x : Json) : Bool := (x.getObjValAs? Bool "preview_enabled").toOption == some true
  if on it then discard <| cloudflare token "PATCH" s!"{path}/{← field (α := String) it "id"}" (some (Json.mkObj [("preview_enabled", false)]))
  -- what it says now, and not what was asked
  let now := here (← cloudflare token "GET" path)
  if now.isEmpty || now.any on then fail "cloudflare" s!"Cloudflare still keeps the text of {domain}. Nothing was changed."

/-- Mail may be sent from these domains, one unlocking for all: first every one is seen to keep no text at Cloudflare. -/
def sending (s : Server) (o : Options) (domains : List String) : Ask Json := do
  let domains := domains.map String.toLower
  if let some d := domains.find? (fun d => !isAddress ("a@" ++ d)) then fail "bad-request" s!"{d} is not a domain. Name domains of yours, such as example.com."
  let me ← session s o
  let say (domain : String) (on : Bool) : Ask Json := s.json "POST" "/api/senders" me.credential (Json.mkObj [("domain", domain), ("sends", on)])
  if o.flags.contains "--off" then
    for d in domains do discard <| say d false
    return Json.mkObj [("ok", true), ("domains", toJson domains), ("sends", false)]
  let which := ", ".intercalate domains
  tell s!"Cloudflare sends the mail of {which}. It keeps the sender, the recipients and the subject of each message for about 30 days: that cannot be turned off.
It can also keep the whole text for a week (\"Email preview\"). The vault sends nothing until that is off."
  -- the owner says it is off, by running this so: Turn on sending.command, after Email preview was seen to be off
  unless o.flags.contains "--preview-off" do
    let token := (← ask o "A Cloudflare API token, used now and not kept, to turn it off (Return: you turned it off yourself): ").trimAscii.toString
    -- no token is a yes: that answer belongs to the next question, and is taken as it
    if token.isEmpty || ["yes", "y"].contains token.toLower then
      if !["yes", "y"].contains token.toLower then
        if !["yes", "y"].contains (← ask o s!"Under Email, Email Sending, Settings: is Email preview off for {which}? Type yes: ").trimAscii.toString.toLower then fail "declined" "Nothing was changed."
    else
      for d in domains do previewOff token d
  for d in domains do discard <| say d true
  return Json.mkObj [("ok", true), ("domains", toJson domains), ("sends", true), ("preview", "off")]

end Mvault
