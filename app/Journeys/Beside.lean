import Journeys.Words

/-! # A wide window: the lists, the mail, and the message beside it -/

namespace Day
open LeanNative LeanNative.Journey LeanNative.Journey.English

def beside (start : IO System) : Journey :=
  journey "The list beside the message"
    "On an iPad, Alex reads with the list in view, marks the message done and is shown the next one, takes it back, and looks at another list."
    (slug := "beside")
  where
    let mail ← start

    step "Unlocked, the list says '15 messages' and beside it 'No message chosen'" do
      mail.openOn { new := true }
      unlock mail
      reads "15 messages" 90
      settled 60
      reads "No message chosen"
      checkpoint "01-wide" "The list says '15 messages' and beside it 'No message chosen'"

    step "A message opens beside the list, which stays: 'Invoice attached. Net 30.' with '15 messages' [LST-17]" do
      click (exactly INVOICE)
      reads "Invoice attached. Net 30." 60
      reads "15 messages"
      checkpoint "02-beside" "The message reads 'Invoice attached. Net 30.' beside '15 messages'"

    step "'Done' shows the next message beside the list, which says '14 messages' [LST-17]" do
      click (Find.button "Done")
      reads "14 messages"
      reads "Round two of the logo options. The third one is my favourite." 60
      see "14 messages"
      checkpoint "03-next" "The list says '14 messages', and 'Ana Ruiz' is beside it"
      click "Undo"
      reads "15 messages"

end Day
