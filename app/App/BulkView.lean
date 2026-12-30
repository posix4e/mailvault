import App.Compose

/-! # Everything from…: the sheet, and the Inbox by sender

The sheet shows how far the search has come while it runs; once it is whole, each address with its count and a checkbox,
where the mail is, what it leaves alone with a switch to take it in, its dates and three subjects, and how each address can
be unsubscribed from. Each button names the number it would change; keys 1 to 4 press them and Return the first: Unsubscribe
and mark done where there is a way off, otherwise Done. Esc closes it (BULK-01, BULK-02, BULK-03, BULK-05). Everything on it
was worked out in `App.Bulk` when something changed, never here. -/

namespace MV
open Lean LeanNative
open Vault.Bulk (Action Include)

private abbrev H := Html Msg
private def quiet (h : H) : H := Html.tone .secondary h
private def when' (c : Bool) (h : H) : List H := if c then [h] else []
private def idle (m : Model) : Bool := m.busy.isEmpty

def dayText (m : Model) (t : Nat) : String := let c := civil m.zone t; s!"{c.date} {c.year}"

/-- Where what was found is, in words: only the places that have any. -/
def whereText (w : Vault.Bulk.Where) : String :=
  let parts := [("in the Inbox", w.inbox), ("in boxes", w.boxed), ("done", w.done), ("to read", w.toread), ("snoozed", w.snoozed),
                ("kept", w.kept), ("in Recently expired", w.expired)]
  ", ".intercalate (parts.filterMap fun (p, n) => if n == 0 then none else some s!"{num n} {p}")

/-- What is never touched, whatever is ticked: Junk, Sent and the owner's own. -/
def neverText (l : Vault.Bulk.Left) : String :=
  let parts := [("in Junk", l.junk), ("sent by you", l.sent), ("from your own addresses", l.own)]
  ", ".intercalate (parts.filterMap fun (p, n) => if n == 0 then none else some s!"{num n} {p}")

/-- How a list is left, in words. -/
def wayText (l : Leaving) : String :=
  match l.offer.way with
  | .oneClick _ => s!"{l.who}: with one tap, at {l.offer.goesTo}"
  | .page _ => s!"{l.who}: on its page, at {l.offer.goesTo}"
  | .mail .. => s!"{l.who}: by a mail to {l.offer.goesTo}"

/-- Expire asks first, naming how many and the 7 days (BULK-05). Over the sheet when the sheet asked. -/
def bulkAlert (m : Model) : H :=
  match m.ask with
  | .bulk n target =>
    .alert s!"Expire {num n}?" s!"{if target.isEmpty then "They leave" else s!"The mail from {target} leaves"} every list. It can be restored from Recently expired for 7 days, and is then erased. Undo brings it all back."
      [.button s!"Expire {num n}" .destructive (some .bulkSure), .button "Cancel" .cancel (some .dismiss)]
  | _ => .spacer

/-- Unsubscribed, and "After unsubscribing" says expire or ask: what about the mail already here (UNS-08). -/
def leaveAlert (m : Model) : H :=
  match m.ask with
  | .afterLeave target _ true =>
    .alert s!"Unsubscribed from {target}" "What about its mail already here?"
      [.button "Mark done" .primary (some (.leaveThen false)), .button "Expire" .destructive (some (.leaveThen true)), .button "Leave it" .cancel (some .dismiss)]
  | .afterLeave target _ false =>
    .alert s!"Expire the mail from {target}?" "You unsubscribed. Its mail in the Inbox leaves every list, can be restored from Recently expired for 7 days, and is then erased. Undo brings it all back."
      [.button "Expire" .destructive (some (.leaveThen true)), .button "Leave it" .cancel (some .dismiss)]
  | _ => .spacer

/-- Where a list's later mail goes, in words, as the picker offers it (UNS-05). -/
def WRITE_AGAIN : List (String × String) := [("junk", "Junk"), ("done", "Done"), ("expire30", "Expiring for 30 days")]

/-- "If they write again": where what a list sends after it was left goes, for the next Unsubscribe (UNS-05). -/
def writeAgainPicker (m : Model) : H :=
  .identified "write-again" (.picker "If they write again" (WRITE_AGAIN.map (·.2)) ((WRITE_AGAIN.map (·.1)).idxOf? m.writeAgain |>.getD 0)
    (fun i => .writeAgain ((WRITE_AGAIN[i]?.map (·.1)).getD "junk")))

