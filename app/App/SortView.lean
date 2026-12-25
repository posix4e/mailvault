import App.BulkView
import App.Rules

/-! # The screens for junk, senders, boxes, lists to leave, and invitations -/

namespace MV
open Lean LeanNative
open Vault (Junk.Verdict)

private abbrev H := Html Msg
private def quiet (h : H) : H := Html.tone .secondary h
private def when' (c : Bool) (h : H) : List H := if c then [h] else []
private def idle (m : Model) : Bool := m.busy.isEmpty

def labelText : String → String | "spam" => "Spam?" | "phishing" => "Phishing?" | _ => ""

/-- Why a message is in Junk (JUNK-08). -/
def junkText : String → String
  | "gmail" => "Gmail put it in Spam" | "blocked" => "You blocked its sender" | "spam" => "Reported as spam" | "phishing" => "Reported as phishing"
  | "auth" => "It failed its sender's own checks" | "judged" => "MailVault found it to be spam" | "left" => "You unsubscribed from this list"
  | _ => "In Junk"

/-- Whom a rule is for, in words. -/
def ruledName (sender : String) : String := if sender.startsWith "@" then s!"everybody at {sender.drop 1}" else sender

/-- A message from a ruled sender says so, with Remove (RULE-04). -/
def ruleLine (m : Model) (r : Row) (e : Env) : List H :=
  if r.onlySent then [] else
  match m.ruleOf e.sender.address with
  | some x => [ .identified "ruled" (.col [ quiet (.text s!"A rule: new mail from {ruledName x.sender} is {x.does} as it comes." .footnote),
      .identified "remove-rule" (.button "Remove the rule" .plain (if m.busy.isEmpty then some (.removeRuleAsk x.mark x.sender) else none)) ]) ]
  | none => []

/-- Questions about these things. -/
def sortAlert (m : Model) : H :=
  let cancel : H := .button "Cancel" .cancel (some .dismiss)
  match m.ask with
  | .toJunk ph ids =>
    .alert s!"Move {ids.length} to Junk?" s!"These are the labelled messages of this list{if ph.isEmpty then "" else s!", {ph.length} of them as phishing"}. What came through Gmail is marked as spam there too. Undo brings them all back."
      [ .button s!"Move {ids.length} to Junk" .destructive (some .toJunk), cancel ]
  | .block s =>
    .alert s!"Block {if s.startsWith "@" then (s.drop 1).toString else s}?" s!"{if s.startsWith "@" then "Mail from every address there" else "Its mail"} goes to Junk from now on, without a notification. Nothing is refused or lost."
      [ .button "Block" .destructive (some .block), cancel ]
  | .box a on => if on then .alert s!"Set {a} aside?" "Its mail, also what came before, leaves the Inbox for a box of its own, and sends no notification. Nothing about the messages changes."
        [ .button "Set aside" .primary (some .box), cancel ]
      else .alert s!"Release {a}?" "What is in its box and not done returns to the Inbox." [ .button "Release" .primary (some .box), cancel ]
  | .leaveAll =>
    let ls := m.leaving'.filter fun l => match l.offer.way with | .oneClick _ => true | _ => false
    .alert s!"Unsubscribe from {ls.length}?" s!"Each is asked once: {", ".intercalate (ls.map (·.offer.goesTo)).eraseDups}."
      [ .button s!"Unsubscribe from {ls.length}" .primary (some .leaveAll), cancel ]
  | .afterLeave .. => leaveAlert m
  | .returnRule _ sender =>
    .alert s!"Return what {ruledName sender} caught?" "It comes back to the Inbox on every device, also what expired in the last 7 days. The rule stays. Undo all takes it back."
      [ .button "Return to the Inbox" .primary (some .ruleSure), cancel ]
  | .removeRule _ sender =>
    .alert s!"Remove the rule for {ruledName sender}?" "Its new mail comes to the Inbox again. What it caught stays where it is."
      [ .button "Remove" .destructive (some .ruleSure), cancel ]
  | _ => .spacer

