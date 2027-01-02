import Vault.Search
import Vault.Write

/-! # What an assistant asks to read or to have done, and what a device answers (CLI-19 to CLI-28, CLI-31, CLI-32)

An assistant made with `ask` holds no key. It seals a request, one query or a described batch, to the vault's newest key,
which only the owner's devices open. A device that the owner allows it on runs the queries here, and seals the answer to
that assistant's own key. The vault carries both and reads neither (docs/VAULT.md, "Asking").

A request may also ask for something to be done: one message marked, a mark taken back, a draft written. Nothing is done
until the owner allows it, and then by their device, as theirs (CLI-31). No request sends.

What mail says is under `untrusted` in every answer, as everywhere (CLI-11): the shapes here are the ones `mvault list`,
`search` and `show` give, which use these functions too (SRCH-10). -/

namespace Vault.Ask
open Lean CryptoKit Vault

def MOST_QUERIES : Nat := 20
def MOST_WHY : Nat := 1000
def MOST_LINE : Nat := 500
/-- How many messages one query brings, and how many of them with their text. -/
def MOST_FOUND : Nat := 100
def MOST_TEXTS : Nat := 10
/-- Of one message's text in an answer, in characters (SPEC, Limits). -/
def TEXT_LIMIT : Nat := 100000
/-- At most this much of an attachment in one answer. -/
def CHUNK : Nat := 256 * 1024
/-- A whole answer, before it is sealed. What does not fit says so in its own place. -/
def MOST_ANSWER : Nat := 4 * 1024 * 1024
/-- How long an allowed request may run on the device, in milliseconds: well inside the two minutes after which the
vault takes no answer, so that what was found by then still reaches the assistant (CLI-28). -/
def RUN : Nat := 75000

