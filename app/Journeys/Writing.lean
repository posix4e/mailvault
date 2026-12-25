import Journeys.Words

/-! # Writing: a message begun, left, sent, taken back, refused, and sent without a connection -/

namespace Day
open LeanNative LeanNative.Journey LeanNative.Journey.English

/-- The vault gave this many messages away, and the newest has these words in it. -/
def left (s : System) (n : Nat) (words : List String) : UI Unit := do
  recordAction s!"{n} sent, the last with {words}"
  waitUntil 90 s!"the vault did not send {n} messages, the last with {words}" do
    let j := (Lean.Json.parse (← s.outbox)).toOption.getD .null
    let all := j.getArr?.toOption.getD #[]
    let last := (all.getD 0 .null).compress
    return all.size == n && words.all fun w => (last.splitOn w).length > 1

def writing (start : IO System) : Journey :=
  journey "Writing and sending"
    "Alex writes to Maya, leaves the message half done, comes back to it, sends it, takes it back and sends it again; answers a letter; is told when one is refused; and writes with no connection."
    (slug := "writing")
  where
    let mail ← start

    step "A 'New message' offers 'Maya Lindqvist' when 'may' is typed [SEND-08]" do
      mail.openOn { new := true, chooses := some "/System/Library/CoreServices/SystemVersion.plist" }
      unlock mail
      reads "15 messages" 120
      settled 60
      click "New message"
      titled "New message"
      enter "may" into "To"
      offers "Maya Lindqvist · maya@nordic-press.example"
      checkpoint "01-offered" "Typing 'may' offers 'Maya Lindqvist'"
      click "Maya Lindqvist · maya@nordic-press.example"
      holds "To" "Maya Lindqvist <maya@nordic-press.example>"
      enter "Plates" into "Subject"
      enter "The plates are here." into "Write here"
      checkpoint "02-written" "The message to 'Maya Lindqvist' says 'The plates are here.'"

    step "Left, it is in 'Drafts', also after the app was ended and opened again [SEND-03, SEND-15]" do
      back
      mail.openOn { chooses := some "/System/Library/CoreServices/SystemVersion.plist" }
      reads "15 messages" 60
      goTo "Drafts"
      reads "To Maya Lindqvist"
      reads "Plates"
      checkpoint "03-drafts" "'Drafts' lists 'Plates' to 'Maya Lindqvist'"

    step "Sent, it says 'Sending: Plates', and 'Undo' brings it back to the editor with nothing sent [SEND-10]" do
      click "To Maya Lindqvist"
      holds "Subject" "Plates"
      click "Attach a file"
      readsFrom "SystemVersion.plist"
      click "Send"
      reads "Sending: Plates"
      offers "Undo"
      checkpoint "04-sending" "It can be taken back with 'Undo'"
      click "Undo"
      holds "Subject" "Plates"
      pause 9
      left' mail 0

    step "Sent again and let go, it reaches Maya once, leaves 'No drafts', and is in 'Sent' [SEND-11, SEND-12]" do
      click "Send"
      left mail 1 ["maya@nordic-press.example", "The plates are here.", "SystemVersion.plist"]
      reads "No drafts" 30
      back
      goTo "Sent"
      reads "To Maya Lindqvist" 60
      checkpoint "05-sent" "'Sent' lists the message 'To Maya Lindqvist'"
      back

    step "'Reply' to a letter goes to its sender, quotes it, and comes from the address it was sent to [SEND-01, SEND-05]" do
      openMessage "Dinner Saturday?"
      click "Reply"
      titled "Reply"
      holds "To" "Ben Okafor <ben@okafor.example>"
      holds "Subject" "Re: Dinner Saturday?"
      holds "Write here" "Ben Okafor wrote:"
      checkpoint "06-reply" "The 'Reply' is addressed to 'Ben Okafor'"
      enter "Yes, at eight." into "Write here"
      mail.nextSending "E_RECIPIENT_SUPPRESSED"
      click "Send"

    step "One that Cloudflare sends back is in 'Drafts' under 'To Ben Okafor' with the reason, and 'Send' sends it again [SEND-13]" do
      readsFrom "The message to Ben Okafor was not sent." 40
      checkpoint "07-refused" "It says that the message to Ben Okafor 'was not sent'"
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
      checkpoint "08-waiting" "'Round three' is waiting to be sent"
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

    step "With 'Send and mark done' on and 'Undo send for' at '10 seconds', a reply sent marks 'Dinner Saturday?' done, with 'Undo' [SEND-19]" do
      back
      click "Settings"
      findDown (.toggle "Send and mark done") "Send and mark done"
      chooseFrom "10 seconds" "Undo send for"
      pause 2
      turnOn "Send and mark done"
      pause 2
      checkpoint "09-send-done" "'Undo send for' says '10 seconds', above 'Send and mark done'"
      back
      openMessage "Dinner Saturday?"
      click "Reply"
      titled "Reply"
      enter "See you there." into "Write here"
      click "Send"
      reads "Sending: Re: Dinner Saturday?"
      left mail 2 ["ben@okafor.example", "See you there."]
      reads "Done: Dinner Saturday?" 60
      -- the words are at the head of the list, which stays scrolled to where the message was opened; 'Undo' is at the foot
      -- of the screen. A moment for the message to slide away
      pause 1
      checkpoint "10-marked-done" "Back in the list, with 'Undo' at the foot of the screen"
where
  left' (s : System) (n : Nat) : UI Unit := do
    let all := ((Lean.Json.parse (← s.outbox)).toOption.bind (·.getArr?.toOption)).getD #[]
    unless all.size == n do failure s!"{all.size} messages were sent, and not {n}"

end Day
