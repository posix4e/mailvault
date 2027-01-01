import Journeys.Sorting

/-! # Asking: an assistant that holds no key asks to read, and Alex allows it or not (CLI-19 to CLI-26) -/

namespace Day
open LeanNative LeanNative.Journey LeanNative.Journey.English

def WHY := "Find the invoice the printers sent, to check its total"

def asking (start : IO System) : Journey :=
  journey "An assistant asks"
    "Alex has an assistant, Dot, that holds no key to the mail. What Dot wants to read comes up on the phone in Alex's hand, with what it says it is doing; Alex allows one request, denies the next, and reads afterwards what it asked."
    (slug := "asking")
  where
    let mail ← start

    step "Dot is made to ask and sends two queries with only their words: the phone keeps showing '15 messages' [CLI-21]" do
      mail.openOn { new := true, person := true }
      unlock mail
      reads "15 messages" 120
      settled 60
      let made ← mail.owner ["assistant", "Dot", "--ask"]
      expect ((made.splitOn "\"ask\"").length > 1) s!"mvault made no assistant that asks: {made}"
      let unasked ← (← mail.asker "Dot" ["--search", "invoice", "--list"])
      expect ((unasked.splitOn "undescribed").length > 1) s!"a batch without a description was not refused: {unasked}"
      pause 8
      seeNo (Find.id "ask-allow") (within := 1)
      reads "15 messages" 10
      checkpoint "01-nothing-asked" "The phone shows '15 messages'"

    let answer ← IO.mkRef (pure "" : IO String)

    step "What Dot asks comes up on the phone in use: 'Dot is asking', what it says it is doing, and each query in words [CLI-20, CLI-22, CLI-23]" do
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
      checkpoint "02-asked" "'Dot is asking', with 'Search: invoice, up to 3' and 'The newest 3 in the Inbox'"

    -- Allow asks for Face ID, Touch ID or the passcode, on the system's own sheet, which no test can type in: this
    -- build was started to take the test for the person there (`Phone.person`)
    step "Allowed, Dot is answered with what it asked for, and the phone shows '15 messages' again [CLI-25]" do
      click (Find.id "ask-allow")
      -- a model that found the description not to fit makes Allow ask once more
      if (← state (Find.id "ask-allow-anyway")).present then click (Find.id "ask-allow-anyway")
      gone "Dot is asking" 60
      let said ← (← answer.get)
      expect ((said.splitOn INVOICE).length > 1) s!"Dot was not answered with the invoice: {said.take 400}"
      expect ((said.splitOn "\"answers\"").length > 1) s!"Dot got no answers: {said.take 400}"
      reads "15 messages" 30
      checkpoint "03-allowed" "The phone shows '15 messages' again"

    step "A query that names a message shows whose it is and its subject, 'Invoice 2026-0912', and Alex turns it down [CLI-20, CLI-22]" do
      let found ← mail.owner ["search", "invoice", "-n", "1"]
      let id := (((found.splitOn "\"id\":\"")[1]?).map fun r => (r.splitOn "\"").headD "").getD ""
      expect (id.length == 32) s!"mvault did not find the invoice: {found.take 300}"
      answer.set (← mail.asker "Dot" ["--show", id])
      reads "Dot is asking" 40
      reads "It gave no description: it is one query." 10
      reads s!"Read one message ({(id.take 8).toString}…)" 10
      recordAction s!"read \"{INVOICE}\""
      unless ← exists? (.text ("^From .*" ++ escapeRegex INVOICE ++ "$")) 20 do failure s!"expected the sender and '{INVOICE}' under the query"
      gone "Asking a model whether the description fits" 60
      checkpoint "04-one-message" "'Dot is asking' to read one message, 'Invoice 2026-0912'"
      click (Find.id "ask-deny")
      gone "Dot is asking" 30
      let said ← (← answer.get)
      expect ((said.splitOn "denied").length > 1 && (said.splitOn "\"answers\"").length == 1) s!"Dot was not told that it was denied: {said.take 400}"

    step "What Dot asked is listed under 'What it did': 'Asked, and was answered: 2 queries' and 'Asked, and was denied: 1 query' [CLI-26]" do
      click "Settings"
      click (Find.id "devices")
      titled "Devices and assistants" 20
      click "What it did"
      reads "Asked, and was answered: 2 queries" 30
      reads "Asked, and was denied: 1 query" 10
      reads WHY 10
      checkpoint "05-what-it-asked" "'Asked, and was answered: 2 queries' and 'Asked, and was denied: 1 query'"
      -- the Mac's Keychain keeps nothing of this vault
      let said ← mail.owner ["devices"]
      let ids := (said.splitOn "{").filterMap fun p => if p.contains "\"name\":\"Dot\"" then ((p.splitOn "\"id\":\"")[1]?).map fun r => (r.splitOn "\"").headD "" else none
      for id in ids do discard <| mail.owner ["revoke", id]

end Day
