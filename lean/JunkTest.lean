import Vault.Junk
import Vault.Unsubscribe
import Lean.Data.Json

/-! # The junk check and Unsubscribe, on made-up mail: `lake exe junktest`

Every message here is invented, at `.example` names. Each says the verdict it must get and why; the clean ones are the
mail a check must not get wrong (newsletters, receipts, bank notices, sign-in codes, GitHub, calendars), and those
named after v1 are its real false alarms, made up again. -/

open Vault.Junk hiding check
open Vault.Unsubscribe Vault.Links

/-- The junk check, named apart from the test's own `check`. -/
def judge : Input → Result := Vault.Junk.check

structure S where
  bad : Nat := 0

def check (what : String) (ok : Bool) : StateT S IO Unit := do
  IO.println s!"{if ok then "ok  " else "FAIL"} {what}"
  unless ok do modify fun s => { s with bad := s.bad + 1 }

/-! ## Making mail up -/

def OWNER : String := "alex@home.example"

/-- How long hostile input may take, in milliseconds. It takes about a tenth of a second; work that grew with the square
of its size would take minutes. Ten seconds tells the two apart on a runner that is busy, where one second did not. -/
def SLOW : Nat := 10000

/-- What Cloudflare writes on mail it takes in. -/
def cf (v : String) : Header := ("arc-authentication-results", "i=1; mx.cloudflare.net; " ++ v)
/-- Everything passed for `d`. -/
def passed (d : String) : Header := cf s!"dkim=pass header.d={d} header.s=s1; dmarc=pass header.from={d}; spf=pass smtp.mailfrom=bounce.{d}"
def received (d : String) : Header := ("received", s!"from mail.{d} by mx.cloudflare.net")

/-- A plain message from a sender who passed everything, to the owner; each case changes what it is about. -/
def mail (name address : String) : Input :=
  let d := domainOf address
  { sender := ⟨name, address⟩, to := [⟨"Alex", OWNER⟩], subject := "Hello", text := "A plain note.",
    headers := [received d, passed d, ("from", s!"{name} <{address}>")], reached := [OWNER], domains := ["home.example"] }

def withHeaders (i : Input) (hs : List Header) : Input := { i with headers := hs ++ i.headers.drop 2 }

structure Case where
  name : String
  why : String
  input : Input
  want : Verdict

def newsletter : Input :=
  { mail "Shop Weekly" "news@shop.example" with
    subject := "This week: the autumn collection",
    text := "New arrivals are in. Read more on our blog.",
    html := "<p>New arrivals.</p><p><a href=\"https://click.mailer-esp.example/t/abc\">shop.example/blog</a></p>" ++
      "<p><a href=\"https://click.mailer-esp.example/t/def\">Unsubscribe</a></p>",
    headers := [received "shop.example", passed "shop.example", ("list-id", "<weekly.shop.example>"),
      ("list-unsubscribe", "<mailto:leave@shop.example?subject=unsubscribe>, <https://shop.example/u/abc123>"),
      ("list-unsubscribe-post", "List-Unsubscribe=One-Click")] }

def github : Input :=
  { mail "Pat Doe" "notifications@github.example" with
    to := [⟨"octo/widgets", "widgets@noreply.github.example"⟩], cc := [⟨"Mention", "mention@noreply.github.example"⟩],
    replyTo := [⟨"octo/widgets", "reply+AB12CD@reply.github.example"⟩],
    subject := "Re: [octo/widgets] Fix the build (PR #42)",
    text := "@alex can you look at this? https://github.example/octo/widgets/pull/42#issuecomment-1",
    html := "<p><a href=\"https://github.example/octo/widgets/pull/42\">github.example/octo/widgets/pull/42</a></p>",
    headers := [received "github.example", passed "github.example", ("list-id", "octo/widgets <widgets.octo.github.example>"),
      ("in-reply-to", "<octo/widgets/pull/42@github.example>"), ("list-unsubscribe", "<mailto:unsub+AB12@reply.github.example>")] }

def calendar : Input :=
  { mail "Calendar" "calendar-notification@calendar.example" with
    replyTo := [⟨"Robin", "robin@corp.example"⟩],
    subject := "Invitation: Team sync @ Wed 16 Dec 2026 10:00 - 10:30 (UTC)",
    text := "Robin invited you. Join: https://meet.example/abc-defg-hij",
    html := "<a href=\"https://meet.example/abc-defg-hij\">meet.example/abc-defg-hij</a> <a href=\"https://calendar.example/event?e=1\">More options</a>",
    attachments := ["invite.ics"] }

def bank : Input :=
  { mail "Riverside Bank" "alerts@riversidebank.example" with
    subject := "We noticed unusual activity on your card",
    text := "We noticed unusual activity on your card ending 4242. If this was you, there is nothing to do. Review it at https://riversidebank.example/activity",
    html := "<p>We noticed unusual activity.</p><a href=\"https://riversidebank.example/activity\">Review activity</a>" }

def gmailHeaders (d : String) : List Header :=
  [ ("delivered-to", OWNER),
    ("arc-authentication-results", s!"i=1; mx.google.com; dkim=pass header.i=@{d} header.s=s1 header.b=AbC; spf=pass (google.com: domain of bounce@{d} designates 192.0.2.1 as permitted sender) smtp.mailfrom=bounce@{d}; dmarc=pass (p=NONE sp=NONE dis=NONE) header.from={d}"),
    ("authentication-results", s!"mx.google.com; dkim=pass header.i=@{d} header.s=s1 header.b=AbC; spf=pass (google.com: domain of bounce@{d} designates 192.0.2.1 as permitted sender) smtp.mailfrom=bounce@{d}; dmarc=pass (p=NONE sp=NONE dis=NONE) header.from={d}") ]

