import Journeys.Words

/-! # Searching: words, filters, how far it looked, and from Junk -/

namespace Day
open LeanNative LeanNative.Journey LeanNative.Journey.English

/-- Plain mail from a shop, with nothing in it that looks like spam. -/
def shopMail (who subject n : String) : String :=
  "\r\n".intercalate ["From: Northwind Shop <" ++ who ++ ">", "To: alex@mail.example", s!"Subject: {subject}", s!"Message-ID: <shop-{n}@shop.example>",
    "Date: Wed, 16 Dec 2026 09:00:00 +0000", "Content-Type: text/plain; charset=utf-8", "", "Hello from the shop."] ++ "\r\n"

/-- Four messages from three addresses at shop.example, two of them from the same one. -/
def SHOP : List (String × String) :=
  [("news@shop.example", "Spring catalogue is here"), ("news@shop.example", "Store hours over the holidays"),
   ("orders@shop.example", "Your parcel is on its way"), ("deals@em.shop.example", "Ideas for the season")]

/-- One more message from Nadia, after a rule for her mail was made. -/
def nadiaAgain : String :=
  "\r\n".intercalate ["From: Nadia Ferreira <nadia@ferreira-arch.example>", "To: alex@mail.example", "Subject: Site photos, round two", "Message-ID: <photos-2@ferreira-arch.example>",
    "Date: Wed, 16 Dec 2026 10:00:00 +0000", "Content-Type: text/plain; charset=utf-8", "", "The second set of photos."] ++ "\r\n"

