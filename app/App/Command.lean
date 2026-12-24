import App.Store
import Vault.Search
import Vault.Bulk

/-! # ⌘K: the command bar

A field and the actions and places it finds by their names, filtered as the person types (in `step`, never in the view).
What is typed can also name mail: "done from:@shop.example", "unsub from:news@shop.example", "from:maya list:weekly". That
is read with `Vault.parse` and opens the "Everything from…" preview over it: the bar itself never acts in bulk (QCK-04).
Pure: `App.Step` turns what is chosen into the message it stands for. -/

namespace MV
open Vault.Bulk (Target)

/-- What an entry does. -/
inductive Go where
  | done | expire | everything | snooze | toread | keep | reply | replyAll | forward | unsubscribe | junk
  | next | previous | compose | search | undo | chooseAll | chooseFromHere | letGo | fetch | doneAll
  | place (l : Lst) | cut (c : Cut) | split (id : String) | drafts | bySender | lists | rules | blocked | boxes | settings | devices
  /-- Mail named by what was typed: on the "Everything from…" preview, never acted on at once. -/
  | aim (verb : String) (a : Target ⊕ String)
  deriving Repr, BEq, Inhabited

/-- One line of the bar. `words`: other names it is found by. `needsMessage`: it acts on the open message, and is only
offered while there is one. -/
structure Entry where
  label : String
  words : List String := []
  go : Go
  needsMessage : Bool := false
  deriving Repr, BEq, Inhabited

/-- Every action and place the bar knows, in the order it lists them. -/
def entries : List Entry :=
  [ { label := "Done", words := ["archive", "mark"], go := .done, needsMessage := true },
    { label := "Expire now", words := ["delete", "trash"], go := .expire, needsMessage := true },
    { label := "Everything from this sender…", words := ["all", "bulk"], go := .everything, needsMessage := true },
    { label := "Snooze", words := ["later", "remind"], go := .snooze, needsMessage := true },
    { label := "To read", words := ["bookmark", "later"], go := .toread, needsMessage := true },
    { label := "Keep", words := ["forever"], go := .keep, needsMessage := true },
    { label := "Reply", words := ["answer"], go := .reply, needsMessage := true },
    { label := "Reply to all", words := ["answer"], go := .replyAll, needsMessage := true },
    { label := "Forward", words := ["send", "pass"], go := .forward, needsMessage := true },
    { label := "Unsubscribe", words := ["unsub", "leave", "list"], go := .unsubscribe, needsMessage := true },
    { label := "Move to Junk", words := ["spam", "junk"], go := .junk, needsMessage := true },
    { label := "Next message", words := ["down"], go := .next },
    { label := "Previous message", words := ["up"], go := .previous },
    { label := "New message", words := ["compose", "write"], go := .compose },
    { label := "Search mail", words := ["find"], go := .search },
    { label := "Undo", words := ["back"], go := .undo },
    { label := "Choose all shown", words := ["select", "pick"], go := .chooseAll },
    { label := "Select all from here", words := ["choose", "pick", "below"], go := .chooseFromHere },
    { label := "Let go of the choice", words := ["clear", "deselect", "unselect"], go := .letGo },
    { label := "Fetch the mail", words := ["refresh", "sync"], go := .fetch },
    { label := "Done all", words := ["sweep", "clear", "inbox", "archive"], go := .doneAll } ] ++
  Lst.every.map (fun l => { label := l.title, words := ["go", "list", "mailbox"], go := .place l }) ++
  Cut.every.map (fun c => { label := c.title, words := ["go", "split", "inbox"], go := .cut c }) ++
  [ { label := "Drafts", words := ["go", "writing"], go := .drafts },
    { label := "By sender", words := ["go", "senders", "group"], go := .bySender },
    { label := "Lists", words := ["go", "newsletters", "unsubscribe"], go := .lists },
    { label := "Rules", words := ["go", "always", "future"], go := .rules },
    { label := "Contacts and blocked", words := ["go", "senders", "block"], go := .blocked },
    { label := "Boxes", words := ["go", "addresses"], go := .boxes },
    { label := "Settings", words := ["go", "preferences"], go := .settings },
    { label := "Devices and assistants", words := ["go", "revoke"], go := .devices } ]

/-- Words as they are compared: lower case, cut at blanks. -/
def typedWords (s : String) : List String :=
  (s.toLower.splitOn " ").filterMap fun w => let w := w.trimAscii.toString; if w.isEmpty then none else some w

/-- Whether every word typed begins a word of the entry's name or of its other names. -/
def Entry.matches (e : Entry) (typed : String) : Bool :=
  let own := typedWords e.label ++ e.words.flatMap typedWords
  (typedWords typed).all fun w => own.any (·.startsWith w)

