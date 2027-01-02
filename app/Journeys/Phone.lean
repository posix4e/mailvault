import Journeys.Words

/-! # A day with the mail, on the phone

Read it as the spec: it says what a person does and what the screen answers. What a title cites is an entry of
`docs/SPEC.md`. The phone is unlocked once and the day goes on from there, on one vault: each step begins where the
one before it ended. Here is what is the phone's own: the first run, a row's menu under a long press, Select, the
Mailboxes sheet, and going on with no connection. The rest of the day is at the desk (`Journeys/Desk.lean`), on an iPad
with a keyboard and a vault of its own, at the same time. What needs no screen is the app's core's to prove
(`app-tests`). -/

namespace Day
open LeanNative LeanNative.Journey LeanNative.Journey.English

def LOGO1 := "Logo review, version 1"
def FILE := "/System/Library/CoreServices/SystemVersion.plist"
def ROUND := "Logo options, round two"

/-- A split at the foot of the Mailboxes sheet, which is open; the sheet closes by itself. -/
def pickSplit (words : String) : UI Unit := do
  recordAction s!"click \"{words}\" among the splits"
  let it : Find := .text ("^" ++ escapeRegex words ++ "( ·.*)?$")
  unless ← scrollTo it do failure s!"\"{words}\" is not among the splits"
  tap it

