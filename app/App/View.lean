import App.RulesView

/-! # The screens -/

namespace MV
open Lean LeanNative

abbrev H := Html Msg

def quiet (h : H) : H := Html.tone .secondary h
def sym (s : String) (h : H) : H := Html.symbol s h
def wide (m : Model) : Bool := m.idiom != "phone"
def here (m : Model) : String := if m.idiom == "mac" then "this Mac" else if m.idiom == "pad" then "this iPad" else "this iPhone"
def some' (c : Bool) (h : H) : List H := if c then [h] else []
def idle (m : Model) : Bool := m.busy.isEmpty
/-- Each query in words, and under one that names a message whose it is and its subject (CLI-22). -/
def queryLines (queries abouts : List String) (style : TextStyle) : List H :=
  (List.range queries.length).zip queries |>.map fun (i, q) => match abouts[i]? with
    | some a => if a.isEmpty then .text q style else .col [ .text q style, quiet (.text a .footnote) ]
    | none => .text q style

/-- Single-letter keys, unless they are off on this device (QCK-01). A key without ⌘ or ⌃ is the field's while one is
typed in, so a letter never acts then (QCK-02). -/
def letters (m : Model) (ks : List String) : List String := if m.letters then ks else []
/-- No field is on the screen: ⌘A and ⇧⌘A, which a field being typed in would otherwise lose, are offered only then
(QCK-03). -/
def noField (m : Model) : Bool := m.look.isNone && m.editing.isNone && m.command.isNone && m.page == .none

/-! ## Locked -/

def lockedView (m : Model) : H :=
  .screen "MailVault" none
    [ .col <|
      [ .icon "lock.shield", .text "Open your vault" .title ] ++
      some' (!m.fixedOrigin) (.identified "origin" (.input .plain "Vault address" "https://" m.origin Msg.origin none)) ++
      [ .identified "passphrase" (.input .secure "Passphrase" "Passphrase" m.passphrase Msg.passphrase (some .unlock)),
        .identified "unlock" (.button "Unlock" .primary (if idle m && !m.passphrase.isEmpty && !m.origin.isEmpty then some .unlock else none)) ] ++
      some' (!m.busy.isEmpty) (.progress m.busy) ++
      some' (!m.error.isEmpty) (.identified "error" (Html.tone .negative (.text m.error .footnote))) ++
      some' (!m.me.isEmpty) (quiet (.text s!"The mail on {here m} is kept, sealed. The passphrase opens it again." .footnote)) ]

/-! ## A row -/

def rowTitle (r : Row) : String := match r.env with
  | some e => if r.sent then (match e.to with | p :: _ => "To " ++ (if p.name.isEmpty then p.address else p.name) | [] => "Sent")
      else if !e.sender.name.isEmpty then e.sender.name else if !e.sender.address.isEmpty then e.sender.address else "(no sender)"
  | none => if r.later then "…" else "Could not be opened"

def actButton (menu : Bool) (edge : Swipe) (id label symbol : String) (tone : Tone) (msg : Msg) : H :=
  .decorated { swipe := edge, menu, symbol, tone } (.identified id (.button label .plain (some msg)))

/-- A row's actions: each is an item of its menu, and the two the owner chose are also its swipes (ACT-09). -/
def rowActions (m : Model) (r : Row) (k : Marks) : List H :=
  let ids := [r.id]
  let edge (name : String) : Swipe := if m.prefs.swipeLeft == name then .trailing else if m.prefs.swipeRight == name then .leading else .none
  let b (name id label symbol : String) (tone : Tone) (msg : Msg) := actButton true (edge name) s!"{id}-{r.id}" label symbol tone msg
  if k.state == .expired then [ actButton true .trailing s!"restore-{r.id}" "Restore" "arrow.uturn.backward" .positive (.act .restore ids) ] else
  -- in Junk a swipe right is "Not junk", whatever else the swipes do (JUNK-04)
  let edge (name : String) : Swipe := if k.junk.isSome && edge name == .leading then .none else edge name
  let b (name id label symbol : String) (tone : Tone) (msg : Msg) := actButton true (edge name) s!"{id}-{r.id}" label symbol tone msg
  some' k.junk.isSome (actButton true .leading s!"notjunk-{r.id}" "Not junk" "tray.and.arrow.up" .positive (.notJunk ids)) ++
  [ if k.done.isSome then b "done" "undone" "Not done" "arrow.uturn.backward" .positive (.act .undone ids) else b "done" "done" "Done" "checkmark" .positive (.act .done ids) ] ++
  some' (!r.onlySent && k.junk.isNone) (if k.snooze.any (· > m.now) then b "snooze" "unsnooze" "Not snoozed" "clock.badge.xmark" .warning (.act .unsnooze ids)
    else b "snooze" "snooze" "Snooze" "clock" .warning (.snooze ids)) ++
  [ if k.toread.isSome then b "toread" "nottoread" "Not to read" "bookmark.slash" .tint (.act .untoread ids) else b "toread" "toread" "To read" "bookmark" .tint (.act .toread ids),
    b "keep" "keep" "Keep" "tray.full" .standard (.keep ids),
    b "expire" "expire" "Expire now" "trash" .negative (.expireAsk ids) ] ++
  -- all of this sender's mail, wherever it is: in the menu, and a swipe only when the owner chose "Everything from…" for one (BULK-01)
  (match r.env with
   | some e => some' (!r.onlySent && !e.sender.address.isEmpty)
       (actButton true (edge "bulk") s!"everything-{r.id}" "Everything from this sender…" "person.crop.rectangle.stack" .standard (.findFrom e.sender.address))
   | none => [])

  -- choosing a row (QCK-03): items of its menu, the current row's with x and ⇧⌘A, and ⌘A on all of them while no field
  -- is on the screen; and a ⌘-click or ⇧-click on the row. Only in the lists, not a search's results.
def chooseActions (m : Model) (r : Row) : List H :=
    if m.page != .none || m.look.isSome then [] else
    let here := m.current == some r.id || (m.current.isNone && (m.shown[0]?).map (·.1.id) == some r.id)
    let picked := m.picked.contains r.id
    [ Html.keys (if here then letters m ["x"] else []) (actButton true .none s!"choose-{r.id}" (if picked then "Not chosen" else "Choose") (if picked then "circle" else "checkmark.circle") .tint (.pick r.id)),
      Html.keys (if noField m then ["cmd+a"] else []) (actButton true .none s!"choose-all-{r.id}" "Choose all shown" "checklist" .standard .pickAll),
      Html.keys (if here && noField m then ["cmd+shift+a"] else []) (actButton true .none s!"choose-from-{r.id}" "Select all from here" "arrow.down.to.line" .standard (.pickFrom r.id)),
      Html.onClickWith "cmd" (.identified s!"cmd-click-{r.id}" (.button "Choose" .plain (some (.pick r.id)))),
      Html.onClickWith "shift" (.identified s!"shift-click-{r.id}" (.button "Choose to here" .plain (some (.pickTo r.id)))) ]

def rowView (m : Model) (r : Row) (k : Marks) : H :=
  let files := (r.env.map (·.attachments)).getD []
  let invites (a : Note) : Bool := a.type.toLower.startsWith "text/calendar" || a.type.toLower.startsWith "application/ics"
  let label := labelText (m.label r k)
  -- a chosen row says so: where the list stands beside the message it is not the list's selection, which is the open
  -- message's row alone (QCK-03, QCK-05)
  let marks := (if m.picked.contains r.id then ["chosen"] else []) ++ (if files.any (!invites ·) then ["📎"] else []) ++
    (if files.any invites then ["invitation"] else []) ++
    (match k.junk with | some w => [junkText w] | none => []) ++
    (if k.kept then ["kept"] else []) ++
    (match k.expires with | some e => if e ≤ m.now + WEEK then [s!"expires {shortTime m.zone m.now e}"] else [] | none => []) ++
    (match k.snooze with | some t => if t > m.now then [s!"back {shortTime m.zone m.now t}"] else [] | none => [])
  .identified s!"mail-{r.id}" <| .col <|
    [ .row ([ Html.navigates (.button (rowTitle r) .plain (some (if m.selecting then .pick r.id else .select r.id))), .spacer ] ++
        some' (!label.isEmpty) (Html.tone .negative (.text label .caption2)) ++
        some' k.toread.isSome (sym "bookmark.fill" (Html.tone .tint (.text "to read" .caption2))) ++
        [ quiet (.text (shortTime m.zone m.now r.arrived) .caption2) ]),
      .text (match r.env with | some e => if e.subject.isEmpty then "(no subject)" else e.subject | none => if r.later then "" else "This message was changed or damaged.") .subheadline ] ++
    some' ((r.env.map (!·.preview.isEmpty)).getD false) (quiet (.text ((r.env.map (·.preview)).getD "") .caption)) ++
    some' (!marks.isEmpty) (quiet (.text (" · ".intercalate marks) .caption2)) ++
    rowActions m r k ++ chooseActions m r

