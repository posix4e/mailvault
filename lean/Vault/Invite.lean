/-! # Invitations: reading a calendar part, its versions, and the answer

The server keeps an invitation's calendar part whole and sealed (src/derive); the device reads it here, so a better reader
never needs a new import. RFC 5545 is the format, RFC 5546 says what REQUEST, REPLY and CANCEL mean.

Nothing here asks the system. A time in a zone that only the device knows comes back as a question (`ZoneAsk`) for the
app to put to the shell. Reading never fails as a whole: what cannot be read is left out and said (CAL-06). -/

namespace Vault.Invite

/-! ## Limits: hostile input is cut, never followed -/

def MAX_BYTES : Nat := 5 * 1024 * 1024
def MAX_LINES : Nat := 100000
/-- After unfolding. A longer line keeps its beginning. -/
def MAX_LINE : Nat := 128 * 1024
/-- VCALENDAR, VEVENT, VALARM and one more: deeper components are skipped, with all they hold. -/
def MAX_DEPTH : Nat := 4
def MAX_EVENTS : Nat := 500
def MAX_GUESTS : Nat := 500
def MAX_PROPS : Nat := 10000
def MAX_KIDS : Nat := 1000
def MAX_DATES : Nat := 1000
def MAX_TEXT : Nat := 1000
def MAX_DESCRIPTION : Nat := 16000
def MAX_LINKS : Nat := 10

def SECOND : Int := 1000
def MINUTE : Int := 60000
def HOUR : Int := 3600000
def DAY : Int := 86400000

/-! ## Small text helpers, so that nothing here depends on how `String` slices -/

def trim (s : String) : String := s.trimAscii.toString
def upper (s : String) : String := s.toUpper
def lower (s : String) : String := s.toLower
def dropChars (n : Nat) (s : String) : String := String.ofList (s.toList.drop n)
def takeChars (n : Nat) (s : String) : String := String.ofList (s.toList.take n)

def startsWithCI (s pre : String) : Bool := (lower s).startsWith (lower pre)

/-- Text for a screen: no control characters but line breaks and tabs, and at most `n` letters. -/
def clip (n : Nat) (s : String) : String :=
  let cs := s.toList.filter fun c => c == '\n' || c == '\t' || (c.toNat ≥ 32 && c.toNat != 127)
  if cs.length ≤ n then String.ofList cs else String.ofList (cs.take n) ++ "…"

def splitOn (sep : Char) (s : String) : List String := s.splitOn (String.singleton sep)

/-! ## Bytes into lines -/

/-- UTF-8 if it is, else Latin-1, so a part in another charset still reads letter for letter instead of failing. -/
def decode (b : ByteArray) : String :=
  match String.fromUTF8? b with
  | some s => s
  | none => String.ofList (b.toList.map fun x => Char.ofNat x.toNat)

/-- The lines after unfolding (RFC 5545 3.1). A break is CRLF, LF or CR; one followed by a space or a tab joins two
lines. Lines are joined as bytes, because a folder may cut a letter of UTF-8 in two. Also says whether it stopped
early. -/
def lines (b : ByteArray) : Array ByteArray × Bool := Id.run do
  let n := min b.size MAX_BYTES
  let mut out : Array ByteArray := #[]
  let mut cur := ByteArray.empty
  let mut i := 0
  let mut cut : Bool := b.size > MAX_BYTES
  while i < n do
    let c := b[i]!
    if c == 13 || c == 10 then
      let j := if c == 13 && i + 1 < n && b[i + 1]! == 10 then i + 2 else i + 1
      if j < n && (b[j]! == 32 || b[j]! == 9) then
        i := j + 1
      else
        if cur.size > 0 then
          if out.size ≥ MAX_LINES then
            cut := true
            break
          out := out.push cur
        cur := ByteArray.empty
        i := j
    else
      if cur.size < MAX_LINE then cur := cur.push c
      i := i + 1
  if cur.size > 0 then
    if out.size ≥ MAX_LINES then cut := true else out := out.push cur
  return (out, cut)

/-! ## Content lines -/

/-- One content line: `NAME;PARAM=value;PARAM="quoted:value":VALUE`. The value stays as written, escapes and all, so
it can be copied into an answer unchanged; `text` reads it. -/
structure Line where
  name : String
  params : Array (String × String)
  value : String
  deriving Repr, Inhabited, BEq

def Line.param (p : Line) (k : String) : String := ((p.params.find? (·.1 == k)).map (·.2)).getD ""

/-- RFC 6868: a quote, a line break or a caret inside a parameter. -/
def caret (s : String) : String := Id.run do
  let mut out := ""
  let mut hat := false
  for c in s.toList do
    if hat then
      out := match c with | 'n' => out.push '\n' | '\'' => out.push '"' | '^' => out.push '^' | c => (out.push '^').push c
      hat := false
    else if c == '^' then hat := true
    else out := out.push c
  return if hat then out.push '^' else out

def nameChar (c : Char) : Bool := c.isAlphanum || c == '-'

/-- `none` for a line that is not one: no colon outside quotes, or a name that is not a name. -/
def parseLine (s : String) : Option Line := Id.run do
  let cs := s.toList.toArray
  let n := cs.size
  let mut i := 0
  let mut name := ""
  while i < n && cs[i]! != ';' && cs[i]! != ':' do
    name := name.push cs[i]!
    i := i + 1
  name := upper (trim name)
  if name.isEmpty || !name.toList.all nameChar then return none
  let mut params : Array (String × String) := #[]
  while i < n && cs[i]! == ';' do
    i := i + 1
    let mut pn := ""
    while i < n && cs[i]! != '=' && cs[i]! != ';' && cs[i]! != ':' do
      pn := pn.push cs[i]!
      i := i + 1
    let mut pv := ""
    if i < n && cs[i]! == '=' then
      i := i + 1
      let mut quoted := false
      while i < n && (quoted || (cs[i]! != ';' && cs[i]! != ':')) do
        if cs[i]! == '"' then quoted := !quoted else pv := pv.push cs[i]!
        i := i + 1
    if params.size < 50 then params := params.push (upper (trim pn), caret pv)
  if i ≥ n || cs[i]! != ':' then return none
  return some { name, params, value := String.ofList (cs.extract (i + 1) n).toList }

/-- TEXT as written (RFC 5545 3.3.11): `\n`, `\,`, `\;` and `\\`. -/
def unescape (s : String) : String := Id.run do
  let mut out := ""
  let mut esc := false
  for c in s.toList do
    if esc then
      out := out.push (if c == 'n' || c == 'N' then '\n' else c)
      esc := false
    else if c == '\\' then esc := true
    else out := out.push c
  return if esc then out.push '\\' else out

def Line.text (p : Line) : String := unescape p.value

/-! ## Components -/

structure Comp where
  name : String
  props : Array Line
  kids : Array Comp
  /-- It had its END. One that did not is read all the same. -/
  closed : Bool

instance : Inhabited Comp := ⟨⟨"", #[], #[], true⟩⟩

def Comp.get? (c : Comp) (k : String) : Option Line := c.props.find? (·.name == k)
def Comp.all (c : Comp) (k : String) : Array Line := c.props.filter (·.name == k)
def Comp.text (c : Comp) (k : String) : String := ((c.get? k).map (·.text)).getD ""

structure Tree where
  root : Comp
  cut : Bool
  /-- Lines that were not content lines, ENDs of nothing, components too deep or unclosed. -/
  odd : Nat

/-- The components, by a stack: an END closes down to its BEGIN, an END of nothing is passed over, and what is still
open at the end is closed there. -/
def tree (b : ByteArray) : Tree := Id.run do
  let (ls, cut) := lines b
  let mut stack : Array Comp := #[⟨"", #[], #[], true⟩]
  let mut deep := 0
  let mut odd := 0
  for l in ls do
    match parseLine (decode l) with
    | none => odd := odd + 1
    | some p =>
      if p.name == "BEGIN" then
        if deep > 0 || stack.size > MAX_DEPTH then
          deep := deep + 1
          odd := odd + 1
        else stack := stack.push ⟨upper (trim p.value), #[], #[], true⟩
      else if p.name == "END" then
        if deep > 0 then deep := deep - 1
        else
          let want := upper (trim p.value)
          match (List.range stack.size).reverse.find? (fun k => k > 0 && stack[k]!.name == want) with
          | none => odd := odd + 1
          | some k =>
            while stack.size > k do
              let c := stack.back!
              let c := if stack.size - 1 == k then c else { c with closed := false }
              stack := stack.pop
              stack := stack.modify (stack.size - 1) fun t => if t.kids.size < MAX_KIDS then { t with kids := t.kids.push c } else t
      else if deep == 0 then
        if stack.back!.props.size < MAX_PROPS then stack := stack.modify (stack.size - 1) fun t => { t with props := t.props.push p }
        else odd := odd + 1
  while stack.size > 1 do
    let c := { stack.back! with closed := false }
    odd := odd + 1
    stack := stack.pop
    stack := stack.modify (stack.size - 1) fun t => if t.kids.size < MAX_KIDS then { t with kids := t.kids.push c } else t
  return { root := stack[0]!, cut, odd }

