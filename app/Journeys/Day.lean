import Journeys.Words

/-! # The walking spec's first journey: a day with the mail

Read it as the spec: it says what a person does and what the screen answers, for any MailVault. What a title cites is
an entry of v3's `docs/SPEC.md`; its phase there (`p3`, the app) is when v3 has to pass this journey. -/

namespace Day
open LeanNative LeanNative.Journey LeanNative.Journey.English

def day (start : IO System) : Journey :=
  journey "A day with the mail"
    "Alex unlocks a new phone, reads while the mail still arrives, and deals with the day: marks a message done and takes that back, snoozes, sweeps the Inbox, keeps one to read, saves an invoice, and locks and signs out."
    (slug := "walking-day")
  where
    let mail ← start

    step "A new phone asks for the 'Passphrase' before it shows anything [KEY-04]" do
      mail.openOn { new := true, slowDownload := true }
      asksPassphrase 120
      reads "Open your vault"
      isDisabled "Unlock"
      checkpoint "01-locked" "The phone says 'Open your vault' over 'Unlock'"

    step "The newest mail, 'Invitation: Site walk-through (revised)', can be read while the rest still arrives [LST-02]" do
      unlock mail
      reads WALK 120
      gone PROOFS 1
      checkpoint "02-first-mail" "'Invitation: Site walk-through (revised)' is listed while 'Fetching mail' runs"
      openMessage WALK
      back

    step "The rest follows, down to 'Proof pages for the autumn catalogue', and the Inbox says '15 messages' [LST-01, LST-04]" do
      reads PROOFS 120
      settled 60
      reads "15 messages"
      checkpoint "03-inbox" "The Inbox lists 'Invitation: Site walk-through (revised)' under '15 messages'"

    step "'Done' from a message's menu leaves '14 messages', and 'Undo' brings it back, also after new mail was fetched [ACT-02]" do
      holdRow PROOFS "Done"
      offers "Snooze"
      offers "To read"
      checkpoint "04-row-menu" "The message's menu offers 'Done' and 'Snooze'"
      click "Done"
      reads "14 messages"
      gone PROOFS
      -- from far down the list, without going anywhere: v1's was out of sight here
      checkpoint "05-done" "The Inbox offers 'Undo' where it stands"
      leaveAndReturn
      click "Undo"
      reads "15 messages"
      reads PROOFS

    step "'Snooze' asks 'When should this come back?', offers 'Tomorrow' at '08:00', and 'Undo' brings it back [LIFE-06]" do
      holdRow PROOFS "Snooze"
      click "Snooze"
      reads "When should this come back?"
      readsFrom "Tomorrow · 08:00"
      checkpoint "06-snooze" "It asks 'When should this come back?' and offers 'Tomorrow'"
      chooseIn "When should this come back?" (starting "Tomorrow") "Tomorrow"
      reads "14 messages"
      click "Undo"
      reads "15 messages"
      openMessage PROOFS
      act "Snooze"
      chooseIn "When should this come back?" (starting "Tomorrow") "Tomorrow"
      reads "14 messages"
      click "Undo"
      reads "15 messages"

    step "'Sign out' asks first and says 'Lock keeps it'; 'Cancel' changes nothing [SET-05]" do
      click "Settings"
      findDown (.button "Sign out") "Sign out"
      click "Sign out"
      reads "Sign out?"
      see "Lock keeps it"
      checkpoint "07-sign-out-asked" "'Sign out?' asks first and offers 'Cancel'"
      click (Find.alert "Cancel")
      gone "Sign out?"
      back
      reads "15 messages"

    step "'Done all' asks 'Mark 15 done?' and leaves '0 messages'; one 'Undo' brings back '15 messages' [ACT-06]" do
      leaveAndReturn
      click "Done all"
      reads "Mark 15 done?"
      checkpoint "08-done-all" "It asks 'Mark 15 done?' and offers 'Mark done'"
      click (Find.alert "Mark done")
      reads "15 marked done" 60
      reads "0 messages" 90
      checkpoint "09-swept" "The Inbox says '15 marked done' and '0 messages'"
      click "Undo"
      reads "15 messages" 90
      reads PROOFS

    step "'To read' keeps a message in the Inbox and lists it under 'To read', until 'Not to read' [ACT-08]" do
      openMessage PROOFS
      act "To read"
      back
      reads "15 messages"
      goTo "To read"
      reads "1 message"
      checkpoint "10-to-read" "'To read' lists 'Proof pages for the autumn catalogue' under '1 message'"
      openMessage PROOFS
      act "Not to read"
      back
      gone PROOFS 30
      back
      reads "15 messages"

    step "The attachment of 'Invoice 2026-0912' is saved, and then offers 'Share invoice-2026-0912.pdf' [LST-15]" do
      openMessage INVOICE
      findDown (.button "Save") "Save"
      click "Save"
      offers "Share invoice-2026-0912.pdf" 30
      checkpoint "11-attachment" "The attachment offers 'Share invoice-2026-0912.pdf'"
      back

    step "Opened again, the app goes straight to '15 messages' [KEY-07]" do
      mail.openOn {}
      reads "15 messages" 60
      seeNo (Find.field "Passphrase") (within := 1)

    step "'Lock' hides everything behind the 'Passphrase', and unlocking shows the same '15 messages' [KEY-08]" do
      click "Settings"
      findDown (.button "Lock") "Lock"
      click "Lock"
      asksPassphrase 20
      gone PROOFS 1
      checkpoint "12-locked" "The phone says 'Open your vault' again"
      unlock mail
      reads PROOFS 120
      reads "15 messages" 60

    step "'Sign out', confirmed, leaves nothing but the 'Passphrase' [KEY-09]" do
      click "Settings"
      findDown (.button "Sign out") "Sign out"
      click "Sign out"
      click (Find.alert "Sign out")
      asksPassphrase
      offersNo "Sign out" 20
      checkpoint "13-signed-out" "Signed out, the phone says 'Open your vault'"

end Day