/-! ## Sheets and questions -/

def snoozeSheet (m : Model) : H :=
  if m.snoozing.isEmpty then .spacer else
  let chosen := atHour m.zone m.now m.days m.hour
  .sheet "When should this come back?" (some .closeSnooze)
    ([ .identified "snooze-later" (.button "Later today · in 3 hours" .plain (some (.snoozeAt (m.now + 3 * HOUR)))) ] ++
     m.times.map (fun (label, t) => .identified s!"snooze-{label}" (.button s!"{label} · {(civil m.zone t).clock}" .plain (some (.snoozeAt t)))) ++
     [ .divider,
       .identified "snooze-days" (.stepper "Days from now" m.days 1 1825 Msg.days),
       .identified "snooze-hour" (.stepper "Hour" m.hour 0 23 Msg.hour (detail := s!"{two m.hour}:00")),
       .identified "snooze-chosen" (.button s!"{longTime m.zone chosen}" .plain (some (.snoozeAt chosen))),
       quiet (.text "It leaves the list until then, and still expires on its date." .footnote) ])
    (size := .medium)

def keepSheet (m : Model) : H :=
  if m.keeping.isEmpty then .spacer else
  .alert (if m.keeping.length == 1 then "Keep this message?" else s!"Keep {m.keeping.length} messages?") "It stays past the day it would expire. It never goes sooner than it would have."
    (-- kept to be snoozed: only for as long as the snooze, or longer
     some' (reaches 365) (.identified "keep-year" (.button "A year" .plain (some (.keepFor (some 365))))) ++
     some' (reaches 1826) (.button "Five years" .plain (some (.keepFor (some 1826)))) ++
    [ .identified "keep-forever" (.button "Forever" .primary (some (.keepFor none))), .button "Cancel" .cancel (some .closeKeep) ])
where
  reaches (days : Nat) : Bool := m.thenSnooze.all (· < m.now + days * DAY)

/-- The host a link goes to, which is what decides: its words are the sender's. -/
def hostOf (url : String) : String :=
  let rest := (url.splitOn "://").getD 1 url
  let host := ((rest.splitOn "/").headD "").splitOn "?" |>.headD ""
  (host.splitOn "@").getLastD host

def askView (m : Model) : H :=
  let cancel : H := .button "Cancel" .cancel (some .dismiss)
  match m.ask with
  | .none | .discard _ | .unsure _ | .again _ => .spacer
  | .toJunk .. | .block _ | .box .. | .leaveList _ | .leaveAll | .afterLeave .. | .returnRule .. | .removeRule .. => sortAlert m
  | .sweep n toread =>
    let stay := if toread == 0 then "" else s!" {plural toread "message" "messages"} to read {if toread == 1 then "stays" else "stay"}."
    if n == 0 then .alert "Nothing to mark done" s!"There is nothing here that Done all would take.{stay}" [.button "OK" .cancel (some .dismiss)] else
    .alert s!"Mark {n} done?" s!"They leave {match m.lst with | .box a => s!"the box of {a}" | _ => "the Inbox"} on every device. Undo brings them back.{stay}" [.button "Mark done" .primary (some .sweep), cancel]
  | .signOut =>
    let drafts := (m.papers.filter Paper.dirty).length
    let waiting := (if m.held.ops.isEmpty then "" else s!" {plural m.held.ops.length "action has" "actions have"} not reached the vault yet, and will be lost.") ++
      (if drafts == 0 then "" else s!" {plural drafts "draft has" "drafts have"} not reached the vault yet, and will be lost.")
    let its := (m.devices.filter fun d => d.kind == "assistant" && d.on == some m.me).map (·.name)
    let waiting := waiting ++ if its.isEmpty then "" else s!" The assistants set up on it stop too: {", ".intercalate its}."
    let away := if m.net == .ok then "" else s!" There is no connection, so {here m} must still be removed from another device."
    .alert "Sign out?" s!"This removes the mail and the keys from {here m} and ends its access to the vault. Lock keeps it.{waiting}{away}"
      [.button "Sign out" .destructive (some .signOut), cancel]
  -- asked from the sheet, it is over the sheet (BULK-05)
  | .bulk .. => if m.finding.isSome then .spacer else bulkAlert m
  | .restoreAll n =>
    -- one action takes 25,000 at most: more than that is said, and the rest stays for the next (BULK-05)
    if n > Vault.Bulk.LIMIT then
      .alert s!"Restore the newest {num Vault.Bulk.LIMIT} of {num n}?" s!"They come back to where they were. The other {num (n - Vault.Bulk.LIMIT)} stay in Recently expired: Restore all again for them."
        [.button "Restore" .primary (some .bulkRestore), cancel]
    else
    .alert (if n == 0 then "Restore all?" else s!"Restore all {num n}?") "Everything in Recently expired comes back to where it was."
      [.button "Restore all" .primary (some .bulkRestore), cancel]
  | .expire ids =>
    .alert (if ids.length == 1 then "Expire this message now?" else s!"Expire {ids.length} messages now?") "It leaves every list. It can be restored from Recently expired for 7 days, and is then erased."
      [.button "Expire now" .destructive (some (.act .expire ids)), cancel]
  | .link url false => .alert s!"Open {hostOf url}?" "This message looks like phishing. The link may ask for a password, and whoever wrote it would have it."
      [.button "Go on" .destructive (some .openLink), cancel]
  | .link url true => .alert (hostOf url) url [.button "Open" .primary (some .openLink), .button "Copy" .plain (some .copyLink), cancel]
  | .revoke id name =>
    let its := (m.devices.filter fun d => d.kind == "assistant" && d.on == some id).map (·.name)
    .alert s!"Remove {name}?" ((if its.isEmpty then "" else s!"The assistants set up on it go too: {", ".intercalate its}. ") ++ "It can do nothing at the vault from now on, and opens no mail that arrives afterwards. A lost device may still show the mail it already had.")
      [.button "Remove" .destructive (some .revoke), cancel]
  | .late _ til =>
    .alert "It expires before then" s!"This message would be gone before {longTime m.zone til}. Keep it to snooze it."
      [.button "Keep and snooze" .primary (some .keepToSnooze), cancel]
  | .startAtLogin =>
    .alert "Start MailVault when you log in?" "It then gets your mail with no window open, and shows how it is in the menu bar. You can change this in Settings."
      -- not the one that Return chooses: it comes up by itself, and whoever is typing would say yes to it unread
      [.button "Start at login" .plain (some (.atLogin true)), .button "Not now" .cancel (some .dismiss)]

/-! ## The list -/

def mailboxesView (m : Model) : List H :=
  let drafts := Html.chosen (wide m && m.atDrafts) (.identified "box-drafts" (Html.navigates (.button (if m.papers.isEmpty then "Drafts" else s!"Drafts · {m.papers.length}") .plain (some .drafts))))
  let boxes := m.boxes.map fun a => Html.chosen (wide m && !m.atDrafts && m.lst == .box a) (Html.symbol "archivebox" (.identified s!"box-{a}" (Html.navigates (.button a .plain (some (.goTo (.box a)))))))
  let bySender := Html.chosen (wide m && m.page == .bySender) (Html.symbol "person.2" (.identified "box-by-sender" (Html.navigates (.button "By sender" .plain (some .groupInbox)))))
  (fun (ls : List H) => ls.take 1 ++ [bySender] ++ (ls.take 5).drop 1 ++ [drafts] ++ ls.drop 5 ++ boxes) <| Lst.every.map fun l =>
    let n := m.count l
    Html.chosen (wide m && !m.atDrafts && l == m.lst && m.cutNow.isNone && (m.look.bind (·.split)).isNone) (.identified s!"box-{l.key}" (Html.navigates (.button (if n == 0 then l.title else s!"{l.title} · {n}") .plain (some (.goTo l)))))

