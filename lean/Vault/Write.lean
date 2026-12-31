import Vault.Mail

/-! # What the owner writes

Pure, and the same in the app and in `mvault draft`: the people on a line, a reply, a forward, and a draft as it is sealed
(SEND-03). The vault holds a draft without being able to read it; it sees a message only as it sends it. -/

namespace Vault
open Lean CryptoKit

structure Mailbox where
  name : String := ""
  address : String
  deriving FromJson, ToJson, Repr, BEq, Inhabited

/-- Letters, digits and what else an address may have: no blank, quote, bracket or comma, so nothing can end a header. -/
def isAddress (s : String) : Bool :=
  match s.splitOn "@" with
  | [l, d] =>
    let labels := d.splitOn "."
    !l.isEmpty && l.length ≤ 64 && s.length ≤ 254 && l.all (fun c => '!' ≤ c && c ≤ '~' && !"<>,;\"()[]\\".toList.contains c) &&
    labels.length ≥ 2 && labels.all fun x => !x.isEmpty && x.all (fun c => c.isAlphanum || c == '-') && !x.startsWith "-" && !x.endsWith "-"
  | _ => false

def domainOf (address : String) : String := ((address.splitOn "@").getLastD "").toLower
def sameAddress (a b : String) : Bool := a.toLower == b.toLower

/-! ## A line of people

Kept as it was typed: `Maya Lindqvist <maya@press.example>, "Novak, Jan" <jan@x.example>`. -/

/-- Cut at commas and semicolons that are not inside quotes. -/
def pieces (line : String) : List String :=
  let (out, now, _) := line.toList.foldl (init := (([] : List String), "", false)) fun (out, now, quoted) c =>
    if c == '"' then (out, now.push c, !quoted) else if (c == ',' || c == ';' || c == '\n') && !quoted then (now :: out, "", false) else (out, now.push c, quoted)
  (now :: out).reverse.map (·.trimAscii.toString)

def mailboxOf (piece : String) : Option Mailbox :=
  let trim (s : String) : String := s.trimAscii.toString
  match piece.splitOn "<" with
  | [a] => if isAddress (trim a) then some { address := trim a } else none
  | parts =>
    let address := trim (((parts.getLastD "").splitOn ">").headD "")
    let name := trim ((String.intercalate "<" parts.dropLast).replace "\"" "")
    if isAddress address then some { name, address } else none

/-- Everyone on a line, or the first piece that is no address. -/
def people (line : String) : Except String (List Mailbox) :=
  ((pieces line).filter (!·.isEmpty)).mapM fun p => match mailboxOf p with | some m => .ok m | none => .error p

def Mailbox.text (m : Mailbox) : String :=
  let name := (m.name.replace "\"" "").replace "<" "" |>.trimAscii.toString
  if name.isEmpty then m.address else if (name.toList.any fun c => c == ',' || c == ';' || c == '@') then s!"\"{name}\" <{m.address}>" else s!"{name} <{m.address}>"

def line (ms : List Mailbox) : String := ", ".intercalate (ms.map (·.text))

/-- What is being typed at the end of a line, and the line with it replaced by somebody. -/
def typing (l : String) : String := (pieces l).getLastD ""
def completed (l : String) (m : Mailbox) : String := ", ".intercalate (((pieces l).dropLast.filter (!·.isEmpty)) ++ [m.text]) ++ ", "

/-! ## A draft -/

/-- A file of a draft: where its sealed pieces are, and the key only the draft says. -/
structure Enclosure where
  file : String
  /-- The draft it was put in. A draft that had to become two has its files copied from there (SEND-04). -/
  home : String := ""
  name : String
  type : String
  bytes : Nat
  key : String
  deriving FromJson, ToJson, Repr, BEq, Inhabited

structure Draft where
  sender : Mailbox := { address := "" }
  to : String := ""
  cc : String := ""
  bcc : String := ""
  subject : String := ""
  text : String := ""
  inReplyTo : String := ""
  references : List String := []
  /-- The message it answers or carries on. -/
  answers : Option String := none
  files : List Enclosure := []
  /-- An answer to an invitation, for the organizer's calendar; such a draft is sent as it is. -/
  calendar : Option String := none
  /-- What the owner should know while writing: an address not used, files that were left out. -/
  note : String := ""
  /-- The message a list asked for to unsubscribe: whoever it goes to is no contact for it (UNS-10). -/
  unsubscribe : Option Bool := none
  deriving FromJson, ToJson, Repr, BEq, Inhabited

/-- Nobody has put anything in it: closing the editor leaves nothing (SEND-15). `began` is how it was opened. -/
def Draft.untouched (d began : Draft) : Bool :=
  { d with sender := began.sender, note := "" } == { began with note := "" }

