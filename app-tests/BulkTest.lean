import App

/-! # Actions on many messages, on the Mac with no simulator: run by `apptest` (BULK) -/

namespace BulkTest
open MV Lean

def T0 : Nat := 1797336000000
def hexId (n : Nat) : String := let s := String.ofList (Nat.toDigits 16 n); "".pushn '0' (32 - s.length) ++ s

def row (n : Nat) (arrived : Nat) (sender : String := "news@shop.example") (marks : Marks := {}) : Row :=
  { id := hexId n, seq := n, sent := false, arrived, size := 1, addresses := ["a@mine.example"], marks
    env := some { sender := ⟨"Shop", sender⟩, to := [], cc := [], more := 0, subject := s!"Subject {n}", preview := "", attachments := [], unparsed := false } }

def opened (rows : List Row) : Model :=
  { phase := .opened, held := rows.foldl Held.put { seq := 9 }, now := T0, counts := [("inbox", rows.length), ("done", 0)], origin := "http://localhost:1",
    nonce := "aaaaaaaaaaaaaaaa" }

def play (m : Model) (ms : List Msg) : Model × List Cmd := ms.foldl (fun (m, cs) x => let (m', c) := step x m; (m', cs ++ c)) (m, [])
def persisted (cs : List Cmd) : List Json := cs.flatMap fun c => match c with | .persist l => l | _ => []
def sends (cs : List Cmd) : List Op := cs.filterMap fun c => match c with | .send _ o => some o | _ => none
def seen (m : Model) : String := (view m).toWire.toJson.compress
def says (m : Model) (w : String) : Bool := ((seen m).splitOn w).length > 1
def shownIds (m : Model) : List String := m.shown.toList.map (·.1.id)
def acts (o : Op) : String := match o.what with | .act a _ => (a.json [] 0).getObjValAs? String "act" |>.toOption.getD "" | .undo .. => "undo"
def undoes (o : Op) : String := match o.what with | .undo of _ => of | _ => ""

