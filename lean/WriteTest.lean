import Vault.Write

/-! The people on a line, replies and forwards: `lake exe writetest`. -/

open Vault

def a : Answered :=
  { id := "0".pushn '1' 31, sender := ⟨"Maya Lindqvist", "maya@press.example"⟩, replyTo := [], to := [⟨"", "Me@mine.example"⟩, ⟨"Print", "print@press.example"⟩], cc := [⟨"Jan, the printer", "jan@x.example"⟩, ⟨"", "other@mine.example"⟩]
    subject := "Proof pages", messageId := "<p1@press.example>", references := ["<p0@press.example>", "broken"], date := "15 Dec 2026 at 12:00", text := "Line one\n\n> older\nLast\n\n" }
def mine (s : String) : Bool := domainOf s == "mine.example"
def me : Mailbox := ⟨"Owner", "me@mine.example"⟩

def main : IO UInt32 := do
  let bad ← IO.mkRef 0
  let check (what : String) (ok : Bool) : IO Unit := do
    IO.println s!"{if ok then "ok  " else "FAIL"} {what}"
    unless ok do bad.modify (· + 1)
  check "addresses, and what is none" (["a@b.example", "x+y.z@a-b.example", "o'brien@b.example"].all isAddress &&
    !["", "a", "a@b", "a@b.", "a b@c.example", "a@b@c.example", "a@-b.example", "<a@b.example>", "a@b.example\nBcc: x@y.example", "ü@b.example"].any isAddress)
  check "a line of people, with a comma inside quotes" ((people "Maya <maya@press.example>, \"Novak, Jan\" <jan@x.example>; z@x.example,").toOption == some [⟨"Maya", "maya@press.example"⟩, ⟨"Novak, Jan", "jan@x.example"⟩, ⟨"", "z@x.example"⟩])
  check "the piece that is no address is named" (match people "maya@press.example, jan" with | .error p => p == "jan" | _ => false)
  check "people to a line and back are the same" ((people (line (a.cc ++ a.to))).toOption == some (a.cc ++ a.to))
  check "choosing somebody takes the place of what was being typed" (completed "z@x.example, ma" a.sender == "z@x.example, Maya Lindqvist <maya@press.example>, " && typing "z@x.example, ma" == "ma")
  let r := reply a false mine me
  check "a reply goes to the sender, quotes, and joins the conversation" (r.to == "Maya Lindqvist <maya@press.example>" && r.cc == "" && r.subject == "Re: Proof pages" && r.inReplyTo == "<p1@press.example>" &&
    r.references == ["<p0@press.example>", "<p1@press.example>"] && r.text == "\n\nOn 15 Dec 2026 at 12:00, Maya Lindqvist wrote:\n> Line one\n>\n>> older\n> Last\n")
  check "to all: everyone once, and none of the owner's own addresses" ((reply a true mine me).cc == "Print <print@press.example>, \"Jan, the printer\" <jan@x.example>")
  check "Reply-To is where an answer goes; an answer to one's own mail goes to whom that went"
    ((reply { a with replyTo := [⟨"", "desk@press.example"⟩] } false mine me).to == "desk@press.example" && (reply { a with sender := me, to := [a.sender] } false mine me).to == "Maya Lindqvist <maya@press.example>")
  check "Re: and Fwd: are not piled up" (replySubject "RE: Re x" == "Re: Re x" && replySubject "AW: x" == "Re: x" && forwardSubject "Fw: x" == "Fwd: x")
  let f := forward a me
  check "a forward carries the text whole, and whose it was" (f.subject == "Fwd: Proof pages" && f.to == "" && f.inReplyTo == "" && (f.text.splitOn "From: Maya Lindqvist <maya@press.example>\n").length == 2 && f.text.endsWith a.text)
  check "what cannot be sent says why" ((({ sender := me } : Draft).wrong).isSome && ({ sender := me, to := "jan" } : Draft).wrong == some "“jan” is not an address." && r.wrong == none &&
    ({ sender := me, to := ", ".intercalate ((List.range 21).map (s!"p{·}@b.example")) } : Draft).wrong.isSome)
  let e : Enclosure := { file := "f", name := "n", type := "a/b", bytes := 1024 * 1024, key := "" }
  check "ten files and 3 MB, and not one more" (({ files := [e, e] } : Draft).room (1024 * 1024) == none && (({ files := [e, e] } : Draft).room (1024 * 1024 + 1)).isSome && (({ files := List.replicate 10 { e with bytes := 1 } } : Draft).room 1).isSome)
  check "an editor opened and not touched is nothing" (r.untouched r && !{ r with text := "x" }.untouched r && { r with sender := ⟨"", "x@mine.example"⟩ }.untouched r)
  let key := CryptoKit.PrivateKey.generate
  let ep : Epoch := { number := 3, key := ← key }
  let some s ← sealDraft 3 ep.key.publicKey a.id { r with files := [e] } | return 1
  check "sealed, it opens as it was; as another draft or with a byte changed, not at all" (openDraft [ep] a.id 3 s == some { r with files := [e] } && openDraft [ep] "other" 3 s == none && openDraft [ep] a.id 3 (s.set! 100 (s.get! 100 ^^^ 1)) == none)
  check "a subject that was pasted in lines is one line" (((({ r with subject := "a\r\nBcc: x" } : Draft).request "s" "d" 1).getObjValAs? String "subject").toOption == some "a  Bcc: x")
  let u : Draft := { r with unsubscribe := some true }
  -- as a draft sealed before there was such a thing
  let plain := (Lean.toJson r).compress.replace ",\"unsubscribe\":null" ""
  let says := ((u.request "s" "d" 1).getObjValAs? Bool "unsubscribe").toOption
  check "the message a list asks for to unsubscribe is sent saying so, and a draft from before reads as one that is not [UNS-10]"
    (says == some true && ((r.request "s" "d" 1).getObjVal? "unsubscribe").toOption.isNone
      && (Lean.fromJson? (Lean.toJson u) : Except String Draft).toOption == some u && (plain.splitOn "unsubscribe").length == 1 && plain != (Lean.toJson r).compress
      && ((Lean.Json.parse plain).bind Lean.fromJson? : Except String Draft).toOption == some r)
  let n ← bad.get
  IO.println (if n == 0 then "writetest: all hold" else s!"writetest: {n} FAILED")
  return if n == 0 then 0 else 1
