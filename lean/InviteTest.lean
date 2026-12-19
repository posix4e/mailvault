import Vault.Invite

/-! # Invitations, on the Mac: `lake exe invitetest`

Made-up invitations with the shape Google, Outlook and Apple give them (test/fixtures/invite), RFC 5545's own examples,
clock changes on both sides of the equator, and broken and hostile parts. Most titles show a part of an entry: the
screens are built elsewhere. -/

open Vault.Invite

structure S where
  bad : Nat := 0

def check (what : String) (ok : Bool) : StateT S IO Unit := do
  IO.println s!"{if ok then "ok  " else "FAIL"} {what}"
  unless ok do modify fun s => { s with bad := s.bad + 1 }

def fixture (name : String) : IO ByteArray := do
  for dir in ["../test/fixtures/invite", "test/fixtures/invite"] do
    if ← System.FilePath.pathExists s!"{dir}/{name}" then return ← IO.FS.readBinFile s!"{dir}/{name}"
  throw (IO.userError s!"no fixture {name}")

/-- A UTC time as RFC 5545 writes it, in milliseconds. -/
def utc (s : String) : Int := match whenOf s "" "" with | some (.utc t) => t | _ => -1

def known (r : Option Resolved) : Option Int := match r.map (·.instant) with | some (Instant.known t _) => some t | _ => none
def startOf (c : Calendar) (i : Nat) : Option Int := (c.events[i]?.bind (·.startAt c)) |> known

def OWNER : List String := ["alex@mine.example", "alex@vault.example"]
def NOW : Int := 1797336000000 -- Tue 15 Dec 2026, 12:00 UTC

/-- The octets of each written line, and whether every break is CRLF. -/
def octets (s : String) : List Nat × Bool :=
  let ls := s.splitOn "\r\n"
  ((ls.map (·.utf8ByteSize)), !(s.contains '\n' && (s.replace "\r\n" "").contains '\n') && !(s.replace "\r\n" "").contains '\r')

def copy (c : Calendar) (sender : String) (proven := true) : Copy :=
  { event := c.events[0]!, method := c.method, sender, proven }

/-- Every order of a short list. -/
def orders : List α → List (List α)
  | [] => [[]]
  | x :: xs => (orders xs).flatMap fun o => (List.range (o.length + 1)).map fun i => o.take i ++ [x] ++ o.drop i

