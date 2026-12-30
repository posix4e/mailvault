import App.Step

/-! # The editor, and the list of drafts -/

namespace MV
open Lean LeanNative
open Vault (Draft Mailbox MOST_TEXT)

def sizeText (n : Nat) : String :=
  if n < 1024 then s!"{n} B" else if n < 1024 * 1024 then s!"{n / 1024} KB" else s!"{n / 1048576}.{n % 1048576 * 10 / 1048576} MB"

private abbrev H := Html Msg
private def quiet (h : H) : H := Html.tone .secondary h
private def when' (c : Bool) (h : H) : List H := if c then [h] else []

/-- What a line may mean, under the line itself, so that a tap puts somebody in it (SEND-08). Always there, if only empty:
a field that moves while it is typed in loses the keyboard. So whatever comes and goes here is in a column of its own. -/
def meantView (m : Model) (part : Part) (l : String) : List H :=
  [ .col <| if m.part != part then [] else (meant m.known l).zipIdx.map fun (p, i) => .identified s!"person-{i}" (.button (if p.name.isEmpty then p.address else s!"{p.name} · {p.address}") .plain (some (.choose p))) ]

def fromView (m : Model) (d : Draft) (also : List String) : List H :=
  let list := m.offers (also ++ [d.sender.address])
  let known := list.findIdx? (Vault.sameAddress d.sender.address)
  [ .identified "from" (.picker "From" (list ++ ["Another address"]) (if m.other then list.length else known.getD list.length)
      (fun i => match list[i]? with | some a => .from' a | none => .otherFrom)) ] ++
  (if m.other || (known.isNone && !list.isEmpty) then
     [ .identified "other-from" (.input .email "Another address" "name@your.domain" d.sender.address (Msg.type .name) none) ] ++
     when' (Vault.isAddress d.sender.address && !m.senders.can d.sender.address) (Html.tone .negative (.text s!"Nothing can be sent from {Vault.domainOf d.sender.address}." .footnote))
   else [ .identified "name" (.input .plain "Your name" "As others see it" d.sender.name (Msg.type .name) none) ]) ++
  when' (m.senders.can d.sender.address && !Vault.sameAddress d.sender.address m.prefs.sender) (.identified "make-default" (.button "Use this address for new messages" .plain (some .makeDefault)))

def fileView (i : Nat) (f : Vault.Enclosure) : H :=
  .row [ Html.symbol "paperclip" (.text s!"{f.name} · {sizeText f.bytes}" .caption), .spacer, .identified s!"remove-{i}" (.button "Remove" .plain (some (.unfile i))) ]

def discardAlert (m : Model) : H :=
  match m.ask with
  | .discard _ => .alert "Discard this draft?" "What you wrote is deleted on every device." [ .button "Discard" .destructive (some .discard), .button "Keep it" .cancel (some .dismiss) ]
  | .unsure _ => .alert "Was it sent?" "The vault gave this message away and got no answer, so nobody here knows. Ask whom it was for, if you can."
      [ .button "It was sent" .plain (some .wasSent), .button "Send it again" .plain (some .againAsk), .button "Leave it" .cancel (some .dismiss) ]
  | .again _ => .alert "Send it again?" "It may arrive twice. It opens as a draft first."
      [ .button "Make it a draft again" .destructive (some .again), .button "Cancel" .cancel (some .dismiss) ]
  | _ => .spacer

def editorView (m : Model) (p : Paper) : H :=
  let d := p.draft
  let idle := m.busy.isEmpty
  let more := m.lines || m.other
  let quoted := (d.answers.bind (m.held.rows[·]?)).map (·.addresses) |>.getD []
  .screen (if d.answers.isSome && d.subject.startsWith "Re: " then "Reply" else if d.answers.isSome then "Forward" else "New message") (some .put)
    ([ .toolbar
        [ Html.symbol "paperclip" (.identified "attach" (.button "Attach a file" .plain (if idle then some (.attach false) else none))),
          Html.symbol "photo" (.identified "photos" (.button "Attach a picture" .plain (if idle then some (.attach true) else none))),
          Html.symbol "trash" (.identified "discard" (.button "Discard" .plain (some .discardAsk))),
          Html.symbol "paperplane" (Html.key "cmd+shift+d" (.identified "send" (.button "Send" .primary (if idle then some .send else none)))) ],
      .col <|
        when' (!m.busy.isEmpty) (.progress m.busy) ++
        when' (!m.error.isEmpty) (.identified "error" (Html.tone .negative (.text m.error .footnote))) ++
        when' (!p.why.isEmpty) (.identified "why" (Html.tone .negative (.text s!"Not sent: {p.why}" .footnote))) ++
        when' (!d.note.isEmpty) (.identified "note" (quiet (.text d.note .footnote))),
      .identified "to" (.input .email "To" "Name or address" d.to (Msg.type .to) none) ] ++ meantView m .to d.to ++
     (if more then
       [ .identified "cc" (.input .email "Cc" "" d.cc (Msg.type .cc) none) ] ++ meantView m .cc d.cc ++
       [ .identified "bcc" (.input .email "Bcc" "Seen by nobody else" d.bcc (Msg.type .bcc) none) ] ++ meantView m .bcc d.bcc ++ fromView m d quoted
      else [ .identified "lines" (.button s!"Cc, Bcc · from {if d.sender.address.isEmpty then "nobody yet" else d.sender.address}" .plain (some .lines)) ]) ++
     [ .identified "subject" (.input .plain "Subject" "" d.subject (Msg.type .subject) none),
       .identified "text" (.input .letter "" "Write here" d.text (Msg.type .text) none),
       .col (d.files.zipIdx.map fun (f, i) => fileView i f),
       discardAlert m ])
    (largeTitle := false) (depth := 3)

/-! ## Drafts -/

def whomText (d : Draft) : String :=
  match (Vault.people d.to).toOption.getD [] with
  | [] => if d.to.trimAscii.isEmpty then "To nobody yet" else s!"To {d.to}"
  | [x] => "To " ++ (if x.name.isEmpty then x.address else x.name)
  | x :: xs => s!"To {if x.name.isEmpty then x.address else x.name} and {xs.length} more"

/-- What became of it, in words (SEND-13, SEND-14). -/
def fateText (m : Model) (p : Paper) : String :=
  match p.fate with
  | .draft => if p.why.isEmpty then "" else s!"Not sent: {p.why}"
  | .leaving _ _ => if m.net == .ok then "Waiting to be sent" else "Waiting to be sent. It goes when MailVault is open and has a connection."
  | .asked _ => "Being sent"
  | .unknown _ => "Nobody knows whether this was sent. Tap to say."

def paperView (m : Model) (p : Paper) : H :=
  let said := fateText m p
  let bad := !p.why.isEmpty || (match p.fate with | .unknown _ => true | _ => false)
  .identified s!"draft-{p.id}" <| .col <|
    [ .row [ Html.navigates (.button (whomText p.draft) .plain (match p.fate with | .asked _ => none | _ => some (.edit p.id))), .spacer, quiet (.text (shortTime m.zone m.now p.changed) .caption2) ],
      .text (if p.draft.subject.isEmpty then "(no subject)" else p.draft.subject) .subheadline ] ++
    when' (!said.isEmpty) (if bad then Html.tone .negative (.text said .caption) else quiet (.text said .caption)) ++
    when' (said.isEmpty && !p.draft.text.trimAscii.isEmpty) (quiet (.text (((p.draft.text.take 200).toString.replace "\n" " ").trimAscii.toString) .caption))

/-- What was done last, and can be taken back. -/
def doneText (m : Model) : H :=
  match m.leaving, m.undoable with
  | some p, _ => .identified "did" (.text s!"Sending: {if p.draft.subject.isEmpty then "(no subject)" else p.draft.subject}" .footnote)
  | none, some (_, words, _) => .identified "did" (.text words .footnote)
  | none, none => .spacer

/-- Undo is at the foot of the screen, in sight however far down the list is (ACT-02). -/
def undoBar (m : Model) : List H :=
  let single := m.undoable.isSome || m.leaving.isSome
  -- z is the last action's Undo, or with none the Undo of the last action on many (QCK-01)
  let z : List String := if m.letters then ["z"] else []
  let one : List H := if single then [ Html.keys z (Html.key "cmd+z" (.identified "undo" (.button "Undo" .plain (some .undo)))) ] else []
  -- an action on many messages has an Undo of its own, for 7 days (BULK-04)
  let many : List H := match m.bulkBar with
    | some b => [ .identified "bulk-words" (.text b.words .footnote), Html.keys (if single then [] else z) (.identified "bulk-undo" (.button "Undo all" .plain (some (.bulkUndo b.id)))),
                  .identified "bulk-dismiss" (.button "Dismiss" .plain (some (.bulkDismiss b.id))) ]
    | none => []
  if one.isEmpty && many.isEmpty then [] else [ .toolbar (many ++ one) (placement := .bottom) ]

/-- A Mac's Refresh, in the bar: a mouse cannot pull a list down (LST-06). ⇧⌘N, the list's own key, does the same. It
cannot be clicked while a fetch runs, which says that one does. -/
def refreshButton (m : Model) (running : Bool) (does : Msg) : List H :=
  when' (m.idiom == "mac") (Html.symbol "arrow.clockwise" (.identified "refresh" (.button "Refresh" .plain (if running then none else some does))))

/-- What brings a list up to date on this device, in words. -/
def pullWords (m : Model) : String := if m.idiom == "mac" then "click Refresh" else "pull down"

def draftsView (m : Model) (root : Bool) : H :=
  let ps := (m.papers.toArray.qsort fun a b => a.changed > b.changed).toList
  .screen "Drafts" (if root then some (.goTo .inbox) else none)
    ([ .toolbar <| refreshButton m (m.syncing || m.fetching) .refresh ++ [ Html.symbol "square.and.pencil" (Html.keys (if m.letters then ["c"] else []) (Html.key "cmd+n" (.identified "write" (.button "New message" .plain (some .write))))) ],
      .col ([ doneText m ] ++ when' (!m.error.isEmpty) (.identified "error" (Html.tone .negative (.text m.error .footnote)))) ] ++ undoBar m ++
    [ if ps.isEmpty then .empty "No drafts" "square.and.pencil" "What you write is kept here until you send or discard it." []
      else .list [ .section "" "" (ps.map fun p => Html.chosen (!root && (m.editing.map (·.1)) == some p.id) (paperView m p)) ],
      if m.editing.isNone then discardAlert m else .spacer ])
    (onRefresh := some .refresh) (depth := if root then 1 else 0)

end MV
