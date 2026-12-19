import Vault.Junk

/-! # Leaving a list (UNS-01, UNS-02)

What a message's own list headers offer, read and checked, and nothing sent: the app shows where it goes first and does
it on a tap. Only `List-Unsubscribe` (RFC 2369) and `List-Unsubscribe-Post` (RFC 8058) are read, never a link in the
text, which anyone can write to look like a way out. In order of preference:

* **One tap**: an `https` address and `List-Unsubscribe-Post: List-Unsubscribe=One-Click`, in mail whose DKIM signature
  for the sender's own domain the receiving server passed. The headers are then the sender's, not a stranger's who
  wants a POST sent somewhere.
* **A page** to open in the browser: the first `https` address. Not `http`, which would be asked for in the clear.
* **A mail** ready to send to the list's address.

Never on mail that looks off or like phishing: an address in such mail is the sender's to choose. -/

namespace Vault.Unsubscribe
open Vault.Links Vault.Junk

inductive Way where
  /-- POST `List-Unsubscribe=One-Click` to the address, and nothing else (RFC 8058). -/
  | oneClick (url : String)
  | page (url : String)
  | mail (to subject body : String)
  deriving Repr, BEq, Inhabited

structure Offer where
  way : Way
  /-- The host or the address it goes to, shown before anything is sent. -/
  goesTo : String
  deriving Repr, BEq, Inhabited

/-- What a one-tap unsubscribe sends, as `application/x-www-form-urlencoded`. -/
def POST_BODY : String := "List-Unsubscribe=One-Click"

/-- Whether the list took it: RFC 8058 asks for a 2xx answer. -/
def accepted (status : Nat) : Bool := 200 ≤ status && status < 300

def URL_MAX : Nat := 2048

/-- What stands between angle brackets, in order, without the spaces a folded header leaves. An entry left open is not one. -/
def entries (header : String) : List String := Id.run do
  let mut out : Array String := #[]
  let mut cur : Option String := none
  for c in header.toList.take 8192 do
    match cur with
    | none => if c == '<' then cur := some ""
    | some s =>
      if c == '>' then
        out := out.push s
        cur := none
      else if c == '<' then cur := some ""
      else if c.toNat > 32 then cur := some (s.push c)
  return (out.toList.take 10)

/-- Printable ASCII with no quote or bracket: what an address is written with. -/
def plain (s : String) : Bool :=
  s.toList.all fun c => c.toNat > 32 && c.toNat < 127 && c != '"' && c != '\'' && c != '<' && c != '>' && c != '\\'

/-- An entry as an `https` page: a named host, nothing hidden before an `@`. -/
def pageOf (e : String) : Option (String × String) :=
  if e.length > URL_MAX || !plain e || !(lower e).startsWith "https://" then none else
  match dest e with
  | .web "https" "" h => if isIp h || lookalike h != some false then none else some ("https://" ++ String.ofList (e.toList.drop 8), h)
  | _ => none

private def hexVal (c : Char) : Option Nat :=
  if '0' ≤ c && c ≤ '9' then some (c.toNat - 48)
  else if 'a' ≤ lowerAscii c && lowerAscii c ≤ 'f' then some ((lowerAscii c).toNat - 87) else none

/-- `%20` and `+` in a `mailto:` field, decoded; line breaks become spaces, and it is kept short. -/
def field (s : String) : String :=
  let rec go : List Char → List UInt8
    | '%' :: a :: b :: rest => match hexVal a, hexVal b with
      | some x, some y => UInt8.ofNat (x * 16 + y) :: go rest
      | _, _ => 37 :: go (a :: b :: rest)
    | c :: rest => (String.singleton c).toUTF8.toList ++ go rest
    | [] => []
  let t := (String.fromUTF8? ⟨(go s.toList).toArray⟩).getD s
  String.ofList ((t.toList.map fun c => if c.toNat < 32 then ' ' else c).take 200)