def lotterySpam : Input :=
  { mail "Prize Desk" "winner@prizes-now.example" with
    to := [], subject := "YOU HAVE WON A PRIZE!!!",
    text := "Dear friend, you have won the lottery. Claim your prize now: https://prizes-now.example/claim",
    headers := [received "prizes-now.example", cf "dkim=none; spf=softfail smtp.mailfrom=prizes-now.example; dmarc=none header.from=prizes-now.example"] }

def cases : List Case :=
  [ -- what must come out clean
    ⟨"an order that has shipped", "a sender who passed everything, saying ordinary things", mail "Shop" "orders@shop.example", .clean⟩,
    ⟨"a newsletter whose links go through its mailer", "it shows its own site and is proven to be that site", newsletter, .clean⟩,
    ⟨"a newsletter through a known click counter", "v1: a counter stands between a link and the site it shows",
      { mail "Shop" "news@shop.example" with
        html := "<a href=\"https://shop.us1.list-manage.com/track/click?u=1\">shop.example/sale</a>",
        headers := [received "shop.example", cf "dkim=pass header.d=mcsv.net; spf=pass smtp.mailfrom=mcsv.net; dmarc=none"] }, .clean⟩,
    ⟨"a receipt with prices and a gift card", "money words from a proven shop are a receipt, not spam",
      { mail "Shop" "receipts@shop.example" with
        subject := "Your receipt #10042",
        text := "Total: $42.00. Gift card balance used: $10.00. View your order at https://shop.example/orders/10042" }, .clean⟩,
    ⟨"a bank's own notice of unusual activity", "account words from the proven bank, linking to the bank", bank, .clean⟩,
    ⟨"a sign-in code", "a code to verify your identity, from the service it is for",
      { mail "Service" "no-reply@accounts.service.example" with
        subject := "Your sign-in code",
        text := "Your sign-in code is 482910. Use it to verify your identity. If you did not ask for it, ignore this mail.",
        headers := [received "service.example", passed "service.example"] }, .clean⟩,
    ⟨"a GitHub notification", "to the repository, not to you, with replies to GitHub's own address", github, .clean⟩,
    ⟨"a calendar invitation", "replies go to the organiser, which counts for little", calendar, .clean⟩,
    ⟨"a group that rewrites its sender", "v1: \"'ann@corp.example' via Hikers\" names another address on purpose",
      { mail "'ann@corp.example' via Hikers" "hikers@groups.example" with
        headers := [received "groups.example", passed "groups.example", ("list-id", "<hikers.groups.example>"), ("list-unsubscribe", "<mailto:leave@groups.example>")] }, .clean⟩,
    ⟨"a person named Chase", "v1: a name that shares a word with a bank", mail "Chase Miller" "chase@miller.example", .clean⟩,
    ⟨"Apple Picking Weekly", "a brand's word in a longer name is not the brand", mail "Apple Picking Weekly" "news@orchard.example", .clean⟩,
    ⟨"a newsletter about a wallet, asking nothing", "v1: a brand in a subject that asks nothing",
      { mail "Crypto Weekly" "news@cryptoweekly.example" with
        subject := "What's new in MetaMask this week",
        html := "<a href=\"https://cryptoweekly.example/1\">Read</a>" }, .clean⟩,
    ⟨"a friend forwards a phishing mail", "v1: a forward's subject is someone else's, and the friend is proven",
      { mail "Pat" "pat@friend.example" with
        subject := "Fwd: Action Required on Apple Order W100",
        text := "Is this real?\n---------- Forwarded message ---------\nPlease verify your account: https://apple-orders.example/o" }, .clean⟩,
    ⟨"mail from the owner's own domain, proven", "the owner's other address wrote it", mail "Alex" "me@home.example", .clean⟩,
    ⟨"a newsletter fetched from Gmail", "Google's findings, with comments and several methods, prove it",
      { newsletter with via := .gmail, headers := gmailHeaders "shop.example" ++ newsletter.headers.drop 2 }, .clean⟩,
    ⟨"a link named as a file", "v1: report.pdf is not a site",
      { mail "Robin" "robin@corp.example" with html := "<a href=\"https://files.storage.example/abc\">report.pdf</a>" }, .clean⟩,
    ⟨"a newsletter about lotteries", "a proven sender's words count once, so news is not spam",
      { newsletter with subject := "Lottery reform and inheritance tax", text := "This week: the lottery, inheritance rules, and work from home." }, .clean⟩,
    ⟨"a shortened link from a friend", "a shortener alone counts for little",
      { mail "Pat" "pat@friend.example" with text := "Look at this: https://t.co/abc123" }, .clean⟩,
    ⟨"a note where you were a hidden recipient", "Bcc alone counts for little",
      { mail "Pat" "pat@friend.example" with to := [⟨"Robin", "robin@corp.example"⟩] }, .clean⟩,
    ⟨"a link to a name in one other script", "bücher is Latin throughout: an honest name in another language",
      { mail "Books" "shop@books.example" with html := "<a href=\"https://xn--bcher-kva.example/\">Shop</a>" }, .clean⟩,
    ⟨"old mail with no findings of the receiving server", "nothing proves it, which alone is not spam",
      { mail "Robin" "robin@corp.example" with headers := [("received", "from somewhere"), ("from", "robin@corp.example")] }, .clean⟩,
    ⟨"a shop's store on another site", "words that name no host cannot be a mismatch",
      { mail "Shop" "hello@shop.example" with html := "<a href=\"https://shop.storefront.example/\">Visit our store</a>" }, .clean⟩,
    ⟨"a delivery notice from a courier", "a proven courier tracking a parcel",
      { mail "Parcel Co" "track@parcelco.example" with
        subject := "Your parcel is on its way",
        html := "<a href=\"https://parcelco.example/track/1Z999\">parcelco.example/track/1Z999</a>" }, .clean⟩,
    -- what cannot be read in full is never clean
    ⟨"only part of it is here", "its body was cut short", { mail "Shop" "orders@shop.example" with whole := false }, .off⟩,
    ⟨"no headers at all", "nothing to check who sent it", { mail "Shop" "orders@shop.example" with headers := [] }, .off⟩,
    ⟨"a quote that never closes", "the rest of the HTML is not what a reader sees",
      { mail "Shop" "orders@shop.example" with html := "<p>Hi</p><a href=\"https://shop.example/x>Open</a> and the rest" }, .off⟩,
    -- what looks off, and is labelled nothing
    ⟨"replies go to a free mail account", "a company whose replies go to someone's private account",
      { mail "Acme Ltd" "billing@acme.example" with replyTo := [⟨"", "acme.billing@gmail.com"⟩] }, .off⟩,
    ⟨"DMARC failed, with no policy to refuse", "the domain says it did not send it, but does not ask to refuse such mail",
      withHeaders (mail "Shop" "orders@shop.example") [received "shop.example", cf "dkim=none; spf=pass smtp.mailfrom=other.example; dmarc=fail header.from=shop.example"], .off⟩,
    -- phishing
    ⟨"the owner's own domain, unproven", "JUNK-09: mail claiming the owner's domain with nothing to prove it",
      withHeaders (mail "Alex" "alex@home.example") [received "home.example", cf "dkim=none; spf=softfail smtp.mailfrom=home.example; dmarc=none"], .phishing⟩,
    ⟨"a subdomain of the owner's domain, unproven", "JUNK-09, under the owner's domain",
      withHeaders (mail "IT desk" "it@mail.home.example") [received "home.example", cf "dkim=none; spf=none; dmarc=none"], .phishing⟩,
    ⟨"the owner's domain, with a pass the sender wrote", "the topmost findings are not the receiving server's",
      withHeaders (mail "Alex" "alex@home.example") [("authentication-results", "mail.sender.example; dkim=pass header.d=home.example; dmarc=pass"), received "home.example"], .phishing⟩,
    ⟨"a bank refused by its own policy, with a pass written below", "the receiving server's DMARC failure under a reject policy counts, the forged pass does not",
      { mail "Riverside Bank" "alerts@riversidebank.example" with
        headers := [received "riversidebank.example", cf "dkim=none; spf=fail smtp.mailfrom=riversidebank.example; dmarc=fail header.from=riversidebank.example policy.dmarc=reject",
          ("authentication-results", "mx.cloudflare.net; dkim=pass header.d=riversidebank.example; dmarc=pass")] }, .phishing⟩,
    ⟨"the classic", "PayPal's name, a link showing paypal.com going elsewhere, and a limited account",
      { mail "PayPal" "service@pp-secure.example" with
        subject := "Your account has been limited",
        html := "<p>Your account has been limited.</p><a href=\"https://paypal.secure-login.example/\">www.paypal.com</a>",
        headers := [received "pp-secure.example", cf "dkim=none; spf=fail smtp.mailfrom=pp-secure.example; dmarc=none"] }, .phishing⟩,
    ⟨"a link that hides behind a user name", "bank.example@ an address, with account words",
      { mail "Security" "alerts@notices.example" with
        subject := "Unusual sign-in", text := "Unusual sign-in. Open https://bank.example@198.51.100.7/login now",
        headers := [received "notices.example", cf "dkim=none; spf=none; dmarc=none"] }, .phishing⟩,
    ⟨"a password field in the message", "no honest mail asks for a password inside it",
      { mail "Shop" "orders@shop.example" with html := "<form action=\"https://collect.example/p\"><input type=password name=p></form>" }, .phishing⟩,
    ⟨"a look-alike of a brand", "paypa1 is paypal with a one", mail "Service" "service@paypa1.example", .phishing⟩,
    ⟨"a look-alike of the owner's domain", "h0me is home with a zero", mail "Alex" "alex@h0me.example", .phishing⟩,
    ⟨"a sender in look-alike letters", "Apple's name, from аpple written with a Cyrillic а",
      mail "Apple" "id@xn--pple-43d.example", .phishing⟩,
    ⟨"a link in look-alike letters asking to verify", "аpple in Cyrillic, and a lure",
      { mail "Support" "help@support-desk.example" with
        subject := "Please verify your account",
        html := "<a href=\"https://xn--pple-43d.example/verify\">Verify now</a>", headers := [received "support-desk.example", cf "dmarc=none"] }, .phishing⟩,
    ⟨"an invoice that runs a program", "invoice.pdf.exe is a program made to look like a document",
      { mail "Accounts" "accounts@supplier.example" with attachments := ["Invoice.pdf.exe"] }, .phishing⟩,
    ⟨"a page to open and a full mailbox", "a web page as an attachment, with mailbox words, unproven",
      { mail "Mail admin" "admin@mailhost.example" with
        subject := "Your mailbox is full", attachments := ["Restore.htm"],
        headers := [received "mailhost.example", cf "dkim=none; spf=none; dmarc=none"] }, .phishing⟩,
    ⟨"a name that shows another address", "support@bank.example in the name, from somewhere else, asking to verify",
      { mail "support@riversidebank.example" "x7@mailer.other.example" with
        subject := "Verify your account",
        text := "Verify your account at https://mailer.other.example/v", headers := [received "other.example", cf "dmarc=none"] }, .phishing⟩,
    ⟨"a wallet named in the subject", "v1: Trust Wallet in a subject asking to verify, from elsewhere",
      { mail "Trust" "trust-support@wallet-verify.example" with
        subject := "Please verify your Trust Wallet",
        text := "Unverified accounts will be suspended. Please verify your wallet.", html := "<a href=\"https://verify.wallet-verify.example/w\">Verify</a>" }, .phishing⟩,
    ⟨"a link that runs code", "javascript: in place of a page, asking to confirm a password",
      { mail "IT" "it@corp-helpdesk.example" with
        subject := "Confirm your password", html := "<a href=\"java&#x0A;script:steal()\">Confirm</a>",
        headers := [received "corp-helpdesk.example", cf "dmarc=none"] }, .phishing⟩,
    -- spam
    ⟨"a lottery win", "unproven, a hidden recipient, spam's words, a shouting subject", lotterySpam, .spam⟩,
    ⟨"bulk mail with no way out", "a list with no unsubscribe, spam's words, unproven",
      { mail "Deals" "deals@bargains.example" with
        subject := "Limited time offer", text := "Act now: 100% free shipping on everything.",
        headers := [received "bargains.example", cf "dkim=none; spf=none; dmarc=none", ("list-id", "<deals.bargains.example>")] }, .spam⟩,
    ⟨"a reply to nothing", "RE: with nothing it replies to, spam's words, unproven",
      { mail "Mr Smith" "smith@offshore.example" with
        subject := "RE: your inheritance", text := "Dear friend, the unclaimed funds await your wire transfer.",
        headers := [received "offshore.example", cf "dkim=none; spf=none; dmarc=none"] }, .spam⟩,
    ⟨"spam that offers a way out", "JUNK-03: labelled all the same, and Unsubscribe is offered",
      { lotterySpam with headers := lotterySpam.headers ++ [("list-unsubscribe", "<https://prizes-now.example/out?u=1>")] }, .spam⟩ ]

