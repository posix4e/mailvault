import App.Model

/-! # A message opened, as its screen has it: pure, and bounded whatever was sent -/

namespace MV
open Lean

def isStop (c : Char) : Bool := c.isWhitespace || c == '<' || c == '>' || c == '"' || c == '(' || c == ')' || c == '[' || c == ']'

/-- Web and mail addresses written out in a text (LST-11). -/
def linksIn (text : String) : List String :=
  let words := (text.toList.take 200000).splitBy fun a b => !isStop a && !isStop b
  let found := words.filterMap fun w =>
    let s := ((String.ofList w).dropEndWhile (fun c : Char => ".,;:!?'".toList.contains c)).toString
    if (s.startsWith "https://" || s.startsWith "http://" || s.startsWith "mailto:") && s.length > 10 && s.length < 2000 then some s else none
  found.eraseDups.take 50

/-- How many images the HTML would fetch from the web. -/
def remoteImages (html : String) : Nat :=
  let l := html.toLower
  ["src=\"http", "src='http", "src=http", "url(http", "url('http", "url(\"http", "background=\"http"].foldl (fun n p => n + ((l.splitOn p).length - 1)) 0

/-- Every address the message names in To and Cc: a row holds only the first fifty of each (LST-08). -/
def named (headers : Array (Array String)) : List String :=
  let lines := headers.toList.filterMap fun h => if h.getD 0 "" == "to" || h.getD 0 "" == "cc" then h[1]? else none
  let words := lines.flatMap fun l => (l.toList.take 400000).splitBy fun a b => sep a == sep b
  let found := ((words.map String.ofList).filter Vault.isAddress).map (·.toLower)
  (found.foldl (init := (([] : List String), ({} : Std.HashSet String))) fun (out, seen) a => if seen.contains a then (out, seen) else (a :: out, seen.insert a)).1.reverse.take 5000
where sep (c : Char) : Bool := c.isWhitespace || "<>,;\"()".toList.contains c

def autoText (headers : Array (Array String)) : String :=
  let get (n : String) : String := ((headers.findSome? fun h => if h.getD 0 "" == n then h[1]? else none).getD "").toLower
  if (get "content-type").startsWith "multipart/report" then "A delivery report, sent by a mail server."
  else if !(get "auto-submitted").isEmpty && get "auto-submitted" != "no" then "An automatic reply or notice."
  else ""

/-- What is shown of a text: the screen is told all of it at each change, and must answer a tap within a second (LST-14).
The rest is in the whole message, which can be saved as a file. -/
def TEXT_SHOWN : Nat := 100000
/-- HTML larger than this is shown as its text. -/
def HTML_SHOWN : Nat := 3000000

def letterOf (id : String) (body : Json) : Letter × String :=
  let s (k : String) := (body.getObjValAs? String k).toOption.getD ""
  let headers := (body.getObjValAs? (Array (Array String)) "headers").toOption.getD #[]
  let (text, html) := (s "text", s "html")
  let large := html.utf8ByteSize > HTML_SHOWN
  let html := if large then "" else html
  -- by bytes first: counting the letters of 25 MB takes longer than showing them
  let cut := text.utf8ByteSize > TEXT_SHOWN && text.length > TEXT_SHOWN
  let shown := if cut then (text.take TEXT_SHOWN).toString else text
  ({ id, text := shown, html := if html.isEmpty then "" else "yes", date := "", auto := autoText headers, named := named headers, remote := remoteImages html, links := linksIn shown,
     cut := cut || large }, html)

/-- A file name that is only a name. -/
def plainName (name : String) : String :=
  let n := (String.ofList (name.toList.map fun c => if c == '/' || c == ':' || c.toNat < 32 then '-' else c)).dropWhile (· == '.') |>.toString
  if n.trimAscii.isEmpty then "attachment" else (n.take 120).toString

end MV
