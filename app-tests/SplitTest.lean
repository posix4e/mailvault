import App

/-! # Splits, on the Mac with no simulator: run by `apptest` (SPL)

The built-in parts of the Inbox, and searches pinned beside it, as the model and the screen have them. -/

namespace SplitTest
open MV Lean LeanNative

def T0 : Nat := 1797336000000
def hexId (n : Nat) : String := let s := String.ofList (Nat.toDigits 16 n); "".pushn '0' (32 - s.length) ++ s

def row (n : Nat) (sender : String) (auto := false) (invite : Option Nat := none) (marks : Marks := {}) : Row :=
  { id := hexId n, seq := n, sent := false, arrived := T0 - n * 60000, size := 1, addresses := ["a@mine.example"], marks
    env := some { sender := ⟨"Someone", sender⟩, to := [], cc := [], more := 0, subject := s!"Subject {n}", preview := "", attachments := [], unparsed := false, auto, invite } }

/-- Six in the Inbox and one done: two from a contact, one of them with an invitation; two that nobody wrote; one from a
stranger; one from a sender who is blocked. -/
def opened (idiom : String := "pad") : Model :=
  let rows := [row 1 "Maya@Press.example", row 2 "news@shop.example" (auto := true), row 3 "maya@press.example" (invite := some 0), row 4 "stranger@else.example",
    row 5 "news@shop.example" (auto := true), row 6 "bad@else.example", row 7 "maya@press.example" (marks := { done := some T0 })]
  { phase := .opened, idiom, held := rows.foldl Held.put { seq := 9 }, now := T0, counts := [("inbox", 6), ("done", 1)], origin := "http://localhost:1",
    rulings := [{ mark := "m", sender := "maya@press.example", block := false, caught := 0 }, { mark := "b", sender := "bad@else.example", block := true, caught := 0 }],
    nonce := "aaaaaaaaaaaaaaaa" }

def play (m : Model) (ms : List Msg) : Model × List Cmd := ms.foldl (fun (m, cs) x => let (m', c) := stepAll x m; (m', cs ++ c)) (m, [])
def says (m : Model) (w : String) : Bool := ((view m).toWire.toJson.compress.splitOn w).length > 1
def ids (ns : List Nat) : List String := ns.map hexId
def shown (m : Model) : List String := m.shown.toList.map (·.1.id)
def queries (cs : List Cmd) : List String := cs.filterMap fun c => match c with | .findQuery _ _ l _ _ => some l | _ => none
def searches (cs : List Cmd) : List String := cs.filterMap fun c => match c with | .search _ _ l _ _ _ => some l | _ => none
def sends (cs : List Cmd) : List Op := cs.filterMap fun c => match c with | .send _ o => some o | _ => none
def sweeps (cs : List Cmd) : Bool := cs.any fun c => match c with | .sweepCount .. => true | _ => false

abbrev T := StateT Nat IO

def check (what : String) (ok : Bool) : T Unit := do
  IO.println s!"{if ok then "ok  " else "FAIL"} {what}"
  unless ok do modify (· + 1)

