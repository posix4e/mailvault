/-! # Days and hours, as the device's clock has them

Times are milliseconds since 1970, and `zone` is how far the device's clock is ahead of UTC, in milliseconds. Nothing
here asks the system; the shell is asked for the zone, and for the zone on a day to come (`Perform`). -/

namespace MV

def HOUR : Nat := 3600000
def DAY : Nat := 86400000

/-- Pure fixed-width scalar date/time (6 scalar leaves, auto-unboxed in 2 registers by `compiler.unboxScalars`). -/
structure Civil where
  year : Int32
  month : UInt8
  day : UInt8
  hour : UInt8
  minute : UInt8
  /-- 0 is Sunday -/
  weekday : UInt8
  deriving Repr, BEq, Inhabited

/-- The date and the hour on the device's clock. (The days: Howard Hinnant's `civil_from_days`.) -/
def civil (zone : Int) (t : Nat) : Civil :=
  let ms := (t : Int) + zone
  let days := ms.fdiv DAY
  let rest := (ms.fmod DAY).toNat
  let z := days + 719468
  let era := z.fdiv 146097
  let doe := (z - era * 146097).toNat
  let yoe := (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let doy := doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp := (5 * doy + 2) / 153
  let month := if mp < 10 then mp + 3 else mp - 9
  let year : Int := (yoe : Int) + era * 400 + (if month ≤ 2 then 1 else 0)
  { year := Int32.ofInt year, month := month.toUInt8, day := (doy - (153 * mp + 2) / 5 + 1).toUInt8,
    hour := (rest / HOUR).toUInt8, minute := (rest / 60000 % 60).toUInt8, weekday := ((days + 4).fmod 7).toNat.toUInt8 }

def months : Array String := #["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
def weekdays : Array String := #["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

def two (n : Nat) : String := if n < 10 then s!"0{n}" else toString n
def Civil.weekdayName (c : Civil) : String := weekdays[c.weekday.toNat]!
def Civil.clock (c : Civil) : String := s!"{two c.hour.toNat}:{two c.minute.toNat}"
def Civil.date (c : Civil) : String := s!"{c.day} {months[c.month.toNat - 1]!}"

/-- As a list says it: the time today, the date before, with the year when it is another one. -/
def shortTime (zone : Int) (now t : Nat) : String :=
  let (c, n) := (civil zone t, civil zone now)
  if c.year == n.year && c.month == n.month && c.day == n.day then c.clock
  else if c.year == n.year then c.date else s!"{c.date} {c.year}"

def longTime (zone : Int) (t : Nat) : String :=
  let c := civil zone t
  s!"{weekdays[c.weekday.toNat]!} {c.date} {c.year}, {c.clock}"

/-- `hour` o'clock, `days` days from today. -/
def atHour (zone : Int) (now days hour : Nat) : Nat :=
  let today := ((now : Int) + zone).fdiv DAY
  ((today + days) * DAY + hour * HOUR - zone).toNat

/-- How many days until the next `weekday`: never today. -/
def daysTo (weekday today : Nat) : Nat := let d := (weekday + 7 - today) % 7; if d == 0 then 7 else d

end MV