def finding (start : IO System) : Journey :=
  journey "Searching"
    "Alex looks for the catalogue's proofs, narrows a search by who wrote, is told how far it looked, finds nothing, opens what was found, marks all of a search done at once, clears out everything from a shop, sees the Inbox and all mail by sender, and has a sender's new mail marked done as it comes, and blocks a shop."
    (slug := "finding")
  where
    let mail ← start

    step "'Search mail' finds 'Proof pages for the autumn catalogue' by the beginnings of two words, and says that all 15 messages were looked through [SRCH-06]" do
      mail.openOn { new := true }
      unlock mail
      reads "15 messages" 120
      settled 60
      click "Search mail"
      readsFrom "All mail is searched, except Junk."
      seeText "Of a long message only the beginning is searched"
      checkpoint "01-search" "It says that 'All mail is searched, except Junk.'"
      searchFor "autumn cata"
      reads "1 message found. All 15 looked through." 40
      reads PROOFS
      checkpoint "02-found" "'Proof pages for the autumn catalogue' is found, and 'All 15 looked through.'"

    step "'from:maya' finds both of hers, newest first; with '-invoice' only the other" do
      searchFor "from:maya"
      reads "2 messages found. All 15 looked through." 40
      reads INVOICE
      searchFor "from:maya -invoice"
      reads "1 message found. All 15 looked through." 40
      reads PROOFS
      gone INVOICE

    step "A word that is nowhere gives 'Nothing found. All 15 looked through.'" do
      searchFor "giraffe"
      reads "Nothing found. All 15 looked through." 40
      checkpoint "03-nothing" "'Nothing found. All 15 looked through.'"

    step "What is found opens and is dealt with like any mail, and 'is:done' finds it then" do
      searchFor "autumn"
      openMessage PROOFS
      click "Done"
      reads "Done: Proof pages for the autumn catalogue" 30
      searchFor "is:done"
      reads "1 message found. All 15 looked through." 40
      reads PROOFS
      back
      reads "14 messages"

    step "A whole search can act on all it found: 'from:nadia' offers 'Done 3' under its results, which shows '3 found from 1 address' and marks all 3 done with one 'Undo all' [BULK-08]" do
      click "Search mail"
      searchFor "from:nadia"
      reads "3 messages found. All 15 looked through." 40
      offers "Done 3" 30
      checkpoint "04-results-bar" "Under '3 messages found' it offers 'Done 3'"
      click "Done 3"
      reads "3 found from 1 address" 60
      offers "Mark 3 done" 30
      checkpoint "05-all-found" "'3 found from 1 address' offers 'Mark 3 done'"
      click "Mark 3 done"
      readsFrom "3 marked done" 30
      back
      reads "11 messages" 30
      click "Undo all"
      reads "14 messages" 30

    step "'Everything from this sender…' in a row's menu finds '2 found from 1 address', and 'The whole shop.example' finds '4 found from 3 addresses', all 4 in the Inbox, and marks them done [BULK-01]" do
      for (who, subject) in SHOP, n in [1, 2, 3, 4] do
        mail.deliver who "alex@mail.example" (shopMail who subject (toString n))
      leaveAndReturn
      reads "18 messages" 60
      -- the third row, not the shop's first at the foot of the screen, where the last step's Undo stands over it
      holdRow "Store hours over the holidays" "Everything from this sender…"
      click "Everything from this sender…"
      reads "2 found from 1 address" 60
      offers "The whole shop.example" 30
      checkpoint "06-sender" "'2 found from 1 address' offers 'The whole shop.example'"
      click "The whole shop.example"
      reads "4 found from 3 addresses" 60
      reads "4 in the Inbox"
      offers "Mark 4 done" 30
      checkpoint "07-everything" "'4 found from 3 addresses', '4 in the Inbox', with 'Mark 4 done'"
      click "Mark 4 done"
      reads "14 messages" 30
      gone "Spring catalogue is here"
      readsFrom "4 marked done from shop.example" 30

    step "'By sender' lists 'Nadia Ferreira' with '3 in the Inbox', and a tap on her finds '3 found from 1 address' [BULK-09]" do
      click "Mailboxes"
      click "By sender"
      titled "By sender"
      reads "3 in the Inbox" 60
      reads "Nadia Ferreira"
      checkpoint "08-by-sender" "'By sender' lists 'Nadia Ferreira' with '3 in the Inbox'"
      click "Nadia Ferreira"
      reads "3 found from 1 address" 60
      checkpoint "09-hers" "'Everything from nadia@ferreira-arch.example' says '3 found from 1 address'"
      click "Mark 3 done"
      readsFrom "3 marked done from nadia@ferreira-arch.example" 30
      click "Undo all"
      gone "3 marked done from nadia@ferreira-arch.example" 30
      back
      reads "14 messages" 30

    step "'All mail' on 'By sender' counts each sender's mail on one line with its address: 'news@shop.example · 2 sent', with nothing in the Inbox since all of it is done, beside 'nadia@ferreira-arch.example · 3 sent, 3 in the Inbox'; a tap on 'Northwind Shop' opens 'news@shop.example · 2', '2 found from 1 address', all '2 done' [BULK-12]" do
      click "Mailboxes"
      click "By sender"
      titled "By sender"
      reads "3 in the Inbox" 60
      chooseFrom "All mail" "Group"
      -- what a row says is said of its address: the shop's news@ line says nothing of the Inbox, and the shop's other
      -- addresses, under the same name, have lines of their own
      reads "news@shop.example · 2 sent" 120
      reads "nadia@ferreira-arch.example · 3 sent, 3 in the Inbox"
      reads "orders@shop.example · 1 sent"
      reads "deals@em.shop.example · 1 sent"
      -- the picture's words are read without the middle dot, so the claim quotes what stands on either side of it
      checkpoint "08b-all-mail" "'All mail' lists 'Northwind Shop' with 'news@shop.example' and '2 sent'"
      -- three rows are named Northwind Shop; the first is the one that sent the most, and the sheet says whose it is
      click "Northwind Shop"
      switched "news@shop.example · 2" true 60
      reads "2 found from 1 address" 60
      reads "2 done"
      checkpoint "08c-all-hers" "'Everything from news@shop.example' says '2 found from 1 address' and '2 done'"
      click "Close"
      chooseFrom "Inbox" "Group"
      reads "Nadia Ferreira" 60
      back
      reads "14 messages" 30

    step "'And from now on, mark new mail done' with Nadia's 'Mark 3 done' makes a rule: her next message arrives done, Settings' 'Rules' lists it with what it caught, and 'Return them to the Inbox' brings that back [RULE-03]" do
      click "Mailboxes"
      click "By sender"
      reads "Nadia Ferreira" 60
      click "Nadia Ferreira"
      reads "3 found from 1 address" 60
      findDown (.toggle "And from now on, mark new mail done") "And from now on, mark new mail done"
      turnOn "And from now on, mark new mail done"
      checkpoint "10-from-now-on" "The 'And from now on' switch is on for nadia@ferreira-arch.example"
      click "Mark 3 done"
      readsFrom "3 marked done from nadia@ferreira-arch.example" 30
      back
      reads "11 messages" 30
      mail.deliver "nadia@ferreira-arch.example" "alex@mail.example" nadiaAgain
      leaveAndReturn
      reads "11 messages" 60
      gone "Site photos, round two"
      click "Settings"
      findDown (.button "Rules · 1") "Rules · 1"
      click "Rules · 1"
      titled "Rules"
      reads "nadia@ferreira-arch.example" 60
      readsFrom "New mail is marked done. Since" 30
      checkpoint "11-rules" "'Rules' lists 'nadia@ferreira-arch.example', whose new mail is marked done"
      click "Return them to the Inbox"
      click (Find.alert "Return to the Inbox")
      readsFrom "1 returned to the Inbox from nadia@ferreira-arch.example" 60
      back
      back
      reads "12 messages" 60
      reads "Site photos, round two"

    step "Her message says 'A rule: new mail from nadia@ferreira-arch.example is marked done as it comes.', and 'Remove the rule' asks first and removes it [RULE-04]" do
      openMessage "Site photos, round two"
      reads "A rule: new mail from nadia@ferreira-arch.example is marked done as it comes." 60
      checkpoint "12-ruled" "Nadia's message begins a line with 'A rule:' about her new mail"
      click "Remove the rule"
      reads "Remove the rule for nadia@ferreira-arch.example?"
      click (Find.alert "Remove")
      gone "A rule: new mail from nadia@ferreira-arch.example is marked done as it comes." 60
      back

    step "'Block, and move its mail to Junk…' on a message from 'news@shop.example' finds '2 found from 1 address', 'Block and move 2 to Junk' does both, and 'Undo all' brings the mail back [BULK-13]" do
      click "Search mail"
      searchFor "from:news@shop.example"
      openMessage "Store hours over the holidays"
      findDown (.button "Sender and address") "Sender and address"
      click "Sender and address"
      findDown (.button "Block, and move its mail to Junk…") "Block, and move its mail to Junk…"
      click "Block, and move its mail to Junk…"
      reads "2 found from 1 address" 60
      offers "Block and move 2 to Junk" 30
      checkpoint "13-block" "'2 found from 1 address' offers 'Block and move 2 to Junk'"
      click "Block and move 2 to Junk"
      readsFrom "2 moved to Junk from news@shop.example" 60
      back
      goTo "Junk"
      reads "Spring catalogue is here" 60
      reads "Store hours over the holidays"
      checkpoint "14-in-junk" "'Junk' lists 'Spring catalogue is here' and 'Store hours over the holidays'"
      click "Undo all"
      gone "Spring catalogue is here" 30

