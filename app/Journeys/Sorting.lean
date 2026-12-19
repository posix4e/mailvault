import Journeys.Writing

/-! # Sorting: what looks like phishing, an address set aside, a sender blocked, and an invitation answered -/

namespace Day
open LeanNative LeanNative.Journey LeanNative.Journey.English

private def lines (ls : List String) : String := "\r\n".intercalate ls ++ "\r\n"

/-- Mail whose sender the receiving server proved, with a calendar's invitation in it. -/
def invitation (version hour : Nat) : String := lines
  ["Authentication-Results: mx.cloudflare.net; dkim=pass header.d=studio-ruiz.example header.s=s1; spf=pass smtp.mailfrom=studio-ruiz.example; dmarc=pass header.from=studio-ruiz.example",
   "From: Ana Ruiz <ana@studio-ruiz.example>", "To: alex@mail.example", s!"Subject: Logo review, version {version}", s!"Message-ID: <logo-{version}@studio-ruiz.example>", "Date: Wed, 16 Dec 2026 12:00:00 +0000", "MIME-Version: 1.0",
   "Content-Type: multipart/mixed; boundary=\"b\"", "", "--b", "Content-Type: text/plain; charset=utf-8", "", "Let us look at the logos together.", "--b", "Content-Type: text/calendar; method=REQUEST; charset=utf-8", "",
   "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Studio//EN", "METHOD:REQUEST", "BEGIN:VEVENT", "UID:logo-review@studio-ruiz.example", s!"SEQUENCE:{version}", "DTSTAMP:20261201T100000Z",
   s!"DTSTART;TZID=Asia/Tokyo:20270114T{hour}0000", s!"DTEND;TZID=Asia/Tokyo:20270114T{hour}3000", "SUMMARY:Logo review", "LOCATION:Dock 4", "ORGANIZER;CN=Ana Ruiz:mailto:ana@studio-ruiz.example",
   "ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:alex@mail.example", "END:VEVENT", "END:VCALENDAR", "--b--"]

def pretender : String := lines
  ["From: Accounts <alex@mail.example>", "To: alex@mail.example", "Subject: Your mailbox will be closed", "Message-ID: <closed@evil.example>", "Date: Wed, 16 Dec 2026 12:00:00 +0000", "Content-Type: text/plain; charset=utf-8", "",
   "Confirm your password at https://mail.example.evil.example/login today."]

/-- Mail whose sender asks that such mail be refused, and which fails its checks at the server that received it. -/
def failing : String := lines
  ["Authentication-Results: mx.cloudflare.net; dkim=none; spf=fail smtp.mailfrom=paypa1.example; dmarc=fail policy.dmarc=reject header.from=paypa1.example",
   "From: PayPal <service@paypa1.example>", "To: alex@mail.example", "Subject: Your account is on hold", "Message-ID: <hold@paypa1.example>", "Date: Wed, 16 Dec 2026 12:30:00 +0000",
   "Content-Type: text/plain; charset=utf-8", "", "Sign in to keep it."]

