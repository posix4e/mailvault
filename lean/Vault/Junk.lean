import Lean.Data.Json
import Vault.Links

/-! # Spam or phishing? (JUNK)

What a device makes of one message: a handful of rules, each a reason in words with a weight, and the weights give one
of four verdicts. Nothing is learned or fetched, and nothing reads the clock or the device, so every device gives the
same answer for the same message (JUNK-02).

Two things make it hard to fool, and are proved below rather than tried:

* **Only the receiving server is believed** (JUNK-09). A sender can write any `Authentication-Results` into a message.
  The server that took it in (Cloudflare for mail to the owner's domains, Google for mail fetched from Gmail) writes its
  own above everything the sender wrote, so only the topmost such header counts, and only when that server signed it
  with its own name. One placed lower never changes the answer (`forged_changes_nothing`).
* **Precision first.** A label is a claim about someone's mail, so a rule that fires on ordinary mail weighs little:
  newsletters, receipts, bank notices, sign-in codes, GitHub and calendar mail come out clean. Mail whose sender the
  receiving server proved is given the benefit of the doubt on its words, never on its links.

The rules were learned in v1 (`docs/spam-design.md` there); the code is new. -/

namespace Vault.Junk
open Lean Vault.Links

/-! ## What goes in -/

structure Addr where
  name : String := ""
  address : String := ""
  deriving Repr, BEq, Inhabited, FromJson

/-- One header: its name lowercase, its value as written. -/
abbrev Header := String × String

/-- How the message reached the vault, which names the server whose findings count. -/
inductive Via where
  | direct | gmail
  deriving DecidableEq, Repr, Inhabited

/-- The name the receiving server signs its findings with (RFC 8601's authserv-id). -/
def Via.server : Via → String
  | .direct => "mx.cloudflare.net"
  | .gmail => "mx.google.com"

/-- One message, as a device has it, and what the device knows beside it. -/
structure Input where
  sender : Addr
  replyTo : List Addr := []
  to : List Addr := []
  cc : List Addr := []
  subject : String := ""
  text : String := ""
  html : String := ""
  /-- Every header, top first, as the body keeps them (src/derive/index.ts). -/
  headers : List Header := []
  attachments : List String := []
  /-- Which of the owner's addresses it reached. -/
  reached : List String := []
  /-- `false`: only part of it is here (headers only, cut short, or it could not be parsed). -/
  whole : Bool := true
  via : Via := .direct
  /-- The owner's own domains. -/
  domains : List String := []
  /-- The owner has written to this sender. -/
  wroteTo : Bool := false
  /-- Senders the owner cleared with "Not junk" or "Add to contacts", lowercase. -/
  cleared : List String := []
  /-- The owner said "Not junk" of this very message (JUNK-10). -/
  kept : Bool := false
  /-- Mail the owner sent: never checked. -/
  byOwner : Bool := false
  deriving Inhabited

/-! ## The headers a check reads, and nothing else -/

/-- The headers that matter, by kind. Every other header is `other` and never read. -/
inductive Key where
  | auth | listUnsubscribe | listUnsubscribePost | listId | precedence | inReplyTo | references | other
  deriving DecidableEq, Repr

def keyOf (k : String) : Key :=
  match lower k with
  | "authentication-results" | "arc-authentication-results" => .auth
  | "list-unsubscribe" => .listUnsubscribe
  | "list-unsubscribe-post" => .listUnsubscribePost
  | "list-id" => .listId
  | "precedence" => .precedence
  | "in-reply-to" => .inReplyTo
  | "references" => .references
  | _ => .other

def firstOf (hs : List Header) (k : Key) : Option String := (hs.find? (keyOf ·.1 == k)).map (·.2)

/-- All a check takes from the headers: whether there are any, the topmost findings, and the first of each other kind. -/
structure Facts where
  any : Bool
  auth : Option Header
  listUnsubscribe : Option String
  listUnsubscribePost : Option String
  listId : Option String
  precedence : Option String
  inReplyTo : Option String
  references : Option String
  deriving Inhabited

def Facts.of (hs : List Header) : Facts :=
  { any := !hs.isEmpty, auth := hs.find? (keyOf ·.1 == .auth), listUnsubscribe := firstOf hs .listUnsubscribe,
    listUnsubscribePost := firstOf hs .listUnsubscribePost, listId := firstOf hs .listId, precedence := firstOf hs .precedence,
    inReplyTo := firstOf hs .inReplyTo, references := firstOf hs .references }

/-! ## What the receiving server found (RFC 8601) -/

inductive Tok where
  | word (s : String) | quoted (s : String) | semi | eq | note (s : String)
  deriving Repr, BEq, Inhabited

/-- A header's value as words, quoted strings, `;`, `=` and comments; a backslash quotes the next character. -/
def tokens (v : String) : List Tok := Id.run do
  let mut out : Array Tok := #[]
  let mut word := ""
  let mut depth := 0
  let mut quoted : Option String := none
  let mut note := ""
  let mut escaped := false
  for c in v.toList.take 8192 do
    if let some q := quoted then
      if escaped then
        quoted := some (q.push c)
        escaped := false
      else if c == '\\' then escaped := true
      else if c == '"' then
        out := out.push (.quoted q)
        quoted := none
      else quoted := some (q.push c)
    else if depth > 0 then
      if escaped then
        note := note.push c
        escaped := false
      else if c == '\\' then escaped := true
      else if c == '(' then depth := depth + 1
      else if c == ')' then
        depth := depth - 1
        if depth == 0 then
          out := out.push (.note note)
          note := ""
      else note := note.push c
    else
      let special := c == ';' || c == '=' || c == '(' || c == '"' || c.toNat ≤ 32
      if special && !word.isEmpty then
        out := out.push (.word word)
        word := ""
      if c == ';' then out := out.push .semi
      else if c == '=' then out := out.push .eq
      else if c == '(' then depth := 1
      else if c == '"' then quoted := some ""
      else if !special then word := word.push c
  if !word.isEmpty then out := out.push (.word word)
  return out.toList

structure Method where
  /-- `dkim`, `spf`, `dmarc`, `arc`…, lowercase, any version dropped. -/
  name : String
  result : String
  /-- `header.d`, `smtp.mailfrom`, `policy.dmarc`… lowercase, with their values. -/
  props : List (String × String) := []
  /-- What its comments said, lowercase: Google writes a DMARC policy there. -/
  notes : String := ""
  deriving Repr, BEq, Inhabited

def Method.prop (m : Method) (k : String) : String := (m.props.lookup k).getD ""

structure Found where
  /-- Who wrote it (the authserv-id), lowercase. -/
  server : String
  methods : List Method
  deriving Repr, BEq, Inhabited

private def text? : Tok → Option String
  | .word s | .quoted s => some s
  | _ => none

/-- One `method=result` with its reason and properties; nothing for what does not start so. -/
def methodOf (ts : List Tok) : Option Method :=
  let notes := " ".intercalate (ts.filterMap fun | .note n => some (lower n) | _ => none)
  match ts.filter (fun | .note _ => false | _ => true) with
  | .word m :: .eq :: r :: rest => do
    let result ← text? r
    let rec props : List Tok → List (String × String)
      | k :: .eq :: v :: more => match text? k, text? v with
        | some k, some v => if k.contains '.' then (lower k, v) :: props more else props more
        | _, _ => props more
      | _ :: more => props more
      | [] => []
    some { name := lower (((m.splitOn "/").headD m).trimAscii.toString), result := lower result, props := props rest, notes }
  | _ => none

def splitSemi (ts : List Tok) : List (List Tok) :=
  (ts.foldl (fun (acc : List (List Tok)) t => if t == .semi then [] :: acc else match acc with
    | cur :: done => (cur ++ [t]) :: done
    | [] => [[t]]) [[]]).reverse

/-- An `Authentication-Results` value, or an `ARC-Authentication-Results` one, which starts with its instance (`i=1;`). -/
def parseFound (h : Header) : Option Found := do
  let groups := splitSemi (tokens h.2)
  let groups := if lower h.1 == "arc-authentication-results" then groups.drop 1 else groups
  let server ← (groups.headD []).findSome? text?
  return { server := lower server, methods := (groups.drop 1).filterMap methodOf }

/-- What the server that received it found, when the topmost findings are that server's own. -/
def receiverFound (via : Via) (f : Facts) : Option Found :=
  (f.auth.bind parseFound).filter (·.server == via.server)

/-- The domain a DKIM result is for: `header.d`, or the domain of `header.i`. -/
def Method.dkimDomain (m : Method) : String :=
  let d := lower (m.prop "header.d")
  if !d.isEmpty then d else domainOf (m.prop "header.i")

/-- The same registered name, as DMARC's relaxed alignment has it. -/
def aligned (d sender : String) : Bool := !d.isEmpty && !sender.isEmpty && siteOf d == siteOf sender

/-- The receiving server passed a DKIM signature of the sender's own domain. -/
def dkimFor (found : Option Found) (domain : String) : Bool :=
  found.any fun f => f.methods.any fun m => m.name == "dkim" && m.result == "pass" && aligned m.dkimDomain domain

/-- The receiving server proved the mail is the sender domain's: DMARC passed for it, or a DKIM signature or SPF of that
domain did, as DMARC itself would count them. -/
def provenFor (found : Option Found) (domain : String) : Bool :=
  let mailfrom (m : Method) := let v := m.prop "smtp.mailfrom"; if v.contains '@' then domainOf v else lower v
  dkimFor found domain || found.any fun f => f.methods.any fun m =>
    (m.name == "dmarc" && m.result == "pass" && (m.prop "header.from" == "" || aligned (m.prop "header.from") domain))
      || (m.name == "spf" && m.result == "pass" && aligned (mailfrom m) domain)

/-- What the vault puts in Junk by itself as mail arrives, on the receiving server's own findings only (JUNK-11): DMARC
failed and the sender asks that such mail be refused or set aside, and no forwarder vouches for it; or it claims one of the
owner's domains and nothing proves it. With no findings of that server, nothing. `src/sort/auth.ts` is the same on the
server, and `test/fixtures/auth-cases.json` holds both to every case. -/
def arrivalJunk (via : Via) (hs : List Header) (sender : String) (own : List String) : Bool :=
  match receiverFound via (Facts.of hs) with
  | none => false
  | some f =>
    let domain := domainOf (trim sender)
    let strict := (f.methods.find? fun m => m.name == "dmarc" && m.result == "fail").any fun d =>
      ["reject", "quarantine"].contains (lower (d.prop "policy.dmarc"))
        || (let b := d.notes.toUTF8; ["p=reject", "p=quarantine"].any fun p => findCI b 0 p.toUTF8 < b.usize)
    let forwarded := f.methods.any fun m => m.name == "arc" && m.result == "pass"
    (strict && !forwarded) || (!domain.isEmpty && own.any (fun d => within domain (lower d)) && !provenFor (some f) domain)

/-! ## What comes out -/

/-- The four answers, in order. -/
inductive Verdict where
  | clean | off | spam | phishing
  deriving DecidableEq, Repr, Inhabited

def Verdict.text : Verdict → String
  | .clean => "Nothing looks wrong"
  | .off => "Some things look off"
  | .spam => "Looks like spam"
  | .phishing => "Looks like phishing"

/-- What a reason counts towards. A note counts for nothing: it says what could not be read, or why something did not count. -/
inductive Family where
  | phish | spam | note
  deriving DecidableEq, Repr, Inhabited

structure Reason where
  family : Family
  weight : Nat
  /-- One short sentence for the owner. -/
  says : String
  deriving Repr, Inhabited

structure Result where
  verdict : Verdict
  reasons : List Reason
  /-- Its text or links could not all be read: it never says nothing looks wrong. -/
  unread : Bool
  /-- The receiving server proved it is the sender's. -/
  proven : Bool
  /-- Every host its links go to, at most `HOSTS`. -/
  hosts : List String
  deriving Inhabited

def Result.words (r : Result) : List String := r.reasons.map (·.says)

/-- Phishing from this much phishing weight, spam from this much spam weight, "some things look off" from this much of either. -/
def PHISH_AT : Nat := 4
def SPAM_AT : Nat := 3
def OFF_AT : Nat := 2

/-- Past these a message is not read further, and the check says so. -/
def HTML_MAX : Nat := 10 * 1024 * 1024
def TEXT_MAX : Nat := 1024 * 1024
def HOSTS : Nat := 100

/-! ## The lists -/

/-- Names a phishing message puts in a sender's name, and the domains each one's mail really comes from. -/
def BRANDS : List (String × List String) :=
  [ ("paypal", ["paypal.com", "paypal.co.uk"]), ("apple", ["apple.com", "icloud.com"]), ("icloud", ["apple.com", "icloud.com"]),
    ("microsoft", ["microsoft.com", "microsoftonline.com", "office.com", "outlook.com", "live.com"]),
    ("outlook", ["microsoft.com", "outlook.com", "live.com"]), ("office 365", ["microsoft.com", "office.com"]),
    ("google", ["google.com", "gmail.com", "youtube.com"]), ("gmail", ["google.com", "gmail.com"]),
    ("amazon", ["amazon.com", "amazon.co.uk", "amazon.de", "amazonses.com", "amazonaws.com"]), ("netflix", ["netflix.com"]),
    ("dhl", ["dhl.com", "dhl.de"]), ("fedex", ["fedex.com"]), ("ups", ["ups.com"]), ("usps", ["usps.com", "usps.gov"]),
    ("irs", ["irs.gov"]), ("docusign", ["docusign.com", "docusign.net"]), ("dropbox", ["dropbox.com", "dropboxmail.com"]),
    ("coinbase", ["coinbase.com"]), ("chase", ["chase.com", "jpmorgan.com"]), ("wells fargo", ["wellsfargo.com"]),
    ("bank of america", ["bankofamerica.com", "bofa.com"]), ("facebook", ["facebook.com", "facebookmail.com", "meta.com"]),
    ("instagram", ["instagram.com", "facebookmail.com"]), ("linkedin", ["linkedin.com"]), ("cloudflare", ["cloudflare.com"]),
    ("metamask", ["metamask.io"]), ("binance", ["binance.com"]), ("trust wallet", ["trustwallet.com"]),
    ("github", ["github.com"]), ("stripe", ["stripe.com"]) ]

/-- Words a sender's name adds to a brand: "PayPal Security", "Microsoft account team". A name that is a brand and
these alone is the brand speaking; "Chase Miller" and "Apple Picking Weekly" are not. -/
def FILLER : List String :=
  ["security", "support", "service", "services", "team", "account", "accounts", "billing", "customer", "care", "help",
   "center", "centre", "alert", "alerts", "notice", "notification", "notifications", "no-reply", "noreply", "info",
   "online", "inc", "inc.", "official", "verification", "department", "dept", "id", "pay", "the", "-", "|", ":"]

/-- Click counters and the like that stand between a link and where it goes on a sender's behalf. Sites. -/
def REDIRECTORS : List String :=
  ["list-manage.com", "mailchimp.com", "mcsv.net", "sendgrid.net", "mandrillapp.com", "mailgun.org", "mailgun.net",
   "hubspotlinks.com", "hubspotemail.net", "rs6.net", "exacttarget.com", "sailthru.com", "klaviyomail.com", "klclick.com",
   "mlsend.com", "convertkit-mail.com", "substack.com", "beehiiv.com", "postmarkapp.com", "awstrack.me", "outlook.com",
   "urldefense.com", "mimecast.com", "ct.sendgrid.net"]

/-- Shorteners, which hide where a link goes from anyone who reads it. Sites. -/
def SHORTENERS : List String :=
  ["bit.ly", "tinyurl.com", "t.co", "goo.gl", "ow.ly", "is.gd", "buff.ly", "rebrand.ly", "cutt.ly", "shorturl.at",
   "tiny.cc", "rb.gy", "t.ly", "s.id", "v.gd", "bit.do", "shorte.st", "adf.ly"]

/-- Mail anyone can open an account at: a company's replies do not go there. -/
def FREEMAIL : List String :=
  ["gmail.com", "googlemail.com", "yahoo.com", "outlook.com", "hotmail.com", "live.com", "aol.com", "icloud.com",
   "proton.me", "protonmail.com", "gmx.com", "gmx.de", "mail.com", "yandex.com", "yandex.ru", "zoho.com", "qq.com"]

/-- Files that run a program when opened. -/
def RUNS : List String :=
  ["exe", "scr", "com", "pif", "bat", "cmd", "js", "jse", "vbs", "vbe", "wsf", "wsh", "hta", "msi", "lnk", "iso", "img",
   "vhd", "jar", "ps1", "reg", "cpl", "appx", "dmg", "pkg", "app"]

/-- Files that open a page, which is how fake sign-in pages travel. -/
def PAGES : List String := ["html", "htm", "shtml", "xhtml", "svg"]

/-- What a link's words end in when they name a file, not a place: report.pdf is not a site. -/
def FILES : List String :=
  ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "csv", "jpg", "jpeg", "png", "gif", "zip", "html", "htm",
   "php", "aspx", "ics", "mp3", "mp4", "mov"]

/-- What a page that wants a password says. -/
def LURES : List String :=
  ["verify your account", "verify your identity", "confirm your account", "confirm your identity", "confirm your password",
   "update your payment", "update your billing", "account has been suspended", "account will be suspended",
   "verify your wallet", "account has been locked", "account has been limited", "account is locked", "unusual sign-in",
   "unusual activity", "suspicious activity", "password expires", "password will expire", "password has expired",
   "your mailbox is full", "mailbox quota", "validate your mailbox", "failed delivery attempt", "re-activate your account",
   "reactivate your account"]

/-- What mail nobody asked for says. -/
def SPAM_WORDS : List String :=
  ["you have won", "you've won", "claim your prize", "lottery", "act now", "limited time offer", "100% free", "risk-free",
   "no credit check", "earn money fast", "make money fast", "work from home", "crypto giveaway", "double your bitcoin",
   "inheritance", "dear friend", "viagra", "cialis", "casino", "miracle cure", "lose weight fast", "unclaimed funds",
   "wire transfer", "gift card", "cash prize", "congratulations, you", "100% guaranteed", "million dollars"]

/-! ## Reading the message once -/

/-- What every rule reads, worked out once. -/
structure Seen where
  i : Input
  f : Facts
  found : Option Found
  domain : String
  site : String
  proven : Bool
  own : List String
  scan : Scan
  /-- Every link read, and where it goes. -/
  links : Array (Link × Dest)
  /-- The subject and the text, lowercase ASCII, as bytes. -/
  words : ByteArray
  unread : List String

def lowerBytes (s : ByteArray) : ByteArray := Id.run do
  let mut out := ByteArray.emptyWithCapacity s.size
  for b in s do out := out.push (lowerB b)
  return out

/-- Whether `needle`, lowercase ASCII, stands anywhere in `hay`. -/
def has (hay : ByteArray) (needle : String) : Bool := findCI hay 0 needle.toUTF8 < hay.usize

def see (i : Input) (f : Facts) : Seen :=
  let found := receiverFound i.via f
  let domain := domainOf (trim i.sender.address)
  let html := i.html.toUTF8
  let text := i.text.toUTF8
  let scan := Links.scan html HTML_MAX.toUSize
  let words := lowerBytes ((i.subject ++ "\n").toUTF8 ++ text.extract 0 TEXT_MAX)
  let inText := bare text TEXT_MAX.toUSize
  let links := (scan.links ++ inText).map fun l => (l, dest l.href)
  let unread :=
    (if !i.whole then ["Only part of it is here, so this check is not complete."] else [])
    ++ (if !f.any then ["It has no headers to check."] else [])
    ++ (if html.size > HTML_MAX || text.size > TEXT_MAX then ["It is too long to read all of it, so its end was not checked."] else [])
    ++ (if scan.broken then ["Its formatting is broken, so its links could not all be read."] else [])
    ++ (if links.any (·.2 == .unreadable) then ["A link's address could not be read."] else [])
    ++ (if scan.more > 0 || inText.size ≥ LINKS_MAX then [s!"It has more than {LINKS_MAX} links, and only those were checked."] else [])
  { i, f, found, domain, site := if domain.isEmpty then "" else siteOf domain, proven := provenFor found domain,
    own := (i.domains.map lower).filter (!·.isEmpty), scan, links, words, unread }

def phish (w : Nat) (says : String) : Reason := { family := .phish, weight := w, says }
def spam (w : Nat) (says : String) : Reason := { family := .spam, weight := w, says }
def note (says : String) : Reason := { family := .note, weight := 0, says }

def Seen.who (s : Seen) : String := if s.domain.isEmpty then "the sender" else s.domain
def Seen.isList (s : Seen) : Bool := s.f.listId.isSome
def Seen.claimsOwn (s : Seen) : Bool := s.own.any (within s.domain ·)

/-! ## The rules -/

/-- What the receiving server found wrong, and whether anything proves who sent it. -/
def authRules (s : Seen) : List Reason :=
  match s.found with
  | none =>
    if !s.f.any then [] else
    [spam 1 s!"The receiving server's own findings are not in it, so nothing proves it is from {s.who}."]
  | some f =>
    let m (n : String) := f.methods.filter (·.name == n)
    let dmarcFail := (m "dmarc").find? (·.result == "fail")
    let strict (d : Method) := ["reject", "quarantine"].contains (lower (d.prop "policy.dmarc"))
      || (let b := d.notes.toUTF8; ["p=reject", "p=quarantine"].any fun p => findCI b 0 p.toUTF8 < b.usize)
    let forwarded := (m "arc").any (·.result == "pass")
    (match dmarcFail with
      | some d =>
        if strict d && !forwarded then [phish 4 s!"{s.who} says it did not send this, and asks that such mail be refused (DMARC failed)."]
        else [phish 2 s!"{s.who} says it did not send this (DMARC failed)."]
      | none => [])
    ++ (if (m "spf").any (·.result == "fail") then [phish 1 s!"It came from a server {s.who} does not send from (SPF failed)."] else [])
    ++ (if (m "dkim").any (·.result == "fail") && !(m "dkim").any (·.result == "pass") then [phish 1 "Its signature does not check out (DKIM failed)."] else [])
    ++ (if s.proven || s.domain.isEmpty then [] else [spam 1 s!"Nothing the receiving server checked proves it is from {s.who}."])

/-- Mail that claims the owner's own domain and that nothing proves (JUNK-09). -/
def ownRule (s : Seen) : List Reason :=
  if s.claimsOwn && !s.proven then [phish PHISH_AT s!"It says it is from your own domain ({s.domain}), but nothing proves it."] else []

/-- The words of a name, lowercase, split at spaces and the marks names use between words. -/
def nameWords (name : String) : List String :=
  let spaced := String.ofList ((lower name).toList.map fun c => if c == ',' || c == '(' || c == ')' || c == '"' || c == '\'' || c.toNat ≤ 32 then ' ' else c)
  (spaced.splitOn " ").filter (!·.isEmpty)

/-- The brand a name is, alone or with words like "Security" or "Team", when the sender is not that brand. -/
def brandNotFrom (name domain : String) : Option String :=
  let ws := (nameWords name).filter (!FILLER.contains ·)
  (BRANDS.find? fun (brand, domains) => " ".intercalate ws == brand && !domains.any (within domain ·)).map (·.1)

/-- An address written in a name: its domain, the first there is. -/
def addressIn (name : String) : Option String :=
  (nameWords name).findSome? fun w =>
    let d := domainOf w
    if w.contains '@' && d.contains '.' && (d.toList.all fun c => c.isAlphanum || c == '.' || c == '-') then some w else none

def nameRules (s : Seen) : List Reason :=
  if s.domain.isEmpty then [] else
  let name := s.i.sender.name
  -- a list or a service that sends on someone's behalf ("ann@corp.example via Hikers") names another address on purpose
  let nameBytes := (lower name).toUTF8
  let shown := if s.isList || findCI nameBytes 0 " via ".toUTF8 < nameBytes.usize then none else addressIn name
  (match shown with
    | some a => if siteOf (domainOf a) != s.site then [phish 3 s!"The sender's name shows {a}, but it came from {lower (trim s.i.sender.address)}."] else []
    | none => [])
  ++ (match brandNotFrom name s.domain with
    | some _ => [phish 3 s!"The sender's name says {trim name}, but it came from {s.domain}."]
    | none => [])

/-- Look-alikes swapped back, so paypa1, paypai and rnicrosoft read as what they mimic. -/
def unconfuse (label : String) : String :=
  let rec go : List Char → List Char
    | 'r' :: 'n' :: rest => 'm' :: go rest
    | 'v' :: 'v' :: rest => 'w' :: go rest
    | c :: rest => (if c == '0' then 'o' else if c == '1' || c == 'i' then 'l' else if c == '3' then 'e' else if c == '5' then 's' else c) :: go rest
    | [] => []
  String.ofList ((go label.toList).filter (· != '-'))

/-- Edit distance, stopping at two: is `a` one letter away from `b`? -/
def oneApart (a b : List Char) : Bool :=
  match a, b with
  | x :: xs, y :: ys => if x == y then oneApart xs ys else xs == ys || (x :: xs) == ys || xs == (y :: ys)
  | [], [_] | [_], [] => true
  | _, _ => false

/-- The site a sender's domain is made to look like: the same name with look-alike letters (`true`), or one letter off
when both are six letters or more (at five, "gmail" is one letter from "email"). -/
def lookalikeOf (site : String) (targets : List String) : Option (String × Bool) :=
  let first (s : String) : String := (s.splitOn ".").headD ""
  let label := first site
  if label.isEmpty || targets.contains site then none else
  match targets.find? (fun t => first t != label && unconfuse label == unconfuse (first t)) with
  | some t => some (t, true)
  | none =>
    (targets.find? fun t => let r := first t; r != label && min r.length label.length ≥ 6 && oneApart label.toList r.toList).map (·, false)

def domainRules (s : Seen) : List Reason :=
  if s.site.isEmpty then [] else
  let targets := (s.own.map siteOf ++ BRANDS.flatMap fun (_, ds) => ds.map siteOf).eraseDups
  (match lookalike s.domain with
    | some true => [phish 3 s!"The sender's domain ({s.domain}) is written in letters made to look like others."]
    | some false => []
    | none => [phish 2 s!"The sender's domain ({s.domain}) cannot be read."])
  ++ (match lookalikeOf s.site targets with
    | some (like, swapped) => [phish (if swapped then 4 else 3) s!"{s.domain} looks like {like}, but is not it."]
    | none => [])

/-- Where replies go. A list's replies go to the list. -/
def replyRules (s : Seen) : List Reason :=
  if s.site.isEmpty || s.isList then [] else
  let other := s.i.replyTo.find? fun r => let d := domainOf r.address; !d.isEmpty && siteOf d != s.site && !s.own.any (within d ·)
  match other with
  | none => []
  | some r =>
    let reply := lower (trim r.address)
    if FREEMAIL.contains (siteOf (domainOf reply)) && !FREEMAIL.contains s.site then [phish 2 s!"Replies go to a free mail account ({reply}), not to {s.domain}."]
    else [phish 1 s!"Replies go to {reply}, not to {s.domain}."]

/-- The host a link's words name, when they name one: `paypal.com`, `https://www.paypal.com/signin`; not a file's name. -/
def namedHost (words : String) : Option String :=
  let w := lower (trim words)
  let w := if w.startsWith "https://" then String.ofList (w.toList.drop 8) else if w.startsWith "http://" then String.ofList (w.toList.drop 7) else w
  let host := w.toList.takeWhile fun c => c.isAlphanum || c == '-' || c == '.'
  let rest := w.toList.drop host.length
  let ls := labels (String.ofList host)
  let tld := ls.getLastD ""
  let ok := ls.length ≥ 2 && tld.length ≥ 2 && tld.all Char.isAlpha && !FILES.contains tld
    && (rest.isEmpty || ((rest.head? == some '/' || rest.head? == some '?' || rest.head? == some '#' || rest.head? == some ':') && !rest.any (· == ' ')))
  if ok then some (String.ofList host) else none

/-- Links: where each goes against what it shows, tricks in its address, a form that wants a password. -/
def linkRules (s : Seen) : List Reason := Id.run do
  let mut code := false
  let mut userinfo : Option (String × String) := none
  let mut ip : Option String := none
  let mut looks : Option String := none
  let mut short : Option String := none
  let mut mismatch : Option (String × String) := none
  for (l, d) in s.links do
    match d with
    | .code _ => code := true
    | .web _ u h =>
      if !u.isEmpty && userinfo.isNone then userinfo := some (u, h)
      if isIp h && ip.isNone then ip := some h
      if lookalike h == some true && looks.isNone then looks := some h
      let site := siteOf h
      if SHORTENERS.contains site && short.isNone then short := some site
      if mismatch.isNone then
        if let some named := namedHost l.shows then
          let shown := siteOf named
          -- a click counter, or the sender's own redirect, or a proven sender showing its own site, is not a trick
          if shown != site && !REDIRECTORS.contains site && site != s.site && !(s.proven && shown == s.site) then
            mismatch := some (named, h)
    | _ => pure ()
  return (if code then [phish 2 "A link runs code instead of opening a page."] else [])
    ++ (match userinfo with
      | some (u, h) => [phish (if (namedHost u).isSome then 3 else 2) s!"A link hides where it goes behind {lower u} (it goes to {h})."]
      | none => [])
    ++ (match mismatch with | some (n, h) => [phish 3 s!"A link shows {n} but goes to {h}."] | none => [])
    ++ (match ip with | some h => [phish 2 s!"A link goes to a bare address ({h}), not a named site."] | none => [])
    ++ (match looks with | some h => [phish 3 s!"A link goes to {h}, written in letters made to look like others."] | none => [])
    ++ (match short with | some h => [phish 1 s!"A link goes through a shortener ({h}), which hides where it goes."] | none => [])
    ++ (if s.scan.password then [phish PHISH_AT "It asks for a password inside the message."]
      else if s.scan.forms > 0 then [phish 1 "It holds a form to fill in, which mail rarely needs."] else [])

def ending (name : String) : String := lower ((name.splitOn ".").getLastD "")

def attachmentRules (s : Seen) : List Reason :=
  let named := s.i.attachments.map trim |>.filter (·.contains '.')
  (match named.find? (RUNS.contains ∘ ending) with
    | some n =>
      -- invoice.pdf.exe: a file made to look like another
      let parts := (lower n).splitOn "."
      let disguised := parts.length ≥ 3 && FILES.contains (parts.getD (parts.length - 2) "")
      [phish (if disguised then PHISH_AT else 3) s!"{n} runs a program when opened."]
    | none => [])
  ++ (match named.find? (PAGES.contains ∘ ending) with
    | some n => [phish 2 s!"{n} opens a web page, which is how fake sign-in pages travel."]
    | none => [])

/-- Account words beside a link: counted when nothing proves the sender, or something else already looks wrong, so a
bank's real notice of unusual activity is not a lure. -/
def lureRule (s : Seen) (before : List Reason) : List Reason :=
  match LURES.find? (has s.words ·) with
  | some lure =>
    let pages := !s.links.isEmpty || s.i.attachments.any (PAGES.contains ∘ ending)
    if pages && (!s.proven || before.any (·.family == .phish)) then [phish 2 s!"It asks you to act on your account (\"{lure}\")."] else []
  | none => []

/-- A brand the subject names, in mail that asks to act on an account, from somewhere that is not the brand. Not in a
reply or a forward, whose subject is someone else's, and not again when the name said it. -/
def subjectRule (s : Seen) (before : List Reason) : List Reason :=
  let subject := lower (trim s.i.subject)
  if s.domain.isEmpty || ["re:", "fwd:", "fw:"].any (subject.startsWith ·) || !LURES.any (has s.words ·) then [] else
  if before.any fun r => r.weight == 3 && (r.says.splitOn "The sender's name says").length > 1 then [] else
  let ws := nameWords subject
  match BRANDS.find? fun (brand, ds) => (brand.splitOn " ").all ws.contains && !ds.any (within s.domain ·) with
  | some (brand, _) => [phish 2 s!"It says it is from {brand} and asks you to act, but it came from {s.domain}."]
  | none => []

/-- Spam in what it says, in how it is sent, and in whom it is sent to. Words alone never make spam: a newsletter
about lotteries says "lottery", and a proven sender's words count once. -/
def spamRules (s : Seen) : List Reason :=
  let found := SPAM_WORDS.filter (has s.words ·)
  let letters := s.i.subject.toList.filter fun c => c.isAlpha && c.toNat < 128
  let addressed := (s.i.to ++ s.i.cc).map (lower ∘ trim ∘ (·.address))
  (match found with
    | [] => []
    | [w] => [spam 1 s!"It reads like spam (\"{w}\")."]
    | w :: more => [spam (if s.proven then 1 else 2) s!"It reads like spam (\"{w}\" and {more.length} more)."])
  ++ (if (letters.length ≥ 10 && letters.all Char.isUpper) || (s.i.subject.splitOn "!!!").length > 1 then [spam 1 "The subject shouts."] else [])
  ++ (if (s.isList || (s.f.precedence.map (lower ∘ trim)) == some "bulk") && s.f.listUnsubscribe.isNone then
      [spam 1 "It is bulk mail with no way to unsubscribe."] else [])
  ++ (if !s.isList && !s.i.reached.isEmpty && !s.i.reached.any (fun a => addressed.contains (lower a)) && !s.i.wroteTo then
      [spam 1 "It was not addressed to you: you were a hidden recipient."] else [])
  ++ (if s.f.any && (lower (trim s.i.subject)).startsWith "re:" && s.f.inReplyTo.isNone && s.f.references.isNone then
      [spam 1 "It looks like a reply, but replies to nothing you sent."] else [])
  ++ (if !s.isList && addressed.length > 20 then [spam 1 s!"It was sent to {addressed.length} people at once."] else [])

/-- The rules, in the order their reasons are listed. -/
def rules (s : Seen) : List Reason :=
  let first := authRules s ++ ownRule s ++ nameRules s ++ domainRules s ++ replyRules s ++ linkRules s ++ attachmentRules s
  let words := first ++ subjectRule s first
  let all := words ++ lureRule s words ++ spamRules s
  all ++ s.unread.map note
    ++ (if s.i.wroteTo && s.proven && all.any (·.family == .spam) then [note "You have written to this sender, so this is not called spam."] else [])

def weigh (f : Family) (rs : List Reason) : Nat := (rs.filter (·.family == f)).foldl (· + ·.weight) 0

/-- The verdict from the weights. `trusted`: the owner wrote to this proven sender, whose words are then not spam. -/
def verdictOf (trusted : Bool) (rs : List Reason) : Verdict :=
  if weigh .phish rs ≥ PHISH_AT then .phishing
  else if weigh .spam rs ≥ SPAM_AT && !trusted then .spam
  else if weigh .phish rs ≥ OFF_AT || weigh .spam rs ≥ OFF_AT then .off
  else .clean

/-- The answer. What could not be read is never "nothing looks wrong" (JUNK-02). -/
def finish (proven trusted unread : Bool) (hosts : List String) (rs : List Reason) : Result :=
  let v := verdictOf trusted rs
  { verdict := if unread && v == .clean then .off else v, reasons := rs, unread, proven, hosts }

def hostsOf (links : Array (Link × Dest)) : List String := Id.run do
  let mut out : Array String := #[]
  for (_, d) in links do
    if out.size ≥ HOSTS then break
    if let .web _ _ h := d then
      if !out.contains h then out := out.push h
  return out.toList

/-- What the check reads of an input: no header but through `Facts`, and nothing of what the owner cleared. -/
def strip (i : Input) : Input := { i with headers := [], cleared := [], kept := false }

/-- Check one message (JUNK-02). -/
def check (i : Input) : Result :=
  if i.byOwner then { verdict := .clean, reasons := [note "You sent it."], unread := false, proven := true, hosts := [] } else
  let s := see (strip i) (Facts.of i.headers)
  finish s.proven (s.i.wroteTo && s.proven) (!s.unread.isEmpty) (hostsOf s.links) (rules s)

/-! ## Labels in the list (JUNK-01, JUNK-03, JUNK-10) -/

inductive Label where
  | spam | phishing
  deriving DecidableEq, Repr

def Label.text : Label → String
  | .spam => "Spam?"
  | .phishing => "Phishing?"

def clearedSender (i : Input) : Bool := i.cleared.map lower |>.contains (lower (trim i.sender.address))

/-- The label a row shows for a result. "Phishing?" always; "Spam?" unless the owner kept this message, or cleared a
sender whose mail this proves to be. "Some things look off" is said when the message is opened, not on the row. -/
def labelOf (i : Input) (r : Result) : Option Label :=
  match r.verdict with
  | .phishing => some .phishing
  | .spam => if i.kept || (clearedSender i && r.proven) then none else some .spam
  | _ => none

def label (i : Input) : Option Label := labelOf i (check i)

/-- A link in a message that reads as phishing asks once more before it opens, naming its host (LST-12). -/
def asksAgain (r : Result) : Bool := r.verdict == .phishing

/-! ## The rules and Apple's model together (JUNK-01)

Beside the rules, Apple's language model may read a message: on the device on a Mac, in Private Cloud Compute on a
phone. `combine` decides what then happens to it. Confident spam goes to Junk; phishing is only ever labelled, so the
owner sees the warning where the mail is; a proven contact's mail and a message kept with "Not junk" never move. -/

/-- What the model makes of a message. -/
inductive Kind where
  | clean | spam | phishing
  deriving DecidableEq, Repr, Inhabited

/-- Where the model ran. -/
inductive How where
  | model | pcc
  deriving DecidableEq, Repr, Inhabited

def How.text : How → String
  | .model => "Apple's model on this device read it too."
  | .pcc => "Apple's model in Private Cloud Compute read it too."

/-- The model's verdict on one message. -/
structure Model where
  kind : Kind
  /-- The model says it is sure. -/
  sure : Bool := false
  /-- Its reasons, one sentence each, for the owner. -/
  reasons : List String := []
  how : How := .model
  deriving Repr, Inhabited

/-- What happens to a message, with the reasons that decided it. -/
inductive Decision where
  /-- Moved to Junk. -/
  | move (reasons : List String)
  /-- Left where it is, its row labelled. -/
  | label (l : Label) (reasons : List String)
  | none
  deriving DecidableEq, Repr, Inhabited

def Decision.moves : Decision → Bool
  | .move _ => true
  | _ => false

/-- The label a row shows: moved mail is spam, and says so in Junk. -/
def Decision.flag : Decision → Option Label
  | .move _ => some .spam
  | .label l _ => some l
  | .none => Option.none

structure Outcome where
  decision : Decision
  /-- What opening the message says: the stronger of the rules and the model. -/
  level : Verdict
  /-- Every reason, the rules' first, for opening the message. -/
  reasons : List String
  deriving DecidableEq, Repr, Inhabited

def Verdict.rank : Verdict → Nat
  | .clean => 0
  | .off => 1
  | .spam => 2
  | .phishing => 3

def Verdict.max (a b : Verdict) : Verdict := if a.rank ≥ b.rank then a else b

/-- The model's verdict as a level: spam it is not sure of is only "some things look off". -/
def Model.level (m : Model) : Verdict :=
  match m.kind with
  | .clean => .clean
  | .spam => if m.sure then .spam else .off
  | .phishing => .phishing

/-- The rules' result `r` and the model's verdict, if it gave one, decide what happens to a message (JUNK-01).
`cleared`: the owner cleared the sender (a contact, or "Not junk" before), which counts only when the receiving server
proved the mail is theirs (`r.proven`). `kept`: "Not junk" was pressed on this very message.

* Phishing, from the rules or the model, sure or not, is labelled "Phishing?" and never moved, whoever sent it.
* A proven contact's mail, or a kept message, is otherwise left alone.
* Spam by the rules alone moves to Junk; so does mail the model is sure is spam when the rules find something off.
* Any other spam the model sees is labelled "Spam?".
* With no model, the rules decide as `labelOf` does, their spam now moving (`no_model_as_rules`). -/
def combine (r : Result) (cleared kept : Bool) (m : Option Model) : Outcome :=
  let says (k : Kind) : Bool := m.any (·.kind == k)
  let sure : Bool := m.any (·.sure)
  let theirs : List String := (m.map (·.reasons)).getD []
  let ruled (f : Family) : List String := (r.reasons.filter (·.family == f)).map (·.says)
  let decision : Decision :=
    if r.verdict == .phishing || says .phishing then
      .label .phishing (ruled .phish ++ if says .phishing then theirs else [])
    else if kept || (cleared && r.proven) then .none
    else if r.verdict == .spam then .move (ruled .spam ++ if says .spam then theirs else [])
    else if says .spam && sure && r.verdict == .off then .move (ruled .spam ++ ruled .phish ++ theirs)
    else if says .spam then .label .spam theirs
    else .none
  { decision,
    level := match m with | some m => r.verdict.max m.level | Option.none => r.verdict,
    reasons := r.words ++ match m with | some m => m.reasons ++ [m.how.text] | Option.none => [] }

/-- What happens to a message, from the check and the model's verdict. -/
def outcome (i : Input) (m : Option Model) : Outcome := combine (check i) (clearedSender i) i.kept m

/-! ## Building an input from what a device holds -/

/-- The body as the vault keeps it, `{text, html, headers: [[key, value]...]}`, added to an input. -/
def Input.withBody (i : Input) (body : Json) : Input :=
  let s (k : String) := (body.getObjValAs? String k).toOption.getD ""
  let hs := ((body.getObjValAs? (Array (Array String)) "headers").toOption.getD #[]).toList.filterMap fun h =>
    match h[0]?, h[1]? with
    | some k, some v => some (lower k, v)
    | _, _ => none
  { i with text := s "text", html := s "html", headers := hs }

/-! ## What is proved -/

theorem find_insert {p : Header → Bool} (pre fs post : List Header) (h : ∀ f ∈ fs, p f = false) :
    (pre ++ fs ++ post).find? p = (pre ++ post).find? p := by
  have : fs.find? p = none := List.find?_eq_none.mpr fun x hx => by simp [h x hx]
  simp [List.find?_append, this]

theorem find_insert_found {p : Header → Bool} (pre fs post : List Header) (h : ∃ x ∈ pre, p x = true) :
    (pre ++ fs ++ post).find? p = (pre ++ post).find? p := by
  obtain ⟨x, hx⟩ := Option.isSome_iff_exists.mp (List.find?_isSome.mpr h)
  simp [List.find?_append, hx]

/-- Headers of findings put anywhere below the topmost findings change nothing a check reads. -/
theorem Facts.of_insert (pre fs post : List Header) (h : ∃ x ∈ pre, keyOf x.1 = .auth) (hf : ∀ f ∈ fs, keyOf f.1 = .auth) :
    Facts.of (pre ++ fs ++ post) = Facts.of (pre ++ post) := by
  have other : ∀ k, k ≠ .auth → ∀ f ∈ fs, (keyOf f.1 == k) = false := fun k hk f hm => by simp [hf f hm, Ne.symm hk]
  obtain ⟨x, hx, _⟩ := h
  have ne : pre ≠ [] := List.ne_nil_of_mem hx
  simp only [Facts.of, firstOf]
  rw [find_insert_found pre fs post (by exact ⟨x, hx, by simpa⟩)]
  repeat rw [find_insert pre fs post (other _ (by decide))]
  cases pre <;> simp_all

/-- A sender who writes findings into a message, anywhere below those of the server that received it, changes
nothing: not the verdict, not a reason, not a word (JUNK-09). -/
theorem forged_changes_nothing (i : Input) (pre fs post : List Header) (h : ∃ x ∈ pre, keyOf x.1 = .auth)
    (hf : ∀ f ∈ fs, keyOf f.1 = .auth) :
    check { i with headers := pre ++ fs ++ post } = check { i with headers := pre ++ post } := by
  simp only [check, strip, Facts.of_insert pre fs post h hf]

theorem finish_unread (p t u : Bool) (hs : List String) (rs : List Reason) :
    (finish p t u hs rs).unread = true → (finish p t u hs rs).verdict ≠ .clean := by
  intro hu
  simp only [finish] at hu ⊢
  subst hu
  cases verdictOf t rs <;> decide

/-- What could not be read in full is never called clean (JUNK-02). -/
theorem unread_never_clean (i : Input) : (check i).unread = true → (check i).verdict ≠ .clean := by
  unfold check
  split
  · simp
  · exact finish_unread _ _ _ _ _

/-- Clearing a sender, or keeping a message, changes nothing the check says. -/
theorem clearing_changes_no_verdict (i : Input) (c : List String) (k : Bool) :
    check { i with cleared := c, kept := k } = check i := rfl

/-- Mail that reads as phishing is labelled "Phishing?", whoever the owner cleared and whatever they kept (JUNK-10). -/
theorem clearing_never_removes_phishing (i : Input) (c : List String) (k : Bool) (h : (check i).verdict = .phishing) :
    label { i with cleared := c, kept := k } = some .phishing := by
  simp [label, labelOf, clearing_changes_no_verdict, h]

/-- "Spam?" goes from mail that reads as spam only when the owner kept that message, or cleared its sender and the
receiving server proved it is theirs (JUNK-10). -/
theorem spam_cleared_only_when_proven (i : Input) (r : Result) (h : r.verdict = .spam) (hl : labelOf i r = none) :
    i.kept = true ∨ (clearedSender i = true ∧ r.proven = true) := by
  simp only [labelOf, h] at hl
  split at hl
  · rename_i hc
    simpa [Bool.or_eq_true, Bool.and_eq_true] using hc
  · cases hl

/-- Only spam and phishing are labelled: "some things look off" is said on opening, never on a row. -/
theorem labels_only_spam_or_phishing (i : Input) (r : Result) (l : Label) (h : labelOf i r = some l) :
    r.verdict = .spam ∨ r.verdict = .phishing := by
  unfold labelOf at h
  split at h <;> simp_all

/-! ### What `combine` never does -/

/-- Mail from a contact that the receiving server proved is theirs never moves to Junk, whatever the model says. -/
theorem contact_never_moved (r : Result) (kept : Bool) (m : Option Model) (hp : r.proven = true) :
    (combine r true kept m).decision.moves = false := by
  simp only [combine, hp]
  split <;> simp [Decision.moves]

/-- A message kept with "Not junk" never moves to Junk and is never labelled "Spam?", whatever the model says. -/
theorem kept_never_moved (r : Result) (cleared : Bool) (m : Option Model) :
    (combine r cleared true m).decision.moves = false ∧ (combine r cleared true m).decision.flag ≠ some .spam := by
  simp only [combine]
  split <;> simp [Decision.moves, Decision.flag]

/-- Phishing, from the rules or the model, is labelled "Phishing?" and never moved: not a proven contact's, not a
kept message, sure or not. -/
theorem phishing_only_labelled (r : Result) (cleared kept : Bool) (m : Option Model)
    (h : r.verdict = .phishing ∨ m.any (·.kind == .phishing) = true) :
    ∃ rs, (combine r cleared kept m).decision = .label .phishing rs := by
  have hc : (r.verdict == .phishing || m.any (·.kind == .phishing)) = true := by rcases h with h | h <;> simp [h]
  simp only [combine]
  split
  · exact ⟨_, rfl⟩
  · contradiction

theorem phishing_never_moved (r : Result) (cleared kept : Bool) (m : Option Model)
    (h : r.verdict = .phishing ∨ m.any (·.kind == .phishing) = true) :
    (combine r cleared kept m).decision.moves = false := by
  obtain ⟨rs, e⟩ := phishing_only_labelled r cleared kept m h
  simp [e, Decision.moves]

/-- Only spam moves: by the rules alone, or sure by the model when the rules found something off. -/
theorem moved_only_when (r : Result) (cleared kept : Bool) (m : Option Model)
    (h : (combine r cleared kept m).decision.moves = true) :
    r.verdict = .spam ∨ (r.verdict = .off ∧ ∃ x, m = some x ∧ x.kind = .spam ∧ x.sure = true) := by
  revert h
  cases m with
  | none =>
    cases hv : r.verdict <;> cases kept <;> cases cleared <;> cases hp : r.proven <;> simp [combine, Decision.moves, hv, hp]
  | some x =>
    cases hv : r.verdict <;> cases hk : x.kind <;> cases hs : x.sure <;> cases kept <;> cases cleared <;>
      cases hp : r.proven <;> simp [combine, Decision.moves, hv, hk, hs, hp]

/-- With no model, a row is labelled exactly as the rules alone label it; what they call spam now moves (JUNK-01). -/
theorem no_model_as_rules (i : Input) : (outcome i none).decision.flag = label i := by
  simp only [outcome, combine, label, labelOf]
  cases (check i).verdict <;> cases i.kept <;> cases clearedSender i <;> cases (check i).proven <;> rfl

/-- With no model, what opening a message says is what the rules say. -/
theorem no_model_level (r : Result) (cleared kept : Bool) : (combine r cleared kept none).level = r.verdict := rfl

/-- A sender who writes findings below those of the server that received it changes nothing of what happens to the
message, for any verdict of the model (JUNK-09). -/
theorem forged_changes_no_outcome (i : Input) (m : Option Model) (pre fs post : List Header)
    (h : ∃ x ∈ pre, keyOf x.1 = .auth) (hf : ∀ f ∈ fs, keyOf f.1 = .auth) :
    outcome { i with headers := pre ++ fs ++ post } m = outcome { i with headers := pre ++ post } m := by
  simp only [outcome, forged_changes_nothing i pre fs post h hf, clearedSender]

end Vault.Junk