/-! ## Limits (docs/SPEC.md) -/

def MOST_PEOPLE : Nat := 20
def MOST_FILES : Nat := 10
def MOST_BYTES : Nat := 3 * 1024 * 1024
def MOST_TEXT : Nat := 512 * 1024
def FILE_PIECE : Nat := 900000

/-- Why it cannot be sent as it is, in words; `none`: it can. -/
def Draft.wrong (d : Draft) : Option String :=
  match people d.to, people d.cc, people d.bcc with
  | .error p, _, _ | _, .error p, _ | _, _, .error p => some s!"“{p}” is not an address."
  | .ok a, .ok b, .ok c =>
    let n := ((a ++ b ++ c).map (·.address.toLower)).eraseDups.length
    if n == 0 then some "It is addressed to nobody yet."
    else if n > MOST_PEOPLE then some s!"It is addressed to {n} people. At most {MOST_PEOPLE} can be written to at once."
    else if d.subject.length > 998 then some "The subject is longer than 998 characters."
    else if d.text.utf8ByteSize > MOST_TEXT then some "The text is larger than 512 KB."
    else if !isAddress d.sender.address then some "Choose an address to send it from."
    else none

/-- Whether these can be added, or why not (SEND-09). -/
def Draft.room (d : Draft) (bytes : Nat) : Option String :=
  let all := d.files.foldl (fun n f => n + f.bytes) bytes
  if d.files.length ≥ MOST_FILES then some s!"A message can carry {MOST_FILES} files, and this one has them."
  else if all > MOST_BYTES then some "The files of a message can be 3 MB in all, and with this one they would be more."
  else none

def pieceCount (bytes : Nat) : Nat := max 1 ((bytes + FILE_PIECE - 1) / FILE_PIECE)

/-- What sending asks of the vault. The subject is one line, whatever was pasted. -/
def Draft.request (d : Draft) (sending id : String) (version : Nat) : Json :=
  let all (l : String) : Json := toJson ((people l).toOption.getD [])
  let one := (String.ofList (d.subject.toList.map fun c => if c.toNat < 32 || c.toNat == 127 || c.toNat == 0x2028 || c.toNat == 0x2029 then ' ' else c))
  Json.mkObj ([("id", Json.str sending), ("draft", Json.str id), ("was", toJson version), ("from", toJson d.sender), ("to", all d.to), ("cc", all d.cc), ("bcc", all d.bcc),
    ("subject", Json.str one), ("text", Json.str d.text), ("inReplyTo", Json.str d.inReplyTo), ("references", toJson d.references), ("files", toJson d.files)] ++
    (d.answers.map fun a => ("answers", Json.str a)).toList ++ (d.calendar.map fun c => ("calendar", Json.str c)).toList ++
    (if d.unsubscribe == some true then [("unsubscribe", Json.bool true)] else []))

/-! ## Replies and forwards -/

/-- What an answer needs to know of the message it answers. -/
structure Answered where
  id : String
  sender : Mailbox
  replyTo : List Mailbox
  to : List Mailbox
  cc : List Mailbox
  subject : String
  messageId : String
  references : List String
  /-- When it was written, in words, on the reader's clock. -/
  date : String
  text : String
  deriving Inhabited

def isMessageId (s : String) : Bool := s.startsWith "<" && s.endsWith ">" && s.length > 4 && s.length ≤ 500 && (s.drop 1).all fun c => '!' ≤ c && c ≤ '~' && c != '<'

private def strip (prefixes : List String) (s : String) : String :=
  let s := s.trimAscii.toString
  match prefixes.find? fun p => s.toLower.startsWith p with
  | some p => (s.drop p.length).trimAscii.toString
  | none => s

def replySubject (s : String) : String := "Re: " ++ strip ["re:", "aw:", "sv:", "antw:"] s
def forwardSubject (s : String) : String := "Fwd: " ++ strip ["fwd:", "fw:", "wg:"] s

/-- More than this of the original is not quoted: whoever wrote it has it. -/
def QUOTED : Nat := 50000

def quote (a : Answered) : String :=
  let shown := if a.text.length > QUOTED then (a.text.take QUOTED).toString ++ "\n[…]" else a.text
  let lines := ((shown.replace "\r\n" "\n").trimAsciiEnd.toString.splitOn "\n").map fun l => if l.startsWith ">" then ">" ++ l else if l.isEmpty then ">" else "> " ++ l
  s!"On {a.date}, {if a.sender.name.isEmpty then a.sender.address else a.sender.name} wrote:\n" ++ "\n".intercalate lines ++ "\n"

