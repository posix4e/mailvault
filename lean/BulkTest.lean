import Vault.Bulk

/-! Everything from a sender, on made-up cards and rows at `.example` names: what is found and what is not, what an
action would change, the domains that may be offered, and the parts. `lake exe bulktest` -/

open Vault Vault.Bulk Lean

def T : Nat := 1797336000000 -- 15 Dec 2026, 12:00 UTC

def cardOf (i : Nat) (name address : String) : Card :=
  { id := s!"c{i}", at' := T + i, people := [(true, wordsOf name, fold address), (false, "owner", "me@home.example")], subject := "a note",
    list := "", files := [], text := "words of the text, news shop example" }

def cardJson (c : Card) : Json :=
  Json.mkObj [("id", Json.str c.id), ("at", toJson c.at'), ("v", toJson 1), ("p", Json.arr (c.people.map fun (f, n, a) => Json.arr #[if f then "f" else "t", n, a]).toArray),
    ("s", c.subject), ("l", c.list), ("f", toJson c.files), ("t", c.text)]

def linesOf (cs : List Card) : ByteArray := ((cs.map fun c => written (cardJson c)) |> "\n".intercalate).toUTF8

def rnd (s : Nat) : Nat := (s * 1103515245 + 12345) % 2147483648

def hit (i : Nat) (sender : String) (t : Target := .ofAddress sender) : Hit := { id := s!"h{i}", sender := fold sender, at' := T + i, target := t }

def main : IO UInt32 := do
  let bad ← IO.mkRef 0
  let check (what : String) (ok : Bool) : IO Unit := do
    IO.println s!"{if ok then "ok  " else "FAIL"} {what}"
    unless ok do bad.modify (· + 1)

  -- who counts as "from" a target
  let folks : List (String × String) :=
    [("Shop News", "news@shop.example"),                -- 0 the address
     ("news@shop.example", "promo@other.example"),       -- 1 its address only as the display name
     ("", "news@shop.example.evil"),                     -- 2 a longer domain that begins the same
     ("", "xnews@shop.example"),                         -- 3 a longer address that ends the same
     ("", "news@mail.shop.example"),                     -- 4 a subdomain
     ("", "news@notshop.example"),                       -- 5 a domain that only ends the same
     ("", "NEWS@Shop.Example"),                          -- 6 the address in capitals
     ("", "news"),                                       -- 7 what stands before the @
     ("Shop", "billing@shop.example"),                   -- 8 another address at the domain
     ("", "news@shop.example@evil.example")]             -- 9 an @ after it
  let cards := folks.zipIdx.map fun ((n, a), i) => cardOf i n a
  let found (ts : List Target) : List String := (cards.filterMap (hitOf? ts)).map (·.id)
  let ids (xs : List Nat) : List String := xs.map (s!"c{·}")
  check "this sender: the address exactly, not a display name, a prefix, a longer address or domain [BULK-01]"
    (found [.ofAddress "News@Shop.example "] == ids [0, 6])
  let some shop := Target.ofDomain? "@shop.example" | return 1
  check "anyone at a domain: the domain and those under it, not one that only ends the same [BULK-01]"
    (found [shop] == ids [0, 3, 4, 6, 8] && Target.ofDomain? "shop" == none && Target.ofDomain? "a@shop.example" == none && Target.ofDomain? ".example" == none)
  check "these lists: each sender's address, any number at once [BULK-01]"
    (found [.ofList "billing@shop.example", .ofList "promo@other.example", .ofList "nobody@else.example"] == ids [1, 8])
  check "a hit keeps its id, the card's sender and arrival, and the target it matched"
    ((cards.filterMap (hitOf? [.ofAddress "x@y.example", shop])).head? == some { id := "c0", sender := "news@shop.example", at' := T, target := shop })

  -- the fast way finds what the exact check does
  let lines := linesOf cards
  let same (ts : List Target) (cs : List Card) : Bool := (scanLines ts (linesOf cs)).toList == cs.filterMap (hitOf? ts)
  check "a piece looked through by needles finds what each card does (needle_keeps_matches) [BULK-01]"
    (same [.ofAddress "news@shop.example"] cards && same [shop] cards && same [.ofList "promo@other.example", .ofAddress "news", shop] cards &&
      (scanLines [.ofAddress "nobody@else.example"] lines).isEmpty)
  -- many senders and many targets made by chance
  let names := #["news", "info", "anna", "maya", "billing", "hello", "n", "ünï"]
  let sites := #["shop.example", "mail.shop.example", "shop.example.net", "news.example", "straße.example", "ab.example", "s.example"]
  let mut r := 7
  let mut many : Array Card := #[]
  for i in [0:3000] do
    r := rnd r
    let a := s!"{names[(r / 65536) % names.size]!}@{sites[(r / 7) % sites.size]!}"
    r := rnd r
    many := many.push (cardOf i (if r % 3 == 0 then a else "someone") a)
  let mut differ := 0
  for k in [0:60] do
    r := rnd r
    let ts := (List.range (1 + k % 12)).map fun j =>
      let x := rnd (r + j)
      if x % 3 == 0 then (Target.ofDomain? sites[(x / 11) % sites.size]!).getD default
      else .ofAddress s!"{names[(x / 65536) % names.size]!}@{sites[(x / 13) % sites.size]!}"
    unless same ts many.toList do differ := differ + 1
  check "and so it does for 60 sets of up to 12 targets over 3,000 cards" (differ == 0)
  -- the runtime filter answers as the proved one does, on every window of random lines
  let alphabet := "news@shop.example.straße-x".toUTF8
  let mut filterDiffers := 0
  for k in [0:200] do
    r := rnd (r + k)
    let ts := (List.range (k % 6)).map fun j =>
      let x := rnd (r + j * 7)
      if x % 3 == 0 then (Target.ofDomain? sites[(x / 11) % sites.size]!).getD default
      else .ofAddress s!"{names[(x / 65536) % names.size]!}@{sites[(x / 13) % sites.size]!}"
    let ns := Needles.of ((if k % 17 == 0 then [[]] else []) ++ ts.map (·.needle))
    let fast := ns.fast
    let mut bytes := ByteArray.empty
    for i in [0:120] do
      r := rnd (r + i)
      bytes := if r % 9 == 0 then bytes ++ ByteArray.mk (ts.headD default).needle.toArray else bytes.push alphabet[(r / 65536) % alphabet.size]!
    let body := bytes
    -- padding that no needle holds, so the proved filter never reads past the end
    let padded := body ++ ByteArray.mk (Array.replicate 64 10)
    for a in [0:body.size + 1:7] do
      for z in [a:body.size + 3:11] do
        if fast.passes padded a.toUSize z.toUSize != ns.passes padded a z then filterDiffers := filterDiffers + 1
  check "the runtime needle filter answers as the proved `Needles.passes` does, on 200 sets over every window [BULK-01]" (filterDiffers == 0)
  let long := (List.range 40000).map fun i => cardOf i "someone" (if i % 1000 == 0 then "news@shop.example" else s!"n{i % 97}@other{i % 13}.example")
  let much := linesOf (long.map fun c => { c with text := " ".intercalate (List.replicate 220 "sometimes words") })
  let ts := (List.range 50).map fun i => Target.ofList s!"list{i}@lists.example"
  let t0 ← IO.monoMsNow
  let n := (scanLines (.ofAddress "news@shop.example" :: ts) much).size
  let t1 ← IO.monoMsNow
  IO.println s!"     {much.size / 1000000} MB of 40,000 messages looked through for 51 senders in {t1 - t0} ms"
  check "all forty are found" (n == 40)

  -- what each action changes
  let who := Who.of ["Me@Home.example"] ["friend@shop.example"]
  let row (i : Nat) (s : String) (m : Marks) (t : Target := .ofAddress s) : Hit × Marks := (hit i s t, m)
  let hs : List (Hit × Marks) :=
    [row 0 "news@shop.example" {},                                           -- Inbox
     row 1 "news@shop.example" { done := some 1 },                           -- done
     row 2 "news@shop.example" { done := some 1, kept := true },             -- done and kept
     row 3 "news@shop.example" { kept := true },                             -- kept, in the Inbox
     row 4 "news@shop.example" { toread := some 1 },
     row 5 "news@shop.example" { snooze := some (T + 99) },
     row 6 "news@shop.example" { snooze := some (T - 99) },                  -- a snooze that has ended: the Inbox
     row 7 "news@shop.example" { boxed := true },
     row 8 "news@shop.example" { junk := some "spam" },
     row 9 "news@shop.example" { folder := "sent" },
     row 10 "news@shop.example" { folder := "sent", returned := true },      -- sent to themself
     row 11 "me@home.example" {},                                            -- the owner's own
     row 12 "news@shop.example" { state := "expired", done := some 1 }]
  let now := T
  let s := select .done {} who now hs
  check "Done: what is not done, apart from those already done and those left alone, counted [BULK-02]"
    (s.ids == ["h0", "h6"] && s.change == 2 && s.already == 3 && s.left.kept == 1 && s.left.toread == 1 && s.left.snoozed == 1 && s.left.boxed == 1 &&
      s.left.junk == 1 && s.left.sent == 2 && s.left.own == 1)
  check "where it is: Inbox, boxed, done, to read, snoozed, kept, expired, never Junk, Sent or the owner's own"
    (s.where' == { inbox := 4, boxed := 1, done := 3, toread := 1, snoozed := 1, kept := 2, expired := 1 } && s.senders == [("news@shop.example", 9)] &&
      s.newest == some (T + 12) && s.oldest == some T)
  let e := select .expire {} who now hs
  check "Expire: what is live and not kept, done or not; what is expired already counts apart [BULK-02]"
    (e.ids == ["h0", "h1", "h6"] && e.already == 1 && e.left.kept == 2)
  let all : Include := { toread := true, snoozed := true, kept := true, boxed := true, contacts := true }
  check "what is ticked in is taken, and kept mail is never expired even when ticked [BULK-03]"
    ((select .done all who now hs).ids == ["h0", "h3", "h4", "h5", "h6", "h7"] && (select .unsubscribeExpire all who now hs).ids == ["h0", "h1", "h4", "h5", "h6", "h7"] &&
      (select .unsubscribeExpire all who now hs).left.kept == 2 && (select .unsubscribeDone {} who now hs).ids == s.ids)
  let b := select .block {} who now hs
  check "Block moves what is live, done or not, and leaves alone what Done does; ticked in, kept mail goes too [BULK-13, BULK-03]"
    (b.ids == ["h0", "h1", "h6"] && b.already == 1 && b.left.junk == 1 && b.left.sent == 2 && b.left.own == 1 && b.left.kept == 2 &&
      (select .block all who now hs).ids == ["h0", "h1", "h2", "h3", "h4", "h5", "h6", "h7"])
  let dom := [row 0 "friend@shop.example" {} shop, row 1 "news@shop.example" {} shop, row 2 "friend@shop.example" {}]
  check "a contact's mail is left alone in a domain action unless ticked, never when it is their address that was chosen [BULK-03]"
    ((select .done {} who now dom).ids == ["h1", "h2"] && (select .done {} who now dom).left.contact == 1 && (select .done { contacts := true } who now dom).ids == ["h0", "h1", "h2"])
  check "nothing found, nothing changed" ((select .expire all who now []).ids == [] && (select .expire all who now []).change == 0)
  let whole := Who.of [] ["@Shop.Example"]
  check "a contact known by their whole domain is left alone in a domain action too [BULK-03]"
    ((select .done {} whole now dom).ids == ["h2"] && whole.knows "news@shop.example" && !whole.knows "news@notshop.example" && !whole.knows "news@mail.shop.example")
  check "in the Inbox is what search's in:inbox says, for unsubscribing to mark done all of it [UNS-03]"
    ((hs.filter fun (_, m) => m.inInbox now).map (·.1.id) == ["h0", "h3", "h4", "h6", "h10", "h11"])
  -- all a search would find, by its cards alone
  let q := parse 0 "from:shop.example"
  check "a search's cards, loose or in a piece, give what it would find by sender, ready to act on [BULK-08]"
    ((Vault.scan q lines).toList.map hitOfCard == (cards.filter (mayBe q)).map hitOfCard && (cards.filter (mayBe q)).length == 6 &&
      (hitOfCard (cards.headD default)) == { id := "c0", sender := "news@shop.example", at' := T, target := .ofAddress "news@shop.example" })

  -- all mail by sender: every card, then the rows say what is Junk, expired, Sent or in the Inbox
  let every := (Vault.scan [] lines).toList.map hitOfCard
  let rowsOf : List (Hit × Marks) := every.zipIdx.map fun (h, i) => (h, (match i with
    | 0 => { done := some T }                       -- news@shop.example, done
    | 6 => {}                                       -- news@shop.example in capitals: the same sender, in the Inbox
    | 1 => { junk := some "spam" }                  -- promo@other.example in Junk
    | 2 => { state := "expired" }                   -- expired
    | 3 => { folder := "sent" }                     -- the owner's own Sent mail
    | 8 => { done := some T }
    | _ => {} : Marks))
  let gs := bySender T (rowsOf ++ [(hit 50 "billing@shop.example", { done := some T }), (hit 51 "news@shop.example", { done := some T })])
  check "every card is found when grouping all mail, and all mail by sender counts each sender's mail, the most first, apart from Junk, expired and Sent, with how many are in the Inbox [BULK-12]"
    (every.length == cards.length && (gs.toList.map fun g => (g.address, g.sent, g.inbox)).take 2 == [("news@shop.example", 3, 1), ("billing@shop.example", 2, 0)]
      && !gs.any (fun g => g.address == "promo@other.example" || g.address == "news@shop.example.evil" || g.address == "xnews@shop.example")
      && (gs.find? (·.address == "news@shop.example")).map (·.newest) == some (T + 51))

  -- all mail by sender at a vault: loose cards; a kept piece whose newest is recent but which reaches back years, as the
  -- importer keeps kept mail apart; pieces of recent mail with Junk, Sent and expired in them; and one of old mail
  let e : Epoch := { number := 1, key := ← CryptoKit.PrivateKey.generate }
  let HOUR := 3600000
  let DAY := 24 * HOUR
  let card (id address : String) (at' : Nat) : Card := { cardOf 0 "" address with id, at' }
  let looseCards := [card "l0" "a@one.example" T, card "l1" "b@two.example" (T - HOUR), card "l2" "a@one.example" (T - 2 * HOUR)]
  let kept := card "k0" "c@three.example" (T - 3 * HOUR) :: (List.range 5).map fun i => card s!"k{i + 1}" "old@years.example" (T - (1000 + i) * DAY)
  let recent := (List.range 8).map fun i => card s!"r{i}" (if i % 2 == 0 then "a@one.example" else "d@four.example") (T - (4 + i) * HOUR)
  let later := (List.range 250).map fun i => card s!"s{i}" "e@five.example" (T - 12 * HOUR - i * 60000)
  let old := (List.range 4).map fun i => card s!"o{i}" "f@six.example" (T - (30 + i) * DAY)
  -- r1 is Junk, r3 the owner's own Sent mail, r5 expired (the vault gives no row for it); l1 is done
  let rowOf (id : String) : Option Json :=
    if id == "r5" then none else
    some (Json.mkObj ([("id", Json.str id), ("state", Json.str "live"), ("folder", Json.str (if id == "r3" then "sent" else "in"))] ++
      (if id == "r1" then [("junk", Json.str "spam")] else []) ++ (if id == "l1" then [("done", toJson T)] else [])))
  let mut sealed : List (String × ByteArray) := []
  for (id, cs) in [("kept", kept), ("recent", recent), ("later", later), ("old", old)] do
    let some o ← sealPiece e id (linesOf cs) | return 1
    sealed := (id, o) :: sealed
  let note (id : String) (cs : List Card) : Json :=
    let ts := cs.map (·.at')
    Json.mkObj [("id", Json.str id), ("low", toJson (ts.foldl min ts.head!)), ("high", toJson (ts.foldl max 0)), ("count", toJson cs.length), ("bytes", toJson 1), ("epoch", toJson 1)]
  let looseJson ← looseCards.mapM fun c => do
    let some b ← e.key.publicKey.seal "MailVault 3".toUTF8 s!"card\n{c.id}\n1".toUTF8 (cardJson c).compress.toUTF8 | return Json.null
    return Json.mkObj [("id", Json.str c.id), ("at", toJson c.at'), ("epoch", toJson 1), ("card", Json.str (toBase64 b))]
  let asked ← IO.mkRef ([] : List String)
  let rowsAsked ← IO.mkRef ([] : List Json)
  let vault : Server := { origin := "https://vault.example", access := #[], http := fun method url _ body => do
    let path := (url.drop "https://vault.example".length).toString
    asked.modify (· ++ [s!"{method} {path}"])
    let answer (j : Json) : IO (Nat × ByteArray) := pure (200, j.compress.toUTF8)
    if path == "/api/index" then
      -- not newest first, as a vault need not keep them
      answer (Json.mkObj [("pieces", Json.arr #[note "old" old, note "later" later, note "kept" kept, note "recent" recent]), ("loose", toJson looseCards.length)])
    else if path == "/api/cards" then answer (Json.mkObj [("cards", Json.arr looseJson.toArray), ("next", Json.null)])
    else if path.startsWith "/api/pieces/" then pure (200, ((sealed.lookup (path.drop "/api/pieces/".length).toString).getD .empty))
    else if path == "/api/rows" then
      let j := ((String.fromUTF8? body).bind (Json.parse · |>.toOption)).getD Json.null
      rowsAsked.modify (· ++ [j])
      let ids := (j.getObjValAs? (List String) "ids").toOption.getD []
      answer (Json.mkObj [("items", Json.arr (ids.filterMap rowOf).toArray)])
    else pure (404, .empty) }
  let me : Session := { credential := "device".toUTF8, ring := [e] }
  let every := looseCards ++ kept ++ recent ++ later ++ old
  let counts (c : Card) : Bool := !["r1", "r3", "r5"].contains c.id
  let newest (n : Nat) : List String := ((every.filter counts).toArray.qsort (·.at' > ·.at')).toList.take n |>.map (·.id)
  let .ok t ← (scanSenders vault me (limit := 10)).run | return 1
  let gotPaths ← asked.get
  let reqs ← rowsAsked.get
  let idsAsked := reqs.flatMap fun j => (j.getObjValAs? (List String) "ids").toOption.getD []
  check "all mail by sender counts the newest that are not Junk, expired or Sent, across loose cards and pieces that overlap in time, so years-old kept mail does not take the place of last week's [BULK-12]"
    (t.done && t.capped && t.counted.toList.map (·.1.id) == newest 10 && newest 10 == ["l0", "l1", "l2", "k0", "r0", "r2", "r4", "r6", "r7", "s0"]
      && (bySender T t.counted.toList).toList.map (fun g => (g.address, g.sent, g.inbox)) == [("a@one.example", 6, 6), ("b@two.example", 1, 0), ("c@three.example", 1, 1), ("d@four.example", 1, 1), ("e@five.example", 1, 1)])
  check "grouping all mail asks only for what can change about each message, 200 at a time, stops asking once nothing older can count, and does not fetch a piece older than all it counted [BULK-12]"
    (reqs.all (fun j => (j.getObjValAs? Bool "marks").toOption == some true && ((j.getObjValAs? (List String) "ids").toOption.getD []).length ≤ 200)
      && idsAsked.length == 3 + 6 + 8 + 200 && !idsAsked.any (·.startsWith "o") && !gotPaths.contains "GET /api/pieces/old"
      && gotPaths.contains "GET /api/pieces/later" && t.looked == 3 + 6 + 8 + 250)
  let .ok whole ← (scanSenders vault me (limit := 1000)).run | return 1
  check "with fewer than the limit, every card is looked at and all that counts is counted, nothing said to be left out [BULK-12]"
    (whole.done && !whole.capped && whole.counted.size == every.length - 3 && whole.looked == every.length && whole.total == every.length)
  asked.set []
  rowsAsked.set []
  let tells ← IO.mkRef 0
  let .ok stopped ← (scanSenders vault me (limit := 10) (told := fun _ => do tells.modify (· + 1); return false)).run | return 1
  check "grouping all mail stops at the next request once it is told to, rows included [BULK-12]"
    (!stopped.done && (← tells.get) == 1 && (← rowsAsked.get).length == 1 && !(← asked.get).any (·.startsWith "GET /api/pieces/"))

  -- a vault of pieces alone, where the rows say only which are Junk
  let piecesVault (pieces : List (String × List Card)) (junk : List String) : IO Server := do
    let mut kept : List (String × ByteArray) := []
    for (id, cs) in pieces do
      let some o ← sealPiece e id (linesOf cs) | throw (IO.userError "sealPiece")
      kept := (id, o) :: kept
    let sealed := kept
    return { origin := "https://vault.example", access := #[], http := fun method url _ body => do
      let path := (url.drop "https://vault.example".length).toString
      let answer (j : Json) : IO (Nat × ByteArray) := pure (200, j.compress.toUTF8)
      if path == "/api/index" then answer (Json.mkObj [("pieces", Json.arr (pieces.map fun (id, cs) => note id cs).toArray), ("loose", toJson 0)])
      else if path.startsWith "/api/pieces/" then pure (200, ((sealed.lookup (path.drop "/api/pieces/".length).toString).getD .empty))
      else if method == "POST" && path == "/api/rows" then
        let j := ((String.fromUTF8? body).bind (Json.parse · |>.toOption)).getD Json.null
        let ids := (j.getObjValAs? (List String) "ids").toOption.getD []
        answer (Json.mkObj [("items", Json.arr (ids.map fun id => Json.mkObj ([("id", Json.str id), ("state", Json.str "live"), ("folder", Json.str "in")] ++
          if junk.contains id then [("junk", Json.str "spam")] else [])).toArray)])
      else pure (404, .empty) }
  -- the newest two count; a later piece holds a Junk message newer than both, and one older than both, which has no
  -- sender or has one
  let newer := [card "n0" "a@one.example" T, card "n1" "b@two.example" (T - HOUR)]
  let nobody : Card := { card "x0" "" (T - 2 * DAY) with people := [(false, "owner", "me@home.example")] }
  let .ok bare ← (scanSenders (← piecesVault [("newer", newer), ("then", [card "j0" "spam@junk.example" (T - 10 * 60000), nobody])] ["j0"]) me (limit := 2)).run | return 1
  let .ok someone ← (scanSenders (← piecesVault [("newer", newer), ("then", [card "j0" "spam@junk.example" (T - 10 * 60000), card "x0" "z@old.example" (T - 2 * DAY)])] ["j0"]) me (limit := 2)).run | return 1
  check "a grouping that reached the limit says mail may have been left out only for a card older than all it counted that could count, not one with no sender, and whenever it says so it counted the limit, so 'From the newest' is true [BULK-12]"
    (bare.done && !bare.capped && bare.counted.toList.map (·.1.id) == ["n0", "n1"]
      && someone.done && someone.capped && someone.counted.toList.map (·.1.id) == ["n0", "n1"]
      && t.capped && t.counted.size == 10 && !whole.capped)

  -- a vault from before `marks` was asked for sends whole rows, envelope and all, and nulls for what is not so
  let slim := Json.mkObj [("seq", toJson 7), ("id", Json.str "r9"), ("state", Json.str "live"), ("folder", Json.str "in"), ("arrived", toJson T),
    ("left", Json.null), ("expires", Json.null), ("done", toJson T), ("snooze", Json.null), ("toread", Json.null), ("junk", Json.null), ("kept", Json.bool false), ("boxed", Json.bool true)]
  let whole := slim.mergeObj (Json.mkObj [("size", toJson 1234), ("addresses", toJson ["a@one.example"]), ("epoch", toJson 1), ("envelope", Json.str "c2VhbGVk"),
    ("gmail", Json.bool true), ("verdict", Json.mkObj [("level", Json.str "spam"), ("how", Json.str "rules"), ("sure", Json.bool false), ("epoch", toJson 1), ("why", Json.str "")])])
  check "a whole row, as a vault from before only marks could be asked for sends, reads as the same marks, so the app works with either vault [BULK-12]"
    (Marks.ofRow? whole == Marks.ofRow? slim && (Marks.ofRow? slim).map (·.2) == some { done := some T, boxed := true }
      && ((Marks.ofRow? whole).map fun (_, k) => (k.inInbox T, k.counts)) == some (false, true))

  -- domains that may be offered
  let own := ["me@home.example", "work.example"]
  check "a domain is offered for a sender's site, never a shared provider or the owner's own, nor above or under either (never_shared_domain) [BULK-01]"
    (offerDomain? own "news@em.shop.example" == Target.ofDomain? "shop.example" && offerDomain? own "Deals@Mail.Shop.Co.UK" == Target.ofDomain? "shop.co.uk" &&
      ["a@gmail.com", "a@googlemail.com", "a@outlook.com", "a@hotmail.com", "a@live.com", "a@yahoo.com", "a@mail.yahoo.com", "a@icloud.com", "a@me.com",
       "a@mac.com", "a@aol.com", "a@proton.me", "a@protonmail.com", "a@gmx.com", "a@fastmail.com", "a@home.example", "a@lists.home.example",
       "a@work.example", "a@example", "a@com", "nobody", ""].all (offerDomain? own · == none))

  -- unsubscribing
  let list : Junk.Input := { sender := ⟨"Shop", "news@shop.example"⟩, headers := [("list-unsubscribe", "<https://shop.example/u/abc123>")] }
  check "unsubscribe is never offered from phishing or off mail, by its own check, a judge's, or Junk (bulk_never_offers_phishing) [BULK-07]"
    ((unsubscribeFor .clean list).isSome && (unsubscribeFor .spam list).isSome && unsubscribeFor .phishing list == none && unsubscribeFor .off list == none &&
      unsubscribeFor .clean list (some "phishing") == none && unsubscribeFor .clean list (some "off") == none &&
      unsubscribeFor .clean list none (some "phishing") == none && (unsubscribeFor .clean list (some "spam") (some "spam")).isSome)

  -- parts
  let sizes (n : Nat) : List Nat := (chunks PART (List.range n)).map (·.length)
  check "1,234 ids go as 500, 500 and 234, in order, and none as an empty part (chunks_cover) [BULK-04]"
    (sizes 1234 == [500, 500, 234] && (chunks PART (List.range 1234)).flatten == List.range 1234 && sizes 0 == [] && sizes 500 == [500] &&
      sizes 501 == [500, 1] && sizes 25000 == List.replicate 50 500 && chunks 2 ["a", "b", "c"] == [["a", "b"], ["c"]])

  let n ← bad.get
  IO.println (if n == 0 then "bulktest: all hold" else s!"bulktest: {n} FAILED")
  return if n == 0 then 0 else 1
