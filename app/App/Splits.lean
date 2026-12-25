import App.Rules

/-! # Splits: parts of the Inbox

Three are built in, told by what this device holds of each message: People, Automated and Invitations (SPL-05). Any other
is a search the owner pinned: its words are sealed by the device that pinned it, and opening it is that search in the
Inbox, so it shows what Search finds and nothing else (SPL-01, SPL-03, SPL-04). Done all of either opens the "Everything
from…" preview and never acts at once (SPL-02). -/

namespace MV
open Lean

/-- The longest search that can be pinned. -/
def SPLIT_LENGTH : Nat := 300

/-- Whether a search can be a split: it asks for more than marks and places, and for no place but the Inbox. -/
def pinnable (zone : Int) (line : String) : Bool :=
  bulkable zone line && line.length ≤ SPLIT_LENGTH &&
    (Vault.parse zone line).all fun c => match c.term with | .inn p => p == "inbox" && !c.no | _ => true

/-- The split the search on the screen is, whether opened as one or typed again. -/
def Model.splitOf (m : Model) (l : Look) : Option Split :=
  match l.split with
  | some id => m.splits.find? (·.id == id)
  | none => m.splits.find? fun s => s.line == l.asked || s.query == l.asked

/-- The search on the screen can be pinned: it was asked, is not of Junk, and is not pinned yet. -/
def Model.canPin (m : Model) (l : Look) : Bool := !l.junk && !l.asked.isEmpty && pinnable m.zone l.asked && (m.splitOf l).isNone

/-- Its rows are only those still in the Inbox: what was done since it looked has left it (SPL-04). -/
def Look.draws (l : Look) (r : Row) (k : Marks) (now : Nat) : Bool := k.state == .live && (l.split.isNone || r.isIn k now .inbox)

/-- All of a built-in split on the preview, with the numbers and buttons a search's results have. It is what this device
holds of the Inbox, and says so while the vault has more (SPL-02). -/
def cutAll (m : Model) : Step :=
  match m.cutNow with
  | none => (m, [])
  | some c =>
    let ids := m.shown.map (·.1.id)
    if ids.isEmpty then (m, []) else
    let label := if (m.edge .inbox).isSome then s!"{c.title}, in the newest mail held here" else c.title
    let token := m.next
    let f : Finding := { targets := [], label, token, results := true }
    foundAll { m with next := m.next + 1, finding := some f, error := "" } token (m.hitsOf ids) ids.size ids.size false

/-- Pinned: the vault keeps it for every device, so it needs one. -/
def pinSplit (m : Model) : Step :=
  match m.look with
  | none => (m, [])
  | some l =>
    if !m.canPin l then (m, []) else
    if m.net != .ok then ({ m with error := "Pinning a split needs a connection: every device has the same ones." }, []) else
    ({ m with busy := "Pinning", error := "" }, [.pinSplit m.gen l.asked.trimAscii.toString])

def unpinSplit (m : Model) (id : String) : Step :=
  if m.net != .ok then ({ m with error := "Unpinning a split needs a connection: every device has the same ones." }, []) else
  ({ m with busy := "Unpinning", error := "" }, [.unpinSplit m.gen id])

def splitCountsLine (counts : List (String × Nat × Nat)) : Json := Json.mkObj [("splitCounts", toJson counts)]

/-- A split looked through everything: how many it found, and when, is kept on this device (SPL-01). -/
def countSplit (m : Model) : Step :=
  match m.look with
  | some l => match l.split with
    | some id => if l.running || !l.whole then (m, []) else
      let counts := (id, l.ids.size, m.now) :: m.splitCounts.filter (·.1 != id)
      ({ m with splitCounts := counts }, [.persist [splitCountsLine counts]])
    | none => (m, [])
  | none => (m, [])

/-- The splits as the vault has them. One that another device unpinned is the search it was, if it is on the screen. -/
def onSplits (m : Model) (ss : List Split) : Step :=
  let busy := if m.busy == "Pinning" || m.busy == "Unpinning" then "" else m.busy
  let have' (id : String) := ss.any (·.id == id)
  ({ m with splits := ss, busy, splitCounts := m.splitCounts.filter (have' ·.1),
            look := m.look.map fun l => if l.split.all have' then l else { l with split := none } }, [])

/-- The built-in split's rows, made again only when the Inbox or the contacts changed. -/
def Model.recut (m : Model) : Model :=
  match m.cutNow, m.listed with
  | some c, some s =>
    if m.cutRows.any fun k => k.cut == c && k.ver == s.ver && k.at' == s.at' && k.edge == s.edge && k.rulings == m.rulings then m else
    let m := { m with cutRows := none }
    { m with cutRows := some { cut := c, ver := s.ver, at' := s.at', edge := s.edge, rulings := m.rulings, rows := m.cutting c } }
  | _, _ => if m.cutRows.isSome then { m with cutRows := none } else m

end MV
