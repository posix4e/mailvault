import App.View
import App.Letter
import App.Access
import App.Judge
import Desk
import BulkTest
import QuickTest
import SplitTest
import WinsTest

/-! # The app's core, on the Mac with no simulator: `lake exe apptest` -/

open MV Lean LeanNative

def T0 : Nat := 1797336000000 -- Tue 15 Dec 2026, 12:00 UTC
def usual0 : Nat := T0 + 90 * DAY

def hexId (n : Nat) : String := let s := String.ofList (Nat.toDigits 16 n); "".pushn '0' (32 - s.length) ++ s

def row (n : Nat) (arrived : Nat) (sent : Bool := false) : Row :=
  { id := hexId n, seq := n, sent, arrived, size := 1, addresses := ["a@mine.example"], marks := { expires := some (arrived + 90 * DAY) }
    env := some { sender := ⟨"Maya", "maya@press.example"⟩, to := [], cc := [], more := 0, subject := s!"Subject {n}", preview := "", attachments := [], unparsed := false } }

def opened (rows : List Row) (inbox : Nat) : Model :=
  let held : Held := rows.foldl Held.put { seq := 9 }
  { phase := .opened, held, now := T0, counts := [("inbox", inbox), ("done", 0), ("toread", 0)], origin := "http://localhost:1", nonce := "aaaaaaaaaaaaaaaa" }

structure S where
  bad : Nat := 0

def check (what : String) (ok : Bool) : StateT S IO Unit := do
  IO.println s!"{if ok then "ok  " else "FAIL"} {what}"
  unless ok do modify fun s => { s with bad := s.bad + 1 }

def ids (m : Model) : List String := m.shown.toList.map (·.1.id)
/-- The model after messages, and every command they gave. -/
def play (m : Model) (ms : List Msg) : Model × List Cmd := ms.foldl (fun (m, cs) x => let (m', c) := step x m; (m', cs ++ c)) (m, [])
def persisted (cs : List Cmd) : List Json := cs.flatMap fun c => match c with | .persist l => l | _ => []
def sends (cs : List Cmd) : List Op := cs.filterMap fun c => match c with | .send _ o => some o | _ => none

/-- A number out of another: the tests are the same each time. -/
def rnd (s : Nat) : Nat := (s * 1103515245 + 12345) % 2147483648

/-- A start opens the first screen and the rest afterwards (LST-21): what is opened later comes to the rows that wait. -/
def startTest : StateT S IO Unit := do
  let wait (n : Nat) : Row := { row n (T0 - n * 1000) with env := none, locked := some (1, "sealed"), later := true }
  let m := { opened [row 1 (T0 - 1000), wait 2, wait 3, wait 4] 4 with opening := true }
  let title (m : Model) (n : Nat) : String := ((m.held.rows[hexId n]?).map rowTitle).getD ""
  check "a message not opened yet shows as on its way, not as damaged [LST-21]" (title m 2 == "…" && title m 1 == "Maya")
  check "all four are in the list from the start, opened or not [LST-21]" (ids m == [hexId 1, hexId 2, hexId 3, hexId 4])
  let (m1, _) := play m [.host (.opened [row 2 (T0 - 2000), { row 3 (T0 - 3000) with seq := 99 }, row 7 (T0 - 7000)] false)]
  check "one opened later shows as the others do [LST-21]" (title m1 2 == "Maya" && ((m1.held.rows[hexId 2]?).map (·.later)) == some false)
  check "one that changed meanwhile is left for what came since, and one that is gone stays gone [LST-21]"
    (((m1.held.rows[hexId 3]?).map (·.later)) == some true && !m1.held.rows.contains (hexId 7))
  check "while some wait, the device knows it [LST-21]" (m1.opening && m1.held.later == 2)
  let (m2, _) := play m1 [.host (.opened [row 4 (T0 - 4000)] true)]
  check "after the last of them it waits for none [LST-21]" (!m2.opening && title m2 4 == "Maya")
  let locked := { m with phase := .locked }
  let (m3, cs) := play locked [.host (.opened [row 2 (T0 - 2000)] true)]
  check "a locked device takes in nothing that was opened [LST-21, KEY-08]" (((m3.held.rows[hexId 2]?).map (·.later)) == some true && cs.isEmpty)

/-- Pages through every list of a device against a vault, as a person would to its end; says where the two differ. -/
def differs (dev : Model) (vault : Held) : List String := Id.run do
  let mut wrong : List String := []
  for l in Lst.every do
    let mut (d, cs) := step (.goTo l) { dev with fetching := false, syncing := false, edges := [] }
    for _ in [0:400] do
      -- as the vault answers a page: in the list's order, after where the last one ended
      if let some (g, after) := cs.findSome? (fun c => match c with | .more g _ e => some (g, e) | _ => none) then
        let all := vault.shown l none T0
        let place (x : Row × Marks) := (x.1.place x.2 l, x.1.id)
        let rest := match after with
          | none => all
          | some (p, i) => all.filter fun x => let (q, j) := place x; if l.ascending then q > p || (q == p && j > i) else q < p || (q == p && j < i)
        let page := rest.extract 0 5
        let next : Edge := if page.size < 5 then none else page.back?.map place
        let (d', cs') := step (.host (.paged g l (page.toList.map (.ok ·.1)) [] next)) d
        d := d'; cs := cs'
        -- on the way too: what is shown is the beginning of the vault's list, with nothing left out
        let here := ids d
        if here != ((vault.shown l none T0).toList.take here.length).map (·.1.id) then wrong := s!"{l.title}, on the way" :: wrong
      else if d.shown.size > d.window || (d.edge l).isSome then
        let (d', cs') := step .older d
        d := d'; cs := cs'
      else break
    if ids d != (vault.shown l none T0).toList.map (·.1.id) || (d.shown.toList.map (·.2)) != (vault.shown l none T0).toList.map (·.2) then wrong := l.title :: wrong
  return wrong