/-- What the judge made of the message, at its head: in Junk, why and "Not junk"; labelled, why, "Move to Junk" and
"It's fine" (JUNK-01, JUNK-02, JUNK-08). Nothing when nothing is wrong. -/
def verdictView (m : Model) (r : Row) (k : Marks) (l : Letter) : List H :=
  let reasons := match r.verdict with
    | some v => if v.reasons.isEmpty then (l.looks.map Vault.Junk.Result.words).getD [] else v.reasons
    | none => (l.looks.map Vault.Junk.Result.words).getD []
  -- the vault's verdict, or what opening it here found before any judge did
  let label := let x := m.label r k
    if x.isEmpty && r.verdict.isNone && m.prefs.junkCheck && k.junk.isNone && !r.onlySent && !(l.label == "spam" && k.cleared) then l.label else x
  let why := reasons.zipIdx.map fun (w, i) => .identified s!"reason-{i}" (quiet (.text s!"· {w}" .footnote))
  let unread := (l.looks.map Vault.Junk.Result.unread).getD false
  match k.junk with
  | some j =>
    [ .col <| [ .identified "verdict" (.text s!"In Junk: {junkText j}." .headline) ] ++ why ++
        [ .identified "not-junk" (.button "Not junk" .primary (some (.notJunk [r.id]))) ], .divider ]
  | none =>
    if label.isEmpty then [] else
    [ .col <| [ .identified "verdict" (Html.tone .negative (.text (if label == "phishing" then "Looks like phishing" else "Looks like spam") .headline)) ] ++ why ++
        when' unread (.text "Not all of it could be read, so something may be missed." .footnote) ++
        [ .row [ .identified "to-junk" (.button "Move to Junk" .destructive (some (.report (label == "phishing") [r.id]))), .spacer,
                 .identified "not-junk" (.button "It's fine" .plain (some (.notJunk [r.id]))) ] ], .divider ]

/-- Unsubscribe, beside the sender: one tap, nothing asked (UNS-02). Never on mail that looks off or like phishing (UNS-01). -/
def unsubscribeView (m : Model) (l : Letter) : List H :=
  match l.offer with
  | some o => [ .identified "unsubscribe" (.button s!"Unsubscribe · {o.goesTo}" .primary (if idle m then some .leaveAsk else none)) ]
  | none => []

