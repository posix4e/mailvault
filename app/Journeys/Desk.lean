import Journeys.Words

/-! # A day with the mail, at the desk: an iPad with a keyboard

A wide window: the lists, the mail, and the message beside it. Letters act on the open message and never in a field,
⌘K finds a place by its name, and Escape goes one step back. Here is also what needs no phone: a letter with pictures
and an assistant that asks. One vault, one stretch: each step begins where the one before it
ended. The phone's day is `Journeys/Phone.lean`, at the same time on a vault of its own. -/

namespace Day
open LeanNative LeanNative.Journey LeanNative.Journey.English

def WHY := "Find the invoice the printers sent, to check its total"
def DOING := "The invoice is checked: mark it done and thank the printers"
def NET30 := "Invoice attached. Net 30."

/-- ⌘K, a place's first letters typed on the keyboard into the field that took it as the bar opened, and Return. -/
def goBy (letters : String) (place : String) : UI Unit := do
  pressKey "cmd+k"
  waitFor (Find.field "Command") 20
  for c in letters.toList do pressKey (String.singleton c)
  holds "Command" letters
  pressKey "return"
  titled place 20

def desk (start : IO System) : Journey :=
  journey "At the desk"
    "On an iPad with a keyboard, Alex reads with the list in view, saves an invoice, marks it done and is shown the next message; opens a letter with pictures that tells nobody; goes down the Inbox with j and marks with e; searches; lets an assistant read and act once, and turns it down once; begins a reply, puts it away and finds it among the drafts; and has the iPad removed from the vault. Escape goes one step back from wherever they are."
    (slug := "desk")
  where
    let mail ← start

    -- Escape is also here for the test's keyboard: on an iOS 26.5 simulator the first key XCTest types into a newly
    -- started app can lose its modifier, and ⌘K would arrive as a plain k. So a key that does nothing either way goes
    -- first: alt+escape is bound to nothing, and without its alt it is the Escape this step is about.
    step "Unlocked, the list says '16 messages' beside 'No message chosen', and with nothing open Escape changes nothing [QCK-06]" do
      mail.deliver "shop@shop.example" "alex@mail.example" letterMail
      mail.openOn { new := true, person := true }
      unlock mail
      reads "16 messages" 90
      settled 60
      reads "No message chosen"
      pressKey "escape"
      pressKey "alt+escape"
      reads "No message chosen" 20
      see "16 messages"
      checkpoint "01-wide" "The list says '16 messages' and beside it 'No message chosen'"

    step "A message opens beside the list, which stays: 'Invoice attached. Net 30.' with '16 messages' [LST-17]" do
      click (exactly INVOICE)
      reads NET30 60
      reads "16 messages"
      checkpoint "02-beside" "The message reads 'Invoice attached. Net 30.' beside '16 messages'"

    step "The attachment of 'Invoice 2026-0912' is saved, and then offers 'Share invoice-2026-0912.pdf' [LST-15]" do
      reads INVOICE
      findDown (.button "Save") "Save"
      click "Save"
      offers "Share invoice-2026-0912.pdf" 30
      checkpoint "03-attachment" "The attachment offers 'Share invoice-2026-0912.pdf'"

    step "'Done' shows the next message beside the list, which says '15 messages', and 'Undo' brings it back [LST-17]" do
      click (Find.button "Done")
      reads "15 messages"
      reads "Round two of the logo options. The third one is my favourite." 60
      see "15 messages"
      checkpoint "04-next" "The list says '15 messages', and 'Ana Ruiz' is beside it"
      click "Undo"
      reads "16 messages"

    step "A formatted letter shows as it was made, and its image on the web is only counted: 'Show 1 image from the web' [LST-09, LST-10]" do
      click (exactly LETTER)
      reads "www.shop.example" 60
      offers "Show 1 image from the web"
      checkpoint "05-letter" "The letter reads 'Everything must go' and offers 'Show 1 image from the web'"

    step "Its link says where it really goes, 'elsewhere.example', before anything opens [LST-11]" do
      click (exactly "www.shop.example")
      reads "elsewhere.example"
      checkpoint "06-link" "It asks about 'elsewhere.example' and shows 'https://elsewhere.example/buy'"
      click (Find.alert "Cancel")

    step "'Keep' offers 'Forever', and the message then says 'kept for ever', until 'Not kept' [LIFE-02]" do
      act "Keep"
      click (Find.button "Forever")
      reads "kept for ever"
      act "Not kept"
      readsFrom "expires"

    step "Escape closes ⌘K's bar while its field is typed in, and then the open message: 'No message chosen' [QCK-06]" do
      pressKey "cmd+k"
      waitFor (Find.field "Command") 20
      pressKey "g"
      holds "Command" "g"
      pressKey "escape"
      seeNo (Find.field "Command")
      reads "www.shop.example"
      pressKey "escape"
      reads "No message chosen" 20
      see "No message chosen"
      checkpoint "07-esc-closed" "Beside the list it says 'No message chosen'"

    step "j, j, e: the second message is marked done, the next one shows beside the list, and it says '15 messages' [QCK-01]" do
      pressKey "j"
      gone "No message chosen" 20
      pressKey "j"
      pause 1
      pressKey "e"
      reads "15 messages" 20
      see "15 messages"
      checkpoint "08-j-j-e" "After j, j and e the list says '15 messages'"

    step "Typed into Search, 'exit#' stays in the field, and nothing is done to any mail [QCK-02]" do
      pressKey "/"
      waitFor (Find.field "Search mail") 20
      click (Find.field "Search mail")
      for k in ["e", "x", "i", "t", "#"] do pressKey k
      holds "Search mail" "exit#"
      checkpoint "09-search" "'Search mail' holds 'exit#', and nothing was done"

    step "Search finds 'Proof pages for the autumn catalogue' by the beginnings of two words, and says that all 16 messages were looked through [SRCH-06]" do
      enter "autumn cata" into "Search mail"
      pressKey "return"
      reads "1 message found. All 16 looked through." 40
      reads PROOFS
      checkpoint "10-found" "'Proof pages for the autumn catalogue' is found, and 'All 16 looked through.'"

    step "In Search, Escape closes the message that was found, and then Search, back to '15 messages' [QCK-06]" do
      click (exactly PROOFS)
      readsFrom "The proof pages are attached to the shared folder." 60
      pressKey "escape"
      reads "No message chosen" 20
      waitFor (Find.field "Search mail") 10
      checkpoint "11-esc-search" "Search is still there, and beside it 'No message chosen'"
      click (Find.field "Search mail")
      pressKey "escape"
      seeNo (Find.field "Search mail")
      reads "15 messages" 20

    step "An assistant, Dot, is made to ask and sends two queries with only their words: the iPad keeps showing '15 messages' [CLI-21]" do
      let made ← mail.owner ["assistant", "Dot", "--ask"]
      expect ((made.splitOn "\"ask\"").length > 1) s!"mvault made no assistant that asks: {made}"
      let unasked ← (← mail.asker "Dot" ["--search", "invoice", "--list"])
      expect ((unasked.splitOn "undescribed").length > 1) s!"a batch without a description was not refused: {unasked}"
      pause 2
      seeNo (Find.id "ask-allow") (within := 1)
      reads "15 messages" 10
      checkpoint "12-nothing-asked" "The iPad shows '15 messages'"

    let answer ← IO.mkRef (pure "" : IO String)

    step "What Dot asks comes up on the iPad in use: 'Dot is asking', what it says it is doing, and each query in words [CLI-20, CLI-22, CLI-23]" do
      answer.set (← mail.asker "Dot" ["--why", WHY, "--search", "invoice", "--list", "-n", "3"])
      reads "Dot is asking" 40
      reads WHY 10
      reads "Search: invoice, up to 3" 10
      reads "The newest 3 in the Inbox" 10
      -- a simulator may have no model: then it says that it could not be checked, and never that it fits
      gone "Asking a model whether the description fits" 60
      offers "Deny" 10
      offers "Allow" 10
      offers "Allow Dot for 10 minutes" 10
      checkpoint "13-asked" "'Dot is asking', with 'Search: invoice, up to 3' and 'The newest 3 in the Inbox'"

    -- Allow asks for Face ID, Touch ID or the passcode, on the system's own sheet, which no test can type in: this
    -- build was started to take the test for the person there (`Phone.person`)
    step "Allowed, Dot is answered with what it asked for, and the iPad shows '15 messages' again [CLI-25]" do
      click (Find.id "ask-allow")
      -- a model that found the description not to fit makes Allow ask once more
      if (← state (Find.id "ask-allow-anyway")).present then click (Find.id "ask-allow-anyway")
      gone "Dot is asking" 60
      let said ← (← answer.get)
      expect ((said.splitOn INVOICE).length > 1) s!"Dot was not answered with the invoice: {said.take 400}"
      expect ((said.splitOn "\"answers\"").length > 1) s!"Dot got no answers: {said.take 400}"
      reads "15 messages" 30
      checkpoint "14-allowed" "The iPad shows '15 messages' again"

    step "A query that names a message shows whose it is and its subject, 'Invoice 2026-0912', and Alex turns it down [CLI-20, CLI-22]" do
      let id ← idOf mail "invoice"
      answer.set (← mail.asker "Dot" ["--show", id])
      reads "Dot is asking" 40
      reads "It gave no description: it is one query." 10
      reads s!"Read one message ({(id.take 8).toString}…)" 10
      recordAction s!"read \"{INVOICE}\""
      unless ← exists? (.text ("^From .*" ++ escapeRegex INVOICE ++ "$")) 20 do failure s!"expected the sender and '{INVOICE}' under the query"
      gone "Asking a model whether the description fits" 60
      checkpoint "15-one-message" "'Dot is asking' to read one message, 'Invoice 2026-0912'"
      click (Find.id "ask-deny")
      gone "Dot is asking" 30
      let said ← (← answer.get)
      expect ((said.splitOn "denied").length > 1 && (said.splitOn "\"answers\"").length == 1) s!"Dot was not told that it was denied: {said.take 400}"

    step "Dot asks to have the invoice marked done and an answer to it drafted: the iPad says 'This changes your mail', and once allowed shows '14 messages' [CLI-31, CLI-32]" do
      let id ← idOf mail "invoice"
      let file := s!"{(← IO.getEnv "TMPDIR").getD "/tmp"}/mailvault-journey-answer.txt"
      IO.FS.writeFile file "Thank you, the total is right.\n"
      let unsaid ← (← mail.asker "Dot" ["--mark", s!"done={id}"])
      expect ((unsaid.splitOn "bad-request").length > 1) s!"a request to mark that does not say why was not refused: {unsaid}"
      answer.set (← mail.asker "Dot" ["--why", DOING, "--mark", s!"done={id}", "--draft", "--reply", id, "--body", file])
      reads "Dot is asking" 40
      reads DOING 10
      reads s!"Mark one message done ({(id.take 8).toString}…)" 10
      readsFrom s!"Write a draft that answers one message ({(id.take 8).toString}…)" 10
      readsFrom "This changes your mail" 10
      gone "Asking a model whether the description fits" 60
      offers "Deny" 10
      offersNo s!"Allow Dot for 10 minutes" 2
      checkpoint "16-asked-to-do" "'Dot is asking' with 'Mark one message done' and 'This changes your mail'"
      click (Find.id "ask-allow")
      if (← state (Find.id "ask-allow-anyway")).present then click (Find.id "ask-allow-anyway")
      gone "Dot is asking" 60
      let said ← (← answer.get)
      expect ((said.splitOn "\"operation\"").length > 1 && (said.splitOn "\"draft\"").length > 1) s!"Dot was not told what was done: {said.take 400}"
      reads "14 messages" 60
      let drafts ← mail.owner ["drafts"]
      expect ((drafts.splitOn "Thank you, the total is right.").length > 1 && (drafts.splitOn ("Re: " ++ INVOICE)).length > 1) s!"no answer to the invoice waits in Drafts: {drafts.take 400}"
      checkpoint "17-done" "The iPad shows '14 messages'"

    step "What Dot asked is listed under 'What it did': 'Asked, and was answered: 2 queries' and 'Asked, and was denied: 1 query' [CLI-26]" do
      goBy "devic" "Devices and assistants"
      click "What it did"
      reads "Asked, and was answered: 2 queries" 30
      reads "Asked, and was denied: 1 query" 10
      reads WHY 10
      checkpoint "18-what-it-asked" "'Asked, and was answered: 2 queries' and 'Asked, and was denied: 1 query'"
      -- the Mac's Keychain keeps nothing of this vault
      removeDevices mail (named := some "Dot")
      for _ in [0:3] do pressKey "escape"
      reads "14 messages" 20

    step "While 'Not finished' is typed in a reply, Escape puts it away, the message stays, and ⌘K's 'draf' goes to 'Drafts', which has it: 'Not finished' [QCK-04, QCK-06]" do
      click (exactly DINNER)
      offers "Reply" 30
      pressKey "r"
      waitFor (Find.field "Subject") 20
      enter "Not finished" into "Subject"
      pressKey "escape"
      seeNo (Find.field "Subject")
      offers "Reply" 20
      goBy "draf" "Drafts"
      reads "Not finished" 20
      see "Not finished"
      checkpoint "19-esc-draft" "'Drafts' lists 'Not finished'"

    step "Removed from the vault at a Mac, the iPad erases itself and says so: 'Open your vault' [KEY-10, KEY-17]" do
      removeDevices mail
      leaveAndReturn
      reads "Open your vault" 60
      readsFrom "This device was removed from the vault"
      checkpoint "20-removed" "The iPad says 'Open your vault' and 'This device was removed from the vault'"

end Day
