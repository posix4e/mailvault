import BulkTest
import Desk

/-! # Small wins, on the Mac with no simulator: run by `apptest`

How long a sent message can be taken back (SEND-10), Send and mark done (SEND-19), and a sender blocked with their mail
moved to Junk in one step (BULK-13). -/

namespace WinsTest
open MV Lean BulkTest

def leaving (cs : List Cmd) : List Nat := cs.filterMap fun c => match c with | .leave _ n => some n | _ => none
def saved (cs : List Cmd) : List String := cs.filterMap fun c => match c with | .setPref _ j => some j.compress | _ => none
def ruled (cs : List Cmd) : List (String × Option String) := cs.filterMap fun c => match c with | .rule _ s w => some (s, w) | _ => none
def doneOf (m : Model) (n : Nat) : Bool := ((m.held.rows[hexId n]?).map m.held.marks).any (·.done.isSome)

/-- A message on its way that answers this one. -/
def paper (answers : Option String) (calendar : Option String := none) : Paper :=
  { id := "p1", draft := { sender := ⟨"", "a@mine.example"⟩, to := "maya@press.example", subject := "Re: hello", text := "Yes.", answers, calendar }, changed := T0, fate := .asked "s1" }

def undoTime : T Unit := do
  let m := { opened [row 1 T0] with senders := DeskTest.me }
  let writes (m : Model) : List Nat := leaving (play m [.write, .type .to "maya@press.example", .type .text "Hello", .send]).2
  let set (n : Nat) : Model := { m with prefs := { m.prefs with undoSeconds := n } }
  check "a sent message waits the seconds the owner chose, 8 when none were, and never under 5 or over 30 [SEND-10]"
    (writes m == [8] && [5, 10, 20, 30].all (fun n => writes (set n) == [n]) && writes (set 0) == [5] && writes (set 900) == [30])
  let (s, _) := play m [.host (.gmail []), .settings]
  let (_, cs) := play s [.undoFor 4]
  check "Settings offers it and saves it for every device [SEND-10]"
    (says s "Undo send for" && says s "30 seconds" && saved cs == ["{\"undoSeconds\":30}"] && (play s [.undoFor 9]).2.isEmpty)
  let kept := (play m [.host (.facts m.gen [] { undoSeconds := 20, sendDone := true })]).2
  let back := (persisted kept).findSome? fun j => (j.getObjVal? "prefs").toOption.map prefsOf
  check "both settings are there again when the app opens without a connection, and a vault that knows neither gives 8 seconds and off [SEND-10, SEND-19]"
    (back.map (fun p => (p.undoSeconds, p.sendDone)) == some (20, true) && (prefsOf (Json.mkObj [])).undoSeconds == 8 && !(prefsOf (Json.mkObj [])).sendDone)