/-- A switch that takes in what is left alone, when there is any of it or it is ticked. -/
private def includeSwitch (id label : String) (n : Nat) (on : Bool) (set : Bool → Include) : List H :=
  when' (n > 0 || on) (.identified s!"include-{id}" (.toggle (if n == 0 then s!"Include {label}" else s!"Include {num n} {label}") on (fun b => .findInclude (set b))))

/-- "Everything from…" over whatever is on the screen (BULK-01, BULK-02). -/
def findingSheet (m : Model) : H :=
  match m.finding with
  | none => .spacer
  | some f =>
    let d := f.marking
    let inc := f.ticked
    let w := d.where'
    let senders := f.everyone.take f.window
    let buttons := f.buttons.zipIdx.map fun ((a, label, on), i) =>
      let role : ButtonRole := if a.expires then .destructive else if a == f.first then .primary else .plain
      -- Return is the first, as decision 6 has it; the others keep their place's number
      Html.key (if a == f.first then "return" else toString (i + 1)) (.identified s!"find-{i + 1}" (.button label role (if on then some (.findGo a) else none)))
    let body : List H :=
      if !f.ready then [ .identified "finding" (.progress f.words) ] else
      [ .identified "found" (.text f.words .headline) ] ++
      when' (f.capped) (quiet (.text "There may be more: the next action finds them." .footnote)) ++
      when' (!(whereText w).isEmpty) (.identified "found-where" (.text (whereText w).capitalize .subheadline)) ++
      (match d.oldest, d.newest with
       | some o, some n => [ quiet (.text (if dayText m o == dayText m n then s!"On {dayText m n}" else s!"From {dayText m o} to {dayText m n}") .caption) ]
       | _, _ => []) ++
      f.subjects.map (fun s => quiet (.text (if s.isEmpty then "(no subject)" else s) .caption)) ++
      when' (d.change > 10000 || f.expiring.change > 10000)
        (Html.tone .warning (.text "Over 10,000 at once: every device, this one too, then fetches its mail again from the newest." .footnote)) ++
      -- Gmail is asked a few hundred at a time, so its inbox follows later (BULK-11)
      when' (m.prefs.gmailArchive && max d.change f.expiring.change > Vault.Bulk.PART)
        (quiet (.text "Archive in Gmail is on: Gmail follows some hundreds a minute, so its inbox may take a while to catch up." .footnote))
    -- Block, among the first buttons when the sheet was opened for it, otherwise at the end (BULK-13)
    let block : List H :=
      (match f.blockLabel m with
       | some label => [ .identified "find-block" (.button label .destructive (if idle m then some (.findGo .block) else none)) ]
       | none => []) ++
      when' (f.ready && !(f.blockWords m).isEmpty) (.identified "block-words" (quiet (.text (f.blockWords m) .caption)))
    let lists : List H :=
      if !f.ready then [] else
      [ .section "From" "Untick an address to leave its mail out."
          (senders.map (fun (a, n) => .identified s!"from-{a}" (.toggle s!"{a} · {num n}" (!f.off.contains a) (Msg.findSender a))) ++
           when' (f.everyone.length > senders.length)
             (.identified "find-more-senders" (.button s!"Show more: {plural (f.everyone.length - senders.length) "address" "addresses"} more" .plain (some .findMoreSenders))) ++
           (match f.wider, f.results with
            | some t, false => [ .identified "find-wider" (.button s!"The whole {t.label}" .plain (some .findWider)) ]
            | _, _ => []))] ++
        -- a rule for what they send from now on, made with the action (RULE-01)
        (if f.results then [] else [ .section "And from now on" (match f.rulable m, f.eachWords m with
            | [], "" => "Shared providers and your own addresses and domains are never ruled."
            | [], w => w
            | ws, w =>
              let names := if ws.length ≤ 5 then ", ".intercalate ws else s!"{", ".intercalate (ws.take 3)} and {num (ws.length - 3)} more"
              s!"A rule for {names}, shown in Settings, under Rules, where it can be removed.{if w.isEmpty then "" else " " ++ w}")
          (if (f.rulable m).isEmpty then [] else
           [ .identified "from-now-done" (.toggle "And from now on, mark new mail done" (f.fromNow == "done") (fun b => .findFromNow (if b then "done" else ""))),
             .identified "from-now-expire" (.toggle "And from now on, new mail expires in 30 days" (f.fromNow == "expire30") (fun b => .findFromNow (if b then "expire30" else ""))) ]) ]) ++
      [ .section "Left alone" (let n := neverText d.left; if n.isEmpty then "" else s!"Never touched: {n}.")
          (includeSwitch "toread" "to read" w.toread inc.toread (fun b => { inc with toread := b }) ++
           includeSwitch "snoozed" "snoozed" w.snoozed inc.snoozed (fun b => { inc with snoozed := b }) ++
           includeSwitch "kept" "kept (Expire never takes them)" w.kept inc.kept (fun b => { inc with kept := b }) ++
           includeSwitch "boxed" "in boxes" w.boxed inc.boxed (fun b => { inc with boxed := b }) ++
           includeSwitch "contacts" "from your contacts" (max d.left.contact f.blocking.left.contact) inc.contacts (fun b => { inc with contacts := b }) ++
           when' (d.left.toread + d.left.snoozed + d.left.kept + d.left.boxed + d.left.contact == 0 && !inc.toread && !inc.snoozed && !inc.kept && !inc.boxed && !inc.contacts)
             (quiet (.text "Nothing found is left alone." .caption))),
        .section "Unsubscribe" ""
          (if !f.looksIn then [ .progress "Looking at the newest mail" ] else
           (if f.leaving.isEmpty then [ quiet (.text (if f.offers.isEmpty then "Its newest mail offers no way to unsubscribe." else "None of the addresses ticked offers a way to unsubscribe.") .caption) ]
            else f.leaving.map fun l => .text (wayText l) .caption) ++
           when' (!f.leaving.isEmpty) (writeAgainPicker m) ++
           when' (f.offers.length > f.leaving.length)
             (quiet (.text s!"{plural (f.offers.length - f.leaving.length) "list is" "lists are"} not left: {if f.offers.length - f.leaving.length == 1 then "its address is" else "their addresses are"} left out." .caption)) ++
           when' (f.unlooked > 0)
             (quiet (.text s!"The newest mail of the {num LOOKS} addresses with the most was looked at; {plural f.unlooked "address was" "addresses were"} not, and {if f.unlooked == 1 then "is" else "are"} not unsubscribed from." .caption)) ++
           when' (f.wrong > 0) (quiet (.text s!"{plural f.wrong "message looks" "messages look"} wrong or like phishing: nothing is sent to whoever wrote {if f.wrong == 1 then "it" else "them"}." .caption))) ] ++
        (if f.toBlock || f.results || block.isEmpty then [] else [ .section "Block" "" block ])
    .sheet (if f.results then s!"All found for {f.label}" else s!"Everything from {f.label}") (some .findClose)
      ([ .col <| body ++ when' (!m.error.isEmpty) (.identified "error" (Html.tone .negative (.text m.error .footnote))),
         .col ((if f.toBlock then block else []) ++ buttons) ] ++
       (if lists.isEmpty then [] else [ .list lists ]) ++
       [ .button "Close" .cancel (some .findClose), bulkAlert m ])
      (size := .large)

/-- A row's action that is only in its menu; with no message, shown and not to be pressed. -/
private def menuItem (id label symbol : String) (tone : Tone) (msg : Option Msg) : H :=
  .decorated { menu := true, symbol, tone } (.identified id (.button label .plain msg))

/-- By sender's choice: the Inbox, or all mail (BULK-12). -/
def BY_SENDER : List String := ["Inbox", "All mail"]

/-- The Inbox by sender, the most first, each with its count; a tap shows everything from it (BULK-09). Or all mail by
sender, each with how many it sent and how many are still in the Inbox; a tap shows everything from it, where it can be
marked done, unsubscribed from, expired or ruled (BULK-12). Either shows its senders as they are counted, the most so
far first, under the line that says how far it came; what acts on a group's mail as counted waits for the whole count,
and everything from a sender, which looks through all of it, does not. -/
def bySenderView (m : Model) : H :=
  let soFar := m.groupedSoFar
  let row (g : Group) : H :=
    let n := g.ids.size
    .identified s!"sender-{g.address}" <| .col <|
      [ .row [ Html.navigates (.button (if g.name.isEmpty then g.address else g.name) .plain (some (.findFrom g.address))), .spacer,
               quiet (.text s!"{num n} in the Inbox" .caption) ] ] ++
      when' (!g.name.isEmpty) (quiet (.text g.address .caption2)) ++
      [ menuItem s!"group-done-{g.address}" (if soFar then "Mark done once all are counted" else s!"Mark {num n} done") "checkmark" .positive
          (if soFar then none else some (.groupDone g.address)),
        menuItem s!"group-leave-{g.address}" (if soFar then "Unsubscribe once all are counted" else "Unsubscribe and mark done") "envelope.badge.shield.half.filled" .warning
          (if soFar then none else some (.groupLeave g.address)),
        menuItem s!"group-find-{g.address}" "Everything from this sender…" "person.crop.rectangle.stack" .standard (some (.findFrom g.address)) ]
  -- the counts stand on one line with the address, so that what is said is said of that sender; that they are so far is
  -- said above the list, not on each row
  let allRow (g : Vault.Bulk.Sender) : H :=
    let counts := s!"{num g.sent} sent" ++ (if g.inbox > 0 then s!", {num g.inbox} in the Inbox" else "")
    .identified s!"sender-{g.address}" <| .col
      [ Html.navigates (.button (if g.name.isEmpty then g.address else g.name) .plain (some (.findFrom g.address))),
        quiet (.text (if g.name.isEmpty then counts else s!"{g.address} · {counts}") .caption) ]
  let more (total shown : Nat) : List H := when' (total > shown) (quiet (.text s!"and {plural (total - shown) "sender" "senders"} more" .caption))
  let inboxCounting := m.inboxGrouping
  let inbox : H := match m.grouped with
    | none => if m.busy.isEmpty && !inboxCounting then .empty "Not grouped yet" "person.2" "Pull down to group the Inbox by sender." [] else .spacer
    | some gs =>
      if gs.isEmpty && soFar && inboxCounting then .spacer else
      if gs.isEmpty && !soFar then .empty "The Inbox is done" "tray" "Choose All mail above to group the mail already dealt with." [] else
      let shown := gs.toList.take 200
      .list [ .section "" (if soFar then
            s!"{plural gs.size "sender" "senders"} so far, the most first. " ++
              (if inboxCounting then WAIT_INBOX else s!"Counting stopped: {pullWords m} to count the whole Inbox.")
          else s!"{plural gs.size "sender" "senders"}, the most first. Press long on one for Done all and Unsubscribe." ++
            if m.groupedPart then s!" Only the newest {num Vault.Bulk.LIMIT} of the Inbox were looked through: everything from a sender finds all of theirs." else "")
        (shown.map row ++ more gs.size shown.length) ]
  let allCounting := !m.allGrouping.isEmpty
  let all : H := match m.allSenders with
    | none => if m.allGrouping.isEmpty then .empty "Not grouped yet" "person.2" (if m.idiom == "mac" then "Click Refresh to group all mail by sender." else "Pull down to group all mail by sender.") [] else .spacer
    | some gs =>
      if gs.isEmpty && m.allSendersSoFar && allCounting then .spacer else
      if gs.isEmpty && !m.allSendersSoFar then .empty "Nothing to group" "tray" "There is no mail outside Junk, Recently expired and Sent." [] else
      let shown := gs.toList.take 200
      .list [ .section "" (if m.allSendersSoFar then
            s!"{plural gs.size "sender" "senders"} so far, the most first. A tap shows everything from one, all of it looked through." ++
              (if allCounting then "" else s!" Counting stopped: {pullWords m} to count all mail again.")
          else s!"{plural gs.size "sender" "senders"}, the most first. A tap shows everything from one, to mark it done, unsubscribe or make a rule.")
        (shown.map allRow ++ more gs.size shown.length) ]
  .screen "By sender" (some (.page .none))
    ((match refreshButton m (if m.bySenderAll then allCounting else inboxCounting) .regroup with | [] => [] | b => [ .toolbar b ]) ++ [ .col ([ .identified "by-sender-mode" (.picker "Group" BY_SENDER (if m.bySenderAll then 1 else 0) (fun i => .bySenderMode (i == 1))) ] ++
        when' (m.bySenderAll && m.allSenders.isSome && m.allSendersPart && !m.allSendersSoFar) (quiet (.text s!"From the newest {num Vault.Bulk.LIMIT} messages, apart from Junk, expired and Sent." .footnote)) ++
        -- grouping all mail is shown here alone, and the Inbox's grouping only with the Inbox chosen
        when' (m.bySenderAll && !m.allGrouping.isEmpty) (.progress m.allGrouping) ++
        when' (!m.bySenderAll && inboxCounting)
          (.progress (if m.inboxCounted > 0 then s!"{GROUPING_INBOX}: {num m.inboxCounted} counted" else GROUPING_INBOX)) ++
        -- the Inbox's grouping holds the busy line too, but says so above, and goes on when another action takes it
        when' (!m.busy.isEmpty && m.busy != GROUPING_INBOX) (.progress m.busy) ++ when' (!m.error.isEmpty) (.identified "error" (Html.tone .negative (.text m.error .footnote))) ++ [ doneText m ]) ] ++
     undoBar m ++
     [ if m.bySenderAll then all else inbox, findingSheet m, leaveAlert m ])
    (onRefresh := some .regroup) (largeTitle := false) (depth := 1)

end MV