def sorting (start : IO System) : Journey :=
  journey "Sorting and answering"
    "Alex is warned of mail that pretends to come from them, moves it to Junk and takes that back, sets an address aside, blocks a sender, and answers an invitation that is then changed."
    (slug := "sorting")
  where
    let mail ← start

    step "Mail that claims to be from Alex's own address is labelled 'Phishing?', and opened it 'Looks like phishing' and says why [JUNK-09]" do
      mail.deliver "x@evil.example" "alex@mail.example" pretender
      mail.openOn { new := true }
      unlock mail
      reads "16 messages" 120
      settled 60
      reads "Phishing?" 90
      see "Phishing?"
      checkpoint "01-labelled" "'Your mailbox will be closed' is labelled 'Phishing?'"
      openMessage "Your mailbox will be closed"
      reads "Looks like phishing" 30
      checkpoint "02-why" "It says 'Looks like phishing'"
      back

    step "'Move 2 to Junk' asks, takes exactly those, and 'Undo' brings them back to '16 messages' [JUNK-04]" do
      click "Move 2 to Junk"
      reads "Move 2 to Junk?"
      click (Find.alert "Move 2 to Junk")
      reads "14 messages" 30
      gone "Your mailbox will be closed"
      click "Undo"
      reads "16 messages" 30
      reads "Your mailbox will be closed"

    step "An address 'Set aside' takes its mail out of the Inbox into a box of its own, and 'Release' returns it" do
      openMessage "Quote for 500 units, matte finish"
      findDown (.button "Sender and address") "Sender and address"
      click "Sender and address"
      findDown (.button "Set info@labels.example aside in a box") "Set info@labels.example aside in a box"
      click "Set info@labels.example aside in a box"
      click (Find.alert "Set aside")
      pause 3
      back
      reads "15 messages" 60
      goTo "info@labels.example"
      reads "Quote for 500 units, matte finish" 30
      checkpoint "03-box" "'info@labels.example' lists a message from 'Ola Berg'"
      back
      click "Settings"
      findDown (.button "Boxes · 1") "Boxes · 1"
      click "Boxes · 1"
      click "Release"
      click (Find.alert "Release")
      reads "No address is set aside." 60
      back
      back
      reads "16 messages" 60

    step "A sender blocked: its mail is in Junk from then on, and 'Contacts and blocked' shows it [JUNK-06]" do
      openMessage "Trade confirmation"
      findDown (.button "Sender and address") "Sender and address"
      click "Sender and address"
      findDown (.button "Block alerts@broker.example") "Block alerts@broker.example"
      click "Block alerts@broker.example"
      reads "Block alerts@broker.example?"
      click (Find.alert "Block")
      reads "15 messages" 60
      mail.deliver "alerts@broker.example" "alex@mail.example" (lines ["From: Brokerage <alerts@broker.example>", "To: alex@mail.example", "Subject: Another trade", "Message-ID: <another@broker.example>", "", "Hello."])
      leaveAndReturn
      reads "15 messages"
      goTo "Junk"
      reads "Another trade" 40
      back
      click "Settings"
      findDown (.button "Contacts and blocked · 1 blocked") "Contacts and blocked · 1 blocked"
      click "Contacts and blocked · 1 blocked"
      reads "alerts@broker.example"
      reads "1 message caught" 30
      checkpoint "04-blocked" "'alerts@broker.example' is blocked, with '1 message caught'"
      back
      back

    step "An invitation shows its time here and 'Thursday 15:00 in Tokyo', and 'Yes' goes to its organizer [CAL-04]" do
      mail.deliver "ana@studio-ruiz.example" "alex@mail.example" (invitation 1 15)
      leaveAndReturn
      reads "16 messages" 60
      openMessage "Logo review, version 1"
      reads "Logo review" 40
      reads "Thursday 15:00 in Tokyo"
      reads "Dock 4"
      reads "Organized by Ana Ruiz"
      checkpoint "05-invitation" "'Logo review' is at 'Dock 4', with 'Yes', 'Maybe' and 'No'"
      click "Yes"
      readsFrom "Your answer, Yes, is on its way."
      left mail 1 ["Accepted: Logo review", "text/calendar; method=REPLY", "ana@studio-ruiz.example"]
      readsFrom "You answered Yes." 60
      back

    step "When it is changed, the first says that 'A newer version' came, and opens it [CAL-01]" do
      mail.deliver "ana@studio-ruiz.example" "alex@mail.example" (invitation 2 16)
      leaveAndReturn
      openMessage "Logo review, version 1"
      readsFrom "A newer version of this invitation came." 40
      checkpoint "06-newer" "'A newer version of this invitation came.'"
      click "Open the newer one"
      reads "Logo review, version 2" 40
      offers "Maybe"
      back

    step "Mail that fails its sender's own checks is in 'Junk' as it comes and says why, and one tap takes it out [JUNK-11]" do
      mail.deliver "service@paypa1.example" "alex@mail.example" failing
      leaveAndReturn
      goTo "Junk"
      openMessage "Your account is on hold"
      reads "In Junk: It failed its sender's own checks." 30
      checkpoint "07-failed" "It says 'In Junk: It failed its sender's own checks.' with 'Not junk'"
      click "Not junk"
      pause 2
      back
      gone "Your account is on hold"

end Day