/-- What can be done about whoever sent it and the address it came to. -/
def aboutView (m : Model) (r : Row) (k : Marks) (e : Env) (l : Letter) : List H :=
  if r.onlySent then [] else
  let from' := e.sender.address.toLower
  let domain := Vault.domainOf from'
  let ruled := m.rulings.filter fun x => x.sender == from' || x.sender == "@" ++ domain
  let own := m.senders.mine from'
  let boxable := r.addresses.filter fun a => !m.boxes.contains a && !m.senders.accounts.any (Vault.sameAddress a ·.1)
  [ .disclosure "Sender and address" m.more (fun _ => .moreAbout) <|
      (if ruled.isEmpty && !own && Vault.isAddress from' then
        [ .identified "know" (.button s!"Add {from'} to contacts" .plain (some (.know from'))),
          .identified "block" (.button s!"Block {from'}" .plain (some (.blockAsk from'))),
          .identified "block-all" (.button "Block, and move its mail to Junk…" .plain (some (.findBlock from'))), .identified "block-domain" (.button s!"Block everybody at {domain}" .plain (some (.blockAsk ("@" ++ domain)))) ]
       else ruled.map fun x => .row [ .text (if x.block then s!"{x.sender} is blocked" else s!"{x.sender} is a contact") .footnote, .spacer,
          .identified "unrule" (.button (if x.block then "Unblock" else "Remove") .plain (if idle m then some (.unrule x.mark x.sender) else none)) ]) ++
      (boxable.map fun a => .identified s!"box-{a}" (.button s!"Set {a} aside in a box" .plain (some (.boxAsk a true)))) ]

/-! ## An invitation at the head of its message (CAL-01, CAL-03, CAL-04) -/

def meetingView (m : Model) (r : Row) (e : Env) (l : Letter) : List H :=
  if e.invite.isNone then [] else
  match l.meeting with
  | none => []
  | some mt =>
    let line (id text : String) (style : TextStyle := .footnote) : List H := when' (!text.isEmpty) (Html.selectable (.identified id (.text text style)))
    let answered := answerState m.papers m.held r e
    let guest (g : String × String) : H := .row [ .text g.1 .caption, .spacer, quiet (.text g.2 .caption) ]
    [ .col <|
      when' (!mt.standing.isEmpty) (.identified "standing" (Html.tone .negative (.text mt.standing .subheadline))) ++
      (match mt.newer with | some id => [ .identified "newer" (.button "Open the newer one" .plain (some (.openOther id))) ] | none => []) ++
      line "meeting" mt.title .headline ++ line "meeting-time" mt.time .body ++ line "meeting-there" mt.there ++ line "meeting-repeats" mt.repeats ++ line "meeting-place" mt.place ++
      line "meeting-organizer" (if mt.organizer.isEmpty then "" else s!"Organized by {mt.organizer}") ++
      mt.guests.map guest ++ when' (mt.more > 0) (quiet (.text s!"and {mt.more} more" .caption)) ++
      (mt.links.zipIdx.map fun (u, i) => Html.symbol "video" (.identified s!"join-{i}" (.button u .plain (some (.link u))))) ++
      mt.notes.map (fun n => quiet (.text n .caption)) ++
      (if mt.cannot == "asks nothing" then [] else if !mt.cannot.isEmpty then [ quiet (.text mt.cannot .caption) ] else
        [ .row [ Html.key "ctrl+cmd+y" (.identified "meet-yes" (.button "Yes" .primary (if idle m then some (.meet .yes) else none))), Html.key "ctrl+cmd+m" (.identified "meet-maybe" (.button "Maybe" .plain (if idle m then some (.meet .maybe) else none))),
                 Html.key "ctrl+cmd+n" (.identified "meet-no" (.button "No" .plain (if idle m then some (.meet .no) else none))) ] ]) ++
      line "meeting-answer" answered ++
      when' (mt.start.isSome && mt.newer.isNone) (Html.symbol "calendar.badge.plus" (Html.key "ctrl+cmd+c" (.identified "add-to-calendar" (.button "Add to Calendar" .plain (some .addToCalendar))))),
      .divider ]

/-! ## Settings: blocked senders and boxes; and leaving several lists -/

private def problems (m : Model) : H := .col (when' (!m.busy.isEmpty) (.progress m.busy) ++ when' (!m.error.isEmpty) (.identified "error" (Html.tone .negative (.text m.error .footnote))))

/- An address has the whole width, and what can be done stands under it: beside a button it was cut mid-word, with a hyphen
that is not in it (LST-19). -/
def blockedView (m : Model) : H :=
  let bs := m.rulings.filter (·.block)
  let ks := m.rulings.filter (!·.block)
  let named (x : Ruling) : String := if x.sender.startsWith "@" then s!"everybody at {x.sender.drop 1}" else x.sender
  .screen "Contacts and blocked" (some (.page .settings))
    [ problems m,
      if m.rulings.isEmpty then .empty "No contacts or blocks yet" "person.crop.circle" "Everyone you write to becomes a contact. Block a sender from one of their messages, under “Sender and address”." [] else
      .list ((if bs.isEmpty then [] else [ .section "Blocked" "Unblocking leaves in Junk what was caught." (bs.map fun x =>
          .col [ .text (named x) .body, .row [ if x.caught == 0 then quiet (.text "nothing caught yet" .caption) else
                          .identified s!"caught-{x.sender}" (Html.navigates (.button s!"{plural x.caught "message" "messages"} caught" .plain (some (.seeCaught x.mark)))), .spacer,
                 .identified s!"unblock-{x.sender}" (.button "Unblock" .plain (if idle m then some (.unrule x.mark x.sender) else none)) ] ]) ]) ++
        (if ks.isEmpty then [] else [ .section "Contacts" "Everyone you write to. Their mail is never called spam when it proves to be theirs." (ks.map fun x =>
          .col [ .text (named x) .body, .button "Remove" .plain (if idle m then some (.unrule x.mark x.sender) else none) ]) ])) ]
    (largeTitle := false) (depth := 2)

/-- What unsubscribing does with the mail already here, in words (UNS-08). -/
def afterLeaveText : String → String
  | "expire" => "asks whether to expire" | "ask" => "asks what to do with" | _ => "marks done"

/-- Every list mail comes from: those never opened first, each with Unsubscribe; what was left, and when (UNS-04, UNS-07). -/
def listsView (m : Model) : H :=
  let never := suggestions m.lists
  let day (t : Nat) : String := let c := civil m.zone t; s!"{c.date} {c.year}"
  -- what came of each one-tap request, and where the list's later mail goes (UNS-05, UNS-09)
  let later (l : ListInfo) : String := match l.goesTo with
    | some "done" => "; what it sends now is marked done" | some "expire30" => "; what it sends now expires in 30 days" | _ => "; what it sends now goes to Junk"
  let line (l : ListInfo) : String :=
    match l.left with
    | some t =>
      let came := match l.result, l.accepted with
        | some "accepted", _ | none, some true => ": it accepted the request"
        | some "refused", _ => ": it refused the request"
        | some "silent", _ => ": it did not answer the request"
        | _, some false => ": it did not take the request"
        | _, _ => ""
      s!"Unsubscribed on {day t}{came}{later l}"
    | none => s!"{plural l.came "message" "messages"}{if l.unopened > 0 then s!", the last {l.unopened} not opened" else ""}"
  -- refused or unanswered: the list's own page, from its newest message
  let page (l : ListInfo) : List H :=
    when' (l.left.isSome && (l.result == some "refused" || l.result == some "silent"))
      (.identified s!"page-{l.mark}" (.button "Open its page" .plain (if idle m then some (.listPageOf l.mark) else none)))
  .screen "Lists" (some (.page .settings))
    [ problems m,
      if m.lists.isEmpty then .empty "No lists yet" "newspaper" "Newsletters and other mail from lists show here, with how many you opened." [] else
      .list <|
        -- all of their mail, with what each button would change, before anything is done (UNS-04, BULK-01)
        [ .section "" "Shows all of their mail first: Unsubscribe there can mark it all done too." <|
            [ .identified "find-all-lists" (.button s!"Everything from all {m.lists.length} lists" .plain (if idle m then some (.findLists (m.lists.map (·.mark))) else none)) ] ++
            when' (!never.isEmpty) (.identified "find-unopened" (.button s!"Everything from the {never.length} never opened" .plain (if idle m then some (.findLists (never.map (·.mark))) else none))) ] ++
        [ .section "" "Where what a list sends a few days after you unsubscribe goes." [ writeAgainPicker m ] ] ++
        (if never.isEmpty then [] else [ .section "Never opened" (s!"Unsubscribing also {afterLeaveText m.prefs.afterLeave} its mail in the Inbox.") <|
            [ .identified "leave-unopened" (.button s!"Unsubscribe from all {never.length}" .destructive (if idle m then some .leaveUnopened else none)) ] ++
            never.map fun l => .col [ .text l.sender .body, quiet (.text (line l) .caption),
              .row [ .identified s!"leave-{l.mark}" (.button "Unsubscribe" .plain (if idle m then some (.leaveListOf l.mark) else none)), .spacer,
                     .identified s!"keep-{l.mark}" (.button "Keep" .plain (if idle m then some (.keepListOf l.mark) else none)) ] ] ]) ++
        [ .section "All lists"
            ("Counts list mail since MailVault began counting lists, and shows at most 500 lists, the newest first." ++
              if m.listsMore then " There are more: the oldest are not shown." else "")
            (m.lists.map fun l => .col <| [ .text l.sender .body, quiet (.text (line l) .caption) ] ++ page l ++
            when' l.left.isNone (.identified s!"leave-all-{l.mark}" (.button "Unsubscribe" .plain (if idle m then some (.leaveListOf l.mark) else none))) ++
            [ .identified s!"find-{l.mark}" (.button "Everything from it…" .plain (if idle m then some (.findLists [l.mark]) else none)) ]) ],
      findingSheet m, sortAlert m ]
    (largeTitle := false) (depth := 2)

/-- One list never opened, at the head of the Inbox: one tap leaves it, "Keep" asks no more (UNS-07). -/
def suggestionView (m : Model) : List H :=
  if m.lst != .inbox then [] else
  match suggestions m.lists with
  | l :: _ => [ .identified "suggest-leave" (.col [ .text s!"You haven't opened the last {l.unopened} from {l.sender}." .footnote,
      .row [ .identified "suggest-unsubscribe" (.button "Unsubscribe" .primary (if idle m then some (.leaveListOf l.mark) else none)), .spacer,
             .identified "suggest-keep" (.button "Keep" .plain (if idle m then some (.keepListOf l.mark) else none)) ] ]) ]
  | [] => []

def boxesView (m : Model) : H :=
  let others := (m.senders.addresses.filter fun a => !m.boxes.contains a && !m.senders.accounts.any (Vault.sameAddress a ·.1)).take 300
  .screen "Boxes" (some (.page .settings))
    [ problems m,
      .list <|
      [ .section "" "Mail to an address in a box is in the box, not in the Inbox, and sends no notification. Mail that also reached another of your addresses stays in the Inbox." <|
          if m.boxes.isEmpty then [ .text "No address is set aside." .body ] else m.boxes.map fun a => .col [ .text a .body, .identified s!"release-{a}" (.button "Release" .plain (if idle m then some (.boxAsk a false) else none)) ] ] ++
      (if others.isEmpty then [] else [ .section "Set another aside" "The addresses mail has come to." (others.map fun a => .identified s!"box-{a}" (.button a .plain (if idle m then some (.boxAsk a true) else none))) ]),
      sortAlert m ]
    (largeTitle := false) (depth := 2)

def leaveView (m : Model) : H :=
  let now' := m.leaving'.filter fun l => match l.offer.way with | .oneClick _ => true | _ => false
  let self := m.leaving'.filter fun l => match l.offer.way with | .oneClick _ => false | _ => true
  .screen "Unsubscribe" (some (.page .none))
    [ problems m,
      if m.leaving'.isEmpty then .empty "No list to leave here" "envelope.badge" (if m.leftOut == 0 then "None of these messages offers a proper way to unsubscribe." else s!"{plural m.leftOut "message looks" "messages look"} wrong or like phishing, and nothing is sent to whoever wrote {if m.leftOut == 1 then "it" else "them"}.") [] else
      .list <|
      (if now'.isEmpty then [] else [ .section "With one tap" "" (now'.map (fun l => .col [ .text l.who .body, quiet (.text (if l.result.isEmpty then s!"asks {l.offer.goesTo}" else l.result) .caption) ]) ++
          when' (now'.any (·.result.isEmpty)) (.identified "leave-all" (.button s!"Unsubscribe from {now'.length}" .primary (some .leaveAllAsk)))) ]) ++
      (if self.isEmpty then [] else [ .section "On a page, or by mail" "Open the message, and Unsubscribe is under “Sender, list and address”." (self.map fun l =>
          .identified s!"open-{l.id}" (Html.navigates (.button s!"{l.who} · {l.offer.goesTo}" .plain (some (.openOther l.id))))) ]) ++
      (if m.leftOut == 0 then [] else [ .section "" "" [ .text s!"{plural m.leftOut "message was" "messages were"} left out, for looking wrong or like phishing." .footnote ] ]),
      sortAlert m ]
    (largeTitle := false) (depth := 1)

end MV