/-- The splits: those built in, and those pinned, each with what it found when it last looked through everything (SPL-01). -/
def splitsSection (m : Model) : H :=
  let here' := wide m && !m.atDrafts && m.look.isNone
  .section "Splits" ""
    (Cut.every.map (fun c => Html.chosen (here' && m.cutNow == some c) (sym (match c with | .people => "person" | .automated => "gearshape.2" | .invites => "calendar")
        (.identified s!"split-{c.key}" (Html.navigates (.button c.title .plain (some (.cutTo c))))))) ++
     m.splits.map fun s =>
      let label := match m.splitCounts.lookup s.id with
        | some (n, at') => s!"{s.line} · {n} ({shortTime m.zone m.now at'})"
        | none => s.line
      Html.chosen (wide m && (m.look.bind (·.split)) == some s.id) (sym "pin" (.identified s!"split-{s.id}" (Html.navigates (.button label .plain (some (.openSplit s.id)))))))

def mailboxesSheet (m : Model) : H :=
  if !m.mailboxes then .spacer else .sheet "Mailboxes" (some .closeMailboxes) [ .list [ .section "" "" (mailboxesView m), splitsSection m ] ]

def statusText (m : Model) : String :=
  let count := match m.cutNow with
    -- what this device holds of it, and that there may be more further back (SPL-05)
    | some _ => plural m.shown.size "message" "messages" ++ if (m.edge m.lst).isSome then " so far" else ""
    | none => plural (m.count m.lst) "message" "messages"
  if m.net == .offline then s!"{count} · no connection" else if m.net == .signIn then s!"{count} · sign in again" else count

/-- What comes and goes above the list stands in one column, so that the list is always the same child and keeps its place. -/
def linesView (m : Model) : H :=
  .col <|
    some' m.fetching (.progress "Fetching mail") ++
    some' (!m.busy.isEmpty) (.progress m.busy) ++
    some' (!m.error.isEmpty) (.identified "error" (Html.tone .negative (.text m.error .footnote))) ++
    [ doneText m ] ++
    some' (m.net == .signIn) (.identified "sign-in" (.button "Sign in again" .plain (if idle m then some .signIn else none))) ++
    (match m.labelled.length with
      | 0 => []
      | n => [ .row [ .identified "labelled" (.text s!"{n} {if n == 1 then "looks" else "look"} like spam or phishing" .footnote), .spacer,
                      .identified "move-to-junk" (.button s!"Move {n} to Junk" .plain (if idle m then some .labelled else none)) ] ]) ++
    suggestionView m ++
    -- how many are chosen, over the list, as the bar at its foot has room only for its buttons (QCK-03)
    some' (!m.picked.isEmpty) (.identified "chosen-count" (Html.tone .tint (.text s!"{m.chosen.length} chosen" .footnote))) ++
    [ .identified "status" (quiet (.text (statusText m) .caption2)) ]

/-- A vault that has never held mail (LST-20). -/
def neverHeld (m : Model) : Bool := !m.fetching && m.held.rows.isEmpty && m.held.floor.isNone && m.counts.all (·.2 == 0) && m.held.seq == 0

def emptyView (m : Model) : H :=
  if let some c := m.cutNow then
    .empty "Nothing here" "tray" (match c with
      | .people => "Inbox mail from your contacts shows here." | .automated => "Inbox mail that no person wrote shows here: lists, notices and automatic replies."
      | .invites => "Inbox mail with an invitation shows here.") [] else
  if m.lst == .inbox && neverHeld m then
    .empty "Your vault is empty" "tray" "Mail that arrives from now on shows here. To bring your mail over from the MailVault you have now, run \"mvault import\" on your Mac. Nothing is copied until you do." []
  else .empty "Nothing here" "tray" (if m.lst == .inbox then "The Inbox is done." else "") []