/-! ## The tests -/

def has (r : Result) (part : String) : Bool := r.words.any fun w => (w.splitOn part).length > 1

def hostile (n : Nat) : String := Id.run do
  let mut s := ""
  for k in [0:n] do s := s ++ s!"<a href=\"https://x{k}.example/p?a=1&amp;b=2\">paypal.com</a>"
  return s

def tests : StateT S IO Unit := do
  -- every made-up message
  let mut wrong := 0
  for c in cases do
    let r := judge c.input
    let ok := r.verdict == c.want
    unless ok do
      wrong := wrong + 1
      IO.println s!"  {c.name}: {repr r.verdict}, wanted {repr c.want} ({c.why}); {r.words}"
  check s!"JUNK-02: all {cases.length} made-up messages get the verdict each must" (wrong == 0)
  check "at least 40 of them, both sides" (cases.length ≥ 40 && (cases.filter (·.want == .clean)).length ≥ 20)
  check "JUNK-02: the same input gives the same answer, reasons and words included"
    (cases.all fun c => (judge c.input).words == (judge c.input).words && (judge c.input).verdict == (judge c.input).verdict)
  check "JUNK-02: a reason for every verdict but nothing looks wrong, each one sentence"
    (cases.all fun c => let r := judge c.input; (r.verdict == .clean || !r.reasons.isEmpty) && r.words.all (·.endsWith "."))

  -- what cannot be read
  check "JUNK-02: what could not be read says so, and is never called clean"
    (cases.all fun c => let r := judge c.input; !r.unread || (r.verdict != .clean && r.reasons.any (·.family == .note)))
  let cut := judge { mail "Shop" "orders@shop.example" with whole := false }
  check "JUNK-02: a message only partly here says it is not complete" (cut.unread && has cut "not complete")
  let long := judge { mail "Shop" "orders@shop.example" with html := "".pushn 'x' (HTML_MAX + 1) }
  check "JUNK-02: past ten megabytes of HTML it says the end was not checked" (long.unread && long.verdict == .off && has long "too long")
  let encoded := judge { mail "Shop" "orders@shop.example" with html := "<a href=\"https://sh%zzop.example/\">x</a>" }
  check "a link whose address cannot be read makes the check incomplete" (encoded.unread && has encoded "could not be read")

  -- what the receiving server found [JUNK-09]
  let own := cases.filter fun c => (c.name.splitOn "owner's own domain, unproven").length > 1
  check "JUNK-09: mail claiming the owner's domain without proof reads as phishing" (own.all fun c => (judge c.input).verdict == .phishing)
  let r := judge (withHeaders (mail "Alex" "alex@home.example") [received "home.example", cf "dkim=none; dmarc=none"])
  check "JUNK-09: and says so in words" (has r "your own domain (home.example), but nothing proves it")
  let forgedBelow := { mail "Bank" "alerts@bank.example" with
    headers := [received "bank.example", cf "dmarc=fail header.from=bank.example policy.dmarc=reject", received "x", ("authentication-results", "mx.cloudflare.net; dmarc=pass; dkim=pass header.d=bank.example")] }
  check "JUNK-09: a pass the sender wrote below the receiving server's failure counts for nothing"
    ((judge forgedBelow).verdict == .phishing && !(judge forgedBelow).proven)
  let onTop := { mail "Bank" "alerts@bank.example" with headers := [("authentication-results", "evil.example; dkim=pass header.d=bank.example; dmarc=pass"), received "bank.example"] }
  check "JUNK-09: findings on top in another server's name prove nothing" (!(judge onTop).proven && has (judge onTop) "receiving server's own findings are not in it")
  let viaGmail := { mail "Shop" "news@shop.example" with via := .gmail, headers := gmailHeaders "shop.example" }
  check "JUNK-09: for mail fetched from Gmail, Google's findings count, and Cloudflare's name does not"
    ((judge viaGmail).proven && !(judge { viaGmail with via := .direct }).proven
      && !(judge { mail "Shop" "news@shop.example" with via := .gmail }).proven)
  let spoofOwn := { (withHeaders (mail "Alex" "alex@home.example") [received "home.example", cf "dkim=none; spf=softfail smtp.mailfrom=home.example; dmarc=none"]) with
    headers := [received "home.example", cf "dkim=none; spf=softfail smtp.mailfrom=home.example; dmarc=none", ("authentication-results", "mx.cloudflare.net; dkim=pass header.d=home.example; dmarc=pass header.from=home.example")] }
  check "only the receiving server is believed, never findings the sender wrote, and the owner's domain unproven is phishing [JUNK-09]"
    ((judge spoofOwn).verdict == .phishing && (judge spoofOwn).words == (judge { spoofOwn with headers := spoofOwn.headers.take 2 }).words
      && (judge (mail "Alex" "me@home.example")).verdict == .clean && (judge forgedBelow).verdict == .phishing && !(judge onTop).proven)
  check "keyOf: both names of findings are one kind, in any case"
    (keyOf "Authentication-Results" == .auth && keyOf "arc-authentication-results" == .auth && keyOf "received" == .other)

  let body := Lean.Json.mkObj [("text", "Total: $42.00"), ("html", "<a href=\"https://shop.example/o\">shop.example/o</a>"),
    ("headers", Lean.toJson [["Received", "from mail.shop.example by mx.cloudflare.net"], ["ARC-Authentication-Results", "i=1; mx.cloudflare.net; dkim=pass header.d=shop.example"]])]
  let fromBody := { sender := ⟨"Shop", "receipts@shop.example"⟩, domains := ["home.example"] : Input }.withBody body
  check "an input from the body a device keeps: text, HTML and every header, in order"
    (fromBody.headers.map (·.1) == ["received", "arc-authentication-results"] && (judge fromBody).proven && (judge fromBody).hosts == ["shop.example"])
  check "aligned SPF proves the sender, an ESP's does not"
    (provenFor (parseFound (cf "spf=pass smtp.mailfrom=bounce@mail.shop.example")) "shop.example" && !provenFor (parseFound (cf "spf=pass smtp.mailfrom=esp.example")) "shop.example")

  -- RFC 8601, read properly
  let f := parseFound ("authentication-results", "mx.cloudflare.net 1; spf=pass (sender IP is 192.0.2.1; it said \"x=y\") smtp.mailfrom=a.example; dkim/1=pass (2048-bit key; unprotected) header.d=a.example header.s=s1; dkim=fail header.d=esp.example; dmarc=pass action=none header.from=a.example")
  check "RFC 8601: comments holding ; and =, a version, several results of one method"
    (f.map (·.server) == some "mx.cloudflare.net"
      && (f.map fun f => f.methods.map fun m => (m.name, m.result)) == some [("spf", "pass"), ("dkim", "pass"), ("dkim", "fail"), ("dmarc", "pass")]
      && (f.map fun f => (f.methods.getD 1 default).prop "header.d") == some "a.example")
  let q := parseFound ("arc-authentication-results", "i=2; \"mx.google.com\"; dmarc=fail reason=\"not; aligned\" header.from=b.example")
  check "RFC 8601: an ARC instance, a quoted server, a quoted reason holding ;"
    (q.map (·.server) == some "mx.google.com" && (q.map fun f => f.methods.map (·.name)) == some ["dmarc"]
      && (q.map fun f => (f.methods.headD default).prop "header.from") == some "b.example")
  check "RFC 8601: no result at all is no method" ((parseFound ("authentication-results", "mx.cloudflare.net; none")).map (·.methods.length) == some 0)
  check "DKIM for an ESP's domain proves nothing for the sender"
    (!provenFor (parseFound (cf "dkim=pass header.d=esp.example")) "shop.example" && provenFor (parseFound (cf "dkim=pass header.i=@mail.shop.example")) "shop.example")

  -- links
  let s := scan "<div><a class=x href='https://a.example/?q=1&amp;r=2'>see <b>a.example</b></a><a href=https://b.example>b</a><!-- a > b <a href=\"https://hidden.example\">x</a> --><script>var a='<a href=\"https://s.example\">';</script><area href=\"https://c.example\"><form action=\"https://d.example\"></form></div>".toUTF8
  check "links: quotes, entities, unquoted values, comments and scripts read as a browser would"
    (s.links.map (·.href) == #["https://a.example/?q=1&r=2", "https://b.example", "https://c.example", "https://d.example"]
      && (s.links[0]!).shows == "see a.example" && s.forms == 1 && !s.broken)
  check "links: an anchor left open ends at the next one" ((scan "<a href=\"https://a.example\">one<a href=\"https://b.example\">two".toUTF8).links.map (·.shows) == #["one", "two"])
  check "hosts as a browser reads them: a user name, a backslash, a trailing dot, a port, %-encoding, tabs"
    (dest "https://bank.example@evil.example:8443/x" == .web "https" "bank.example" "evil.example"
      && hostOf "HTTPS:\\\\Evil.Example.\\path" == some "evil.example" && hostOf "https://%65vil.example/" == some "evil.example"
      && hostOf "ht\ttps://evil.example" == some "evil.example" && dest "mailto:a@b.example" == .other && dest "/relative" == .other
      && dest "JavaScript:alert(1)" == .code "javascript")
  check "bare addresses: dotted, one number, hex, and IPv6"
    (isIp "198.51.100.7" && isIp "3325256711" && isIp "0xc6.0x33.0x64.0x07" && isIp "[2001:db8::1]" && !isIp "shop.example" && !isIp "1password.example")
  check "punycode decodes: bücher, and nothing for what is not punycode"
    (punyDecode "bcher-kva" == some [98, 252, 99, 104, 101, 114] && punyDecode "a-?" == none)
  check "look-alike letters: mixed scripts and Cyrillic dressed as Latin, but not an honest name"
    (lookalike "xn--pple-43d.example" == some true && lookalike "xn--80ak6aa92e.example" == some true
      && lookalike "xn--bcher-kva.example" == some false && lookalike "shop.example" == some false && lookalike "xn--zz!.example" == none)
  check "sites: the registered name, under a country's second level too"
    (siteOf "mail.shop.example" == "shop.example" && siteOf "a.b.example.co.uk" == "example.co.uk" && siteOf "198.51.100.7" == "198.51.100.7")
  let words := judge { mail "Pat" "pat@friend.example" with html := "<a href=\"https://evil.example/x\">Click here</a>" }
  check "words that name no host are no mismatch" (words.verdict == .clean)
  let shows := judge { mail "Pat" "pat@friend.example" with html := "<a href=\"https://evil.example/x\">https://www.paypal.com/signin</a>" }
  check "LST-12: a link showing one site and going to another says both hosts" (has shows "shows www.paypal.com but goes to evil.example")
  check "every host is listed" ((judge newsletter).hosts == ["click.mailer-esp.example"])

  -- bounded work on hostile input
  let big := hostile 100000 ++ "".pushn '<' 0 ++ String.join (List.replicate 200000 "<div>") ++ "<a href=\"https://open.example/ never closes"
  let big := big ++ "".pushn 'y' (HTML_MAX - big.utf8ByteSize)
  -- made before the clock starts
  IO.println s!"     hostile HTML of {big.utf8ByteSize} bytes"
  let t0 ← IO.monoMsNow
  let rb := judge { mail "Shop" "orders@shop.example" with html := big, text := String.join (List.replicate 20000 "https://t.example/ ") }
  let t1 ← IO.monoMsNow
  IO.println s!"     10 MB of HTML, 100,000 links, 200,000 open tags, a quote that never closes, 20,000 links in the text: {t1 - t0} ms"
  check "LST-14: hostile HTML at the limit is read in time that does not grow with its tricks" (t1 - t0 < SLOW && rb.unread && rb.verdict != .clean && has rb "more than 10000 links")
  let deep := String.join (List.replicate 500000 "<a href='") ++ String.join (List.replicate 300000 "<!--")
  let t2 ← IO.monoMsNow
  let rd := judge { mail "Shop" "orders@shop.example" with html := deep }
  let t3 ← IO.monoMsNow
  IO.println s!"     half a million unclosed quotes and comments: {t3 - t2} ms"
  check "LST-14: unclosed quotes and comments by the hundred thousand finish the same way" (t3 - t2 < SLOW && rd.unread)

  -- labels [JUNK-01, JUNK-03, JUNK-10]
  check "JUNK-01: spam is labelled Spam?, phishing Phishing?, and off or clean nothing"
    (cases.all fun c => label c.input == match c.want with | .spam => some .spam | .phishing => some .phishing | _ => none)
  let spamWay := (cases.find? (·.name == "spam that offers a way out")).map (·.input) |>.getD default
  check "JUNK-03: spam that offers a proper way out is labelled, and Unsubscribe is offered beside it"
    (label spamWay == some .spam && (offer spamWay).isSome)
  let provenSpam := { lotterySpam with headers := [received "prizes-now.example", passed "prizes-now.example"] }
  check "a proven sender can still send spam" ((judge provenSpam).verdict == .spam)
  check "JUNK-10: a cleared sender loses Spam? when the mail proves to be theirs"
    (label { provenSpam with cleared := ["Winner@Prizes-Now.example"] } == none)
  check "JUNK-10: not when it does not prove to be theirs" (label { lotterySpam with cleared := ["winner@prizes-now.example"] } == some .spam)
  check "JUNK-10: Not junk keeps that message from being labelled again" (label { lotterySpam with kept := true } == none)
  let phishy := (cases.find? (·.name == "the classic")).map (·.input) |>.getD default
  check "JUNK-10: clearing never removes Phishing?" (label { phishy with cleared := ["service@pp-secure.example"], kept := true } == some .phishing)
  check "the owner wrote to this proven sender: its words are not spam" ((judge { provenSpam with wroteTo := true }).verdict != .spam)
  check "the owner wrote to an unproven one: that counts for nothing, as anyone can write a From"
    ((judge { lotterySpam with wroteTo := true }).verdict == .spam)
  check "LST-12: a link in phishing asks once more" (asksAgain (judge phishy) && !asksAgain (judge newsletter))
  check "mail the owner sent is never checked" ((judge { phishy with byOwner := true }).verdict == .clean)

  -- the rules and Apple's model together [JUNK-01]
  let did (i : Input) (m : Option Model) : Decision := (outcome i m).decision
  let sureSpam : Model := { kind := .spam, sure := true, reasons := ["It offers a prize for nothing."], how := .pcc }
  let maybeSpam : Model := { kind := .spam, reasons := ["It may be selling something."] }
  let phishModel : Model := { kind := .phishing, reasons := ["It asks for a password on a page that is not the bank's."] }
  let cleanModel : Model := { kind := .clean, sure := true }
  let offMail := (cases.find? (·.name == "replies go to a free mail account")).map (·.input) |>.getD default
  let plain := mail "Shop" "orders@shop.example"
  let contact := { mail "Pat" "pat@friend.example" with cleared := ["pat@friend.example"] }
  let unprovenContact := { lotterySpam with cleared := ["winner@prizes-now.example"] }
  check "the inputs: a lottery is spam, a free-mail reply off, a shop's note clean, a contact proven [JUNK-01]"
    ((judge lotterySpam).verdict == .spam && (judge offMail).verdict == .off && (judge plain).verdict == .clean
      && (judge contact).proven && clearedSender contact && !(judge unprovenContact).proven)
  check "spam by the rules alone moves to Junk, with the rules' spam reasons [JUNK-01]"
    (did lotterySpam none == .move ((judge lotterySpam).reasons.filter (·.family == .spam) |>.map (·.says))
      && (did lotterySpam (some maybeSpam)).moves && (did lotterySpam (some cleanModel)).moves)
  check "spam by the rules from a cleared sender it does not prove to be still moves [JUNK-01]"
    (did unprovenContact none).moves
  check "spam by the rules from a proven contact does not move, and is not labelled [JUNK-01]"
    (did { provenSpam with cleared := ["winner@prizes-now.example"] } none == .none
      && did { provenSpam with cleared := ["winner@prizes-now.example"] } (some sureSpam) == .none)
  check "Not junk: kept spam neither moves nor is labelled Spam?, whatever the model says [JUNK-01]"
    (did { lotterySpam with kept := true } none == .none && did { lotterySpam with kept := true } (some sureSpam) == .none
      && did { offMail with kept := true } (some maybeSpam) == .none)
  check "the model sure of spam, and the rules find something off: it moves, with both sets of reasons [JUNK-01]"
    (match did offMail (some sureSpam) with
      | .move rs => rs.contains "It offers a prize for nothing." && rs.length > 1
      | _ => false)
  check "the model sure of spam, and the rules find nothing: only labelled Spam? [JUNK-01]"
    (did plain (some sureSpam) == .label .spam sureSpam.reasons)
  check "the model unsure of spam: labelled Spam?, never moved [JUNK-01]"
    (did offMail (some maybeSpam) == .label .spam maybeSpam.reasons && did plain (some maybeSpam) == .label .spam maybeSpam.reasons)
  check "the model's spam on a proven contact's mail: nothing [JUNK-01]"
    (did contact (some sureSpam) == .none && did contact (some maybeSpam) == .none)
  check "phishing by the rules is labelled Phishing?, never moved, whatever the model says [JUNK-01]"
    ([none, some cleanModel, some sureSpam, some maybeSpam].all fun m => (did phishy m).flag == some .phishing && !(did phishy m).moves)
  check "phishing by the rules stays labelled for a cleared sender and a kept message [JUNK-01]"
    ((did { phishy with cleared := ["service@pp-secure.example"], kept := true } (some sureSpam)).flag == some .phishing)
  check "phishing by the model, sure or not, is labelled Phishing? with its reasons, never moved [JUNK-01]"
    (did plain (some phishModel) == .label .phishing phishModel.reasons
      && (did plain (some { phishModel with sure := true })).flag == some .phishing
      && (did lotterySpam (some phishModel)).flag == some .phishing && !(did lotterySpam (some phishModel)).moves)
  check "a proven contact's mail can still be labelled Phishing? [JUNK-01]"
    ((did contact (some phishModel)).flag == some .phishing && (did { contact with kept := true } (some phishModel)).flag == some .phishing)
  check "the model saying clean changes nothing the rules decided [JUNK-01]"
    (did plain (some cleanModel) == .none && did offMail (some cleanModel) == .none && (did lotterySpam (some cleanModel)).moves)
  check "no model: every made-up message is labelled as the rules alone label it, spam now moved [JUNK-01]"
    (cases.all fun c => (did c.input none).flag == label c.input && ((did c.input none).moves == (label c.input == some .spam)))
  check "no model: the kept and cleared cases too [JUNK-01]"
    ([{ lotterySpam with kept := true }, { provenSpam with cleared := ["winner@prizes-now.example"] }, unprovenContact,
      { phishy with kept := true }].all fun i => (did i none).flag == label i)
  check "what opening it says: the stronger of the rules and the model, the model's reasons after the rules' [JUNK-01]"
    ((outcome plain (some sureSpam)).level == .spam && (outcome plain (some maybeSpam)).level == .off
      && (outcome lotterySpam (some cleanModel)).level == .spam && (outcome plain (some phishModel)).level == .phishing
      && (outcome plain none).level == .clean
      && (outcome offMail (some sureSpam)).reasons == (judge offMail).words ++ sureSpam.reasons ++ [How.pcc.text]
      && (outcome offMail none).reasons == (judge offMail).words)
  check "findings forged below the receiving server's change nothing that happens, with the model or without [JUNK-01, JUNK-09]"
    ([none, some sureSpam, some maybeSpam, some phishModel].all fun m =>
      outcome forgedBelow m == outcome { forgedBelow with headers := forgedBelow.headers.take 2 } m)

  -- unsubscribe [UNS-01, UNS-02]
  check "UNS-02: one tap where the list offers it and the sender's DKIM passed"
    (offer newsletter == some { way := .oneClick "https://shop.example/u/abc123", goesTo := "shop.example" } && POST_BODY == "List-Unsubscribe=One-Click")
  let espSigned := { newsletter with headers := [received "shop.example", cf "dkim=pass header.d=esp.example; spf=pass smtp.mailfrom=esp.example; dmarc=pass header.from=shop.example"] ++ newsletter.headers.drop 2 }
  check "UNS-02: a signature of another domain gives the page, not one tap"
    ((offer espSigned).map (·.way) == some (.page "https://shop.example/u/abc123"))
  let forgedSig := { espSigned with headers := espSigned.headers ++ [("authentication-results", "mx.cloudflare.net; dkim=pass header.d=shop.example")] }
  check "UNS-02: nor one the sender wrote below" ((offer forgedSig).map (·.way) == some (.page "https://shop.example/u/abc123"))
  let noPost := { newsletter with headers := newsletter.headers.filter (·.1 != "list-unsubscribe-post") }
  check "UNS-02: without List-Unsubscribe-Post, the page" ((offer noPost).map (·.way) == some (.page "https://shop.example/u/abc123"))
  let mailOnly := { newsletter with headers := (newsletter.headers.filter (·.1 != "list-unsubscribe")) ++ [("list-unsubscribe", "<http://shop.example/u>, <mailto:leave@shop.example?subject=Remove%20me&body=please>")] }
  check "UNS-02: without an https page, a mail ready to send, never http"
    (offer mailOnly == some { way := .mail "leave@shop.example" "Remove me" "please", goesTo := "leave@shop.example" })
  check "UNS-01: shows where it goes: the host, or the address" ((offer newsletter).map (·.goesTo) == some "shop.example")
  check "UNS-01: never on mail that looks off or like phishing"
    (unsubscribe .off newsletter == none && unsubscribe .phishing newsletter == none && (unsubscribe .clean newsletter).isSome)
  let textOnly := { mail "Shop" "news@shop.example" with text := "Unsubscribe: https://shop.example/unsubscribe", html := "<a href=\"https://shop.example/unsubscribe\">Unsubscribe</a>" }
  check "UNS-01: never from links in the text" (offer textOnly == none)
  check "addresses that hide their host, or are a bare address, are not offered"
    (ways (Facts.of [("list-unsubscribe", "<https://shop.example@evil.example/u>, <https://198.51.100.7/u>, <javascript:x>")]) true == none)
  check "a folded header and an entry left open"
    ((ways (Facts.of [("list-unsubscribe", "<https://shop.example/\r\n u?x=1>, <mailto:a@b.example")]) false).map (·.way) == some (.page "https://shop.example/u?x=1"))
  check "UNS-02: a 2xx answer is accepted, anything else is not" (accepted 200 && accepted 204 && !accepted 302 && !accepted 500)

/-- The cases the server's own reading (src/sort/auth.ts) is held to as well: both must say the same of each. -/
def arrivalTests : StateT S IO Unit := do
  let path ← (["test/fixtures/auth-cases.json", "../test/fixtures/auth-cases.json"].filterM fun p => (System.FilePath.mk p).pathExists)
  let some path := path.head? | check "test/fixtures/auth-cases.json is there" false
  let cases := (Lean.Json.parse (← IO.FS.readFile path)).toOption.bind (·.getArr?.toOption) |>.getD #[]
  check "JUNK-11: the shared cases are read" (cases.size ≥ 10)
  for c in cases do
    let get (k : String) : String := (c.getObjValAs? String k).toOption.getD ""
    let via : Via := if get "via" == "gmail" then .gmail else .direct
    let hs := ((c.getObjValAs? (Array (Array String)) "headers").toOption.getD #[]).toList.filterMap fun h => do return (← h[0]?, ← h[1]?)
    let own := (c.getObjValAs? (List String) "own").toOption.getD []
    let want := (c.getObjValAs? String "junk").toOption == some "auth"
    check s!"JUNK-11: {get "name"}" (arrivalJunk via hs (get "from") own == want)

def main : IO UInt32 := do
  let ((), s) ← (do tests; arrivalTests).run {}
  IO.println (if s.bad == 0 then "junktest: all hold" else s!"junktest: {s.bad} FAILED")
  return if s.bad == 0 then 0 else 1
