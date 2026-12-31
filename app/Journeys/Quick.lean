import Journeys.Words

/-! # Quick controls: single letters, choosing several, and ⌘K

On an iPad with a keyboard, as on a Mac: letters act on the chosen message and never in a field, several messages are
chosen and dealt with at once, and ⌘K finds actions, places and mail by name. On a phone, Select chooses. -/

namespace Day
open LeanNative LeanNative.Journey LeanNative.Journey.English

/-- Scrolled to, and seen: a line over a list that was scrolled down. -/
def seeAt (words : String) : UI Unit := do
  unless ← scrollTo (exactly words) do failure s!"\"{words}\" cannot be scrolled into view"
  see words

/-- The line is on the screen and can be seen, not only somewhere in a list that runs past its edge: a button, or with
`text` a line that reads so. -/
def inView (words : String) (within : Float := 10) (text := false) : UI Unit := do
  recordAction s!"\"{words}\" in view"
  waitUntil within s!"\"{words}\" is not in view" do return (← state (if text then exactly words else .button words)).hittable

def quick (start : IO System) : Journey :=
  journey "Quick controls"
    "On an iPad with a keyboard, Alex goes down the Inbox with j and marks a message done with e, types letters into Search and a draft without acting on anything, chooses two messages and marks both done with one Undo, opens everything from a sender with ⌘K, and goes down to the last message with every row chosen."
    (slug := "quick")
  where
    let mail ← start

    step "j, j, e: the second message is marked done, the next one shows beside the list, and it says '14 messages' [QCK-01]" do
      mail.openOn { new := true }
      unlock mail
      reads "15 messages" 90
      settled 60
      reads "No message chosen"
      pressKey "j"
      gone "No message chosen" 20
      pressKey "j"
      pause 1
      pressKey "e"
      reads "14 messages" 20
      see "14 messages"
      checkpoint "01-j-j-e" "After j, j and e the list says '14 messages'"

    step "Typed into Search, 'exit#' stays in the field and nothing is done: the list still says '14 messages' [QCK-02]" do
      pressKey "/"
      waitFor (Find.field "Search mail") 20
      click (Find.field "Search mail")
      pressKey "e"
      pressKey "x"
      pressKey "i"
      pressKey "t"
      pressKey "#"
      holds "Search mail" "exit#"
      checkpoint "02-search" "'Search mail' holds 'exit#', and nothing was done"
      pressKey "cmd+["
      reads "14 messages" 20

    step "Typed into a draft's 'Subject', 'exit#' stays there, and the list still says '14 messages' [QCK-02]" do
      pressKey "c"
      waitFor (Find.field "Subject") 20
      click (Find.field "Subject")
      pressKey "e"
      pressKey "x"
      pressKey "i"
      pressKey "t"
      pressKey "#"
      holds "Subject" "exit#"
      reads "14 messages"
      checkpoint "03-draft" "The draft's 'Subject' holds 'exit#', beside '14 messages'"
      click "Discard"
      click (Find.button "Discard")
      reads "No message chosen" 20

    step "x, j, x chooses two messages, '2 chosen'; e marks both done, '12 messages', and one 'Undo all' brings both back [QCK-03]" do
      pressKey "j"
      gone "No message chosen" 20
      pressKey "x"
      reads "1 chosen" 10
      pressKey "j"
      pause 1
      pressKey "x"
      reads "2 chosen" 10
      see "2 chosen"
      checkpoint "04-chosen" "Over the list it says '2 chosen'"
      pressKey "e"
      reads "12 messages" 20
      reads "2 marked done" 20
      checkpoint "05-both-done" "The list says '12 messages', with 'Undo all' at its foot"
      click "Undo all"
      reads "14 messages" 20

    step "⌘A chooses every message shown, '14 chosen', and 'Let go' lets go of them [QCK-03]" do
      pressKey "cmd+a"
      reads "14 chosen" 10
      see "14 chosen"
      checkpoint "06-all" "Over the list it says '14 chosen'"
      click "Let go"
      gone "14 chosen" 10
      reads "14 messages"

    step "⌘K and 'from:maya@nordic-press.example' open 'Everything from maya@nordic-press.example', which finds '2 found from 1 address' and does nothing yet [QCK-04]" do
      pressKey "cmd+k"
      waitFor (Find.field "Command") 20
      -- typed on the keyboard, into the field that took it as the bar opened
      for c in "from:maya@nordic-press.example".toList do pressKey (String.singleton c)
      holds "Command" "from:maya@nordic-press.example"
      offers "Everything from maya@nordic-press.example…" 10
      checkpoint "07-typed" "The bar holds 'from:maya@nordic-press.example', and its first line is 'Everything from maya@nordic-press.example'"
      pressKey "return"
      titled "Everything from maya@nordic-press.example" 20
      reads "2 found from 1 address" 60
      see "2 found from 1 address"
      checkpoint "08-everything" "The sheet says '2 found from 1 address', and nothing was done"
      click "Close"
      reads "14 messages" 20

    step "In ⌘K's list, the line chosen with the down key stays in view, down to 'Devices and assistants' [QCK-05]" do
      pressKey "cmd+k"
      waitFor (Find.field "Command") 20
      offers "Devices and assistants" 10
      for _ in [0:40] do pressKey "down"
      inView "Devices and assistants"
      checkpoint "09-in-view" "'Devices and assistants' is chosen and in view"
      pressKey "return"
      titled "Devices and assistants" 20

    step "With every row chosen, j down to the last message keeps it in view: 'Proof pages for the autumn catalogue' [QCK-05]" do
      -- back to the Inbox: from Devices and assistants to Settings, and from there to the list
      pressKey "cmd+["
      titled "Settings" 20
      pressKey "cmd+["
      reads "14 messages" 20
      pressKey "cmd+a"
      reads "14 chosen" 10
      -- down the whole list, over rows that are all chosen: the open one alone is the list's selection, which it follows
      -- j until the last message, and not once more: a key nothing takes goes on to the system
      for _ in [0:16] do
        if (← state (.button "Next message")).enabled then
          pressKey "j"
          pause 0.5
      waitUntil 10 "'Next message' is still enabled at the last message" do return !(← state (.button "Next message")).enabled
      inView PROOFS (text := true)
      -- the count over the list has scrolled away: the rows say it
      checkpoint "10-last-in-view" "The rows say 'chosen', and 'Proof pages for the autumn catalogue' is open with its row in view"
      click "Let go"
      gone "14 chosen" 10

