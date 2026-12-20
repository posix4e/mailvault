import App

/-! # Quick controls, on the Mac with no simulator: run by `apptest` (QCK)

Single-letter keys, choosing several messages and ⌘K's bar, as the model and the screen have them. Whether a key reaches
its node, and that a letter typed into a field stays the field's, is the shell's (LeanNative's testkit); here, what the
app puts on the screen for it. -/

namespace QuickTest
open MV Lean LeanNative

def T0 : Nat := 1797336000000
def hexId (n : Nat) : String := let s := String.ofList (Nat.toDigits 16 n); "".pushn '0' (32 - s.length) ++ s

def row (n : Nat) (sender : String := "news@shop.example") : Row :=
  { id := hexId n, seq := n, sent := false, arrived := T0 - n * 60000, size := 1, addresses := ["a@mine.example"], marks := {}
    env := some { sender := ⟨"Shop", sender⟩, to := [], cc := [], more := 0, subject := s!"Subject {n}", preview := "", attachments := [], unparsed := false } }

/-- Six messages in the Inbox, the newest first; two of them from another sender. -/
def opened (idiom : String := "pad") : Model :=
  let rows := (List.range 6).map fun i => if i == 1 || i == 4 then row (i + 1) "friend@club.example" else row (i + 1)
  { phase := .opened, idiom, held := rows.foldl Held.put { seq := 9 }, now := T0, counts := [("inbox", 6), ("done", 0)], origin := "http://localhost:1",
    nonce := "aaaaaaaaaaaaaaaa" }

/-- As the app takes messages: `stepAll`, which also runs what ⌘K's Return stands for. -/
def play (m : Model) (ms : List Msg) : Model × List Cmd := ms.foldl (fun (m, cs) x => let (m', c) := stepAll x m; (m', cs ++ c)) (m, [])
def sends (cs : List Cmd) : List Op := cs.filterMap fun c => match c with | .send _ o => some o | _ => none
def seen (m : Model) : String := (view m).toWire.toJson.compress
def says (m : Model) (w : String) : Bool := ((seen m).splitOn w).length > 1
def ids (ns : List Nat) : List String := ns.map hexId
def picked (m : Model) : List String := m.chosen

abbrev T := StateT Nat IO

def check (what : String) (ok : Bool) : T Unit := do
  IO.println s!"{if ok then "ok  " else "FAIL"} {what}"
  unless ok do modify (· + 1)

def parseTests : T Unit := do
  let p := MV.parse 0
  check "⌘K reads \"done from:@shop.example\" as Done for anyone at the domain [QCK-04]"
    (p "done from:@shop.example" == some ("done", .inl (.domain "shop.example")))
  check "⌘K reads \"unsub from:news@shop.example\" as unsubscribing from one sender [QCK-04]"
    (p "unsub from:news@shop.example" == some ("unsubscribe", .inl (.address "news@shop.example")))
  check "⌘K reads a list by its address, and a query of several terms as a query [QCK-04]"
    (p "list:weekly@news.example" == some ("", .inl (.list "weekly@news.example")) && p "from:maya after:2026" == some ("", .inr "from:maya after:2026"))
  check "names of entries are no target: \"go lists\", \"lists\", \"done\", \"unsub\" [QCK-04]"
    (p "go lists" == none && p "lists" == none && p "done" == none && p "unsub" == none && p "" == none)
  check "only is: and in: is no target, with a verb or without, as for a search's bar [QCK-04]"
    (p "is:done" == none && p "done is:kept in:inbox" == none && (p "expire from:a@b.example").isSome)
  check "a verb and words is a query: \"expire spring catalogue\" [QCK-04]" (p "expire spring catalogue" == some ("expire", .inr "spring catalogue"))

def filterTests : T Unit := do
  let f := MV.filter 0
  check "⌘K offers about 30 actions and places, those for an open message only while one is open [QCK-04]"
    ((f "" false).length ≥ 25 && (f "" true).length ≥ 35 && (f "" false).all (!·.needsMessage))
  check "\"go lists\" finds Lists first [QCK-04]" (((f "go lists" false).head?.map (·.label)) == some "Lists")
  check "\"unsub\" finds Unsubscribe only with a message open [QCK-04]"
    (((f "unsub" true).head?.map (·.label)) == some "Unsubscribe" && !(f "unsub" false).any (·.label == "Unsubscribe"))
  check "a name that begins with what was typed comes first: \"to\" gives To read before Move to Junk [QCK-04]"
    (((f "to" true).head?.map (·.label)) == some "To read")
  check "a target is the first line, named for what it opens [QCK-04]"
    (((f "done from:@shop.example" false).head?.map (·.label)) == some "Everything from anyone at shop.example…"
      && ((f "from:maya after:2026" false).head?.map (·.go)) == some (.aim "" (.inr "from:maya after:2026")))
  check "nothing matching lists nothing [QCK-04]" ((f "giraffe" true).isEmpty)
  let c : MV.Command := { shown := f "" false }
  check "the chosen line stays on the first and the last [QCK-04]"
    ((c.move false).at' == 0 && ((List.range 100).foldl (fun c _ => c.move true) c).at' == c.shown.length - 1)

def commandTests : T Unit := do
  let m := opened
  let (a, _) := play m [.command]
  check "⌘K opens the bar with its field taking the keyboard [QCK-04]" (a.command.isSome && says a "\"autofocus\":true" && says a "Commands")
  let (b, _) := play a [.commandText "go lis"]
  check "what it lists is worked out as it is typed, in the step [QCK-04]" (((b.command.bind (·.shown.head?)).map (·.label)) == some "Lists")
  let (c, _) := play b [.commandRun]
  check "Return runs the chosen line and closes the bar: \"go lis\" goes to Lists [QCK-04]" (c.command.isNone && c.page == .lists)
  let (d, cd) := play m [.command, .commandText "done from:news@shop.example", .commandRun]
  check "a sender typed into the bar opens the Everything from… preview over it, and nothing is done to any mail [QCK-04]"
    (d.command.isNone && ((d.finding.map (·.targets)) == some [.address "news@shop.example"]) && d.held.ops.isEmpty && (sends cd).isEmpty
      && cd.any (fun x => match x with | .findAll _ _ ts => ts == [.address "news@shop.example"] | _ => false))
  let (e, ce) := play m [.command, .commandText "expire from:@shop.example", .commandRun]
  check "a domain opens the preview over the domain, never Expire at once [QCK-04]"
    (((e.finding.map (·.targets)) == some [.domain "shop.example"]) && e.held.ops.isEmpty && (sends ce).isEmpty && e.ask == .none)
  let (q, cq) := play m [.command, .commandText "from:maya after:2026", .commandRun]
  check "a query opens the preview over all it finds [QCK-04]"
    (((q.finding.map (·.results)) == some true) && q.held.ops.isEmpty && cq.any (fun x => match x with | .findQuery _ _ l _ _ => l == "from:maya after:2026" | _ => false))
  let (o, _) := play m [.select (hexId 1), .command, .commandText "done", .commandRun]
  check "an action in the bar acts on the open message, once, as its button does: \"done\" [QCK-04]"
    (o.held.ops.length == 1 && ((o.held.ops.head?.map (·.what.ids)) == some [hexId 1]) && o.undoable.isSome)
  let (x, _) := play m [.command, .commandText "go lists", .commandClose]
  check "Escape closes the bar and does nothing [QCK-04]" (x.command.isNone && x.page == .none && x.held.ops.isEmpty)
  let (y, _) := play m [.command, .commandText "go lists", .commandMove true, .commandPick 0]
  check "a line clicked runs that line [QCK-04]" (y.page == .lists && y.command.isNone)

def chooseTests : T Unit := do
  let m := opened
  let rows := m.shown
  check "from here is a range over the list on the screen: the row and every row below it [QCK-03]"
    (fromHere rows (some (hexId 3)) == ids [3, 4, 5, 6] && fromHere rows none == ids [1, 2, 3, 4, 5, 6] && fromHere rows (some "gone") == ids [1, 2, 3, 4, 5, 6])
  check "between two rows is the range in either order [QCK-03]"
    (between rows (hexId 2) (hexId 4) == ids [2, 3, 4] && between rows (hexId 5) (hexId 3) == ids [3, 4, 5] && between rows "gone" (hexId 4) == ids [4])
  let (a, _) := play m [.select (hexId 3), .pickFromHere]
  check "⇧⌘A chooses the open message and every row below it [QCK-03]" (picked a == ids [3, 4, 5, 6])
  let (b, _) := play m [.pick (hexId 2), .pickTo (hexId 5)]
  check "a ⇧-click chooses the rows from the last chosen to it [QCK-03]" (picked b == ids [2, 3, 4, 5])
  let (c, _) := play m [.pick (hexId 2), .pick (hexId 4), .pick (hexId 2)]
  check "a ⌘-click or x chooses a row, and again lets it go [QCK-03]" (picked c == ids [4])
  let (d, _) := play m [.pickAll]
  check "⌘A chooses every row shown [QCK-03]" (picked d == ids [1, 2, 3, 4, 5, 6])
  let (e, _) := play d [.letGo]
  check "Esc lets go of the choice [QCK-03]" (e.picked.isEmpty && e.anchor.isNone && !e.selecting)
  let (s, _) := play (opened "phone") [.selectMode, .pick (hexId 1), .selectMode]
  check "a phone's Select, then Cancel, lets go too [QCK-03]" (s.picked.isEmpty && !s.selecting)
  let (g, _) := play m [.pick (hexId 1), .goTo .done]
  check "going to another list lets go of the choice [QCK-03]" g.picked.isEmpty

  -- one action on the chosen is one action on many, with one Undo
  let (p, cp) := play m [.pick (hexId 1), .pick (hexId 3), .pick (hexId 4), .pickedDone]
  let sent := sends cp
  check "Done on three chosen goes as one operation, shows at once, and lets go of them [QCK-03]"
    (sent.length == 1 && ((sent.head?.map (·.what.ids)) == some (ids [1, 3, 4])) && p.shown.size == 3 && p.picked.isEmpty)
  let bar := p.bulkBar
  let (p2, _) := play p [.host (.acked p.gen ((sent.head?.map (·.id)).getD "") (ids [1, 3, 4]) 0 "")]
  check "it has one Undo, saying how many [QCK-03, BULK-04]" (((p2.bulkBar.map (·.words))) == some "3 marked done" && says p2 "Undo all")
  let (u, _) := play p2 [.bulkUndo ((bar.map (·.id)).getD "")]
  check "that one Undo puts all three back [QCK-03]"
    (u.shown.size == 6 && (u.held.ops.filter fun o => match o.what with | .undo .. => true | _ => false).length == 1)
  let (x, cx) := play m [.pick (hexId 1), .pick (hexId 2), .pickedExpire]
  check "Expire on the chosen asks first, naming the number, and sends nothing yet [QCK-03, BULK-05]" (x.ask == .bulk 2 "" && (sends cx).isEmpty && !x.picked.isEmpty)
  let (y, cy) := play x [.bulkSure]
  check "once sure, it goes as one action on many and lets go of them [QCK-03]"
    (y.picked.isEmpty && y.held.bulks.length == 1 && (sends cy).length == 1 && ((y.held.bulks.head?.map (·.act)) == some .expire))
  let (z, cz) := play m [.pick (hexId 1), .pick (hexId 2), .pick (hexId 3), .pickedEverything]
  check "Everything from these senders opens one preview over both, and does nothing yet [QCK-03]"
    (((z.finding.map (·.targets)) == some [.address "news@shop.example", .address "friend@club.example"]) && (sends cz).isEmpty)

def screenTests : T Unit := do
  let m := opened
  let (o, _) := play m [.select (hexId 2)]
  let o := { o with letter := some { id := hexId 2, text := "Words", html := "", date := "", auto := "", remote := 0, links := [], ready := true } }
  check "where there is a keyboard the open message's buttons have their letters beside their chords [QCK-01]"
    (says o "\"key\":\"ctrl+cmd+a\",\"keys\":[\"e\"]" && says o "\"keys\":[\"#\"]" && says o "\"keys\":[\"h\"]" && says o "\"keys\":[\"l\"]"
      && says o "\"key\":\"u\"" && says o "\"keys\":[\"r\"]" && says o "\"keys\":[\"f\"]")
  check "j and k are beside the arrows, x on the open row, z on Undo [QCK-01]"
    (says o "\"key\":\"down\",\"keys\":[\"j\"]" && says o "\"key\":\"up\",\"keys\":[\"k\"]" && says o "\"keys\":[\"x\"]")
  let (n, _) := play m []
  check "with no message open Return opens the first [QCK-01]" (says n "\"keys\":[\"j\",\"return\"]")
  let off := { o with letters := false }
  check "with Single-letter keys off no single letter is a key, and the chords stay [QCK-01]"
    (!says off "\"keys\":[\"e\"]" && !says off "\"keys\":[\"j\"]" && !says off "\"keys\":[\"x\"]" && says off "\"key\":\"ctrl+cmd+a\"")
  let (st, _) := play o [.settings]
  check "Settings has the switch, for this device [QCK-01]" (says st "Single-letter keys")
  let (s, _) := play o [.find]
  check "while Search is on the screen ⌘A and ⇧⌘A are not keys, so a field keeps its own [QCK-02, QCK-03]"
    (!says s "\"cmd+a\"" && !says s "\"cmd+shift+a\"" && says o "\"cmd+a\"" && says o "\"cmd+shift+a\"")
  check "Search's field takes the keyboard as it opens, so / then typing goes into it [QCK-02]" (says s "\"autofocus\":true")
  let (w, _) := play o [.write]
  check "while a message is written ⌘A and ⇧⌘A are not keys either [QCK-02, QCK-03]" (!says w "\"cmd+a\"" && !says w "\"cmd+shift+a\"")
  let (c, _) := play o [.command]
  check "in ⌘K's bar only up, down and Return reach the list over its field [QCK-02, QCK-04]"
    (says c "\"key\":\"up\",\"keys\":[],\"menu\":false,\"mono\":false,\"overField\":true" && says c "\"key\":\"down\",\"keys\":[],\"menu\":false,\"mono\":false,\"overField\":true" && says c "\"key\":\"return\",\"keys\":[],\"menu\":false,\"mono\":false,\"overField\":true")
  let (p, _) := play o [.pick (hexId 2), .pick (hexId 3)]
  check "with rows chosen, the bar says how many and offers Done, Expire and Everything from these senders [QCK-03]"
    (says p "2 chosen" && says p "Everything from these senders…" && says p "Let go")
  check "the open message's row is the list's chosen one, so the shell keeps it in view as it moves [QCK-05]"
    (says o "\"selected\":true")
  let (j, _) := play o [.move true, .move true]
  check "j twice moves the chosen row down two [QCK-05]" (j.open' == some (hexId 4))

def all : T Unit := do
  parseTests
  filterTests
  commandTests
  chooseTests
  screenTests

end QuickTest