def tests : StateT S IO Unit := do
  check "a UTC time reads as the instant it names" (utc "20261215T120000Z" == NOW)

  -- Google: a request, its update, its cancellation
  let gReq := read (← fixture "google-request.ics")
  let gUpd := read (← fixture "google-update.ics")
  let gCan := read (← fixture "google-cancel.ics")
  let g := gReq.events[0]!
  check "CAL-06: Google's request reads whole, its alarm and X- lines passed over" (gReq.method == "REQUEST" && gReq.events.size == 1 && gReq.trouble.isNone && g.uid == "4q7m2k9c1v3b5n8x6z0a2s4d@google.com" && g.sequence == 0)
  check "CAL-03: its time is 10:00 in Los Angeles by the zone it carries, 17:00 UTC in April" (startOf gReq 0 == some (utc "20270415T170000Z") && known (g.endAt gReq) == some (utc "20270415T173000Z"))
  check "CAL-03: the place, unescaped" (g.place == "Room 4B, 2nd floor")
  check "CAL-03: the organizer and the guests, with their answers and what each is" (g.organizer.map (·.address) == some "dana@studio.example" && g.guests.size == 4
    && (g.guests.toList.map fun x => answerWords x.partstat) == ["Yes", "Not answered", "Maybe", "Yes"] && (g.guests.toList.map Guest.kind) == ["", "", "Optional", "Equipment"])
  check "CAL-03: the join link from X-GOOGLE-CONFERENCE first, once, then the others in the description" ((g.links.toList.map (·.url)).take 2 == ["https://meet.google.example/abc-defg-hij", "https://support.google.example/a/users/answer/9282720"] && g.links[0]!.source == "X-GOOGLE-CONFERENCE")
  check "the description keeps its line breaks and its commas" (g.description.startsWith "Quarterly look at the roadmap.\n\nAgenda:\n- Retention\n- Invitations, then questions")
  check "CAL-03: the zone's name to show" (g.zoneName == "America/Los_Angeles" && g.repeats.isNone && !g.allDay)
  check "CAL-03: the part's zone is used, and the device may be asked to compare" (((g.startAt gReq).bind (·.check)) == some ⟨"America/Los_Angeles", utc "20270415T100000Z"⟩)

  -- versions [CAL-01]
  let cs := [copy gReq "dana@studio.example", copy gUpd "Dana@Studio.example", copy gCan "dana@studio.example"]
  check "CAL-01: Google's request, update and cancellation: two overtaken and one cancelled" ((cs.map (verdict cs)) == [.overtaken, .overtaken, .cancelled])
  check "CAL-01: in every order they come, the same" ((orders cs).all fun o => (cs.map (verdict o)) == [.overtaken, .overtaken, .cancelled])
  check "CAL-01: an overtaken one opens the newest" (overtakenBy cs (cs[0]!) == some 2 && overtakenBy cs (cs[2]!) == none)
  let two := cs.take 2
  check "CAL-01: without the cancellation, the update is current" ((two.map (verdict two)) == [.overtaken, .current])
  let sameSeq := { copy gUpd "dana@studio.example" with event := { gUpd.events[0]! with sequence := 0 } }
  check "CAL-01: at the same SEQUENCE the later DTSTAMP wins, as Google sends it" (verdict [copy gReq "dana@studio.example", sameSeq] sameSeq == .current && verdict [sameSeq, copy gReq "dana@studio.example"] (copy gReq "dana@studio.example") == .overtaken)
  let forged := copy gCan "mallory@evil.example"
  check "CAL-01: a cancellation from someone else is a claim, and changes nothing" (verdict (forged :: two) forged == .claim && (two.map (verdict (forged :: two))) == [.overtaken, .current])
  let unproven := copy gCan "dana@studio.example" (proven := false)
  check "CAL-01: so is one in the organizer's name that the receiving server did not prove" (verdict (unproven :: two) unproven == .claim && verdict (unproven :: two) (two[1]!) == .current)
  let selfMade := { copy gCan "mallory@evil.example" with event := { gCan.events[0]! with organizer := some { address := "mallory@evil.example", email := "", name := "", sentBy := "" }, sequence := 99 } }
  check "CAL-01: someone proven who names themself organizer starts a chain of their own, which overtakes nothing" (verdict (selfMade :: two) (two[1]!) == .current && verdict (selfMade :: two) selfMade == .cancelled && contested (selfMade :: two) && !contested two)
  let delegate := { copy gUpd "assistant@studio.example" with event := { gUpd.events[0]! with organizer := some { address := "dana@studio.example", email := "", name := "", sentBy := "assistant@studio.example" } } }
  check "CAL-01: a SENT-BY the organizer named is the organizer's" (delegate.tied && verdict [copy gReq "dana@studio.example", delegate] delegate == .current)
  let answer : Copy := { copy gReq "priya@studio.example" with method := "REPLY" }
  check "CAL-01: an answer is not a version" (verdict (answer :: cs) answer == .notVersion && verdict (answer :: cs) (cs[2]!) == .cancelled)

  -- one date of a series
  let weekly := read (← fixture "google-weekly.ics")
  let moved := read (← fixture "google-weekly-moved.ics")
  let w := weekly.events[0]!
  check "CAL-03: a weekly series in words, until a date in its own zone, with a date left out" (w.repeats == some "Every week on Thursday, until 29 July 2027, with some dates left out")
  let ws := [copy weekly "dana@studio.example", copy moved "dana@studio.example"]
  check "CAL-01: a change to one date does not overtake the series, nor the series it" ((ws.map (verdict ws)) == [.current, .current] && moved.events[0]!.scope != "" && w.scope == "")
  check "CAL-01: the moved date is that Thursday at 15:00, matched by its instant" (moved.events[0]!.scope == s!"T{utc "20270527T220000Z"}" && startOf moved 0 == some (utc "20270527T230000Z"))
  let older := { copy moved "dana@studio.example" with event := { moved.events[0]! with sequence := 0, stamp := some (utc "20270510T000000Z") } }
  check "CAL-01: a newer change of that date overtakes an older one" (verdict (older :: ws) older == .overtaken && overtakenBy (older :: ws) older == some 2)
  let ended := { copy weekly "dana@studio.example" with method := "CANCEL", event := { w with sequence := 5, status := "CANCELLED" } }
  check "CAL-01: cancelling the series after it overtakes the change of one date" (verdict (ended :: ws) (ws[1]!) == .overtaken && overtakenBy (ended :: ws) (ws[1]!) == some 0)

  -- Outlook
  let oReq := read (← fixture "outlook-request.ics")
  let oUpd := read (← fixture "outlook-update.ics")
  let oCan := read (← fixture "outlook-cancel.ics")
  let o := oReq.events[0]!
  check "CAL-06: Outlook's request reads, CRLF and a letter cut in two by its folding" (oReq.trouble.isNone && o.summary == "Revue fournisseur – Contoso : présentation des résultats de l’année écoulée")
  check "CAL-03: its Windows zone, by the rules it carries: 14:00 Eastern is 18:00 UTC after the clocks change" (startOf oReq 0 == some (utc "20270316T180000Z") && o.zone == "Eastern Standard Time" && o.zoneName == "America/New_York")
  check "CAL-03: the Teams link from its X-MICROSOFT line, and none from a line that is not a link" (o.links[0]?.map (·.source) == some "X-MICROSOFT-SKYPETEAMSMEETINGURL" && o.links[0]!.url.startsWith "https://teams.microsoft.example/l/meetup-join/" && o.links.all (fun l => !l.url.contains '>'))
  check "a guest's name with a comma in quotes" ((o.guests.toList.map (·.who.name)) == ["Alex Vault", "Chen, Wei"])
  let os := [copy oCan "marcus.bell@contoso.example", copy oReq "marcus.bell@contoso.example", copy oUpd "marcus.bell@contoso.example"]
  check "CAL-01: Outlook's request, update and cancellation, arriving last first" ((os.map (verdict os)) == [.cancelled, .overtaken, .overtaken] && oCan.events[0]!.cancelled)

  -- Apple
  let aReq := read (← fixture "apple-request.ics")
  let aUpd := read (← fixture "apple-update.ics")
  let aCan := read (← fixture "apple-cancel.ics")
  let a := aReq.events[0]!
  check "CAL-06: Apple's request reads, LF only, DTEND before DTSTART, its zone's DAYLIGHT first" (aReq.trouble.isNone && startOf aReq 0 == some (utc "20271002T170000Z") && known (a.endAt aReq) == some (utc "20271002T203000Z"))
  check "CAL-03: Apple's place has its line break; its summary its accents and emoji" (a.place == "Le Petit Carré\n12 Rue de Rivoli, 75004 Paris" && a.summary == "Dîner de lancement 🎉")
  check "RFC 6868: a quote inside a guest's name" (a.guests[1]!.who.name == "Alex \"AV\" Vault")
  check "CAL-03: Apple's organizer is a relay, with the person's own address beside it" (a.organizer.map (·.email) == some "elodie@icloud.example" && (a.organizer.map (·.address)).any (·.endsWith "@imip.me.example"))
  let late := ((decode (← fixture "apple-request.ics")).replace "20271002T190000" "20271027T100000").replace "20271002T223000" "20271031T100000"
  let lateCal := readText late
  check "CAL-03: Paris keeps summer time until the last Sunday of October, not the one before" (startOf lateCal 0 == some (utc "20271027T080000Z") && known (lateCal.events[0]!.endAt lateCal) == some (utc "20271031T090000Z"))
  let as := [copy aUpd "elodie@icloud.example", copy aCan "elodie@icloud.example", copy aReq "elodie@icloud.example"]
  check "CAL-01: Apple's versions, from the address in EMAIL" ((as.map (verdict as)) == [.overtaken, .cancelled, .overtaken])

  -- the owner among the guests
  check "CAL-04: the owner is found whatever the case Google wrote" (g.mine OWNER == .guest 1 false)
  check "CAL-04: and at an address with a +tag, which is said" (a.mine OWNER == .guest 1 true && mineWords (a.mine OWNER) != "")
  check "CAL-04: when none of the owner's addresses is a guest, it says so" (g.mine ["someone@else.example"] == .none && mineWords .none == "None of your addresses is among its guests.")

  -- the answer [CAL-04]
  match reply gReq g .yes "Alex@Mine.example" "Alex Vault" NOW with
  | .error e => check s!"CAL-04: Google's invitation can be answered ({e})" false
  | .ok r =>
    check "CAL-04: the answer goes to the organizer, with words a person reads" (r.to == "dana@studio.example" && r.subject == "Accepted: Roadmap sync" && r.text == "Alex Vault has accepted this invitation: Roadmap sync." && r.contentType == "text/calendar; method=REPLY; charset=UTF-8")
    let back := readText r.ics
    let e := back.events[0]!
    check "CAL-04: read back, it is a REPLY of that UID and SEQUENCE, with one guest, who said yes" (back.method == "REPLY" && back.events.size == 1 && e.uid == g.uid && e.sequence == g.sequence
      && e.guests.size == 1 && e.guests[0]!.partstat == "ACCEPTED" && e.guests[0]!.who.address == "Alex@Mine.example" && e.organizer.map (·.address) == some "dana@studio.example")
    check "CAL-04: it is stamped now, and carries the zone its times name" (e.stamp == some NOW && startOf back 0 == startOf gReq 0 && back.zones.size == 1)
    check "CAL-04: it has no alarm, no other guest and nothing of the description" (!(r.ics.contains "VALARM") && !(r.ics.contains "priya") && !(r.ics.contains "Quarterly"))
    let (ls, crlf) := octets r.ics
    check "CAL-04: every line is at most 75 octets and ends in CRLF" (ls.all (· ≤ 75) && crlf)
  match reply oReq o .no "alex@mine.example" "" NOW, reply oReq o .maybe "alex@mine.example" "" NOW with
  | .ok no, .ok maybe =>
    check "CAL-04: No and Maybe, for Outlook" (no.subject.startsWith "Declined: " && maybe.subject.startsWith "Tentative: " && (readText maybe.ics).events[0]!.guests[0]!.partstat == "TENTATIVE"
      && (readText no.ics).events[0]!.guests[0]!.partstat == "DECLINED" && (readText no.ics).events[0]!.sequence == 2)
    check "CAL-04: Outlook's long summary is folded between letters, and reads back the same" ((readText no.ics).events[0]!.summary == o.summary && (octets no.ics).2 && (octets no.ics).1.all (· ≤ 75))
  | _, _ => check "CAL-04: Outlook's invitation can be answered" false
  match reply moved moved.events[0]! .yes "alex@mine.example" "" NOW with
  | .ok r =>
    let e := (readText r.ics).events[0]!
    check "CAL-04: an answer to one date of a series names that date, as written" (e.scope == moved.events[0]!.scope && r.ics.contains "RECURRENCE-ID;TZID=America/Los_Angeles:20270527T150000")
  | .error _ => check "CAL-04: one date of a series can be answered" false
  match reply aReq a .yes "alex+dinner@mine.example" "Alex Vault" NOW with
  | .ok r =>
    check "CAL-04: Apple's answer goes to its relay, keeping the EMAIL it named" (r.to.endsWith "@imip.me.example" && r.ics.contains "EMAIL=elodie@icloud.example" && (readText r.ics).events[0]!.guests[0]!.who.address == "alex+dinner@mine.example")
  | .error _ => check "CAL-04: Apple's invitation can be answered" false
  check "CAL-04: a cancelled event asks for no answer" (match reply gCan gCan.events[0]! .yes "alex@mine.example" "" NOW with | .error e => e == "This event was cancelled." | .ok _ => false)
  let noUid := readText "BEGIN:VCALENDAR\nMETHOD:REQUEST\nBEGIN:VEVENT\nDTSTART:20270101T100000Z\nSUMMARY:x\nORGANIZER:mailto:o@x.example\nEND:VEVENT\nEND:VCALENDAR"
  check "CAL-04: nor one without a UID, which is said" ((match reply noUid noUid.events[0]! .yes "alex@mine.example" "" NOW with | .error e => e.contains "UID" | .ok _ => false) && noUid.events[0]!.problems.any (·.contains "UID"))
  let published := readText "BEGIN:VCALENDAR\nMETHOD:PUBLISH\nBEGIN:VEVENT\nUID:p\nDTSTART:20270101T100000Z\nORGANIZER:mailto:o@x.example\nEND:VEVENT\nEND:VCALENDAR"
  check "CAL-04: nor a published event" ((reply published published.events[0]! .yes "alex@mine.example" "" NOW) matches .error _)
  let long : Line := { name := "SUMMARY", params := #[], value := String.join (List.replicate 40 "日本語🎉é") }
  let folded := long.write
  check "folding at 75 octets never cuts a letter, and unfolds to the line" ((octets folded).1.all (· ≤ 75) && (folded.splitOn "\r\n").all (fun l => (String.fromUTF8? l.toUTF8).isSome) && (parseLine (decode (lines folded.toUTF8).1[0]!)) == some long)

  -- Add to calendar
  let add := addable gReq g
  let back := readText add
  check "CAL-03: Add to calendar: no METHOD, no alarm, no guests, no organizer, no X- lines" (!(add.contains "METHOD") && !(add.contains "VALARM") && !(add.contains "ATTENDEE") && !(add.contains "ORGANIZER") && !(add.contains "X-GOOGLE") && !(add.contains "X-MICROSOFT"))
  check "CAL-03: Add to calendar: the same event at the same time, its zone with it, its link in URL" (back.method == "" && back.events.size == 1 && startOf back 0 == startOf gReq 0 && back.events[0]!.summary == g.summary
    && back.events[0]!.place == g.place && back.events[0]!.links[0]!.url == "https://meet.google.example/abc-defg-hij" && back.zones.size == 1 && back.events[0]!.uid == g.uid)
  let addW := readText (addable weekly w)
  check "CAL-03: Add to calendar keeps how it repeats" (addW.events[0]!.repeats == w.repeats && (octets (addable aReq a)).1.all (· ≤ 75))

  -- clock changes, north and south
  let la := read (← fixture "los-angeles.ics")
  check "CAL-03: Los Angeles in March: before, inside the hour that does not happen, after" ((List.range 3).map (startOf la) == [some (utc "20270314T093000Z"), some (utc "20270314T103000Z"), some (utc "20270314T160000Z")])
  check "CAL-03: Los Angeles in November: the hour that happens twice is the first, then standard time" ([3, 4].map (startOf la) == [some (utc "20271107T083000Z"), some (utc "20271107T170000Z")])
  for (file, how) in [("sydney-rrule.ics", "a yearly rule"), ("sydney-rdate.ics", "RDATEs")] do
    let sy := read (← fixture file)
    check s!"CAL-03: Sydney in October by {how}: 01:30, the missing 02:30, and 09:00 in summer time" ((List.range 3).map (startOf sy) == [some (utc "20271002T153000Z"), some (utc "20271002T163000Z"), some (utc "20271002T220000Z")])
    check s!"CAL-03: Sydney in April by {how}: the repeated 02:30 is the first, 09:00 is standard time" ([3, 4].map (startOf sy) == [some (utc "20270403T153000Z"), some (utc "20270403T230000Z")])
  let ny := read (← fixture "rfc5545-new-york.ics")
  check "CAL-03: RFC 5545's New York: after the 1975 RDATE, before it, and under a rule that has ended" ((List.range 3).map (startOf ny) == [some (utc "19750301T160000Z"), some (utc "19750101T170000Z"), some (utc "19850601T160000Z")])
  check "CAL-06: RFC 5545's events: a time in UTC, and days" (startOf ny 3 == some (utc "19970903T163000Z") && ny.events[4]!.allDay && ny.events[4]!.repeats == some "Every year on 2 November")
  let jazz := ny.events[5]!
  check "CAL-03: a festival of days is those dates in every zone, its end the day after the last" ((jazz.startAt ny).map (·.instant) == some (.day ⟨2007, 6, 28⟩) && (jazz.endAt ny).map (·.instant) == some (.day ⟨2007, 7, 9⟩))
  let oneDay := readText "BEGIN:VEVENT\nUID:d\nDTSTART;VALUE=DATE:20270101\nSUMMARY:New Year\nEND:VEVENT"
  check "CAL-03: a day with no end is that day alone" ((oneDay.events[0]!.endAt oneDay).map (·.instant) == some (.day ⟨2027, 1, 2⟩))

  -- zones by name
  let byName := fun (tzid : String) => (resolve #[] (.wall (utc "20270601T090000Z") tzid)).instant
  let w9 := utc "20270601T090000Z"
  check "CAL-03: a Windows name with no zone in the part asks the device by the name it knows" (byName "\"Pacific Standard Time\"" == .ask ⟨"America/Los_Angeles", w9⟩)
  check "CAL-03: so does Outlook's display name, and a path from Mozilla" (byName "(UTC-06:00) Central Time (US & Canada)" == .ask ⟨"America/Chicago", w9⟩ && byName "/mozilla.org/20050126_1/Europe/Berlin" == .ask ⟨"Europe/Berlin", w9⟩)
  check "CAL-03: an offset in the name alone is taken as that offset" (byName "(UTC+05:30) Custom zone" == .known (w9 - 5 * HOUR - 30 * MINUTE) .fixedOffset)
  check "CAL-03: a zone nobody knows is said to be unknown, its clock as written" (byName "Mars/Olympus_Mons" == .unknown "Mars/Olympus_Mons" w9)
  check "CAL-03: UTC by any of its names needs no asking" (byName "Etc/UTC" == .known w9 .utc && byName "GMT" == .known w9 .utc && byName "(UTC) Coordinated Universal Time" == .known w9 .utc)
  check "CAL-03: a floating time is said to be one" ((resolve #[] (.floating w9)).instant == .floating w9)
  let bad := readText "BEGIN:VCALENDAR\nBEGIN:VTIMEZONE\nTZID:Europe/Paris\nBEGIN:STANDARD\nDTSTART:19701025T030000\nRRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=SU;BYSETPOS=-1\nTZOFFSETFROM:+0200\nTZOFFSETTO:+0100\nEND:STANDARD\nEND:VTIMEZONE\nBEGIN:VEVENT\nUID:z\nDTSTART;TZID=Europe/Paris:20270601T090000\nEND:VEVENT\nEND:VCALENDAR"
  let br := (bad.events[0]!.startAt bad).get!
  check "CAL-03: a zone in the part with a rule not understood is not guessed: the device is asked, and that is said" (br.instant == .ask ⟨"Europe/Paris", w9⟩ && br.note != "" && bad.notes.any (·.contains "time zone"))
  let odd := readText "BEGIN:VCALENDAR\nBEGIN:VTIMEZONE\nTZID:Europe/Paris\nBEGIN:STANDARD\nDTSTART:19700101T000000\nTZOFFSETFROM:+0530\nTZOFFSETTO:+0530\nEND:STANDARD\nEND:VTIMEZONE\nBEGIN:VEVENT\nUID:z\nDTSTART;TZID=Europe/Paris:20270601T090000\nEND:VEVENT\nEND:VCALENDAR"
  let orr := (odd.events[0]!.startAt odd).get!
  check "CAL-03: where the part's zone and its name disagree, the part's is taken, and the note says which and why"
    (orr.instant == .known (w9 - 5 * HOUR - 30 * MINUTE) .partZone && (orr.check.bind fun q => zoneNote q (w9 - (w9 - 5 * HOUR - 30 * MINUTE)) (2 * HOUR)).any (·.contains "The invitation's are shown")
      && (orr.check.bind fun q => zoneNote q (5 * HOUR + 30 * MINUTE) (5 * HOUR + 30 * MINUTE)).isNone)

  -- asking the device, step by step: as the part's zone would answer
  let laZone := la.zones[0]!
  let device := fun (t : Int) => (offsetAt (laZone.onsets (dayOf (t.fdiv DAY)).y) t).getD 0
  let rec ask (q : ZoneAsk) (said : List Int) : Nat → Option Int
    | 0 => none
    | n + 1 => match q.step said with | .done t => some t | .ask t => ask q (said ++ [device t]) n
  let walls := ["20270314T013000Z", "20270314T023000Z", "20270314T090000Z", "20271107T013000Z", "20271107T090000Z", "20270601T120000Z"]
  check "CAL-03: asking the device at most three times gives what the zone's own rules give, on both clock changes"
    (walls.all fun s => ask ⟨"America/Los_Angeles", utc s⟩ [] 4 == laZone.resolve (utc s))

  -- repeats in words, RFC 5545's examples among them
  let nyStart := some (When.wall (utc "19970902T090000Z") "America/New_York")
  let say := fun (rule : String) => repeatWords rule nyStart (-4 * HOUR) false false
  check "CAL-03: Every week on Tuesday, until 3 March 2027" (repeatWords "FREQ=WEEKLY;UNTIL=20270303T235959Z;BYDAY=TU" (some (.utc (utc "20270105T150000Z"))) 0 false false == "Every week on Tuesday, until 3 March 2027")
  check "CAL-03: Every 2nd Thursday of the month, 10 times" (say "FREQ=MONTHLY;COUNT=10;BYDAY=2TH" == "Every 2nd Thursday of the month, 10 times")
  check "CAL-03: RFC 5545: daily for 10 occurrences; every other day" (say "FREQ=DAILY;COUNT=10" == "Every day, 10 times" && say "FREQ=DAILY;INTERVAL=2" == "Every 2 days")
  check "CAL-03: RFC 5545: daily until 24 December 1997 at midnight UTC is the 23rd in New York" (say "FREQ=DAILY;UNTIL=19971224T000000Z" == "Every day, until 23 December 1997")
  check "CAL-03: RFC 5545: every other week, from its start's weekday" (say "FREQ=WEEKLY;INTERVAL=2;WKST=SU" == "Every 2 weeks on Tuesday")
  check "CAL-03: RFC 5545: weekly on Tuesday and Thursday; every other week on three days"
    (say "FREQ=WEEKLY;UNTIL=19971007T000000Z;WKST=SU;BYDAY=TU,TH" == "Every week on Tuesday and Thursday, until 6 October 1997"
      && say "FREQ=WEEKLY;INTERVAL=2;UNTIL=19971224T000000Z;WKST=SU;BYDAY=MO,WE,FR" == "Every 2 weeks on Monday, Wednesday and Friday, until 23 December 1997")
  check "CAL-03: RFC 5545: the first Friday; the second to last Monday" (say "FREQ=MONTHLY;COUNT=10;BYDAY=1FR" == "Every 1st Friday of the month, 10 times" && say "FREQ=MONTHLY;COUNT=6;BYDAY=-2MO" == "Every second to last Monday of the month, 6 times")
  check "CAL-03: weekdays, a day of the month, the last day, a day of the year"
    (say "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR" == "Every weekday" && say "FREQ=MONTHLY;BYMONTHDAY=15" == "Every month on the 15th" && say "FREQ=MONTHLY;BYMONTHDAY=-1" == "Every month on the last day"
      && say "FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU" == "Every year on the last Sunday of March" && say "FREQ=MONTHLY;INTERVAL=3" == "Every 3 months on the 2nd" && say "FREQ=YEARLY;COUNT=1" == "Every year on 2 September, once")
  let notShown := ["FREQ=MONTHLY;INTERVAL=2;COUNT=10;BYDAY=1SU,-1SU", "FREQ=YEARLY;COUNT=10;BYMONTH=6,7", "FREQ=YEARLY;BYDAY=20MO",
    "FREQ=MONTHLY;BYDAY=TU,WE,TH;BYSETPOS=3;COUNT=3", "FREQ=HOURLY;INTERVAL=3;UNTIL=19970902T170000Z", "FREQ=YEARLY;BYMONTH=3;BYDAY=TH",
    "FREQ=MONTHLY;BYDAY=FR;BYMONTHDAY=13", "FREQ=MONTHLY;BYMONTHDAY=-3", "FREQ=DAILY;COUNT=5;UNTIL=19971224T000000Z", "FREQ=WEEKLY;BYDAY=1MO", "FREQ=YEARLY;BYWEEKNO=20;BYDAY=MO", "garbage", "FREQ=DAILY;INTERVAL=0"]
  check "CAL-03: what is not covered says so, never a wrong rule" (notShown.all fun r => say r == NOT_SHOWN)
  check "CAL-03: and so does a repeat that adds dates" (repeatWords "FREQ=DAILY" nyStart 0 true false == NOT_SHOWN)

  -- broken parts [CAL-06]
  let empty := read ByteArray.empty
  check "CAL-06: nothing at all is said to be unreadable" (empty.events.isEmpty && empty.trouble.isSome)
  let junk := read ⟨(List.range 4096).toArray.map fun i => ((i * 7919 + 13) % 256).toUInt8⟩
  check "CAL-06: random bytes are said to be unreadable" (junk.events.isEmpty && junk.trouble.isSome)
  let unclosed := readText "BEGIN:VCALENDAR\nMETHOD:REQUEST\nBEGIN:VEVENT\nUID:u\nSUMMARY:Unfinished\nDTSTART:20270101T100000Z"
  check "CAL-06: a part cut off before its END still gives its event" (unclosed.events.size == 1 && unclosed.events[0]!.summary == "Unfinished" && unclosed.method == "REQUEST")
  let wrongDate := readText "BEGIN:VEVENT\nUID:w\nSUMMARY:Bad date\nDTSTART:20261345T250000\nEND:VEVENT"
  check "CAL-06: a start that is not a date leaves the rest, and says so" (wrongDate.events.size == 1 && wrongDate.events[0]!.start.isNone && wrongDate.events[0]!.problems.any (·.contains "start"))
  let quotes := readText "BEGIN:VEVENT\nUID:q\nDTSTART:20270101T100000Z\nATTENDEE;CN=\"Bob:mailto:bob@x.example\nATTENDEE;CN=Ann:mailto:ann@x.example\nEND:VTODO\nEND:VEVENT"
  check "CAL-06: a line with a quote never closed is passed over, and an END of nothing too" (quotes.events[0]!.guests.size == 1 && quotes.events[0]!.guests[0]!.who.address == "ann@x.example" && quotes.notes.any (·.contains "lines"))
  let nothing := readText "BEGIN:VCALENDAR\nBEGIN:VEVENT\nX-FOO:bar\nEND:VEVENT\nBEGIN:VEVENT\nUID:ok\nSUMMARY:Fine\nEND:VEVENT\nEND:VCALENDAR"
  check "CAL-06: an event with nothing in it is counted, and the other shown" (nothing.events.size == 1 && nothing.unread == 1 && nothing.trouble == some "One event in this invitation could not be read.")
  let crOnly := readText "BEGIN:VEVENT\rUID:cr\rSUMMARY:Old Mac\r  line endings\rDTSTART:20270101T100000Z\rEND:VEVENT\r"
  check "CAL-06: CR alone ends lines too, and a fold with a tab or a space" (crOnly.events[0]!.summary == "Old Mac line endings" && (readText "BEGIN:VEVENT\r\nUID:t\r\nSUMMARY:a\r\n\tb\r\nEND:VEVENT").events[0]!.summary == "ab")
  let esc := readText "BEGIN:VEVENT\nUID:e\nsummary:Lunch\\, then talk\\; bring \\\\ notes\\Nsecond line\ndtstart:20270101T100000Z\nEND:VEVENT"
  check "CAL-06: escapes, and names in lower case" (esc.events[0]!.summary == "Lunch, then talk; bring \\ notes\nsecond line" && esc.events[0]!.start.isSome)
  let backwards := readText "BEGIN:VEVENT\nUID:b\nDTSTART:20270101T100000Z\nDTEND:20270101T090000Z\nEND:VEVENT"
  check "CAL-06: an end before the start is left out and said" (backwards.events[0]!.finish.isNone && backwards.events[0]!.problems.any (·.contains "before"))
  let latin := read ⟨"BEGIN:VEVENT\nUID:l\nSUMMARY:Caf".toUTF8.data ++ #[0xE9] ++ "\nEND:VEVENT".toUTF8.data⟩
  check "CAL-06: a part in Latin-1 reads letter for letter" (latin.events[0]!.summary == "Café")
  let eml ← IO.FS.readFile (if ← System.FilePath.pathExists "../test/fixtures/eml/14.eml" then "../test/fixtures/eml/14.eml" else "test/fixtures/eml/14.eml")
  let part := (eml.splitOn "BEGIN:VCALENDAR")[1]!.splitOn "END:VCALENDAR" |>.head!
  let fourteen := readText ("BEGIN:VCALENDAR" ++ part ++ "END:VCALENDAR")
  check "CAL-06: the server's own sample reads: the UID it marks, 15:00 UTC" (fourteen.events[0]!.uid == "walk-1@ferreira-arch.example" && startOf fourteen 0 == some (utc "20260916T150000Z") && fourteen.events[0]!.place == "14 Quay Street")

  -- hostile, and how long it takes
  let t0 ← IO.monoMsNow
  let huge := read ⟨(Array.replicate (6 * 1024 * 1024) (65 : UInt8))⟩
  let t1 ← IO.monoMsNow
  check s!"CAL-06: 6 MB in one line is cut at 5 MB and read in {t1 - t0} ms" (huge.events.isEmpty && huge.notes.any (·.contains "too long") && t1 - t0 < 3000)
  let many := String.join (List.replicate 120000 "X-A:b\n")
  let t2 ← IO.monoMsNow
  let manyCal := readText ("BEGIN:VEVENT\nUID:m\nSUMMARY:many\n" ++ many ++ "END:VEVENT")
  let t3 ← IO.monoMsNow
  check s!"CAL-06: 120,000 lines stop at 100,000, in {t3 - t2} ms" (manyCal.events.size == 1 && manyCal.notes.any (·.contains "too long") && t3 - t2 < 3000)
  let deep := String.join (List.replicate 50000 "BEGIN:X\n") ++ "BEGIN:VEVENT\nUID:deep\nEND:VEVENT\n"
  let t4 ← IO.monoMsNow
  let deepCal := readText ("BEGIN:VEVENT\nUID:top\nDTSTART:20270101T100000Z\nEND:VEVENT\n" ++ deep)
  let t5 ← IO.monoMsNow
  check s!"CAL-06: 50,000 components never closed, one in another, in {t5 - t4} ms" (deepCal.events.size == 1 && deepCal.events[0]!.uid == "top" && t5 - t4 < 3000)
  let crowd := String.join ((List.range 12000).map fun i => s!"ATTENDEE;CN=G{i}:mailto:g{i}@x.example\n")
  let bigText := String.join (List.replicate 100000 "word ")
  let t6 ← IO.monoMsNow
  let crowdCal := readText ("BEGIN:VEVENT\nUID:c\nDTSTART:20270101T100000Z\nDESCRIPTION:" ++ bigText ++ "\n" ++ crowd ++ "END:VEVENT")
  let t7 ← IO.monoMsNow
  check s!"CAL-06: of 12,000 guests 500 are kept, the rest to 10,000 lines counted, and the others said to be passed over; a 500 KB description is cut to 16,000 letters; in {t7 - t6} ms"
    (crowdCal.events[0]!.guests.size == 500 && crowdCal.events[0]!.moreGuests == MAX_PROPS - 3 - 500 && crowdCal.notes.any (·.contains "passed over") && crowdCal.events[0]!.description.length == MAX_DESCRIPTION + 1)
  let manyEvents := String.join ((List.range 2000).map fun i => s!"BEGIN:VEVENT\nUID:{i}\nDTSTART:20270101T100000Z\nEND:VEVENT\n")
  let t8 ← IO.monoMsNow
  let manyEventsCal := readText manyEvents
  let t9 ← IO.monoMsNow
  check s!"CAL-06: 2,000 events keep 500, and say so, in {t9 - t8} ms" (manyEventsCal.events.size == 500 && manyEventsCal.notes.any (·.contains "first 500"))
  let gBytes ← fixture "outlook-request.ics"
  let t10 ← IO.monoMsNow
  let n := (List.range 1000).foldl (fun n _ => n + (read gBytes).events.size) 0
  let t11 ← IO.monoMsNow
  check s!"Outlook's invitation read 1,000 times in {t11 - t10} ms" (n == 1000)

def main : IO UInt32 := do
  let ((), s) ← tests.run {}
  IO.println (if s.bad == 0 then "invitetest: all hold" else s!"invitetest: {s.bad} FAILED")
  return if s.bad == 0 then 0 else 1
