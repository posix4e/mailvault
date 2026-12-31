import Init.Data.ByteSpan
import Std.Data.HashMap
import Std.Data.HashSet
import Vault.Search
import Vault.Unsubscribe

/-! # Everything from a sender (docs/SPEC.md, BULK)

"Everything from news@shop.example", "anyone at shop.example", "all these lists": what is found, what an action would
change, and the parts it is sent in. The same for the app and `mvault` (CLI-19).

* `scan` looks once through the cards and pieces for any number of targets. A line of a piece is read only if a
  target's needle stands in it, and every card read is held to the target exactly: the sender's address, or a domain
  and the domains under it. Search only finds candidates; a display name or the start of an address never counts.
  `scanQuery` looks the same way for all a search would find, by its cards (BULK-08), and `scanSenders` for every card
  and the row of each that may be among the newest that count, which `bySender` counts by sender (BULK-12).
* `select` says which of what was found an action would change, what is already so, and what is left alone and why.
* `chunks` cuts the ids into the parts the vault takes (500 at most).

What is proved: the needle never drops an exact match (`needle_keeps_matches`, about `Needles.passes`; `scanLines` reads
lines with `FastNeedles.passes`, its `USize` form, which `bulktest` holds to the same answer on every window of random
lines); an action changes only what it would
change (`select_only_changes`); Expire never takes kept mail (`never_expires_kept`); to read, snoozed, kept, boxed and
contacts' mail is left alone unless ticked (`spared_unless_included`); a shared provider or the owner's own domain is
never offered as a domain (`never_shared_domain`); phishing and off mail are never written to (`bulk_never_offers_phishing`);
the parts cover the ids (`chunks_cover`). -/

namespace Vault.Bulk
open Lean Vault.Links

/-! ## What is looked for -/

/-- The bytes of a text, as a card's line holds them. -/
def bytesOf (s : String) : List UInt8 := s.toUTF8.data.toList

inductive Target where
  /-- One address, folded as a card has it. -/
  | address (a : String)
  /-- A domain and every domain under it. -/
  | domain (d : String)
  /-- A list, by the address it sends from (`ListInfo.sender`): the same as an address, named apart for the sheet. -/
  | list (a : String)
  deriving Repr, BEq, DecidableEq, Hashable, Inhabited

/-- An address as typed or as a list's sender. -/
def Target.ofAddress (a : String) : Target := .address (fold (trim a))

def Target.ofList (a : String) : Target := .list (fold (trim a))

/-- A domain as typed: `shop.example` or `@shop.example`. `none`: it is no domain. -/
def Target.ofDomain? (d : String) : Option Target :=
  let d := fold (trim d)
  let d := if d.startsWith "@" then (d.drop 1).toString else d
  if d.contains '.' && !d.contains '@' && !d.startsWith "." && !d.endsWith "." then some (.domain d) else none

def Target.isDomain : Target → Bool
  | .domain _ => true
  | _ => false

/-- What stands in the line of any card it matches: the address, or the domain itself (which stands in `@domain` and in
`.domain` alike). -/
def Target.needle : Target → List UInt8
  | .address a | .list a => bytesOf a
  | .domain d => bytesOf d

/-- Whether a sender's address, as bytes, is the target's: the same address, or one whose domain is the domain or under it. -/
def Target.matchesBytes : Target → List UInt8 → Bool
  | .address a, s | .list a, s => s == bytesOf a
  | .domain d, s => s.contains 64 && ((64 :: bytesOf d).isSuffixOf s || (46 :: bytesOf d).isSuffixOf s)

/-- Whether a card's sender is the target's. -/
def Target.matches (t : Target) (sender : String) : Bool := t.matchesBytes (bytesOf sender)

/-- How the sheet names it. -/
def Target.label : Target → String
  | .address a | .list a => a
  | .domain d => d

/-! ## Needles

A piece is some megabytes of lines; a line is read as JSON only if a needle stands in it. The needles are kept by their
first byte, so each byte of a line is looked at once however many targets there are. -/

/-- `n` stands in `b` from `i` on. -/
def standsAt (b : ByteArray) : List UInt8 → Nat → Bool
  | [], _ => true
  | x :: xs, i => b.get! i == x && standsAt b xs (i + 1)

structure Needles where
  /-- Those that begin with each byte. -/
  first : Array (List (List UInt8))
  /-- A needle of no bytes: every line is read. -/
  empty : Bool

def Needles.of (ns : List (List UInt8)) : Needles :=
  { first := Array.ofFn (n := 256) fun k => ns.filter (·.head? == some (UInt8.ofNat k.val)), empty := ns.any (·.isEmpty) }

/-- A needle stands in `b` at `i`. -/
def Needles.at (t : Needles) (b : ByteArray) (i : Nat) : Bool :=
  ((t.first[(b.get! i).toNat]?).getD []).any (standsAt b · i)

/-- A needle begins in `b` somewhere from `i` to before `stop`. -/
def Needles.within (t : Needles) (b : ByteArray) (i stop : Nat) : Bool :=
  if i < stop then t.at b i || t.within b (i + 1) stop else false
termination_by stop - i

/-- Whether the line from `start` to `stop` is worth reading. -/
def Needles.passes (t : Needles) (b : ByteArray) (start stop : Nat) : Bool := t.empty || t.within b start stop

/-! ## What was found -/

/-- Most found for one action (decision 7). -/
def LIMIT : Nat := 25000

structure Hit where
  id : String
  /-- The card's sender, folded. -/
  sender : String
  /-- When it arrived. -/
  at' : Nat
  /-- The first target it matched. -/
  target : Target
  deriving Repr, BEq, Inhabited

/-- Who wrote a card: its first person in the sender's place. -/
def senderOf (c : Card) : String := ((c.people.find? (·.1)).map (·.2.2)).getD ""

def hitOf? (ts : List Target) (c : Card) : Option Hit := do
  let s := senderOf c
  let t ← ts.find? (·.matches s)
  return { id := c.id, sender := s, at' := c.at', target := t }

