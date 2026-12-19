import Std.Data.HashMap

/-! # Words, as the vault's search cards have them (src/derive/card.ts)

What a person types is folded here by the two tables that `npm run fold` writes from the code the cards are made with. -/

namespace Vault

private def foldTable : Thunk (Std.HashMap Char String) := Thunk.mk fun _ =>
  ((include_str "fold.txt").splitOn "\n").foldl (init := {}) fun m l => match l.toList with
    | c :: to => m.insert c (String.ofList to)
    | [] => m

private def ranges : Thunk (Array (Nat × Nat)) := Thunk.mk fun _ =>
  (((include_str "letters.txt").splitOn "\n").filterMap fun l => match l.splitOn " " with
    | [a, b] => do return (← a.toNat?, ← b.toNat?)
    | _ => none).toArray

def fold (s : String) : String :=
  -- most of what is typed, at once
  s.foldl (init := "") fun out c => if c.toNat < 128 then out.push c.toLower else match foldTable.get[c]? with
    | some to => out ++ to
    | none => out.push c

/-- Whether words are made of it: a letter or a number, of any script. -/
def inWord (c : Char) : Bool :=
  if c.toNat < 128 then c.isAlphanum else
  let n := c.toNat
  let rs := ranges.get
  let i := Id.run do
    let mut (lo, hi) := (0, rs.size)
    while lo < hi do
      let mid := (lo + hi) / 2
      if rs[mid]!.2 < n then lo := mid + 1 else hi := mid
    return lo
  match rs[i]? with | some (a, b) => a ≤ n && n ≤ b | none => false

/-- Folded words with one space between. -/
def wordsOf (s : String) : String :=
  let (out, gap) := (fold s).foldl (init := ("", false)) fun (out, gap) c =>
    if inWord c then ((if gap && !out.isEmpty then out.push ' ' else out).push c, false) else (out, true)
  let _ := gap
  out

end Vault