def phone (start : IO System) : Journey :=
  journey "A day with the mail"
    "Alex unlocks a new phone and reads while the mail still arrives; marks a message done and takes that back, snoozes one, keeps one to read; opens an invitation that was changed; expires a newsletter and restores it; chooses three messages at once; pins a search beside the Inbox and clears it; sweeps the Inbox; writes to Maya, leaves it half done and sends it, answers Ben, is told when a message is refused, and writes with no connection; goes on in a tunnel with no connection; and locks the phone and signs out."
    (slug := "phone")
  where
    let mail ← start

    step "A new phone asks for the 'Passphrase' before it shows anything [KEY-04]" do
      mail.openOn { new := true, slowDownload := true, chooses := some FILE }
      asksPassphrase 120
      reads "Open your vault"
      isDisabled "Unlock"
      checkpoint "01-locked" "The phone says 'Open your vault' over 'Unlock'"

    step "The newest mail can be read while the rest still arrives: 'Invitation: Site walk-through (revised)' [LST-02]" do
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

    step "'Done' from a message's menu leaves '14 messages', and 'Undo' brings it back, also after new mail was fetched: '17 messages' [ACT-02]" do
      holdRow ROUND "Done"
      offers "Snooze"
      offers "To read"
      checkpoint "04-row-menu" "The message's menu offers 'Done' and 'Snooze'"
      click "Done"
      reads "14 messages"
      gone ROUND
      checkpoint "05-done" "The Inbox offers 'Undo' where it stands"
      mail.deliver "ana@studio-ruiz.example" "alex@mail.example" (invitation 1 15)
      mail.deliver "ana@studio-ruiz.example" "alex@mail.example" (invitation 2 16)
      leaveAndReturn
      reads "16 messages" 60
      click "Undo"
      reads "17 messages" 60
      reads ROUND

    step "'Snooze' asks 'When should this come back?', offers 'Tomorrow' at '08:00', and 'Undo' brings it back [LIFE-06]" do
      holdRow ROUND "Snooze"
      click "Snooze"
      reads "When should this come back?"
      readsFrom "Tomorrow · 08:00"
      checkpoint "06-snooze" "It asks 'When should this come back?' and offers 'Tomorrow'"
      chooseIn "When should this come back?" (starting "Tomorrow") "Tomorrow"
      reads "16 messages"
      click "Undo"
      reads "17 messages"

    step "'To read' keeps a message in the Inbox and lists it under 'To read', until 'Not to read' [ACT-08]" do
      holdRow ROUND "To read"
      click "To read"
      reads "17 messages"
      goTo "To read"
      reads "1 message"
      checkpoint "07-to-read" "'To read' lists 'Logo options, round two' under '1 message'"
      holdRow ROUND "Not to read"
      click "Not to read"
      gone ROUND 30
      back
      reads "17 messages"

    step "An invitation that was changed says that 'A newer version' came, and opens it: 'Logo review, version 2' [CAL-01]" do
      openMessage LOGO1
      readsFrom "A newer version of this invitation came." 40
      checkpoint "08-newer" "'A newer version of this invitation came.'"
      click "Open the newer one"
      reads "Logo review, version 2" 40
      offers "Maybe"
      toInbox

    step "'Expire now' asks, the message goes to 'Recently expired', and 'Restore' brings it back [LIFE-04, LIFE-05]" do
      holdRow NEWSLETTER "Expire now"
      click "Expire now"
      reads "Expire this message now?"
      click (Find.alert "Expire now")
      gone NEWSLETTER
      goTo "Recently expired"
      holdRow NEWSLETTER "Restore"
      click "Restore"
      gone NEWSLETTER
      back
      reads NEWSLETTER

    step "Select, then three rows: over the list it says '3 chosen'; Done marks all three done, '14 messages', and 'Undo all' brings them back, '17 messages' [QCK-03]" do
      click "Select"
      for subject in [INVOICE, ROUND, NEWSLETTER] do
        unless ← scrollTo (exactly subject) do failure s!"\"{subject}\" cannot be scrolled into view"
        tap (exactly subject)
      reads "3 chosen" 10
      seeAt "3 chosen"
      checkpoint "09-chosen" "Over the list it says '3 chosen'"
      click (Find.button "Done")
      reads "14 messages" 20
      reads "3 marked done" 20
      seeAt "14 messages"
      checkpoint "10-three-done" "The list says '14 messages', with 'Undo all' at its foot"
      click "Undo all"
      reads "17 messages" 20

    step "'Pin as split' puts the search 'from:maya' beside the Inbox, under 'Splits'; opened from there it finds '2 messages', and Mailboxes then says 'from:maya · 2' and when [SPL-01]" do
      click "Search mail"
      searchFor "from:maya"
      reads "2 messages found. All 17 looked through." 40
      click "Pin as split"
      offers "Unpin" 30
      back
      titled "Inbox"
      click "Mailboxes"
      reads "Splits"
      pickSplit "from:maya"
      titled "from:maya"
      reads "2 messages found. All 17 looked through." 40
      see PROOFS
      see INVOICE
      checkpoint "11-pinned" "'from:maya' found '2 messages'"
      back
      click "Mailboxes"
      let counted : Find := .text "^from:maya · 2 \\(.+\\)$"
      recordAction "read \"from:maya · 2\" and when, among the splits"
      unless ← scrollTo counted do failure "the split does not say how many it found"
      checkpoint "12-counted" "Under 'Splits' stands 'from:maya'"

    step "The split's 'Done all…' shows '2 found from 1 address'; 'Mark 2 done' takes both out of it, and 'Unpin' takes the split away: '15 messages'" do
      pickSplit "from:maya"
      reads "2 messages found. All 17 looked through." 40
      click "Done all…"
      reads "2 found from 1 address" 60
      click "Mark 2 done"
      readsFrom "2 marked done" 30
      gone PROOFS 30
      gone INVOICE 30
      click "Unpin"
      gone "Unpin" 30
      back
      reads "15 messages" 30
      see "15 messages"

    step "'Done all' asks 'Mark 15 done?' and leaves '0 messages'; one 'Undo' brings back '15 messages' [ACT-06]" do
      settled
      click "Done all"
      reads "Mark 15 done?"
      checkpoint "13-done-all" "It asks 'Mark 15 done?' and offers 'Mark done'"
      click (Find.alert "Mark done")
      reads "15 marked done" 60
      reads "0 messages" 90
      checkpoint "14-swept" "The Inbox says '15 marked done' and '0 messages'"
      click "Undo"
      reads "15 messages" 90
      reads LOGO1

    step "A 'New message' offers 'Maya Lindqvist' when 'may' is typed [SEND-08]" do
      click "New message"
      titled "New message"
      enter "may" into "To"
      offers "Maya Lindqvist · maya@nordic-press.example"
      checkpoint "15-offered" "Typing 'may' offers 'Maya Lindqvist'"
      click "Maya Lindqvist · maya@nordic-press.example"
      holds "To" "Maya Lindqvist <maya@nordic-press.example>"
      enter "Plates" into "Subject"
      enter "The plates are here." into "Write here"
      checkpoint "16-written" "The message to 'Maya Lindqvist' says 'The plates are here.'"

    step "Left, it is in 'Drafts', also after the app was ended and opened again [SEND-03, SEND-15]" do
      back
      mail.openOn { chooses := some FILE }
      reads "15 messages" 60
      goTo "Drafts"
      reads "To Maya Lindqvist"
      reads "Plates"
      checkpoint "17-drafts" "'Drafts' lists 'Plates' to 'Maya Lindqvist'"

    step "Opened again, it takes a file, and sent it reaches Maya once and leaves 'No drafts'" do
      click "To Maya Lindqvist"
      holds "Subject" "Plates"
      click "Attach a file"
      readsFrom "SystemVersion.plist"
      click "Send"
      left mail 1 ["maya@nordic-press.example", "The plates are here.", "SystemVersion.plist"]
      reads "No drafts" 30
      back

    step "'Reply' to a letter goes to its sender, quotes it, and comes from the address it was sent to [SEND-01, SEND-05]" do
      openMessage DINNER
      click "Reply"
      titled "Reply"
      holds "To" "Ben Okafor <ben@okafor.example>"
      holds "Subject" "Re: Dinner Saturday?"
      holds "Write here" "Ben Okafor wrote:"
      checkpoint "18-reply" "The 'Reply' is addressed to 'Ben Okafor'"
      enter "Yes, at eight." into "Write here"
      mail.nextSending "E_RECIPIENT_SUPPRESSED"
      click "Send"

    step "One that Cloudflare sends back is in 'Drafts' under 'To Ben Okafor' with the reason, and 'Send' sends it again [SEND-13]" do
      readsFrom "The message to Ben Okafor was not sent." 40
      checkpoint "19-refused" "It says that the message to Ben Okafor 'was not sent'"
      back
      goTo "Drafts"
      click "To Ben Okafor"
      readsFrom "Not sent: "
      click "Send"
      left mail 2 ["ben@okafor.example", "Yes, at eight.", "In-Reply-To"]

    step "While the vault is out of reach it is 'Waiting to be sent. It goes when MailVault is open', and goes when the vault is back [SEND-14]" do
      mail.lose
      click "New message"
      enter "ana@studio-ruiz.example" into "To"
      enter "Round three" into "Subject"
      holds "Subject" "Round three"
      click "Send"
      readsFrom "Waiting to be sent. It goes when MailVault is open" 60
      checkpoint "20-waiting" "'Round three' is waiting to be sent"
      mail.regain
      -- the stand-in for Cloudflare began anew with the vault, so this is the first it knows of
      left mail 1 ["ana@studio-ruiz.example", "Round three"]
      reads "No drafts" 60

    step "'Discard' asks first, and an editor nobody wrote in leaves nothing [SEND-15]" do
      click "New message"
      back
      reads "No drafts"
      click "New message"
      enter "Never mind" into "Subject"
      click "Discard"
      reads "Discard this draft?"
      click (Find.alert "Discard")
      reads "No drafts"
      back
      reads "15 messages" 30

    step "In a tunnel, when the connection is lost, two actions still show at once: '13 messages' [OFF-01, OFF-02]" do
      mail.lose
      holdRow LOGO1 "Done"
      click "Done"
      holdRow WALK "Done"
      click "Done"
      reads "13 messages · no connection" 90
      checkpoint "21-offline" "The Inbox says '13 messages' and 'no connection'"
      click "Done all"
      readsFrom "Done all needs a connection"

    step "Closed and opened again meanwhile, it shows the same '13 messages' straight away [OFF-03, KEY-07]" do
      mail.openOn {}
      readsFrom "13 messages" 60
      gone WALK 1
      seeNo (Find.field "Passphrase") (within := 1)

    step "With the connection back the vault hears of both: '13 messages' on the phone and at a Mac [OFF-02]" do
      mail.regain
      mail.openOn {}
      reads "13 messages" 90
      recordAction "13 in the Inbox, as mvault lists it"
      waitUntil 30 "the vault did not hear of both" do
        return ((← mail.owner ["list", "-n", "50"]).splitOn "\"subject\"").length - 1 == 13

    step "'Lock' hides everything behind the 'Passphrase', and unlocking shows the same '13 messages' [KEY-08]" do
      click "Settings"
      findDown (.button "Lock") "Lock"
      click "Lock"
      asksPassphrase 20
      gone ROUND 1
      checkpoint "22-locked" "The phone says 'Open your vault' again"
      unlock mail
      reads ROUND 120
      reads "13 messages" 60

    step "'Sign out' asks first and says 'Lock keeps it'; 'Cancel' changes nothing [SET-05]" do
      click "Settings"
      findDown (.button "Sign out") "Sign out"
      click "Sign out"
      reads "Sign out?"
      see "Lock keeps it"
      checkpoint "23-sign-out-asked" "'Sign out?' asks first and offers 'Cancel'"
      click (Find.alert "Cancel")
      gone "Sign out?"

    step "'Sign out', confirmed, leaves nothing but the 'Passphrase' [KEY-09]" do
      click "Sign out"
      click (Find.alert "Sign out")
      asksPassphrase
      offersNo "Sign out" 20
      checkpoint "24-signed-out" "Signed out, the phone says 'Open your vault'"

end Day