/-- Escape, pressed on the keyboard at every depth: each press goes one step back, and none does anything to the mail. -/
def escaping (start : IO System) : Journey :=
  journey "Escape goes back"
    "On an iPad with a keyboard, Alex presses Escape in ⌘K's bar, on an open message, on a chosen one, in Search and on a message found there, in a reply being written, in a question, and in Settings' pages. Each press goes one step back, and nothing is done to any mail."
    (slug := "escaping")
  where
    let mail ← start

    -- This step is also here for the test's keyboard. On an iOS 26.5 simulator, after an earlier journey in the same
    -- run, the first key XCTest types into the relaunched app loses its modifier: ⌘K would arrive as a plain k and
    -- choose the message above. So a key that does nothing either way goes first: alt+escape is bound to nothing, and
    -- without its alt it is the Escape this step is about.
    step "With nothing open, Escape does nothing: the list still says '15 messages' beside 'No message chosen' [QCK-06]" do
      mail.openOn { new := true }
      unlock mail
      reads "15 messages" 90
      settled 60
      pressKey "escape"
      pressKey "alt+escape"
      reads "No message chosen" 20
      see "15 messages"

    step "Escape closes ⌘K's bar while its field is typed in, and the open message: 'No message chosen' [QCK-06]" do
      click (exactly INVOICE)
      reads "Invoice attached. Net 30." 60
      pressKey "cmd+k"
      waitFor (Find.field "Command") 20
      pressKey "g"
      holds "Command" "g"
      pressKey "escape"
      seeNo (Find.field "Command")
      reads "Invoice attached. Net 30."
      pressKey "escape"
      reads "No message chosen" 20
      see "No message chosen"
      checkpoint "11-esc-closed" "Beside the list it says 'No message chosen'"

    step "Also after a click in the message's own text, Escape closes it: 'No message chosen' [QCK-06]" do
      click (exactly INVOICE)
      reads "Invoice attached. Net 30." 60
      click (exactly "Invoice attached. Net 30.")
      pressKey "escape"
      reads "No message chosen" 20

    step "With a message open and chosen, the first Escape lets go of '1 chosen' and the second closes it [QCK-03, QCK-06]" do
      pressKey "j"
      gone "No message chosen" 20
      pressKey "x"
      reads "1 chosen" 10
      pressKey "escape"
      gone "1 chosen" 10
      offers "Close message"
      pressKey "escape"
      reads "No message chosen" 20

    step "In Search, Escape closes the message that was found, and then Search, back to '15 messages' [QCK-06]" do
      pressKey "/"
      waitFor (Find.field "Search mail") 20
      click (Find.field "Search mail")
      enter "invoice" into "Search mail"
      pressKey "return"
      click (exactly INVOICE)
      reads "Invoice attached. Net 30." 60
      pressKey "escape"
      reads "No message chosen" 20
      waitFor (Find.field "Search mail") 10
      checkpoint "12-esc-search" "Search is still there, and beside it 'No message chosen'"
      click (Find.field "Search mail")
      pressKey "escape"
      seeNo (Find.field "Search mail")
      reads "15 messages" 20

    step "Asked 'Expire this message now?', Escape is Cancel: '15 messages' stays [QCK-06]" do
      click (exactly INVOICE)
      reads "Invoice attached. Net 30." 60
      pressKey "#"
      see "Expire this message now?"
      pressKey "escape"
      seeNo "Expire this message now?"
      reads "15 messages"
      reads "Invoice attached. Net 30."

    step "From 'Devices and assistants' Escape goes to 'Settings', and from there to '15 messages' [QCK-06]" do
      pressKey "cmd+,"
      titled "Settings" 20
      findDown (.button "Devices and assistants") "Devices and assistants"
      click "Devices and assistants"
      titled "Devices and assistants" 20
      pressKey "escape"
      titled "Settings" 20
      checkpoint "13-esc-settings" "The screen is 'Settings'"
      pressKey "escape"
      reads "15 messages" 20
      see "15 messages"
      checkpoint "14-esc-list" "The list says '15 messages'"

    step "While 'Not finished' is typed in a reply, Escape puts it away, the message stays, and 'Drafts' has it: 'Not finished' [QCK-06]" do
      click (exactly INVOICE)
      reads "Invoice attached. Net 30." 60
      pressKey "r"
      waitFor (Find.field "Subject") 20
      enter "Not finished" into "Subject"
      pressKey "escape"
      seeNo (Find.field "Subject")
      reads "Invoice attached. Net 30." 20
      pressKey "cmd+k"
      waitFor (Find.field "Command") 20
      for k in ["d", "r", "a", "f"] do pressKey k
      holds "Command" "draf"
      pressKey "return"
      titled "Drafts" 20
      reads "Not finished" 20
      see "Not finished"
      checkpoint "15-esc-draft" "'Drafts' lists 'Not finished'"

/-- On a phone: Select, three rows tapped, Done, and one Undo. -/
def choosing (start : IO System) : Journey :=
  journey "Choosing several"
    "On a phone, Alex taps Select, chooses three messages, marks them done at once, and takes all three back with one Undo."
    (slug := "choosing")
  where
    let mail ← start

    step "Select, then three rows: over the list it says '3 chosen' [QCK-03]" do
      startsWithItsMail mail
      click "Select"
      for subject in [INVOICE, PROOFS, NEWSLETTER] do
        unless ← scrollTo (exactly subject) do failure s!"\"{subject}\" cannot be scrolled into view"
        tap (exactly subject)
      reads "3 chosen" 10
      seeAt "3 chosen"
      checkpoint "01-chosen" "Over the list it says '3 chosen'"

    step "Done marks all three done, '12 messages', and 'Undo all' brings them back, '15 messages' [QCK-03]" do
      click (Find.button "Done")
      reads "12 messages" 20
      reads "3 marked done" 20
      seeAt "12 messages"
      checkpoint "02-done" "The list says '12 messages', with 'Undo all' at its foot"
      click "Undo all"
      reads "15 messages" 20
      seeAt "15 messages"
      checkpoint "03-back" "The list says '15 messages' again"

end Day
