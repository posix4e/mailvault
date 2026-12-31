import Init.Data.ByteSpan

/-! # Links and hosts, as a browser would read them

What the junk check needs of a message's links: where each goes, and what it shows. The HTML is read in one pass over
its bytes with no stack, so its length bounds the work whatever it holds: deep nesting, quotes that never close, a
hundred thousand links (JUNK-02, LST-14). Nothing here fetches or follows anything. -/

namespace Vault.Links

/-! ## Bytes and characters -/

@[inline] def lowerB (b : UInt8) : UInt8 := if 65 ≤ b && b ≤ 90 then b + 32 else b
@[inline] def isSpaceB (b : UInt8) : Bool := b == 32 || b == 9 || b == 10 || b == 13 || b == 12
@[inline] def isLetterB (b : UInt8) : Bool := (97 ≤ b && b ≤ 122) || (65 ≤ b && b ≤ 90)
@[inline] def isAlnumB (b : UInt8) : Bool := isLetterB b || (48 ≤ b && b ≤ 57)

def lowerAscii (c : Char) : Char := if 'A' ≤ c && c ≤ 'Z' then Char.ofNat (c.toNat + 32) else c
def lower (s : String) : String := s.map lowerAscii
def trim (s : String) : String := String.ofList ((s.toList.dropWhile (·.toNat ≤ 32)).reverse.dropWhile (·.toNat ≤ 32)).reverse

@[inline] private def byteAt (s : @& ByteArray) (i : USize) : UInt8 :=
  if h : i < s.usize then
    s.uget i (Nat.lt_of_lt_of_le (USize.lt_iff_toNat_lt.mp h) (ByteSpan.usize_toNat_le_size s))
  else 0

/-- Whether `lit`, lowercase ASCII, stands at `i` in either case. -/
@[inline] def matchCI (s : @& ByteArray) (i : USize) (lit : @& ByteArray) (limit : USize := s.usize) : Bool := Id.run do
  let n := if limit < s.usize then limit else s.usize
  let litSz := lit.usize
  if litSz > n || i > n - litSz then return false
  let mut k : USize := 0
  while k < litSz do
    if lowerB (byteAt s (i + k)) != byteAt lit k then return false
    k := k + 1
  return true

/-- Where `lit` next stands from `i`, in either case; the end when nowhere. -/
def findCI (s : @& ByteArray) (i : USize) (lit : @& ByteArray) (limit : USize := s.usize) : USize := Id.run do
  let n := if limit < s.usize then limit else s.usize
  let litSz := lit.usize
  if litSz == 0 then return i
  if litSz > n || i > n - litSz then return n
  let last := n - litSz
  let c := byteAt lit 0
  let mut j : USize := i
  while j ≤ last do
    if lowerB (byteAt s j) == c && matchCI s j lit n then return j
    if j == last then break
    j := j + 1
  return n

/-- Where byte `b` next stands from `i`; the end when nowhere. -/
def findB (s : @& ByteArray) (i : USize) (b : UInt8) (limit : USize := s.usize) : USize := Id.run do
  let n := if limit < s.usize then limit else s.usize
  let mut j : USize := i
  while j < n do
    if byteAt s j == b then return j
    j := j + 1
  return n

@[inline] def slice (s : @& ByteArray) (a z : USize) : String :=
  if a < z then (ByteSpan.fromUTF8? s (ByteSpan.ofOffLen s a (z - a))).getD "" else ""
def lowerSlice (s : @& ByteArray) (a z : USize) : String := lower (slice s a z)

