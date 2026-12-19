import Journeys.Words

/-! # What a day does not always have: no connection, a letter with pictures, a vault with nothing in it, being removed -/

namespace Day
open LeanNative LeanNative.Journey LeanNative.Journey.English

def LETTER := "Autumn sale"

/-- Formatted, with a picture inside it, one on the web, and a link that says one place and goes to another. -/
def letterMail : String := "\r\n".intercalate
  [ "From: The shop <shop@shop.example>", "To: alex@mail.example", "Subject: " ++ LETTER, "Message-ID: <sale@shop.example>", "MIME-Version: 1.0",
    "Content-Type: multipart/related; boundary=x", "", "--x", "Content-Type: text/html; charset=utf-8", "",
    "<h2>Everything <i>must</i> go</h2><img src=\"cid:logo@shop\" width=80 height=80 alt=logo><p><img src=\"https://tracker.example/open.gif\" width=1 height=1></p>",
    "<p><a href=\"https://elsewhere.example/buy\">www.shop.example</a></p>", "--x", "Content-Type: image/png", "Content-ID: <logo@shop>", "Content-Transfer-Encoding: base64", "",
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC", "--x--", "" ]

def edges (start empty : IO System) : Journey :=
  journey "When things are not as they should be"
    "Alex loses the connection and goes on; opens a letter with pictures that tells nobody; keeps a message past its date; is told what a new vault needs; and has the phone removed from the vault."
    (slug := "edges")
  where
    let mail ← start
    let none' ← empty

    step "When the connection is lost, two actions still show at once: '13 messages' [OFF-01, OFF-02]" do
      startsWithItsMail mail
      mail.lose
      holdRow PROOFS "Done"
      click "Done"
      holdRow WALK "Done"
      click "Done"
      reads "13 messages · no connection" 90
      checkpoint "01-offline" "The Inbox says '13 messages' and 'no connection'"
      click "Done all"
      readsFrom "Done all needs a connection"

    step "Closed and opened again meanwhile, it shows the same '13 messages' straight away [OFF-03, KEY-07]" do
      mail.openOn {}
      readsFrom "13 messages" 60
      gone PROOFS 1
      seeNo (Find.field "Passphrase") (within := 1)

    step "With the connection back the vault hears of both: '13 messages' on the phone and at a Mac [OFF-02]" do
      mail.regain
      mail.openOn {}
      reads "13 messages" 90
      pause 4
      let said ← mail.owner ["list", "-n", "50"]
      expectEq "the Inbox as mvault has it" ((said.splitOn "\"subject\"").length - 1) 13

    step "A formatted letter shows as it was made, and its image on the web is only counted: 'Show 1 image from the web' [LST-09, LST-10]" do
      mail.deliver "shop@shop.example" "alex@mail.example" letterMail
      leaveAndReturn
      openMessage LETTER
      reads "www.shop.example" 60
      offers "Show 1 image from the web"
      checkpoint "02-letter" "The letter reads 'Everything must go' and offers 'Show 1 image from the web'"

    step "Its link says where it really goes, 'elsewhere.example', before anything opens [LST-11]" do
      click (exactly "www.shop.example")
      reads "elsewhere.example"
      checkpoint "03-link" "It asks about 'elsewhere.example' and shows 'https://elsewhere.example/buy'"
      click (Find.alert "Cancel")
      click "Show as text"
      offers "Show formatted"

    step "'Keep' offers 'Forever', and the message then says 'kept for ever', until 'Not kept' [LIFE-02]" do
      act "Keep"
      click (Find.button "Forever")
      reads "kept for ever"
      act "Not kept"
      readsFrom "expires"
      back

    step "'Expire now' asks, the message goes to 'Recently expired', and 'Restore' brings it back [LIFE-04, LIFE-05]" do
      holdRow LETTER "Expire now"
      click "Expire now"
      reads "Expire this message now?"
      click (Find.alert "Expire now")
      gone LETTER
      goTo "Recently expired"
      holdRow LETTER "Restore"
      click "Restore"
      gone LETTER
      back
      reads LETTER

    step "Removed from the vault at a Mac, the phone erases itself and says so: 'Open your vault' [KEY-10, KEY-17]" do
      let said ← mail.owner ["devices"]
      let ids := (said.splitOn "{").filterMap fun p => if p.contains "\"kind\":\"device\"" then ((p.splitOn "\"id\":\"")[1]?).map fun r => (r.splitOn "\"").headD "" else none
      for id in ids do discard <| mail.owner ["revoke", id]
      leaveAndReturn
      reads "Open your vault" 60
      readsFrom "This device was removed from the vault"
      checkpoint "04-removed" "The phone says 'Open your vault' and 'This device was removed from the vault'"

    step "A new vault says 'Your vault is empty' [LST-20]" do
      none'.openOn { new := true }
      unlock none'
      reads "Your vault is empty" 60
      checkpoint "05-empty" "It says 'Your vault is empty' and names 'mvault import'"

end Day