private def others (mine : String → Bool) (seen : List Mailbox) (ms : List Mailbox) : List Mailbox :=
  ms.foldl (init := []) (fun out m => if mine m.address || (seen ++ out).any (sameAddress ·.address m.address) then out else out ++ [m])

/-- `mine`: the owner's own addresses, which are never written to by answering all. The answer to mail of one's own goes
to whom that went (SEND-01). -/
def reply (a : Answered) (all : Bool) (mine : String → Bool) (sender : Mailbox) : Draft :=
  let own := mine a.sender.address
  let back := if own then a.to else if a.replyTo.isEmpty then [a.sender] else a.replyTo
  let cc := if all then others mine back ((if own then [] else a.to) ++ a.cc) else []
  let refs := (a.references.filter isMessageId) ++ (if isMessageId a.messageId then [a.messageId] else [])
  { sender, to := line back, cc := line cc, subject := replySubject a.subject, text := "\n\n" ++ quote a
    inReplyTo := if isMessageId a.messageId then a.messageId else "", references := refs.eraseDups.drop (refs.eraseDups.length - 30), answers := some a.id }

def forward (a : Answered) (sender : Mailbox) : Draft :=
  let head := [s!"From: {a.sender.text}", s!"Date: {a.date}", s!"Subject: {a.subject}", s!"To: {line a.to}"] ++ (if a.cc.isEmpty then [] else [s!"Cc: {line a.cc}"])
  { sender, subject := forwardSubject a.subject, text := "\n\n---------- Forwarded message ----------\n" ++ "\n".intercalate head ++ "\n\n" ++ a.text, answers := some a.id }

/-! ## Sealed -/

private def info : ByteArray := "MailVault 3".toUTF8
private def boundTo (id : String) (epoch : Nat) : ByteArray := s!"draft\n{id}\n{epoch}".toUTF8

/-- The newest key of the vault that this device holds: a draft is sealed to that one. -/
def Ring.newest (r : Ring) : Option Epoch := r.foldl (fun best e => if best.all (·.number < e.number) then some e else best) none

def sealDraft (epoch : Nat) (to : PublicKey) (id : String) (d : Draft) : IO (Option ByteArray) := to.seal info (boundTo id epoch) (toJson d).compress.toUTF8

def openDraft (r : Ring) (id : String) (epoch : Nat) (sealed : ByteArray) : Option Draft := do
  let plain ← (← r.at epoch).key.open info (boundTo id epoch) sealed
  (Json.parse (← String.fromUTF8? plain) >>= fromJson?).toOption

/-- Why a device's judge said what it did of a message (JUNK-01): sealed by that device to the vault's newest key, for
every device to open beside the verdict, which is clear. -/
def sealWhy (epoch : Nat) (to : PublicKey) (id : String) (reasons : List String) : IO (Option ByteArray) :=
  to.seal info s!"verdict\n{id}\n{epoch}".toUTF8 (toJson reasons).compress.toUTF8

def openWhy (r : Ring) (id : String) (epoch : Nat) (sealed : ByteArray) : Option (List String) := do
  let plain ← (← r.at epoch).key.open info s!"verdict\n{id}\n{epoch}".toUTF8 sealed
  (Json.parse (← String.fromUTF8? plain) >>= fromJson?).toOption

/-- What a split searches for: sealed by the device that pinned it, for every device to open (SPL-03). -/
def sealSplit (epoch : Nat) (to : PublicKey) (id line : String) : IO (Option ByteArray) :=
  to.seal info s!"split\n{id}\n{epoch}".toUTF8 line.toUTF8

def openSplit (r : Ring) (id : String) (epoch : Nat) (sealed : ByteArray) : Option String := do
  String.fromUTF8? (← (← r.at epoch).key.open info s!"split\n{id}\n{epoch}".toUTF8 sealed)

/-- A file's sealed pieces: the same as `fileOf` in src/send/send.ts opens, sealed from borrowed `ByteSpan`s without `extract`. -/
def sealFile (key : SymmetricKey) (file : String) (bytes : ByteArray) : Option (List ByteArray) := Id.run do
  let aad := s!"file\n{file}".toUTF8
  let n := pieceCount bytes.size
  let count := n.toUSize
  let step := FILE_PIECE.toUSize
  let mut out : Array ByteArray := Array.mkEmpty n
  let mut i : USize := 0
  while i < count do
    let span := ByteSpan.ofOffLen bytes (i * step) step
    let some s := key.sealPiece 0 i.toUInt32 (i + 1 == count) aad bytes span | return none
    out := out.push s
    i := i + 1
  return some out.toList

end Vault
