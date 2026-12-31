import Init.Data.ByteSpan
import Vault.Client
import Vault.Fold

/-! # Search (docs/SPEC.md, SRCH)

The vault cannot search: it has no word of any message. A device looks through the search cards, opened, newest first: loose
ones for recent mail, and pieces of many. What a card cannot say (done, kept, in which list) the vault's row of the message
says, so those are asked for, and a message that is gone is never found.

The same for the app and `mvault` (SRCH-10). `reads` is the meaning, plain to see; `Scan` is how it is done fast. -/

namespace Vault
open Lean

/-! ## What is asked -/

inductive Term where
  /-- A word, or the start of one when it has three letters or more. -/
  | word (w : String)
  /-- These words together, in this order. -/
  | phrase (ws : String)
  /-- `sender`: only who wrote it. `at'`: an address, or the part after its @. -/
  | person (sender : Bool) (ws : String) (at' : String)
  | subject (ws : String) | list (ws : String)
  | files | invite
  | is (mark : String) | inn (place : String)
  /-- Arrived before this moment, or not before it. -/
  | before (t : Nat) | since (t : Nat)
  deriving Repr, BEq, Inhabited

structure Cond where
  no : Bool := false
  term : Term
  deriving Repr, BEq, Inhabited

abbrev Query := List Cond

/-- Days since 1970 of a date; `none`: there is no such day. -/
def dayOf (y m d : Nat) : Option Nat := do
  let leap := (y % 4 == 0 && y % 100 != 0) || y % 400 == 0
  let long := [31, if leap then 29 else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
  guard (1970 ≤ y && y < 3000 && 1 ≤ m && m ≤ 12 && 1 ≤ d && d ≤ (long[m - 1]?).getD 0)
  let y' := if m ≤ 2 then y - 1 else y
  let (era, m') := (y' / 400, (m + 9) % 12)
  let yoe := y' - era * 400
  return era * 146097 + (yoe * 365 + yoe / 4 - yoe / 100 + (153 * m' + 2) / 5 + d - 1) - 719468

/-- 2026, 2026-12 or 2026-12-24: the first day of it, and the first day after it. -/
def daysOf (s : String) : Option (Nat × Nat) := do
  let ns ← (s.splitOn "-").mapM (·.toNat?)
  match ns with
  | [y] => return (← dayOf y 1 1, ← dayOf (y + 1) 1 1)
  | [y, m] => return (← dayOf y m 1, ← if m == 12 then dayOf (y + 1) 1 1 else dayOf y (m + 1) 1)
  | [y, m, d] => let n ← dayOf y m d; return (n, n + 1)
  | _ => none

/-- Cut at blanks, except inside quotes. -/
private def tokens (s : String) : List String :=
  let (out, now, _) := s.toList.foldl (init := (([] : List String), "", false)) fun (out, now, quoted) c =>
    let quote := c == '"' || c == '“' || c == '”' || c == '„'
    if quote then (out, now.push '"', !quoted) else if c.isWhitespace && !quoted then (now :: out, "", false) else (out, now.push c, quoted)
  (now :: out).reverse.filter (!·.isEmpty)

private def plain (s : String) : Option Term :=
  let ws := wordsOf s
  if ws.isEmpty then none else some (if s.contains '"' || ws.contains ' ' then .phrase ws else .word ws)

/-- `zone`: how far this device's clock is ahead of UTC, in milliseconds: a date is a day here. -/
def termOf (zone : Int) (s : String) : Option Term :=
  let moment (day : Nat) : Nat := ((day : Int) * 86400000 - zone).toNat
  match s.splitOn ":" with
  | name :: rest@(_ :: _) =>
    let value := ":".intercalate rest
    let bare := (value.replace "\"" "").trimAscii.toString
    let ws := wordsOf value
    let asText := plain s
    if bare.isEmpty then asText else
    match name.toLower with
    | "from" => some (.person true ws (fold bare)) | "to" => some (.person false ws (fold bare))
    | "subject" => if ws.isEmpty then asText else some (.subject ws)
    | "list" => if ws.isEmpty then asText else some (.list ws)
    | "has" => match bare.toLower with | "attachment" => some .files | "invite" => some .invite | _ => asText
    | "is" => if ["done", "snoozed", "toread", "kept", "expiring"].contains bare.toLower then some (.is bare.toLower) else asText
    | "in" => if ["inbox", "sent", "junk", "box"].contains bare.toLower then some (.inn bare.toLower) else asText
    -- both include their day
    | "before" => match daysOf bare with | some (_, next) => some (.before (moment next)) | none => asText
    | "after" => match daysOf bare with | some (first, _) => some (.since (moment first)) | none => asText
    -- no such filter: it is searched for as it stands (SRCH-05)
    | _ => asText
  | _ => plain s

def parse (zone : Int) (s : String) : Query :=
  (tokens s).filterMap fun t =>
    if t.startsWith "-" && t.length > 1 then (termOf zone (t.drop 1).toString).map ({ no := true, term := · }) else (termOf zone t).map ({ term := · })

/-! ## What a card says -/

structure Card where
  id : String
  at' : Nat
  /-- Sender, then everybody it was for: whether it is the sender, the words of the name, and the address. -/
  people : List (Bool × String × String)
  subject : String
  list : String
  files : List String
  text : String
  invite : Bool := false
  deriving Repr, BEq, Inhabited

def Card.ofJson? (j : Json) (id : Option String := none) (at' : Option Nat := none) : Option Card := do
  let s (k : String) : String := (j.getObjValAs? String k).toOption.getD ""
  let p ← (j.getObjValAs? (Array (Array String)) "p").toOption
  return { id := ← id <|> (j.getObjValAs? String "id").toOption, at' := ← at' <|> (j.getObjValAs? Nat "at").toOption
           people := p.toList.map fun a => (a.getD 0 "" == "f", a.getD 1 "", a.getD 2 ""), subject := s "s", list := s "l"
           files := (j.getObjValAs? (List String) "f").toOption.getD [], text := s "t", invite := (j.getObjValAs? Bool "i").toOption.getD false }

/-- `ws` stands in `field` as whole words, or its last one as the start of a word when it has three letters or more. -/
def standsIn (ws field : String) (start : Bool) : Bool :=
  let f := s!" {field} "
  (f.splitOn (s!" {ws}" ++ if start && ((ws.splitOn " ").getLastD "").length ≥ 3 then "" else " ")).length > 1

private def everywhere (c : Card) : List String :=
  [c.subject, c.list, c.text] ++ c.files ++ c.people.flatMap fun (_, name, address) => [name, wordsOf address]

/-- What a card can answer; `none`: only the message's row can. -/
def Term.on (t : Term) (c : Card) : Option Bool :=
  match t with
  | .word w => some ((everywhere c).any (standsIn w · true))
  | .phrase ws => some ((everywhere c).any (standsIn ws · false))
  | .person sender ws at' => some <| c.people.any fun (f, name, address) => f == sender &&
      ((!ws.isEmpty && standsIn ws name true) || address == at' || ((address.splitOn "@").headD "") == at' ||
        (let d := (address.splitOn "@").getLastD ""; let at' := if at'.startsWith "@" then (at'.drop 1).toString else at'; d == at' || d.endsWith ("." ++ at')))
  | .subject ws => some (standsIn ws c.subject true)
  | .list ws => some (standsIn ws c.list true)
  | .files => some !c.files.isEmpty
  | .invite => some c.invite
  | .before t => some (c.at' < t)
  | .since t => some (c.at' ≥ t)
  | .is _ | .inn _ => none

/-- Whether a card may be found: everything it can answer is as asked. -/
def mayBe (q : Query) (c : Card) : Bool := q.all fun k => match k.term.on c with | some b => b != k.no | none => true

/-! ## What a row says -/

def WEEK_MS : Nat := 7 * 86400000

/-- The rest, from the vault's row of the message as it is now. Junk is searched only when the query is about it (SRCH-01),
and what has left the lists is never found (SRCH-09). -/
def isFound (q : Query) (now : Nat) (row : Json) : Bool :=
  let nat (k : String) : Option Nat := (row.getObjValAs? Nat k).toOption
  let yes (k : String) : Bool := (row.getObjValAs? Bool k).toOption == some true
  let str (k : String) : Option String := (row.getObjValAs? String k).toOption
  let junk := (str "junk").isSome
  let sent := str "folder" == some "sent"
  let is (t : Term) : Option Bool := match t with
    | .is "done" => some (nat "done").isSome | .is "toread" => some (nat "toread").isSome | .is "kept" => some (yes "kept")
    | .is "snoozed" => some ((nat "snooze").any (· > now)) | .is "expiring" => some ((nat "expires").any (· ≤ now + WEEK_MS))
    | .inn "sent" => some sent | .inn "junk" => some junk | .inn "box" => some (yes "boxed")
    | .inn "inbox" => some ((!sent || yes "returned") && !yes "boxed" && !junk && (nat "done").isNone && (nat "snooze").all (· ≤ now))
    | _ => none
  str "state" == some "live" && junk == q.any (fun k => k.term == .inn "junk" && !k.no) &&
    q.all fun k => match is k.term with | some b => b != k.no | none => true

/-! ## Fast

A piece is some megabytes of lines. A line is read as JSON only if every word asked for is somewhere in it: the words of a
card stand in it as they are. -/

/-- The bytes of each thing a line must hold to be worth reading. -/
def needles (q : Query) : Array ByteArray :=
  (q.filterMap fun k => if k.no then none else match k.term with
    -- one word of a phrase, since the words of an address stand in it with other signs between
    | .word w | .phrase w | .subject w | .list w => some ((w.splitOn " ").foldl (fun a b => if b.utf8ByteSize > a.utf8ByteSize then b else a) "").toUTF8
    | _ => none).toArray.qsort fun a b => a.size > b.size

/-- What a line must hold for each `from:` or `to:` asked for: the address part, or else every word of the name.

A card is found by its address, the part before the @, its domain or a domain above (each holds the address part, which
is what was typed without a leading @), or by the words of a name (each word typed stands in it). The line holds the
address and the name as the card has them, so this drops nothing that `Term.on` finds (SRCH-10). -/
def persons (q : Query) : Array (ByteArray × Array ByteArray) :=
  (q.filterMap fun k => if k.no then none else match k.term with
    | .person _ ws at' =>
      let a := if at'.startsWith "@" then (at'.drop 1).toString else at'
      -- a sign `written` would change is not looked for: nothing, which every line holds
      some ((if a.any (fun c => c == '"' || c == '\\' || c.toNat < 32) then "" else a).toUTF8,
        ((ws.splitOn " ").filter (!·.isEmpty)).toArray.map (·.toUTF8))
    | _ => none).toArray

@[inline] private def uget8 (b : @& ByteArray) (i : USize) : UInt8 :=
  if h : i < b.usize then
    b.uget i (Nat.lt_of_lt_of_le (USize.lt_iff_toNat_lt.mp h) (ByteSpan.usize_toNat_le_size b))
  else 0

@[inline] private def isAt (b n : @& ByteArray) (i : USize) : Bool := Id.run do
  let nSz := n.usize
  let mut j : USize := 1
  while j < nSz do
    if uget8 b (i + j) != uget8 n j then return false
    j := j + 1
  return true

/-- Whether `n` is in `b` between `from'` and `to` (`USize` register-scalarized inner scan). -/
def holds (b n : @& ByteArray) (from' to : USize) : Bool := Id.run do
  let nSz := n.usize
  if nSz == 0 then return true
  if to < nSz || from' > to - nSz then return false
  let lim := to - nSz
  let first := uget8 n 0
  let mut i : USize := from'
  while i ≤ lim do
    if uget8 b i == first && isAt b n i then return true
    if i == lim then break
    i := i + 1
  return false

private theorem array_usize_toNat_le_size (xs : Array α) : (xs.usize).toNat ≤ xs.size := by
  simp only [Array.usize, Nat.toUSize_eq, USize.toNat_ofNat']
  exact Nat.mod_le xs.size USize.size

@[inline] private def allNeedlesHold (lines : @& ByteArray) (ns : @& Array ByteArray) (start stop : USize) : Bool := Id.run do
  let n := ns.usize
  let mut k : USize := 0
  while h : k < n do
    let needle := ns.uget k (Nat.lt_of_lt_of_le (USize.lt_iff_toNat_lt.mp h) (array_usize_toNat_le_size ns))
    if !holds lines needle start stop then return false
    k := k + 1
  return true

@[inline] private def allPersonsHold (lines : @& ByteArray) (ps : @& Array (ByteArray × Array ByteArray)) (start stop : USize) : Bool := Id.run do
  let n := ps.usize
  let mut k : USize := 0
  while h : k < n do
    let (a, ws) := ps.uget k (Nat.lt_of_lt_of_le (USize.lt_iff_toNat_lt.mp h) (array_usize_toNat_le_size ps))
    if !holds lines a start stop then
      if ws.isEmpty || !allNeedlesHold lines ws start stop then return false
    k := k + 1
  return true

/-- The cards of a piece that may be found. -/
def scan (q : Query) (lines : ByteArray) : Array Card := Id.run do
  let ns := needles q
  let ps := persons q
  let total := lines.usize
  let mut out := #[]
  let mut start : USize := 0
  while start < total do
    let mut stop : USize := start
    while stop < total && uget8 lines stop != 10 do stop := stop + 1
    if allNeedlesHold lines ns start stop && allPersonsHold lines ps start stop then
      let lineSpan := ByteSpan.ofOffLen lines start (stop - start)
      if let some c := ((ByteSpan.fromUTF8? lines lineSpan).bind (Json.parse · |>.toOption)).bind Card.ofJson? then
        if mayBe q c then out := out.push c
    start := stop + 1
  return out

/-! ## Looking through the vault -/

structure PieceNote where
  id : String
  low : Nat
  high : Nat
  count : Nat
  bytes : Nat
  epoch : Nat
  deriving FromJson, Repr, Inhabited

private def info : ByteArray := "MailVault 3".toUTF8

def openCard (r : Ring) (id : String) (epoch : Nat) (sealed : ByteArray) : Option Json := do
  let plain ← (← r.at epoch).key.open info s!"card\n{id}\n{epoch}".toUTF8 sealed
  (Json.parse (← String.fromUTF8? plain)).toOption

/-- A piece's lines. -/
def openPiece (r : Ring) (id : String) (object : ByteArray) : Option ByteArray := do CryptoKit.unpacked (← (← openObject r id object).part 0)

/-- How far a search has come. `oldest`: everything that arrived since then was looked through. -/
structure Progress where
  /-- The vault's items of what was found, newest first. -/
  items : Array Json := #[]
  looked : Nat := 0
  total : Nat := 0
  oldest : Option Nat := none
  /-- Nothing is left to look through. -/
  whole : Bool := false
  deriving Inhabited

/-- Where the device keeps what it fetched: the pieces never change, so each is fetched once. -/
structure Shelf where
  piece : String → IO (Option ByteArray) := fun _ => pure none
  keep : String → ByteArray → IO Unit := fun _ _ => pure ()
  /-- Those that the vault has no more. -/
  only : List String → IO Unit := fun _ => pure ()

/-- Looks until `want` messages are found or there is no more, newest first. `told` hears of each part that was looked
through, and says whether to go on. -/
def search (s : Server) (me : Session) (q : Query) (now want : Nat) (shelf : Shelf := {}) (told : Progress → IO Bool := fun _ => pure true) : Ask Progress := do
  let j ← s.json "GET" "/api/index" me.credential
  let pieces ← field (α := Array PieceNote) j "pieces"
  let loose ← field (α := Nat) j "loose"
  shelf.only (pieces.toList.map (·.id))
  let mut p : Progress := { total := loose + pieces.foldl (fun n x => n + x.count) 0 }
  -- found by its card, and its row not asked for yet; and what was seen, since a message may be in two pieces
  let mut seen : Std.HashSet String := {}
  let rows (cs : Array Card) : Ask (Array Json) := do
    let mut out := #[]
    let ids := (cs.qsort fun a b => a.at' > b.at').map (·.id)
    for i in [0:(ids.size + 199) / 200] do
      let j ← s.json "POST" "/api/rows" me.credential (Json.mkObj [("ids", toJson (ids.extract (i * 200) (i * 200 + 200)))])
      out := out ++ (← field (α := Array Json) j "items").filter (isFound q now)
    return out
  let newest (items : Array Json) : Array Json := items.qsort fun a b =>
    let at' (x : Json) := (x.getObjValAs? Nat "arrived").toOption.getD 0
    at' a > at' b
  let mut after : Option String := none
  let mut more : Bool := decide (loose > 0)
  while more do
    let j ← s.json "GET" ("/api/cards" ++ (after.map (s!"?after={·}")).getD "") me.credential
    let page ← field (α := Array Json) j "cards"
    let mut found := #[]
    for c in page do
      let id ← field (α := String) c "id"
      if let some card := (openCard me.ring id (← field c "epoch") (← bytesField c "card")).bind (Card.ofJson? · (some id) (c.getObjValAs? Nat "at").toOption) then
        if mayBe q card && !seen.contains id then
          found := found.push card
          seen := seen.insert id
    p := { p with items := newest (p.items ++ (← rows found)), looked := p.looked + page.size }
    after := (j.getObjValAs? String "next").toOption
    more := after.isSome
    unless ← (told p : IO _) do return p
  -- a piece goes from its oldest message to its newest, and two may overlap: what was looked through for certain is all
  -- that is newer than anything in the pieces still to come
  for (n, i) in pieces.zipIdx do
    -- nothing in it can be asked for: that counts as looked through
    let out := q.any fun k => !k.no && match k.term with | .before t => n.low ≥ t | .since t => n.high < t | _ => false
    unless out do
      let object ← match ← (shelf.piece n.id : IO _) with
        | some b => pure b
        | none => do
          let b ← s.raw "GET" s!"/api/pieces/{n.id}" me.credential
          shelf.keep n.id b
          pure b
      let some lines := openPiece me.ring n.id object | fail "damaged" "A part of the search index could not be opened. Mail is not touched."
      let mut found := #[]
      for c in scan q lines do
        unless seen.contains c.id do
          found := found.push c
          seen := seen.insert c.id
      p := { p with items := newest (p.items ++ (← rows found)) }
    let next := (pieces[i + 1]?).map (·.high)
    p := { p with looked := p.looked + n.count, oldest := next }
    unless ← (told p : IO _) do return p
    -- enough, and none of what is left can be newer than the last of them
    if let some t := next then
      if p.items.size ≥ want && ((p.items[want - 1]!).getObjValAs? Nat "arrived").toOption.getD 0 ≥ t then return p
  return { p with whole := true, oldest := none }

/-! ## Keeping it small

Mail that arrives has loose cards. When there are many, a device puts them together as a piece (SRCH-08). Of two devices
that do it at once the second is refused, and nothing is lost. -/

def MANY : Nat := 400

/-- JSON with every letter as it is: `scan` looks for words in a line before it reads it, and Lean writes é as \\u00e9. -/
partial def written (j : Json) : String :=
  let text (s : String) : String := s.foldl (init := "\"") (fun out c =>
    if c == '"' then out ++ "\\\"" else if c == '\\' then out ++ "\\\\" else if c.toNat < 32 then out.push ' ' else out.push c) |>.push '"'
  match j with
  | .str s => text s
  | .arr xs => "[" ++ ",".intercalate (xs.toList.map written) ++ "]"
  | .obj kvs => "{" ++ ",".intercalate (kvs.toList.map fun (k, v) => text k ++ ":" ++ written v) ++ "}"
  | j => j.compress

def sealPiece (e : Epoch) (id : String) (lines : ByteArray) : IO (Option ByteArray) := do
  let some packed := CryptoKit.packed lines | return none
  sealObject e id [("cards", "deflate-raw", packed)]

/-- @returns how many cards were put away. -/
def tidyCards (s : Server) (me : Session) (many : Nat := MANY) : Ask Nat := do
  let j ← s.json "GET" "/api/index" me.credential
  if (← field (α := Nat) j "loose") < many then return 0
  let some e := me.ring.newest | return 0
  let page ← field (α := Array Json) (← s.json "GET" "/api/cards" me.credential) "cards"
  -- small pieces made before are taken in, as far as a request has room
  let mut lines : ByteArray := .empty
  let mut ids : Array String := #[]
  let mut times : Array Nat := #[]
  for c in page do
    let (id, at') := (← field (α := String) c "id", ← field (α := Nat) c "at")
    let some card := openCard me.ring id (← field c "epoch") (← bytesField c "card") | continue
    let line := (card.setObjVal! "id" id).setObjVal! "at" (toJson at')
    if lines.size > 1800000 then break
    lines := (lines ++ (written line).toUTF8).push 10
    ids := ids.push id
    times := times.push at'
  if ids.isEmpty then return 0
  let id ← (newId : IO _)
  let some object ← (sealPiece e id lines : IO _) | return 0
  let note := Json.mkObj [("id", id), ("low", toJson (times.foldl Nat.min (times[0]!))), ("high", toJson (times.foldl Nat.max 0)), ("count", ids.size), ("epoch", e.number), ("replaces", Json.arr #[]), ("cards", toJson ids)]
  discard <| s.raw "POST" "/api/pieces" me.credential none #["content-type", "application/octet-stream"] (note.compress.toUTF8.push 10 ++ object)
  return ids.size

end Vault