/-- `&amp;`, `&#38;`, `&#x26;` and the few named ones mail uses, decoded; an entity it does not know stays as written. -/
def decodeEntities (s : String) : String := Id.run do
  if !s.contains '&' then return s
  let cs := s.toList.toArray
  let mut out := ""
  let mut i := 0
  while i < cs.size do
    let c := cs[i]!
    if c != '&' then
      out := out.push c
      i := i + 1
      continue
    let mut stop : Option Nat := none
    for k in [0:12] do
      if cs[i + 1 + k]? == some ';' then
        stop := some k
        break
    match stop with
    | none =>
      out := out.push c
      i := i + 1
    | some k =>
      let name := String.ofList (cs.extract (i + 1) (i + 1 + k)).toList
      let num (digits : List Char) (base : Nat) : Option Char :=
        if digits.isEmpty || digits.length > 7 then none else
        let v := digits.foldl (fun (acc : Option Nat) d =>
          acc.bind fun a =>
            let dv := if '0' ≤ d && d ≤ '9' then some (d.toNat - 48)
              else if base == 16 && 'a' ≤ lowerAscii d && lowerAscii d ≤ 'f' then some ((lowerAscii d).toNat - 87) else none
            dv.map (a * base + ·)) (some 0)
        v.bind fun n => if n == 0 || n > 0x10FFFF || (0xD800 ≤ n && n ≤ 0xDFFF) then none else some (Char.ofNat n)
      let decoded : Option Char := match name.toList with
        | '#' :: 'x' :: ds | '#' :: 'X' :: ds => num ds 16
        | '#' :: ds => num ds 10
        | _ => match lower name with
          | "amp" => some '&' | "lt" => some '<' | "gt" => some '>' | "quot" => some '"' | "apos" => some '\''
          | "nbsp" => some ' ' | _ => none
      match decoded with
      | some d =>
        out := out.push d
        i := i + k + 2
      | none =>
        out := out.push c
        i := i + 1
  return out

/-- Runs of space as one space, none at either end. -/
def squeeze (s : String) : String :=
  let t := String.ofList (s.toList.map fun c => if c.toNat ≤ 32 || c.toNat == 0xA0 then ' ' else c)
  " ".intercalate ((t.splitOn " ").filter (!·.isEmpty))

/-! ## The HTML, in one pass -/

structure Link where
  href : String
  /-- The words it shows: empty for an address written out in the text, a picture, a form. -/
  shows : String := ""
  form : Bool := false
  deriving Repr, Inhabited, BEq

structure Scan where
  links : Array Link := #[]
  /-- Links past `LINKS_MAX`, counted and not read. -/
  more : Nat := 0
  forms : Nat := 0
  /-- A password field, which no honest message needs. -/
  password : Bool := false
  /-- A quote, tag or comment that never closes, or an address too long to read: the rest is not what a reader sees. -/
  broken : Bool := false
  deriving Inhabited

/-- What an attribute's value may be before it is not read: a tracking address is long, a page hidden in one longer. -/
def VALUE_MAX : Nat := 8192
/-- How much of a link's words are kept: enough to see a host in them. -/
def SHOWS_MAX : Nat := 512
/-- How many links are read. An ordinary newsletter has a few hundred; past this the check says it is not complete. -/
def LINKS_MAX : Nat := 10000

private def COMMENT : ByteArray := "<!--".toUTF8
private def COMMENT_END : ByteArray := "-->".toUTF8
private def A : ByteArray := "a".toUTF8
private def AREA : ByteArray := "area".toUTF8
private def FORM : ByteArray := "form".toUTF8
private def INPUT : ByteArray := "input".toUTF8
private def HREF : ByteArray := "href".toUTF8
private def ACTION : ByteArray := "action".toUTF8
private def TYPE : ByteArray := "type".toUTF8
/-- What is inside these is not shown as words, and is not markup to read. -/
private def RAW_TAGS : Array (ByteArray × ByteArray) :=
  #["script", "style", "textarea", "title"].map fun t => (t.toUTF8, ("</" ++ t).toUTF8)

/-- Whether the bytes from `a` to `z` are `lit`, lowercase ASCII, in either case. -/
@[inline] def isWord (s : @& ByteArray) (a z : USize) (lit : @& ByteArray) (limit : USize := s.usize) : Bool :=
  a ≤ z && z - a == lit.usize && matchCI s a lit limit