/-- An entry as a mail: `mailto:` one address, with the subject and body it asks for. -/
def mailOf (e : String) : Option (String × String × String) :=
  if !(lower e).startsWith "mailto:" || e.length > URL_MAX then none else
  let rest := String.ofList (e.toList.drop 7)
  let (address, query) := match rest.splitOn "?" with
    | a :: q :: _ => (a, q)
    | a :: _ => (a, "")
    | [] => ("", "")
  let address := field address
  let params := (query.splitOn "&").filterMap fun p => match p.splitOn "=" with
    | k :: v :: _ => some (lower k, field v)
    | _ => none
  match address.splitOn "@" with
  | [l, d] =>
    if l.isEmpty || !d.contains '.' || !plain address || address.contains ',' then none
    else some (address, (params.lookup "subject").getD "unsubscribe", (params.lookup "body").getD "")
  | _ => none

/-- What the list headers offer, given whether the sender's own DKIM signature passed. -/
def ways (f : Facts) (signed : Bool) : Option Offer :=
  let es := entries (f.listUnsubscribe.getD "")
  let post := (f.listUnsubscribePost.map fun v => lower (String.ofList (v.toList.filter (·.toNat > 32)))) == some "list-unsubscribe=one-click"
  match es.findSome? pageOf with
  | some (url, host) => some { way := if signed && post then .oneClick url else .page url, goesTo := host }
  | none => (es.findSome? mailOf).map fun (to, subject, body) => { way := .mail to subject body, goesTo := to }

/-- Unsubscribe as offered for a message under a verdict: only when nothing looks wrong or it looks like spam (JUNK-03, UNS-01). -/
def unsubscribe (v : Verdict) (i : Input) : Option Offer :=
  if v == .clean || v == .spam then
    let f := Facts.of i.headers
    ways f (dkimFor (receiverFound i.via f) (domainOf (trim i.sender.address)))
  else none

/-- Unsubscribe for a message, under its own verdict. -/
def offer (i : Input) : Option Offer := unsubscribe (check i).verdict i

/-! ## What is proved -/

/-- Never offered on mail that looks off or like phishing (UNS-01). -/
theorem only_clean_or_spam (v : Verdict) (i : Input) (o : Offer) (h : unsubscribe v i = some o) : v = .clean ∨ v = .spam := by
  cases v <;> simp_all [unsubscribe]

/-- Links in the text are never used: the text and the HTML change nothing offered (UNS-01). -/
theorem never_from_the_text (v : Verdict) (i : Input) (t h : String) :
    unsubscribe v { i with text := t, html := h } = unsubscribe v i := rfl

theorem ways_one_click (f : Facts) (signed : Bool) (o : Offer) (u : String) (h : ways f signed = some o) (hw : o.way = .oneClick u) :
    signed = true := by
  cases signed
  · exfalso
    simp only [ways, Bool.false_and, Bool.false_eq_true, ite_false] at h
    split at h
    · cases h; simp at hw
    · obtain ⟨⟨_, _, _⟩, _, rfl⟩ := Option.map_eq_some_iff.mp h
      simp at hw
  · rfl

/-- One tap is offered only where the receiving server passed the sender's own DKIM signature (UNS-02). -/
theorem one_click_only_when_signed (v : Verdict) (i : Input) (o : Offer) (u : String) (h : unsubscribe v i = some o)
    (hw : o.way = .oneClick u) : dkimFor (receiverFound i.via (Facts.of i.headers)) (domainOf (trim i.sender.address)) = true := by
  unfold unsubscribe at h
  split at h
  · exact ways_one_click _ _ o u h hw
  · cases h

/-- Findings a sender writes below the receiving server's change nothing offered (JUNK-09). -/
theorem forged_offers_nothing (v : Verdict) (i : Input) (pre fs post : List Header) (h : ∃ x ∈ pre, keyOf x.1 = .auth)
    (hf : ∀ f ∈ fs, keyOf f.1 = .auth) :
    unsubscribe v { i with headers := pre ++ fs ++ post } = unsubscribe v { i with headers := pre ++ post } := by
  simp only [unsubscribe, Facts.of_insert pre fs post h hf]

end Vault.Unsubscribe