def listBody (m : Model) : List H :=
  let rows := m.shown
  let seen := m.drawn
  let more := rows.size > m.window || (m.edge m.lst).isSome
  let foot : H :=
    if m.paging then .progress "Fetching older mail"
    else if more then .identified "older" (.button "Older mail" .plain (some .older))
    else if m.net != .ok then quiet (.text "Older mail needs a connection." .caption)
    else quiet (.text "That is all." .caption)
  [ linesView m,
    if rows.isEmpty && !more then (if m.fetching || m.paging then .spacer else emptyView m)
    -- where the list stands beside the message only the open message's row is its selection, so that LeanNative, which
    -- brings into view a row newly selected alone, keeps it in view as j and k move it over chosen rows (QCK-05); a
    -- phone, whose list never stands beside a message, shows the chosen rows as selected
    else .list [ .section "" "" (seen.toList.map (fun (r, k) => Html.chosen (if wide m then m.open' == some r.id else m.picked.contains r.id) (rowView m r k)) ++ [ foot ]) ] ]

/-- The chosen rows' bar, in place of the Undo bar while any is chosen: what can be done to all of them, each with the key
it has for one message; how many are chosen stands over the list (QCK-03). -/
def pickedBar (m : Model) : List H :=
  if m.picked.isEmpty then [] else
  let lists := m.chosenLists.length
  let b (symbol id label : String) (ks : List String) (msg : Msg) : H := sym symbol (Html.keys ks (.identified id (.button label .plain (if idle m then some msg else none))))
  -- what the list offers, as the open message's bar does there: Restore in Recently expired, Not done in Done
  let first : List H :=
    if m.lst == .expired then [ b "arrow.uturn.backward" "chosen-restore" "Restore" [] .pickedRestore ]
    else [ if m.lst == .done then b "arrow.uturn.backward" "chosen-undone" "Not done" (letters m ["e"]) .pickedUndone
           else b "checkmark" "chosen-done" "Done" (letters m ["e"]) .pickedDone,
           b "trash" "chosen-expire" "Expire" (letters m ["#"]) .pickedExpire ] ++
      some' (lists > 0) (b "envelope.badge.shield.half.filled" "chosen-unsubscribe" s!"Unsubscribe from {lists}" [] .pickedLeave)
  [ .toolbar (first ++
      [ b "person.crop.rectangle.stack" "chosen-everything" "Everything from these senders…" (letters m ["u"]) .pickedEverything ] ++
      -- the last one chosen and every row below it (QCK-03)
      (match m.anchor with
        | some a => [ sym "arrow.down.to.line" (.identified "chosen-from-here" (.button "Select all from here" .plain (some (.pickFrom a)))) ]
        | none => []) ++
      -- while a message is written beside the list Escape is the editor's Back first (QCK-06)
      [ sym "xmark" (Html.keys (if m.editing.isNone then ["escape"] else []) (.identified "let-go" (.button "Let go" .plain (some .letGo)))) ]) (placement := .bottom) ]

/-- ⌘K's bar: a field that has the keyboard as it opens, and what it finds, filtered as it is typed. Up, down and Return
reach the list over the field; Escape closes it (QCK-04). -/
def commandSheet (m : Model) : H :=
  match m.command with
  | none => .spacer
  | some c =>
    .sheet "Commands" (some .commandClose)
      [ Html.autofocus (.identified "command-field" (.input .plain "Command" "An action, a place, or done from:someone" c.typed Msg.commandText (some .commandRun))),
        .row [ sym "chevron.up" (Html.keyOverField "up" (.identified "command-up" (.button "Previous" .plain (some (.commandMove false))))),
               sym "chevron.down" (Html.keyOverField "down" (.identified "command-down" (.button "Next" .plain (some (.commandMove true))))), .spacer,
               Html.keyOverField "return" (.identified "command-go" (.button "Go" .primary (if c.shown.isEmpty then none else some .commandRun))) ],
        if c.shown.isEmpty then quiet (.text "Nothing has that name. A sender, a list or a search opens Everything from…: from:maya@example.com, list:news@example.com, done from:@shop.example." .footnote)
        else .list [ .section "" "" (c.shown.zipIdx.map fun (e, i) =>
          Html.chosen (i == c.at') (.identified s!"command-{i}" (.button e.label .plain (some (.commandPick i))))) ] ]

/-- How far a search looked, so that "nothing" is never said while there is more (SRCH-06). -/
def lookedText (m : Model) (l : Look) : String :=
  let found := match l.ids.size with | 0 => "Nothing found" | n => s!"{plural n "message" "messages"} found"
  let far := if l.total == 0 then "" else s!" of {l.total}"
  if l.running then s!"{if l.ids.isEmpty then "Looking" else found}: {l.looked}{far} looked through"
  else if l.whole then s!"{found}. All {l.total} looked through."
  else s!"{found} so far, in the newest {l.looked}{far}" ++ (match l.oldest with | some t => s!", back to {(civil m.zone t).date} {(civil m.zone t).year}." | none => ".")

/-- Under a search's results: all of them can be acted on, once it looked through everything (BULK-08). -/
def resultsBar (m : Model) (l : Look) : List H :=
  match l.bar with
  | some (d, e, n) =>
    let parts := some' (d > 0) (.identified "all-done" (.button s!"Done {num d}" .plain (if idle m then some .findResults else none))) ++
      some' (e > 0) (.identified "all-expire" (.button s!"Expire {num e}" .plain (if idle m then some .findResults else none))) ++
      some' (n > 0) (.identified "all-lists" (.button s!"Unsubscribe from {plural n "list" "lists"}" .plain (if idle m then some .findResults else none)))
    if parts.isEmpty then [] else [ .identified "results-bar" (.row (parts.intersperse (quiet (.text "·" .caption)))) ]
  | none =>
    some' (!l.asked.isEmpty && !l.running && !l.whole && !l.ids.isEmpty && bulkable m.zone l.asked)
      (.identified "look-all" (.button "Look through all mail, to act on all of it" .plain (some .lookAll)))

/-- Closes the message open beside a list or a search, with Escape (QCK-06). Not while something is written
there: Escape is then the editor's Back, which keeps the draft. -/
def closeOpen (m : Model) : List H :=
  some' (wide m && m.open'.isSome && m.picked.isEmpty && m.editing.isNone)
    (sym "xmark" (Html.key "escape" (.identified "close-message" (.button "Close message" .plain (some .close)))))

def findView (m : Model) (l : Look) (root : Bool) : H :=
  -- what left the lists since it was found is not shown (SRCH-09); however many were found, a hundred more at a time are
  -- drawn, and no more are looked at than that
  let shown : Array (Row × Marks) := Id.run do
    let mut out := #[]
    for id in l.ids do
      if out.size > l.window then break
      if let some r := m.held.rows[id]? then
        let k := m.held.marks r
        if l.draws r k m.now then out := out.push (r, k)
    return out
  let more := shown.size > l.window
  let rows := (shown.extract 0 l.window).toList
  .screen (if l.junk then "Search Junk" else match m.splitOf l with | some s => s.line | none => "Search") (some .findEnd)
    ([ .col <|
        -- the field takes the keyboard as Search opens, not each time it is back on the screen after a result (QCK-02)
        [ (if l.asked.isEmpty then Html.autofocus else id) (.identified "find" (.input .plain "Search mail" "Words, from:maya, has:attachment" l.typed Msg.findText (some .findNow))),
          .identified "find-now" (.button "Search" .primary (if l.typed.trimAscii.isEmpty then none else some .findNow)) ] ++
        some' l.running (.progress "") ++
        some' (!m.error.isEmpty) (.identified "error" (Html.tone .negative (.text m.error .footnote))) ++
        [ doneText m,
          if l.asked.isEmpty then quiet (.text "All mail is searched, except Junk. \"a phrase\" · -without · from: to: subject: list: · before:2026-12-24 after:2025 · has:attachment has:invite · is:done is:kept is:toread · in:sent in:junk. Of a long message only the beginning is searched." .footnote)
          else .identified "looked" (quiet (.text (lookedText m l) .caption)) ] ++
        (match m.splitOf l with
         | some s => [ .row [ sym "checklist.checked" (.identified "split-done-all" (.button "Done all…" .plain (if idle m then some (.findQuery s.query) else none))), .spacer,
                              sym "pin.slash" (.identified "unpin" (.button "Unpin" .plain (if idle m then some (.unpinSplit s.id) else none))) ] ]
         | none => some' (m.canPin l) (sym "pin" (.identified "pin" (.button "Pin as split" .plain (if idle m then some .pinSplit else none))))) ++ resultsBar m l ] ++ undoBar m ++
     [ .list [ .section "" "" (rows.map (fun (r, k) => Html.chosen (!root && m.open' == some r.id) (rowView m r k)) ++
        some' more (.identified "show-more" (.button "Show 100 more" .plain (some .lookWindow))) ++
        some' (!l.asked.isEmpty && !l.running && !l.whole) (.identified "look-further" (.button "Look further back" .plain (some .findMore)))) ],
       snoozeSheet m, keepSheet m, if m.open'.isNone || wide m then askView m else .spacer,
       if m.open'.isNone || wide m then findingSheet m else .spacer, commandSheet m,
       .toolbar (closeOpen m ++ some' (wide m) (sym "command" (Html.key "cmd+k" (.identified "commands" (.button "Commands" .plain (some .command)))))) ])
    (largeTitle := false) (depth := if root then 1 else 0)

def listView (m : Model) (root : Bool) : H :=
  let inbox := m.lst == .inbox && m.cutNow.isNone
  let leading : List H := if root && inbox then [ .toolbar [ sym "tray.2" (.identified "mailboxes" (.button "Mailboxes" .plain (some .openMailboxes))) ] (placement := .leading) ] else []
  let arrow (next : Bool) (symbol key id label : String) (ks : List String) : H :=
    .decorated { symbol, key, keys := ks } (.identified id (.button label .plain (if (m.beside next).isSome then some (.move next) else none)))
  -- j and k beside the arrows, Return opens the first when none is open, Escape closes the one that is (QCK-01)
  let arrows : List H := some' (wide m) (.toolbar ([ arrow false "chevron.up" "up" "previous" "Previous message" (letters m ["k"]),
      arrow true "chevron.down" "down" "next" "Next message" (letters m ["j"] ++ if m.open'.isNone then ["return"] else []) ] ++
      closeOpen m) (placement := .leading))
  let trailing : List H := [ .toolbar <| refreshButton m (m.syncing || m.fetching) .refresh ++
    some' m.cutNow.isSome (sym "checklist.checked" (.identified "done-all" (.button "Done all…" .plain (if idle m && !m.shown.isEmpty then some .cutAll else none)))) ++
    some' (inbox || (boxOf m).isSome) (sym "checklist.checked" (.identified "done-all" (.button "Done all" .plain (if idle m && m.count m.lst > 0 then some .sweepAsk else none)))) ++
    some' (m.lst == .expiring && !m.shown.isEmpty) (sym "tray.full" (.identified "keep-all" (.button "Keep all" .plain (some (.keep (m.shown.toList.map (·.1.id))))))) ++
    -- all of it, not only what this device holds of it (BULK-05)
    some' (m.lst == .expired) (sym "arrow.uturn.backward" (.identified "restore-all" (.button "Restore all" .plain (if idle m && m.count .expired > 0 then some .bulkRestoreAsk else none)))) ++
    [ sym "magnifyingglass" (Html.keys (letters m ["/"]) (Html.key "cmd+f" (.identified "search" (.button "Search mail" .plain (some .find))))) ] ++
    [ sym "square.and.pencil" (Html.keys (letters m ["c"]) (Html.key "cmd+n" (.identified "write" (.button "New message" .plain (some .write))))) ] ++
    -- ⌘K where there is room and most likely a keyboard (QCK-04); a phone chooses rows with Select, an iPad and a Mac
    -- with x, ⌘-click, ⇧-click and a row's menu (QCK-03)
    some' (wide m) (sym "command" (Html.key "cmd+k" (.identified "commands" (.button "Commands" .plain (some .command))))) ++
    some' (!wide m && (!m.shown.isEmpty || m.selecting)) (.identified "select" (.button (if m.selecting then "Cancel" else "Select") .plain (some .selectMode))) ++
    some' root (sym "gearshape" (Html.key "cmd+," (.identified "settings" (.button "Settings" .plain (some .settings))))) ]
  Html.key "cmd+shift+n" <|
  .screen ((m.cutNow.map (·.title)).getD m.lst.title) (if root && !inbox then some (.goTo .inbox) else none)
    (leading ++ arrows ++ trailing ++ (if m.picked.isEmpty then undoBar m else pickedBar m) ++ listBody m ++ (if root then [ mailboxesSheet m ] else []) ++
      [ snoozeSheet m, keepSheet m, if m.open'.isNone || wide m then askView m else .spacer, if m.open'.isNone || wide m then findingSheet m else .spacer, commandSheet m ])
    (onRefresh := some .refresh) (depth := if root && !inbox then 1 else 0)

/-! ## A message -/

def who (p : Person) : String := if p.name.isEmpty then p.address else s!"{p.name} <{p.address}>"

def kindText (type : String) : String := match type with
  | "application/pdf" => "PDF" | "text/calendar" => "Invitation" | "application/zip" => "Zip archive"
  | t => if t.startsWith "image/" then "Picture" else if t.startsWith "audio/" then "Sound" else if t.startsWith "video/" then "Film" else t

def attachmentView (m : Model) (i : Nat) (a : Note) : H :=
  let label := sym "paperclip" (.text s!"{a.name} · {kindText a.type} · {sizeText a.bytes}" .caption)
  let save : H := (if i == 0 then Html.key "cmd+s" else id) <| .identified s!"save-{i}" (.button "Save" .plain (if idle m then some (.save i) else none))
  match m.saved with
  | some (j, name, path) => if i == j then .col [ label, .identified s!"share-{i}" (.share s!"Share {name}" path (file := true)) ]
    else .row [ label, .spacer, save ]
  | none => .row [ label, .spacer, save ]

def messageBar (m : Model) (r : Row) (k : Marks) : List H :=
  let ids := [r.id]
  let b (symbol key id label : String) (msg : Msg) (ks : List String := []) : H := .decorated { symbol, key, keys := letters m ks } (.identified id (.button label .plain (some msg)))
  let place : Placement := if wide m then .trailing else .bottom
  let open' := m.letter.isSome && r.env.isSome
  let e := r.env.getD default
  let more := (e.to ++ e.cc).filter fun p => !m.senders.mine p.address && !r.addresses.any (Vault.sameAddress p.address)
  -- the letters are those of QCK-01: e, h, l and # beside their chords, r, a and f for the answers
  let answers : H := .toolbar ([ b "arrowshape.turn.up.left" "cmd+r" "reply" "Reply" (.answer false) ["r"] ] ++
    some' (!more.isEmpty) (b "arrowshape.turn.up.left.2" "cmd+shift+r" "reply-all" "Reply to all" (.answer true) ["a"]) ++
    [ b "arrowshape.turn.up.right" "cmd+shift+f" "forward" "Forward" .pass ["f"] ])
  if k.state == .expired then [ .toolbar [ b "arrow.uturn.backward" "ctrl+cmd+a" "restore" "Restore" (.act .restore ids) ] (placement := place) ] else
  [ .toolbar ([ if k.done.isSome then b "arrow.uturn.backward" "ctrl+cmd+a" "undone" "Not done" (.act .undone ids) ["e"] else b "checkmark" "ctrl+cmd+a" "done" "Done" (.act .done ids) ["e"] ] ++
      some' (!r.onlySent && k.junk.isNone) (if k.snooze.any (· > m.now) then b "clock.badge.xmark" "cmd+shift+s" "unsnooze" "Not snoozed" (.act .unsnooze ids) ["h"]
        else b "clock" "cmd+shift+s" "snooze" "Snooze" (.snooze ids) ["h"]) ++
      [ if k.toread.isSome then b "bookmark.slash" "cmd+shift+l" "to-read" "Not to read" (.act .untoread ids) ["l"] else b "bookmark" "cmd+shift+l" "to-read" "To read" (.act .toread ids) ["l"],
        if k.kept then b "tray.full.fill" "cmd+shift+k" "unkeep" "Not kept" (.act .unkeep ids) else b "tray.full" "cmd+shift+k" "keep" "Keep" (.keep ids),
        -- # asks first, as the button does (QCK-01)
        b "trash" "cmd+delete" "expire" "Expire now" (.expireAsk ids) ["#"] ]) (placement := place) ] ++ some' open' answers ++
  -- on a phone these are in the message; where there is a keyboard they have a key, and on a Mac a menu item (LST-18)
  some' (wide m && open' && !r.onlySent) (.toolbar ([ if k.junk.isSome then b "xmark.bin.fill" "cmd+shift+j" "bar-not-junk" "Not junk" (.notJunk ids)
        else b "xmark.bin" "cmd+shift+j" "bar-junk" "Move to Junk" (.report ((m.letter.map (·.label)).getD "" == "phishing") ids),
      -- u: all of this sender's mail (BULK-01)
      b "person.crop.rectangle.stack" (if m.letters then "u" else "") "everything" "Everything from this sender…" (.findFrom e.sender.address) ] ++
      (match m.letter.bind (·.offer) with | some o => [ b "envelope.badge.shield.half.filled" "cmd+shift+u" "bar-unsubscribe" s!"Unsubscribe · {o.goesTo}" .leaveAsk ] | none => [])) (placement := .trailing))

def bodyView (m : Model) (r : Row) : List H :=
  match m.letter with
  | none => if m.error.isEmpty then [ .progress "Opening" ] else []
  | some l =>
    let formatted := !l.html.isEmpty && !m.asText
    some' (!l.auto.isEmpty) (quiet (.text l.auto .caption)) ++
    some' (!l.html.isEmpty) (.col <|
      [ Html.key "alt+cmd+p" <| .identified "as-text" (.button (if m.asText then "Show formatted" else "Show as text") .plain (some .asText)) ] ++
      some' (formatted && l.remote > 0 && !m.remote) (Html.key "alt+cmd+i" <| .identified "images" (.button s!"Show {plural l.remote "image" "images"} from the web" .plain (some .images)))) ++
    (if formatted then [ if l.ready then .identified "letter" (.document r.id m.remote Msg.link) else .progress "Opening" ]
     else
      let paragraphs := (l.text.splitOn "\n\n").filter (!·.trimAscii.isEmpty)
      [ Html.selectable (.identified "body" (.text (if paragraphs.isEmpty then "(no text)" else "\n\n".intercalate paragraphs) .body)) ] ++
      some' l.cut (.identified "cut" (quiet (.text "This is only its beginning. The whole message can be saved as a file, below." .footnote))) ++
      (l.links.zipIdx.map fun (u, i) => sym "link" (.identified s!"link-{i}" (.button u .plain (some (.link u))))))

def messageView (m : Model) (id : String) : H :=
  match m.held.rows[id]? with
  | none => .screen "Message" (some .close) [ .empty "This message is gone" "tray" "It was erased from the vault." [] ] (largeTitle := false) (depth := 2)
  | some r =>
    let k := m.held.marks r
    let e := r.env.getD default
    let subject := if r.later then "Opening…" else if r.env.isNone then "Could not be opened" else if e.subject.isEmpty then "(no subject)" else e.subject
    let people (label : String) (ps : List Person) : List H := some' (!ps.isEmpty) (Html.selectable (.text s!"{label} {", ".intercalate (ps.map who)}" .caption))
    -- the subject stands at the head of the message, whole, and not a second time in the bar, where it would be cut
    .screen "" (if wide m then none else some .close)
      (messageBar m r k ++
       [ .col <|
          [ Html.selectable (.identified "subject" (.text subject .title3)) ] ++
          (if r.later then [] else if r.env.isNone then [ .text "This message was changed or cut short where it is stored. The others are not touched." .footnote ] else
            [ Html.selectable (.identified "sender" (.text (who e.sender) .subheadline)) ] ++
            (match m.letter with | some l => unsubscribeView m l | none => []) ++ ruleLine m r e ++ people "to" e.to ++ people "cc" e.cc ++
            (if e.more == 0 then [] else match m.letter with
              | some l => if l.named.isEmpty then [ .text s!"and {e.more} more" .caption ] else
                  [ .identified "everyone" (.button (if m.everyone then "Show fewer" else s!"and {e.more} more: show all") .plain (some .showEveryone)) ] ++
                  some' m.everyone (Html.selectable (.identified "all-recipients" (.text (", ".intercalate l.named) .caption)))
              | none => [ .text s!"and {e.more} more" .caption ])) ++
          some' (!r.addresses.isEmpty) (quiet (.text s!"reached {", ".intercalate r.addresses}" .caption)) ++
          [ quiet (.text (longTime m.zone r.arrived) .caption) ] ++
          (match k.expires with | some t => [ quiet (.text s!"{if k.kept then "kept until" else "expires"} {(civil m.zone t).date} {(civil m.zone t).year}" .caption) ] | none => [ quiet (.text "kept for ever" .caption) ]) ++
          some' (!m.busy.isEmpty) (.progress m.busy) ++
          some' (!m.error.isEmpty) (.identified "error" (Html.tone .negative (.text m.error .footnote))) ++
          some' (!wide m && (m.undoable.isSome || m.leaving.isSome)) (.row [ doneText m, .spacer, .identified "undo" (.button "Undo" .plain (some .undo)) ]),
         .divider ] ++
       (match r.env, m.letter with | some e, some l => verdictView m r k l ++ meetingView m r e l | _, _ => []) ++
       (if r.env.isNone then [] else bodyView m r) ++
       [ .col (e.attachments.zipIdx.map fun (a, i) => attachmentView m i a) ] ++
       (match r.env, m.letter with | some e, some l => aboutView m r k e l | _, _ => []) ++
       (match m.saved with
        | some (100000, name, path) => [ .identified "share-original" (.share s!"Share {name}" path (file := true)) ]
        | _ => some' (r.env.isSome) (Html.key "alt+cmd+s" <| .identified "original" (.button "The whole message as a file" .plain (if idle m then some .original else none)))) ++
       (if wide m then [] else [ snoozeSheet m, keepSheet m, askView m, findingSheet m ]))
      (largeTitle := false) (depth := 2)

/-! ## Settings -/

def seenText (m : Model) (d : Peer) : String := match d.seen with
  | some t => s!"last seen {shortTime m.zone m.now t}"
  | none => "never seen"

/-- Gmail's accounts, and the one switch that changes anything there (GML-07, GML-08). Connecting is `mvault`'s (SET-02). -/
def gmailSection (m : Model) : H :=
  match m.gmail with
  | none => .section "" "" []
  | some [] => .section "Gmail" "" [ .text "No Gmail account is connected. On your Mac, `mvault gmail` says how." .footnote ]
  | some as => .section "Gmail" "With both off, nothing in Gmail changes. Archived mail stays in Gmail's All Mail. As it arrives: each new message leaves Gmail's inbox once it is safely here. When done: it leaves when you mark it done here, and Undo puts it back." <|
      as.map (fun a => .col <|
        [ .text a.address .body,
          if a.lapsed then Html.tone .negative (.text "Google no longer accepts the connection. Nothing is lost: on your Mac, run `mvault gmail connect` again." .footnote)
          else quiet (.text (match a.fetched with | some t => s!"fetched {shortTime m.zone m.now t}" | none => "not fetched yet") .caption) ] ++
        some' (a.listed > 0) (quiet (.text s!"{plural a.listed "message" "messages"} could not be fetched. `mvault gmail retry` tries again." .caption)) ++
        some' (a.doubts > 0) (quiet (.text s!"{plural a.doubts "message" "messages"} there may be mail that left this vault, and {if a.doubts == 1 then "was" else "were"} not stored." .caption))) ++
      [ .identified "gmail-arrive" (.toggle "Archive in Gmail as it arrives" m.prefs.gmailArrive Msg.arrive) ] ++
      some' (!m.prefs.gmailArrive) (.identified "gmail-archive" (.toggle "Archive in Gmail when done" m.prefs.gmailArchive Msg.archive)) ++
      -- off at first, and only with Archive in Gmail on: nothing is ever deleted in Gmail (GML-16)
      some' (m.prefs.gmailArchive || m.prefs.gmailTrash) (.identified "gmail-trash" (.toggle "Move to Gmail's Trash what I expire" m.prefs.gmailTrash Msg.gmailTrash)) ++
      some' (m.prefs.gmailArchive || m.prefs.gmailTrash) (quiet (.text "Undo and Restore take it back out of Gmail's Trash, to the inbox only if it was there. Mail that expires by its date is left alone." .caption))

/-- What needs the owner, in words, with what to do (HLT-01, HLT-02). -/
def needText (m : Model) (n : Need) : String :=
  let since := match n.since with | some t => s!" since {shortTime m.zone m.now t}" | none => ""
  let job := match n.which with
    | "gmail" => "Fetching from Gmail" | "gmail-changes" => "Making changes in Gmail" | "expire" => "Expiring old mail" | "erase" => "Erasing expired mail" | "sends" => "Settling sent mail"
    | "notify" => "Sending notifications" | "boxes" => "Moving mail into boxes" | w => s!"A task of the vault ({w})"
  match n.what with
  | "not-stored" => s!"Mail is not being stored{since}. Nothing is lost yet: the senders' servers try again for some days. Look at the Worker mailvault-v3 at Cloudflare."
  | "not-running" => s!"The vault has not looked after itself{since}: nothing is fetched, sent on or expired. Look at the Worker's triggers at Cloudflare."
  | "reconnect" => s!"{n.which}: Google no longer accepts the connection{since}. On your Mac, run `mvault gmail connect` again. Nothing is lost meanwhile."
  | "no-mail" => s!"No mail has come{since}. That is unusual for you: look at Email Routing at Cloudflare."
  | "job" => s!"{job} keeps failing{since}. It is tried again every five minutes."
  | "not-fetched" => s!"{n.which}: {plural n.n "message" "messages"} could not be fetched for five days. `mvault gmail retry` tries again."
  | "gmail-changes" => s!"{plural n.n "change" "changes"} could not be made in Gmail{since}."
  | "sends" => s!"Nobody knows whether {plural n.n "message was" "messages were"} sent. Drafts says which."
  | w => s!"The vault needs you: {w}."

def healthSection (m : Model) : H :=
  let vault := (m.health.map (·.needs)).getD []
  let mine : List H :=
    some' (m.net == .signIn) (.col [ Html.tone .negative (.text "Your sign-in to the vault has run out. Your mail stays here meanwhile." .footnote), .identified "sign-in" (.button "Sign in again" .plain (if idle m then some .signIn else none)) ]) ++
    some' (unsent m) (.identified "health-unsent" (Html.navigates (.button "A message was not sent, or may not have been" .plain (some .drafts)))) ++
    some' m.unshown (Html.tone .negative (.text s!"You asked to be told of new mail, and {here m} does not show it. Allow it in its own Settings, under Notifications." .footnote))
  let needs := vault.filter (·.what != "sends")
  let well := mine.isEmpty && needs.isEmpty
  let week (k : String) : Nat := ((m.health.bind (·.week.lookup k)).getD 0)
  .section "Health" (match m.health with
      | some h => s!"{plural h.held "message" "messages"} held, {h.expiring} of them expiring within a week. This week {week "direct"} came directly, {week "gmail"} from Gmail and {week "import"} from the import; {week "again"} {if week "again" == 1 then "was a copy" else "were copies"} of mail that was here."
      | none => "") <|
    (needs.zipIdx.map fun (n, i) => .identified s!"need-{i}" (Html.tone .negative (.text (needText m n) .footnote))) ++ mine ++
    some' well (.identified "well" (Html.symbol "checkmark.circle" (.text (match m.health with
      | some h => s!"All is well. Checked {shortTime m.zone m.now (h.checked.getD h.asked)}."
      | none => if m.net == .ok then "Asking the vault" else "The vault cannot be asked without a connection.") .body)))

def settingsView (m : Model) : H :=
  let word (s : String) : String := match s with
    | "toread" => "To read" | "done" => "Done" | "snooze" => "Snooze" | "keep" => "Keep" | "expire" => "Expire" | "bulk" => "Everything from…" | _ => "Nothing"
  let leaveWord (s : String) : String := match s with | "expire" => "Expire it (asks first)" | "ask" => "Ask each time" | _ => "Mark it done"
  let at' (s : String) : Nat := (swipes.idxOf? s).getD 5
  .screen "Settings" (some (.page .none))
    [ linesView' m,
      .list
      [ healthSection m,
        .section s!"On {here m}" ""
          ([ .labeled "Vault" (hostOf m.origin), .labeled "Name" m.name,
             .identified "notices" (.toggle "Tell me about new mail" m.notices Msg.tellMe) ] ++
           some' m.unshown (.identified "unshown" (quiet (.text s!"{here m} does not show them. Allow them in its own Settings, under Notifications." .footnote))) ++
           -- for this device alone (QCK-01)
           [ .identified "letters" (.toggle "Single-letter keys" m.letters Msg.letters),
             quiet (.text "With a keyboard: e Done, # Expire, u Everything from, h Snooze, l To read, j k next and previous, x choose, / Search, c write, r a f reply, to all, forward, z Undo. The keys with ⌘ stay." .footnote) ] ++
           (match m.login with | some on => [ .identified "at-login" (.toggle "Start at login" on Msg.atLogin) ] | none => []) ++ [
            .identified "lock" (.button "Lock" .plain (some .lock)), .identified "sign-out" (.button "Sign out" .destructive (some .signOutAsk)) ]),
        .section "On every device" "How long mail is kept is for mail still to come."
          [ .identified "swipe-left" (.picker "Swipe left" (swipes.map word) (at' m.prefs.swipeLeft) (Msg.swipe true)),
            .identified "swipe-right" (.picker "Swipe right" (swipes.map word) (at' m.prefs.swipeRight) (Msg.swipe false)),
            .identified "expiry" (.picker "Mail is kept" (expiries.map fun n => s!"{n} days") ((expiries.idxOf? m.prefs.expiryDays).getD 2) Msg.expiry),
            -- what unsubscribing also does with the sender's mail already here (UNS-08)
            .identified "after-leave" (.picker "After unsubscribing, its mail here" (afterLeaves.map leaveWord) ((afterLeaves.idxOf? m.prefs.afterLeave).getD 0) Msg.afterLeave),
            .identified "rules" (Html.navigates (.button (match m.rules with | some (_ :: _) => s!"Rules · {(m.rules.getD []).length}" | _ => "Rules") .plain (some .rulesPage))) ],
        .section "Writing" "What others see as your name is the one you wrote last, and can be changed in each message. If you leave the app before the time to undo is over, the message goes then."
          (match m.offers with
           | [] => [ .text "Nothing can be sent yet. On your Mac, `mvault sending` sets up one of your domains, and `mvault gmail` connects Gmail." .footnote ]
           | as => [ .identified "sender" (.picker "New messages come from" as 0 (fun i => match as[i]? with | some a => .sender a | none => .refresh)),
             .identified "undo-seconds" (.picker "Undo send for" (undoTimes.map fun n => s!"{n} seconds") ((undoTimes.idxOf? m.undoSeconds).getD 1) Msg.undoFor),
             .identified "send-done" (.toggle "Send and mark done" m.prefs.sendDone Msg.sendDone),
             quiet (.text "Once a reply or a forward was sent, the message it answers is marked done, with Undo." .caption) ]),
        .section "Junk" "New mail is checked, on your Mac first. What is surely spam goes to Junk by itself, and phishing is labelled. Mail that fails its sender's own checks goes to Junk as it comes."
          [ .identified "junk-check" (.toggle "Check the Inbox for spam and phishing" m.prefs.junkCheck Msg.junkCheck),
            .identified "junk-auto" (.toggle "Move spam to Junk by itself" m.prefs.junkAuto Msg.junkAuto),
            .identified "lists" (Html.navigates (.button (match (suggestions m.lists).length with | 0 => "Lists" | n => s!"Lists · {n} never opened") .plain (some .listsPage))),
            .identified "senders" (Html.navigates (.button (match (m.rulings.filter (·.block)).length with | 0 => "Contacts and blocked" | n => s!"Contacts and blocked · {n} blocked") .plain (some (.page .blocked)))),
            .identified "boxes" (Html.navigates (.button (if m.boxes.isEmpty then "Boxes" else s!"Boxes · {m.boxes.length}") .plain (some (.page .boxes)))) ],
        gmailSection m,
        .section "" ""
          [ .identified "devices" (Html.navigates (.button "Devices and assistants" .plain (some (.page .devices)))),
            .identified "syncs" (Html.navigates (.button "Recent syncs" .plain (some (.page .syncs)))) ] ],
      askView m ]
    (largeTitle := false) (depth := 1)
where
  linesView' (m : Model) : H := .col <| some' (!m.busy.isEmpty) (.progress m.busy) ++ some' (!m.error.isEmpty) (.identified "error" (Html.tone .negative (.text m.error .footnote)))

def devicesView (m : Model) : H :=
  .screen "Devices and assistants" (some (.page .settings))
    [ .col (some' (!m.busy.isEmpty) (.progress m.busy) ++ some' (!m.error.isEmpty) (.identified "error" (Html.tone .negative (.text m.error .footnote)))),
      .list [ .section "" "A removed device can do nothing at the vault, and opens no mail that arrives afterwards." <|
        (m.devices.filter fun d => d.kind == "device" || d.kind == "assistant").map fun d =>
          .row [ .col [ .text (if d.id == m.me then s!"{d.name} ({here m})" else d.name) .body,
                        if d.kind == "assistant" then .identified s!"did-{d.name}" (Html.navigates (.button "What it did" .plain (some (.did d.id d.name)))) else .spacer,
                        quiet (.text (if d.kind == "assistant" then s!"assistant: {", ".intercalate d.abilities} · {seenText m d}" else seenText m d) .caption) ], .spacer,
                 if d.id == m.me then .spacer else .identified s!"revoke-{d.name}" (.button "Remove" .destructive (if idle m then some (.revokeAsk d.id d.name) else none)) ] ],
      askView m ]
    (largeTitle := false) (depth := 2)

def deedText (m : Model) (d : Deed) : String :=
  let what := match d.act with
    | "draft" => "Wrote a draft" | "done" => "Marked done" | "undone" => "Put back in the Inbox" | "snooze" => "Snoozed" | "unsnooze" => "Ended a snooze" | "toread" => "Marked to read"
    | "untoread" => "Took a to-read mark away" | "keep" => "Kept" | "unkeep" => "No longer kept" | "restore" => "Restored" | "sweep" => "Marked the Inbox done" | "undo" => "Took back what it did" | a => a
  if d.act.startsWith "asked" then (match d.act with
    | "asked-answered" => "Asked, and was answered" | "asked-denied" => "Asked, and was denied" | "asked-expired" => "Asked, and got nothing in time"
    | "asked-claimed" => "Asked, and is being answered" | _ => "Asked, and waits") ++ s!": {plural d.n "query" "queries"}" else
  let of := if d.act == "draft" then (match d.ids.head?.bind m.paper with | some p => s!": {if p.draft.subject.isEmpty then "(no subject)" else p.draft.subject}" | none => "")
    else match d.n, d.ids with
    | 1, [id] => s!": {m.subject id}"
    | n, _ => s!": {plural n "message" "messages"}"
  what ++ of

/-- What an assistant did, for the owner to look through (CLI-14). -/
def didView (m : Model) : H :=
  .screen m.whose (some (.page .devices))
    [ match m.deeds with
      | none => if m.error.isEmpty then .progress "Asking the vault" else .identified "error" (Html.tone .negative (.text m.error .footnote))
      | some [] => .empty "It has done nothing yet" "sparkles" "Reading is not written down; what it asked to read is." []
      | some ds => .list [ .section "" "The newest 200. Reading is not written down; what it asked to read is." (ds.map fun d => .col ([ .text (deedText m d) .body ] ++
        some' (!d.why.isEmpty) (.text d.why .footnote) ++ (queryLines d.queries d.abouts .caption).map quiet ++ [ quiet (.text (longTime m.zone d.at') .caption) ])) ] ]
    (largeTitle := false) (depth := 3)

def syncsView (m : Model) : H :=
  .screen "Recent syncs" (some (.page .settings))
    [ .list [ .section "" "" (if m.syncs.isEmpty then [ .text "None yet." .body ] else m.syncs.map fun s =>
        .labeled s!"{shortTime m.zone m.now s.at'} · {s.why}" s!"{plural s.got "change" "changes"} · {s.ended}") ] ]
    (largeTitle := false) (depth := 2)

/-- What a rule caught, newest first, also what expired and may still come back; 200 more at a time. -/
def ruledView (m : Model) : H :=
  let (mark, ids, next) := m.ruled.getD ("", #[], none)
  let rule := (m.rules.getD []).find? (·.mark == mark)
  let rows := ids.toList.filterMap fun id => (m.held.rows[id]?).map fun r => (r, m.held.marks r)
  .screen (match rule with | some r => ruledName r.sender | none => "Caught") (some .rulesPage)
    ([ .col (some' (!m.busy.isEmpty) (.progress m.busy) ++ some' (!m.error.isEmpty) (.identified "error" (Html.tone .negative (.text m.error .footnote)))) ] ++ undoBar m ++
     [ if rows.isEmpty && m.busy.isEmpty then .empty "Nothing caught" "tray" "" [] else
       .list ([ .section "" (match rule with | some r => s!"New mail is {r.does}." | none => "") (rows.map fun (r, k) => rowView m r k) ] ++
         (if next.isSome then [ .section "" "" [ .identified "more-ruled" (.button "Show more" .plain (if idle m then some .moreRuled else none)) ] ] else [])),
       sortAlert m ])
    (largeTitle := false) (depth := 3)

/-- What a block has caught. -/
def caughtView (m : Model) : H :=
  let rows := m.caught.filterMap fun id => (m.held.rows[id]?).map fun r => (r, m.held.marks r)
  .screen "Caught" (some (.page .blocked)) [ .list [ .section "" "" (rows.map fun (r, k) => rowView m r k) ] ] (largeTitle := false) (depth := 3)

/-! ## What an assistant asks -/

/-- Whether another sheet or question has the screen: a request waits its turn behind it. -/
def taken (m : Model) : Bool := m.ask != .none || !m.snoozing.isEmpty || !m.keeping.isEmpty || m.mailboxes || m.command.isSome

/-- What a model made of a request, in words. It is never said to fit unless a model said so (CLI-22). -/
def verdictText (a : Asking) : String := match a.verdict with
  | "" => "Asking a model whether the description fits"
  | "fits" => "A model finds that the description fits what it would run."
  | "differs" => "A model finds that the description does not fit what it would run."
  | "unsure" => "A model could not tell whether the description fits what it would run."
  | _ => "Could not be checked: no model answered on this device."

/-- An assistant's request: who asks, what it says it is doing and why, every query in words, what a model made of
them, and Allow or Deny. No word of mail is here. Closing it denies (CLI-22, CLI-24). One that would do something says
so, and cannot be allowed for ten minutes (CLI-32). -/
def askingSheet (m : Model) : H :=
  match m.request with
  | none => .spacer
  -- one answered without asking is not put on the screen: the banner says whose are
  | some a => if taken m || (a.going && m.trusted.any (·.1 == a.who)) then .spacer else
    .sheet s!"{a.name} is asking" (if a.going then none else some .askDeny)
      [ .list
        [ .section "What it says it is doing" "" [ .identified "ask-why" (.text (if a.why.isEmpty then "It gave no description: it is one query." else a.why) .body) ],
          .section (if a.changes then "What it would run and do" else "What it would run")
            (if a.changes then "This changes your mail: this device does what is listed, as you. Nothing is sent, and it holds no key to your mail." else "It gets the answer, and nothing else. It holds no key to your mail.")
            (queryLines a.queries a.abouts .body),
          .section "Checked by a model" "The model was shown the two parts above and no mail. The assistant wrote both, so this is advice."
            ([ .identified "ask-verdict" (if a.verdict.isEmpty then .progress (verdictText a) else if a.verdict == "differs" then Html.tone .negative (.text (verdictText a) .body) else .text (verdictText a) .body) ] ++
             some' (!a.reason.isEmpty) (quiet (.text a.reason .footnote))),
          .section "" "" (
            if a.going then [ .progress "Answering" ]
            else if a.sure then
              [ Html.tone .negative (.text "The description does not fit what it would run. Allow it all the same?" .body),
                Html.key "return" (.identified "ask-deny" (.button "Deny" .cancel (some .askDeny))),
                .identified "ask-allow-anyway" (.button "Allow anyway" .destructive (some (.askAllow false))) ]
            else
              -- Deny is first, and nothing can be allowed before the model has answered: what it says changes how tall the
              -- part above is, and a tap that was meant for Deny must not come down on Allow
              [ Html.key "return" (.identified "ask-deny" (.button "Deny" .cancel (some .askDeny))),
                .identified "ask-allow" (.button "Allow" .plain (if a.verdict.isEmpty then none else some (.askAllow false))) ] ++
              some' (!a.changes) (.identified "ask-allow-ten" (.button s!"Allow {a.name} for 10 minutes" .plain (if a.verdict.isEmpty then none else some (.askAllow true))))) ] ]
      (size := .large)

/-- While an assistant is answered without asking, every screen says so, and can end it (CLI-24). -/
def trustBanner (m : Model) : List H :=
  match m.trusted with
  | some (_, name, til) => [ .row [ sym "checkmark.shield" (.identified "trusted" (.text s!"{name} is answered without asking until {(civil m.zone til).clock}" .footnote)), .spacer,
                                   .identified "end-trust" (.button "Stop" .plain (some .endTrust)) ] ]
  | none => []

/-- On whatever screen is shown: `before` its content, `after` it. -/
def onScreen (before after : List H) : H → H
  | .screen t b cs r lt d => .screen t b (before ++ cs ++ after) r lt d
  | .identified i c => .identified i (onScreen before after c)
  | .decorated d c => .decorated d (onScreen before after c)
  | h => h

def over (before after : List H) : H → H
  | .split n cs => .split n ((List.range cs.length).zip cs |>.map fun (i, c) => if i == n then onScreen before after c else c)
  | h => onScreen before after h

/-! ## All of it -/

def pageView (m : Model) : H :=
    match m.page with
    | .settings => settingsView m
    | .devices => devicesView m
    | .syncs => syncsView m
    | .did => didView m
    | .blocked => blockedView m
    | .lists => listsView m
    | .caught => caughtView m
    | .boxes => boxesView m
    | .leave => leaveView m
    | .bySender => bySenderView m
    | .rules => rulesView m
    | .ruled => ruledView m
    | .none =>
      let editor := m.editing.bind fun (id, _) => (m.paper id).map (editorView m)
      if !wide m then (editor.getD (match m.open' with | some id => messageView m id | none => match m.look with
        | some l => findView m l true
        | none => if m.atDrafts then draftsView m true else listView m true)) else
      -- a wide window: the lists, the mail, and the message beside it
      .split (if m.open'.isSome || editor.isSome then 2 else 1)
        [ .screen "MailVault" none
            [ .list [ .section "" "" (mailboxesView m), splitsSection m, .section "" "" [ sym "gearshape" (Html.key "cmd+," (.identified "settings" (.button "Settings" .plain (some .settings)))) ] ] ],
          match m.look with
          | some l => findView m l false
          | none => if m.atDrafts then draftsView m false else listView m false,
          match editor, m.open' with
          | some e, _ => e
          | none, some id => messageView m id
          | none, none => .screen "" none [ .empty "No message chosen" "envelope" "" [] ] (largeTitle := false) ]

def view (m : Model) : H :=
  match m.phase with
  | .starting => .screen "MailVault" none [ .progress "Opening" ]
  | .locked => lockedView m
  -- an assistant's request is over whatever is on the screen (CLI-23)
  | .opened => over (trustBanner m) [ askingSheet m ] (pageView m)

def cmdApp : CmdApp Model Msg Cmd Host :=
  { init := {}, update := fun msg m => (stepAll msg m).1, view, cmds := fun msg m => (stepAll msg m).2, host := Msg.host }

end MV