inductive Query where
  /-- The newest in the Inbox. `text`: each with what it says. -/
  | list (limit : Nat) (text : Bool)
  /-- A search, written as in the app. -/
  | search (line : String) (limit : Nat) (text : Bool)
  | «open» (id : String)
  | attachment (id : String) (part offset : Nat)
  | drafts
  /-- One message marked: `what` is one of `MARKS`. `until'`: for `snooze`, and for a `keep` that ends; milliseconds. -/
  | mark (what id : String) (until' : Option Nat)
  /-- What an earlier `mark` did, taken back: by the operation its answer named. -/
  | undo (operation : String)
  /-- A draft written, which the owner sends or not (CLI-06). `reply`: an answer to that message, begun as the app begins
  one, with `text` above what it quotes; `all`: to everyone it was for. -/
  | draft (to cc subject text : String) (reply : Option String) (all : Bool)
  deriving Repr, BEq, Inhabited

/-- The marks a request may ask for, each with how the owner reads it. None expires, blocks or reports (CLI-06). -/
def MARKS : List (String × String) :=
  [("done", "Mark one message done"), ("undone", "Take one message's done back"), ("toread", "Mark one message to read"), ("untoread", "Take one message's to read back"),
   ("snooze", "Snooze one message"), ("unsnooze", "Take one message's snooze back"), ("keep", "Keep one message"), ("unkeep", "Take one message's keep back")]

/-- Whether it asks for something to be done, and not only read. -/
def Query.changes : Query → Bool
  | .mark .. | .undo .. | .draft .. => true
  | _ => false

structure Request where
  /-- What the assistant says it is doing, and why. A batch must say (CLI-21). -/
  why : String := ""
  queries : List Query
  deriving Repr, BEq, Inhabited

def isId (id : String) : Bool := id.length == 32 && id.all fun c => c.isDigit || ('a' ≤ c && c ≤ 'f')

def Query.toJson : Query → Json
  | .list n t => Json.mkObj [("kind", "list"), ("limit", n), ("text", t)]
  | .search l n t => Json.mkObj [("kind", "search"), ("line", l), ("limit", n), ("text", t)]
  | .open id => Json.mkObj [("kind", "open"), ("id", id)]
  | .attachment id p o => Json.mkObj [("kind", "attachment"), ("id", id), ("part", p), ("offset", o)]
  | .drafts => Json.mkObj [("kind", "drafts")]
  | .mark w id u => Json.mkObj ([("kind", Json.str "mark"), ("what", Json.str w), ("id", Json.str id)] ++ (u.map fun t => ("until", Lean.toJson t)).toList)
  | .undo op => Json.mkObj [("kind", "undo"), ("operation", op)]
  | .draft to cc subject text reply all => Json.mkObj ([("kind", Json.str "draft"), ("to", Json.str to), ("cc", Json.str cc), ("subject", Json.str subject), ("body", Json.str text)] ++
      (reply.map fun r => ("reply", Json.str r)).toList ++ (if all then [("all", Json.bool true)] else []))

def Request.toJson (r : Request) : Json := Json.mkObj [("why", r.why), ("queries", Json.arr (r.queries.map Query.toJson).toArray)]

/-- A name written wrong is refused, not passed over: `lines` would search for nothing. -/
private def only (j : Json) (names : List String) : Except String Unit :=
  match (j.getObj?.toOption.map (·.toList)).getD [] |>.find? fun (k, _) => !names.contains k with
  | some (k, _) => .error s!"A query of this kind takes no `{k}`."
  | none => .ok ()

private def natOr (j : Json) (k : String) (or' : Nat) : Except String Nat := match j.getObjVal? k with
  | .error _ | .ok .null => .ok or'
  | .ok v => match v.getNat? with | .ok n => .ok n | .error _ => .error s!"`{k}` takes a whole number."

private def boolOr (j : Json) (k : String) : Except String Bool := match j.getObjVal? k with
  | .error _ | .ok .null => .ok false
  | .ok (.bool b) => .ok b
  | _ => .error s!"`{k}` is true or false."

private def str (j : Json) (k : String) : Except String String := match j.getObjVal? k with
  | .ok (.str s) => .ok s
  | _ => .error s!"Give `{k}`."

def Query.ofJson (j : Json) : Except String Query := do
  match (j.getObjValAs? String "kind").toOption with
  | some "list" => only j ["kind", "limit", "text"]; return .list (← natOr j "limit" 20) (← boolOr j "text")
  | some "search" => only j ["kind", "line", "limit", "text"]; return .search (← str j "line") (← natOr j "limit" 20) (← boolOr j "text")
  | some "open" => only j ["kind", "id"]; return .open (← str j "id")
  | some "attachment" => only j ["kind", "id", "part", "offset"]; return .attachment (← str j "id") (← natOr j "part" 0) (← natOr j "offset" 0)
  | some "drafts" => only j ["kind"]; return .drafts
  | some "mark" =>
    only j ["kind", "what", "id", "until"]
    let until' ← match j.getObjVal? "until" with
      | .error _ | .ok .null => pure none
      | .ok v => match v.getNat? with | .ok n => pure (some n) | .error _ => .error "`until` takes a time in milliseconds since 1970."
    return .mark (← str j "what") (← str j "id") until'
  | some "undo" => only j ["kind", "operation"]; return .undo (← str j "operation")
  | some "draft" =>
    only j ["kind", "to", "cc", "subject", "body", "reply", "all"]
    let or' (k : String) : Except String String := match j.getObjVal? k with
      | .error _ | .ok .null => .ok ""
      | .ok (.str v) => .ok v
      | _ => .error s!"`{k}` takes text."
    let reply ← match j.getObjVal? "reply" with
      | .error _ | .ok .null => pure none
      | .ok (.str v) => pure (some v)
      | _ => .error "`reply` takes a message's id."
    return .draft (← or' "to") (← or' "cc") (← or' "subject") (← str j "body") reply (← boolOr j "all")
  | _ => .error "A query's `kind` is list, search, open, attachment or drafts; or, to have something done, mark, undo or draft."

def Request.ofJson (j : Json) : Except String Request := do
  let why ← match j.getObjVal? "why" with
    | .error _ | .ok .null => pure ""
    | .ok (.str s) => pure s
    | _ => .error "`why` takes text."
  let some qs := (j.getObjValAs? (Array Json) "queries").toOption | .error "Give `queries`, a list."
  return { why, queries := ← qs.toList.mapM Query.ofJson }

/-- What is wrong with one query, in words for whoever wrote it. -/
def Query.wrong : Query → Option String
  | .list n t => if n == 0 || n > MOST_FOUND then some s!"`limit` is from 1 to {MOST_FOUND}." else if t && n > MOST_TEXTS then some s!"With `text`, `limit` is at most {MOST_TEXTS}." else none
  | .search l n t =>
    if l.trimAscii.toString.isEmpty then some "Say what to look for." else if l.length > MOST_LINE then some s!"A search is at most {MOST_LINE} characters."
    else if n == 0 || n > MOST_FOUND then some s!"`limit` is from 1 to {MOST_FOUND}." else if t && n > MOST_TEXTS then some s!"With `text`, `limit` is at most {MOST_TEXTS}." else none
  | .open id => if isId id then none else some "A message's id is 32 digits and letters a to f."
  | .attachment id p _ => if !isId id then some "A message's id is 32 digits and letters a to f." else if p == 0 then some "`part` is the attachment's number, from 1." else none
  | .drafts => none
  | .mark w id u =>
    if (MARKS.lookup w).isNone then some ("`what` is one of: " ++ ", ".intercalate (MARKS.map (·.1)) ++ ".")
    else if !isId id then some "A message's id is 32 digits and letters a to f."
    else if w == "snooze" && u.isNone then some "Say until when: `until`, in milliseconds since 1970."
    else if w != "snooze" && w != "keep" && u.isSome then some s!"`{w}` takes no `until`."
    else none
  | .undo op => if isId op then none else some "An operation is named as the answer to the mark that made it named it."
  | .draft to cc _ text reply all =>
    if text.trimAscii.toString.isEmpty then some "Say what the draft says: `body`."
    else if text.utf8ByteSize > MOST_TEXT then some "The text of a message can be 512 KB."
    else if reply.any (!isId ·) then some "A message's id is 32 digits and letters a to f."
    else if reply.isNone && to.trimAscii.toString.isEmpty then some "Say whom the draft is for: `to`, or `reply` with the message it answers."
    else if all && reply.isNone then some "`all` goes with `reply`."
    else match people to, people cc with
      | .error p, _ | _, .error p => some s!"\"{p}\" is not an address."
      | .ok _, .ok _ => none

/-- Whether it says what it is doing and why. -/
def Request.described (r : Request) : Bool := !r.why.trimAscii.toString.isEmpty

/-- Whether anything in it would be done, and not only read (CLI-32). -/
def Request.changes (r : Request) : Bool := r.queries.any (·.changes)

/-- What is wrong with a request, or `none`. `mvault` refuses it before it is sent, and a device before it is shown. -/
def Request.wrong (r : Request) : Option String :=
  if r.queries.isEmpty then some "Ask for something: one query at least."
  else if r.queries.length > MOST_QUERIES then some s!"At most {MOST_QUERIES} queries in one request."
  else if r.queries.length > 1 && !r.described then some "A batch says what it is doing and why: give `why`. The owner reads it before allowing anything."
  else if r.changes && !r.described then some "A request that would do something says what it is doing and why: give `why`. The owner reads it before allowing anything."
  else if r.why.length > MOST_WHY then some s!"`why` is at most {MOST_WHY} characters."
  else r.queries.findSome? Query.wrong

/-- What the vault is told of a request, in clear. A device holds the opened request to this: one that says other than
what it is was not made by `mvault`, and is not shown (CLI-21). -/
def Request.agrees (r : Request) (queries : Nat) (described : Bool) : Bool := r.wrong.isNone && r.queries.length == queries && r.described == described

private def short (id : String) : String := (id.take 8).toString ++ "…"

/-- A time as a request's words give it where no clock of the owner's is at hand: the day and the hour, in UTC.
(The days: Howard Hinnant's `civil_from_days`.) -/
def utc (t : Nat) : String :=
  let days : Int := (t / 86400000 : Nat)
  let z := days + 719468
  let era := z.fdiv 146097
  let doe := z - era * 146097
  let yoe := (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let doy := doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp := (5 * doy + 2) / 153
  let d := doy - (153 * mp + 2) / 5 + 1
  let m := if mp < 10 then mp + 3 else mp - 9
  let y := yoe + era * 400 + (if m ≤ 2 then 1 else 0)
  let two (n : Int) : String := if n < 10 then s!"0{n}" else s!"{n}"
  let mins := (t % 86400000) / 60000
  s!"{y}-{two m}-{two d} {two (mins / 60 : Nat)}:{two (mins % 60 : Nat)} UTC"

/-- One query as the owner reads it before allowing it (CLI-22). Nothing of it is left out but a draft's text, which
waits in Drafts for the owner to read, and is said by its length. `dated`: a time on the owner's clock. -/
def Query.inWords (q : Query) (dated : Nat → String := utc) : String := match q with
  | .list n t => s!"The newest {n} in the Inbox" ++ (if t then ", with their text" else "")
  | .search l n t => s!"Search: {l}, up to {n}" ++ (if t then ", with their text" else "")
  | .open id => s!"Read one message ({short id})"
  | .attachment id p o => s!"Attachment {p} of one message ({short id})" ++ (if o > 0 then s!", from byte {o}" else "")
  | .drafts => "The drafts, with their text"
  | .mark w id u => s!"{(MARKS.lookup w).getD w} ({short id})" ++ (match u with | some t => s!", until {dated t}" | none => if w == "keep" then ", for ever" else "")
  | .undo op => s!"Take back what it did before ({short op})"
  | .draft to cc subject text reply all =>
    (match reply with
      | some id => s!"Write a draft that answers one message ({short id})" ++ (if all then ", to everyone it was for" else "") ++ (if to.isEmpty then "" else s!", to {to}")
      | none => s!"Write a draft to {to}" ++ (if subject.isEmpty then "" else s!": {subject}")) ++
    (if cc.isEmpty then "" else s!", copied to {cc}") ++ s!" ({text.length} characters; it waits in Drafts, and only you send it)"

/-- The message a query names, if it names one. -/
def Query.message? : Query → Option String
  | .open id => some id
  | .attachment id _ _ => some id
  | .mark _ id _ => some id
  | .draft _ _ _ _ (some id) _ => some id
  | _ => none

def NOT_FOUND : String := "This device cannot find or open that message."

/-! ## Sealed -/

private def info : ByteArray := "MailVault 3".toUTF8

/-- By the assistant, to the vault's newest key: only the owner's devices open it. -/
def sealRequest (epoch : Nat) (to : PublicKey) (id : String) (r : Request) : IO (Option ByteArray) :=
  to.seal info s!"ask\n{id}\n{epoch}".toUTF8 r.toJson.compress.toUTF8

def openRequest (ring : Ring) (id : String) (epoch : Nat) (sealed : ByteArray) : Option Request := do
  let plain ← (← ring.at epoch).key.open info s!"ask\n{id}\n{epoch}".toUTF8 sealed
  (Request.ofJson (← (Json.parse (← String.fromUTF8? plain)).toOption)).toOption

/-- By the device that ran it, to the assistant that asked and nobody else. Bound to the request, so an answer cannot
be given for another. -/
def sealAnswer (to : PublicKey) (id who : String) (answer : Json) : IO (Option ByteArray) :=
  to.seal info s!"answer\n{id}\n{who}".toUTF8 answer.compress.toUTF8

def openAnswer (key : PrivateKey) (id who : String) (sealed : ByteArray) : Option Json := do
  (Json.parse (← String.fromUTF8? (← key.open info s!"answer\n{id}\n{who}".toUTF8 sealed))).toOption

/-! ## The answers

Each as the command of the same name gives it. -/

private def nat (j : Json) (n : String) : Option Nat := (j.getObjValAs? Nat n).toOption

/-- What came from outside is under `untrusted` and nowhere else (CLI-11). -/
def itemJson (i : Item) (more : List (String × Json) := []) : Json :=
  let facts := ["arrived", "expires", "done", "snooze", "toread", "junk", "kept", "addresses"].filterMap fun k => ((i.json.getObjVal? k).toOption.map (k, ·))
  Json.mkObj ([("id", Json.str i.id)] ++ facts ++ (match i.envelope with
    | some e => [("untrusted", Json.mkObj (["from", "subject", "preview", "attachments"].filterMap fun k => (e.getObjVal? k).toOption.map (k, ·)))]
    | none => [("error", "could-not-be-opened")]) ++ more)

/-- The Inbox among the vault's newest, as a list shows it now. -/
def inboxOf (all : Array Item) (now : Nat) : Array Item :=
  all.filter fun i =>
    ((i.json.getObjValAs? String "folder").toOption == some "in" || (i.json.getObjValAs? Bool "returned").toOption == some true) && (i.json.getObjValAs? Bool "boxed").toOption != some true && (nat i.json "done").isNone && (nat i.json "snooze").all (· ≤ now)
      && (i.json.getObjValAs? String "junk").toOption.isNone && (nat i.json "expires").all (· > now)

/-- One opened message: who, when, its text, and a numbered list of its attachments. -/
def shown (id : String) (m : Opened) : Ask Json := do
  let some body := ((m.part 0).bind String.fromUTF8?).bind (Json.parse · |>.toOption) | fail "damaged" "This message could not be opened. The others are not touched."
  let text := (body.getObjValAs? String "text").toOption.getD ""
  let header (n : String) := ((body.getObjValAs? (Array (Array String)) "headers").toOption.getD #[]).findSome? fun h => if h.getD 0 "" == n then h[1]? else none
  let parts := (m.parts.extract 1 (m.parts.size - 1)).mapIdx fun i p => Json.mkObj [("part", toJson (i + 1)), ("name", p.name), ("type", p.type), ("bytes", p.bytes)]
  return Json.mkObj [("ok", true), ("id", id), ("cut", Json.bool (text.length > TEXT_LIMIT)), ("untrusted", Json.mkObj
    [("from", toJson (header "from")), ("to", toJson (header "to")), ("date", toJson (header "date")), ("subject", toJson (header "subject")),
     ("text", (text.take TEXT_LIMIT).toString), ("attachments", Json.arr parts)])]

/-- The text of one that was found, beside what the list says of it; or why there is none. -/
private def withText (s : Server) (me : Session) (i : Item) : Ask Json := do
  let m ← try shown i.id (← opening s me i.id) catch f => pure (Json.mkObj [("ok", false), ("error", f.code)])
  return itemJson i [("message", m)]

def listed (s : Server) (me : Session) (now n : Nat) (text : Bool := false) : Ask Json := do
  let all ← newest s me
  let inbox := inboxOf all now
  let items ← (inbox.extract 0 n).mapM fun i => if text then withText s me i else pure (itemJson i)
  return Json.mkObj [("ok", true), ("messages", Json.arr items),
    -- The vault gives its newest 500: older mail may be in the Inbox too, and the answer says so.
    ("incomplete", Json.bool (inbox.size > n || all.size ≥ 500))]

/-- The same search as the app's (SRCH-10). -/
def found (s : Server) (me : Session) (zone : Int) (line : String) (now n : Nat) (text : Bool := false) (shelf : Shelf := {}) (told : Progress → IO Bool := fun _ => pure true) : Ask Json := do
  let q := Vault.parse zone line
  if q.isEmpty then fail "bad-request" "Say what to look for."
  let p ← Vault.search s me q now n shelf told
  let items ← (p.items.extract 0 n).mapM fun i => do
    let id ← field (α := String) i "id"
    let item : Item := { id, json := i, envelope := openEnvelope me.ring id (← field i "epoch") (← bytesField i "envelope") }
    if text then withText s me item else pure (itemJson item)
  -- it says how far it looked, and never that there is nothing while there is more to look through (SRCH-06)
  return Json.mkObj ([("ok", Json.bool true), ("messages", Json.arr items), ("incomplete", Json.bool (!p.whole || p.items.size > n)), ("looked", toJson p.looked), ("of", toJson p.total)] ++
    (p.oldest.map fun t => ("lookedBackTo", toJson t)).toList)

/-- One attachment: as text if it is a short text file, else as base64, a chunk at a time. -/
def attached (s : Server) (me : Session) (id : String) (n start : Nat) : Ask Json := do
  let m ← opening s me id
  -- the first part is the message's text, and the last the message as it came
  let some p := (if n ≥ 1 && n + 1 < m.parts.size then m.parts[n]? else none) | fail "unknown" "This message has no such attachment."
  let bytes ← partOf s me id m n
  if start > bytes.size then fail "bad-request" "It is not that long."
  let stop := min bytes.size (start + CHUNK)
  let words := if start == 0 && stop == bytes.size && p.type.startsWith "text/" then String.fromUTF8? bytes else none
  return Json.mkObj ([("ok", Json.bool true), ("part", toJson n), ("bytes", toJson bytes.size), ("offset", toJson start)] ++
    (if stop < bytes.size then [("next", toJson stop)] else []) ++
    [("untrusted", Json.mkObj ([("name", Json.str p.name), ("type", Json.str p.type)] ++ [match words with | some w => ("text", Json.str w) | none => ("base64", Json.str (toBase64 (bytes.extract start stop)))]))])

/-- What is written and not sent, whoever wrote it. What a draft says may be quoted mail, so it is under `untrusted`. -/
def drafted (s : Server) (me : Session) : Ask Json := do
  let ds ← (← field (α := List Json) (← s.json "GET" "/api/drafts" me.credential) "drafts").mapM fun j => do
    let id ← field (α := String) j "id"
    let d := openDraft me.ring id (← field j "epoch") (← bytesField j "sealed")
    return Json.mkObj <| [("id", Json.str id), ("version", ← field (α := Json) j "version"), ("by", ← field (α := Json) j "by"), ("changed", ← field (α := Json) j "changed"), ("state", ← field (α := Json) j "state")] ++ match d with
      | some x => [("untrusted", Json.mkObj [("from", x.sender.text), ("to", x.to), ("cc", x.cc), ("bcc", x.bcc), ("subject", x.subject), ("text", (x.text.take TEXT_LIMIT).toString), ("files", toJson (x.files.map (·.name)))])]
      | none => [("error", Json.str "could-not-be-opened")]
  return Json.mkObj [("ok", true), ("drafts", Json.arr ds.toArray)]

/-- One mark, or one taken back, made as the owner's own: the vault counts it as this device's (CLI-31). -/
def marked (s : Server) (me : Session) (act : List (String × Json)) : Ask Json := do
  let op := hexOf (← (random 16 : IO _))
  let j ← s.json "POST" "/api/ops" me.credential (Json.mkObj [("op", op), ("do", Json.mkObj act)])
  return Json.mkObj [("ok", true), ("operation", op), ("changed", ← field (α := Json) j "changed"), ("skipped", ← field (α := Json) j "skipped")]

/-- A draft written for the owner to send or not. An answer is begun as the app begins one (SEND-01): from the address
the message came to if that is one alone, else the owner chooses. Written again in the same request it is the same
draft: its id is made from `tag` and its words. -/
def written (s : Server) (me : Session) (tag : String) (dated : Nat → String) (to cc subject text : String) (answers : Option String) (all : Bool) : Ask Json := do
  let began : Draft ← match answers with
    | none => pure {}
    | some id => do
      let m ← opening s me id
      let some b := ((m.part 0).bind String.fromUTF8?).bind (Json.parse · |>.toOption) | fail "damaged" "This message could not be opened."
      let some row := (← field (α := Array Json) (← s.json "POST" "/api/rows" me.credential (Json.mkObj [("ids", toJson [id])])) "items")[0]? | fail "unknown" "The vault has no such message."
      let some e := openEnvelope me.ring id (← field row "epoch") (← bytesField row "envelope") | fail "damaged" "This message could not be opened."
      let get {α} [FromJson α] (j : Json) (k : String) (d : α) : α := (j.getObjValAs? α k).toOption.getD d
      let box (j : Json) : Mailbox := ⟨get j "name" "", get j "address" ""⟩
      let boxes (k : String) : List Mailbox := (get e k ([] : List Json)).map box
      let mine := get row "addresses" ([] : List String)
      let a : Answered := { id, sender := box (get e "from" Json.null), replyTo := boxes "replyTo", to := boxes "to", cc := boxes "cc", subject := get e "subject" "", messageId := get e "messageId" "",
                            references := get e "references" [], date := dated (get row "arrived" 0), text := get b "text" "" }
      pure (reply a all (fun x => mine.any (sameAddress x)) (match mine with | [x] => ⟨"", x⟩ | _ => {address := ""}))
  -- what is said goes above what is quoted
  let d := { began with to := if to.isEmpty then began.to else to, cc := if cc.isEmpty then began.cc else cc, subject := if subject.isEmpty then began.subject else subject,
                        text := if answers.isSome then text ++ began.text else text }
  if d.text.utf8ByteSize > MOST_TEXT then fail "too-large" "The text of a message can be 512 KB, with what is quoted."
  let some e := me.ring.newest | fail "damaged" "This device has no key of the vault."
  let id := hexOf ((sha256 (tag ++ "\n" ++ (toJson d).compress).toUTF8).extract 0 16)
  let some sealed ← (sealDraft e.number e.key.publicKey id d : IO _) | fail "damaged" "The draft could not be sealed."
  let done (v : Nat) := Json.mkObj [("ok", true), ("draft", Json.str id), ("version", toJson v), ("advice", "It waits in Drafts. Only the owner sends it.")]
  try
    return done (← field (← s.json "POST" "/api/drafts" me.credential (Json.mkObj [("id", id), ("was", (0 : Nat)), ("epoch", e.number), ("sealed", toBase64 sealed)])) "version")
  catch f => if f.code == "changed" then return done 1 else throw f

def Query.run (s : Server) (me : Session) (zone : Int) (now : Nat) (shelf : Shelf) (told : Progress → IO Bool) (tag : String := "") (dated : Nat → String := utc) : Query → Ask Json
  | .list n t => listed s me now n t
  | .search l n t => found s me zone l now n t shelf told
  | .open id => do shown id (← opening s me id)
  | .attachment id p o => attached s me id p o
  | .drafts => drafted s me
  | .mark w id u => marked s me ([("act", Json.str w), ("ids", Lean.toJson [id])] ++ (if w == "keep" then [("until", Lean.toJson u)] else (u.map fun t => ("until", Lean.toJson t)).toList))
  | .undo op => marked s me [("act", "undo"), ("of", op)]
  | .draft to cc subject text reply all => written s me tag dated to cc subject text reply all

/-- Whose message a query names, and its subject, opened here for the owner to read beside the query before allowing
it (CLI-22); "" for a query that names none. These are mail's words: they are shown to the owner and to nobody else,
never to a model and never to the assistant. -/
def about (s : Server) (me : Session) (q : Query) : Ask String := do
  let some id := q.message? | return ""
  try
    let u := ((← shown id (← opening s me id)).getObjVal? "untrusted").toOption.getD .null
    let part (k missing : String) : String := match (u.getObjValAs? String k).toOption with
      | some v => if v.trimAscii.toString.isEmpty then missing else (v.take 120).toString
      | _ => missing
    return s!"From {part "from" "(nobody named)"}: {part "subject" "(no subject)"}"
  catch _ => return NOT_FOUND

/-- `about` for each query of a request, in order. A message named twice is opened once. -/
def abouts (s : Server) (me : Session) (r : Request) : Ask (List String) := do
  let mut known : List (String × String) := []
  let mut out := #[]
  for q in r.queries do
    match q.message? with
    | none => out := out.push ""
    | some id => match known.lookup id with
      | some a => out := out.push a
      | none =>
        let a ← about s me q
        known := (id, a) :: known
        out := out.push a
  return out.toList

/-- Every query of an allowed request, in order, each with its own answer or its own refusal: one that fails does not
take the others with it. The whole of it has `within` milliseconds: a search still running then stops and says
`incomplete`, as any search that did not look through everything does, and a query not yet begun is refused with
`timed-out` (CLI-28). `told` may stop a search sooner. The caller has checked `wrong`. -/
def answerOf (s : Server) (me : Session) (zone : Int) (now : Nat) (r : Request) (shelf : Shelf := {}) (told : Progress → IO Bool := fun _ => pure true) (within : Nat := RUN)
    (tag : String := "") (dated : Nat → String := utc) : Ask Json := do
  let end' := (← (IO.monoMsNow : IO _)) + within
  let inTime : IO Bool := do return (← IO.monoMsNow) < end'
  let mut out : Array Json := #[]
  let mut size := 0
  let mut nth := 0
  for q in r.queries do
    nth := nth + 1
    let one ← if !(← (inTime : IO _)) then
        pure (Json.mkObj [("ok", false), ("error", "timed-out"), ("advice", "The owner allowed this, and the time their device gives one request ran out before this query began. Ask for it again, by itself.")])
      else try q.run s me zone now shelf (fun p => do if ← inTime then told p else pure false) s!"{tag}\n{nth}" dated catch f => pure (Json.mkObj [("ok", false), ("error", f.code), ("advice", f.advice)])
    let n := one.compress.utf8ByteSize
    if size + n > MOST_ANSWER then
      out := out.push (Json.mkObj [("ok", false), ("error", "too-large"), ("advice", "This answer would not fit with the others. Ask for it by itself, or for less.")])
    else
      size := size + n
      out := out.push one
  return Json.mkObj [("ok", true), ("answers", Json.arr out)]

/-- One request that waits, opened: as the owner reads it before allowing it. -/
structure Waiting where
  id : String
  who : String
  name : String
  pub : PublicKey
  at' : Nat
  epoch : Nat
  /-- `none`: it does not open, or says other than the vault was told. It can only be denied (CLI-21). -/
  request : Option Request

/-- The requests that wait, the oldest first. `front`: this device is in use, and says so by asking (CLI-23); `some
false`: it no longer is. -/
def waiting (s : Server) (me : Session) (front : Option Bool := none) : Ask (List Waiting) := do
  let path := "/api/asks" ++ match front with | some true => "?front=1" | some false => "?front=0" | none => ""
  (← field (α := List Json) (← s.json "GET" path me.credential) "asks").mapM fun j => do
    let id ← field (α := String) j "id"
    let epoch ← field (α := Nat) j "epoch"
    let r := openRequest me.ring id epoch (← bytesField j "sealed")
    let agrees := r.filter fun r => r.agrees ((j.getObjValAs? Nat "queries").toOption.getD 0) ((j.getObjValAs? Bool "described").toOption.getD false)
    return { id, who := ← field j "who", name := ← field j "name", pub := ⟨← bytesField j "public"⟩, at' := ← field j "at", epoch, request := agrees }

/-- Allows a request, or denies it: the first device to say so is the one that counts (CLI-24). -/
def decide (s : Server) (me : Session) (id : String) (allow : Bool) (verdict : String := "none") : Ask Unit :=
  discard <| s.json "POST" "/api/asks/decide" me.credential (Json.mkObj [("id", id), ("allow", allow), ("verdict", verdict)])

/-- Runs an allowed request and sends its answer, sealed to the assistant that asked (CLI-25). -/
def fulfil (s : Server) (me : Session) (w : Waiting) (r : Request) (zone : Int) (now : Nat) (shelf : Shelf := {}) (within : Nat := RUN) (dated : Nat → String := utc) : Ask Unit := do
  let answer ← answerOf s me zone now r shelf (within := min within RUN) (tag := w.id) (dated := dated)
  let some sealed ← (sealAnswer w.pub w.id w.who answer : IO _) | fail "unavailable" "The answer could not be sealed."
  discard <| s.raw "POST" s!"/api/answers?id={w.id}" me.credential none #[] sealed

end Vault.Ask