def builtIn : T Unit := do
  let m := opened
  let at' (c : Cut) := (play m [.cutTo c]).1
  check "People is the Inbox mail from contacts, never from the blocked; Automated what nobody wrote; Invitations what holds one [SPL-05]"
    (shown (at' .people) == ids [1, 3] && shown (at' .automated) == ids [2, 5] && shown (at' .invites) == ids [3])
  check "each is named on the screen with how many it shows, and none of them hides anything from the Inbox [SPL-05]"
    (says (at' .people) "2 messages" && says m "split-people" && says m "split-automated" && says m "split-invitations" && shown m == ids [1, 2, 3, 4, 5, 6])
  let (p, _) := play m [.cutTo .people]
  check "it is kept from one step to the next, and follows an action: what is done leaves it"
    (p.cutRows.isSome && shown (play p [.act .done [hexId 1]]).1 == ids [3] && shown (play p [.act .done [hexId 1], .undo]).1 == ids [1, 3])
  let known := { mark := "s", sender := "stranger@else.example", block := false, caught := 0 }
  check "and the contacts: someone added is in it at once" (shown (play p [.host (.sorted p.gen (known :: p.rulings) [])]).1 == ids [1, 3, 4])
  check "going to any list, the Inbox too, leaves it" ((play p [.goTo .inbox]).1.cut.isNone && shown (play p [.goTo .inbox]).1 == shown m && shown (play p [.goTo .done]).1 == ids [7])
  check "j and k, and choosing all, stay in it" (((p.beside true).map (·.2)) == some (hexId 1) && (play p [.select (hexId 1), .move true]).1.open' == some (hexId 3) && (play p [.pickAll]).1.chosen == ids [1, 3])
  check "while the vault has more of the Inbox than is held, it says so far"
    (says { p with held := { p.held with floor := some (T0 - 3 * 60000, hexId 3) } } "2 messages so far")

def doneAll : T Unit := do
  let (p, _) := play opened [.cutTo .automated]
  let (a, ca) := play p [.sweepAsk]
  check "Done all in a built-in split opens the preview over its mail, does nothing yet, and never counts the Inbox [SPL-02]"
    ((a.finding.map (·.marking.ids)) == some (ids [2, 5]) && (sends ca).isEmpty && !sweeps ca && says a "All found for Automated")
  let (g, cg) := play a [.findGo .done]
  check "and Mark done takes exactly those, with one Undo [SPL-02]" ((sends cg).flatMap (·.what.ids) == ids [2, 5] && shown g == [] && (shown (play g [.goTo .inbox]).1 == ids [1, 3, 4, 6]))
  let part := (play { p with held := { p.held with floor := some (T0 - 2 * 60000, hexId 2) } } [.sweepAsk]).1
  check "where the device holds only the newest of the Inbox, the preview says so and takes only that [SPL-02]"
    ((part.finding.map (·.marking.ids)) == some (ids [2]) && says part "in the newest mail held here")
  let s : Split := { id := hexId 99, line := "from:maya" }
  let (o, _) := play { opened with splits := [s] } [.openSplit s.id]
  let (q, cq) := play o [.findQuery s.query]
  let (k, ck) := play o [.command, .commandText "sweep", .commandRun]
  check "Done all in a pinned split opens the preview over all the vault has of it, also from ⌘K, and never counts the Inbox [SPL-02]"
    (queries cq == ["in:inbox from:maya"] && q.finding.isSome && (sends cq).isEmpty && queries ck == ["in:inbox from:maya"] && k.finding.isSome && !sweeps ck)

def pinned : T Unit := do
  let m := opened
  let (l, _) := play m [.find, .findText "from:maya", .findNow]
  check "a search can be pinned" (says l "Pin as split" && (play l [.pinSplit]).2.any fun c => match c with | .pinSplit _ "from:maya" => true | _ => false)
  let offers (t : String) := says (play m [.find, .findText t, .findNow]).1 "Pin as split"
  check "but not one of marks and places alone, one of another place, or one of Junk"
    (!offers "is:done" && !offers "in:inbox" && !offers "in:sent from:maya" && !offers "-in:inbox maya" && offers "in:inbox maya" &&
      !says (play { m with lst := .junk } [.find, .findText "maya", .findNow]).1 "Pin as split")
  check "nor without a connection, which is said" ((play { l with net := .offline } [.pinSplit]).2.isEmpty && !(play { l with net := .offline } [.pinSplit]).1.error.isEmpty)
  let s : Split := { id := hexId 99, line := "from:maya" }
  let (had, _) := play l [.pinSplit, .host (.splits l.gen [s])]
  check "pinned, it stands with the splits, and the search says Unpin" (had.busy.isEmpty && says had "Unpin" && !says had "Pin as split" && says had s!"split-{s.id}")
  let (o, co) := play { m with splits := [s] } [.openSplit s.id]
  let tok := (o.look.map (·.token)).getD 0
  check "opened, it looks for its words in the Inbox, under its own name" (searches co == ["in:inbox from:maya"] && says o "Unpin")
  let found (whole : Bool) := play o [.host (.found o.gen tok [row 1 "maya@press.example", row 3 "maya@press.example"] 7 7 none whole true)]
  let (f, cf) := found true
  check "its count is that of its last whole search, with when, and is kept on the device; a search that stopped early counts nothing"
    (f.splitCounts == [(s.id, 2, T0)] && says f "from:maya · 2 (" && cf.any (fun c => match c with | .persist ls => ls.any (fun j => (j.getObjVal? "splitCounts").toOption.isSome) | _ => false) && (found false).1.splitCounts.isEmpty)
  let (d, _) := play f [.act .done [hexId 1]]
  check "what is done since leaves it, though the search found it" (says f (hexId 1) && !says d s!"mail-{hexId 1}" && says d s!"mail-{hexId 3}")
  check "other words typed into it are a search, no split" ((play f [.findText "from:nadia", .findNow]).1.look.bind (·.split)).isNone
  let (u, _) := play f [.host (.splits f.gen [])]
  check "unpinned, here or elsewhere, it is gone with its count, and the search stays" (u.splits.isEmpty && u.splitCounts.isEmpty && u.look.isSome && says u "Pin as split")
  let (k, ck) := play { m with splits := [s] } [.command, .commandText "from:maya"]
  check "⌘K finds it by its words" ((k.command.map fun c => c.shown.any (·.go == .split s.id)) == some true && ck.isEmpty)

/-- Every query of these against every message of these: the split finds what the search finds, less what is not in the
Inbox, by the two functions a search is made of. -/
def sameAsSearch : T Unit := do
  let lines := ["maya", "from:maya", "from:@press.example", "-invoice", "subject:proofs", "\"proof pages\"", "has:invite maya", "from:maya -is:toread", "after:2026 list:weekly", "in:inbox proofs"]
  let card (n : Nat) (who subject : String) (invite : Bool) : Vault.Card :=
    { id := hexId n, at' := T0, people := [(true, who, s!"{who}@press.example")], subject, list := if n % 2 == 0 then "weekly" else "", files := [], text := "words", invite }
  let cards := [card 1 "maya" "proof pages" false, card 2 "nadia" "invoice" false, card 3 "maya" "proofs invoice" true, card 4 "nadia" "proof pages" true]
  let live : List (String × Json) := [("state", Json.str "live"), ("folder", Json.str "in")]
  let rows := [live, live ++ [("done", toJson T0)], live ++ [("toread", toJson T0)], live ++ [("snooze", toJson (T0 + 1000))], live ++ [("boxed", toJson true)], live ++ [("junk", Json.str "spam")],
    [("state", Json.str "live"), ("folder", Json.str "sent")], [("state", Json.str "expired"), ("folder", Json.str "in")]].map Json.mkObj
  let inInbox (r : Json) : Bool := Vault.isFound (Vault.parse 0 "in:inbox") T0 r
  let finds (line : String) (c : Vault.Card) (r : Json) : Bool := let q := Vault.parse 0 line; Vault.mayBe q c && Vault.isFound q T0 r
  let ok := lines.all fun line => cards.all fun c => rows.all fun r => finds ({ id := "", line } : Split).query c r == (finds line c r && inInbox r)
  let some' := lines.all fun line => cards.any fun c => rows.any fun r => finds ({ id := "", line } : Split).query c r
  check "a pinned split finds the Inbox mail that Search finds for its words, and nothing else [SPL-04]" (ok && some')

def sealedSplit : T Unit := do
  let key ← (CryptoKit.PrivateKey.generate : IO _)
  let ring : Vault.Ring := [{ number := 1, key }]
  let some s ← (Vault.sealSplit 1 key.publicKey (hexId 1) "from:maya" : IO _) | check "a split seals" false
  check "a split opens as the one it was sealed as, and as no other" (Vault.openSplit ring (hexId 1) 1 s == some "from:maya" && (Vault.openSplit ring (hexId 2) 1 s).isNone)

def all : T Unit := do
  builtIn; doneAll; pinned; sameAsSearch; sealedSplit

end SplitTest