/-- The vault answers what is being sent, until nothing is, changing all it is asked: the model after, every operation
sent in order, and the commands. -/
def answerAll (m : Model) (most : Nat := 300) : Model × List Op × List Cmd := Id.run do
  let mut m := m
  let mut out : List Op := []
  let mut cs : List Cmd := []
  for _ in [0:most] do
    match m.sending.bind fun id => m.held.ops.find? (·.id == id) with
    | some o =>
      let (m', c) := step (.host (.acked m.gen o.id o.what.ids 0 "")) m
      m := m'
      out := out ++ [o]
      cs := cs ++ c
    | none => break
  return (m, out, cs)

abbrev T := StateT Nat IO

def check (what : String) (ok : Bool) : T Unit := do
  IO.println s!"{if ok then "ok  " else "FAIL"} {what}"
  unless ok do modify (· + 1)

def tests : T Unit := do
  let mine := (List.range 5).map fun i => row (i + 1) (T0 - i * HOUR)
  let other := row 2000 (T0 - HOUR) "friend@club.example"
  let m := opened (mine ++ [other])
  let ids := (List.range 1234).map (hexId <| · + 1)
  let all := ["kept", "toread", "snoozed", "boxed"]

  -- sent in parts, one at a time; what is done meanwhile goes first; a restart; one Undo
  let (a, ca) := play m [.bulk "news@shop.example" .done ids all]
  let first := sends ca
  check "a confirmed action sends its first part of 500 at once, sparing what was asked, and shows at once [BULK-02]"
    (first.length == 1 && (first.head?.map (·.what.ids.length)) == some 500 && (first.head?.map (·.spare)) == some all && a.held.ops.length == 1
      && shownIds a == [hexId 2000])
  check "it is written down before it goes, with all its messages [BULK-06]" ((persisted ca).any fun l => ((l.getObjVal? "bulk").toOption.bind (·.getObjValAs? (Array String) "ids" |>.toOption)).any (·.size == 1234))
  let (b, cb) := play a [.act .done [hexId 2000]]
  check "a single action meanwhile waits for the part on its way, and only that" ((sends cb).isEmpty && b.held.ops.length == 2 && b.undoable.isSome)
  let op1 := (first.head?.map (·.id)).getD ""
  let (c, cc) := play b [.host (.acked 0 op1 ((first.head?.map (·.what.ids)).getD []) 0 "")]
  let single := (b.held.ops.getLast?.map (·.id)).getD ""
  check "single actions are not held up behind it: the one taken meanwhile goes before the next part [BULK-06]"
    ((sends cc).map (·.id) == [single] && c.held.ops.length == 2 && (c.held.ops.getLast?.map (·.what.ids.length)) == some 500)
  let (d, cd) := play c [.host (.acked 0 single [hexId 2000] 0 "")]
  let part2 := sends cd
  check "then the next part" (part2.length == 1 && (part2.head?.map (·.what.ids)) == some ((ids.drop 500).take 500))
  check "a later action leaves the action's own Undo, and the last Undo is still the single one [BULK-04]" (d.bulkBar.isSome && b.undoable.isSome && says d "500 so far")
  -- the app is closed with the second part on its way, and opened again
  let lines := persisted (ca ++ cb ++ cc ++ cd)
  let held := lines.foldl (Held.line []) m.held
  let r : Model := { opened [] with held, nonce := "bbbbbbbbbbbbbbbb" }
  let (r1, cr1) := play r [.host (.tick T0 0)]
  check "after a restart the action is there, and the part that was on its way goes again, as the same operation [BULK-06]"
    (r.held.bulks.length == 1 && (sends cr1).map (fun o => (o.id, o.spare)) == part2.map (fun o => (o.id, o.spare)) && (r.bulkBar.map (·.ids.size)) == some 1234)
  let (r2, rest, cr2) := answerAll r1
  let parts := [first.head?, part2.head?].filterMap id ++ rest.drop 1
  check "a confirmed action finishes after a restart: every message goes once, in 3 operations of at most 500 [BULK-06]"
    (parts.length == 3 && parts.flatMap (·.what.ids) == ids && parts.all (·.what.ids.length ≤ 500) && (r2.bulkBar.map (·.going)) == some false
      && r2.held.ops.isEmpty && (sends cr2).length == 1)
  check "its bar says what it did, and from whom" ((r2.bulkBar.map (·.words)) == some "1,234 marked done from news@shop.example" && says r2 "1,234 marked done from news@shop.example")
  let bid := (r2.bulkBar.map (·.id)).getD ""
  let (u, cu) := play r2 [.bulkUndo bid]
  check "Undo shows at once what it takes back, also after the restart" ((mine.map (·.id)).all (shownIds u).contains)
  let (u2, undos, _) := answerAll u
  check "1,234 ids as 3 ops; an e in between; restart; one Undo sends 3 undos [BULK-04]"
    (undos.length == 3 && undos.map undoes == (parts.map (·.id)).reverse && (sends cu).length == 1 && u2.bulkBar.isNone && u2.held.ops.isEmpty)
  check "its Undo lasts 7 days, or until it is dismissed [BULK-04]"
    (({ r2 with now := T0 + 8 * DAY } : Model).bulkBar.isNone && (play { r2 with now := T0 + 8 * DAY } [.bulkUndo bid]).2.isEmpty
      && (play r2 [.bulkDismiss bid]).1.bulkBar.isNone && (play (play r2 [.bulkDismiss bid]).1 [.bulkUndo bid]).2.isEmpty)
  check "what ended 7 days ago is forgotten, also on disk" (let x := (play { r2 with now := T0 + 8 * DAY } [.host (.tick (T0 + 8 * DAY) 0)]).1
    x.held.bulks.isEmpty && (tidied (lines.toArray ++ (persisted cr2).toArray) x.held).all fun l => (l.getObjVal? "bulk").toOption.isNone && (l.getObjVal? "bulkAt").toOption.isNone)
  check "the journal made tidy says the same of it" (let t := tidied (lines.toArray ++ (persisted (cr1 ++ cr2)).toArray) r2.held
    ((t.toList.foldl (Held.line []) m.held).bulks.map fun x => (x.id, x.sent, x.answered, x.ops, x.was.length)) == r2.held.bulks.map fun x => (x.id, x.sent, x.answered, x.ops, x.was.length))

  -- a refused part stops the rest
  let many := (List.range 2214).map (hexId <| · + 10000)
  let (g, _) := play (opened []) [.bulk "shop.example" .done many []]
  let (g3, three, _) := answerAll g 3
  let op4 := (g3.sending).getD ""
  let (g4, cg4) := play g3 [.host (.refused 0 op4 "bad-request" "It was not understood.")]
  check "a refused part stops the rest, and says how many were done [BULK-04]"
    (three.length == 3 && g4.error == "Did 1,500 of 2,214; Undo takes those back." && g4.held.ops.isEmpty && (sends cg4).isEmpty && says g4 "Did 1,500 of 2,214"
      && (play g4 [.host (.tick T0 0)]).2.all fun c => !(c matches .send ..))
  let (_, undos4, _) := answerAll (play g4 [.bulkUndo ((g4.bulkBar.map (·.id)).getD "")]).1
  check "and Undo takes back the three that were done, newest first [BULK-04]" (undos4.map undoes == (three.map (·.id)).reverse)
  -- an Undo before a part left the device: it never goes
  let (o, _) := play { opened [] with net := .offline } [.bulk "shop.example" .done many []]
  let (o2, co2) := play o [.bulkUndo ((o.bulkBar.map (·.id)).getD "")]
  check "taken back offline before anything left, nothing ever goes [BULK-04]" (o2.held.ops.isEmpty && (sends co2).isEmpty && (play { o2 with net := .ok } [.host (.tick T0 0)]).2.all fun c => !(c matches .send ..))

  -- Expire asks first, goes as Done then Expire, and never takes kept mail
  let kept := row 10001 (T0 - HOUR) (marks := { kept := true })
  let plain := row 10002 (T0 - HOUR)
  let e := opened [kept, plain]
  let (x, cx) := play e [.bulk "shop.example" .expire many ["toread", "snoozed", "boxed"]]
  check "Expire asks first, naming the number and the 7 days [BULK-05]"
    (cx.isEmpty && x.ask == .bulk 2214 "shop.example" && says x "Expire 2,214?" && says x "7 days" && x.held.ops.isEmpty)
  check "and asked, nothing happens until yes" ((play x [.dismiss]).1.held.ops.isEmpty && (play x [.dismiss, .bulkSure]).2.isEmpty)
  let (y, cy) := play x [.bulkSure]
  let yops := y.held.ops
  check "yes: each part goes as Done and then Expire, both sparing kept mail and what was not ticked [BULK-11, BULK-03]"
    ((yops.map acts) == ["done", "expire"] && yops.all (fun o => o.spare.contains "kept" && o.spare.contains "toread" && o.what.ids.length == 500)
      && (sends cy).length == 1 && ((sends cy).head?.map (fun o => (o.json.getObjValD "do").getObjValD "spare")) == some (toJson ["kept", "toread", "snoozed", "boxed"]))
  let km := (y.held.rows[kept.id]?).map y.held.marks
  let pm := (y.held.rows[plain.id]?).map y.held.marks
  check "Expire never takes kept mail, on the screen as at the vault [BULK-03]" (km.any (fun k => k.state == .live && k.done.isNone) && pm.any (·.state == .expired))
  let (y2, _, _) := answerAll y 4
  check "its count is what Expire changed, not Done before it" ((y2.bulkBar.map (·.changed)) == some 1000)
  -- Recently expired can restore all, in parts
  let (z, cz) := play { opened [] with lst := .expired } [.bulkRestoreAsk, .bulkRestore]
  check "Restore all asks first, then asks the vault for all of Recently expired [BULK-05]"
    (cz.any (fun c => match c with | .everyId _ .expired "restore" => true | _ => false) && z.busy == "Finding what expired")
  let (z2, cz2) := play z [.host (.everyId z.gen "restore" ((List.range 1100).map (hexId <| · + 30000)))]
  check "and restores them all in parts, with one Undo [BULK-05]"
    ((sends cz2).map acts == ["restore"] && (z2.bulkBar.map (·.count)) == some 3 && z2.busy.isEmpty && says (play { opened [] with ask := .restoreAll 1100 } []).1 "Restore all 1,100?")
  check "Restore all over 25,000 asks about the newest 25,000, and says the rest stay for the next [BULK-05]"
    (says (play { opened [] with ask := .restoreAll 40000 } []).1 "Restore the newest 25,000 of 40,000?" && says (play { opened [] with ask := .restoreAll 40000 } []).1 "The other 15,000 stay in Recently expired"
      && (play z [.host (.everyId z.gen "restore" ((List.range 25000).map (hexId <| · + 40000)))]).1.error == "The newest 25,000 are restored. Restore all again for the rest.")

  -- a part whose answer was lost may have been done: Undo takes it back after it, never drops it
  let (f1, cf1) := play m [.bulk "news@shop.example" .done ids all]
  let op1 := ((sends cf1).head?.map (·.id)).getD ""
  let (f2, _) := play f1 [.host (.failed f1.gen "send" "no-connection" "No connection.")]
  let (f3, cf3) := play f2 [.bulkUndo ((f2.bulkBar.map (·.id)).getD "")]
  check "a part whose answer was lost is taken back after it, not dropped, since the vault may have done it [BULK-04]"
    (f2.sending.isNone && f3.held.ops.any (·.id == op1) && f3.held.ops.any (fun o => undoes o == op1)
      && !(persisted cf3).any fun l => (l.getObjValAs? String "refused").toOption == some op1)
  let (u1, cu1) := play m [.act .done [hexId 1]]
  let uop := ((sends cu1).head?.map (·.id)).getD ""
  let (u2, _) := play u1 [.host (.failed u1.gen "send" "no-connection" "No connection."), .undo]
  check "and so is a single action's [ACT-02]" (u2.held.ops.any (·.id == uop) && u2.held.ops.any (fun o => undoes o == uop))

  -- an Expire part whose Done went and whose Expire was refused
  let (h1, _) := play m [.bulk "news@shop.example" .expire ((List.range 1200).map (hexId <| · + 1)) all, .bulkSure]
  let (h2, _) := play h1 [.host (.acked h1.gen (h1.sending.getD "") [] 0 "")]
  let (h3, _) := play h2 [.host (.refused h2.gen (h2.sending.getD "") "bad-request" "It was not understood.")]
  check "an Expire part whose Done went and whose Expire was refused says what was done, not that nothing was [BULK-04]"
    (h3.error == "Expired 0 of 1,200, and marked 500 more done that the vault would not expire; Undo takes those back." && h3.bulkBar.isSome)

  -- a large action grows no device
  let plainRow (n : Nat) : Row := row n (T0 - n * HOUR)
  let (k1, _) := step (.host (.mail 3 ((List.range 7000).map fun i => .ok (plainRow (i + 1))) [] (some 9) none false)) { opened [] with gen := 3 }
  let gone := (List.range 20000).map fun i => hexId (i + 50000)
  let (k2, _) := play k1 [.bulk "shop.example" .expire gone [], .bulkSure]
  let (k3, kops, _) := answerAll k2 100
  let expiredRow (i : Nat) : Row := row (i + 50000) (T0 - (i + 50000) * HOUR) (marks := { state := .expired, left := some T0, expires := some (T0 + DAY) })
  let item (i : Nat) : Json := Json.mkObj [("id", hexId (i + 50000)), ("state", "expired")]
  let (k4, ck4) := step (.host (.mail 3 ((List.range 20000).map fun i => .ok (expiredRow i)) ((List.range 20000).map item) (some 30000) none false)) k3
  check s!"held count stays near KEEP+ROOM after 20,000 expired: {k4.held.rows.size} held [BULK-10]"
    (kops.length == 80 && k1.held.rows.size == KEEP && k4.held.rows.size ≤ KEEP + ROOM && (persisted ck4).all fun l => (l.getObjVal? "row").toOption.isNone)
  check "Recently expired shows nothing it does not have whole: it pages from the vault [BULK-10]"
    ((play k4 [.goTo .expired]).2.any (fun c => match c with | .more _ .expired none => true | _ => false) && ({ k4 with lst := .expired } : Model).shown.isEmpty)

  -- the other ways to more than 500 go in parts too
  let crowd := (List.range 700).map fun i => row (i + 1) (T0 - i * 60000)
  let way : Leaving := { id := hexId 1, who := "news@shop.example", offer := { way := .oneClick "https://shop.example/u", goesTo := "shop.example" } }
  let (l1, cl1) := play (opened crowd) [.host (.leaveNow 0 [way])]
  let (l2, lops, _) := answerAll l1
  check "leaving a list with 700 in the Inbox marks all 700 done, in 2 parts with one Undo [BULK-04]"
    ((sends cl1).length == 1 && lops.length == 2 && (lops.flatMap (·.what.ids)).length == 700 && (l2.bulkBar.map (·.words)) == some "700 marked done from news@shop.example"
      && cl1.any (fun c => c matches .leaveLists ..))
  let expiring := (List.range 900).map fun i => row (i + 1) (T0 - i * 60000) (marks := { expires := some (T0 + DAY) })
  let (e1, _) := play { opened expiring with lst := .expiring } [.keep (expiring.map (·.id)), .keepFor none]
  let (_, eops, _) := answerAll e1
  check "Keep all in Expiring with 900 keeps all 900, in 2 parts [BULK-04]"
    (eops.length == 2 && (eops.flatMap (·.what.ids)).length == 900 && eops.all (acts · == "keep") && (e1.bulkBar.map (·.ids.size)) == some 900)
  let labelled := (List.range 600).map fun i => row (i + 1) (T0 - i * 60000)
  let ph := (List.range 600).filterMap fun i => if i % 2 == 0 then some (hexId (i + 1)) else none
  let (j1, _) := play { opened labelled with ask := .toJunk ph (labelled.map (·.id)) } [.toJunk]
  let (_, jops, _) := answerAll j1
  check "Move 600 to Junk moves all 600 in 2 parts, each naming only its own phishing [BULK-04]"
    (jops.length == 2 && (jops.flatMap (·.what.ids)).length == 600 && jops.all (fun o => match o.what with | .act (.junk p _) is => p.all is.contains && p.length * 2 == is.length | _ => false))
  -- a refusal is said, never taken for an answer
  let (s1, cs1) := play m [.act .done [hexId 2000]]
  let sop := ((sends cs1).head?.map (·.id)).getD ""
  let (s2, cs2) := play s1 [.host (.refused 0 sop "bad-request" "It was not understood.")]
  check "a refused action is said, and the screen is as before it [ACT-05]"
    (s2.error == "The vault did not do that. It was not understood." && s2.held.ops.isEmpty && (shownIds s2).contains (hexId 2000) && s2.undoable.isNone
      && (persisted cs2).any fun l => (l.getObjValAs? String "refused").toOption == some sop)

/-! ## Finding, choosing and unsubscribing -/

def hit (n : Nat) (sender : String) (t : Vault.Bulk.Target) (k : Vault.Bulk.Marks := {}) : Vault.Bulk.Hit × Vault.Bulk.Marks :=
  ({ id := hexId n, sender, at' := T0 - n * 60000, target := t }, k)

def finds (cs : List Cmd) : List (Nat × List Vault.Bulk.Target) := cs.filterMap fun c => match c with | .findAll _ t ts => some (t, ts) | _ => none
def looksAsked (cs : List Cmd) : List (List String × List String) := cs.filterMap fun c => match c with | .looks _ _ s ps => some (s, ps.map (·.1)) | _ => none
def leaves (cs : List Cmd) : List (List String) := cs.filterMap fun c => match c with | .leaveLists ls => some (ls.map (·.who)) | _ => none
def inboxAsked (cs : List Cmd) : List Paging := cs.filterMap fun c => match c with | .inbox _ p => some p | _ => none
def firstIdx (cs : List Cmd) (p : Cmd → Bool) : Option Nat := cs.findIdx? p

/-- The sheet after a whole search that found these. -/
def sheet (m : Model) (ts : List Vault.Bulk.Target) (label : String) (hits : List (Vault.Bulk.Hit × Vault.Bulk.Marks)) (offers : List Leaving := []) : Model × List Cmd :=
  let (a, ca) := play m [.findAll ts label]
  let t := ((finds ca).head?.map (·.1)).getD 0
  let (b, cb) := play a [.host (.foundAll a.gen t hits 400000 400000 false)]
  let (c, cc) := play b [.host (.looks b.gen t ["Sale"] offers 0)]
  (c, ca ++ cb ++ cc)

/-- The Inbox's senders so far, as the grouping sends them while it pages (BULK-09). -/
def soFarIn (m : Model) (token : Nat) (rows : List (String × String × String × Nat)) : Msg :=
  .host (.inboxSoFar m.gen token (groups rows) rows.length)

def findTests : T Unit := do
  let news := Vault.Bulk.Target.ofAddress "news@shop.example"
  let inbox : Vault.Bulk.Marks := {}
  let done : Vault.Bulk.Marks := { done := some (T0 - DAY) }
  -- 37 in the Inbox, 2,177 done, 3 kept and 2 to read
  let hits := (List.range 37).map (fun i => hit (i + 1) "news@shop.example" news inbox) ++ (List.range 2177).map (fun i => hit (i + 100) "news@shop.example" news done)
    ++ (List.range 3).map (fun i => hit (i + 3000) "news@shop.example" news { kept := true }) ++ (List.range 2).map (fun i => hit (i + 3100) "news@shop.example" news { toread := some T0 })
  let m := opened []
  let (a, ca) := play m [.findFrom "News@Shop.example"]
  let t := ((finds ca).head?.map (·.1)).getD 0
  let (a1, _) := play a [.host (.finding a.gen t 212000 400000 40)]
  check "it looks through all mail for the address, counting as it goes, and nothing can be pressed until it is whole [BULK-02]"
    ((finds ca).map (·.2) == [[news]] && (a1.finding.map (·.words)) == some "Looked through 212,000 of 400,000: 40 found" && (a1.finding.map fun f => f.buttons.all (!·.2.2)) == some true)
  check "the whole of the sender's site is offered, never a shared provider or the owner's own domain [BULK-01]"
    ((a.finding.bind (·.wider)) == Vault.Bulk.Target.ofDomain? "shop.example"
      && ((play m [.findFrom "pal@gmail.com"]).1.finding.bind (·.wider)).isNone
      && ((play { m with senders := { domains := ["mine.example"] } } [.findFrom "robot@mail.mine.example"]).1.finding.bind (·.wider)).isNone)
  let (s, cs) := sheet m [news] "news@shop.example" hits
  let f := s.finding.getD default
  check "once whole: the count, each address, where the mail is and what is left alone [BULK-01]"
    (f.ready && f.found == 2219 && f.marking.senders == [("news@shop.example", 2219)] && f.marking.where'.done == 2177 && f.marking.where'.inbox == 42
      && f.marking.left.kept == 3 && f.marking.left.toread == 2 && f.subjects == ["Sale"])
  check "each button names what it would change, apart from what is already so [BULK-02]"
    ((f.buttons.map (·.2.1)) == ["Mark 37 done (2,177 already done)", "Unsubscribe and mark 37 done", "Unsubscribe and expire 2,214…", "Expire 2,214…"]
      && (f.buttons.map (·.2.2)) == [true, false, false, true] && f.first == .done)
  check "the newest message is asked for its subject and its way off; no envelope was opened for the search [BULK-07]"
    ((looksAsked cs).map (·.2) == [[hexId 1]] && ((looksAsked cs).head?.map (·.1)) == some [hexId 1, hexId 2, hexId 3])
  let (g, cg) := play s [.findGo .done]
  let gone := (sends cg).flatMap (·.what.ids)
  check "Done acts only on the 37 shown, in one part, sparing what was not ticked [BULK-02]"
    (gone == (List.range 37).map (hexId <| · + 1) && ((sends cg).head?.map (·.spare)) == some SPARES && g.finding.isNone && (g.bulkBar.map (·.target)) == some "news@shop.example")
  check "closing the sheet stops its search" ((play a [.findClose]).2.any (fun c => match c with | .findAll _ _ [] => true | _ => false) && (play a [.findClose]).1.finding.isNone)
  check "a late answer to an earlier search is not listened to" ((play s [.host (.foundAll s.gen (t + 99) [] 1 1 false)]).1.finding.map (·.found) == some 2219)
  -- ticked in: to read is taken, kept never by Expire
  let (s2, _) := play s [.findInclude { toread := true, kept := true }]
  let f2 := s2.finding.getD default
  check "what is ticked in is taken; Expire never takes kept mail, ticked or not [BULK-03]"
    (f2.marking.change == 42 && f2.expiring.change == 2216 && f2.expiring.left.kept == 3 && spareOf f2.ticked .expire == ["kept", "snoozed", "boxed"] && spareOf f2.ticked .done == ["snoozed", "boxed"])
  let (x, cx) := play s2 [.findGo .expire]
  check "Expire asks first, naming the number, and then goes sparing kept mail [BULK-05, BULK-03]"
    (cx.isEmpty && x.ask == .bulk 2216 "news@shop.example" && says x "Expire 2,216?"
      && ((play x [.bulkSure]).2 |> sends |>.all fun o => o.spare.contains "kept" && !o.spare.contains "toread"))
  let (s3, _) := play s [.findSender "news@shop.example" false]
  check "an address unticked is not acted on" ((s3.finding.map (·.marking.change)) == some 0 && (s3.finding.map fun f => f.buttons.head?.map (·.2.2)) == some (some false))

  -- unticked senders are not unsubscribed from, nor contacts the owner made since
  let shop := (Vault.Bulk.Target.ofDomain? "shop.example").getD news
  let wayOf (id : Nat) (who host : String) : Leaving := { id := hexId id, who, offer := { way := .oneClick s!"https://{host}/u", goesTo := host } }
  let dhits := (List.range 5).map (fun i => hit (i + 1) "news@shop.example" shop) ++ (List.range 3).map (fun i => hit (i + 50) "orders@shop.example" shop)
  let (d1, _) := sheet m [shop] "shop.example" dhits [wayOf 1 "news@shop.example" "shop.example", wayOf 50 "orders@shop.example" "shop.example"]
  let (d2, _) := play d1 [.findSender "orders@shop.example" false]
  let (_, cd3) := play d2 [.findGo .unsubscribeDone]
  let (d4, _) := play d2 [.findSender "news@shop.example" false]
  check "an address unticked is neither marked nor unsubscribed from; with every address unticked Unsubscribe cannot be pressed [BULK-02, BULK-07]"
    (leaves cd3 == [["news@shop.example"]] && ((sends cd3).flatMap (·.what.ids)) == (List.range 5).map (hexId <| · + 1)
      && (d4.finding.map fun f => (f.leaving.length, f.first == .done, (f.buttons.getD 1 default).2.2)) == some (0, true, false)
      && (play d4 [.findGo .unsubscribeDone]).2.isEmpty)
  let (c2, _) := play d1 [.host (.sorted d1.gen [{ mark := "r1", sender := "orders@shop.example", block := false, caught := 0 }] [])]
  let (_, cc3) := play c2 [.findGo .unsubscribeDone]
  check "a contact made after the search, on another device, is left alone when the action runs, and not unsubscribed from [BULK-03]"
    (((sends cc3).flatMap (·.what.ids)) == (List.range 5).map (hexId <| · + 1) && leaves cc3 == [["news@shop.example"]])

  -- 25 lists that all unsubscribe through one host
  let ls25 : List ListInfo := (List.range 25).map fun i => { mark := s!"m{i}", sender := s!"list{i}@send.example", came := 10, unopened := 9, last := T0, lastMsg := hexId (9100 + i) }
  let (k1, ck1) := play { m with lists := ls25 } [.findLists (ls25.map (·.mark))]
  let kt := ((finds ck1).head?.map (·.1)).getD 0
  let khits := (List.range 25).flatMap fun i => (List.range 4).map fun j => hit (10000 + i * 10 + j) s!"list{i}@send.example" (Vault.Bulk.Target.ofList s!"list{i}@send.example")
  let (k2, ck2) := play k1 [.host (.foundAll k1.gen kt khits 10 10 false)]
  let (k3, _) := play k2 [.host (.looks k2.gen kt [] ((List.range 25).map fun i => wayOf (9100 + i) s!"list{i}@send.example" "manage.lists.example") 0)]
  let (_, ck4) := play k3 [.findGo .unsubscribeDone]
  check "everything from 25 lists asks each list's newest message for its way off, and Unsubscribe leaves all 25, also through one host, and marks all their mail [UNS-04, BULK-07]"
    ((looksAsked ck2).map (·.2.length) == [25] && (leaves ck4).map (·.length) == [25] && (k3.finding.map (·.marking.change)) == some 100)

  -- more senders than have a checkbox drawn
  let many := (List.range 120).map fun i => hit (20000 + i) s!"s{i}@shop.example" shop
  let (w1, _) := sheet m [shop] "shop.example" many
  let (w2, _) := play w1 [.findMoreSenders]
  check "past 50 addresses the sheet shows more at a time, so that any of them can be unticked [BULK-01, BULK-02]"
    (says w1 "Show more: 70 addresses more" && !(List.range 120).all (fun i => says w1 s!"s{i}@shop.example · 1") && (List.range 120).all (fun i => says w2 s!"s{i}@shop.example · 1"))

  -- a domain: contacts and the owner's own are left alone (BULK-03), with over 2,000 contacts paged from the vault
  let page (after : Option String) : Vault.Ask Json := do
    let all := (List.range 2105).map fun i => Json.mkObj [("mark", Json.str s!"m{i}"), ("n", toJson i)]
    let start := (after.bind String.toNat?).getD 0
    let these := (all.drop start).take 2000
    return Json.mkObj [("rulings", Json.arr these.toArray), ("next", if start + 2000 < all.length then Json.str (toString (start + 2000)) else .null)]
  let got ← (allRulings page).run
  let paged := match got with | .ok rs => rs.size | .error _ => 0
  let contacts : List Ruling := (List.range 2105).map fun i => { mark := s!"m{i}", sender := s!"c{i}@shop.example", block := false, caught := 0 }
  let shop := (Vault.Bulk.Target.ofDomain? "shop.example").getD news
  let dhits := [hit 1 "c2100@shop.example" shop, hit 2 "deals@em.shop.example" shop, hit 3 "me@shop.example" shop, hit 4 "c5@shop.example" shop { folder := "sent" }]
  let dm := { m with rulings := contacts, senders := { addresses := ["me@shop.example"] } }
  let (d, _) := sheet dm [shop] "shop.example" dhits
  let fd := d.finding.getD default
  let (d2, _) := play d [.findInclude { contacts := true }]
  check s!"with {paged} contacts, paged from the vault 2,000 at a time, a contact's mail in a domain action is left alone unless ticked [BULK-03]"
    (paged == 2105 && fd.marking.ids == [hexId 2] && fd.marking.left.contact == 1 && fd.marking.left.own == 1 && fd.marking.left.sent == 1
      && (d2.finding.map (·.marking.ids)) == some [hexId 1, hexId 2])

  -- unsubscribing from the sheet
  let way : Leaving := { id := hexId 1, who := "news@shop.example", offer := { way := .oneClick "https://shop.example/u", goesTo := "shop.example" } }
  let (u, _) := sheet m [news] "news@shop.example" hits [way]
  let fu := u.finding.getD default
  check "with a way off, Unsubscribe is offered, and is what Return does" ((fu.buttons.map (·.2.2)) == [true, true, true, true] && fu.first == .unsubscribeDone)
  let (u1, cu1) := play u [.findGo .unsubscribeDone]
  let li := firstIdx cu1 fun c => c matches .leaveLists ..
  let si := firstIdx cu1 fun c => c matches .send ..
  let (u2, _) := play u1 [.host (.leftList (hexId 1) "shop.example did not take it. Its page: https://shop.example/u")]
  check "Unsubscribe and mark done leaves by the list's header, then marks, and the marking stays when the list refuses [BULK-07]"
    (leaves cu1 == [["news@shop.example"]] && decide (li.getD 999 < si.getD 0) && (sends cu1).flatMap (·.what.ids) == (List.range 37).map (hexId <| · + 1)
      && u2.held.ops.length == 1 && says u2 "Its page: https://shop.example/u")
  let (v1, cv1) := play u [.findGo .unsubscribeExpire]
  check "Unsubscribe and expire asks first, and leaves nothing until it is sure [BULK-07, BULK-05]"
    (leaves cv1 == [] && v1.ask == .bulk 2214 "news@shop.example" && leaves (play v1 [.dismiss, .bulkSure]).2 == []
      && (let (_, c) := play v1 [.bulkSure]; leaves c == [["news@shop.example"]] && (sends c).map acts == ["done"]))
  let page' : Leaving := { way with offer := { way := .page "https://shop.example/p", goesTo := "shop.example" } }
  let (_, cp) := play (sheet m [news] "news@shop.example" hits [page']).1 [.findGo .unsubscribeDone]
  check "a page opens after the action" (decide ((firstIdx cp fun c => c matches .open' ..).getD 0 > (firstIdx cp fun c => c matches .send ..).getD 999))
  check "with no way off, Unsubscribe does nothing but say so" ((play s [.findGo .unsubscribeDone]).2.isEmpty)
  -- what looks off or like phishing is never written to
  let body := Json.mkObj [("text", "Sale"), ("html", ""), ("headers", toJson #[#["list-unsubscribe", "<https://shop.example/u>"], #["list-id", "<news.shop.example>"]])]
  let r := row 1 T0
  let e := r.env.getD default
  let clean := offerOf {} r e body
  check "a found message's way off is its list header; one the vault holds as phishing or off, or reported phishing, is never written to [BULK-07]"
    (clean.1.isSome && (offerOf {} { r with verdict := some { level := "phishing" } } e body) == (none, true)
      && (offerOf {} { r with verdict := some { level := "off" } } e body) == (none, true) && (offerOf {} { r with marks := { junk := some "phishing" } } e body) == (none, true))

  -- one tap from a message, by every way: all of the sender's Inbox mail, held or not, with one Undo
  let held := (List.range 400).map fun i => row (i + 1) (T0 - i * 60000)
  let other := row 5000 (T0 - HOUR) "friend@club.example"
  let base := { opened (held ++ [other]) with senders := { domains := ["mine.example"] }, prefs := { sender := "me@mine.example" }, open' := some (hexId 1) }
  let ways : List (String × Vault.Unsubscribe.Way) :=
    [("one tap", .oneClick "https://shop.example/u"), ("a page", .page "https://shop.example/p"), ("a mail", .mail "leave@shop.example" "unsubscribe" "please")]
  let vaultInbox := (List.range 700).map (fun i => (hexId (i + 1), "news@shop.example", "Shop", T0 - i * 60000)) ++ [(hexId 5000, "friend@club.example", "Pal", T0 - HOUR)]
  let mut all3 := true
  for (name, w) in ways do
    let o : Vault.Unsubscribe.Offer := { way := w, goesTo := "shop.example" }
    let open1 := { base with letter := some { (default : Letter) with id := hexId 1, offer := some o } }
    let (l1, cl1) := play open1 [.leaveAsk]
    let p := (inboxAsked cl1).head?.getD (.group 0)
    let bid := match p with | .leave b _ => b | _ => ""
    let (l2, cl2) := play l1 [.host (.inbox l1.gen p vaultInbox false)]
    let lines := persisted (cl1 ++ cl2)
    let (l3, lops, _) := answerAll l2
    let (_, undos, _) := answerAll (play l3 [.bulkUndo bid]).1
    let restarted := lines.foldl (Held.line []) base.held
    let ok := leaves cl1 == [["news@shop.example"]] && p == .leave bid ["news@shop.example"] && (sends cl1).length == 1
      && ((restarted.bulks.find? (·.id == bid)).map (·.ids.size)) == some 700
      && lops.length == 2 && (lops.flatMap (·.what.ids)).length == 700 && !(lops.flatMap (·.what.ids)).contains (hexId 5000)
      && undos.length == 2 && (l3.bulkBar.map (·.words)) == some "700 marked done from news@shop.example"
      && (name != "a page" || cl1.any (fun c => c matches .open' ..)) && (name != "a mail" || l1.editing.isSome)
    -- taken back before the rest came: nothing is added to it
    let (z, _) := play l1 [.bulkUndo bid]
    let ok := ok && ((play z [.host (.inbox z.gen p vaultInbox false)]).1.held.bulks.find? (·.id == bid) |>.map (·.ids.size)) == some 400
    unless ok do IO.println s!"     by {name}: {lops.length} parts, {(lops.flatMap (·.what.ids)).length} ids, {undos.length} undos, {(inboxAsked cl1).length} pagings"
    all3 := all3 && ok
  check "700 Inbox messages, 400 of them held, by one tap, a page and a mail: all 700 marked done in 2 parts, the rest of the Inbox from the vault, one Undo, also after a restart [UNS-03]" all3
  check "the rest of the sender's Inbox is looked for by the cards, whatever the size of the Inbox, and nobody else's is taken [UNS-03]"
    ((play base [.host (.inbox base.gen (.leave "x" ["news@shop.example"]) vaultInbox false)]).2.isEmpty)

  -- offline: the rest is owed, kept over a restart, and asked for once there is a connection
  let oneTap := { (default : Letter) with id := hexId 1, offer := some { way := .oneClick "https://shop.example/u", goesTo := "shop.example" } }
  let (n1, cn1) := play { base with letter := some oneTap, net := .offline } [.leaveAsk]
  let nb := ((n1.held.bulks.head?).map (·.id)).getD ""
  let nheld := (persisted cn1).foldl (Held.line []) base.held
  let (n2, cn2) := play { n1 with net := .ok } [.host (.synced n1.gen { at' := T0, why := "back again", got := 0, ended := "ok" })]
  let (n3, _) := play n2 [.host (.inbox n2.gen (.leave nb ["news@shop.example"]) vaultInbox false)]
  check "unsubscribed with no connection, the rest of the sender's Inbox is owed, also over a restart, and marked done once there is one [UNS-03]"
    (inboxAsked cn1 == [] && ((nheld.bulks.find? (·.id == nb)).map (·.owed)) == some ["news@shop.example"]
      && inboxAsked cn2 == [.leave nb ["news@shop.example"]] && ((n3.held.bulks.find? (·.id == nb)).map fun b => (b.ids.size, b.owed)) == some (700, [])
      && inboxAsked (owedInbox n3).2 == [])
  -- dismissed before the rest came
  let (e1, _) := play { base with letter := some oneTap } [.leaveAsk]
  let eb := ((e1.held.bulks.head?).map (·.id)).getD ""
  let (e2, _) := play e1 [.bulkDismiss eb]
  let (e3, _) := play e2 [.host (.inbox e2.gen (.leave eb ["news@shop.example"]) vaultInbox false)]
  check "dismissed before the rest of the Inbox came, its Undo shows again for all of it [UNS-03, BULK-04]"
    (e2.bulkBar.isNone && (e3.bulkBar.map (·.ids.size)) == some 700)

  -- the Lists page: leaving never-opened lists, after one preview of all their mail (UNS-04)
  let l1 : ListInfo := { mark := "aa", sender := "news@shop.example", came := 900, unopened := 9, last := T0, lastMsg := hexId 9001 }
  let l2 : ListInfo := { mark := "bb", sender := "deals@club.example", came := 40, unopened := 7, last := T0, lastMsg := hexId 9002 }
  let lm := { m with lists := [l1, l2] }
  let lt := [Vault.Bulk.Target.ofList "news@shop.example", Vault.Bulk.Target.ofList "deals@club.example"]
  let (p1, cp1) := play lm [.findLists ["aa", "bb"]]
  let lhits := (List.range 600).map (fun i => hit (i + 1) "news@shop.example" (lt.headD news)) ++ (List.range 40).map (fun i => hit (i + 700) "deals@club.example" (lt.getD 1 news) done)
  let pt := ((finds cp1).head?.map (·.1)).getD 0
  let (p2, cp2) := play p1 [.host (.foundAll p1.gen pt lhits 10 10 false)]
  let ws : List Leaving := [way, { id := hexId 9002, who := "deals@club.example", offer := { way := .oneClick "https://club.example/u", goesTo := "club.example" } }]
  let (p3, _) := play p2 [.host (.looks p2.gen pt [] ws 0)]
  let (_, cp4) := play p3 [.findGo .unsubscribeDone]
  check "leaving the lists never opened can mark all their mail done, after one preview naming both and each count [UNS-04]"
    ((finds cp1).map (·.2) == [lt] && (p1.finding.map (·.label)) == some "2 lists" && (looksAsked cp2).map (·.2) == [[hexId 9001, hexId 9002]]
      && (p3.finding.map fun f => (f.marking.change, f.marking.already, f.buttons.getD 1 default |>.2.1)) == some (600, 40, "Unsubscribe and mark 600 done")
      && leaves cp4 == [["news@shop.example", "deals@club.example"]] && ((sends cp4).flatMap (·.what.ids)).length == 500)
  let (q1, cq1) := play { lm with lists := [l1] } [.leaveUnopened]
  check "a list's newest message not held here is asked of the vault for its way off [UNS-04]"
    (q1.busy == "Unsubscribing" && cq1.any fun c => match c with | .leaveLast _ [(id, _)] => id == hexId 9001 | _ => false)

  -- the Inbox by sender (BULK-09)
  let (b1, cb1) := play m [.groupInbox]
  let (b2, _) := play b1 [.host (.inbox b1.gen (.group b1.inboxToken) vaultInbox false)]
  let gs := b2.grouped.getD #[]
  check "the Inbox grouped by sender from the vault's whole Inbox, the most first, each with its count [BULK-09]"
    (inboxAsked cb1 == [.group b1.inboxToken] && (gs.toList.map fun g => (g.address, g.ids.size)) == [("news@shop.example", 700), ("friend@club.example", 1)] && b2.busy.isEmpty)
  let (b3, cb3) := play b2 [.groupDone "news@shop.example"]
  check "Done all of one sender goes in parts, sparing what is kept, to read, snoozed or boxed, and the group goes [BULK-09]"
    ((sends cb3).length == 1 && ((sends cb3).head?.map (·.spare)) == some SPARES && (b3.bulkBar.map (·.ids.size)) == some 700 && (b3.grouped.map (·.size)) == some 1)
  check "unsubscribing from one asks the vault for its newest message's way off" ((play b2 [.groupLeave "friend@club.example"]).2.any fun c => match c with | .leaveLast _ [(id, _)] => id == hexId 5000 | _ => false)
  -- everything in a box, by the vault's count
  check "everything in this box is counted at the vault, for that box alone [ACT-07]"
    ((play m [.boxAll "hub@mine.example"]).2.any fun c => match c with | .sweepCount _ _ (some "hub@mine.example") => true | _ => false)

/-! ## What is on the screen -/

/-- The buttons of a screen with a label: its key ("" for none), its label, and whether it can be pressed. -/
partial def keysOf (j : Json) : List (String × String × Bool) :=
  let t := (j.getObjValAs? String "t").toOption.getD ""
  let key := ((j.getObjVal? "decor").toOption.bind fun d => (d.getObjValAs? String "key").toOption).getD ""
  let own := if t == "button" then [(key, (j.getObjValAs? String "label").toOption.getD "", (j.getObjValAs? Bool "enabled").toOption.getD true)] else []
  own ++ (match j.getObjValAs? (Array Json) "c" with | .ok a => a.toList.flatMap keysOf | .error _ => [])

def keys (m : Model) : List (String × String × Bool) := keysOf (view m).toWire.toJson

/-- The step and what follows every step, as the app runs it. -/
def run (m : Model) (ms : List Msg) : Model × List Cmd := ms.foldl (fun (m, cs) x => let (m', c) := stepAll x m; (m', cs ++ c)) (m, [])

/-- The first node named `id` on the screen. -/
partial def nodeIn (h : LeanNative.Html Msg) (id : String) : Option (LeanNative.Html Msg) :=
  match h with
  | .identified i x => if i == id then some x else nodeIn x id
  | _ => h.children.findSome? (nodeIn · id)

/-- What the first thing under `id` that takes event `e` sends. -/
partial def firstTaking (e : LeanNative.Event) (x : LeanNative.Html Msg) : Option Msg := (x.handle e) <|> x.children.findSome? (firstTaking e)

def tapIn (h : LeanNative.Html Msg) (id : String) (e : LeanNative.Event) : Option Msg := (nodeIn h id).bind (firstTaking e)

/-- A picker's choices, and which is chosen. -/
def pickerIn (h : LeanNative.Html Msg) (id : String) : Option (List String × Nat) :=
  match nodeIn h id with
  | some (.picker _ os sel _) => some (os, sel)
  | _ => none

set_option maxHeartbeats 400000 in
def viewTests : T Unit := do
  let news := Vault.Bulk.Target.ofAddress "news@shop.example"
  let hits := (List.range 37).map (fun i => hit (i + 1) "news@shop.example" news) ++ (List.range 2177).map (fun i => hit (i + 100) "news@shop.example" news { done := some (T0 - DAY) })
    ++ (List.range 3).map (fun i => hit (i + 3000) "news@shop.example" news { kept := true }) ++ (List.range 2).map (fun i => hit (i + 3100) "news@shop.example" news { toread := some T0 })
  let m := opened []
  -- the sheet while it looks, and once it is whole
  let (a, ca) := play m [.findFrom "news@shop.example"]
  let t := ((finds ca).head?.map (·.1)).getD 0
  let (a1, _) := play a [.host (.finding a.gen t 212000 400000 40)]
  check "the sheet says how far it looked while it runs, and offers no button that can be pressed [BULK-01, BULK-02]"
    (says a1 "Everything from news@shop.example" && says a1 "Looked through 212,000 of 400,000: 40 found" && !(keys a1).any fun (_, l, on) => on && l.startsWith "Mark")
  let offer : Leaving := { id := hexId 1, who := "news@shop.example", offer := { way := .oneClick "https://shop.example/u", goesTo := "shop.example" } }
  let (s, _) := play a1 [.host (.foundAll a.gen t hits 400000 400000 false), .host (.looks a.gen t ["Sale"] [offer] 0)]
  check "once whole it names the count, each address with a checkbox, where the mail is, its dates and subjects, and how it is left [BULK-01]"
    (["2,219 found from 1 address", "news@shop.example · 2,219", "42 in the Inbox, 2,177 done, 2 to read, 3 kept", "Sale", "news@shop.example: with one tap, at shop.example",
      "The whole shop.example"].all (says s ·))
  check "what it leaves alone, each with a switch to take it in [BULK-01, BULK-03]" (says s "Include 2 to read" && says s "Include 3 kept (Expire never takes them)" && !says s "Include 0")
  let ks := keys s
  check "each button names the number it changes; Return is the first, Unsubscribe and mark done where there is a way off, and 1 to 4 the others in their place [BULK-02]"
    (["Mark 37 done (2,177 already done)", "Unsubscribe and mark 37 done", "Unsubscribe and expire 2,214…", "Expire 2,214…"].all (fun l => ks.any (·.2.1 == l))
      && ks.any (· == ("return", "Unsubscribe and mark 37 done", true)) && ks.any (· == ("1", "Mark 37 done (2,177 already done)", true))
      && ks.any (· == ("3", "Unsubscribe and expire 2,214…", true)) && ks.any (· == ("4", "Expire 2,214…", true)))
  let (s0, _) := sheet m [news] "news@shop.example" hits
  check "with no way off Return is Done, and the Unsubscribe buttons cannot be pressed [BULK-02]"
    ((keys s0).any (· == ("return", "Mark 37 done (2,177 already done)", true)) && (keys s0).any (· == ("2", "Unsubscribe and mark 37 done", false)))
  let (x, _) := play s [.findGo .expire]
  check "Expire asks first over the sheet, once, naming the number and the 7 days [BULK-05]"
    (((seen x).splitOn "Expire 2,214?").length == 2 && says x "restored from Recently expired for 7 days")
  check "a cancelled Expire leaves the sheet as it was" ((play x [.dismiss]).1.finding.isSome && (play x [.dismiss]).1.ask == .none)

  -- a message's u, and a row's menu
  let r := row 1 T0
  let mac := { opened [r] with idiom := "mac", letter := some { id := hexId 1, text := "Words", html := "", date := "", auto := "", remote := 0, links := [], ready := true }, open' := some (hexId 1) }
  check "u on an open message, where there is a keyboard, is everything from its sender [BULK-01]"
    ((keys mac).any (· == ("u", "Everything from this sender…", true)) && (play mac [.findFrom "news@shop.example"]).2.any (fun c => match c with | .findAll _ _ [t] => t == news | _ => false))
  check "on a phone it is in each row's menu" (says (opened [r]) "Everything from this sender…")

  -- a search's results, all of them (BULK-08)
  let rows := (List.range 150).map (fun i => row (i + 1) (T0 - i * 60000)) ++ [row 500 (T0 - DAY) "friend@club.example" { done := some T0 }]
  let base := { opened rows with lists := [{ mark := "aa", sender := "news@shop.example", came := 150, unopened := 0, last := T0, lastMsg := hexId 1 }] }
  let ids := rows.toArray.map (·.id)
  let l : Look := { typed := "shop", asked := "shop", ids, looked := 151, total := 151, whole := true }
  let w := { base with look := some l }.rebar
  check "a whole search's bar names what Done and Expire would change and how many lists, worked out once [BULK-08]"
    ((w.look.bind (·.bar)) == some (150, 151, 1) && says w "Done 150" && says w "Expire 151" && says w "Unsubscribe from 1 list")
  check "its rows are drawn a hundred at a time" (says w "Show 100 more" && !says w (hexId 120) && says { w with look := w.look.map ({ · with window := 200 }) } (hexId 120))
  let (wr, cwr) := play w [.findResults]
  let fr := wr.finding.getD default
  check "the bar opens the sheet over all the results: the same numbers and the same buttons, nothing wider [BULK-08]"
    (fr.results && fr.found == 151 && fr.marking.change == 150 && fr.wider.isNone && (looksAsked cwr).length == 1 && says wr "All found for “shop”")
  let (wg, cwg) := play wr [.findGo .done]
  check "and acts on exactly those, in parts of 500 with one Undo [BULK-08, BULK-04]"
    (((sends cwg).flatMap (·.what.ids)) == (rows.take 150).map (·.id) && (wg.bulkBar.map (·.ids.size)) == some 150)
  let (wa, _) := run w [.act .done [hexId 1]]
  check "the bar follows what changed since, without being drawn anew for each look" ((wa.look.bind (·.bar)) == some (149, 151, 1))
  let half := { base with look := some { l with whole := false, ids := ids.extract 0 50 } }.rebar
  check "a search not whole offers to look through all mail first, up to 25,000, and acts on nothing before [BULK-08, BULK-02]"
    ((half.look.bind (·.bar)).isNone && says half "Look through all mail, to act on all of it" && (play half [.findResults]).1.finding.isNone
      && (play half [.lookAll]).2.any fun c => match c with | .findQuery _ _ "shop" _ _ => true | _ => false)
  let (q1, cq1) := play half [.lookAll]
  let qt := (cq1.findSome? fun c => match c with | .findQuery _ t _ _ _ => some t | _ => none).getD 0
  let (q2, _) := play q1 [.host (.finding q1.gen qt 1000 400000 900), .host (.foundAll q1.gen qt ((List.range 3000).map fun i => hit (i + 40000) "news@shop.example" news) 400000 400000 false)]
  check "looking through all mail for it goes to the vault by the cards alone, and the sheet acts on what it found, holding none of it [BULK-08, BULK-10]"
    ((q1.finding.map (·.results)) == some true && (q2.finding.map (·.found)) == some 3000 && (q2.finding.map (·.marking.change)) == some 3000
      && q2.held.rows.size == half.held.rows.size && says q2 "All found for “shop”")
  check "a whole search whose rows are not all held any more is looked for again at the vault, not acted on in part [BULK-08]"
    ((play { w with held := w.held.drop (hexId 2) } [.findResults]).2.any fun c => c matches .findQuery ..)
  let big := ((List.range 3100).map fun i => row (30000 + i) (T0 - i * 60000)).foldl Held.put {}
  let oldest := hexId (30000 + 3099)
  check "a search on the screen keeps its rows when older mail is let go, so its bar and sheet act on all of it [BULK-08]"
    (((big.trim T0 (room := 0)).map (·.rows.contains oldest)) == some false && ((big.trim T0 (room := 0) (keep := Std.HashSet.ofList [oldest])).map (·.rows.contains oldest)) == some true)
  let marks := { base with look := some { l with typed := "is:done", asked := "is:done" } }.rebar
  check "a search of marks and places alone cannot act on all, which would be all of that mail" ((marks.look.bind (·.bar)).isNone && (play marks [.findResults]).1.finding.isNone)

  -- the Inbox by sender, and the Lists page (BULK-09, UNS-04)
  let vaultInbox := (List.range 700).map (fun i => (hexId (i + 1), "news@shop.example", "Shop", T0 - i * 60000)) ++ [(hexId 5000, "friend@club.example", "Pal", T0 - HOUR)]
  check "By sender is among the mailboxes" ((keys { m with mailboxes := true }).any (·.2.1 == "By sender"))
  let (g1, _) := play { m with mailboxes := true } [.groupInbox]
  let (g2, _) := play g1 [.host (.inbox g1.gen (.group g1.inboxToken) vaultInbox false)]
  check "By sender stopped at the newest 25,000 of the Inbox says so [BULK-09]"
    (says (play g1 [.host (.inbox g1.gen (.group g1.inboxToken) vaultInbox true)]).1 "Only the newest 25,000 of the Inbox were looked through" && !says g2 "Only the newest")
  check "By sender shows each sender of the Inbox with its count, the most first, and a tap is everything from it [BULK-09]"
    (g1.page == Page.bySender && !g1.mailboxes && says g2 "700 in the Inbox" && says g2 "\"1 in the Inbox" && says g2 "Mark 700 done" && says g2 "Everything from this sender…"
      && (((seen g2).splitOn "700 in the Inbox").headD "").length < (((seen g2).splitOn "\"1 in the Inbox").headD "").length)
  -- all mail by sender (BULK-12)
  let gsAll : List Vault.Bulk.Sender := [{ address := "news@shop.example", sent := 2219, inbox := 42, newest := T0 }, { address := "friend@club.example", sent := 3, newest := T0 - DAY }]
  let h0 := opened [row 1 T0 "news@shop.example"]
  let (h1, _) := play { h0 with mailboxes := true } [.groupInbox]
  let (h2, _) := play h1 [.host (.inbox h1.gen (.group h1.inboxToken) vaultInbox false)]
  let (h3, ch3) := play h2 [.bySenderMode true]
  let t := (ch3.findSome? fun c => match c with | .groupAll _ t => some t | _ => none).getD 0
  let h3' := (play h3 [.host (.groupingAll h3.gen t 1000 30000 600)]).1
  check "By sender offers the Inbox or All mail, the Inbox first; choosing All mail groups all mail at the vault, saying how many it counted and how far it looked [BULK-12]"
    (pickerIn (view h2) "by-sender-mode" == some (["Inbox", "All mail"], 0) && pickerIn (view h3) "by-sender-mode" == some (["Inbox", "All mail"], 1)
      && (tapIn (view h2) "by-sender-mode" (.select 1)).any (fun x => x matches .bySenderMode true)
      && h3.bySenderAll && h3.allGrouping == "Grouping all mail" && inboxAsked ch3 == []
      && says h3' "Grouping all mail: 600 counted, looked through 1,000 of 30,000"
      && says (play h3' [.host (.groupingAll h3.gen t 1000 30000 800)]).1 "Grouping all mail: 800 counted, looked through 1,000 of 30,000")
  check "grouping all mail does not hold the app's busy line: sending, saving, settings and swipes go on meanwhile, and it is shown on By sender alone [BULK-12]"
    (h3'.busy.isEmpty && idle h3' && ((play h3' [.afterLeave 0]).2.any fun c => c matches .setPref ..)
      && !says { h3' with page := .none } "Grouping all mail" && !says { h3' with page := .settings } "Grouping all mail"
      && !says (play h3' [.bySenderMode false]).1 "Grouping all mail")
  let (h4, _) := play h3 [.host (.allSenders h3.gen t gsAll false)]
  check "All mail's answer lists each sender with how many it sent and how many are in the Inbox on one line with its address, the most first, named as held here, with no Done or Unsubscribe of its own [BULK-12]"
    (h4.allGrouping.isEmpty && says h4 "news@shop.example · 2,219 sent, 42 in the Inbox" && says h4 "\"3 sent\"" && ((h4.allSenders.bind (·[0]?)).map (·.name)) == some "Shop"
      && (((seen h4).splitOn "2,219 sent").headD "").length < (((seen h4).splitOn "\"3 sent").headD "").length
      && !says h4 "Mark 700 done" && !says h4 "Unsubscribe and mark done" && !says h4 "From the newest")
  let tapped := tapIn (view h4) "sender-friend@club.example" .click
  check "a sender of All mail, tapped, opens everything from it, where it can be marked done, unsubscribed from or ruled [BULK-12]"
    (tapped.any (fun x => x matches .findFrom "friend@club.example")
      && (play h4 [.findFrom "friend@club.example"]).2.any fun c => match c with | .findAll _ _ ts => ts == [Vault.Bulk.Target.ofAddress "friend@club.example"] | _ => false)
  check "All mail stopped at 25,000 says so under the title [BULK-12]"
    (says (play h3 [.host (.allSenders h3.gen t gsAll true)]).1 "From the newest 25,000 messages, apart from Junk, expired and Sent.")
  let (h5, ch5) := play h3 [.bySenderMode false]
  let (h6, ch6) := play h5 [.bySenderMode true]
  check "going back to the Inbox and to All mail again does not start grouping all mail over, and its answer is kept with the Inbox chosen meanwhile [BULK-12]"
    (!h5.bySenderAll && h5.allGrouping == "Grouping all mail" && (h5.grouped.map (·.size)) == some 2 && inboxAsked ch5 == [] && ch5.isEmpty
      && ch6.isEmpty && h6.allToken == t && says h6 "Grouping all mail"
      && ((play h5 [.host (.allSenders h5.gen t gsAll false)]).1.allSenders.map (·.size)) == some 2
      && says (play h5 [.host (.allSenders h5.gen t gsAll false), .bySenderMode true]).1 "2,219 sent"
      && ((play h4 [.host (.inbox h4.gen (.group h4.inboxToken) [] false)]).1.grouped.map (·.size)) == some 0)
  check "an earlier grouping's answer, or one from before the app opened again, is not listened to [BULK-12]"
    ((play h3 [.host (.allSenders h3.gen (t + 99) gsAll false)]).1.allSenders.isNone && (play h3 [.host (.allSenders (h3.gen + 1) t gsAll false)]).1.allSenders.isNone
      && (play h3 [.host (.groupingAll h3.gen (t + 99) 5 9 1)]).1.allGrouping == "Grouping all mail")
  let failed (m : Model) (tok : Nat) := (play m [.host (.failed m.gen s!"group:{tok}" "no-connection" "")]).1
  check "an earlier grouping's failure leaves the one under way alone; its own failure ends it and says why, and pulling down groups again [BULK-12]"
    ((failed h3' (t + 99)).allGrouping.startsWith "Grouping all mail: 600 counted" && (failed h3' (t + 99)).error.isEmpty
      && (failed h3' t).allGrouping.isEmpty && (failed h3' t).error == "All mail by sender needs a connection."
      && ((play { failed h3' t with net := .ok } [.regroup]).2.any fun c => c matches .groupAll ..))
  -- acting from the sheet a row of All mail opens: 42 of the shop's in the Inbox, 10 done already
  let news := Vault.Bulk.Target.ofAddress "news@shop.example"
  let shopHits := (List.range 42).map (fun i => hit (i + 1) "news@shop.example" news) ++ (List.range 10).map fun i => hit (i + 800) "news@shop.example" news { done := some T0 }
  let (a1, _) := play (sheet h4 [news] "news@shop.example" shopHits).1 [.findGo .done]
  let bidOf (x : Model) : String := (x.bulkBar.map (·.id)).getD ""
  let inboxOf (x : Model) (a : String) : Option Nat := (x.allSenders.bind (·.find? (·.address == a))).map (·.inbox)
  let sentOf (x : Model) (a : String) : Option Nat := (x.allSenders.bind (·.find? (·.address == a))).map (·.sent)
  let groupOf (x : Model) (a : String) : Option Nat := (x.grouped.bind (·.find? (·.address == a))).map (·.ids.size)
  check "marking a sender done from the sheet All mail opens takes it off both lists at once: its line no longer says it is in the Inbox, and the Inbox's group loses what was marked [BULK-12, BULK-09]"
    (inboxOf a1 "news@shop.example" == some 0 && sentOf a1 "news@shop.example" == some 2219 && says a1 "news@shop.example · 2,219 sent\""
      && !says a1 "42 in the Inbox" && groupOf a1 "news@shop.example" == some 658 && says (play a1 [.bySenderMode false]).1 "658 in the Inbox"
      && inboxOf a1 "friend@club.example" == some 0 && groupOf a1 "friend@club.example" == some 1)
  let a2 := (play a1 [.bulkUndo (bidOf a1)]).1
  check "its Undo puts back what it took off both lists, and an Undo after either list was grouped again adds nothing to the new one [BULK-12, BULK-09]"
    (inboxOf a2 "news@shop.example" == some 42 && groupOf a2 "news@shop.example" == some 700 && a2.settled.isEmpty
      && inboxOf (play a1 [.host (.allSenders a1.gen t gsAll false), .bulkUndo (bidOf a1)]).1 "news@shop.example" == some 42
      && groupOf (play a1 [.host (.inbox a1.gen (.group a1.inboxToken) vaultInbox false), .bulkUndo (bidOf a1)]).1 "news@shop.example" == some 700
      && groupOf (play a1 [.host (.inbox a1.gen (.group a1.inboxToken) [] false), .bulkUndo (bidOf a1)]).1 "news@shop.example" == none)
  let e1 := (play (sheet h4 [news] "news@shop.example" shopHits).1 [.findGo .expire, .bulkSure]).1
  let clubHits := (List.range 3).map fun i => hit (i + 5000) "friend@club.example" (Vault.Bulk.Target.ofAddress "friend@club.example") { done := some T0 }
  let e2 := (play (sheet h4 [.address "friend@club.example"] "friend@club.example" clubHits).1 [.findGo .expire, .bulkSure]).1
  check "expiring from the sheet takes what expires out of the count too, and a sender with nothing left counted is gone from All mail [BULK-12]"
    (sentOf e1 "news@shop.example" == some (2219 - 52) && inboxOf e1 "news@shop.example" == some 0 && sentOf e2 "friend@club.example" == none
      && sentOf (play e2 [.bulkUndo (bidOf e2)]).1 "friend@club.example" == some 3)
  let d1 := (play h5 [.host (.allSenders h5.gen t gsAll false), .groupDone "news@shop.example"]).1
  check "Mark done on an Inbox group takes its mail out of the Inbox of its line in All mail too, and its Undo brings the group back [BULK-09, BULK-12]"
    (groupOf d1 "news@shop.example" == none && inboxOf d1 "news@shop.example" == some 0
      && groupOf (play d1 [.bulkUndo (bidOf d1)]).1 "news@shop.example" == some 700 && inboxOf (play d1 [.bulkUndo (bidOf d1)]).1 "news@shop.example" == some 42)
  let again := (play h5 [.host (.inbox h5.gen (.group h5.inboxToken) vaultInbox false), .regroup]).1
  check "grouping all mail is not started twice at once, and pulling down groups again what is on the screen, from none, so that the list before is not shown whole with its actions on [BULK-12, BULK-09]"
    ((play h3' [.regroup]).2.isEmpty && (play h3' [.groupInbox]).2.isEmpty && (play h4 [.regroup]).2.any (fun c => c matches .groupAll ..)
      && (play h4 [.regroup]).1.allSenders.isNone && !says (play h4 [.regroup]).1 "2,219 sent" && says (play h4 [.regroup]).1 "Grouping all mail"
      && (inboxAsked (play h5 [.host (.inbox h5.gen (.group h5.inboxToken) [] false), .regroup]).2 matches [.group _]) && (play h6 [.groupInbox]).2.isEmpty
      && again.grouped.isNone && again.inboxGrouping && !says again "Mark 700 done" && says again "Grouping the Inbox" && !says again "Not grouped yet")
  -- senders as they are counted: lists so far, each in place of the last, then the whole one (BULK-12, BULK-09)
  let soFar1 : List Vault.Bulk.Sender := [{ address := "friend@club.example", sent := 3, newest := T0 - DAY }, { address := "news@shop.example", sent := 2, inbox := 1, newest := T0 }]
  let soFar2 : List Vault.Bulk.Sender := [{ address := "news@shop.example", sent := 900, inbox := 20, newest := T0 }, { address := "friend@club.example", sent := 3, newest := T0 - DAY }]
  let p1 := (play h3' [.host (.allSendersSoFar h3.gen t soFar1)]).1
  let p2 := (play p1 [.host (.groupingAll h3.gen t 2000 30000 903), .host (.allSendersSoFar h3.gen t soFar2)]).1
  let p3 := (play p2 [.host (.allSenders h3.gen t gsAll false)]).1
  let before (x : Model) (a b : String) : Bool := (((seen x).splitOn a).headD "").length < (((seen x).splitOn b).headD "").length
  check "All mail shows its senders as they are counted, the most so far first, under the line that says how far it came; each list so far takes the place of the last, and the whole one the place of those [BULK-12]"
    (p1.allSendersSoFar && !p1.allGrouping.isEmpty && (p1.allSenders.map (·.size)) == some 2 && says p1 "2 senders so far, the most first"
      && says p1 "\"3 sent\"" && says p1 "news@shop.example · 2 sent, 1 in the Inbox\"" && before p1 "\"3 sent\"" "2 sent, 1 in the Inbox"
      && before p1 "Grouping all mail: 600 counted" "senders so far" && !says p1 "From the newest"
      && ((p2.allSenders.bind (·[0]?)).map (·.sent)) == some 900 && says p2 "news@shop.example · 900 sent, 20 in the Inbox\""
      && says p2 "Grouping all mail: 903 counted" && (p2.allSenders.map (·.size)) == some 2
      && !p3.allSendersSoFar && p3.allGrouping.isEmpty && says p3 "news@shop.example · 2,219 sent, 42 in the Inbox\"" && !says p3 "so far"
      && says (play p2 [.host (.allSenders h3.gen t gsAll true)]).1 "From the newest 25,000 messages")
  check "a list so far from an earlier grouping, from before the app opened again, or once its grouping ended or failed, is not listened to [BULK-12]"
    ((play h3' [.host (.allSendersSoFar h3.gen (t + 99) soFar1)]).1.allSenders.isNone && (play h3' [.host (.allSendersSoFar (h3.gen + 1) t soFar1)]).1.allSenders.isNone
      && (let late := (play p3 [.host (.allSendersSoFar h3.gen t soFar1)]).1; !late.allSendersSoFar && ((late.allSenders.bind (·[0]?)).map (·.sent)) == some 2219)
      && (play (failed h3' t) [.host (.allSendersSoFar h3.gen t soFar1)]).1.allSenders.isNone)
  let stopped := { (play p1 [.host (.failed p1.gen s!"group:{t}" "no-connection" "")]).1 with net := .ok }
  check "a count that stopped part way says so, keeps what it counted, and is counted again when pulled down or chosen again [BULK-12]"
    (stopped.allSendersSoFar && says stopped "Counting stopped: pull down to count all mail again." && says stopped "\"3 sent\""
      && ((play stopped [.regroup]).2.any fun c => c matches .groupAll ..)
      && ((play stopped [.bySenderMode false, .bySenderMode true]).2.any fun c => c matches .groupAll ..))
  let partA := [(hexId 5000, "friend@club.example", "Pal", T0 - HOUR), (hexId 1, "news@shop.example", "Shop", T0)]
  let it := h1.inboxToken
  let i2 := (play h1 [soFarIn h1 it partA]).1
  let i3 := (play i2 [soFarIn h1 it (vaultInbox.take 400)]).1
  let i4 := (play i3 [.host (.inbox h1.gen (.group it) vaultInbox false)]).1
  check "the Inbox shows its senders as they are counted, the most so far first, under how many were counted; each list so far takes the place of the last, and the whole one the place of those [BULK-09]"
    (i2.groupedSoFar && i2.busy == GROUPING_INBOX && (i2.grouped.map (·.size)) == some 2 && says i2 "2 senders so far, the most first"
      && says i2 "\"1 in the Inbox\"" && says i2 "Grouping the Inbox: 2 counted" && before i2 "Grouping the Inbox: 2 counted" "senders so far"
      && (i3.grouped.map fun gs => gs.toList.map fun g => (g.address, g.ids.size)) == some [("news@shop.example", 400)] && says i3 "\"400 in the Inbox\""
      && !i4.groupedSoFar && i4.busy.isEmpty && groupOf i4 "news@shop.example" == some 700 && says i4 "Mark 700 done" && !says i4 "so far")
  check "an earlier Inbox grouping's lists, so far or whole, or one from before the app opened again, are not listened to [BULK-09]"
    ((play h1 [soFarIn h1 (it + 99) partA]).1.grouped.isNone && (play h1 [soFarIn { h1 with gen := h1.gen + 1 } it partA]).1.grouped.isNone
      && (let old := (play h1 [.host (.inbox h1.gen (.group (it + 99)) vaultInbox false)]).1; old.grouped.isNone && old.busy == GROUPING_INBOX))
  let (r1, cr1) := play i3 [.groupDone "news@shop.example"]
  let (r2, cr2) := play i3 [.groupLeave "news@shop.example"]
  let i3stopped := { (play i3 [.host (.failed i3.gen s!"inbox:group:{it}" "no-connection" "")]).1 with net := .ok }
  check "while the Inbox is counted, Done all and Unsubscribe on a group wait for the whole count and say why; everything from a sender, which looks through all of it, does not wait [BULK-09]"
    (cr1.isEmpty && r1.error == WAIT_INBOX && r1.held.bulks.isEmpty && cr2.isEmpty && r2.error == WAIT_INBOX && r2.busy == GROUPING_INBOX
      && says i3 WAIT_INBOX && (keys i3).any (fun (_, l, on) => l == "Mark done once all are counted" && !on)
      && (keys i3).any (fun (_, l, on) => l == "Unsubscribe once all are counted" && !on) && !says i3 "Mark 400 done"
      && (tapIn (view i3) "group-done-news@shop.example" .click).isNone
      && (tapIn (view i3) "sender-news@shop.example" .click).any (fun x => x matches .findFrom "news@shop.example")
      && (play i3 [.findFrom "news@shop.example"]).2.any (fun c => c matches .findAll ..)
      && (sends (play i4 [.groupDone "news@shop.example"]).2).length == 1
      && i3stopped.groupedSoFar && says i3stopped "Counting stopped: pull down to count the whole Inbox." && (play i3stopped [.groupDone "news@shop.example"]).2.isEmpty
      && inboxAsked (play i3stopped [.regroup]).2 != [])
  check "a list so far that comes once the Inbox's count ended, or failed, is not listened to [BULK-09]"
    ((let late := (play i4 [soFarIn h1 it partA]).1; !late.groupedSoFar && groupOf late "news@shop.example" == some 700 && says late "Mark 700 done")
      && (let gone := (play i3stopped [soFarIn h1 it partA]).1; groupOf gone "news@shop.example" == some 400 && !gone.inboxGrouping))
  let i3busy := { i3 with busy := "Unsubscribing" }
  let i3other := (play i3 [.host (.failed i3.gen "inbox" "no-connection" "")]).1
  check "while the Inbox is counted, another action taking the busy line, or an action's senders' Inbox failing, neither ends the count nor starts a second [BULK-09]"
    ([i3busy, { i3 with busy := "" }, i3other].all (fun x => x.inboxGrouping && says x WAIT_INBOX && !says x "Counting stopped"
        && says x "Grouping the Inbox: 400 counted" && inboxAsked (play x [.regroup]).2 == [] && inboxAsked (play x [.bySenderMode true, .bySenderMode false]).2 == []
        && groupOf (play x [soFarIn h1 it (vaultInbox.take 600)]).1 "news@shop.example" == some 600)
      && says i3busy "Unsubscribing")
  -- marked done from the sheet while the Inbox is counted: 42 of the shop's, of the 400 counted so far
  let (k1, _) := play (sheet i3 [news] "news@shop.example" shopHits).1 [.findGo .done]
  let k2 := (play k1 [soFarIn h1 it (vaultInbox.take 600)]).1
  let k3 := (play k2 [.host (.inbox h1.gen (.group it) vaultInbox false)]).1
  check "what an action takes off the Inbox while it is counted stays off each list counted after, and its Undo still puts it back [BULK-09]"
    (groupOf k1 "news@shop.example" == some 358 && groupOf k2 "news@shop.example" == some 558 && groupOf k3 "news@shop.example" == some 658
      && groupOf (play k2 [.bulkUndo (bidOf k1)]).1 "news@shop.example" == some 600 && groupOf (play k3 [.bulkUndo (bidOf k1)]).1 "news@shop.example" == some 700
      && groupOf (play k2 [.bulkUndo (bidOf k1), .host (.inbox h1.gen (.group it) vaultInbox false)]).1 "news@shop.example" == some 700)
  -- an action's Undo once a list so far took the place of the one it changed
  let (s1, cs1) := play a1 [.regroup]
  let s2 := (play s1 [.host (.allSendersSoFar s1.gen s1.allToken soFar2)]).1
  let s3 := (play s2 [.bulkUndo (bidOf a1)]).1
  let (u1, _) := play a1 [.bySenderMode false, .regroup]
  let u2 := (play u1 [soFarIn u1 u1.inboxToken (vaultInbox.take 400)]).1
  let u3 := (play u2 [.bulkUndo (bidOf a1)]).1
  check "a list so far forgets what an action took off the list it replaced, as a whole one does, so its Undo adds nothing to it, and still puts back what it took off the other list [BULK-12, BULK-09]"
    (cs1.any (fun c => c matches .groupAll ..) && (a1.settled.map fun (b, w, k) => (b, w.length, k.length)) == [(bidOf a1, 1, 1)]
      && (s2.settled.map fun (b, w, k) => (b, w.length, k.length)) == [(bidOf a1, 1, 0)]
      && inboxOf s3 "news@shop.example" == some 20 && groupOf s3 "news@shop.example" == some 700 && s3.settled.isEmpty
      && u1.busy == GROUPING_INBOX && (u2.settled.map fun (b, w, k) => (b, w.length, k.length)) == [(bidOf a1, 0, 1)]
      && groupOf u3 "news@shop.example" == some 400 && inboxOf u3 "news@shop.example" == some 42 && u3.settled.isEmpty)
  let (z1, _) := play { opened [] with mailboxes := true } [.groupInbox]
  let (z2, _) := play z1 [.host (.inbox z1.gen (.group z1.inboxToken) [] false)]
  let (z3, cz3) := play z2 [.bySenderMode true]
  let zt := (cz3.findSome? fun c => match c with | .groupAll _ t => some t | _ => none).getD 0
  check "with the Inbox at zero it points to All mail, and All mail with nothing outside Junk, expired and Sent says there is nothing to group [BULK-12]"
    (says z2 "The Inbox is done" && says z2 "Choose All mail above" && says (play z3 [.host (.allSenders z3.gen zt [] false)]).1 "Nothing to group")
  let l1 : ListInfo := { mark := "aa", sender := "news@shop.example", came := 900, unopened := 9, last := T0, lastMsg := hexId 9001 }
  let l2 : ListInfo := { mark := "bb", sender := "deals@club.example", came := 40, unopened := 0, last := T0, lastMsg := hexId 9002 }
  let lp := { m with lists := [l1, l2], page := .lists }
  check "the Lists page offers everything from all its lists, and from those never opened [UNS-04, BULK-01]"
    (says lp "Everything from all 2 lists" && says lp "Everything from the 1 never opened"
      && (play lp [.findLists ["aa"]]).2.any fun c => match c with | .findAll _ _ ts => ts == [Vault.Bulk.Target.ofList "news@shop.example"] | _ => false)
  check "Recently expired can restore all of it [BULK-05]" ((keys { opened [] with lst := .expired, counts := [("expired", 3)] }).any (· == ("", "Restore all", true)))

/-! ## Rules for future mail, what unsubscribing also does, and Expiring paged (RULE, UNS-03, UNS-05, UNS-08, UNS-09) -/

def ruleTests : T Unit := do
  let news := Vault.Bulk.Target.ofAddress "news@shop.example"
  let m := opened []
  let hits := (List.range 5).map fun i => hit (i + 1) "news@shop.example" news
  let rulesOf (cs : List Cmd) : List (List (String × Option String)) := cs.filterMap fun c => match c with | .setRules _ rs => some rs | _ => none

  -- "And from now on" on the sheet
  let (s, _) := sheet m [news] "news@shop.example" hits
  let (s1, _) := play s [.findFromNow "done"]
  let (_, c1) := play s1 [.findGo .done]
  check "\"And from now on\" makes a rule with the action, so that the sender's new mail arrives done [RULE-01]"
    (says s "And from now on, mark new mail done" && says s "And from now on, new mail expires in 30 days" && rulesOf c1 == [[("news@shop.example", some "done")]]
      && (sends c1).length == 1 && (rulesOf (play s [.findGo .done]).2).isEmpty)
  let (s2, _) := play s [.findFromNow "expire30", .findGo .expire]
  check "with Expire, the rule is made only once Expire is sure, and none if it is not [RULE-01]"
    ((rulesOf (play s2 [.dismiss]).2).isEmpty && rulesOf (play s2 [.bulkSure]).2 == [[("news@shop.example", some "expire30")]])
  let shop := (Vault.Bulk.Target.ofDomain? "shop.example").getD news
  check "a whole domain is ruled as @domain, never a shared provider or the owner's own domain or address [RULE-01]"
    (m.ruleSender shop == some "@shop.example" && m.ruleSender (.domain "gmail.com") == none
      && ({ m with senders := { domains := ["mine.example"] } } : Model).ruleSender (.domain "mine.example") == none
      && ({ m with senders := { addresses := ["me@shop.example"] } } : Model).ruleSender (.address "me@shop.example") == none
      && !says { s with finding := s.finding.map ({ · with results := true }) } "And from now on, mark new mail done"
      && ((s.finding.map fun f => ({ f with results := true, fromNow := "done" } : Finding).rules m)) == some [])

  check "Apple's private relay, and a domain above or under any shared provider, is never offered or ruled whole [RULE-02]"
    (Vault.Bulk.offerDomain? [] "abc123@privaterelay.appleid.com" == none && m.ruleSender (.domain "appleid.com") == none
      && m.ruleSender (.domain "privaterelay.appleid.com") == none && m.ruleSender (.domain "co.uk") == none && m.ruleSender (.domain "duck.com") == none
      && (Vault.Bulk.offerDomain? [] "x@news.shop.example").isSome)

  -- a whole domain with an address unticked: each address ticked is ruled instead, so the unticked one is not ruled through it
  let shopHits := (List.range 4).map (fun i => hit (i + 20) "news@shop.example" shop) ++ (List.range 2).map (fun i => hit (i + 30) "billing@shop.example" shop)
  let (d0, _) := sheet m [shop] "shop.example" shopHits
  let (_, dc1) := play d0 [.findFromNow "done", .findGo .done]
  let (d2, _) := play d0 [.findSender "billing@shop.example" false, .findFromNow "done"]
  let (_, dc2) := play d2 [.findGo .done]
  let many := (List.range 60).map (fun i => hit (i + 100) s!"p{i}@shop.example" shop) ++ [hit 99 "billing@shop.example" shop]
  let (d3, _) := play (sheet m [shop] "shop.example" many).1 [.findSender "billing@shop.example" false, .findFromNow "done"]
  check "an address unticked in a whole domain is never ruled through it: each address ticked is ruled instead, and the sheet says so [RULE-01]"
    (rulesOf dc1 == [[("@shop.example", some "done")]] && rulesOf dc2 == [[("news@shop.example", some "done")]]
      && says d2 "With an address unticked, each address ticked is ruled, not the whole shop.example" && !says d0 "With an address unticked"
      && (rulesOf (play d3 [.findGo .done]).2).isEmpty && says d3 "too many to rule one by one")

  -- the Rules page
  let rule1 : Rule := { mark := "".pushn 'a' 32, sender := "news@shop.example", goesTo := "done", made := T0 - DAY, caught := 3 }
  let rule2 : Rule := { mark := "".pushn 'b' 32, sender := "@deals.example", goesTo := "expire30", whole := true, made := T0 - 2 * DAY, caught := 0 }
  let (p1, cp1) := play m [.rulesPage]
  check "Settings has Rules, and the page asks the vault for every rule [RULE-03]"
    (p1.page == .rules && cp1.any (fun c => c matches .rules ..) && says { m with page := .settings } "Rules")
  let (p2, _) := play p1 [.host (.rules p1.gen [rule1, rule2])]
  check "the Rules page lists each rule: whom it is for, what it does, since when and how many it caught [RULE-03]"
    (says p2 "news@shop.example" && says p2 "New mail is marked done. Since" && says p2 "3 messages caught" && says p2 "everybody at deals.example"
      && says p2 "New mail is marked done and expires in 30 days." && says p2 "Return them to the Inbox" && says p2 "Show")
  let (p3, cp3) := play p2 [.showRuled rule1.mark]
  let caughtRows := (List.range 3).map fun i => row (i + 700) (T0 - i * HOUR) (marks := { done := some T0 })
  let (p4, _) := play p3 [.host (.ruled p3.gen rule1.mark none caughtRows (some "9.x"))]
  check "Show opens what it caught, asked of the vault a page at a time [RULE-03]"
    (cp3.any (fun c => match c with | .ruled _ k none => k == rule1.mark | _ => false) && p4.page == .ruled && says p4 "Subject 700" && says p4 "Show more"
      && (play p4 [.moreRuled]).2.any fun c => match c with | .ruled _ _ (some "9.x") => true | _ => false)
  let base := { opened caughtRows with rules := some [rule1, rule2], page := .rules }
  let (r1, cr1) := play base [.returnRuleAsk rule1.mark rule1.sender]
  check "Return asks first, and nothing goes until it is sure [RULE-03]"
    (cr1.isEmpty && r1.ask == .returnRule rule1.mark rule1.sender && says r1 "Return what news@shop.example caught?" && (play r1 [.dismiss]).2.isEmpty)
  let (r2, cr2) := play r1 [.ruleSure]
  let ops := (cr2.findSome? fun c => match c with | .returnRuled _ k _ os => if k == rule1.mark then some os else none | _ => none).getD []
  let used := ops.take 2
  let (r3, cr3) := play r2 [.host (.returned r2.gen rule1.sender used (caughtRows.map (·.id)))]
  let bid := (r3.bulkBar.map (·.id)).getD ""
  check "Return sends what it caught back to the Inbox by the vault's operations, shown at once, as one action with Undo all [RULE-03]"
    (ops.length == RETURNS && ops.eraseDups.length == ops.length && !ops.contains bid && (r3.bulkBar.map (·.words)) == some "3 returned to the Inbox from news@shop.example"
      && says r3 "Undo all" && caughtRows.all (fun r => (r3.held.rows[r.id]?).any fun x => (r3.held.marks x).done.isNone))
  let (_, undos, _) := answerAll (play r3 [.bulkUndo bid]).1
  let restarted := (persisted cr3).foldl (Held.line []) base.held
  let (_, undos2, _) := answerAll (play { opened [] with held := restarted, nonce := "bbbbbbbbbbbbbbbb" } [.bulkUndo bid]).1
  check "its one Undo takes back every operation it took, newest first, also after a restart [RULE-03]"
    (undos.map undoes == used.reverse && undos2.map undoes == used.reverse)
  check "a Return that reached the most one takes says more is still away, to Return again [RULE-03]"
    (says (play r3 [.host (.said (returnsLeft 25000))]).1 "25,000 returned, the most one Return takes. More of what the rule caught is still away from the Inbox")
  check "Return of nothing says so, and makes no Undo" (let x := (play r2 [.host (.returned r2.gen rule1.sender [] [])]).1; x.bulkBar.isNone && x.error == "Nothing it caught was away from the Inbox.")
  let (x1, cx1) := play base [.removeRuleAsk rule2.mark rule2.sender]
  let (x2, cx2) := play x1 [.ruleSure]
  check "Remove asks first, then stops the rule and leaves what it caught where it is [RULE-03]"
    (cx1.isEmpty && says x1 "Remove the rule for everybody at deals.example?" && says x1 "What it caught stays where it is."
      && rulesOf cx2 == [[("@deals.example", none)]] && (sends cx2).isEmpty && x2.rules == some [rule1])

  -- a ruled sender's message says so
  let r700 := caughtRows.headD default
  let open700 : Model := { base with page := .none, open' := some r700.id, letter := some { (default : Letter) with id := r700.id } }
  check "a message from a ruled sender says so, with Remove [RULE-04]"
    (says open700 "A rule: new mail from news@shop.example is marked done as it comes." && says open700 "Remove the rule"
      && (play open700 [.removeRuleAsk rule1.mark rule1.sender]).1.ask == .removeRule rule1.mark rule1.sender
      && !says { open700 with rules := some [rule2] } "A rule: new mail")
  let known : Ruling := { mark := "".pushn 'c' 32, sender := "maya@deals.example", block := false, caught := 0 }
  let blockAt : Ruling := { mark := "".pushn 'd' 32, sender := "@mail.deals.example", block := true, caught := 0 }
  check "where the vault rules nothing, the message does not say it is ruled: a contact under a domain's rule, a blocked sender, the owner's own domain [RULE-04]"
    (({ base with rules := some [rule2], rulings := [known] } : Model).ruleOf "Maya@deals.example" == none
      && ({ base with rules := some [rule2], rulings := [known] } : Model).ruleOf "ola@deals.example" == some rule2
      && ({ base with rules := some [rule2, { rule1 with sender := "maya@deals.example" }], rulings := [known] } : Model).ruleOf "maya@deals.example" == some { rule1 with sender := "maya@deals.example" }
      && ({ base with rules := some [rule2], rulings := [blockAt] } : Model).ruleOf "x@mail.deals.example" == none
      && ({ base with rules := some [rule2], senders := { domains := ["deals.example"] } } : Model).ruleOf "me@deals.example" == none)
  check "a sync asks for the rules without counting what each caught, and keeps the counts the Rules page had [RULE-04]"
    (let (y, _) := play base [.host (.rules base.gen [{ rule1 with caught := 0 }, { rule2 with caught := 0 }] false)]
     y.rules == some [rule1, rule2] && (play base [.host (.rules base.gen [{ rule1 with caught := 7 }])]).1.rules == some [{ rule1 with caught := 7 }])
  check "a domain's rule covers the domains under it, and an address's own rule comes first [RULE-04]"
    (({ base with rules := some [rule2] } : Model).ruleOf "x@mail.deals.example" == some rule2 && base.ruleOf "friend@club.example" == none
      && base.ruleOf "News@Shop.example" == some rule1 && ({ base with rules := some [rule2] } : Model).ruleOf "x@notdeals.example" == none)

  -- what unsubscribing also does (UNS-08), by every way (UNS-03)
  let held := (List.range 3).map fun i => row (i + 1) (T0 - i * 60000)
  let way : Leaving := { id := hexId 1, who := "news@shop.example", offer := { way := .oneClick "https://shop.example/u", goesTo := "shop.example" } }
  let set0 : Model := { opened held with page := .settings }
  check "Settings has \"After unsubscribing\": mark done, the default, expire (asks first), or ask each time, kept at the vault for every device [UNS-08]"
    (says set0 "After unsubscribing, its mail here" && says set0 "Mark it done" && says set0 "Expire it (asks first)" && says set0 "Ask each time"
      && (play set0 [.afterLeave 1]).2.any (fun c => match c with | .setPref _ j => j.compress == "{\"afterLeave\":\"expire\"}" | _ => false)
      && (play set0 [.host (.prefs { afterLeave := "ask" })]).1.prefs.afterLeave == "ask")
  let ex := { opened held with prefs := { afterLeave := "expire" } }
  let (e1, ce1) := play ex [.host (.leaveNow ex.gen [way])]
  check "with expire chosen, unsubscribing leaves the list, then asks before it expires the mail already here [UNS-08]"
    (leaves ce1 == [["news@shop.example"]] && (sends ce1).isEmpty && e1.ask == .afterLeave "news@shop.example" ["news@shop.example"] false
      && says e1 "Expire the mail from news@shop.example?")
  let (e2, ce2) := play e1 [.leaveThen true]
  let (_, eops, _) := answerAll e2
  let eb := (e2.held.bulks.head?.map (·.id)).getD ""
  check "Unsubscribing follows After unsubscribing: yes expires all of the sender's Inbox mail, held or not, with one Undo; Leave it, none of it [UNS-03]"
    ((sends ce2).map acts == ["done"] && eops.map acts == ["done", "expire"] && inboxAsked ce2 == [.leave eb ["news@shop.example"]]
      && (play e1 [.dismiss]).1.held.bulks.isEmpty && (play e1 [.dismiss]).1.held.ops.isEmpty)
  let ak := { opened held with prefs := { afterLeave := "ask" } }
  let (a1, _) := play ak [.host (.leaveNow ak.gen [way])]
  let (_, ca2) := play a1 [.leaveThen false]
  check "with ask chosen it asks each time, and Mark done marks it done [UNS-08]"
    (a1.ask == .afterLeave "news@shop.example" ["news@shop.example"] true && says a1 "Unsubscribed from news@shop.example" && says a1 "Mark done"
      && (sends ca2).map acts == ["done"])
  check "and with mark done, the default, it marks it done at once, asking nothing [UNS-03]"
    (let (d1, cd1) := play (opened held) [.host (.leaveNow 0 [way])]; d1.ask == .none && (sends cd1).map acts == ["done"])
  let lpage := { opened held with lists := [{ mark := "aa", sender := "news@shop.example", came := 9, unopened := 0, last := T0, lastMsg := hexId 1 }], page := .lists }
  let (_, cw1) := play (opened held) [.writeAgain "expire30", .host (.leaveNow 0 [way])]
  check "If they write again: Junk, Done or Expiring goes to the vault with each Unsubscribe [UNS-05]"
    ((cw1.findSome? fun c => match c with | .leaveLists ls => some (ls.map (·.after)) | _ => none) == some ["expire30"]
      && (play (opened held) [.host (.leaveNow 0 [way])]).2.any (fun c => match c with | .leaveLists [l] => l.after == "junk" | _ => false)
      && says (play s [.host (.looks s.gen ((s.finding.map (·.token)).getD 0) [] [way] 0)]).1 "If they write again"
      && says lpage "If they write again")

  let mailWay : Leaving := { id := hexId 1, who := "news@shop.example", offer := { way := .mail "leave@shop.example" "unsubscribe" "please", goesTo := "leave@shop.example" } }
  let (um, _, _) := leaveBy { opened held with senders := { domains := ["mine.example"] }, prefs := { sender := "me@mine.example" } } [mailWay]
  check "the mail a list asks for opens marked as an unsubscribe, which the vault does not take for a contact [UNS-10]"
    (um.papers.map (fun p => (p.draft.to, p.draft.unsubscribe)) == [("leave@shop.example", some true)]
      && ((um.papers.head?.map fun p => (p.draft.request "s" p.id 0).getObjValAs? Bool "unsubscribe" |>.toOption).join) == some true)

  -- the Lists page says what came of each request (UNS-09)
  let refused : ListInfo := { mark := "aa", sender := "news@shop.example", came := 9, unopened := 0, last := T0, lastMsg := hexId 1, left := some (T0 - DAY),
                              accepted := some false, result := some "refused", goesTo := some "done" }
  let silent : ListInfo := { refused with mark := "cc", sender := "quiet@club.example", result := some "silent", goesTo := some "junk" }
  let taken : ListInfo := { mark := "bb", sender := "deals@club.example", came := 4, unopened := 0, last := T0, lastMsg := hexId 2, left := some (T0 - DAY),
                            accepted := some true, result := some "accepted", goesTo := some "expire30" }
  let lp := { opened held with lists := [refused, silent, taken], listsMore := true, page := .lists }
  let (q1, cq1) := play lp [.listPageOf "aa"]
  let (q2, cq2) := play q1 [.host (.listPage (some "https://shop.example/u"))]
  check "the Lists page says whether each one-tap request was accepted, refused or met silence, with the list's page when refused [UNS-09]"
    (says lp "it refused the request; what it sends now is marked done" && says lp "it did not answer the request; what it sends now goes to Junk"
      && says lp "it accepted the request; what it sends now expires in 30 days" && says lp "Open its page"
      && cq1.any (fun c => match c with | .listPage _ id _ => id == hexId 1 | _ => false) && cq2.any (fun c => match c with | .open' u => u == "https://shop.example/u" | _ => false)
      && q2.busy.isEmpty && (play q1 [.host (.listPage none)]).1.error != "")
  check "and that it counts list mail since lists were first counted, at most 500 lists, saying when there are more [UNS-09]"
    (says lp "since MailVault began counting lists, and shows at most 500 lists" && says lp "There are more" && !says { lp with listsMore := false } "There are more")

  -- Gmail's Trash (GML-16)
  let gm : Model := { opened held with page := .settings, gmail := some [{ address := "me@gmail.example", lapsed := false, fetched := none, listed := 0, doubts := 0 }] }
  let on := { gm with prefs := { gmailArchive := true } }
  check "\"Move to Gmail's Trash what I expire\" starts off, is shown with Archive in Gmail on, and is the vault's setting [GML-16]"
    (!says gm "Move to Gmail's Trash what I expire" && says on "Move to Gmail's Trash what I expire" && !({} : Prefs).gmailTrash
      && (play on [.gmailTrash true]).2.any (fun c => match c with | .setPref _ j => j.compress == "{\"gmailTrash\":true}" | _ => false))

  -- a bulk swipe opens the sheet
  check "a swipe can be Everything from…, which opens the sheet for the row's sender" (swipes.contains "bulk" && says { opened held with prefs := { swipeLeft := "bulk" } } "Everything from this sender…")

  -- Expiring pages from the vault: a rule's 30 days grow no device
  let plainRow (n : Nat) : Row := row n (T0 - n * HOUR)
  let (k1, _) := step (.host (.mail 3 ((List.range 7000).map fun i => .ok (plainRow (i + 1))) [] (some 9) none false)) { opened [] with gen := 3 }
  let ruledRow (i : Nat) : Row := row (i + 80000) (T0 - 24 * DAY + i) (marks := { done := some (T0 - 24 * DAY + i), expires := some (T0 + 6 * DAY + i) })
  let (k2, _) := step (.host (.mail 3 ((List.range 20000).map fun i => .ok (ruledRow i)) [] (some 40000) none false)) k1
  check s!"held stays near KEEP+ROOM with 20,000 in Expiring: {k2.held.rows.size} held [BULK-10]" (k2.held.rows.size ≤ KEEP + ROOM)
  let (k3, ck3) := play k2 [.goTo .expiring]
  let soon := (List.range 3).map fun i => row (i + 90000) (T0 - i * DAY) (marks := { expires := some (T0 + DAY + i) })
  let (k4, _) := play k3 [.host (.paged k3.gen .expiring (soon.map .ok) [] (some (T0 + DAY + 2, hexId 90002)))]
  check "Expiring shows nothing it does not have whole: it pages from the vault, then shows the page [BULK-10]"
    (ck3.any (fun c => match c with | .more _ .expiring none => true | _ => false) && k3.shown.isEmpty && shownIds k4 == soon.map (·.id)
      && (play { k4 with edges := [] } [.older]).2.any fun c => match c with | .more _ .expiring none => true | _ => false)

def all : T Unit := do
  tests
  findTests
  viewTests
  ruleTests

end BulkTest