def tests : StateT S IO Unit := do
  let ms := (List.range 5).map fun i => row (i + 1) (T0 - i * HOUR)
  let m := opened ms 5
  let one := hexId 1

  -- times
  check "a time today, a date before, a year when it is another"
    ((shortTime 0 T0 (T0 - HOUR), shortTime 0 T0 (T0 - DAY), shortTime 0 T0 (T0 - 365 * DAY)) == ("11:00", "14 Dec", "15 Dec 2025"))
  check "the device's clock: 23:30 in UTC is tomorrow in Berlin" ((civil 3600000 (T0 + 11 * HOUR + 1800000)).date == "16 Dec")
  check "tomorrow at 08:00 is so on the device's clock, west and east" ([-5, 0, 9].all fun (z : Int) =>
    let c := civil (z * 3600000) (atHour (z * 3600000) T0 1 8); (c.hour, c.minute) == (8, 0) && c.day == 16)
  check "Saturday and Monday are the next ones, never today" (((List.range 7).map (daysTo 6)) == [6, 5, 4, 3, 2, 1, 7])
  check "leap days and the turn of a century" ((civil 0 951782400000).date == "29 Feb" && (civil 0 4107542400000).date == "1 Mar")

  -- an action shows at once, waits, and Undo takes back exactly it [ACT-02]
  let (d, cs) := play m [.act .done [one]]
  check "Done is on the screen at once, with the count [ACT-02]" (ids d == (ids m).filter (· != one) && d.count .inbox == 4 && d.count .done == 1)
  check "it is written down in the same step, and sent" ((persisted cs).length == 1 && (sends cs).length == 1)
  let op := (sends cs).head?.map (·.id) |>.getD ""
  let (u, cs2) := play d [.undo]
  check "Undo while it is on its way: shown at once, and a second operation waits its turn" (ids u == ids m && u.count .inbox == 5 && (sends cs2).isEmpty && u.held.ops.length == 2)
  let (u2, cs3) := play u [.host (.acked 0 op [one] 0 "")]
  check "when the first is answered the Undo goes, and the screen does not flicker between" (ids u2 == ids m && (sends cs3).length == 1)
  let off : Model := { m with net := .offline }
  let (o, cso) := play off [.act .done [one], .undo]
  check "offline, an Undo of what never left takes it away" (o.held.ops.isEmpty && ids o == ids m && (sends cso).isEmpty)

  -- offline: shown, waiting, in order, each once [OFF-02]
  let (w, csw) := play off [.act .toread [one], .act .done [hexId 2], .act (.snooze (T0 + DAY)) [hexId 3]]
  check "offline, three actions show at once and wait" (w.held.ops.length == 3 && w.count .inbox == 3 && (sends csw).isEmpty)
  let rec answer : Nat → Model → List Op → Model × List Op
    | 0, m, out => (m, out)
    | n + 1, m, out => match m.held.ops.find? (some ·.id == m.sending) with
      | some o => answer n (step (.host (.acked 0 o.id o.what.ids 0 "")) m).1 (out ++ [o])
      | none => (m, out)
  let (after, order) := answer 9 (step (.host (.tick T0 0)) w).1 []
  check "with a connection they go in order, each once [OFF-02]" (order.map (·.id) == w.held.ops.map (·.id) && after.held.ops.isEmpty && ids after == ids w)
  -- closing the app at any moment [OFF-03]
  let lines := persisted csw
  let again := lines.foldl (Held.line []) off.held
  check "what waits is there after the app was closed, the same [OFF-03]" (again.ops == w.held.ops && (again.shown .inbox none T0).map (·.1.id) == (w.held.shown .inbox none T0).map (·.1.id))
  check "a line that was cut short is left out, and the rest stands" (((lines.take 2).foldl (Held.line []) off.held).ops.length == 2)
  check "an answer read twice, or for nothing, changes nothing" ((([Json.mkObj [("acked", Json.mkObj [("op", "nope"), ("changed", toJson [one])])]]).foldl (Held.line []) again).ops == again.ops)

  -- refusals [ACT-05]
  let (r, _) := play d [.host (.acked 0 op [] 1 "It is gone from the vault.")]
  check "refused: the screen goes back and says why [ACT-05]" (ids r == ids m && r.error == "It is gone from the vault." && r.undoable.isNone)
  let (b, _) := play d [.host (.failed 0 "send" "unavailable" "")]
  check "a vault that is busy is no refusal: it waits" (ids b == ids d && b.held.ops.length == 1 && b.net == .offline)
  let (si, _) := play d [.host (.failed 0 "send" "sign-in" "")]
  check "nor is a sign-in that has run out, which is said as that [KEY-16]" (si.net == .signIn && ids si == ids d && si.phase == .opened)
  check "only the vault's own word erases; any other refusal erases nothing [KEY-17]"
    ((play d [.host (.failed 0 "sync" "no-credential" "x"), .host (.failed 0 "sync" "not-allowed" "x"), .host (.failed 0 "sync" "refused" "x")]).1.phase == .opened
      && (play d [.host .revoked]).2.any (fun c => c matches .erase))

  let (t1, ct1) := play d [.host (.failed 0 "send" "no-connection" "")]
  let (_, ct2) := play t1 [.host (.again 0 1), .host (.failed 0 "send" "no-connection" "")]
  check "a lost connection is tried again after 5 seconds, then 10" ((ct1 ++ ct2).filterMap (fun c => match c with | .again _ _ s => some s | _ => none) == [5, 10])

  -- Done all [ACT-06, OFF-04]
  let (s1, c1) := play m [.sweepAsk]
  check "Done all asks the vault how many, from what is on the screen" (c1.any fun c => match c with | .sweepCount _ 9 none => true | _ => false)
  let (s2, _) := play s1 [.host (.sweepable 0 4 1)]
  check "and says the number and how many to-read stay" ((view s2).toWire.toJson.compress.contains "Mark 4 done?" && (view s2).toWire.toJson.compress.contains "1 message to read stays")
  check "with no connection it says that it needs one [OFF-04]" ((play off [.sweepAsk]).1.error.contains "needs a connection")

  -- a snooze past the day it expires
  let over := T0 + 400 * DAY
  let (l1, cl1) := play m [.snooze [one], .snoozeAt over]
  let seen1 := (view l1).toWire.toJson.compress
  check "a snooze past the day it expires is not set: it says so, and offers Keep [LIFE-07]" (cl1.all (fun c => !(c matches .persist ..)) && seen1.contains "It expires before then" && seen1.contains "Keep and snooze")
  check "refused, nothing is set [LIFE-07]" ((play l1 [.dismiss]).1.held.ops.isEmpty && ids (play l1 [.dismiss]).1 == ids m)
  let (l2, _) := play l1 [.keepToSnooze]
  let seen2 := (view l2).toWire.toJson.compress
  check "only keeping it for longer than that is offered" (l2.ask == .none && seen2.contains "Five years" && seen2.contains "Forever" && !seen2.contains "A year")
  let (l3, cl3) := play l2 [.keepFor none]
  let k3 := (l3.held.rows[one]?).map l3.held.marks
  check "kept, it is snoozed too, and is in Snoozed [LIFE-07]" (k3.any (fun k => k.kept && k.snooze == some over && k.expires.isNone) && (persisted cl3).length == 2 && !(ids l3).contains one
    && (l3.held.shown .snoozed none T0).map (·.1.id) == #[one])
  check "at its time it is in the Inbox again, on any device with the same mail [LIFE-07]" ((l3.held.shown .inbox none over).any (·.1.id == one) && !(l3.held.shown .inbox none (over - 1)).any (·.1.id == one))
  check "a snooze does not move the day it expires [LIFE-07]" (let (x, _) := play m [.snooze [one], .snoozeAt (T0 + DAY)]
    ((x.held.rows[one]?).map x.held.marks).any fun k => k.snooze == some (T0 + DAY) && k.expires == (ms[0]?).bind (·.marks.expires))
  check "a keep closed without an answer leaves no snooze for the next one" (let (x, _) := play l2 [.closeKeep, .keep [hexId 2], .keepFor none]
    ((x.held.rows[hexId 2]?).map x.held.marks).any fun k => k.kept && k.snooze.isNone)

  -- a row [LST-05]
  let shows (r : Row) : String := (Html.col [rowView { m with held := {} } r r.marks]).toWire.toJson.compress
  let base := row 1 (T0 - HOUR)
  let env0 := base.env.getD default
  let full : Row := { base with env := some { env0 with preview := "The first words", attachments := [⟨"a.pdf", "application/pdf", 9, none⟩, ⟨"i.ics", "text/calendar", 9, none⟩] }
                                marks := { base.marks with toread := some T0, junk := some "spam", expires := some (T0 + 7 * DAY) } }
  check "a row: the sender, the subject, the start of the text and the time [LST-05]" (["Maya", "Subject 1", "The first words", "11:00"].all ((shows full).contains ·))
  check "its marks: an attachment, an invitation, to read, a spam label, expiring within 7 days [LST-05]" (["📎", "invitation", "to read", "spam", "expires 22 Dec"].all ((shows full).contains ·))
  check "and none that does not hold: a date before today, no mark, and no expiry further off [LST-05]"
    (let s := shows { (row 1 (T0 - DAY)) with marks := { expires := some (T0 + 7 * DAY + 1) } }; s.contains "14 Dec" && ["📎", "invitation", "\"to read\"", "spam", "expires"].all (!s.contains ·))
  check "an invitation alone is not said to be an attachment too" (let s := shows { base with env := some { env0 with attachments := [⟨"i.ics", "text/calendar", 9, none⟩] } }; s.contains "invitation" && !s.contains "📎")

  -- what can be done to a message, and the swipes [ACT-09]
  let buttons (p : Prefs) (k : Marks) : List (String × String × Bool) :=
    match (Html.col (rowActions { m with prefs := p } base k)).toWire.toJson.getObjValAs? (Array Json) "c" with
    | .ok a => a.toList.filterMap fun b => do
        let d ← (b.getObjVal? "decor").toOption
        return ((((b.getObjValAs? String "id").toOption.getD "").splitOn "-").headD "", (d.getObjValAs? String "swipe").toOption.getD "", (d.getObjValAs? Bool "menu").toOption.getD false)
    | .error _ => []
  let swiped (p : Prefs) (edge : String) : List String := ((buttons p {}).filter (·.2.1 == edge)).map (·.1)
  check "every action is in a row's menu, and Everything from this sender… only there [ACT-09, BULK-01]" ((buttons {} {}).map (fun (i, _, menu) => (i, menu)) == ["done", "snooze", "toread", "keep", "expire", "everything"].map (·, true)
    && (buttons {} { done := some 1, toread := some 1, snooze := some (T0 + 1) }).map (·.1) == ["undone", "unsnooze", "nottoread", "keep", "expire", "everything"] && (buttons {} { state := .expired }).map (·.1) == ["restore"]
    && (buttons {} {}).all fun (i, edge, _) => i != "everything" || edge == "none" || edge == "")
  check "at first a swipe to the left snoozes and one to the right is Done [ACT-09]" (swiped {} "trailing" == ["snooze"] && swiped {} "leading" == ["done"])
  let named (s : String) : List String := if s == "nothing" then [] else if s == "bulk" then ["everything"] else [s]
  check "and each can be any of the seven, Everything from… among them [ACT-09]" (swipes.all fun s => swiped { swipeLeft := s, swipeRight := "nothing" } "trailing" == named s && swiped { swipeLeft := "nothing", swipeRight := s } "leading" == named s)

  -- settings
  let was := { m with gen := 3 }
  let (st, cst) := play was [.swipe true 3]
  check "a setting is asked of the vault, and is as it was until the vault has it [SET-04]" (st.prefs == was.prefs && st.busy == "Saving" && cst.any fun c => match c with | .setPref 3 _ => true | _ => false)
  let (sf, _) := play st [.host (.failed 3 "prefs" "no-connection" "The vault could not be reached.")]
  check "one that could not be saved is as it was, and says so, after any number of locks [SET-04]" (sf.prefs == was.prefs && sf.busy.isEmpty && sf.error == "The vault could not be reached.")
  check "the same for the devices and for removing one" ((play was [.page .devices]).2.any (fun c => match c with | .devices 3 => true | _ => false)
    && (play { was with ask := .revoke "x" "X" } [.revoke]).2.any (fun c => match c with | .revoke 3 "x" "X" => true | _ => false))
  check "what another device set is here after the next sync [SET-03]" ((play was [.host (.facts 3 [] { expiryDays := 30, swipeLeft := "keep", swipeRight := "expire" })]).1.prefs == { expiryDays := 30, swipeLeft := "keep", swipeRight := "expire" })

  check "a count is the vault's, of all its mail, with what waits here counted in [LST-03]" (let x := { m with counts := [("inbox", 5000), ("done", 70)] }
    x.count .inbox == 5000 && (play x [.act .done [one]]).1.count .inbox == 4999 && (play x [.act .done [one]]).1.count .done == 71)

  -- notices [NTF-01, NTF-03]
  let syncsIn (cs : List Cmd) : Nat := (cs.filter fun c => match c with | .sync .. => true | _ => false).length
  let answers (cs : List Cmd) : List (List Nat × Bool) := cs.filterMap fun c => match c with | .answer t g => some (t, g) | _ => none
  let note : SyncNote := { at' := T0, why := "x", got := 1, ended := "done" }
  let new := hexId 77
  let (n1, cn1) := play m [.tellMe true]
  check "nobody is asked about notifications before the switch is turned on [NTF-03]"
    (!m.notices && (play m [.settings, .refresh, .host (.synced 0 note)]).2.all (fun c => !(c matches .tellMe ..)) && cn1.any (fun c => match c with | .tellMe 0 true => true | _ => false) && !n1.notices)
  check "turned on, it says so; when the phone was told not to show them, it says that" (let (x, _) := play n1 [.host (.notices true false), .settings]
    x.notices && (view x).toWire.toJson.compress.contains "does not show them" && !(view (play x [.host (.notices true true)]).1).toWire.toJson.compress.contains "does not show them")
  check "refused, the switch stays off and says why" (let (x, _) := play n1 [.host (.failed 0 "notices" "not-allowed" "why")]; !x.notices && x.busy.isEmpty && x.error == "why")
  let (w1, cw1) := play m [.host (.noticed (some 5))]
  check "NTF-04: a notice has the mail fetched, and iOS is answered when it is here, once" (syncsIn cw1 == 1 && (answers cw1).isEmpty && answers (play w1 [.host (.synced 0 note), .host (.synced 0 note)]).2 == [([5], true)])
  check "nothing new, or no connection: it is answered that too" (answers (play w1 [.host (.synced 0 { note with got := 0 })]).2 == [([5], false)] && answers (play w1 [.host (.failed 0 "sync" "no-connection" "")]).2 == [([5], false)])
  let (w2, cw2) := play w1 [.host (.noticed (some 6)), .host (.synced 0 note)]
  check "one that comes while mail is fetched has it fetched once more, and then both are answered" (syncsIn cw2 == 1 && (answers cw2).isEmpty && answers (play w2 [.host (.synced 0 note)]).2 == [([5, 6], true)])
  check "one iOS waits no longer for is not answered" (answers (play w1 [.host (.overdue 5), .host (.synced 0 note)]).2 == [])
  let shut : Model := { m with phase := .locked, held := {}, gen := 4 }
  check "locked, nothing can be fetched, and iOS is told at once" (let (_, c) := play shut [.host (.noticed (some 5))]; syncsIn c == 0 && answers c == [([5], false)])
  check "woken before it has read what it keeps, it fetches when it has" (let (_, c) := play { phase := .starting } [.host (.noticed (some 5)), .host (.booted "phone" "o" "n" "me" false "b" (some m.held) [] {} T0 0), .host (.synced 0 note)]
    syncsIn c == 1 && answers c == [([5], true)])
  let (t1', ct1') := play { m with page := .settings } [.host (.tapped one)]
  check "a tapped notice opens its message, from any screen [NTF-01]" (t1'.open' == some one && t1'.page == .none && t1'.wanted.isNone && ct1'.any fun c => match c with | .fetch _ r _ => r.id == one | _ => false)
  let (t2', ct2') := play m [.host (.tapped new)]
  let (t3', _) := play t2' [.host (.mail 0 [.ok (row 77 T0)] [] (some 10) none false)]
  check "one that is not here yet is fetched, and opens when it comes [NTF-01]" (t2'.open'.isNone && syncsIn ct2' == 1 && t3'.open' == some new && t3'.wanted.isNone)
  let (t4', _) := play shut [.host (.tapped new), .passphrase "x", .host (.unlocked 4 "me" { seq := 9 })]
  check "tapped while locked, it opens after the unlocking [NTF-01]" (t4'.open'.isNone && (play t4' [.host (.mail 4 [.ok (row 77 T0)] [] (some 10) none false)]).1.open' == some new)
  check "started by the tap, it opens too [NTF-01]" ((play { phase := .starting } [.host (.tapped one), .host (.booted "phone" "o" "n" "me" false "b" (some m.held) [] {} T0 0)]).1.open' == some one)
  check "one that is gone from the vault is said to be, and one that cannot be fetched now is said to need a connection" ((play t2' [.host (.synced 0 note)]).1.error.contains "not in the vault"
    && (play t2' [.host (.failed 0 "sync" "no-connection" "")]).1.error.contains "needs a connection")
  check "whoever goes elsewhere meanwhile is left there" (let (x, _) := play t2' [.select one, .host (.mail 0 [.ok (row 77 T0)] [] (some 10) none false)]; x.open' == some one)
  check "locked it is still told of mail; signed out, or removed, it is not [NTF-01, NTF-03]" (let on := { m with notices := true }
    (play on [.lock]).1.notices && !(play on [.signOut]).1.notices && !(play on [.host .revoked]).1.notices)

  -- Gmail, as Settings has it
  let acct : Gmail := { address := "alex@gmail.example", lapsed := false, fetched := some (T0 - HOUR), listed := 0, doubts := 0 }
  let saysG (as : List Gmail) : String := (view (play m [.settings, .host (.gmail as)]).1).toWire.toJson.compress
  check "SET-02: Settings asks the vault for the Gmail accounts, and names the command while there is none" ((play m [.settings]).2.any (fun c => c matches .gmail 0) && (saysG []).contains "mvault gmail" && !(saysG []).contains "gmail-archive")
  check "GML-09: an account that is well says when it was fetched; one that Google refuses says so, and what to do" ((saysG [acct]).contains "fetched 11:00" && !(saysG [acct]).contains "no longer accepts"
    && (saysG [{ acct with lapsed := true }]).contains "mvault gmail connect")
  check "GML-08: the switch is off at first, and turning it on is asked of the vault" (!m.prefs.gmailArchive && (play m [.archive true]).2.any (fun c => match c with | .setPref 0 j => j.compress == "{\"gmailArchive\":true}" | _ => false))

  -- recent syncs [HLT-05]
  let (h1, _) := play m [.host (.synced 0 { at' := T0 - HOUR, why := "each minute", got := 2, ended := "done" }), .page .syncs]
  let said := (view h1).toWire.toJson.compress
  check "recent syncs: when, why, how much and how each ended, and nothing of a message [HLT-05]" (["11:00", "each minute", "2 changes", "done"].all (said.contains ·) && ["Maya", "Subject"].all (!said.contains ·))

  -- lists
  let many := (List.range 300).map fun i => row (i + 1) (T0 - (i / 3) * HOUR) (i % 7 == 0)
  let big := { opened many 0 with held := { (opened many 0).held with floor := some (T0 - 50 * HOUR, hexId 152) } }
  let shown := big.shown.toList.map fun (r, _) => (r.arrived, r.id)
  check "a list is in order, each message once, also of one instant [LST-04]" (shown.eraseDups.length == shown.length && shown == shown.mergeSort fun a b => a.1 > b.1 || (a.1 == b.1 && a.2 ≥ b.2))
  check "nothing shows from below where the device stops holding everything" (shown.all (·.1 ≥ T0 - 50 * HOUR))
  let (p, cp) := play big [.older, .older]
  check "the end of what is here asks for the next page, once" ((cp.filter fun c => match c with | .more .. => true | _ => false).length == 1 && p.paging)

  -- at random: what is on the screen is always what the rows and the waiting operations say, through any answers
  let mut x := off
  let mut seed := 5
  let mut log : List Json := []
  let mut fine := true
  for _ in [0:600] do
    seed := rnd seed
    let id := hexId (seed / 8 % 5 + 1)
    let acts : List Msg := [.act .done [id], .act .undone [id], .act .toread [id], .act .untoread [id], .act (.snooze (T0 + 5 * DAY)) [id], .act .unsnooze [id],
      .act (.keep none) [id], .act .unkeep [id], .act .expire [id], .act .restore [id], .undo,
      .host (.tick T0 0), .host (.failed 0 "send" "no-connection" ""), .host (.acked 0 ((x.sending).getD "") (((x.held.ops.head?).map (·.what.ids)).getD []) 0 ""),
      .host (.acked 0 ((x.sending).getD "") [] 1 "no")]
    let (x', cs) := step (acts.getD (seed / 64 % acts.length) .undo) x
    log := log ++ persisted cs
    let back := log.foldl (Held.line []) off.held
    let same := Lst.every.all fun l => (back.shown l none T0).map (fun (r, k) => (r.id, k)) == (x'.held.shown l none T0).map (fun (r, k) => (r.id, k))
    fine := fine && same && back.ops == x'.held.ops
    x := x'
  check "after 600 random taps and answers, what is on disk is what is on the screen [OFF-03]" fine

  -- whatever a message holds, the screen answers [LST-14]
  let big := 25 * 1024 * 1024
  let hostile : List (String × String × String) := [("one endless word", "".pushn 'x' big, ""), ("a million addresses", String.join (List.replicate 1000000 "https://a.example/x "), ""),
    ("nothing but line ends", "".pushn '\n' big, ""), ("letters of four bytes", "".pushn '😀' (big / 4), ""), ("endless HTML", "", "<b>" ++ "".pushn '<' big), ("a million images", "x", String.join (List.replicate 100000 "<img src=\"http://a.example\">"))]
  for (what, text, html) in hostile do
    let body := Json.mkObj [("text", text), ("html", html), ("headers", Json.arr #[Json.arr #["subject", "x"]])]
    let t0 ← IO.monoMsNow
    -- `lazyPure`: worked out here and nowhere else, or the clock says nothing
    let (l, _) ← IO.lazyPure fun _ => letterOf one body
    let (shown, _) ← IO.lazyPure fun _ => play m [.select one, .host (.letter 0 l)]
    let t1 ← IO.monoMsNow
    let wire ← IO.lazyPure fun _ => (view shown).toWire.toJson.compress
    let size := wire.utf8ByteSize
    let t2 ← IO.monoMsNow
    check s!"LST-14: {what}: opened in {t1 - t0} ms, its screen made in {t2 - t1} ms" (t2 - t1 < 500 && t1 - t0 < 10000 && size < 1500000 && (text.length ≤ TEXT_SHOWN || wire.contains "only its beginning"))

  -- a device and a vault, with every kind of interruption [LST-07]
  let item (n seq arrived : Nat) (k : Marks) (sent gone : Bool) : Json :=
    if gone then Json.mkObj [("id", hexId n), ("seq", seq), ("state", "gone")] else
    Json.mkObj [("id", hexId n), ("seq", seq), ("state", if k.state == .expired then "expired" else "live"), ("folder", if sent then "sent" else "in"), ("arrived", arrived), ("size", 1),
      ("addresses", toJson ["a@mine.example"]), ("epoch", 1), ("envelope", "AA=="), ("done", toJson k.done), ("snooze", toJson k.snooze), ("toread", toJson k.toread), ("junk", toJson k.junk),
      ("kept", k.kept), ("expires", toJson k.expires), ("left", toJson k.left)]
  let mut heard : Array (Nat × Json) := #[]      -- the vault's: each message once, at its last change
  let mut at' := 0
  let mut dev : Model := { phase := .opened, now := T0, nonce := "bbbbbbbbbbbbbbbb", fetching := true }
  let mut disk : List Json := []
  let mut dice := 11
  let mut born := 0
  let mut agreed := true
  let mut met := 0
  let rowsOf (js : Array (Nat × Json)) : List (Except String Row) := js.toList.filterMap fun (_, j) => Row.ofItem? [] j
  for turn in [0:900] do
    dice := rnd dice
    -- the vault: mail comes, also late, and everything that can become of it does
    let n := if turn < 40 || dice / 8 % 4 == 0 then born + 1 else dice / 64 % max 1 born + 1
    if n > born then born := n
    let k := rnd (dice + n)
    let marks : Marks := { state := if k / 16 % 9 == 0 then .expired else .live, done := if k / 32 % 4 == 0 then some 5 else none, snooze := if k / 128 % 5 == 0 then some (T0 + DAY) else none,
                           toread := if k / 512 % 5 == 0 then some 3 else none, junk := if k / 2048 % 9 == 0 then some "spam" else none, expires := some (T0 + (k / 4096 % 90) * DAY), left := if k / 16 % 9 == 0 then some T0 else none }
    at' := at' + 1
    heard := (heard.filter fun (_, j) => (j.getObjValAs? String "id").toOption != some (hexId n)).push (at', item n at' (T0 - n % 37 * HOUR) marks (n % 8 == 0) (k / 65536 % 12 == 0))
    if dice / 1024 % 3 != 0 then continue
    -- the device: its first mail, or the heard from where it is, a few at a time
    let give (m : Model) (h : Host) : Model × List Json := let (m, cs) := step (.host h) m; (m, persisted cs)
    if dev.held.seq == 0 then
      let live := (heard.filter fun (_, j) => (Row.ofItem? [] j).any (fun r => r matches .ok _)).qsort fun a b =>
        let p (x : Nat × Json) := ((x.2.getObjValAs? Nat "arrived").toOption.getD 0, (x.2.getObjValAs? String "id").toOption.getD "")
        (p a).1 > (p b).1 || ((p a).1 == (p b).1 && (p a).2 > (p b).2)
      let first := (live.filter fun (_, j) => (j.getObjValAs? String "state").toOption == some "live").extract 0 6
      let last : Edge := if first.size < 6 then none else first.back?.bind fun (_, j) => do return (← (j.getObjValAs? Nat "arrived").toOption, ← (j.getObjValAs? String "id").toOption)
      let (d, l) := give dev (.mail dev.gen (rowsOf first) (first.toList.map (·.2)) (some at') (some last) false)
      dev := d; disk := disk ++ l
    else
      for _ in [0:dice / 4096 % 6] do
        let page := (heard.filter (·.1 > dev.held.seq)).extract 0 4
        if page.isEmpty then break
        let (d, l) := give dev (.mail dev.gen (rowsOf page) (page.toList.map (·.2)) (some (page.back?.map (·.1) |>.getD 0)) none true)
        dev := d
        disk := disk ++ l
        -- the app may end between two pages, or in the middle of writing one down
        if dice / 65536 % 5 == 0 then break
      -- up to date, each message it has is as the vault has it, before any restart could have put that right
      if dev.held.seq == at' then
        let now' : Held := (rowsOf heard).foldl (fun h r => match r with | .ok r => h.put r | .error _ => h) {}
        agreed := agreed && dev.held.rows.all fun id r => (now'.rows[id]?).any (·.marks == r.marks)
        met := met + 1
    if dice / 32768 % 4 == 0 then
      if dice / 131072 % 2 == 0 && dev.held.seq != 0 then
        -- a line cut short is the last: what it would have said, it asks for again, since the place in the heard is written after the mail
        disk := disk.dropLast
      dev := { dev with held := disk.foldl (Held.line []) {}, gen := dev.gen + 1, edges := [] }
  for _ in [0:2000] do
    let page := (heard.filter (·.1 > dev.held.seq)).extract 0 4
    if page.isEmpty then break
    dev := (step (.host (.mail dev.gen (rowsOf page) [] (some (page.back?.map (·.1) |>.getD 0)) none true)) dev).1
  let vault : Held := (rowsOf heard).foldl (fun h r => match r with | .ok r => h.put r | .error _ => h) {}
  let wrong := differs dev vault
  check s!"after {at'} changes, with {born} messages, interrupted anywhere, every list paged to its end is exactly the vault's, marks and all [LST-07]" (wrong.isEmpty && born > 100)
  unless wrong.isEmpty do IO.println s!"     differs: {wrong}"
  check s!"each of the {met} times it was up to date, it had each message as the vault did, and none that had left [LST-07]" (agreed && met > 50 && dev.held.rows.all fun id _ => vault.rows.contains id)

  -- nearly new devices: the newest few, and some that changed since, from anywhere in the lists
  let mut off' : List String := []
  for n in [0:20] do
    let all := (vault.shown .all none T0).toList.map (·.1)
    let first := all.take (3 + n)
    let edge : Edge := some ((first.getLast?.map fun r => (r.arrived, r.id)).getD (0, ""))
    let some' := all.filter fun r => rnd (r.seq + n) / 64 % 5 == 0
    let (d, _) := play { phase := .opened, now := T0, nonce := "cccccccccccccccc" } [.host (.mail 0 (first.map .ok) [] (some 1) (some edge) false), .host (.mail 0 (some'.map .ok) [] (some at') none false)]
    off' := differs d vault ++ off'
  check "a nearly new device shows no list with something missing in the middle of it [LST-04, LST-07]" off'.isEmpty
  unless off'.isEmpty do IO.println s!"     differs: {off'.eraseDups}"

  -- a new device's first mail in pages, newest first: each page brings a lower floor, and its rows stay, expiring or not
  let page1 := (List.range 5).map fun i => row (100 - i) (T0 - i * HOUR)
  let page2 := (List.range 5).map fun i => { row (95 - i) (T0 - (5 + i) * HOUR) with marks := {} }
  let edgeOf (p : List Row) : Edge := (p.getLast?.map fun r => (r.arrived, r.id))
  let (fresh2, _) := play { phase := .opened, now := T0, nonce := "cccccccccccccccc" }
    [.host (.mail 0 (page1.map .ok) [] (some 10) (some (edgeOf page1)) true), .host (.mail 0 (page2.map .ok) [] none (some (edgeOf page2)) true),
     .host (.mail 0 [] [] none (some none) false)]
  check "a new device keeps every page of its first mail, also what does not expire, down to where the vault's pages end [LST-01, LST-02]"
    ((page1 ++ page2).all fun r => fresh2.held.rows.contains r.id)

  -- locked
  let (l, cl) := play d [.lock]
  let words := (view l).toWire.toJson.compress
  check "locked: nothing of the mail is on the screen or in memory [KEY-08]" (!words.contains "Subject" && l.held.rows.isEmpty && cl.any (fun c => c matches .lock))
  check "an answer to a question from before the lock is not listened to" ((play l [.host (.mail 0 [.ok (row 1 T0)] [] (some 3) none false)]).1.held.rows.isEmpty)

  -- sign-in
  check "addresses of a sign-in are encoded and read back" (Access.query s!"https://x.example/cb?{Access.form [("a b", "c&d=é"), ("state", "~.-_")]}" == [("a b", "c&d=é"), ("state", "~.-_")])
  check "PKCE's published example (RFC 7636, B)" (Access.url64 (CryptoKit.sha256 "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk".toUTF8) == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")

  -- writing
  let place (m : Model) (field : String) : Option Nat := match (view m).toWire with
    | .screen _ _ kids _ _ _ => kids.findIdx? fun k => (k.toJson.compress.splitOn s!"\"id\":\"{field}\"").length > 1
    | _ => none
  let known := row 7 T0
  let (w0, _) := play { opened [known] 1 with senders := DeskTest.me, prefs := { sender := "me@mine.example" } } [.write]
  let typed : List Msg := [.type .to "may", .type .to "maya@press.example", .type .subject "R", .type .text "x", .type .to "ma", .send, .type .subject "Ro"]
  let (_, moved) := typed.foldl (fun (m, out) x => let m := (step x m).1; (m, out ++ ["to", "lines", "subject", "text"].map fun f => place m f)) (w0, [])
  check "while somebody types, no field of the editor moves, or the keyboard would go" (place w0 "subject" != none && (moved.all fun p => (["to", "lines", "subject", "text"].map fun f => place w0 f).contains p) &&
    (List.range typed.length).all fun i => (moved.drop (i * 4)).take 4 == ["to", "lines", "subject", "text"].map (place w0))
  let bad := (List.range 300).flatMap fun i => (DeskTest.wrong (i * 7919 + 1) 60).map fun w => s!"{i}: {w}"
  check "two devices write and send, requests and answers are lost, apps end: no word is lost and nothing goes twice [SEND-04]" bad.isEmpty
  for b in bad.take 10 do IO.println s!"     {b}"

  check "a link's host is the real one, whatever stands before it [LST-11]" (hostOf "https://bank.example@evil.example/x?y" == "evil.example" && hostOf "http://a.example/b" == "a.example")
  -- an empty vault [LST-20]
  let none' : Model := { phase := .opened, now := T0, counts := [("inbox", 0)] }
  check "a vault that never held mail says so, and names the command [LST-20]" ((view none').toWire.toJson.compress.contains "mvault import")
  check "one that is only done says that" (!(view { none' with held := { seq := 4 } }).toWire.toJson.compress.contains "mvault import")

/-- The buttons of a screen with a label: its key ("" for none), its label, and whether it can be pressed. -/
partial def keysOf (j : Json) : List (String × String × Bool) :=
  let t := (j.getObjValAs? String "t").toOption.getD ""
  let key := ((j.getObjVal? "decor").toOption.bind fun d => (d.getObjValAs? String "key").toOption).getD ""
  let own := if t == "button" then [(key, (j.getObjValAs? String "label").toOption.getD "", (j.getObjValAs? Bool "enabled").toOption.getD true)]
    else if t == "screen" && !key.isEmpty then [(key, "Refresh", true)] else []
  own ++ (match j.getObjValAs? (Array Json) "c" with | .ok a => a.toList.flatMap keysOf | .error _ => [])

/-! ## A Mac: the keys, the login and the menu bar's icon -/

def macTests : StateT S IO Unit := do
  let m := { opened (ms0 4) 4 with idiom := "mac", gen := 2 }
  let seen (m : Model) : String := (view m).toWire.toJson.compress
  let keys (m : Model) : List (String × String × Bool) := keysOf (view m).toWire.toJson
  let at' (m : Model) (next : Bool) : Option String := (play m [.move next]).1.open'
  -- the keys: LST-18 on a Mac, for what there is so far; new message, search and send come with their screens
  check "LST-18: with no message open the next one is the first, and there is none before" (at' m true == some (hexId 1) && at' m false == none)
  let o := (play m [.select (hexId 2)]).1
  check "LST-18: the next message and the one before, as the list has them, and no further than its ends"
    (at' o true == some (hexId 3) && at' o false == some (hexId 1) && at' (play m [.select (hexId 4)]).1 true == some (hexId 4) && at' (play m [.select (hexId 1)]).1 false == some (hexId 1))
  let w := (play { o with senders := DeskTest.me, prefs := { sender := "me@mine.example" } } [.write]).1
  check "LST-18: while a message is written the arrows are the text's" (w.editing.isSome && (w.beside true).isNone && (w.beside false).isNone && (play w [.move true]).1.editing == w.editing)
  check "LST-18: going on past what the list shows, it shows more" ((play { m with window := 1 } [.select (hexId 1), .move true]).1.window == 2)
  let l : Letter := { id := hexId 2, text := "Words", html := "<p>Words</p>", date := "", auto := "", remote := 2, links := [], ready := true }
  let e := ((o.held.rows[hexId 2]?).bind (·.env)).getD default
  let o := { o with letter := some l, held := o.held.put { row 2 (T0 - 2 * HOUR) with env := some { e with attachments := [⟨"a.pdf", "application/pdf", 9, none⟩] } } }
  let all := (keys o).filter (!·.1.isEmpty)
  check "LST-18: every action on a message has a key, as has fetching the mail"
    (["Done", "Snooze", "To read", "Keep", "Expire now", "Show as text", "Show 2 images from the web", "Save", "The whole message as a file", "Next message", "Previous message", "Refresh", "Move to Junk", "Search mail", "New message"].all fun w => all.any fun (_, label, on) => label == w && on)
  check "LST-18: no two have the same one" ((all.map (·.1)).eraseDups.length == all.length)
  check "LST-18: the opposites too, under the same keys" (let x := (play o [.act .done [hexId 2], .select (hexId 2), .act .toread [hexId 2], .act (.keep none) [hexId 2]]).1
    let x := { x with lst := .done }
    [("ctrl+cmd+a", "Not done"), ("cmd+shift+l", "Not to read"), ("cmd+shift+k", "Not kept"), ("cmd+z", "Undo")].all fun (k, w) => (keys x).any fun (k', w', _) => k == k' && w == w')
  -- starting at login, offered once
  let (f, cf) := play { m with login := some false } [.host .offerLogin]
  check "WORK-01: a Mac is asked whether the login starts MailVault, and that it was asked is kept" (f.ask == .startAtLogin && (seen f).contains "Start MailVault when you log in?" && cf.any (· matches .offered))
  check "WORK-01: Return does not say yes to a question that comes up by itself" (!((seen f).splitOn "Start at login\"").any fun t => (t.take 60).toString.contains "primary")
  check "WORK-01: yes starts it at login; not now leaves it" ((play f [.atLogin true]).2.any (fun c => match c with | .atLogin true => true | _ => false) && (play f [.atLogin true]).1.ask == .none
    && (play f [.dismiss]).2.isEmpty && (play f [.dismiss]).1.ask == .none)
  check "WORK-01: behind the passphrase, or over another question, it is not asked, and does not count as asked"
    ((play { m with phase := .locked } [.host .offerLogin]).2.isEmpty && (play { m with ask := .signOut } [.host .offerLogin]).2.isEmpty)
  -- the icon
  let locked := (play m [.lock]).1
  let out := (play m [.host (.failed 2 "sync" "sign-in" "x")]).1
  let lapsed := { m with gmail := some [{ address := "a@mine.example", lapsed := true, fetched := none, listed := 0, doubts := 0 }] }
  check "the icon says up to date, working, locked, or what it needs of the owner [WORK-02]"
    (barStatus m == "Up to date" && barStatus { m with syncing := true } == "Working" && barStatus locked == "Locked" && needsOwner out == some "Sign in again" && barStatus out == "Sign in again"
      && needsOwner lapsed == some "Gmail must be connected again" && [m, locked, { m with net := .offline }].all (needsOwner · |>.isNone))
  let bars (cs : List Cmd) : List (String × Bool × Bool) := cs.filterMap fun c => match c with | .bar s n l _ => some (s, n, l) | _ => none
  let told (m : Model) (x : Msg) := (stepAll x m)
  let (b1, c1) := told { m with bar := "Up to date" } (.host (.failed 2 "sync" "sign-in" "x"))
  check "it is told of each change, once [WORK-02]" (bars c1 == [("Sign in again", true, false)] && (bars (told b1 (.host (.tick T0 0))).2).isEmpty && bars (told b1 (.lock)).2 == [("Locked", false, true)])
  check "the menu's line about the sign-in opens the window where it can be given [WORK-02]" (let (x, cs) := play { out with page := .devices } [.host (.menu "status")]
    x.page == .none && cs.any (· matches .window) && (seen x).contains "Sign in again")
where
  ms0 (n : Nat) : List Row := (List.range n).map fun i => row (i + 1) (T0 - (i + 1) * HOUR)

def sortTests : StateT S IO Unit := do
  let ms := (List.range 5).map fun i => row (i + 1) (T0 - i * HOUR)
  let m := opened ms 5
  let one := hexId 1
  -- junk: labels, one act for many, and what "Not junk" remembers
  let jm := { opened ms 5 with labels := ({} : Std.HashMap String String).insert (hexId 1) "spam" |>.insert (hexId 2) "phishing" |>.insert (hexId 3) "" }
  check "JUNK-01: the rows say Spam? and Phishing?, and nothing moved" (jm.labelled == [(hexId 1, "spam"), (hexId 2, "phishing")] && ids jm == ids m && ["Spam?", "Phishing?", "Move 2 to Junk"].all fun w => ((view jm).toWire.toJson.compress).contains w)
  let (ja, jc) := play jm [.labelled]
  check "Move N to Junk names the number and asks first [JUNK-05]" (ja.ask == .toJunk [hexId 2] [hexId 1, hexId 2] && (sends jc).isEmpty && ((view ja).toWire.toJson.compress).contains "Move 2 to Junk?")
  let (jb, jc) := play ja [.toJunk]
  let marksOf (m : Model) (i : String) : Option String := ((m.held.rows[i]?).map m.held.marks).bind (·.junk)
  check "then exactly those go, each as what it looks like, in one operation; one Undo returns them [JUNK-05]" ((sends jc).length == 1 && marksOf jb (hexId 1) == some "spam" && marksOf jb (hexId 2) == some "phishing" && !(ids jb).contains (hexId 1) &&
    ids (play jb [.host (.acked 0 ((sends jc).head!.id) [hexId 1, hexId 2] 0 ""), .undo]).1 == ids m)
  check "an operation on disk reads back as it was, junk too" ((sends jc).all fun o => Op.ofLine? o.line == some o)
  let (jn, _) := play jm [.notJunk [hexId 1, hexId 2]]
  check "Not junk ends Spam? and never Phishing? [JUNK-10]" (jn.labelled == [(hexId 2, "phishing")])
  check "with the check switched off nothing is labelled, and nothing is looked at [JUNK-01]" ((({ jm with prefs := { junkCheck := false } } : Model).labelled).isEmpty && (checkSome ({ m with prefs := { junkCheck := false } }, [])).2.isEmpty && !(checkSome (m, [])).2.isEmpty)
  let (bl, bc) := play { m with open' := some one } [.blockAsk "maya@press.example", .block]
  check "blocking asks, tells the vault, and moves the message it was asked from" (marksOf bl one == some "spam" && bc.any fun c => match c with | .rule _ "maya@press.example" (some "block") => true | _ => false)
  -- boxes
  let boxed : Row := { row 8 (T0 - 60000) with addresses := ["hub@mine.example"], boxed := true }
  let bm := { opened (boxed :: ms) 5 with boxes := ["hub@mine.example"] }
  check "boxed mail is in its box and not in the Inbox" (!(ids bm).contains (hexId 8) && ids (play bm [.goTo (.box "hub@mine.example")]).1 == [hexId 8] && ((view (play bm [.openMailboxes]).1).toWire.toJson.compress).contains "hub@mine.example")

  let (bs, bsc) := play bm [.goTo (.box "hub@mine.example"), .host (.paged 0 (.box "hub@mine.example") [] [] none), .sweepAsk]
  check "Done all in a box asks of that box alone [ACT-07]" (bs.lst == .box "hub@mine.example" && bsc.any fun c => match c with | .sweepCount _ _ (some "hub@mine.example") => true | _ => false)

  -- invitations
  let ics (extra : String) (method : String := "REQUEST") (seq : Nat := 0) : String := "\r\n".intercalate (["BEGIN:VCALENDAR", s!"METHOD:{method}", "BEGIN:VEVENT", "UID:w1", s!"SEQUENCE:{seq}", "DTSTAMP:20261201T100000Z", "DTSTART;TZID=America/New_York:20261217T090000",
    "DTEND;TZID=America/New_York:20261217T100000", "SUMMARY:Site walk", "LOCATION:Dock 4", "ORGANIZER;CN=Nadia:mailto:nadia@arch.example", "ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:a@mine.example", "ATTENDEE;CN=Bo;PARTSTAT=ACCEPTED:mailto:bo@x.example"] ++ (if extra.isEmpty then [] else [extra]) ++ ["END:VEVENT", "END:VCALENDAR", ""])
  let cal := Vault.Invite.readText (ics "")
  let some ev := mainEvent cal | check "an invitation is read" false
  let half : Clocks := [(⟨"America/New_York", 1797498000000⟩, [-18000000, -18000000])]
  let clocks : Clocks := (⟨"America/New_York", 1797501600000⟩, [-18000000, -18000000]) :: half
  let copy (c : Vault.Invite.Calendar) (who : String := "nadia@arch.example") (proven : Bool := true) : Vault.Invite.Copy := { event := (mainEvent c).getD default, method := c.method, sender := who, proven }
  let berlin (_ : Int) : Int := 3600000
  let mt := meetingOf clocks berlin ["a@mine.example"] cal (copy cal) [] true
  check "the time here, and in its own zone when that is another [CAL-03]" (mt.time == "Thursday 17 Dec 2026, 15:00–16:00" && mt.there == "Thursday 09:00 in New York" && mt.place == "Dock 4" && mt.organizer == "Nadia" && mt.guests == [("a@mine.example", "Not answered"), ("Bo", "Yes")])
  check "which zones the device is asked about" ((asksOf [] cal ev).length == 2 && (asksOf half cal ev).length == 1 && (asksOf clocks cal ev).isEmpty)
  let later := Vault.Invite.readText (ics "" (seq := 2))
  let cancel := Vault.Invite.readText (ics "STATUS:CANCELLED" (method := "CANCEL") (seq := 3))
  let over := meetingOf clocks berlin [] cal (copy cal) [("other", copy later)] true
  check "CAL-01: one that a newer version overtook says so and names it, whichever came first; a stranger's changes nothing" (over.newer == some "other" && !over.standing.isEmpty && (meetingOf clocks berlin [] later (copy later) [("old", copy cal)] true).standing.isEmpty &&
    (meetingOf clocks berlin [] cal (copy cal) [("other", copy cancel)] true).newer == some "other" && (meetingOf clocks berlin [] cal (copy cal) [("other", copy later "eve@evil.example")] true).newer == none)
  let ir : Row := { row 9 T0 with env := some { sender := ⟨"Nadia", "nadia@arch.example"⟩, to := [], cc := [], more := 0, subject := "Invitation", preview := "", attachments := [⟨"invite.ics", "text/calendar", 1, none⟩], unparsed := false, invite := some 0, messageId := "<inv@arch.example>" } }
  let im := { opened [ir] 1 with senders := DeskTest.me, open' := some (hexId 9), letter := some { (default : Letter) with id := hexId 9, meeting := some mt } }
  let (ans, ac) := play im [.meet .yes]
  check "Yes is a message to the organizer from the invited address, which can be taken back and then goes once [CAL-04]" (match ans.papers with
    | [p] => p.draft.to == "nadia@arch.example" && p.draft.sender.address == "a@mine.example" && p.draft.subject == "Accepted: Site walk" && (p.draft.calendar.getD "").contains "PARTSTAT=ACCEPTED" && p.draft.inReplyTo == "<inv@arch.example>" && ans.leaving.isSome && ac.any (fun c => c matches .leave _ 8)
    | _ => false)
  check "it says that the answer is on its way, and No takes its place" (((view ans).toWire.toJson.compress).contains "Your answer, Yes, is on its way." && (play ans [.meet .no]).1.papers.length == 1)
  let sentRow : Row := { row 10 (T0 + 5) true with env := ir.env.map fun e => { e with subject := "Declined: Site walk", inReplyTo := "<inv@arch.example>" } }
  check "once sent, every device can say what was answered" ((answerState [] ({ im.held with rows := im.held.rows.insert sentRow.id sentRow }) ir (ir.env.getD default)).startsWith "You answered No.")
  check "an address that cannot send is said, and nothing is made" ((play { im with senders := {} } [.meet .yes]).1.papers.isEmpty && ((play { im with senders := {} } [.meet .yes]).1.error).contains "cannot send")

def openingTests : StateT S IO Unit := do
  let ms := (List.range 5).map fun i => row (i + 1) (T0 - i * HOUR)
  let m := opened ms 5
  let one := hexId 1
  -- what opening a message finds out
  let seen (m : Model) : String := (view m).toWire.toJson.compress
  let says (m : Model) (ws : List String) : Bool := ws.all fun w => (seen m).contains w
  let result (v : Vault.Junk.Verdict) (rs : List String) (unread := false) : Vault.Junk.Result := { verdict := v, reasons := rs.map fun s => { family := .phish, weight := 1, says := s }, unread, proven := false, hosts := [] }
  let reading (l : Letter) (k : Marks → Marks := id) : Model := { m with open' := some one, held := m.held.put { (row 1 T0) with marks := k (row 1 T0).marks }, letter := some { l with id := one, text := "Words." } }
  let offer : Vault.Unsubscribe.Offer := { way := .oneClick "https://lists.example/u?x", goesTo := "lists.example" }
  let calm := reading { (default : Letter) with looks := some (result .clean ["The sender is proved."]), offer := some offer }
  check "what looks right says nothing; what is labelled says why at its head, with every reason [JUNK-02]" (!says calm ["Check for spam or phishing"] && !says calm ["Nothing looks wrong", "Looks like spam"] &&
    says (reading { (default : Letter) with looks := some (result .spam ["Its links could not be read."] true), label := "spam" }) ["Looks like spam", "Its links could not be read.", "Not all of it could be read"])
  let spam := reading { (default : Letter) with looks := some (result .spam ["Spam's words."]), label := "spam", offer := some offer }
  check "what looks like spam says why at once, with Unsubscribe by the sender and Move to Junk [JUNK-03]" (says spam ["Looks like spam", "Spam's words.", "Move to Junk", "Unsubscribe · lists.example", "It's fine"])
  let phish := reading { (default : Letter) with looks := some (result .phishing ["It claims to be your bank."]), label := "phishing", links := ["https://evil.example/login"] }
  check "nothing to unsubscribe from is offered there" (!says phish ["Unsubscribe"])
  let (p1, pc) := play phish [.link "https://evil.example/login", .openLink]
  check "in what reads as phishing a link asks once more, naming its host [LST-12]" (pc.isEmpty && says (play phish [.link "https://evil.example/login"]).1 ["Open evil.example?"] && says p1 ["https://evil.example/login"] &&
    (play p1 [.openLink]).2.any (fun c => match c with | .open' "https://evil.example/login" => true | _ => false) && (play calm [.link "https://a.example", .openLink]).2.any fun c => match c with | .open' _ => true | _ => false)
  let (u1, uc1) := play calm [.leaveAsk]
  check "Unsubscribe shows where it goes, and one tap leaves the list at the vault, asking nothing [UNS-01]"
    (says calm ["Unsubscribe · lists.example"] && !says u1 ["Unsubscribe?"] && uc1.any fun c => match c with | .leaveLists [l] => l.offer == offer | _ => false)
  check "with one tap it says what the list answered; a page opens in the browser; a mail opens ready to send; each is remembered [UNS-02]"
    (says (play calm [.host (.leftList one "Unsubscribed from lists.example.")]).1 ["Unsubscribed from lists.example."] &&
     (play (reading { (default : Letter) with looks := some (result .clean []), offer := some { offer with way := .page "https://lists.example/p" } }) [.leaveAsk]).2.any (fun c => match c with | .open' "https://lists.example/p" => true | _ => false) &&
     (let (w, wc) := play { reading { (default : Letter) with looks := some (result .clean []), offer := some { way := .mail "leave@lists.example" "off" "please", goesTo := "leave@lists.example" } } with senders := DeskTest.me, prefs := { sender := "me@mine.example" } } [.leaveAsk]
      wc.any (fun c => match c with | .leaveLists _ => true | _ => false) && w.editing.isSome && w.papers.map (fun p => (p.draft.to, p.draft.subject, p.draft.text)) == [("leave@lists.example", "off", "please")]))
  let senderIds := calm.inboxFrom [(((row 1 T0).env).map (·.sender.address)).getD ""]
  check "unsubscribing marks the sender's held Inbox mail done at once, as one action with its own Undo, and asks the vault for the rest of its Inbox [UNS-03]"
    (!senderIds.isEmpty && u1.held.ops.length == 1 && ((u1.held.ops.head?.map (·.what.ids)).getD []).length == senderIds.length && u1.bulkBar.isSome
      && uc1.any fun c => match c with | .inbox _ (.leave _ ["maya@press.example"]) => true | _ => false)
  let many : List Leaving := [{ id := hexId 1, who := "a@x.example", offer }, { id := hexId 2, who := "b@y.example", offer := { way := .oneClick "https://y.example/u", goesTo := "y.example" } }, { id := hexId 3, who := "c@z.example", offer := { way := .page "https://z.example", goesTo := "z.example" } }]
  let (lm, _) := play m [.leaveMany [hexId 1, hexId 2, hexId 3], .host (.offers 0 many 2)]
  let (la, lac) := play lm [.leaveAllAsk]
  let (lb, lbc) := play la [.leaveAll]
  check "several lists: each named with where it goes, one question, each asked once, and each one's answer; what looks wrong is left out and said [UNS-04]"
    (says lm ["a@x.example", "asks lists.example", "b@y.example", "asks y.example", "c@z.example", "2 messages were left out"] && lac.isEmpty && says la ["Unsubscribe from 2?", "lists.example, y.example"] &&
     (lbc.filterMap fun c => match c with | .leaveLists ls => some (ls.map (·.id)) | _ => none) == [[hexId 1, hexId 2]] && says (play lb [.host (.leftList (hexId 2) "y.example did not answer.")]).1 ["y.example did not answer."])

  let crowd := (List.range 120).map fun i => s!"\"Guest, {i}\" <g{i}@x.example>"
  let party := letterOf one (Json.mkObj [("text", "Hi"), ("html", ""), ("headers", toJson #[#["to", ", ".intercalate crowd], #["cc", "G3@x.example, last@y.example"], #["auto-submitted", "auto-replied"]])]) |>.1
  let busy := { reading party with held := m.held.put { (row 1 T0) with addresses := ["me@mine.example"], env := (row 1 T0).env.map ({ · with to := (List.range 50).map fun i => { name := s!"Guest, {i}", address := s!"g{i}@x.example" }, more := 71 }) } }
  check "a message opens at once with its header, and the body follows; the header names everyone, the owner's address it reached, and that a machine answered [LST-08]"
    (says { busy with letter := none } ["Subject 1", "g49@x.example", "and 71 more", "reached me@mine.example", "Opening"] && party.named.length == 121 && says busy ["An automatic reply or notice.", "and 71 more: show all"] && !says busy ["last@y.example"] &&
      says (play busy [.showEveryone]).1 ["g119@x.example", "last@y.example"] &&
      says (reading (letterOf one (Json.mkObj [("text", "x"), ("html", ""), ("headers", toJson #[#["content-type", "multipart/report; report-type=delivery-status"]])])).1) ["A delivery report, sent by a mail server."])
  let all := (play { busy with senders := DeskTest.me, prefs := { sender := "me@mine.example" } } [.answer true]).1
  check "an answer to all says when not all are in it" (all.papers.any fun p => (p.draft.note.splitOn "71 more people").length == 2)

  -- health, and what an assistant did
  let well : Health := { checked := some T0, asked := T0, held := 12, expiring := 2, week := [("direct", 3), ("gmail", 5), ("again", 1)] }
  let set := { m with page := .settings, health := some well }
  check "Settings opens with health: that all is well and when that was looked at, and how much there is [HLT-04]" (says set ["All is well. Checked 12:00.", "12 messages held, 2 of them expiring within a week", "3 came directly, 5 from Gmail", "1 was a copy"])
  let sick := { set with health := some { well with needs := [{ what := "not-stored", since := some (T0 - HOUR) }, { what := "reconnect", which := "me@gmail.example" }, { what := "job", which := "expire" }] } }
  let place0 (w : String) : Nat := ((seen sick).splitOn w).headD "" |>.length
  check "or with what needs the owner, worst first, in words, each with what to do [HLT-01]" (!says sick ["All is well"] && place0 "Mail is not being stored since 11:00" < place0 "Google no longer accepts the connection" && place0 "run `mvault gmail connect` again" < place0 "Expiring old mail keeps failing" &&
    place0 "Expiring old mail keeps failing" < place0 "Tell me about new mail" && says { set with net := .signIn } ["Your sign-in to the vault has run out", "Sign in again"])
  check "Settings: this device, the others and the assistants, boxes, contacts and blocked senders, junk and lists, swipes, expiry, the sending name and address, notifications and Gmail's switches [SET-01]"
    (says { set with senders := DeskTest.me, gmail := some [{ address := "g@mine.example", lapsed := false, fetched := some T0, listed := 0, doubts := 0 }], rulings := [{ mark := "x", sender := "pest@ads.example", block := true, caught := 0 }], boxes := ["hub@mine.example"] }
      ["On this", "Lock", "Sign out", "Devices and assistants", "Boxes · 1", "Contacts and blocked · 1 blocked", "Move spam to Junk by itself", "Lists", "Swipe left", "Swipe right", "Mail is kept", "What others see as your name", "New messages come from", "Tell me about new mail", "Archive in Gmail"])
  let mailed := { set with gmail := some [{ address := "g@mine.example", lapsed := false, fetched := some T0, listed := 0, doubts := 0 }] }
  let (_, gc) := play mailed [.arrive true]
  check "GML-14: both of Gmail's switches are off at first; on arrival is asked of the vault, and then the one for done is not needed"
    (!mailed.prefs.gmailArrive && !mailed.prefs.gmailArchive && says mailed ["Archive in Gmail as it arrives", "Archive in Gmail when done"] &&
     (gc.any fun c => match c with | .setPref _ j => (j.getObjValAs? Bool "gmailArrive").toOption == some true | _ => false) &&
     !says { mailed with prefs := { mailed.prefs with gmailArrive := true } } ["Archive in Gmail when done"])
  check "a tapped notice of a problem opens it [NTF-05]" ((play m [.host .problem]).1.page == .settings)
  -- what an assistant asks (CLI-19 to CLI-26)
  let q : Asking := { id := hexId 900, who := "h", name := "Dot", why := "Find the invoice Acme sent in March", queries := ["Search: from:acme invoice, up to 5, with their text"] }
  let (am, acs) := step (.host (.asks m.gen (T0 + 1) [q])) m
  let judged := acs.any fun c => match c with | .judge a => a.id == q.id | _ => false
  check "CLI-22: a request shows who asks, what it says it is doing, each query in words, and that a model is being asked; and no answer is given yet"
    (am.request == some q && judged && says am ["Dot is asking", "Find the invoice Acme sent in March", "Search: from:acme invoice, up to 5, with their text", "Asking a model whether the description fits"] &&
     !acs.any fun c => match c with | .allow .. => true | _ => false)
  let verdict (v : String) := (step (.host (.verdict q.id v "")) am).1
  check "CLI-22: what the model found is said in words, and a request it could not check is never said to fit"
    (says (verdict "fits") ["A model finds that the description fits what it would run."] && says (verdict "differs") ["A model finds that the description does not fit what it would run."] &&
     says (verdict "unsure") ["A model could not tell whether the description fits what it would run."] && says (verdict "none") ["Could not be checked: no model answered on this device."] &&
     !says (verdict "none") ["A model finds that the description fits what it would run."] && !says am ["A model finds that the description fits what it would run."])
  check "CLI-22: a locked device shows no request and allows none"
    ((step (.host (.asks m.gen T0 [q])) { m with phase := .locked }).1.request.isNone && (step (.host (.asks (m.gen + 1) T0 [q])) m).1.request.isNone)
  let allowing (cs : List Cmd) := cs.filterMap fun c => match c with | .allow _ a person ten => some (a.id, person, ten) | _ => none
  let named : Asking := { q with id := hexId 902, queries := ["Read one message (3fa9c1d2…)", "Attachment 1 of one message (77aa01bc…)", "The drafts, with their text"], abouts := ["From Maya <maya@press.example>: Proof pages", "This device cannot find or open that message.", ""] }
  let (nm0, ncs0) := step (.host (.asks m.gen (T0 + 1) [named])) m
  check "CLI-22: a query that names a message shows its sender and subject, or that this device cannot find it; the model is asked with the queries' words alone"
    (says nm0 ["Read one message (3fa9c1d2…)", "From Maya <maya@press.example>: Proof pages", "This device cannot find or open that message."] &&
     ncs0.any fun c => match c with | .judge a => (MV.Judge.checkRequest a.why a.queries).compress.contains "3fa9c1d2" && !(MV.Judge.checkRequest a.why a.queries).compress.contains "Maya" && !(MV.Judge.checkRequest a.why a.queries).compress.contains "Proof pages" | _ => false)
  check "CLI-24: nothing is allowed before the model has answered; it can be denied at once"
    ((step (.askAllow false) am).2.isEmpty && (step (.askAllow true) am).2.isEmpty && (step .askDeny am).1.request.isNone)
  let (gm, gcs) := step (.askAllow false) (verdict "fits")
  check "CLI-24: Allow asks for the person, and the request stays on the screen while it is answered"
    (allowing gcs == [(q.id, true, false)] && (gm.request.map (·.going)) == some true && says gm ["Answering"] && (step (.askAllow false) gm).2.isEmpty && (step .askDeny gm).2.isEmpty)
  let (dm1, dcs1) := step (.askAllow false) (verdict "differs")
  let (_, dcs2) := step (.askAllow false) dm1
  check "CLI-24: a description the model says does not fit makes Allow ask once more"
    (allowing dcs1 == [] && says dm1 ["The description does not fit what it would run. Allow it all the same?", "Allow anyway"] && allowing dcs2 == [(q.id, true, false)])
  let (nm, ncs) := step .askDeny (verdict "differs")
  check "CLI-24: Deny tells the vault with what the model found, and nothing is run"
    (nm.request.isNone && allowing ncs == [] && ncs.any fun c => match c with | .deny _ id v => id == q.id && v == "differs" | _ => false)
  let (tm0, tcs0) := step (.askAllow true) (verdict "fits")
  let tm := (step (.host (.allowed m.gen q.id true "")) tm0).1
  let q2 := { q with id := hexId 901 }
  let (tm2, tcs2) := step (.host (.asks m.gen (T0 + 60000) [q2])) tm
  let other := (step (.host (.asks m.gen (T0 + 60000) [{ q2 with who := "else", name := "Duet" }])) tm).1
  let late := step (.host (.asks m.gen (T0 + 660000) [q2])) tm
  check "CLI-24: allowed for ten minutes, that assistant's next request is answered without asking, and every screen says so; another assistant's is asked, and so is one after the ten minutes"
    (allowing tcs0 == [(q.id, true, true)] && tm.request.isNone && says tm ["Dot is answered without asking until"] && allowing tcs2 == [(q2.id, false, false)] && (tm2.request.map (·.going)) == some true &&
     (other.request.map (·.going)) == some false && allowing late.2 == [] && late.1.trusted.isNone)
  check "CLI-24: allowing for ten minutes ends when the device locks, or when Stop is chosen; and not being allowed leaves none"
    ((step .lock tm).1.trusted.isNone && (step .endTrust tm).1.trusted.isNone && (step (.host (.allowed m.gen q.id true "Not allowed: nothing was answered.")) tm0).1.trusted.isNone)
  -- what an assistant asks to have done (CLI-31, CLI-32)
  let doing : Asking := { q2 with id := hexId 903, queries := ["Mark one message done (3fa9c1d2…)"], abouts := ["From Maya <maya@press.example>: Proof pages"], changes := true }
  let (dm, dcs) := step (.host (.asks m.gen (T0 + 60000) [doing])) tm
  let dm' := (step (.host (.verdict doing.id "fits" "")) dm).1
  check "CLI-32: a request that would do something is asked even of an assistant allowed for ten minutes, says that it changes mail, and cannot be allowed for ten minutes"
    ((dm.request.map (·.going)) == some false && allowing dcs == [] && says dm' ["Dot is asking", "What it would run and do", "This changes your mail", "Mark one message done (3fa9c1d2…)", "From Maya <maya@press.example>: Proof pages"] &&
     !says dm' ["Allow Dot for 10 minutes"] && allowing (step (.askAllow true) dm').2 == [(doing.id, true, false)])
  check "CLI-31: once it was done the vault is asked what changed"
    ((step (.host (.allowed m.gen doing.id false "")) (step (.askAllow false) dm').1).2.any fun c => match c with | .sync .. => true | _ => false)
  let mark := Vault.Ask.Query.mark "done" (hexId 1) none
  let wrote := Vault.Ask.Query.draft "" "" "" "Thank you." (some (hexId 1)) false
  check "CLI-31: what would be done is a query like any other: it is said in words, names its message, and comes back from its JSON as it was"
    (mark.inWords == s!"Mark one message done ({(hexId 1).take 8}…)" && (Vault.Ask.Query.mark "snooze" (hexId 1) (some 86400000)).inWords.endsWith ", until 1970-01-02 00:00 UTC" && mark.message? == some (hexId 1) &&
     wrote.inWords.startsWith "Write a draft that answers one message" && wrote.inWords.endsWith "(10 characters; it waits in Drafts, and only you send it)" &&
     [mark, wrote, .undo (hexId 2), .draft "a@b.example" "" "Hello" "Words" none false].all fun x => (Vault.Ask.Query.ofJson x.toJson).toOption == some x)
  check "CLI-31: a request that would do something must say why, even when it is one; and it can expire, block, report or send nothing"
    ((({ queries := [mark] } : Vault.Ask.Request).wrong.any (·.contains "says what it is doing")) && ({ why := "Clearing", queries := [mark] } : Vault.Ask.Request).wrong.isNone &&
     ["expire", "junk", "block", "send", "restore"].all (fun w => (Vault.Ask.Query.mark w (hexId 1) none).wrong.isSome) && (Vault.Ask.Query.mark "snooze" (hexId 1) none).wrong.isSome &&
     (Vault.Ask.Query.draft "" "" "" "Words" none false).wrong.isSome && (Vault.Ask.Query.draft "not an address" "" "" "Words" none false).wrong.isSome)
  let gonem := (step (.host (.asks m.gen (T0 + 2) [])) am).1
  check "CLI-25: a request that was answered elsewhere, or waited too long, leaves the screen and says so"
    (gonem.request.isNone && gonem.error == "What Dot asked was answered on another device, or waited too long." && (step (.host (.asks m.gen (T0 + 2) [])) gm).1.request.isSome)
  check "CLI-23: a device in front asks the vault which requests wait every five seconds, and says when it steps aside; the menu bar says an assistant is asking"
    ((step (.host .pulse) m).2.any (fun c => match c with | .asks _ => true | _ => false) && (step (.host .pulse) { m with phase := .locked }).2.isEmpty &&
     (step (.host (.front 0)) m).2.any (fun c => match c with | .presence true => true | _ => false) && (step (.host .aside) m).2.any (fun c => match c with | .presence false => true | _ => false) &&
     (step (.host .back) m).2.any (fun c => match c with | .presence false => true | _ => false) && (step (.host .askTapped) m).2.any (fun c => match c with | .asks _ => true | _ => false) &&
     needsOwner am == some "An assistant is asking" && barStatus am == "An assistant is asking")
  let asked := (play { m with page := .devices, devices := [{ id := "c", kind := "assistant", name := "Dot", seen := none, abilities := ["ask"] }] } [.did "c" "Dot", .host (.did [{ at' := T0 - HOUR, act := "asked-denied", n := 2, ids := [], why := "Tidy the newsletters", queries := ["The newest 20 in the Inbox"] }])]).1
  check "CLI-26: what an assistant asked is listed with what became of it, what it said and each query in words"
    (says asked ["Asked, and was denied: 2 queries", "Tidy the newsletters", "The newest 20 in the Inbox"])
  let dm := (play { m with page := .devices, devices := [{ id := "c", kind := "assistant", name := "Claude", seen := none, abilities := ["read"] }] } [.did "c" "Claude", .host (.did [{ at' := T0 - HOUR, act := "done", n := 3, ids := [] }, { at' := T0 - 2 * HOUR, act := "toread", n := 1, ids := [one] }])]).1
  let macs : List Peer := [{ id := "m", kind := "device", name := "Mac", seen := none, abilities := [] }, { id := "c", kind := "assistant", name := "Claude", seen := none, abilities := ["read"], on := some "m" }, { id := "d", kind := "assistant", name := "Other", seen := none, abilities := ["act"] }]
  let gone := says (play { m with page := .devices, devices := macs } [.revokeAsk "m" "Mac"]).1
  check "removing a Mac says which assistants go with it" (gone ["Remove Mac?", "The assistants set up on it go too: Claude."])
  check "what each assistant did, and when [CLI-14]" (says { m with page := .devices, devices := dm.devices } ["What it did"] && says dm ["Claude", "Marked done: 3 messages", "Tuesday 15 Dec 2026, 11:00", "Marked to read: Subject 1", "Tuesday 15 Dec 2026, 10:00"])

/-- Many requests at the moment a sign-in is about to run out, against a server that takes each renewal once. -/
def renewalTest : StateT S IO Unit := do
  let lock ← (Std.BaseMutex.new : IO _)
  let old : Access.Tokens := { access := "a0", refresh := some "r0", expires := some 1000, client := "c", endpoint := "https://x.example/token" }
  let kept ← (IO.mkRef (some old) : IO _)
  let good ← (IO.mkRef 0 : IO _)
  let asked ← (IO.mkRef 0 : IO _)
  let http : Access.Http := fun _ _ _ body => do
    asked.modify (· + 1)
    let n ← good.get
    IO.sleep 20
    if ((String.fromUTF8! body).splitOn s!"refresh_token=r{n}").length < 2 then return (400, "{}".toUTF8)
    good.set (n + 1)
    return (200, s!"\{\"access_token\":\"a{n + 1}\",\"refresh_token\":\"r{n + 1}\",\"expires_in\":900}".toUTF8)
  let one := Access.current lock kept.get (fun t => kept.set (some t)) http (pure 1000)
  let all ← ((List.range 12).mapM fun _ => IO.asTask (prio := .dedicated) one : IO _)
  let got := all.map fun t => match t.get with | .ok (some t) => t.access | .ok none => "over" | .error _ => "failed"
  check "a dozen requests at once renew the sign-in once, and all go on with the new one" (got.all (· == "a1") && (← (asked.get : IO _)) == 1) 
  -- the same one given twice is what ended it
  kept.set (some old)
  let late ← (one : IO _)
  check "a renewal that was used before is over, and says so" late.isNone

/-- The list that is kept from step to step is the one that all the mail gives, whatever happened and in whatever order. -/
def keptTest : StateT S IO Unit := do
  let mut m : Model := { opened ((List.range 60).map fun i => { (row (i + 1) (T0 - i * HOUR)) with addresses := [if i % 4 == 0 then "hub@mine.example" else "a@mine.example"], boxed := i % 4 == 0 }) 60 with boxes := ["hub@mine.example"] }
  let mut seed := 7
  let mut wrong : List String := []
  let mut mended := 0
  for n in List.range 1500 do
    seed := rnd seed
    let id := hexId (seed % 70 + 1)
    let pick := seed / 97 % 16
    let msg : Msg := match pick with
      | 0 => .act .done [id] | 1 => .act .undone [id] | 2 => .act (.snooze (m.now + seed % 5 * HOUR + 1)) [id] | 3 => .act .toread [id] | 4 => .undo
      | 5 => .act (.keep none) [id] | 6 => .act .expire [id] | 7 => .act .restore [id] | 8 => .host (.front (m.now + seed % 3 * HOUR))
      | 9 => .goTo (([.inbox, .snoozed, .expiring, .toread, .done, .all, .expired, .box "hub@mine.example"] : List Lst)[seed / 7 % 8]?.getD .inbox)
      | 10 => .act (.junk [] true) [id]
      | 11 => .host (.mail m.gen [.ok (row (seed % 90 + 1) (m.now - seed % 50 * HOUR))] [] none none false)
      | 12 => .host (.mail m.gen [.error id] [] none none false)
      | 13 => match m.held.ops.head? with | some o => .host (.acked m.gen o.id (o.what.ids.take (seed % 2)) 0 "") | none => .undo
      | 14 => .host (.mail m.gen ((List.range 700).map fun i => .ok (row (i + 100) (T0 - i * HOUR))) [] none none false)
      | _ => .act .done ((List.range 30).map fun i => hexId (i + seed % 40))
    let had := (m.listed.map (·.ver)).getD 0
    m := (stepAll msg m).1
    if m.held.ver != had && (m.held.since had).isSome then mended := mended + 1
    let said (a : Array (Row × Marks)) : List (String × Marks) := a.toList.map fun (r, k) => (r.id, k)
    match m.listed with
    | some s => unless said s.rows == said (m.held.shown m.lst (m.edge m.lst) m.now) && said m.shown == said s.rows do wrong := s!"step {n}, {pick}, {m.lst.key}" :: wrong
    | none => wrong := s!"step {n}: none kept" :: wrong
  check "the list kept between steps is always the one that all the mail gives" (wrong.isEmpty && mended > 300)
  unless wrong.isEmpty do IO.println s!"     {wrong.length} wrong, first: {wrong.reverse.take 3}"


/-- A device holds recent mail, and whatever a list needs whole (LST-04, OFF-01). -/
def trimTest : StateT S IO Unit := do
  let plain (n : Nat) : Row := { (row n (T0 - n * HOUR)) with marks := {} }
  let old := T0 - 9000 * HOUR
  let keepers : List Row :=
    [ { (row 9001 old) with marks := { snooze := some (T0 + DAY) } }, { (row 9002 old) with marks := { expires := some (T0 + DAY) } },
      { (row 9003 old) with marks := { toread := some T0 } }, { (row 9004 old) with boxed := true, addresses := ["hub@mine.example"], marks := { done := some T0 } },
      { (row 9005 old) with marks := { state := .expired, left := some T0 } }, { (row 9007 old) with marks := { done := some T0 } } ]
  let h : Held := ((List.range 7000).map (plain <| · + 1) ++ keepers ++ [{ (row 9006 old) with marks := {} }]).foldl Held.put {}
  -- an action waits on the last one, which is otherwise as old as all the others
  let h := h.setOps [{ id := "op", what := .act .toread [hexId 9007], made := T0, usual := T0 }] [hexId 9007]
  match h.trim T0 with
  | none => check "a device lets go of old mail" false
  | some t =>
    let ids := t.rows.fold (init := ([] : List String)) fun l id _ => id :: l
    check "a device keeps the newest 3,000 and lets go of the rest, and where it stops is said" (ids.length == 3004 && !t.rows.contains (hexId 9006) && (List.range 3000).all (fun i => t.rows.contains (hexId (i + 1))) && !t.rows.contains (hexId 3001) && t.floor == some (T0 - 3000 * HOUR, hexId 3000))
    check "what a list shows whole stays, however old: snoozed, to read, a box, and what an action waits on" (keepers.all fun r => r.id == hexId 9005 || r.id == hexId 9002 || t.rows.contains r.id)
    check "what expired is let go, whatever it was: Recently expired pages from the vault [BULK-10]" (!t.rows.contains (hexId 9005))
    check "and so is what expires: Expiring pages from the vault too, so a rule's 30 days grow no device [BULK-10]" (!t.rows.contains (hexId 9002))
    check "and as little is cut again soon: not until there is more" ((t.trim T0).isNone)
    let m : Model := { opened [] 0 with held := t, lst := .snoozed }
    check "a list shown whole is whole" (m.shown.toList.map (·.1.id) == [hexId 9001] && ({ m with lst := .box "hub@mine.example" } : Model).shown.size == 0)
  -- the same through a sync that brings the import's mail: the list pages to what was let go
  let m0 : Model := { opened [] 0 with gen := 3, edges := [(.all, some (T0, hexId 1))] }
  let rows := (List.range 7000).map fun i => Except.ok (plain (i + 1))
  let (m1, cs) := step (.host (.mail 3 rows [] (some 9) none false)) m0
  check "a sync that brings more than that lets go of the oldest, keeps where it stopped, and pages from there anew"
    (m1.held.rows.size == 3000 && m1.edges.isEmpty && (persisted cs).any (fun l => (l.getObjVal? "floor").toOption == some (floorJson (some (T0 - 3000 * HOUR, hexId 3000)))) && m1.edge .all == some (T0 - 3000 * HOUR, hexId 3000))

/-- A device far behind the vault begins again from the newest mail, and what waits stays (LST-07). -/
def anewTest : StateT S IO Unit := do
  let base := opened ((List.range 5).map fun i => row (i + 1) (T0 - (i + 1) * DAY)) 5
  let (w, _) := play { base with gen := 4, net := .offline } [.act .done [hexId 2]]
  let (a, cs) := play { w with net := .ok } [.host (.anew 4)]
  check "far behind, a device lets go of the mail it holds, keeps what waits, and its disk does the same [LST-07]"
    (a.held.rows.isEmpty && a.held.seq == 0 && a.held.floor.isNone && a.held.ops.length == 1 && cs.any (fun c => match c with | .anew => true | _ => false))
  let fresh := (List.range 3).map fun i => Except.ok (row (i + 100) (T0 - i * HOUR))
  let (b, _) := play a [.host (.mail 4 fresh [] (some 900000) (some (some (T0 - 2 * HOUR, hexId 102))) false)]
  check "then the newest mail is the Inbox, from where it follows the vault on"
    (b.shown.toList.map (·.1.id) == [hexId 100, hexId 101, hexId 102] && b.held.seq == 900000)
  check "an answer for a device that was locked since is not listened to" ((play a [.host (.anew 3)]).1.held.ops.length == 1 && (play w [.host (.anew 3)]).1.held.rows.size == 5)

/-- One verdict for each message, the same on every device; confident spam to Junk by an ordinary operation (JUNK-01). -/
def verdictTest : StateT S IO Unit := do
  let judgedRow (n : Nat) (level : String) : Row := { row n (T0 - n * HOUR) with verdict := some { level, reasons := ["Spam words"] } }
  let m := opened [judgedRow 1 "spam", judgedRow 2 "phishing", judgedRow 3 "clean", row 4 (T0 - 60000)] 4
  check "a row says what the vault's verdict says, on any device, with nothing judged here [JUNK-01]"
    (m.labelled == [(hexId 1, "spam"), (hexId 2, "phishing")])
  let judging := (checkSome (m, [])).2.findSome? fun c => match c with | .check _ rows => some (rows.map (·.1.id)) | _ => none
  check "any device judges at once what has no verdict, and only that [JUNK-01]" (judging == some [hexId 4])
  let mac := { m with idiom := "mac" }
  let js : List Judgment := [{ id := hexId 4, level := "spam", label := "spam", reasons := ["Spam words"], move := true }]
  let (a, acs) := step (.host (.labels mac.gen js)) { mac with checking := true }
  check "confident spam goes to Junk by one operation, and the vault is told the verdict [JUNK-01]"
    (a.held.ops.length == 1 && (a.held.ops.head?.map (·.what)) == some (.act .judged [hexId 4]) && acs.any (fun c => match c with | .verdicts _ v => v.length == 1 | _ => false)
      && (a.held.rows[hexId 4]?).any fun r => (a.held.marks r).junk == some "judged")
  let way : Leaving := { id := hexId 4, who := "news@shop.example", offer := { way := .oneClick "https://shop.example/u", goesTo := "shop.example" } }
  let (_, lcs) := step (.host (.labels mac.gen [{ js.head! with leave := some way }])) { mac with checking := true }
  check "spam moved by itself from a list with a proven one tap leaves the list too [UNS-06]"
    (lcs.any fun c => match c with | .leaveLists [l] => l.id == hexId 4 | _ => false)
  let off := { mac with prefs := { mac.prefs with junkAuto := false }, checking := true }
  let (b, _) := step (.host (.labels mac.gen js)) off
  check "with moving switched off it is only labelled" (b.held.ops.isEmpty && b.labelled == [(hexId 4, "spam"), (hexId 1, "spam"), (hexId 2, "phishing")])
  let kept := { mac with held := mac.held.put { row 4 (T0 - 60000) with marks := { (row 4 0).marks with cleared := true } }, checking := true }
  let (k, _) := step (.host (.labels mac.gen js)) kept
  check "what \"Not junk\" kept out is not moved again" ((k.held.rows[hexId 4]?).any fun r => (k.held.marks r).junk.isNone)

/-- Whoever the owner writes to is someone they know (JUNK-10). -/
def contactsTest : StateT S IO Unit := do
  let sent : Row := { row 7 (T0 - HOUR) (sent := true) with env := (row 7 0).env.map fun e => { e with to := [⟨"Ana", "Ana@Studio.example"⟩], cc := [⟨"", "bo@x.example"⟩] } }
  let mac := { opened [sent, row 8 (T0 - HOUR)] 1 with idiom := "mac" }
  let (a, cs) := step (.host (.synced mac.gen { at' := T0, why := "test", got := 0, ended := "done" })) mac
  let named := cs.findSome? fun c => match c with | .knowSent _ ps => some (ps.toArray.qsort (· < ·)).toList | _ => none
  check "once a run, the Mac names whom its Sent mail went to [JUNK-10]" (named == some ["ana@studio.example", "bo@x.example"] && a.knownSent)
  let (_, again) := step (.host (.synced mac.gen { at' := T0, why := "test", got := 0, ended := "done" })) a
  check "and not again in the same run" (!again.any fun c => match c with | .knowSent .. => true | _ => false)
  let phone := opened [sent] 1
  let (_, pcs) := step (.host (.synced phone.gen { at' := T0, why := "test", got := 0, ended := "done" })) phone
  check "a phone leaves that to the Mac" (!pcs.any fun c => match c with | .knowSent .. => true | _ => false)

/-- Junk and lists on the screen: Not junk at a message's head and on a swipe, lists never opened, one tap to leave (JUNK-04, UNS-07). -/
def junkScreensTest : StateT S IO Unit := do
  let says (m : Model) (ws : List String) : Bool := let t := (view m).toWire.toJson.compress; ws.all fun w => t.contains w
  let junked : Row := { row 3 (T0 - HOUR) with marks := { (row 3 0).marks with junk := some "judged" }, verdict := some { level := "spam", sure := true, reasons := ["Spam words."] } }
  let m := { opened [junked, row 4 (T0 - 2 * HOUR)] 1 with lst := .junk }
  let open' := (play m [.select (hexId 3), .host (.letter m.gen { (default : Letter) with id := hexId 3 })]).1
  check "in Junk a message says why at its head, with Not junk [JUNK-08]" (says open' ["In Junk: MailVault found it to be spam.", "Spam words.", "Not junk"])
  check "and a swipe right in the Junk list is Not junk [JUNK-04]" (says m ["Not junk"])
  let news : ListInfo := { mark := "aa", sender := "news@shop.example", came := 9, unopened := 8, last := T0, lastMsg := hexId 4 }
  let read : ListInfo := { mark := "bb", sender := "friend@club.example", came := 5, unopened := 1, last := T0, lastMsg := hexId 4 }
  let inbox := { opened [row 4 (T0 - 2 * HOUR)] 1 with lists := [news, read] }
  check "a list never opened is suggested at the head of the Inbox, one at a time [UNS-07]"
    (says inbox ["You haven't opened the last 8 from news@shop.example.", "Unsubscribe", "Keep"] && !says inbox ["friend@club.example"])
  let (_, lc) := play inbox [.leaveListOf "aa"]
  check "one tap on it opens its newest message for the way off" (lc.any fun c => match c with | .leaveFrom _ [(r, _)] => r.id == hexId 4 | _ => false)
  let (k, kc) := play inbox [.keepListOf "aa"]
  check "Keep asks no more" (!says k ["You haven't opened"] && kc.any fun c => match c with | .keepList _ "aa" => true | _ => false)
  let way : Leaving := { id := hexId 4, who := (((row 4 0).env).map (·.sender.address)).getD "", offer := { way := .oneClick "https://shop.example/u", goesTo := "shop.example" } }
  let (n, nc) := play inbox [.host (.leaveNow inbox.gen [way])]
  check "and leaves it, with its mail in the Inbox done in one operation [UNS-02]"
    (nc.any (fun c => match c with | .leaveLists [l] => l.id == hexId 4 | _ => false) && n.held.ops.length == 1)
  check "the Lists page names every list, the ones never opened first [UNS-04]"
    (says { inbox with page := .lists } ["Never opened", "Unsubscribe from all 1", "news@shop.example", "9 messages, the last 8 not opened", "All lists", "friend@club.example"])

def main : IO UInt32 := do
  let ((), s) ← (do tests; trimTest; keptTest; anewTest; verdictTest; contactsTest; junkScreensTest; renewalTest; sortTests; openingTests; startTest; macTests : StateT S IO Unit).run {}
  let ((), more) ← BulkTest.all.run 0
  let ((), quick) ← QuickTest.all.run 0
  let ((), splits) ← SplitTest.all.run 0
  let ((), wins) ← WinsTest.all.run 0
  let bad := s.bad + more + quick + splits + wins
  IO.println (if bad == 0 then "apptest: all hold" else s!"apptest: {bad} FAILED")
  return if bad == 0 then 0 else 1