/-- A split at the foot of the Mailboxes sheet, which is open; the sheet closes by itself. -/
def pickSplit (words : String) : UI Unit := do
  recordAction s!"click \"{words}\" among the splits"
  let it : Find := .text ("^" ++ escapeRegex words ++ "( ·.*)?$")
  unless ← scrollTo it do failure s!"\"{words}\" is not among the splits"
  tap it

def openSplit' (words : String) : UI Unit := do
  click "Mailboxes"
  pickSplit words

def splitting (start : IO System) : Journey :=
  journey "Splits"
    "Alex sees the Inbox's invitations alone, pins a search beside the Inbox, opens it again with its count and marks all of it done from the preview, and unpins it."
    (slug := "splits")
  where
    let mail ← start

    step "Mailboxes has 'People', 'Automated' and 'Invitations' under 'Splits'; 'Invitations' shows 'Invitation: Site walk-through (revised)' alone of the Inbox [SPL-05]" do
      startsWithItsMail mail
      click "Mailboxes"
      findDown (.button "Invitations") "Invitations"
      findDown (.button "People") "People"
      findDown (.button "Automated") "Automated"
      reads "Splits"
      checkpoint "01-splits" "'People', 'Automated' and 'Invitations' stand under 'Splits'"
      pickSplit "Invitations"
      titled "Invitations"
      reads WALK 30
      see WALK
      gone PROOFS
      checkpoint "02-invitations" "'Invitations' shows 'Site walk-through (revised)'"
      back
      openSplit' "People"
      titled "People"
      reads "Inbox mail from your contacts shows here."

    step "'Pin as split' on the search 'from:maya' puts it beside the Inbox; opened from there it finds '2 messages' in the Inbox, and Mailboxes then says 'from:maya · 2' and when [SPL-01]" do
      back
      titled "Inbox"
      click "Search mail"
      searchFor "from:maya"
      reads "2 messages found. All 15 looked through." 40
      click "Pin as split"
      offers "Unpin" 30
      back
      openSplit' "from:maya"
      titled "from:maya"
      reads "2 messages found. All 15 looked through." 40
      see PROOFS
      see INVOICE
      checkpoint "03-pinned" "'from:maya' found '2 messages'"
      back
      click "Mailboxes"
      let counted : Find := .text "^from:maya · 2 \\(.+\\)$"
      recordAction "read \"from:maya · 2\" and when, among the splits"
      unless ← scrollTo counted do failure "the split does not say how many it found"
      checkpoint "04-counted" "Under 'Splits' stands 'from:maya'"

    step "Its 'Done all…' opens the preview with '2 found from 1 address'; 'Mark 2 done' takes both out of the split, and 'Unpin' takes the split away" do
      pickSplit "from:maya"
      reads "2 messages found. All 15 looked through." 40
      click "Done all…"
      reads "2 found from 1 address" 60
      click "Mark 2 done"
      readsFrom "2 marked done" 30
      gone PROOFS 30
      gone INVOICE 30
      click "Unpin"
      gone "Unpin" 30
      back
      reads "13 messages" 30
      see "13 messages"
      click "Mailboxes"
      findDown (.button "Automated") "Automated"
      gone "from:maya"

end Day