/-- The words that ask for something to be done to the mail named after them, each with the verb it stands for. -/
def VERBS : List (String × String) :=
  [("done", "done"), ("archive", "done"), ("expire", "expire"), ("delete", "expire"), ("unsub", "unsubscribe"),
   ("unsubscribe", "unsubscribe"), ("everything", "everything"), ("all", "everything")]

/-- What was typed, as mail to show on the preview: a verb ("done", "unsub", or none) and either one sender, one domain
or one list, or a whole query. A query without a verb counts only with a filter in it (`from:`, `list:`, a date), so
that "lists" or "go done" stay names of entries. A query of only `is:` and `in:` is no target, as for a search's bar
(BULK-08). -/
def parse (zone : Int) (typed : String) : Option (String × (Target ⊕ String)) := do
  let typed := typed.trimAscii.toString
  let (verb, rest) := match typed.splitOn " " with
    | w :: more => match VERBS.lookup w.toLower with
      | some v => (v, (" ".intercalate more).trimAscii.toString)
      | none => ("", typed)
    | [] => ("", typed)
  let q := Vault.parse zone rest
  guard (!q.isEmpty)
  let filtered := q.any fun c => match c.term with | .word _ | .phrase _ => false | _ => true
  guard (verb != "" || filtered)
  guard (q.any fun c => !c.no && match c.term with | .is _ | .inn _ => false | _ => true)
  match q with
  | [{ no := false, term := .person true _ at' }] =>
    if at'.startsWith "@" then
      match Target.ofDomain? at' with
      | some t => return (verb, .inl t)
      | none => return (verb, .inr rest)
    else if (at'.splitOn "@").length == 2 && !at'.startsWith "@" && !at'.endsWith "@" then return (verb, .inl (Target.ofAddress at'))
    else return (verb, .inr rest)
  | [{ no := false, term := .list _ }] =>
    -- the address as typed, without the quotes it may be in (the term keeps only its words)
    let value := ":".intercalate ((rest.splitOn ":").drop 1)
    let raw := ["\"", "“", "”", "„"].foldl (fun s q => s.replace q "") value |>.trimAscii.toString
    if (raw.splitOn "@").length == 2 && !raw.startsWith "@" then return (verb, .inl (Target.ofList raw)) else return (verb, .inr rest)
  | _ => return (verb, .inr rest)

/-- The line a target stands on, first in the bar: what it opens, the "Everything from…" preview, whatever the verb, as
the preview is where the verb is chosen (QCK-04). -/
def aimLabel : Target ⊕ String → String
  | .inl t => let who := match t with | .domain d => s!"anyone at {d}" | .address a | .list a => a
    s!"Everything from {who}…"
  | .inr q => s!"Everything “{q}” finds…"

/-- What the bar lists for what was typed: a target first when the text names one, then the entries it matches, those
that need an open message only while there is one. `more`: places of the owner's own, the pinned splits. Worked out when the text changes, never for a drawing. -/
def filter (zone : Int) (typed : String) (message : Bool) (more : List Entry := []) : List Entry :=
  let parsed := parse zone typed
  let aim := parsed.toList.map fun (v, a) => ({ label := aimLabel a, go := .aim v a } : Entry)
  let words := match parsed with
    | some (v, _) => if v.isEmpty then typed else ((typed.trimAscii.toString.splitOn " ").headD "")
    | none => typed
  let found := (entries ++ more).filter fun e => (message || !e.needsMessage) && e.matches words
  -- the more words that begin a word of its name, not only of its other names, the higher; then a name that begins
  -- with what was typed
  let typedLow := words.trimAscii.toString.toLower
  let score (e : Entry) : Nat :=
    let own := typedWords e.label
    2 * ((typedWords words).filter fun w => own.any (·.startsWith w)).length + (if e.label.toLower.startsWith typedLow then 1 else 0)
  let ranked := found.zipIdx.toArray.qsort (fun (a, i) (b, j) => score a > score b || (score a == score b && i < j))
  aim ++ ranked.toList.map (·.1)

/-- The bar while it is up: what is typed, what it lists, and which line Return runs. -/
structure Command where
  typed : String := ""
  shown : List Entry := entries.filter (!·.needsMessage)
  at' : Nat := 0
  deriving Inhabited

/-- The chosen line one further down or up, staying on the first and the last. -/
def Command.move (c : Command) (down : Bool) : Command :=
  { c with at' := if down then min (c.at' + 1) (c.shown.length - 1) else c.at' - 1 }

end MV