/-! ## Days -/

/-- Pure fixed-width scalar date (3 scalar leaves, auto-unboxed in 1 register by `compiler.unboxScalars`). -/
structure Day where
  y : Int32
  m : UInt8
  d : UInt8
  deriving Repr, BEq, Inhabited

/-- Days since 1 January 1970 (Howard Hinnant's `days_from_civil`). -/
def daysFrom (y : Int) (m d : Nat) : Int :=
  let y' := if m ≤ 2 then y - 1 else y
  let era := y'.fdiv 400
  let yoe := y' - era * 400
  let mp : Int := if m > 2 then m - 3 else m + 9
  let doy := (153 * mp + 2) / 5 + d - 1
  era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468

def Day.days (d : Day) : Int := daysFrom d.y.toInt d.m.toNat d.d.toNat

/-- As `civil` in app/App/Time.lean, which this library cannot import. -/
def dayOf (days : Int) : Day :=
  let z := days + 719468
  let era := z.fdiv 146097
  let doe := (z - era * 146097).toNat
  let yoe := (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let doy := doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp := (5 * doy + 2) / 153
  let m := if mp < 10 then mp + 3 else mp - 9
  let y : Int := (yoe : Int) + era * 400 + (if m ≤ 2 then 1 else 0)
  { y := Int32.ofInt y, m := m.toUInt8, d := (doy - (153 * mp + 2) / 5 + 1).toUInt8 }

/-- 0 is Sunday. -/
def weekdayOf (days : Int) : Nat := ((days + 4).fmod 7).toNat

def leap (y : Int) : Bool := (y % 4 == 0 && y % 100 != 0) || y % 400 == 0
def monthDays (y : Int) (m : Nat) : Nat :=
  if m == 2 then (if leap y then 29 else 28) else if m == 4 || m == 6 || m == 9 || m == 11 then 30 else 31

def monthNames : Array String := #["January", "February", "March", "April", "May", "June", "July", "August", "September",
  "October", "November", "December"]
def weekdayNames : Array String := #["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
def Day.words (d : Day) : String := s!"{d.d} {monthNames[d.m.toNat - 1]!} {d.y}"

/-! ## Dates and times as written -/

/-- A DATE or DATE-TIME. Times are milliseconds since 1970; a `wall` or `floating` one is the clock as written,
counted as if it were UTC, until a zone says where it is. -/
inductive When where
  | date (d : Day)
  | utc (ms : Int)
  | wall (ms : Int) (zone : String)
  | floating (ms : Int)
  deriving Repr, BEq, Inhabited

def digitsAt (cs : Array Char) (a n : Nat) : Option Nat :=
  if a + n ≤ cs.size && (cs.extract a (a + n)).all Char.isDigit then (String.ofList (cs.extract a (a + n)).toList).toNat?
  else none

/-- `YYYYMMDD`, or that with `THHMMSS` and perhaps `Z`, as numbers that make sense. Seconds may be 60, read as 59.
    Returns 9 scalar leaves (`Option (Day × Option (UInt8 × UInt8 × UInt8 × Bool))`), auto-unboxed by `compiler.unboxScalars`. -/
def stamp (v : String) : Option (Day × Option (UInt8 × UInt8 × UInt8 × Bool)) := do
  let cs := (trim v).toList.toArray
  let y ← digitsAt cs 0 4
  let m ← digitsAt cs 4 2
  let d ← digitsAt cs 6 2
  guard (1 ≤ m && m ≤ 12 && 1 ≤ d && d ≤ monthDays y m)
  let day : Day := { y := Int32.ofInt (Int.ofNat y), m := m.toUInt8, d := d.toUInt8 }
  if cs.size == 8 then return (day, none)
  guard (cs.size ≥ 13 && (cs[8]! == 'T' || cs[8]! == 't'))
  let h ← digitsAt cs 9 2
  let mi ← digitsAt cs 11 2
  let (s, rest) := match digitsAt cs 13 2 with | some s => (s, 15) | none => (0, 13)
  let z := rest < cs.size && (cs[rest]! == 'Z' || cs[rest]! == 'z')
  guard (cs.size == rest + (if z then 1 else 0) && h ≤ 23 && mi ≤ 59 && s ≤ 60)
  return (day, some (h.toUInt8, mi.toUInt8, (min s 59).toUInt8, z))

def wallMs (d : Day) (h mi s : UInt8) : Int := d.days * DAY + h.toNat * HOUR + mi.toNat * MINUTE + s.toNat * SECOND

def unquote (s : String) : String := trim (String.ofList ((trim s).toList.filter (· != '"')))

/-- The value of a DTSTART, DTEND, RECURRENCE-ID, RDATE or EXDATE. -/
def whenOf (value tzid valueType : String) : Option When := do
  let (d, t) ← stamp value
  match t with
  | none => return .date d
  | some (h, mi, s, z) =>
    if upper valueType == "DATE" then return .date d
    let w := wallMs d h mi s
    if z then return .utc w
    let zone := unquote tzid
    return if zone.isEmpty then .floating w else .wall w zone

def Line.when? (p : Line) : Option When := whenOf p.value (p.param "TZID") (p.param "VALUE")

def When.shift (w : When) (ms : Int) : When :=
  match w with
  | .date d => .date (dayOf (d.days + ms.fdiv DAY))
  | .utc t => .utc (t + ms)
  | .wall t z => .wall (t + ms) z
  | .floating t => .floating (t + ms)

/-- RFC 5545 3.3.6: `P2W`, `-PT15M`, `P1DT2H30M`. Days are counted as 24 hours. -/
def durationOf (v : String) : Option Int := do
  let s := upper (trim v)
  let (sign, s) := if s.startsWith "-" then ((-1 : Int), dropChars 1 s) else if s.startsWith "+" then (1, dropChars 1 s) else (1, s)
  guard (s.startsWith "P" && s.length > 1)
  let mut total : Int := 0
  let mut num := ""
  let mut timePart := false
  let mut any := false
  for c in (dropChars 1 s).toList do
    if c.isDigit then num := num.push c
    else if c == 'T' then
      guard (num.isEmpty)
      timePart := true
    else
      let n ← num.toNat?
      let unit : Int ← match c, timePart with
        | 'W', false => some (7 * DAY) | 'D', false => some DAY
        | 'H', true => some HOUR | 'M', true => some MINUTE | 'S', true => some SECOND | _, _ => none
      total := total + n * unit
      num := ""
      any := true
  guard (num.isEmpty && any)
  return sign * total

/-! ## Zones written in the part (VTIMEZONE) -/

/-- Which day of the month a zone changes on. -/
inductive DayRule where
  /-- The 2nd Sunday; -1 is the last. Microsoft writes 5 for the last. -/
  | nth (n : Int) (weekday : Nat)
  /-- `BYMONTHDAY=8,…,14;BYDAY=SU`, as older calendars write the 2nd Sunday: the first such day on or after `day`. -/
  | onOrAfter (weekday day : Nat)
  | fixed (day : Nat)
  deriving Repr, BEq

structure YearRule where
  month : Nat
  day : DayRule
  upTo : Option Int
  count : Option Nat
  deriving Repr, BEq

/-- A STANDARD or DAYLIGHT part: from `start` on, and again by its rule or on its dates, the clock is `offsetTo` ahead
of UTC. -/
structure Observance where
  start : Int
  offsetFrom : Int
  offsetTo : Int
  rule : Option YearRule
  dates : Array Int
  deriving Repr, BEq

structure Zone where
  id : String
  parts : Array Observance
  /-- Every rule in it was understood. A zone with one that was not is not used: a wrong hour is worse than asking. -/
  understood : Bool
  deriving Repr, Inhabited

/-- `+0100`, `-0530`, `+053000`. -/
def offsetOf (v : String) : Option Int := do
  let cs := (trim v).toList.toArray
  guard (cs.size == 5 || cs.size == 7)
  let sign : Int ← if cs[0]! == '+' then some 1 else if cs[0]! == '-' then some (-1) else none
  let h ← digitsAt cs 1 2
  let m ← digitsAt cs 3 2
  let s ← if cs.size == 7 then digitsAt cs 5 2 else some 0
  guard (h < 24 && m < 60 && s < 60)
  return sign * (h * HOUR + m * MINUTE + s * SECOND)

def weekdayCode (s : String) : Option Nat :=
  match upper s with
  | "SU" => some 0 | "MO" => some 1 | "TU" => some 2 | "WE" => some 3 | "TH" => some 4 | "FR" => some 5 | "SA" => some 6
  | _ => none

/-- `2SU`, `-1FR`, `TH`: the ordinal (0 when none) and the weekday. -/
def byDay (s : String) : Option (Int × Nat) := do
  let s := trim s
  guard (s.length ≥ 2)
  let wd ← weekdayCode (dropChars (s.length - 2) s)
  let num := takeChars (s.length - 2) s
  if num.isEmpty then return (0, wd)
  let n ← if num.startsWith "+" then (dropChars 1 num).toInt? else num.toInt?
  guard (n != 0 && n ≥ -53 && n ≤ 53)
  return (n, wd)

/-- An RRULE's parts, by name. -/
def ruleParts (v : String) : List (String × String) :=
  (splitOn ';' v).filterMap fun part =>
    match splitOn '=' part with
    | [k, x] => some (upper (trim k), trim x)
    | _ => none

def untilOf (v : String) : Option Int := do
  let (d, t) ← stamp v
  match t with
  | none => return d.days * DAY + DAY - SECOND
  | some (h, mi, s, _) => return wallMs d h mi s

/-- A zone's yearly rule, as calendars write it. Anything else is not understood. -/
def yearRule (v : String) : Option YearRule := do
  let ps := ruleParts v
  let get := fun k => (ps.find? (·.1 == k)).map (·.2)
  guard (ps.all fun (k, _) => ["FREQ", "INTERVAL", "BYMONTH", "BYDAY", "BYMONTHDAY", "UNTIL", "COUNT", "WKST"].contains k)
  guard (get "FREQ" == some "YEARLY" && (get "INTERVAL").all (· == "1"))
  let month ← (← get "BYMONTH").toNat?
  guard (1 ≤ month && month ≤ 12)
  let monthDays := ((get "BYMONTHDAY").map fun s => (splitOn ',' s).map (·.toNat?)).getD []
  let day ← match get "BYDAY", monthDays with
    | some b, [] => do
      let (n, wd) ← byDay b
      guard (n != 0 && n ≥ -5 && n ≤ 5)
      some (DayRule.nth n wd)
    | some b, ds@(some first :: _) => do
      let (n, wd) ← byDay b
      guard (n == 0 && ds.length == 7 && ds.all (·.isSome) && first ≥ 1)
      some (DayRule.onOrAfter wd first)
    | none, [some d] => some (DayRule.fixed d)
    | _, _ => none
  let upTo ← match get "UNTIL" with | none => some none | some u => (untilOf u).map some
  let count ← match get "COUNT" with | none => some none | some c => (c.toNat?).map some
  return { month, day, upTo, count }

/-- The day of month `m` of year `y` that a rule names, if there is one. -/
def DayRule.dayIn (r : DayRule) (y : Int) (m : Nat) : Option Nat :=
  let dim := monthDays y m
  match r with
  | .fixed d => if d ≤ dim then some d else none
  | .onOrAfter wd d =>
    let w := weekdayOf (daysFrom y m d)
    let x := d + (wd + 7 - w) % 7
    if x ≤ dim then some x else none
  | .nth n wd =>
    if n > 0 then
      let w1 := weekdayOf (daysFrom y m 1)
      let first := 1 + (wd + 7 - w1) % 7
      let x := first + 7 * (n.toNat - 1)
      if x ≤ dim then some x else if n == 5 then some (x - 7) else none
    else
      let wl := weekdayOf (daysFrom y m dim)
      let last := dim - (wl + 7 - wd) % 7
      let back := 7 * ((-n).toNat - 1)
      if back < last then some (last - back) else none

def observanceOf (c : Comp) : Option Observance := do
  let start ← (c.get? "DTSTART").bind Line.when?
  let start ← match start with | .floating t => some t | .wall t _ => some t | .utc t => some t | .date d => some (d.days * DAY)
  let offsetFrom ← (c.get? "TZOFFSETFROM").bind (offsetOf ·.value)
  let offsetTo ← (c.get? "TZOFFSETTO").bind (offsetOf ·.value)
  let rules := c.all "RRULE"
  guard (rules.size ≤ 1)
  let rule ← match rules[0]? with | none => some none | some r => (yearRule r.value).map some
  let dates := (c.all "RDATE").toList.flatMap fun p => (splitOn ',' p.value).filterMap fun v =>
    match whenOf v "" (p.param "VALUE") with
    | some (.floating t) => some t
    | some (.utc t) => some (t + offsetFrom)
    | some (.date d) => some (d.days * DAY)
    | _ => none
  return { start, offsetFrom, offsetTo, rule, dates := (dates.take MAX_DATES).toArray }

def zoneOf (c : Comp) : Zone :=
  let kids := c.kids.filter fun k => k.name == "STANDARD" || k.name == "DAYLIGHT"
  let parts := kids.filterMap observanceOf
  { id := unquote (c.text "TZID"), parts, understood := parts.size == kids.size && parts.size > 0 }

/-- When the clock changes near `year`, in UTC, with the offset after and before. -/
def Zone.onsets (z : Zone) (year : Int32) : Array (Int × Int × Int) := Id.run do
  let mut out := #[]
  for o in z.parts do
    out := out.push (o.start - o.offsetFrom, o.offsetTo, o.offsetFrom)
    for d in o.dates do out := out.push (d - o.offsetFrom, o.offsetTo, o.offsetFrom)
    if let some r := o.rule then
      let startDay := dayOf (o.start.fdiv DAY)
      let time := o.start - (o.start.fdiv DAY) * DAY
      for k in [0:3] do
        let y := year.toInt - 1 + k
        if let some d := r.day.dayIn y r.month then
          let w := daysFrom y r.month d * DAY + time
          let utc := w - o.offsetFrom
          let counted := r.count.all fun c => y - startDay.y.toInt < c
          if w > o.start && r.upTo.all (utc ≤ ·) && counted then out := out.push (utc, o.offsetTo, o.offsetFrom)
  return out.qsort (·.1 < ·.1)

/-- The offset in force at instant `t`. Before the first change, the offset that change came from. -/
def offsetAt (onsets : Array (Int × Int × Int)) (t : Int) : Option Int :=
  match onsets.toList.reverse.find? (·.1 ≤ t) with
  | some (_, to, _) => some to
  | none => onsets[0]?.map (·.2.2)

/-- Where a clock time in this zone is. A time that happens twice, as clocks go back, is the first; one that never
happens, as they go forward, is read by the clock from before (02:30 becomes 03:30), as calendars do. -/
def Zone.resolve (z : Zone) (w : Int) : Option Int := do
  guard z.understood
  let os := z.onsets (dayOf (w.fdiv DAY)).y
  guard (os.size > 0)
  let offsets := (os.toList.map (·.2.1)).eraseDups.mergeSort (· ≥ ·)
  match offsets.find? (fun o => offsetAt os (w - o) == some o) with
  | some o => return w - o
  | none =>
    match offsets.find? (fun o => (offsetAt os (w - o)).any (· > o)) with
    | some o => return w - o
    | none => return w - (← offsets.head?)

/-! ## Zones by name -/

/-- Windows names as Outlook writes them, to the zone a device knows (from CLDR's windowsZones). -/
def windowsZones : List (String × String) := [
  ("utc", "UTC"), ("coordinated universal time", "UTC"), ("gmt standard time", "Europe/London"),
  ("greenwich standard time", "Atlantic/Reykjavik"), ("w. europe standard time", "Europe/Berlin"),
  ("romance standard time", "Europe/Paris"), ("central europe standard time", "Europe/Budapest"),
  ("central european standard time", "Europe/Warsaw"), ("e. europe standard time", "Europe/Chisinau"),
  ("gtb standard time", "Europe/Bucharest"), ("fle standard time", "Europe/Kiev"), ("russian standard time", "Europe/Moscow"),
  ("turkey standard time", "Europe/Istanbul"), ("israel standard time", "Asia/Jerusalem"), ("egypt standard time", "Africa/Cairo"),
  ("south africa standard time", "Africa/Johannesburg"), ("w. central africa standard time", "Africa/Lagos"),
  ("e. africa standard time", "Africa/Nairobi"), ("morocco standard time", "Africa/Casablanca"),
  ("arabian standard time", "Asia/Dubai"), ("arab standard time", "Asia/Riyadh"), ("iran standard time", "Asia/Tehran"),
  ("india standard time", "Asia/Kolkata"), ("pakistan standard time", "Asia/Karachi"), ("nepal standard time", "Asia/Kathmandu"),
  ("bangladesh standard time", "Asia/Dhaka"), ("se asia standard time", "Asia/Bangkok"),
  ("singapore standard time", "Asia/Singapore"), ("china standard time", "Asia/Shanghai"), ("taipei standard time", "Asia/Taipei"),
  ("tokyo standard time", "Asia/Tokyo"), ("korea standard time", "Asia/Seoul"), ("aus eastern standard time", "Australia/Sydney"),
  ("e. australia standard time", "Australia/Brisbane"), ("cen. australia standard time", "Australia/Adelaide"),
  ("aus central standard time", "Australia/Darwin"), ("w. australia standard time", "Australia/Perth"),
  ("tasmania standard time", "Australia/Hobart"), ("new zealand standard time", "Pacific/Auckland"),
  ("hawaiian standard time", "Pacific/Honolulu"), ("alaskan standard time", "America/Anchorage"),
  ("pacific standard time", "America/Los_Angeles"), ("pacific time (us & canada)", "America/Los_Angeles"),
  ("us mountain standard time", "America/Phoenix"), ("mountain standard time", "America/Denver"),
  ("mountain time (us & canada)", "America/Denver"), ("central standard time", "America/Chicago"),
  ("central time (us & canada)", "America/Chicago"), ("central standard time (mexico)", "America/Mexico_City"),
  ("canada central standard time", "America/Regina"), ("eastern standard time", "America/New_York"),
  ("eastern time (us & canada)", "America/New_York"), ("us eastern standard time", "America/Indianapolis"),
  ("atlantic standard time", "America/Halifax"), ("newfoundland standard time", "America/St_Johns"),
  ("sa western standard time", "America/La_Paz"), ("sa pacific standard time", "America/Bogota"),
  ("pacific sa standard time", "America/Santiago"), ("e. south america standard time", "America/Sao_Paulo"),
  ("argentina standard time", "America/Buenos_Aires"), ("venezuela standard time", "America/Caracas"),
  ("azores standard time", "Atlantic/Azores"), ("cape verde standard time", "Atlantic/Cape_Verde")]

def areas : List String := ["Africa", "America", "Antarctica", "Arctic", "Asia", "Atlantic", "Australia", "Europe", "Indian",
  "Pacific", "Etc"]

def utcNames : List String := ["UTC", "GMT", "Z", "UT", "ETC/UTC", "ETC/GMT", "ETC/UCT", "ETC/ZULU", "UCT", "ZULU", "COORDINATED UNIVERSAL TIME"]

/-- A name a device's zone database could have: `Area/City`, `America/Argentina/Buenos_Aires`. -/
def ianaLike (s : String) : Bool :=
  match splitOn '/' s with
  | a :: rest@(_ :: _) => areas.contains a && rest.all fun p => !p.isEmpty && p.toList.all fun c => c.isAlphanum || c == '_' || c == '-' || c == '+'
  | _ => false

/-- What a zone's name says, once its decoration is off. -/
inductive Named where
  | utc
  /-- One the device may know: it must be asked. -/
  | iana (name : String)
  /-- Only an offset, from `(UTC+05:30) …` -/
  | fixed (ms : Int)
  | unknown
  deriving Repr, BEq

/-- `(UTC-05:00) Eastern Time (US & Canada)`: the offset, and the name after it. -/
def prefixOffset (s : String) : Option (Int × String) := do
  guard (s.startsWith "(")
  let inner := takeChars ((s.toList.findIdx? (· == ')')).getD 0) s
  let rest := trim (dropChars (inner.length + 1) s)
  let body := upper (trim (dropChars 1 inner))
  guard (body.startsWith "UTC" || body.startsWith "GMT")
  let off := trim (dropChars 3 body)
  if off.isEmpty then return (0, rest)
  let off := String.ofList (off.toList.filter (· != ':'))
  let o ← offsetOf (if off.length == 3 then off ++ "00" else off)
  return (o, rest)

def named (tzid : String) : Named := Id.run do
  let s := unquote tzid
  if utcNames.contains (upper s) then return .utc
  let (fixedPart, s) := match prefixOffset s with | some (o, r) => (some o, r) | none => (none, s)
  if s.isEmpty || utcNames.contains (upper s) then
    return match fixedPart with | some 0 | none => .utc | some o => .fixed o
  -- '/mozilla.org/20050126_1/America/New_York': the zone is at the end
  let segs := (splitOn '/' s).filter (!·.isEmpty)
  for k in [3, 2] do
    if segs.length > k then
      let tail := "/".intercalate (segs.drop (segs.length - k))
      if ianaLike tail then return .iana tail
  if ianaLike s then return .iana s
  let spaced := String.ofList (s.toList.map fun c => if c == ' ' then '_' else c)
  if ianaLike spaced then return .iana spaced
  if let some (_, z) := windowsZones.find? (·.1 == lower s) then return if z == "UTC" then .utc else .iana z
  return match fixedPart with | some o => .fixed o | none => .unknown

/-- The name to show and to ask for: the device's, where the written one is Windows' or decorated. -/
def zoneName (tzid : String) : String :=
  match named tzid with | .iana n => n | .utc => "UTC" | _ => unquote tzid

/-! ## Instants -/

/-- A question for the shell: how far ahead of UTC `zone` is, at the instants `step` names. `wall` is the clock as
written. The shell's `timezone` answers for the device's own zone today; another zone needs the shell to take a name. -/
structure ZoneAsk where
  zone : String
  wall : Int
  deriving Repr, BEq, Inhabited

inductive ZoneStep where
  | ask (instant : Int)
  | done (ms : Int)
  deriving Repr, BEq

/-- Given the offsets answered so far, in order: the next instant to ask about, or the answer. At most three asks;
clock changes are resolved as `Zone.resolve` does. -/
def ZoneAsk.step (q : ZoneAsk) : List Int → ZoneStep
  | [] => .ask q.wall
  | [o1] => .ask (q.wall - o1)
  | [o1, o2] => if o1 == o2 then .done (q.wall - o1) else .ask (q.wall - o2)
  | _ :: o2 :: o3 :: _ => if o2 == o3 then .done (q.wall - o2) else .done (q.wall - min o2 o3)

inductive How where
  | utc
  /-- The zone the invitation itself carries. -/
  | partZone
  /-- Only an offset in the zone's name. -/
  | fixedOffset
  deriving Repr, BEq

/-- Where a time is. -/
inductive Instant where
  | known (ms : Int) (how : How)
  /-- The device knows the zone, or should: ask it. -/
  | ask (q : ZoneAsk)
  /-- A floating time: the same clock time wherever one is (RFC 5545 3.3.5). -/
  | floating (wall : Int)
  /-- A zone nobody here knows. The clock time is as written. -/
  | unknown (zone : String) (wall : Int)
  /-- A whole day: the same date in every zone. -/
  | day (d : Day)
  deriving Repr, BEq, Inhabited

structure Resolved where
  instant : Instant
  /-- Where the part's own zone was used and the device may know that name too: ask, then `zoneNote`. -/
  check : Option ZoneAsk := none
  note : String := ""
  deriving Repr, Inhabited

def findZone (zones : Array Zone) (tzid : String) : Option Zone :=
  let t := unquote tzid
  zones.find? (·.id == t) <|> zones.find? (lower ·.id == lower t)

/-- The part's own zone comes first: the sender's calendar wrote the clock time by it, and it needs no asking. Where
it cannot be used the name is tried, and then the time is said to be in an unknown zone. -/
def resolve (zones : Array Zone) : When → Resolved
  | .date d => { instant := .day d }
  | .utc t => { instant := .known t .utc }
  | .floating w => { instant := .floating w }
  | .wall w tzid =>
    let byName := named tzid
    let partZone := findZone zones tzid
    match partZone.bind (·.resolve w) with
    | some t => { instant := .known t .partZone, check := match byName with | .iana n => some ⟨n, w⟩ | _ => none }
    | none =>
      let note := if partZone.isSome then "The invitation's own rules for this zone could not be read." else ""
      match byName with
      | .utc => { instant := .known w .utc, note }
      | .iana n => { instant := .ask ⟨n, w⟩, note }
      | .fixed o => { instant := .known (w - o) .fixedOffset, note }
      | .unknown => { instant := .unknown (unquote tzid) w, note }

def hhmm (o : Int) : String :=
  let a := o.natAbs / 60000
  let two := fun (n : Nat) => if n < 10 then s!"0{n}" else toString n
  s!"UTC{if o < 0 then "-" else "+"}{two (a / 60)}:{two (a % 60)}"

/-- Where the part's zone and the device's zone of the same name disagree: which is taken, and why. `none` when they
agree. -/
def zoneNote (q : ZoneAsk) (partMs deviceMs : Int) : Option String :=
  if partMs == deviceMs then none
  else some s!"The invitation's own rules for {q.zone} put this at {hhmm (q.wall - partMs)}, and this device's at \
    {hhmm (q.wall - deviceMs)}. The invitation's are shown: its sender's calendar wrote the time by them."

/-! ## Repeats, in words -/

def ordinal (n : Int) : String :=
  if n == -1 then "last" else if n == -2 then "second to last"
  else
    let k := n.natAbs
    let suffix := if k % 100 ≥ 11 && k % 100 ≤ 13 then "th" else match k % 10 with | 1 => "st" | 2 => "nd" | 3 => "rd" | _ => "th"
    s!"{k}{suffix}"

def listWords : List String → String
  | [] => ""
  | [a] => a
  | [a, b] => s!"{a} and {b}"
  | a :: rest => s!"{a}, {listWords rest}"

def NOT_SHOWN : String := "Repeats in a way that is not shown here"

/-- The day a repeat starts from, in the event's own clock. -/
def When.day? : When → Option Day
  | .date d => some d
  | .utc t => some (dayOf (t.fdiv DAY))
  | .wall t _ => some (dayOf (t.fdiv DAY))
  | .floating t => some (dayOf (t.fdiv DAY))

/-- An RRULE in words, or `NOT_SHOWN` for what is not covered here. `shift` turns a UTC UNTIL into the event's own
clock; `extra` is whether RDATEs add dates, `less` whether EXDATEs take some away. Never a list of dates. -/
def repeatWords (rule : String) (start : Option When) (shift : Int) (extra less : Bool) : String := Id.run do
  let ps := ruleParts rule
  let get := fun k => (ps.find? (·.1 == k)).map (·.2)
  let known := ["FREQ", "INTERVAL", "COUNT", "UNTIL", "BYDAY", "BYMONTHDAY", "BYMONTH", "WKST"]
  if extra || !ps.all (known.contains ·.1) || (splitOn ';' rule).any (fun p => !p.isEmpty && !p.contains '=') then return NOT_SHOWN
  let some every := (get "INTERVAL").getD "1" |>.toNat? | return NOT_SHOWN
  if every == 0 then return NOT_SHOWN
  let days := ((get "BYDAY").map fun s => (splitOn ',' s).map byDay).getD []
  if days.any (·.isNone) then return NOT_SHOWN
  let days := days.filterMap id
  let monthDays := ((get "BYMONTHDAY").map fun s => (splitOn ',' s).map (·.toInt?)).getD []
  let months := ((get "BYMONTH").map fun s => (splitOn ',' s).map (·.toNat?)).getD []
  if monthDays.any (·.isNone) || months.any (·.isNone) then return NOT_SHOWN
  let first := start.bind When.day?
  let plain := days.all (·.1 == 0)
  let names := fun (ds : List (Int × Nat)) => listWords (ds.map fun d => weekdayNames[d.2]!)
  let weekdays := days.length == 5 && plain && (days.map (·.2)).mergeSort (· ≤ ·) == [1, 2, 3, 4, 5]
  let unit := fun (one many : String) => if every == 1 then s!"Every {one}" else s!"Every {every} {many}"
  let monthDay := fun (d : Int) => if d == -1 then "the last day" else s!"the {ordinal d}"
  let head : Option String := match get "FREQ" with
    | some "DAILY" =>
      if !months.isEmpty || !monthDays.isEmpty then none
      else if days.isEmpty then some (unit "day" "days")
      else if weekdays && every == 1 then some "Every weekday" else none
    | some "WEEKLY" =>
      if !months.isEmpty || !monthDays.isEmpty || !plain then none
      else if weekdays && every == 1 then some "Every weekday"
      else
        let ds := if days.isEmpty then (first.map fun d => [((0 : Int), weekdayOf d.days)]).getD [] else days
        if ds.isEmpty then none else some s!"{unit "week" "weeks"} on {names (ds.mergeSort fun a b => (a.2 + 6) % 7 ≤ (b.2 + 6) % 7)}"
    | some "MONTHLY" =>
      if !months.isEmpty then none
      else match days, monthDays with
        | [(n, wd)], [] =>
          if n == 0 || n < -5 || n > 5 then none
          else if every == 1 then some s!"Every {ordinal n} {weekdayNames[wd]!} of the month"
          else some s!"Every {every} months on the {ordinal n} {weekdayNames[wd]!}"
        | [], [some d] => if d == 0 || d < -1 || d > 31 then none else some s!"{unit "month" "months"} on {monthDay d}"
        | [], [] => first.map fun (d : Day) => s!"{unit "month" "months"} on the {ordinal d.d.toNat}"
        | _, _ => none
    | some "YEARLY" =>
      let month := match months with | [some m] => if 1 ≤ m && m ≤ 12 then some m else none | [] => first.map (fun (d : Day) => d.m.toNat) | _ => none
      match month with
      | none => none
      | some m =>
        let name := monthNames[m - 1]!
        match days, monthDays with
        | [(n, wd)], [] => if n == 0 || n < -5 || n > 5 then none else some s!"{unit "year" "years"} on the {ordinal n} {weekdayNames[wd]!} of {name}"
        | [], [some d] => if d < 1 || d > 31 then none else some s!"{unit "year" "years"} on {d} {name}"
        | [], [] => first.map fun (d : Day) => s!"{unit "year" "years"} on {d.d} {name}"
        | _, _ => none
    | _ => none
  let some head := head | return NOT_SHOWN
  let tail ← match get "COUNT", get "UNTIL" with
    | some c, none => match c.toNat? with
      | some 1 => pure ", once"
      | some n => if n == 0 then return NOT_SHOWN else pure s!", {n} times"
      | none => return NOT_SHOWN
    | none, some u => match stamp u with
      | some (d, none) => pure s!", until {d.words}"
      | some (d, some (h, mi, s, z)) => pure s!", until {if z then (dayOf ((wallMs d h mi s + shift).fdiv DAY)).words else d.words}"
      | none => return NOT_SHOWN
    | none, none => pure ""
    | some _, some _ => return NOT_SHOWN
  return head ++ tail ++ (if less then ", with some dates left out" else "")

/-! ## Events -/

structure Person where
  /-- From `mailto:`, as written. Answers go here. -/
  address : String
  /-- An EMAIL parameter, as Apple writes the person's own address beside a relay's. -/
  email : String
  name : String
  sentBy : String
  deriving Repr, BEq, Inhabited

def mailto (v : String) : String :=
  let v := unquote v
  if startsWithCI v "mailto:" then trim (dropChars 7 v) else v

def personOf (p : Line) : Person :=
  { address := mailto p.value, email := mailto (p.param "EMAIL"), name := clip MAX_TEXT (p.param "CN"),
    sentBy := mailto (p.param "SENT-BY") }

/-- Every address a person is known by, in lower case. -/
def Person.addresses (p : Person) : List String := ([p.address, p.email].filter (!·.isEmpty)).map lower

structure Guest where
  who : Person
  /-- NEEDS-ACTION when not given, as RFC 5545 says. -/
  partstat : String
  role : String
  cutype : String
  rsvp : Bool
  deriving Repr, BEq, Inhabited

def guestOf (p : Line) : Guest :=
  let or := fun (s d : String) => if s.isEmpty then d else upper s
  { who := personOf p, partstat := or (p.param "PARTSTAT") "NEEDS-ACTION", role := or (p.param "ROLE") "REQ-PARTICIPANT",
    cutype := or (p.param "CUTYPE") "INDIVIDUAL", rsvp := upper (p.param "RSVP") == "TRUE" }

def answerWords (partstat : String) : String :=
  match partstat with
  | "ACCEPTED" => "Yes" | "DECLINED" => "No" | "TENTATIVE" => "Maybe" | "DELEGATED" => "Passed it on"
  | _ => "Not answered"

/-- What a guest is, where it is not simply a person who is asked. -/
def Guest.kind (g : Guest) : String :=
  match g.cutype, g.role with
  | "ROOM", _ => "Room" | "RESOURCE", _ => "Equipment" | "GROUP", _ => "Group"
  | _, "OPT-PARTICIPANT" => "Optional" | _, "NON-PARTICIPANT" => "For information" | _, "CHAIR" => "Chair"
  | _, _ => ""

/-- A link to join, and where it was found. Only data: it opens like any link. -/
structure Link where
  url : String
  source : String
  deriving Repr, BEq, Inhabited

def linkEnd (c : Char) : Bool := c.isWhitespace || c == '<' || c == '>' || c == '"' || c == '\'' || c.toNat < 32

/-- Every https link in a text. -/
def httpsLinks (s : String) : List String :=
  match s.splitOn "https://" with
  | [] | [_] => []
  | _ :: rest => rest.filterMap fun piece =>
    let body := (piece.toList.takeWhile (!linkEnd ·)).reverse.dropWhile (fun c => ".,;:!?)]}*".contains c) |>.reverse
    let host := body.takeWhile fun c => c != '/' && c != '?' && c != '#'
    if host.isEmpty || body.length > 2000 then none else some ("https://" ++ String.ofList body)

structure Event where
  uid : String
  sequence : Nat
  /-- DTSTAMP, in UTC. -/
  stamp : Option Int
  recurrence : Option When
  /-- The key that tells one date of a series from another, and from the series: "" for the series. -/
  scope : String
  /-- RANGE=THISANDFUTURE: this date and the ones after. -/
  onward : Bool
  status : String
  summary : String
  place : String
  description : String
  organizer : Option Person
  guests : Array Guest
  /-- Guests past the limit, counted and not kept. -/
  moreGuests : Nat
  start : Option When
  finish : Option When
  duration : Option Int
  allDay : Bool
  /-- The zone as written; `zoneName` is the one to show. -/
  zone : String
  links : Array Link
  /-- `none` when it does not repeat. -/
  repeats : Option String
  /-- What could not be read in it, in words. -/
  problems : Array String
  /-- Its lines as written, for the answer and for "Add to calendar". -/
  props : Array Line
  deriving Repr, Inhabited

def Event.cancelled (e : Event) : Bool := e.status == "CANCELLED"

def scopeOf (zones : Array Zone) : When → String
  | .date d => s!"D{d.days}"
  | .utc t => s!"T{t}"
  | .floating t => s!"W{t}"
  | w@(.wall t _) => match (resolve zones w).instant with | .known ms _ => s!"T{ms}" | _ => s!"W{t}"

def linksOf (c : Comp) (place description : String) : Array Link := Id.run do
  let mut out : Array Link := #[]
  let known := c.props.filter fun p => p.name == "X-GOOGLE-CONFERENCE" || p.name == "CONFERENCE" || p.name.startsWith "X-MICROSOFT-"
  let found := known.toList.flatMap (fun p => (httpsLinks (trim p.value)).map (·, p.name))
    ++ (c.all "URL").toList.flatMap (fun p => (httpsLinks (trim p.value)).map (·, "URL"))
    ++ (httpsLinks place).map (·, "place") ++ (httpsLinks description).map (·, "description")
  for (url, source) in found do
    if out.size < MAX_LINKS && !out.any (·.url == url) then out := out.push { url, source }
  return out

/-- An event, or `none` when nothing in it could be read: no time, no title and no UID. -/
def eventOf (zones : Array Zone) (c : Comp) : Option Event := Id.run do
  let mut problems : Array String := #[]
  let whenOf? := fun (k : String) => (c.get? k).map fun p => (p.when?, p)
  let start := match whenOf? "DTSTART" with | some (some w, _) => some w | _ => none
  if (c.get? "DTSTART").isSome && start.isNone then problems := problems.push "Its start could not be read."
  if (c.get? "DTSTART").isNone then problems := problems.push "It gives no start."
  let summary := clip MAX_TEXT (c.text "SUMMARY")
  let uid := trim (c.text "UID")
  if start.isNone && summary.isEmpty && uid.isEmpty then return none
  if uid.isEmpty then problems := problems.push "It has no UID, so it cannot be answered or matched with a later version."
  let finish := match whenOf? "DTEND" with | some (some w, _) => some w | _ => none
  if (c.get? "DTEND").isSome && finish.isNone then problems := problems.push "Its end could not be read."
  let duration := (c.get? "DURATION").bind (durationOf ·.value)
  if (c.get? "DURATION").isSome && duration.isNone then problems := problems.push "Its length could not be read."
  let allDay := match start with | some (.date _) => true | _ => false
  -- an end before the start, or a date beside a time, is left out rather than shown wrong
  let finish := match start, finish with
    | some s, some f =>
      let r : When → Option Int := fun w => match (resolve zones w).instant with
        | .known t _ => some t | .day d => some (d.days * DAY) | _ => none
      let mixed := match s, f with | .date _, .date _ => false | .date _, _ | _, .date _ => true | _, _ => false
      let before : Bool := ((r s).bind fun a => (r f).map fun b => decide (b < a)).getD false
      if mixed || before then none else some f
    | _, f => f
  if (c.get? "DTEND").isSome && start.isSome && finish.isNone && ((c.get? "DTEND").bind Line.when?).isSome then
    problems := problems.push "Its end is before its start, or not the same kind of time, so it is left out."
  let rid := (c.get? "RECURRENCE-ID").bind Line.when?
  if (c.get? "RECURRENCE-ID").isSome && rid.isNone then problems := problems.push "Which date of the series it changes could not be read."
  let sequence := ((c.get? "SEQUENCE").bind (trim ·.value |>.toNat?)).getD 0
  let stamp := match (c.get? "DTSTAMP").bind Line.when? with
    | some (.utc t) => some t | some (.floating t) => some t | some (.wall t _) => some t | _ => none
  let guestProps := c.all "ATTENDEE"
  let place := clip MAX_TEXT (c.text "LOCATION")
  let description := clip MAX_DESCRIPTION (c.text "DESCRIPTION")
  let rules := c.all "RRULE"
  let shift := match start with
    | some w@(.wall t _) => match (resolve zones w).instant with | .known ms _ => t - ms | _ => 0
    | _ => 0
  let repeats := match rules.toList with
    | [] => if (c.all "RDATE").isEmpty then none else some NOT_SHOWN
    | [r] => some (repeatWords r.value start shift (!(c.all "RDATE").isEmpty) (!(c.all "EXDATE").isEmpty))
    | _ => some NOT_SHOWN
  let zone := match c.get? "DTSTART" with | some p => unquote (p.param "TZID") | none => ""
  return some {
    uid, sequence, stamp, recurrence := rid, scope := (rid.map (scopeOf zones)).getD "",
    onward := ((c.get? "RECURRENCE-ID").map fun p => upper (p.param "RANGE") == "THISANDFUTURE").getD false,
    status := upper (trim (c.text "STATUS")), summary, place, description,
    organizer := (c.get? "ORGANIZER").map personOf,
    guests := (guestProps.extract 0 MAX_GUESTS).map guestOf, moreGuests := guestProps.size - min guestProps.size MAX_GUESTS,
    start, finish, duration, allDay, zone, links := linksOf c place description, repeats, problems, props := c.props }

/-- The zone's name to show, as a device knows it. -/
def Event.zoneName (e : Event) : String := if e.zone.isEmpty then "" else Vault.Invite.zoneName e.zone

/-! ## A calendar part -/

structure Calendar where
  method : String
  events : Array Event
  zones : Array Zone
  /-- The VTIMEZONEs as written, for the answer and for "Add to calendar". -/
  zoneComps : Array Comp
  /-- VEVENTs in which nothing could be read. -/
  unread : Nat
  /-- What was cut short or passed over, in words. -/
  notes : Array String
  deriving Inhabited

/-- `method`: the part's own `method=` parameter, for a part that names none inside. -/
def read (b : ByteArray) (method : String := "") : Calendar := Id.run do
  let t := tree b
  let cals := t.root.kids.filter (·.name == "VCALENDAR")
  -- a bare VEVENT, with no VCALENDAR around it, is read all the same
  let cals := if cals.isEmpty then #[t.root] else cals
  let comps := cals.toList.flatMap (·.kids.toList)
  let zoneComps := (comps.filter (·.name == "VTIMEZONE")).take 50
  let zones := zoneComps.toArray.map zoneOf
  let eventComps := comps.filter (·.name == "VEVENT")
  let events := (eventComps.take MAX_EVENTS).filterMap (eventOf zones)
  let m := upper (trim ((cals.toList.findSome? (·.get? "METHOD")).map (·.value) |>.getD method))
  let mut notes := #[]
  if t.cut then notes := notes.push "The invitation was too long, and only its beginning was read."
  if eventComps.length > MAX_EVENTS then notes := notes.push s!"Only its first {MAX_EVENTS} events were read."
  if t.odd > 0 then notes := notes.push "Some of its lines could not be read and were passed over."
  if zones.any (!·.understood) then notes := notes.push "A time zone in it could not be read."
  let unread := (eventComps.take MAX_EVENTS).length - events.length
  return { method := m, events := events.toArray, zones, zoneComps := zoneComps.toArray, unread, notes }

def readText (s : String) (method : String := "") : Calendar := read s.toUTF8 method

/-- Words for the head of the message when the part did not read well; `none` when it did. -/
def Calendar.trouble (c : Calendar) : Option String :=
  if c.events.isEmpty then some "This invitation could not be read. The message is shown as it came."
  else if c.unread == 1 then some "One event in this invitation could not be read."
  else if c.unread > 1 then some s!"{c.unread} events in this invitation could not be read."
  else none

def Calendar.timeOf (c : Calendar) (w : When) : Resolved := resolve c.zones w

def Event.startAt (e : Event) (c : Calendar) : Option Resolved := e.start.map c.timeOf

/-- The end: DTEND, or the start and DURATION, or the next day for a day, or the start itself (RFC 5545 3.6.1). -/
def Event.endAt (e : Event) (c : Calendar) : Option Resolved := do
  let s ← e.start
  match e.finish, e.duration with
  | some f, _ => return c.timeOf f
  | none, some d => return c.timeOf (s.shift d)
  | none, none => return c.timeOf (if e.allDay then s.shift DAY else s)

/-! ## The owner among the guests -/

/-- Lower case, and a `+tag` out of the part before the `@`. -/
def bare (a : String) : String :=
  match splitOn '@' (lower (trim a)) with
  | [user, host] => s!"{(splitOn '+' user).headD user}@{host}"
  | _ => lower (trim a)

inductive Mine where
  /-- The guest at this place, by one of the owner's addresses exactly, or only once `+tags` are taken off. -/
  | guest (index : Nat) (tagged : Bool)
  | none
  deriving Repr, BEq

def Event.mine (e : Event) (owner : List String) : Mine :=
  let own := owner.map lower
  match e.guests.toList.findIdx? (fun g => g.who.addresses.any own.contains) with
  | some i => .guest i false
  | none =>
    let bares := owner.map bare
    match e.guests.toList.findIdx? (fun g => g.who.addresses.any fun a => bares.contains (bare a)) with
    | some i => .guest i true
    | none => .none

def mineWords : Mine → String
  | .guest _ false => ""
  | .guest _ true => "You were invited at an address with a tag, which is yours."
  | .none => "None of your addresses is among its guests."

/-! ## Writing a calendar -/

/-- A parameter's value: quoted when it holds `:`, `;` or `,`; a quote inside is RFC 6868's `^'`. -/
def paramValue (s : String) : String :=
  let s := String.ofList (s.toList.filter fun c => c.toNat ≥ 32 && c.toNat != 127)
  let s := (s.replace "^" "^^").replace "\"" "^'"
  if s.any (fun c => c == ':' || c == ';' || c == ',') then s!"\"{s}\"" else s

def escapeText (s : String) : String := Id.run do
  let mut out := ""
  for c in s.toList do
    out := match c with
      | '\\' => out ++ "\\\\" | ';' => out ++ "\\;" | ',' => out ++ "\\," | '\n' => out ++ "\\n"
      | c => if c.toNat < 32 || c.toNat == 127 then out else out.push c
  return out

/-- A value copied as written: escapes kept, control characters out. -/
def rawValue (s : String) : String := String.ofList (s.toList.filter fun c => c == '\t' || (c.toNat ≥ 32 && c.toNat != 127))

/-- At most 75 octets a line, the break never inside a letter (RFC 5545 3.1). -/
def fold (line : String) : String := Id.run do
  let b := line.toUTF8
  let mut out := ByteArray.empty
  let mut i := 0
  let mut first := true
  let crlf : ByteArray := ⟨#[13, 10]⟩
  while i < b.size do
    let room := if first then 75 else 74
    let mut j := min b.size (i + room)
    while j > i + 1 && j < b.size && b[j]! &&& 0xC0 == 0x80 do j := j - 1
    if !first then out := out.push 32
    out := out ++ b.extract i j ++ crlf
    i := j
    first := false
  if b.size == 0 then out := out ++ crlf
  return (String.fromUTF8? out).getD ""

def Line.write (p : Line) : String :=
  fold (p.name ++ String.join (p.params.toList.map fun (k, v) => s!";{k}={paramValue v}") ++ ":" ++ rawValue p.value)

/-- A copy keeping only the parameters named. -/
def Line.only (p : Line) (keep : List String) : Line := { p with params := p.params.filter (keep.contains ·.1) }

def textProp (name value : String) : Line := { name, params := #[], value := escapeText value }

def utcStamp (t : Int) : String :=
  let d := dayOf (t.fdiv DAY)
  let r := (t - t.fdiv DAY * DAY).toNat / 1000
  let two := fun (n : Nat) => if n < 10 then s!"0{n}" else toString n
  let y := toString d.y
  s!"{"".pushn '0' (4 - min 4 y.length)}{y}{two d.m.toNat}{two d.d.toNat}T{two (r / 3600)}{two (r / 60 % 60)}{two (r % 60)}Z"

def writeProps (c : Comp) : String := String.join (c.props.toList.map Line.write)

/-- A VTIMEZONE as written: it and its STANDARD and DAYLIGHT parts, which hold nothing deeper. -/
def writeZone (c : Comp) : String :=
  fold s!"BEGIN:{c.name}" ++ writeProps c
    ++ String.join (c.kids.toList.map fun k => fold s!"BEGIN:{k.name}" ++ writeProps k ++ fold s!"END:{k.name}")
    ++ fold s!"END:{c.name}"

/-- The VTIMEZONEs that these lines name, so that each TZID in what is written has its zone (RFC 5545 3.2.19). -/
def zonesFor (c : Calendar) (ps : List Line) : String :=
  let ids := (ps.map fun p => unquote (p.param "TZID")).filter (!·.isEmpty) |>.eraseDups
  String.join ((c.zoneComps.toList.filter fun z => ids.contains (unquote (z.text "TZID"))).map writeZone)

def PRODID : String := "-//MailVault//Invitations 3//EN"

def calendar (method : Option String) (body : String) : String :=
  fold "BEGIN:VCALENDAR" ++ fold s!"PRODID:{PRODID}" ++ fold "VERSION:2.0" ++ fold "CALSCALE:GREGORIAN"
    ++ (method.map fun m => fold s!"METHOD:{m}").getD "" ++ body ++ fold "END:VCALENDAR"

/-- The lines that place an event in time, as written, with only the parameters that say where. -/
def timeProps (e : Event) (names : List String) : List Line :=
  names.flatMap fun n => (e.props.filter (·.name == n)).toList.map (·.only ["TZID", "VALUE", "RANGE"])

/-! ## The answer (CAL-04) -/

inductive Answer where
  | yes | no | maybe
  deriving Repr, BEq, DecidableEq

def Answer.partstat : Answer → String
  | .yes => "ACCEPTED" | .no => "DECLINED" | .maybe => "TENTATIVE"

/-- An ordinary mail to the organizer: these words as its text, and `ics` as a `text/calendar` part. -/
structure Reply where
  to : String
  subject : String
  text : String
  ics : String
  contentType : String := "text/calendar; method=REPLY; charset=UTF-8"
  deriving Repr

/-- Why there is no answer to give, or the answer. `from` is the guest's address as the invitation names it, `name`
how the owner signs; `now` is when it is written. The same UID, SEQUENCE and RECURRENCE-ID say which version and which
date it answers; Google, Outlook and Apple each match on those. -/
def reply (c : Calendar) (e : Event) (a : Answer) («from» name : String) (now : Int) : Except String Reply := do
  if e.uid.isEmpty then throw "This invitation has no UID, so an answer could not be matched to it."
  let some org := e.organizer | throw "This invitation names no organizer to answer."
  if org.address.isEmpty then throw "This invitation names no organizer to answer."
  if c.method != "REQUEST" && c.method != "" then
    throw (if c.method == "CANCEL" then "This event was cancelled." else "This calendar asks for no answer.")
  if e.cancelled then throw "This event was cancelled."
  if !(lower «from»).contains '@' then throw "An answer needs the address it is sent from."
  let times := timeProps e ["RECURRENCE-ID", "DTSTART", "DTEND", "DURATION"]
  let orgProp := ((e.props.find? (·.name == "ORGANIZER")).map (·.only ["CN", "EMAIL", "SENT-BY"])).getD { name := "ORGANIZER", params := #[], value := s!"mailto:{org.address}" }
  let params := #[("PARTSTAT", a.partstat)] ++ (if name.isEmpty then #[] else #[("CN", name)])
  let guest : Line := { name := "ATTENDEE", params, value := s!"mailto:{trim «from»}" }
  let ps : List Line := [{ name := "UID", params := #[], value := rawValue e.uid }, { name := "SEQUENCE", params := #[], value := toString e.sequence },
    { name := "DTSTAMP", params := #[], value := utcStamp now }] ++ times ++ [orgProp, guest]
    ++ (if e.summary.isEmpty then [] else [textProp "SUMMARY" e.summary])
  let ics := calendar (some "REPLY") (zonesFor c times ++ fold "BEGIN:VEVENT" ++ String.join (ps.map Line.write) ++ fold "END:VEVENT")
  let who := if name.isEmpty then trim «from» else name
  let title := if e.summary.isEmpty then "the event" else e.summary
  let (word, did) := match a with | .yes => ("Accepted", "accepted") | .no => ("Declined", "declined") | .maybe => ("Tentative", "tentatively accepted")
  return { to := org.address, subject := s!"{word}: {title}", text := s!"{who} has {did} this invitation: {title}.", ics }

/-! ## Add to calendar -/

/-- The event alone, for the device's calendar: no METHOD (so it is an event, not an invitation), no alarms, no guests
and no organizer. The join link goes in URL, which Apple Calendar shows. -/
def addable (c : Calendar) (e : Event) : String :=
  let times := timeProps e ["DTSTART", "DTEND", "DURATION", "RRULE", "RDATE", "EXDATE", "RECURRENCE-ID"]
  let simple := fun (n v : String) => ({ name := n, params := #[], value := v } : Line)
  let ps : List Line := [simple "UID" (rawValue e.uid), simple "DTSTAMP" (utcStamp (e.stamp.getD 0))] ++ times
    ++ (if e.sequence > 0 then [simple "SEQUENCE" (toString e.sequence)] else [])
    ++ [textProp "SUMMARY" e.summary]
    ++ (if e.place.isEmpty then [] else [textProp "LOCATION" e.place])
    ++ (if e.description.isEmpty then [] else [textProp "DESCRIPTION" e.description])
    ++ (match e.links[0]? with | some l => [simple "URL" l.url] | none => [])
    ++ (if e.status == "TENTATIVE" then [simple "STATUS" "TENTATIVE"] else [])
  calendar none (zonesFor c times ++ fold "BEGIN:VEVENT" ++ String.join (ps.map Line.write) ++ fold "END:VEVENT")

/-! ## Versions (CAL-01) -/

/-- One invitation of a UID, as one message brought it. -/
structure Copy where
  event : Event
  method : String
  /-- The address the message came from. -/
  sender : String
  /-- Whether the receiving server proved that address (SPF or DKIM aligned with it). -/
  proven : Bool
  deriving Inhabited

/-- An answer, a counter or a refresh is about an event, and is not a version of it. -/
def Copy.isVersion (c : Copy) : Bool := !["REPLY", "COUNTER", "REFRESH", "DECLINECOUNTER"].contains c.method

def Copy.isCancel (c : Copy) : Bool := c.method == "CANCEL" || c.event.cancelled

def Copy.organizer (c : Copy) : String := ((c.event.organizer.map fun o => lower o.address)).getD ""

/-- From the organizer, by an address the receiving server proved: theirs, their EMAIL, or the SENT-BY they named. -/
def Copy.tied (c : Copy) : Bool :=
  c.proven && match c.event.organizer with
    | none => false
    | some o => (o.addresses ++ (if o.sentBy.isEmpty then [] else [lower o.sentBy])).contains (lower (trim c.sender))

/-- Higher SEQUENCE first, then the later DTSTAMP, then a cancellation over a request of the same moment. -/
def Copy.key (c : Copy) : Nat :=
  let s := min (((c.event.stamp.getD 0) / 1000).toNat) (2 ^ 44 - 1)
  (c.event.sequence * 2 ^ 44 + s) * 2 + (if c.isCancel then 1 else 0)

inductive Verdict where
  | current
  | cancelled
  /-- A newer version or a cancellation is there: `overtakenBy` says which. -/
  | overtaken
  /-- Not tied to the organizer: shown as a claim, and changing nothing. -/
  | claim
  /-- An answer or the like, not a version. -/
  | notVersion
  deriving Repr, BEq, DecidableEq

def best (l : List Nat) : Nat := l.foldr max 0

/-- The copies that can overtake `c`: versions from the same organizer, tied to them. A copy tied to someone else,
even one who names themself organizer, is a chain of its own and changes nothing here. -/
def peers (cs : List Copy) (c : Copy) : List Copy :=
  cs.filter fun d => d.isVersion && d.tied && d.organizer == c.organizer

/-- The newest key among the copies that can overtake `c` on its own date, or the series. -/
def newestIn (cs : List Copy) (c : Copy) : Nat := best (((peers cs c).filter (·.event.scope == c.event.scope)).map (·.key))

/-- The newest cancellation of the whole series, which ends every date of it that came before. -/
def endedIn (cs : List Copy) (c : Copy) : Nat := best (((peers cs c).filter fun d => d.event.scope == "" && d.isCancel).map (·.key))

/-- What a copy is among all copies of its UID. Only the set matters, never the order (`verdict_perm`). A change to one
date of a series is overtaken only by a newer one of that date, or by the series being cancelled after it. -/
def verdict (cs : List Copy) (c : Copy) : Verdict :=
  if !c.isVersion then .notVersion
  else if !c.tied then .claim
  else if c.event.scope != "" && endedIn cs c > c.key then .overtaken
  else if c.key < newestIn cs c then .overtaken
  else if c.isCancel then .cancelled
  else .current

/-- The copy that overtook `c`, by its place in `cs`. -/
def overtakenBy (cs : List Copy) (c : Copy) : Option Nat :=
  let isPeer := fun (d : Copy) => d.isVersion && d.tied && d.organizer == c.organizer
  if verdict cs c != .overtaken then none
  else if c.event.scope != "" && endedIn cs c > c.key then
    cs.findIdx? fun d => isPeer d && d.event.scope == "" && d.isCancel && d.key == endedIn cs c
  else cs.findIdx? fun d => isPeer d && d.event.scope == c.event.scope && d.key == newestIn cs c

/-- Two people, each proven, each naming themself organizer of this UID: worth saying beside the claim. -/
def contested (cs : List Copy) : Bool :=
  ((cs.filter fun c => c.isVersion && c.tied).map (·.organizer)).eraseDups.length > 1

def verdictWords : Verdict → String
  | .current => ""
  | .cancelled => "This event was cancelled."
  | .overtaken => "A newer version of this invitation came. Open it to see the event as it is now."
  | .claim => "This could not be tied to the event's organizer, so it changes nothing about the event."
  | .notVersion => ""

theorem best_perm {a b : List Nat} (h : a.Perm b) : best a = best b := by
  unfold best
  induction h with
  | nil => rfl
  | cons x _ ih => simp [List.foldr, ih]
  | swap x y l => simp only [List.foldr]; omega
  | trans _ _ ih1 ih2 => exact ih1.trans ih2

theorem newestIn_perm {a b : List Copy} (h : a.Perm b) (c : Copy) : newestIn a c = newestIn b c :=
  best_perm (((h.filter _).filter _).map _)

theorem endedIn_perm {a b : List Copy} (h : a.Perm b) (c : Copy) : endedIn a c = endedIn b c :=
  best_perm (((h.filter _).filter _).map _)

/-- The order in which copies arrived, or are given, changes no verdict. -/
theorem verdict_perm {a b : List Copy} (h : a.Perm b) (c : Copy) : verdict a c = verdict b c := by
  simp only [verdict, newestIn_perm h c, endedIn_perm h c]

/-- Nor which copy is newest. -/
theorem newest_perm {a b : List Copy} (h : a.Perm b) : best (a.map Copy.key) = best (b.map Copy.key) :=
  best_perm (h.map _)

end Vault.Invite