private theorem array_usize_toNat_le_size (xs : Array α) : (xs.usize).toNat ≤ xs.size := by
  simp only [Array.usize, Nat.toUSize_eq, USize.toNat_ofNat']
  exact Nat.mod_le xs.size USize.size

@[inline] private def uget8 (b : @& ByteArray) (i : USize) : UInt8 :=
  if h : i < b.usize then
    b.uget i (Nat.lt_of_lt_of_le (USize.lt_iff_toNat_lt.mp h) (ByteSpan.usize_toNat_le_size b))
  else 0

@[inline] private def standsAtFast (b n : @& ByteArray) (i total : USize) : Bool := Id.run do
  let nSz := n.usize
  if nSz > total - i then return false
  let mut j : USize := 1
  while j < nSz do
    if uget8 b (i + j) != uget8 n j then return false
    j := j + 1
  return true

@[inline] private def maskHasByte (m0 m1 m2 m3 : UInt64) (x : UInt8) : Bool :=
  if x < 64 then ((m0 >>> x.toUInt64) &&& 1) != 0
  else if x < 128 then ((m1 >>> (x - 64).toUInt64) &&& 1) != 0
  else if x < 192 then ((m2 >>> (x - 128).toUInt64) &&& 1) != 0
  else ((m3 >>> (x - 192).toUInt64) &&& 1) != 0

@[inline] private def passesFastCore (buckets : @& Array (Array ByteArray))
    (m0 m1 m2 m3 : UInt64) (hasEmpty : Bool)
    (b : @& ByteArray) (start stop total : USize) : Bool := Id.run do
  if hasEmpty then return true
  let nb := buckets.usize
  let mut i : USize := start
  while i < stop do
    let x := uget8 b i
    if maskHasByte m0 m1 m2 m3 x then
      let xi := x.toUSize
      if h : xi < nb then
        let bucket := buckets.uget xi (Nat.lt_of_lt_of_le (USize.lt_iff_toNat_lt.mp h) (array_usize_toNat_le_size buckets))
        let bSz := bucket.usize
        let mut k : USize := 0
        while hk : k < bSz do
          let needle := bucket.uget k (Nat.lt_of_lt_of_le (USize.lt_iff_toNat_lt.mp hk) (array_usize_toNat_le_size bucket))
          if standsAtFast b needle i total then return true
          k := k + 1
    i := i + 1
  return false

/-- The needles as `passesFast` reads them: byte arrays bucketed by first byte, and a 256-bit mask of the first bytes that
begin any needle. -/
structure FastNeedles where
  buckets : Array (Array ByteArray)
  m0 : UInt64
  m1 : UInt64
  m2 : UInt64
  m3 : UInt64
  empty : Bool

def Needles.fast (ns : Needles) : FastNeedles := Id.run do
  let buckets : Array (Array ByteArray) := ns.first.map fun bucket => (bucket.toArray.map fun l => ByteArray.mk l.toArray)
  let mut m0 : UInt64 := 0
  let mut m1 : UInt64 := 0
  let mut m2 : UInt64 := 0
  let mut m3 : UInt64 := 0
  for idx in [0:buckets.size] do
    if !buckets[idx]!.isEmpty then
      if idx < 64 then m0 := m0 ||| ((1 : UInt64) <<< idx.toUInt64)
      else if idx < 128 then m1 := m1 ||| ((1 : UInt64) <<< (idx - 64).toUInt64)
      else if idx < 192 then m2 := m2 ||| ((1 : UInt64) <<< (idx - 128).toUInt64)
      else if idx < 256 then m3 := m3 ||| ((1 : UInt64) <<< (idx - 192).toUInt64)
  return { buckets, m0, m1, m2, m3, empty := ns.empty }

/-- The runtime form of `Needles.passes` (which `needle_keeps_matches` is proved about): the same answer, read with
`USize` cursors in registers and no `List` walk per byte. `bulktest` holds the two to the same answer on random lines. -/
def FastNeedles.passes (f : @& FastNeedles) (b : @& ByteArray) (start stop : USize) : Bool :=
  let total := b.usize
  let stop := if stop < total then stop else total
  passesFastCore f.buckets f.m0 f.m1 f.m2 f.m3 f.empty b start stop total

/-- What a piece's lines hold of the targets. -/
def scanLines (ts : List Target) (lines : ByteArray) (ns : Needles := .of (ts.map (·.needle))) : Array Hit := Id.run do
  let fast := ns.fast
  let total := lines.usize
  let mut out := #[]
  let mut start : USize := 0
  while start < total do
    let mut stop : USize := start
    while stop < total && uget8 lines stop != 10 do stop := stop + 1
    if fast.passes lines start stop then
      let lineSpan := ByteSpan.ofOffLen lines start (stop - start)
      if let some c := ((ByteSpan.fromUTF8? lines lineSpan).bind (Json.parse · |>.toOption)).bind Card.ofJson? then
        if let some h := hitOf? ts c then out := out.push h
    start := stop + 1
  return out

structure Progress where
  /-- What was found, newest first. -/
  hits : Array Hit := #[]
  looked : Nat := 0
  total : Nat := 0
  /-- Everything was looked through. -/
  whole : Bool := false
  /-- It stopped at `LIMIT`: an action takes only what is shown. -/
  capped : Bool := false
  deriving Inhabited

/-- Looks through every card, loose and in pieces, until all is looked through or `LIMIT` are found. `pick` says what a
loose card is, and `lines` what a piece holds. `told` hears of each part and says whether to go on. -/
def scanWith (s : Server) (me : Session) (pick : Card → Option Hit) (lines : ByteArray → Array Hit) (shelf : Shelf := {})
    (told : Progress → IO Bool := fun _ => pure true) : Ask Progress := do
  let j ← s.json "GET" "/api/index" me.credential
  let pieces ← field (α := Array PieceNote) j "pieces"
  let loose ← field (α := Nat) j "loose"
  shelf.only (pieces.toList.map (·.id))
  let mut p : Progress := { total := loose + pieces.foldl (fun n x => n + x.count) 0 }
  let mut seen : Std.HashSet String := {}
  let newest (hs : Array Hit) : Array Hit := hs.qsort fun a b => a.at' > b.at'
  let mut after : Option String := none
  let mut more : Bool := decide (loose > 0)
  while more do
    let j ← s.json "GET" ("/api/cards" ++ (after.map (s!"?after={·}")).getD "") me.credential
    let page ← field (α := Array Json) j "cards"
    let mut found := #[]
    for c in page do
      let id ← field (α := String) c "id"
      if seen.contains id then continue
      if let some card := (openCard me.ring id (← field c "epoch") (← bytesField c "card")).bind (Card.ofJson? · (some id) (c.getObjValAs? Nat "at").toOption) then
        if let some h := pick card then
          found := found.push h
          seen := seen.insert id
    p := { p with hits := newest (p.hits ++ found), looked := p.looked + page.size }
    if p.hits.size ≥ LIMIT then return { p with hits := p.hits.extract 0 LIMIT, capped := true }
    after := (j.getObjValAs? String "next").toOption
    more := after.isSome
    unless ← (told p : IO _) do return p
  for n in pieces do
    let object ← match ← (shelf.piece n.id : IO _) with
      | some b => pure b
      | none => do
        let b ← s.raw "GET" s!"/api/pieces/{n.id}" me.credential
        shelf.keep n.id b
        pure b
    let some ls := openPiece me.ring n.id object | fail "damaged" "A part of the search index could not be opened. Mail is not touched."
    let mut found := #[]
    for h in lines ls do
      unless seen.contains h.id do
        found := found.push h
        seen := seen.insert h.id
    p := { p with hits := newest (p.hits ++ found), looked := p.looked + n.count }
    if p.hits.size ≥ LIMIT then return { p with hits := p.hits.extract 0 LIMIT, capped := true }
    unless ← (told p : IO _) do return p
  return { p with whole := true }

/-- Looks through every card, loose and in pieces, for the targets, until all is looked through or `LIMIT` are found.
Junk and Sent are found too: `select` leaves them alone. -/
def scan (s : Server) (me : Session) (ts : List Target) (shelf : Shelf := {}) (told : Progress → IO Bool := fun _ => pure true) : Ask Progress :=
  let ns := Needles.of (ts.map (·.needle))
  scanWith s me (hitOf? ts) (scanLines ts · ns) shelf told

/-- A card found by a search, by its sender's address. -/
def hitOfCard (c : Card) : Hit := let s := senderOf c; { id := c.id, sender := s, at' := c.at', target := .address s }

/-- What a search would find, up to `LIMIT`, by the cards alone: nothing is opened but cards, and nothing comes to be
held (BULK-08). What only a row can say is asked of the rows after (`rows` with `isFound`). -/
def scanQuery (s : Server) (me : Session) (q : Query) (shelf : Shelf := {}) (told : Progress → IO Bool := fun _ => pure true) : Ask Progress :=
  scanWith s me (fun c => if mayBe q c then some (hitOfCard c) else none) (fun ls => (Vault.scan q ls).map hitOfCard) shelf told

/-! ## The vault's row of each -/

/-- What can change about a message, as `/api/rows` says it now. -/
structure Marks where
  state : String := "live"
  done : Option Nat := none
  toread : Option Nat := none
  snooze : Option Nat := none
  kept : Bool := false
  boxed : Bool := false
  folder : String := "in"
  junk : Option String := none
  /-- The owner sent it and it came back to them (RTE-12). -/
  returned : Bool := false
  deriving Repr, BEq, Inhabited

def Marks.live (m : Marks) : Bool := m.state == "live"
/-- Mail the owner sent, also to themself. -/
def Marks.sent (m : Marks) : Bool := m.folder == "sent"
def Marks.snoozed (m : Marks) (now : Nat) : Bool := m.snooze.any (· > now)
/-- In the Inbox, as search's `in:inbox` has it. -/
def Marks.inInbox (m : Marks) (now : Nat) : Bool :=
  m.live && (!m.sent || m.returned) && !m.boxed && m.junk.isNone && m.done.isNone && !m.snoozed now

def Marks.ofRow? (j : Json) : Option (String × Marks) := do
  let nat (k : String) : Option Nat := (j.getObjValAs? Nat k).toOption
  let yes (k : String) : Bool := (j.getObjValAs? Bool k).toOption == some true
  let id ← (j.getObjValAs? String "id").toOption
  let state ← (j.getObjValAs? String "state").toOption
  return (id, { state, done := nat "done", toread := nat "toread", snooze := nat "snooze", kept := yes "kept", boxed := yes "boxed"
                folder := (j.getObjValAs? String "folder").toOption.getD "in", junk := (j.getObjValAs? String "junk").toOption, returned := yes "returned" })

/-- The rows of what was found, 200 to a request: only what can change about each, not its envelope (`marks`), which a
vault from before it was asked for sends too and is not read. A message that is erased is left out; one in Recently
expired only if `expired` (BULK-01), and only those `keep` says are found. -/
def rows (s : Server) (me : Session) (ids : Array String) (expired := false) (keep : Json → Bool := fun _ => true) : Ask (Array (String × Marks)) := do
  let mut out := #[]
  for i in [0:(ids.size + 199) / 200] do
    let j ← s.json "POST" "/api/rows" me.credential
      (Json.mkObj ([("ids", toJson (ids.extract (i * 200) (i * 200 + 200))), ("marks", Json.bool true)] ++ if expired then [("expired", Json.bool true)] else []))
    out := out ++ ((← field (α := Array Json) j "items").filter keep |>.filterMap Marks.ofRow?)
  return out

/-- Each hit with its row; one with no row is gone. -/
def withMarks (hs : Array Hit) (ms : Array (String × Marks)) : List (Hit × Marks) :=
  let byId : Std.HashMap String Marks := ms.foldl (fun m (id, x) => m.insert id x) {}
  hs.toList.filterMap fun h => (byId[h.id]?).map (h, ·)

/-! ## All mail by sender (BULK-12) -/

/-- One sender of all mail looked through: how many it sent of that mail, and how many of those are in the Inbox. -/
structure Sender where
  /-- As its cards have it, folded. -/
  address : String
  /-- As the app knows it from an envelope it holds; a card keeps a name only as folded words. -/
  name : String := ""
  sent : Nat := 0
  inbox : Nat := 0
  newest : Nat := 0
  deriving Repr, BEq, Inhabited

/-- By sender's order: who sent the most first, then by address. -/
def Sender.before (x y : Sender) : Bool := x.sent > y.sent || (x.sent == y.sent && x.address < y.address)

/-- Mail that By sender counts: not Junk, expired or erased, nor the owner's own Sent mail (BULK-12). -/
def Marks.counts (m : Marks) : Bool := m.junk.isNone && m.live && (!m.sent || m.returned)

/-- All mail by sender, the most first: what `Marks.counts`, each sender with how many it sent and how many of those are
in the Inbox now (BULK-12). -/
def bySender (now : Nat) (hs : List (Hit × Marks)) : Array Sender :=
  let by' : Std.HashMap String Sender := hs.foldl (init := {}) fun acc (h, m) =>
    if h.sender.isEmpty || !m.counts then acc else
    let g := acc.getD h.sender { address := h.sender }
    acc.insert h.sender { g with sent := g.sent + 1, inbox := g.inbox + (if m.inInbox now then 1 else 0), newest := max g.newest h.at' }
  (by'.toArray.map (·.2)).qsort Sender.before

/-- How far grouping all mail by sender has come. -/
structure Tally where
  /-- What counts (`Marks.counts`, and a sender), newest first, at most the limit. -/
  counted : Array (Hit × Marks) := #[]
  /-- Cards read, of all there are. -/
  looked : Nat := 0
  total : Nat := 0
  /-- Rows asked for. -/
  asked : Nat := 0
  /-- The limit was reached, and mail may have been left out for it: counted and pushed out by newer, or not asked for or
  looked at because it is older than all that was counted. Only a row says whether a card older than that is Junk,
  expired or Sent, and it is not asked for, so such a card is taken to count, unless it has no sender. So `counted`
  holds the limit whenever this is so. -/
  capped : Bool := false
  /-- It came to the end; not when `told` stopped it. -/
  done : Bool := false
  deriving Inhabited

/-- Two lists, each newest first, as one, newest first, at most `n`. -/
def newestOf (n : Nat) (a b : Array (Hit × Marks)) : Array (Hit × Marks) := Id.run do
  let mut out := #[]
  let mut i := 0
  let mut j := 0
  for _ in [0:a.size + b.size] do
    if out.size ≥ n then break
    if j ≥ b.size || (i < a.size && a[i]!.1.at' ≥ b[j]!.1.at') then
      out := out.push a[i]!
      i := i + 1
    else
      out := out.push b[j]!
      j := j + 1
  return out

/-- When the newest `limit`th that counts arrived, once there are that many: nothing older can be among them. -/
def Tally.cut (t : Tally) (limit : Nat) : Option Nat := if limit > 0 && t.counted.size ≥ limit then some t.counted[limit - 1]!.1.at' else none

/-- Whether a card may still be among the newest `limit` that count. -/
def Tally.wants (t : Tally) (limit : Nat) (h : Hit) : Bool := (t.cut limit).all (h.at' > ·)

/-- Hits with their rows: what counts is kept, the newest `limit`. -/
def Tally.add (t : Tally) (limit : Nat) (hms : List (Hit × Marks)) : Tally :=
  let more := (hms.filter fun (h, m) => !h.sender.isEmpty && m.counts).toArray.qsort (·.1.at' > ·.1.at')
  let counted := newestOf limit t.counted more
  { t with counted, capped := t.capped || t.counted.size + more.size > counted.size }

/-- The rows of the hits that may still be among the newest `limit` that count, newest first, 200 to a request, `told`
after each; `false`: it said to stop. -/
def askRows (s : Server) (me : Session) (limit : Nat) (told : Tally → IO Bool) (t : Tally) (hs : Array Hit) : Ask (Tally × Bool) := do
  let mut t := t
  -- a card with no sender is never counted, so leaving one out leaves nothing out
  let mayCount (t : Tally) (h : Hit) : Bool := !h.sender.isEmpty && !t.wants limit h
  if hs.any (mayCount t) then t := { t with capped := true }
  let mut rest := (hs.filter (t.wants limit)).qsort (·.at' > ·.at')
  while !rest.isEmpty do
    let part := rest.extract 0 200
    rest := rest.extract 200 rest.size
    let ms ← rows s me (part.map (·.id))
    t := { t.add limit (withMarks part ms) with asked := t.asked + part.size }
    unless ← (told t : IO _) do return (t, false)
    if rest.any (mayCount t) then t := { t with capped := true }
    rest := rest.filter (t.wants limit)
  return (t, true)

/-- All mail for By sender: every card, loose and in pieces, and the row of each that may be among the newest `limit`
that count (`Marks.counts`), so that Junk, expired and Sent mail do not take their place (BULK-12). Pieces are read newest
first by `high`; one can reach back years (the importer keeps kept mail apart), so what was counted is the newest only
once no piece left can hold anything newer, and then the rest is not fetched. Nothing is opened but cards, and no
envelope comes (`rows`). `told` hears after each part and request, and says whether to go on. -/
def scanSenders (s : Server) (me : Session) (shelf : Shelf := {}) (limit : Nat := LIMIT) (told : Tally → IO Bool := fun _ => pure true) : Ask Tally := do
  let j ← s.json "GET" "/api/index" me.credential
  let pieces ← field (α := Array PieceNote) j "pieces"
  let loose ← field (α := Nat) j "loose"
  shelf.only (pieces.toList.map (·.id))
  let mut t : Tally := { total := loose + pieces.foldl (fun n x => n + x.count) 0 }
  let mut seen : Std.HashSet String := {}
  -- the loose cards, newest first
  let mut after : Option String := none
  let mut more : Bool := decide (loose > 0)
  while more do
    let j ← s.json "GET" ("/api/cards" ++ (after.map (s!"?after={·}")).getD "") me.credential
    let page ← field (α := Array Json) j "cards"
    let mut found := #[]
    let mut last : Option Nat := none
    for c in page do
      let id ← field (α := String) c "id"
      last := (c.getObjValAs? Nat "at").toOption
      if seen.contains id then continue
      seen := seen.insert id
      if let some card := (openCard me.ring id (← field c "epoch") (← bytesField c "card")).bind (Card.ofJson? · (some id) (c.getObjValAs? Nat "at").toOption) then
        found := found.push (hitOfCard card)
    t := { t with looked := t.looked + page.size }
    let (t', go) ← askRows s me limit told t found
    t := t'
    unless go do return t
    unless ← (told t : IO _) do return t
    after := (j.getObjValAs? String "next").toOption
    more := after.isSome
    -- the loose cards left are older than this page's last
    if let (some c, some l, true) := (t.cut limit, last, more) then
      if l ≤ c then
        t := { t with capped := true }
        more := false
  for n in pieces.qsort (·.high > ·.high) do
    -- this piece, and every one after it, holds nothing newer than what was counted
    if let some c := t.cut limit then
      if n.high ≤ c then return { t with capped := true, done := true }
    let object ← match ← (shelf.piece n.id : IO _) with
      | some b => pure b
      | none => do
        let b ← s.raw "GET" s!"/api/pieces/{n.id}" me.credential
        shelf.keep n.id b
        pure b
    let some ls := openPiece me.ring n.id object | fail "damaged" "A part of the search index could not be opened. Mail is not touched."
    let mut found := #[]
    for c in Vault.scan [] ls do
      unless seen.contains c.id do
        found := found.push (hitOfCard c)
        seen := seen.insert c.id
    t := { t with looked := t.looked + n.count }
    let (t', go) ← askRows s me limit told t found
    t := t'
    unless go do return t
    unless ← (told t : IO _) do return t
  return { t with done := true }

/-! ## What an action changes -/

inductive Action where
  | done | expire | unsubscribeDone | unsubscribeExpire
  /-- The sender blocked, and their mail moved to Junk (BULK-13). -/
  | block
  deriving Repr, BEq, DecidableEq, Inhabited

def Action.expires : Action → Bool
  | .expire | .unsubscribeExpire => true
  | _ => false

def Action.unsubscribes : Action → Bool
  | .unsubscribeDone | .unsubscribeExpire => true
  | _ => false

def Action.blocks : Action → Bool
  | .block => true
  | _ => false

/-- What the owner ticked in. Kept mail is never expired, ticked or not. -/
structure Include where
  toread : Bool := false
  snoozed : Bool := false
  kept : Bool := false
  boxed : Bool := false
  /-- Contacts' mail, in a domain action. -/
  contacts : Bool := false
  deriving Repr, BEq, Inhabited

/-- The owner's own addresses and their contacts, folded. -/
structure Who where
  own : Std.HashSet String := {}
  contacts : Std.HashSet String := {}

def Who.of (own contacts : List String) : Who :=
  let set (xs : List String) : Std.HashSet String := xs.foldl (fun s a => s.insert (fold (trim a))) {}
  { own := set own, contacts := set contacts }

/-- A contact: the address, or all of its domain as `@domain`. -/
def Who.knows (w : Who) (sender : String) : Bool := w.contacts.contains sender || w.contacts.contains ("@" ++ domainOf sender)

/-- Why a message is left alone. -/
inductive Why where
  | junk | sent | own | kept | toread | snoozed | boxed | contact
  deriving Repr, BEq, DecidableEq, Inhabited

inductive Fate where
  | change | already
  | left (why : Why)
  deriving Repr, BEq, DecidableEq, Inhabited

def Fate.isChange : Fate → Bool
  | .change => true
  | _ => false

/-- What the action itself would do to these marks: Done to mail not done, Expire to live mail not kept, Block
to live mail, done or not. -/
def changes (a : Action) (m : Marks) : Bool := if a.expires then m.live && !m.kept else if a.blocks then m.live else m.done.isNone

/-- Already as the action would leave it: done, or for Expire and Block no longer live. -/
def already (a : Action) (m : Marks) : Bool := if a.expires || a.blocks then !m.live else m.done.isSome

/-- What an action does to one message. Junk, Sent and the owner's own mail are never touched; then what is already so;
then what is left alone unless ticked. -/
def fate (a : Action) (inc : Include) (who : Who) (now : Nat) (h : Hit) (m : Marks) : Fate :=
  if m.junk.isSome then .left .junk
  else if m.sent then .left .sent
  else if who.own.contains h.sender then .left .own
  else if already a m then .already
  else if m.kept && (a.expires || !inc.kept) then .left .kept
  else if m.toread.isSome && !inc.toread then .left .toread
  else if m.snoozed now && !inc.snoozed then .left .snoozed
  else if m.boxed && !inc.boxed then .left .boxed
  else if h.target.isDomain && who.knows h.sender && !inc.contacts then .left .contact
  else .change

/-- Where what was found is, apart from Junk, Sent and the owner's own (a message can be in more than one). -/
structure Where where
  inbox : Nat := 0
  boxed : Nat := 0
  done : Nat := 0
  toread : Nat := 0
  snoozed : Nat := 0
  kept : Nat := 0
  expired : Nat := 0
  deriving Repr, BEq, Inhabited

/-- What is left alone, by why. -/
structure Left where
  junk : Nat := 0
  sent : Nat := 0
  own : Nat := 0
  kept : Nat := 0
  toread : Nat := 0
  snoozed : Nat := 0
  boxed : Nat := 0
  contact : Nat := 0
  deriving Repr, BEq, Inhabited

def Left.add (l : Left) : Why → Left
  | .junk => { l with junk := l.junk + 1 } | .sent => { l with sent := l.sent + 1 } | .own => { l with own := l.own + 1 }
  | .kept => { l with kept := l.kept + 1 } | .toread => { l with toread := l.toread + 1 }
  | .snoozed => { l with snoozed := l.snoozed + 1 } | .boxed => { l with boxed := l.boxed + 1 }
  | .contact => { l with contact := l.contact + 1 }

/-- What the sheet shows. -/
structure Selection where
  /-- What the action would change: these ids, and no other. -/
  ids : List String
  change : Nat := 0
  /-- Already as it would leave them: "(2,177 already done)". -/
  already : Nat := 0
  left : Left := {}
  where' : Where := {}
  /-- Each sender found, with how many, the most first. -/
  senders : List (String × Nat) := []
  newest : Option Nat := none
  oldest : Option Nat := none
  deriving Inhabited

/-- Those the action would change. -/
def chosen (a : Action) (inc : Include) (who : Who) (now : Nat) (hs : List (Hit × Marks)) : List (Hit × Marks) :=
  hs.filter fun (h, m) => (fate a inc who now h m).isChange

def select (a : Action) (inc : Include) (who : Who) (now : Nat) (hs : List (Hit × Marks)) : Selection :=
  let ids := (chosen a inc who now hs).map (·.1.id)
  let s : Selection := hs.foldl (init := { ids }) fun s (h, m) =>
    let s := match fate a inc who now h m with
      | .change => { s with change := s.change + 1 }
      | .already => { s with already := s.already + 1 }
      | .left why => { s with left := s.left.add why }
    if m.junk.isSome || m.sent || who.own.contains h.sender then s else
    let w := s.where'
    let w := { w with inbox := w.inbox + (if m.live && !m.boxed && m.done.isNone && !m.snoozed now then 1 else 0)
                      boxed := w.boxed + (if m.boxed then 1 else 0), done := w.done + (if m.done.isSome then 1 else 0)
                      toread := w.toread + (if m.toread.isSome then 1 else 0), snoozed := w.snoozed + (if m.snoozed now then 1 else 0)
                      kept := w.kept + (if m.kept then 1 else 0), expired := w.expired + (if m.live then 0 else 1) }
    { s with where' := w, newest := some ((s.newest.getD h.at').max h.at'), oldest := some ((s.oldest.getD h.at').min h.at') }
  let counts : Std.HashMap String Nat := hs.foldl (init := {}) fun c (h, m) =>
    if m.junk.isSome || m.sent || who.own.contains h.sender then c else c.insert h.sender ((c.getD h.sender 0) + 1)
  { s with senders := (counts.toArray.qsort fun x y => x.2 > y.2 || (x.2 == y.2 && x.1 < y.1)).toList }

/-! ## Domains that may be offered

"The whole shop.example" is offered for a sender's site, never for a provider anyone can open an account at, nor for the
owner's own domains, nor anything above or under either. -/

/-- Providers where anyone can have an address: a domain action there would take strangers' mail. The vault keeps the
same list (`SHARED` in src/sort/senders.ts), and refuses a whole domain above or under one as `apart` does. -/
def SHARED : List String :=
  ["gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "hotmail.co.uk", "live.com", "msn.com", "yahoo.com",
   "yahoo.co.uk", "ymail.com", "rocketmail.com", "icloud.com", "me.com", "mac.com", "aol.com", "proton.me",
   "protonmail.com", "pm.me", "gmx.com", "gmx.de", "gmx.net", "web.de", "fastmail.com", "fastmail.fm", "mail.com",
   "yandex.com", "yandex.ru", "mail.ru", "zoho.com", "qq.com", "163.com", "hey.com", "tutanota.com", "tuta.io",
   "duck.com", "mailbox.org", "posteo.de", "comcast.net", "att.net", "verizon.net", "126.com", "t-online.de", "orange.fr",
   "free.fr", "libero.it", "seznam.cz", "privaterelay.appleid.com"]

/-- An owner's address or domain, as a domain. -/
def domainIn (o : String) : String := if o.contains '@' then domainOf (trim o) else lower (trim o)

/-- Neither is the other or under it. -/
def apart (d e : String) : Bool := !within d e && !within e d

/-- The domain a sender's "everything at…" covers; `none`: none may be offered. `own`: the owner's addresses or domains. -/
def offerDomain? (own : List String) (address : String) : Option Target :=
  let d := fold (siteOf (domainOf (trim address)))
  if d.contains '.' && SHARED.all (apart d ·) && own.all (fun o => apart d (domainIn o)) then some (.domain d) else none

/-! ## Unsubscribing -/

/-- Unsubscribe for a target, from its newest message: under its own verdict (`v`, from `Junk.check`), what the vault
says a judge made of it (`stored`: `clean`, `off`, `spam` or `phishing`), and its Junk mark. Phishing and off mail are
never written to. -/
def unsubscribeFor (v : Junk.Verdict) (i : Junk.Input) (stored : Option String := none) (junk : Option String := none) : Option Unsubscribe.Offer :=
  if junk == some "phishing" || stored == some "phishing" || stored == some "off" then none else Unsubscribe.unsubscribe v i

/-! ## Parts -/

/-- Most ids in one op: the vault takes no more (`src/ops/act.ts`). -/
def PART : Nat := 500

/-- Cut into parts of at most `n`, in order. -/
def chunks (n : Nat) : List α → List (List α)
  | [] => []
  | x :: xs => (x :: xs).take (max n 1) :: chunks n ((x :: xs).drop (max n 1))
termination_by xs => xs.length + 1
decreasing_by simp only [List.length_drop, List.length_cons]; omega

/-! ## What is proved -/

theorem standsAt_append (b : ByteArray) (x y : List UInt8) (i : Nat) :
    standsAt b (x ++ y) i = (standsAt b x i && standsAt b y (i + x.length)) := by
  induction x generalizing i with
  | nil => simp [standsAt]
  | cons a x ih => simp [standsAt, ih, Bool.and_assoc, Nat.add_assoc, Nat.add_comm 1]

/-- A target's needle stands in every sender it matches. -/
theorem needle_infix (t : Target) (s : List UInt8) (h : t.matchesBytes s = true) : t.needle <:+: s := by
  cases t with
  | address a | list a =>
    simp only [Target.matchesBytes, beq_iff_eq] at h
    subst h
    exact List.infix_refl _
  | domain d =>
    simp only [Target.matchesBytes, Bool.and_eq_true, Bool.or_eq_true, List.isSuffixOf_iff_suffix] at h
    rcases h.2 with h | h
    · exact ((List.suffix_cons _ _).trans h).isInfix
    · exact ((List.suffix_cons _ _).trans h).isInfix

theorem at_of_standsAt (ns : List (List UInt8)) (n : List UInt8) (hn : n ∈ ns) (hne : n ≠ []) (b : ByteArray) (i : Nat)
    (h : standsAt b n i = true) : (Needles.of ns).at b i = true := by
  obtain ⟨x, xs, rfl⟩ : ∃ x xs, n = x :: xs := by cases n <;> simp_all
  have hx : b.get! i = x := by simp only [standsAt, Bool.and_eq_true, beq_iff_eq] at h; exact h.1
  simp only [Needles.at, Needles.of, hx, List.any_eq_true]
  refine ⟨x :: xs, ?_, h⟩
  have hk : x.toNat < 256 := x.toNat_lt
  simp [hk, List.mem_filter, hn]

theorem within_of_at (t : Needles) (b : ByteArray) (p start stop : Nat) (h1 : start ≤ p) (h2 : p < stop)
    (h : t.at b p = true) : t.within b start stop = true := by
  induction h' : stop - start generalizing start with
  | zero => omega
  | succ k ih =>
    rw [Needles.within]
    simp only [show start < stop from by omega, ite_true, Bool.or_eq_true]
    by_cases hp : p = start
    · subst hp; exact Or.inl h
    · exact Or.inr (ih (start + 1) (by omega) (by omega))

/-- The needles never drop an exact match: a line in which a target's sender stands is read (BULK-01). -/
theorem needle_keeps_matches (ts : List Target) (t : Target) (ht : t ∈ ts) (sender : String) (hm : t.matches sender = true)
    (line : ByteArray) (i start stop : Nat) (hin : standsAt line (bytesOf sender) i = true) (h1 : start ≤ i)
    (h2 : i + (bytesOf sender).length ≤ stop) : (Needles.of (ts.map Target.needle)).passes line start stop = true := by
  obtain ⟨l, r, hs⟩ := needle_infix t _ hm
  rw [← hs, standsAt_append, standsAt_append] at hin
  simp only [Bool.and_eq_true] at hin
  have hlen : (bytesOf sender).length = l.length + t.needle.length + r.length := by rw [← hs]; simp [Nat.add_assoc]
  simp only [Needles.passes, Bool.or_eq_true]
  by_cases hne : t.needle = []
  · left
    simp only [Needles.of, List.any_eq_true, List.mem_map, List.isEmpty_iff]
    exact ⟨t.needle, ⟨t, ht, rfl⟩, hne⟩
  · right
    have hpos : 0 < t.needle.length := List.length_pos_iff.mpr hne
    exact within_of_at _ line (i + l.length) start stop (by omega) (by omega)
      (at_of_standsAt _ t.needle (List.mem_map.mpr ⟨t, ht, rfl⟩) hne line _ hin.1.2)

/-- What an action changes is what it would change, and never Junk, Sent or the owner's own mail. -/
theorem fate_change (a : Action) (inc : Include) (who : Who) (now : Nat) (h : Hit) (m : Marks)
    (hf : fate a inc who now h m = .change) :
    m.junk = none ∧ m.sent = false ∧ who.own.contains h.sender = false ∧ changes a m = true ∧
    (m.kept = true → a.expires = false ∧ inc.kept = true) ∧ (m.toread.isSome = true → inc.toread = true) ∧
    (m.snoozed now = true → inc.snoozed = true) ∧ (m.boxed = true → inc.boxed = true) ∧
    (h.target.isDomain = true → who.knows h.sender = true → inc.contacts = true) := by
  unfold fate at hf
  split at hf; · cases hf
  rename_i h1
  split at hf; · cases hf
  rename_i h2
  split at hf; · cases hf
  rename_i h3
  split at hf; · cases hf
  rename_i h4
  split at hf; · cases hf
  rename_i h5
  split at hf; · cases hf
  rename_i h6
  split at hf; · cases hf
  rename_i h7
  split at hf; · cases hf
  rename_i h8
  split at hf; · cases hf
  rename_i h9
  simp only [Bool.and_eq_true, Bool.or_eq_true, Bool.not_eq_true', not_and, Bool.not_eq_true] at h1 h2 h3 h4 h5 h6 h7 h8 h9
  cases he : a.expires <;> cases hb : a.blocks <;> cases hk : m.kept <;> simp_all [changes, already, Option.isSome_iff_ne_none]

theorem mem_select (a : Action) (inc : Include) (who : Who) (now : Nat) (hs : List (Hit × Marks)) (id : String)
    (h : id ∈ (select a inc who now hs).ids) : ∃ x ∈ hs, x.1.id = id ∧ fate a inc who now x.1 x.2 = .change := by
  have hids : (select a inc who now hs).ids = (chosen a inc who now hs).map (·.1.id) := by
    unfold select
    generalize (chosen a inc who now hs).map (·.1.id) = ids
    suffices ∀ (l : List (Hit × Marks)) (s : Selection), s.ids = ids → (l.foldl (init := s) _).ids = ids by
      exact this hs _ rfl
    intro l
    induction l with
    | nil => intro s hs; simpa using hs
    | cons x l ih => intro s hs; simp only [List.foldl_cons]; apply ih; split <;> (try split) <;> simp_all
  rw [hids] at h
  obtain ⟨⟨hh, m⟩, hm, rfl⟩ := List.mem_map.mp h
  simp only [chosen, List.mem_filter] at hm
  refine ⟨(hh, m), hm.1, rfl, ?_⟩
  revert hm; cases fate a inc who now hh m <;> simp [Fate.isChange]

/-- An action changes only what it would change: Done what is not done, Expire what is live and not kept, Block what is live; never Junk,
Sent or mail the owner sent to themself (BULK-02). -/
theorem select_only_changes (a : Action) (inc : Include) (who : Who) (now : Nat) (hs : List (Hit × Marks)) (id : String)
    (h : id ∈ (select a inc who now hs).ids) :
    ∃ x ∈ hs, x.1.id = id ∧ changes a x.2 = true ∧ x.2.junk = none ∧ x.2.sent = false ∧ who.own.contains x.1.sender = false := by
  obtain ⟨x, hx, hid, hf⟩ := mem_select a inc who now hs id h
  have := fate_change a inc who now x.1 x.2 hf
  exact ⟨x, hx, hid, this.2.2.2.1, this.1, this.2.1, this.2.2.1⟩

/-- Expire never takes kept mail, whatever is ticked (BULK-03). -/
theorem never_expires_kept (a : Action) (inc : Include) (who : Who) (now : Nat) (hs : List (Hit × Marks)) (id : String)
    (he : a.expires = true) (h : id ∈ (select a inc who now hs).ids) : ∃ x ∈ hs, x.1.id = id ∧ x.2.kept = false := by
  obtain ⟨x, hx, hid, hf⟩ := mem_select a inc who now hs id h
  have := (fate_change a inc who now x.1 x.2 hf).2.2.2.2.1
  refine ⟨x, hx, hid, ?_⟩
  cases hk : x.2.kept
  · rfl
  · simp_all

/-- To read, snoozed, kept and boxed mail, and contacts' mail in a domain action, are left alone unless ticked (BULK-03). -/
theorem spared_unless_included (a : Action) (inc : Include) (who : Who) (now : Nat) (hs : List (Hit × Marks)) (id : String)
    (h : id ∈ (select a inc who now hs).ids) : ∃ x ∈ hs, x.1.id = id ∧
      (x.2.toread.isSome = true → inc.toread = true) ∧ (x.2.snoozed now = true → inc.snoozed = true) ∧
      (x.2.kept = true → inc.kept = true) ∧ (x.2.boxed = true → inc.boxed = true) ∧
      (x.1.target.isDomain = true → who.knows x.1.sender = true → inc.contacts = true) := by
  obtain ⟨x, hx, hid, hf⟩ := mem_select a inc who now hs id h
  have := fate_change a inc who now x.1 x.2 hf
  exact ⟨x, hx, hid, this.2.2.2.2.2.1, this.2.2.2.2.2.2.1, fun hk => (this.2.2.2.2.1 hk).2, this.2.2.2.2.2.2.2.1, this.2.2.2.2.2.2.2.2⟩

/-- A domain is never offered for a shared provider or the owner's own domains, nor above or under either (BULK-01). -/
theorem never_shared_domain (own : List String) (address : String) (t : Target) (h : offerDomain? own address = some t) :
    ∃ d, t = .domain d ∧ (∀ p ∈ SHARED, within d p = false ∧ within p d = false) ∧
      (∀ o ∈ own, within d (domainIn o) = false ∧ within (domainIn o) d = false) := by
  unfold offerDomain? at h
  dsimp only at h
  split at h
  · rename_i hc
    simp only [Bool.and_eq_true, List.all_eq_true, apart, Bool.not_eq_true'] at hc
    cases h
    exact ⟨_, rfl, fun p hp => hc.1.2 p hp, fun o ho => hc.2 o ho⟩
  · cases h

/-- Unsubscribe is never offered from mail that looks like phishing or off, by its own check or a judge's, or that is in
Junk as phishing (BULK-07). -/
theorem bulk_never_offers_phishing (v : Junk.Verdict) (i : Junk.Input) (stored junk : Option String) (o : Unsubscribe.Offer)
    (h : unsubscribeFor v i stored junk = some o) :
    v ≠ .phishing ∧ v ≠ .off ∧ stored ≠ some "phishing" ∧ stored ≠ some "off" ∧ junk ≠ some "phishing" := by
  unfold unsubscribeFor at h
  split at h
  · cases h
  · rename_i hc
    have hv := Unsubscribe.only_clean_or_spam v i o h
    simp only [Bool.or_eq_true, beq_iff_eq, not_or] at hc
    refine ⟨?_, ?_, hc.1.2, hc.2, hc.1.1⟩ <;> rcases hv with rfl | rfl <;> decide

/-- The parts are the ids in order, none empty and none over `n` (BULK-04). -/
theorem chunks_cover (n : Nat) (hn : 0 < n) (xs : List α) :
    (chunks n xs).flatten = xs ∧ ∀ p ∈ chunks n xs, p ≠ [] ∧ p.length ≤ n := by
  induction xs using chunks.induct n with
  | case1 => simp [chunks]
  | case2 x xs ih =>
    rw [chunks]
    have hm : max n 1 = n := by omega
    refine ⟨by simp only [List.flatten_cons, ih.1, List.take_append_drop], ?_⟩
    intro p hp
    simp only [List.mem_cons] at hp
    rcases hp with rfl | hp
    · simp [hm]; omega
    · exact ih.2 p hp

end Vault.Bulk
