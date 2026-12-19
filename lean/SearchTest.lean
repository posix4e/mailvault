import Vault.Search

/-! Search on made-up cards: what a query means, that the fast way finds the same as the plain one, and pieces sealed and
opened. `lake exe searchtest` -/

open Vault Lean

def T : Nat := 1797336000000 -- 15 Dec 2026, 12:00 UTC
def card : Card :=
  { id := "".pushn '1' 32, at' := T, people := [(true, "maya lindqvist", "maya@nordic-press.example"), (false, "owner", "me+books@mine.example"), (false, "jan novak", "jan@x.example")]
    subject := "proof pages for the autumn catalogue", list := "press lists example", files := ["final proof pdf"], text := "die straße ist gesperrt bring the keys" |> wordsOf }

def cardJson (c : Card) : Json :=
  Json.mkObj ([("id", Json.str c.id), ("at", toJson c.at'), ("v", toJson 1), ("p", Json.arr (c.people.map fun (f, n, a) => Json.arr #[if f then "f" else "t", n, a]).toArray), ("s", c.subject), ("l", c.list),
    ("f", toJson c.files), ("t", c.text)] ++ if c.invite then [("i", Json.bool true)] else [])

def rnd (s : Nat) : Nat := (s * 1103515245 + 12345) % 2147483648
def pick (xs : Array String) (r : Nat) : String := xs[(r / 65536) % xs.size]!

def main : IO UInt32 := do
  let bad ← IO.mkRef 0
  let check (what : String) (ok : Bool) : IO Unit := do
    IO.println s!"{if ok then "ok  " else "FAIL"} {what}"
    unless ok do bad.modify (· + 1)
  let hit (q : String) : Bool := mayBe (parse 0 q) card
  let every (yes no : List String) : Bool := (yes.filter (!hit ·) ++ no.filter hit).isEmpty
  check "words: case, accents and width fall away, and what is no letter parts them"
    (wordsOf "Ünïcödé  ＦＵＬＬ　ｗｉｄｔｈ, Straße—ΟΔΟΣ (한국어) ﬁne②!" == "unicode full width strasse οδοσ 한국어 fine2" && wordsOf " -- " == "")
  check "plain words: all of them, anywhere, three letters being enough to begin one [SRCH-02]"
    (every ["proof maya", "PRÓÓF", "cat", "lindq", "pdf", "gesperrt strasse", "Straße", "nordic", "books", "it ist" |>.replace "it " ""] ["proof anna", "oof", "ca", "ke", "pages2"])
  check "a phrase needs its words together; -word leaves out [SRCH-03]"
    (every ["\"autumn catalogue\"", "“the keys”", "proof -anna", "-\"catalogue autumn\"", "maya@nordic-press.example"] ["\"proof catalogue\"", "\"autumn cat\"", "proof -maya", "-\"autumn catalogue\"", "-proof"])
  check "from: and to: take a name, an address, what stands before the @, or a domain [SRCH-04]"
    (every ["from:maya", "from:lindqvist", "from:maya@nordic-press.example", "from:nordic-press.example", "from:@nordic-press.example", "from:example", "to:jan", "to:x.example", "to:me+books", "from:\"maya lindqvist\"", "-from:jan", "to:OWNER"] ["from:jan", "to:maya", "from:press.example", "to:y.example", "from:aya"])
  check "subject:, list:, has:, and dates with their day in them [SRCH-04]"
    (every ["subject:autumn", "subject:\"proof pages\"", "list:press", "has:attachment", "-has:invite", "before:2026-12-15", "after:2026-12-15", "after:2026", "before:2026-12", "-before:2026-12-14", "after:2026-11 before:2027"] ["subject:maya", "list:autumn", "-has:attachment", "has:invite", "before:2026-12-14", "after:2026-12-16", "after:2027", "before:2025"])
  check "a day is a day here: at 23:30 in New York it is still the 15th" (mayBe (parse (-5 * 3600000) "before:2026-12-15 after:2026-12-15") { card with at' := T + 16 * 3600000 } && !mayBe (parse 0 "before:2026-12-15") { card with at' := T + 16 * 3600000 })
  check "a filter nobody knows is searched for as text [SRCH-05]" (parse 0 "source:gmail" == [{ term := .phrase "source gmail" }] && parse 0 "is:green" == [{ term := .phrase "is green" }] && parse 0 "before:soon" == [{ term := .phrase "before soon" }] && parse 0 "from:" == [{ term := .word "from" }])
  check "days of a calendar" (dayOf 1970 1 1 == some 0 && dayOf 2026 12 15 == some 20802 && dayOf 2000 2 29 == some 11016 && dayOf 2100 2 29 == none && dayOf 2026 13 1 == none && dayOf 2024 12 31 == some 20088)
  -- what only a row says
  let row (more : List (String × Json)) : Json := Json.mkObj ([("state", Json.str "live"), ("folder", "in"), ("arrived", toJson T)] ++ more)
  let found (q : String) (more : List (String × Json)) : Bool := isFound (parse 0 q) T (row more)
  check "Junk is searched only when it is asked for; what has gone never [SRCH-01, SRCH-09]" (found "x" [] && !found "x" [("junk", "spam")] && found "in:junk" [("junk", "spam")] && !found "in:junk" [] && !found "-in:junk" [("junk", "spam")] &&
    !isFound [] T (Json.mkObj [("state", "expired")]) && !isFound [] T (Json.mkObj [("state", "gone")]))
  check "is: and in: [SRCH-04]" (found "is:done" [("done", toJson 5)] && !found "is:done" [("done", Json.null)] && found "-is:done in:inbox" [] && !found "in:inbox" [("done", toJson 5)] && found "in:sent" [("folder", "sent")] && !found "in:inbox" [("folder", "sent")] &&
    found "in:inbox in:sent" [("folder", "sent"), ("returned", true)] && found "is:snoozed" [("snooze", toJson (T + 1))] && found "in:inbox -is:snoozed" [("snooze", toJson (T - 1))] && found "is:kept" [("kept", true)] && found "is:expiring" [("expires", toJson (T + 1000))] &&
    !found "is:expiring" [("expires", Json.null)] && found "in:box" [("boxed", true)] && found "is:toread" [("toread", toJson 1)])

  -- the fast way against the plain one, on cards and queries made by chance
  let ws := #["proof", "pro", "straße", "key", "keys", "anna", "maya", "press", "ab", "한국어", "é", "2026", "x"]
  let mut r := 11
  let mut cards : Array Card := #[]
  let next (r : Nat) (n : Nat) : Nat × String := Id.run do
    let mut (r, out) := (r, "")
    for _ in [0:n] do
      r := rnd r
      out := out ++ pick ws r ++ " "
    return (r, wordsOf out)
  for i in [0:2000] do
    let (r1, s) := next r 2
    let (r2, t) := next r1 ((r1 / 65536) % 12)
    let (r3, n) := next r2 1
    r := r3
    cards := cards.push { id := toString i, at' := T + i, people := [(true, n, s!"{n}@press.example"), (false, "", "me@mine.example")], subject := s, list := "", files := if i % 5 == 0 then [n] else [], text := t, invite := i % 7 == 0 }
  let lines := ((cards.map fun c => written (cardJson c)).toList |> "\n".intercalate).toUTF8
  let mut differ := 0
  for i in [0:300] do
    let (r1, w) := next r 1
    r := rnd r1
    let w2 := pick ws r
    let q := parse 0 (match i % 6 with | 0 => w | 1 => s!"{w} {w2}" | 2 => s!"{w} -{w2}" | 3 => s!"\"{w} {w2}\"" | 4 => s!"from:{w} {w2}" | _ => s!"subject:{w} has:attachment")
    if (scan q lines).map (·.id) != (cards.filter (mayBe q)).map (·.id) then differ := differ + 1
  check "looking through a piece fast finds what looking at each card does [SRCH-10]" (differ == 0)
  -- from: and to: looked for by their address or the words of a name, on senders made to look alike
  let folks : List (String × String) := [("news shop example", "promo@other.example"), ("", "news@shop.example"), ("anna", "news@mail.shop.example"),
    ("maya lindqvist", "maya@nordic-press.example"), ("", "news@shop.example.evil"), ("shop", "billing@shop.example"), ("", "ünï@straße.example")]
  let people := ((folks.zipIdx.map fun ((n, a), i) => { card with id := s!"p{i}", people := [(true, n, fold a), (false, "owner", "me@mine.example")], text := "" }) : List Card)
  let plines := ((people.map fun c => written (cardJson c)) |> "\n".intercalate).toUTF8
  let asked := ["from:news@shop.example", "from:@shop.example", "from:shop.example", "from:news", "from:shop", "from:\"news shop\"", "from:maya", "from:lindq",
    "from:nordic-press.example", "to:me@mine.example", "to:owner", "from:example", "from:ÜNÏ@STRASSE.example", "from:straße.example", "-from:news from:shop", "from:@", "from:\"maya\\x\""]
  check "from: and to: looked for fast find what each card does: names, addresses, domains above [SRCH-10]"
    (asked.all (fun q => (scan (parse 0 q) plines).map (·.id) == (people.filter (mayBe (parse 0 q))).toArray.map (·.id)) &&
      (scan (parse 0 "from:news@shop.example") plines).size == 2 && persons (parse 0 "from:@shop.example") == #[("shop.example".toUTF8, #["shop".toUTF8, "example".toUTF8])])
  let all' := scan (parse 0 "proof") lines
  check "and the cards come out as they went in" (all'.size > 0 && all'.all fun c => cards.contains c)

  -- a piece, sealed here and opened
  let e : Epoch := { number := 2, key := ← CryptoKit.PrivateKey.generate }
  let some o ← sealPiece e "p1" lines | return 1
  check "a piece opens as it was, and not under another name or with a byte changed" (openPiece [e] "p1" o == some lines && openPiece [e] "p2" o == none && openPiece [e] "p1" (o.set! (o.size - 20) (o.get! (o.size - 20) ^^^ 1)) == none && o.size * 2 < lines.size)

  -- how long it takes: forty thousand messages of ordinary length
  let long := ((List.range 40000).map fun i => written (cardJson { card with id := toString i, text := (" ".intercalate (List.replicate 220 "sometimes words")) ++ if i % 1000 == 0 then " needle" else "" }))
  let much := ("\n".intercalate long).toUTF8
  let t0 ← IO.monoMsNow
  let n := (scan (parse 0 "needle") much).size
  let t1 ← IO.monoMsNow
  IO.println s!"     {much.size / 1000000} MB of 40,000 messages looked through in {t1 - t0} ms"
  check "all forty are found" (n == 40)
  let n ← bad.get
  IO.println (if n == 0 then "searchtest: all hold" else s!"searchtest: {n} FAILED")
  return if n == 0 then 0 else 1