private theorem array_usize_toNat_le_size (xs : Array α) : (xs.usize).toNat ≤ xs.size := by
  simp only [Array.usize, Nat.toUSize_eq, USize.toNat_ofNat']
  exact Nat.mod_le xs.size USize.size

@[inline] private def rawEnd? (s : @& ByteArray) (a z limit : USize) : Option ByteArray := Id.run do
  let n := RAW_TAGS.usize
  let mut k : USize := 0
  while h : k < n do
    let (openTag, closeTag) := RAW_TAGS.uget k (Nat.lt_of_lt_of_le (USize.lt_iff_toNat_lt.mp h) (array_usize_toNat_le_size RAW_TAGS))
    if isWord s a z openTag limit then return some closeTag
    k := k + 1
  return none

/-- The three attributes a check needs of a tag. -/
structure Attrs where
  href : Option String := none
  action : Option String := none
  type : Option String := none
  deriving Inhabited

/-- Where a tag's attributes end, and those a check needs. A quote that never closes runs to the end, as a browser
reads it, and so does a tag. -/
def attributes (s : @& ByteArray) (start : USize) (keep : Bool := true) (limit : USize := s.usize) : USize × Attrs × Bool := Id.run do
  let n := if limit < s.usize then limit else s.usize
  let maxVal := VALUE_MAX.toUSize
  let mut j : USize := start
  let mut found : Attrs := {}
  let mut broken := false
  while j < n do
    let b := byteAt s j
    if isSpaceB b || b == 47 then
      j := j + 1
      continue
    if b == 62 then return (j + 1, found, broken)
    let a := j
    while j < n && !(let c := byteAt s j; isSpaceB c || c == 61 || c == 62 || c == 47) do j := j + 1
    if j == a then j := j + 1
    let z := j
    while j < n && isSpaceB (byteAt s j) do j := j + 1
    if j < n && byteAt s j == 61 then
      j := j + 1
      while j < n && isSpaceB (byteAt s j) do j := j + 1
      let mut v0 := j
      let mut v1 := j
      if j < n && (byteAt s j == 34 || byteAt s j == 39) then
        let close := findB s (j + 1) (byteAt s j) n
        if close == n then broken := true
        v0 := j + 1
        v1 := close
        j := if close < n then close + 1 else n
      else
        while j < n && !(let c := byteAt s j; isSpaceB c || c == 62) do j := j + 1
        v1 := j
      let isHref := isWord s a z HREF n
      let isAction := !isHref && isWord s a z ACTION n
      let isType := !isHref && !isAction && isWord s a z TYPE n
      let wanted := isHref || isAction || isType
      if wanted && v1 - v0 > maxVal then broken := true
      else if wanted then
        -- past the links read, an address is only counted
        let v := if keep || isType then decodeEntities (slice s v0 v1) else ""
        if isHref then found := { found with href := found.href <|> some v }
        else if isAction then found := { found with action := found.action <|> some v }
        else found := { found with type := found.type <|> some v }
  return (n, found, true)

/-- Where a tag's name that starts at `i` ends. -/
def nameEnd (s : @& ByteArray) (i : USize) (limit : USize := s.usize) : USize := Id.run do
  let n := if limit < s.usize then limit else s.usize
  let mut j : USize := i
  while j < n && isAlnumB (byteAt s j) do j := j + 1
  return j

private def shown (bytes : ByteArray) : String := squeeze (decodeEntities ((String.fromUTF8? bytes).getD ""))

/-- A link, its words worked out only while there is room for it. -/
def Scan.add (out : Scan) (href : String) (words : Unit → String := fun _ => "") (form := false) : Scan :=
  if out.links.size < LINKS_MAX then { out with links := out.links.push { href, shows := words (), form } } else { out with more := out.more + 1 }

/-- Every link in the HTML, with the words it shows; forms, and whether one asks for a password. -/
def scan (s : @& ByteArray) (limit : USize := s.usize) : Scan := Id.run do
  let n := if limit < s.usize then limit else s.usize
  let mut out : Scan := {}
  -- the anchor being read, and its words so far
  let mut href : Option String := none
  let mut words := ByteArray.empty
  let mut i : USize := 0
  while i < n do
    let b := byteAt s i
    if b != 60 then
      -- kept to a whole character, so the words are still text
      if href.isSome && (words.size < SHOWS_MAX || (b &&& 0xC0) == 0x80) then words := words.push b
      i := i + 1
      continue
    if matchCI s i COMMENT n then
      let e := findCI s (i + 4) COMMENT_END n
      if e == n then
        out := { out with broken := true }
        i := n
      else
        i := e + 3
      continue
    let next := if i + 1 < n then byteAt s (i + 1) else 0
    if next == 33 || next == 63 then
      let close := findB s i 62 n
      i := if close < n then close + 1 else n
      continue
    if next == 47 then
      let j := nameEnd s (i + 2) n
      if isWord s (i + 2) j A n then
        if let some h := href then out := out.add h fun _ => shown words
        href := none
        words := ByteArray.empty
      let close := findB s j 62 n
      i := if close < n then close + 1 else n
      continue
    if !isLetterB next then
      if href.isSome && words.size < SHOWS_MAX then words := words.push b
      i := i + 1
      continue
    let j := nameEnd s (i + 1) n
    let (after, attrs, broken) := attributes s j (out.links.size < LINKS_MAX) n
    if broken then out := { out with broken := true }
    if isWord s (i + 1) j A n then
      if let some h := href then out := out.add h fun _ => shown words
      href := attrs.href
      words := ByteArray.empty
    else if isWord s (i + 1) j AREA n then
      if let some h := attrs.href then out := out.add h
    else if isWord s (i + 1) j FORM n then
      out := { out with forms := out.forms + 1 }
      if let some h := attrs.action then out := out.add h (form := true)
    else if isWord s (i + 1) j INPUT n then
      if attrs.type.map lower == some "password" then out := { out with password := true }
    else if let some closeTag := rawEnd? s (i + 1) j n then
      i := findCI s after closeTag n
      continue
    i := after
  if let some h := href then out := out.add h fun _ => shown words
  return out

private def HTTP : ByteArray := "http://".toUTF8
private def HTTPS : ByteArray := "https://".toUTF8

/-- Web addresses written out in a text, each showing only itself. -/
def bare (s : @& ByteArray) (limit : USize := s.usize) : Array Link := Id.run do
  let n := if limit < s.usize then limit else s.usize
  let maxVal := VALUE_MAX.toUSize
  let mut out := #[]
  let mut i : USize := 0
  while i < n do
    let start : USize := if matchCI s i HTTPS n then i + 8 else if matchCI s i HTTP n then i + 7 else 0
    if start == 0 || (i > 0 && isAlnumB (byteAt s (i - 1))) then
      i := i + 1
      continue
    let mut j : USize := start
    while j < n && !(let c := byteAt s j; c ≤ 32 || c == 60 || c == 62 || c == 34 || c == 39 || c == 41 || c == 93) do j := j + 1
    while j > start && (let c := byteAt s (j - 1); c == 46 || c == 44 || c == 59 || c == 58 || c == 33 || c == 63) do
      j := j - 1
    if j > start && j - i ≤ maxVal && out.size < LINKS_MAX then out := out.push { href := slice s i j }
    i := if i + 1 > j then i + 1 else j
  return out

/-! ## Where an address goes -/

inductive Dest where
  /-- A page: its scheme, anything written before an `@`, and the host. -/
  | web (scheme userinfo host : String)
  /-- Something that runs or opens a file, not a page: `javascript:`, `data:`, `file:`. -/
  | code (scheme : String)
  /-- Mail, a phone number, a place in the same message: not followed by anyone. -/
  | other
  /-- A page whose host cannot be read. -/
  | unreadable
  deriving Repr, BEq, Inhabited

private def hexVal (c : Char) : Option Nat :=
  if '0' ≤ c && c ≤ '9' then some (c.toNat - 48)
  else if 'a' ≤ lowerAscii c && lowerAscii c ≤ 'f' then some ((lowerAscii c).toNat - 87) else none

/-- `%41` as `A`, as a browser reads a host; nothing when a `%` is not followed by two hex digits or the result is not text. -/
def percentDecode (s : String) : Option String := Id.run do
  let cs := s.toList.toArray
  let mut bytes := ByteArray.empty
  let mut i := 0
  while i < cs.size do
    if cs[i]! == '%' then
      match (cs[i + 1]?.bind hexVal, cs[i + 2]?.bind hexVal) with
      | (some a, some b) =>
        bytes := bytes.push (UInt8.ofNat (a * 16 + b))
        i := i + 3
      | _ => return none
    else
      bytes := bytes ++ (String.singleton cs[i]!).toUTF8
      i := i + 1
  return String.fromUTF8? bytes

/-- Dots a browser reads as dots in a host. -/
private def dot (c : Char) : Char := if c.toNat == 0x3002 || c.toNat == 0xFF0E || c.toNat == 0xFF61 then '.' else c

def hostChar (c : Char) : Bool :=
  ('a' ≤ c && c ≤ 'z') || ('0' ≤ c && c ≤ '9') || c == '-' || c == '.' || c == '_' || c.toNat ≥ 0x80

/-- Where an address goes, as a browser reads it: tabs and line breaks inside are dropped, a backslash is a slash,
`%xx` in the host is decoded, and what stands before the last `@` is not the host. -/
def dest (href : String) : Dest := Id.run do
  let cs : Array Char := href.foldl (fun a c => if c == '\t' || c == '\n' || c == '\r' then a else a.push c) #[]
  let n := cs.size
  let mut i := 0
  while i < n && cs[i]!.toNat ≤ 32 do i := i + 1
  let s0 := i
  while i < n && (cs[i]!.isAlphanum || cs[i]! == '+' || cs[i]! == '-' || cs[i]! == '.') do i := i + 1
  if i == s0 || i ≥ n || cs[i]! != ':' || !cs[s0]!.isAlpha then return .other
  let sch := String.ofList ((cs.extract s0 i).toList.map lowerAscii)
  if sch == "javascript" || sch == "vbscript" || sch == "data" || sch == "file" then return .code sch
  if sch != "http" && sch != "https" then return .other
  i := i + 1
  while i < n && (cs[i]! == '/' || cs[i]! == '\\') do i := i + 1
  let a := i
  while i < n && !(cs[i]! == '/' || cs[i]! == '\\' || cs[i]! == '?' || cs[i]! == '#' || cs[i]!.toNat ≤ 32) do i := i + 1
  let z := i
  -- the host is what follows the last `@`
  let mut h0 := a
  for k in [a:z] do
    if cs[k]! == '@' then h0 := k + 1
  let userinfo := if h0 == a then "" else String.ofList (cs.extract a (h0 - 1)).toList
  if h0 < z && cs[h0]! == '[' then
    let mut e := h0
    while e < z && cs[e]! != ']' do e := e + 1
    return .web sch userinfo (String.ofList ((cs.extract h0 e).toList.map lowerAscii ++ [']']))
  let mut e := h0
  while e < z && cs[e]! != ':' do e := e + 1
  let raw := String.ofList (cs.extract h0 e).toList
  match if raw.contains '%' then percentDecode raw else some raw with
  | none => return .unreadable
  | some h =>
    let host := h.map (lowerAscii ∘ dot)
    let host := if host.endsWith "." then String.ofList (host.toList.reverse.dropWhile (· == '.')).reverse else host
    if host.isEmpty || !host.all hostChar || host.startsWith "." then return .unreadable
    return .web sch userinfo host

/-- The host a person should be shown before a link opens (LST-11), or nothing for what is not a page. -/
def hostOf (href : String) : Option String :=
  match dest href with
  | .web _ _ h => some h
  | _ => none

/-! ## Names of sites -/

def labels (host : String) : List String := (host.splitOn ".").filter (!·.isEmpty)

/-- A label a browser reads as a number: digits, or `0x` and hex digits. -/
def numeric (l : String) : Bool :=
  match l.toList with
  | '0' :: 'x' :: ds => ds.all fun c => (hexVal c).isSome
  | ds => !ds.isEmpty && ds.all Char.isDigit

/-- A bare address in place of a name: `[::1]`, `198.51.100.7`, or any host whose last label is a number, which a
browser reads as an address (`3325256711`, `0xc6.0x33.0x64.0x07`). -/
def isIp (host : String) : Bool := host.startsWith "[" || numeric ((labels host).getLastD "")

/-- Second-level labels under a two-letter country code that are not a name of their own: example.co.uk. -/
def SECOND_LEVEL : List String := ["co", "com", "net", "org", "ac", "gov", "edu", "ne", "or", "go", "gv", "ltd", "plc", "me"]

/-- The name a host is registered under, near enough: the last two labels, or three under a country's second level.
No public suffix list, so every device agrees without one. -/
def siteOf (host : String) : String :=
  let ls := labels (lower host)
  if host.startsWith "[" || numeric (ls.getLastD "") || ls.length ≤ 2 then ".".intercalate ls else
  let tld := ls.getLastD ""
  let n := if tld.length == 2 && SECOND_LEVEL.contains (ls.dropLast.getLastD "") then 3 else 2
  ".".intercalate (ls.drop (ls.length - n))

/-- `host` is `domain` or under it. -/
def within (host domain : String) : Bool :=
  let h := lower host
  let d := lower domain
  !d.isEmpty && (h == d || h.endsWith ("." ++ d))

/-- What follows the last `@`, lowercase, without a trailing dot. -/
def domainOf (address : String) : String :=
  let cs := address.toList
  let cut := cs.length - (cs.reverse.takeWhile (· != '@')).length
  if cut == 0 then "" else String.ofList (((cs.drop cut).map lowerAscii).reverse.dropWhile (fun c => c == '.' || c == '>' || c == ' ')).reverse

/-! ## Punycode and scripts -/

/-- A label written in punycode (RFC 3492), as the characters it stands for; nothing when it does not decode. -/
def punyDecode (label : String) : Option (List Nat) := Id.run do
  let cs := label.toList
  if cs.length > 63 then return none
  let digit (c : Char) : Option Nat :=
    let c := lowerAscii c
    if 'a' ≤ c && c ≤ 'z' then some (c.toNat - 97) else if '0' ≤ c && c ≤ '9' then some (c.toNat - 22) else none
  let adapt (delta numpoints : Nat) (first : Bool) : Nat := Id.run do
    let mut d := if first then delta / 700 else delta / 2
    d := d + d / numpoints
    let mut k := 0
    for _ in [0:16] do
      if d ≤ 455 then break
      d := d / 35
      k := k + 36
    return k + 36 * d / (d + 38)
  let dash := cs.length - (cs.reverse.takeWhile (· != '-')).length
  let basic := if dash == 0 then [] else cs.take (dash - 1)
  if !basic.all (·.toNat < 128) then return none
  let mut out : Array Nat := (basic.map Char.toNat).toArray
  let input := (cs.drop dash).toArray
  let mut idx := 0
  let mut n := 128
  let mut i := 0
  let mut bias := 72
  for _ in [0:64] do
    if idx ≥ input.size then break
    let oldi := i
    let mut w := 1
    let mut k := 36
    let mut done := false
    for _ in [0:16] do
      let some d := input[idx]?.bind digit | return none
      idx := idx + 1
      i := i + d * w
      let t := if k ≤ bias then 1 else if k ≥ bias + 26 then 26 else k - bias
      if d < t then
        done := true
        break
      w := w * (36 - t)
      k := k + 36
    if !done || i > 0x10FFFF * 64 then return none
    bias := adapt (i - oldi) (out.size + 1) (oldi == 0)
    n := n + i / (out.size + 1)
    i := i % (out.size + 1)
    if n > 0x10FFFF || (0xD800 ≤ n && n ≤ 0xDFFF) then return none
    out := (out.extract 0 i).push n ++ out.extract i out.size
    i := i + 1
  if idx < input.size then return none
  return some out.toList

inductive Script where
  | common | latin | greek | cyrillic | armenian | other
  deriving DecidableEq, Repr

def scriptOf (c : Nat) : Script :=
  if (48 ≤ c && c ≤ 57) || c == 45 || c == 95 then .common
  else if (97 ≤ c && c ≤ 122) || (0xC0 ≤ c && c ≤ 0x24F && c != 0xD7 && c != 0xF7) || (0x1E00 ≤ c && c ≤ 0x1EFF) then .latin
  else if 0x370 ≤ c && c ≤ 0x3FF then .greek
  else if 0x400 ≤ c && c ≤ 0x52F then .cyrillic
  else if 0x530 ≤ c && c ≤ 0x58F then .armenian
  else .other

/-- Cyrillic and Greek letters that look like Latin ones in a lowercase name: а е о р с у х і ј ѕ һ ԁ ӏ к ԛ ԝ, ο α ν ι κ ρ υ. -/
def LOOKS_LATIN : List Nat :=
  [0x430, 0x435, 0x43E, 0x440, 0x441, 0x443, 0x445, 0x456, 0x458, 0x455, 0x4BB, 0x501, 0x4CF, 0x43A, 0x51B, 0x51D,
   0x3BF, 0x3B1, 0x3BD, 0x3B9, 0x3BA, 0x3C1, 0x3C5]

/-- A label's characters, punycode decoded; nothing when it does not decode. -/
def chars (label : String) : Option (List Nat) :=
  if (lower label).startsWith "xn--" then punyDecode (String.ofList (label.toList.drop 4)) else some (label.toList.map Char.toNat)

/-- Whether a host is written to look like another: Latin mixed with Greek, Cyrillic or Armenian in one label, or a
label wholly of letters that look Latin under a Latin top-level name. A name all in one script is not, so an
honest name in another language passes. `none`: a label does not decode. -/
def lookalike (host : String) : Option Bool := do
  -- most names are plain ASCII, and cannot be
  if !host.any (fun c : Char => c.toNat ≥ 128) && ((lower host).splitOn "xn--").length == 1 then return false
  let ls := labels host
  let tldLatin := ((ls.getLastD "").toList.all (·.toNat < 128)) && !((lower (ls.getLastD "")).startsWith "xn--")
  let decoded ← ls.mapM chars
  return decoded.any fun cs =>
    let ss := (cs.map scriptOf).filter (· != .common) |>.eraseDups
    let foreign := ss.filter fun s => s == .greek || s == .cyrillic || s == .armenian
    (ss.contains .latin && !foreign.isEmpty) || foreign.length > 1
      || (tldLatin && !cs.isEmpty && cs.any (scriptOf · != .common) && cs.all fun c => scriptOf c == .common || LOOKS_LATIN.contains c)

end Vault.Links