def sendAndDone : T Unit := do
  let m := { opened [row 1 T0, row 2 (T0 - HOUR)] with senders := DeskTest.me, papers := [paper (some (hexId 1))], prefs := { sendDone := true } }
  let sent (m : Model) (state : String) : Model × List Cmd := play m [.host (.sent m.gen "p1" "s1" state "")]
  let (a, ca) := sent m "sent"
  check "once a reply was sent, what it answers is done, and Undo brings that back [SEND-19]"
    (doneOf a 1 && !doneOf a 2 && (sends ca).map acts == ["done"] && a.papers.isEmpty && says a "Done: Subject 1" && !doneOf (play a [.undo]).1 1)
  check "refused, or with nobody knowing whether it was sent, the message stays where it was [SEND-19]"
    (["refused", "unknown", "sending"].all fun s => !doneOf (sent m s).1 1)
  check "off, for a new message, and for an answer to an invitation, nothing is marked done [SEND-19]"
    (!doneOf (sent { m with prefs := {} } "sent").1 1 && (sends (sent { m with papers := [paper none] } "sent").2).isEmpty
      && !doneOf (sent { m with papers := [paper (some (hexId 1)) (some "BEGIN:VCALENDAR")] } "sent").1 1)
  check "a message that is done already, or is not on this device, changes nothing and is not spoken of [SEND-19]"
    ((sends (sent { m with papers := [paper (some (hexId 77))] } "sent").2).isEmpty && (sent { m with papers := [paper (some (hexId 77))] } "sent").1.error.isEmpty)
  let reading := { m with open' := some (hexId 1) }
  let other : Paper := { paper none with id := "p2", fate := .draft }
  check "read alone, the answered message closes as Done closes it; while something else is written, nothing moves [SEND-19]"
    ((sent reading "sent").1.open'.isNone
      && (let w := (sent { reading with editing := some ("p2", none), papers := m.papers ++ [other] } "sent").1; w.open' == some (hexId 1) && (w.editing.map (·.1)) == some "p2" && doneOf w 1))
  let (_, cs) := play m [.sendDone false]
  check "Settings turns it off for every device [SEND-19]" (saved cs == ["{\"sendDone\":false}"])

def blocking : T Unit := do
  let news := Vault.Bulk.Target.ofAddress "news@shop.example"
  let hits := (List.range 600).map (fun i => hit (i + 1) "news@shop.example" news) ++ (List.range 10).map (fun i => hit (i + 700) "news@shop.example" news { done := some T0 })
    ++ [hit 800 "news@shop.example" news { kept := true }, hit 801 "news@shop.example" news { junk := some "spam" }]
  let m := opened [row 1 T0]
  let (o, co) := play m [.findBlock "News@Shop.example"]
  check "a message's Block, and move its mail to Junk… first shows everything from its sender, and changes nothing [BULK-13]"
    ((finds co).map (·.2) == [[news]] && o.finding.any (·.toBlock) && (sends co).isEmpty && (ruled co).isEmpty)
  let (s, _) := sheet m [news] "news@shop.example" hits
  check "the sheet names how many it moves, done or not, apart from what is kept or in Junk already [BULK-13]"
    (says s "Block and move 610 to Junk" && says s "the block stays until you lift it")
  let (b, cb) := play s [.findGo .block]
  let (b1, ops, _) := answerAll b
  check "it blocks the sender and moves their mail in parts, sparing what is left alone [BULK-13, BULK-03]"
    (ruled cb == [("news@shop.example", some "block")] && ops.map acts == ["junk", "junk"] && (ops.flatMap (·.what.ids)).length == 610
      && ops.all (fun o => o.spare == SPARES) && b.finding.isNone && says b1 "610 moved to Junk from news@shop.example")
  let bid := (b1.bulkBar.map (·.id)).getD ""
  let (u, cu) := play { b1 with busy := "" } [.bulkUndo bid]
  let (_, uops, _) := answerAll u
  check "one Undo brings all of it back, and leaves the block [BULK-13, BULK-04]"
    (uops.map undoes == (ops.map (·.id)).reverse && (ruled cu).isEmpty)
  let openOn (id : String) (idiom : String) : Option String := (play { s with open' := some id, idiom } [.findGo .block]).1.open'
  check "the open message that went to Junk closes, and one that did not stays [BULK-13]"
    ((openOn (hexId 1) "phone").isNone && openOn (hexId 800) "phone" == some (hexId 800))
  -- who may be blocked
  let label (m : Model) (ts : List Vault.Bulk.Target) (who : String) (hs := hits) : Option String :=
    let (s, _) := sheet m ts who hs; s.finding.bind (·.blockLabel s)
  let gmail := Vault.Bulk.Target.ofAddress "pal@gmail.com"
  let whole := (Vault.Bulk.Target.ofDomain? "gmail.com").getD news
  let shop := (Vault.Bulk.Target.ofDomain? "shop.example").getD news
  let dhits := [hit 1 "news@shop.example" shop, hit 2 "maya@shop.example" shop]
  let known : Model := { m with rulings := [{ mark := "k", sender := "maya@shop.example", block := false, caught := 0 }] }
  check "one address at a shared provider can be blocked; the provider, the owner's own addresses, a contact and several lists cannot [BULK-13, JUNK-06]"
    ((label m [gmail] "pal@gmail.com" [hit 1 "pal@gmail.com" gmail]).isSome && (label m [whole] "gmail.com" [hit 1 "pal@gmail.com" whole]).isNone
      && (label { m with senders := { addresses := ["news@shop.example"] } } [news] "news@shop.example").isNone
      && (label { m with rulings := [{ mark := "k", sender := "news@shop.example", block := false, caught := 0 }] } [news] "news@shop.example").isNone
      && (label m [news, gmail] "2 lists").isNone)
  let (d, _) := sheet known [shop] "shop.example" dhits
  let (d1, _) := play d [.findInclude { contacts := true }]
  let (d2, _) := play (sheet m [shop] "shop.example" dhits).1 [.findSender "maya@shop.example" false]
  check "a whole domain is not blocked while a contact in it, or an address unticked, would be caught too, and the sheet says why [BULK-13]"
    ((d.finding.bind (·.blockLabel d)).isNone && says d "your contacts, and a block would catch their new mail too" && (play d [.findGo .block]).2.isEmpty
      && (d1.finding.bind (·.blockLabel d1)) == some "Block and move 2 to Junk" && ruled (play d1 [.findGo .block]).2 == [("@shop.example", some "block")]
      && (d2.finding.bind (·.blockLabel d2)).isNone && (play d2 [.findGo .block]).2.isEmpty)
  let already : Model := { m with rulings := [{ mark := "b", sender := "news@shop.example", block := true, caught := 0 }] }
  let (e, _) := sheet already [news] "news@shop.example" hits
  check "one that is blocked already is not blocked again: only their mail moves [BULK-13]"
    ((e.finding.bind (·.blockLabel e)) == some "Move 610 to Junk" && (ruled (play e [.findGo .block]).2).isEmpty && !(sends (play e [.findGo .block]).2).isEmpty)

def all : T Unit := do
  undoTime; sendAndDone; blocking

end WinsTest
