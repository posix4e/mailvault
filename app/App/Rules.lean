import App.Bulk

/-! # Rules for future mail: the Rules page, what each caught, Return and Remove

A rule sends a sender's, or a whole domain's, new mail straight to Done, or to Done and Expiring for 30 days, at the vault
as it arrives (RULE-01). Here the owner sees each rule with what it caught, returns that to the Inbox as one action with one
Undo, and removes a rule, which leaves what it caught where it is (RULE-03). A message from a ruled sender says so (RULE-04).
Rules are made from the Everything from… sheet ("And from now on", `App.Bulk`). -/

namespace MV
open Lean

/-- The rule a sender's mail is caught by: its own address's, or else the nearest domain's, its own or one above it, as the
vault looks. None where the vault rules nothing: a block on the address or a domain above it, which is Junk; a sender
claiming one of the owner's domains; and, for a domain's rule, a contact's own address (RULE-02, RULE-04). -/
def Model.ruleOf (m : Model) (sender : String) : Option Rule :=
  let a := (Vault.fold sender).trimAscii.toString
  let rs := m.rules.getD []
  let parts := (Vault.domainOf a).splitOn "."
  let domains := ((List.range parts.length).map fun i => ".".intercalate (parts.drop i)).filter (·.contains '.')
  let blocked := m.rulings.any fun r => r.block && (Vault.fold r.sender == a || domains.any (fun d => Vault.fold r.sender == "@" ++ d))
  if a.isEmpty || blocked || m.senders.domains.any (Vault.Links.within (Vault.domainOf a) ·) then none else
  match rs.find? (·.sender == a) with
  | some r => some r
  | none =>
    if m.contacts.any (Vault.fold · == a) then none else
    domains.findSome? fun d => rs.find? (·.sender == "@" ++ d)

/-- Rules are asked for each time the page opens: they are the owner's, and change from every device. -/
def rulesPage (m : Model) : Step :=
  let m := { m with page := .rules, ruled := none, error := "" }
  if m.net != .ok then ({ m with error := if m.rules.isNone then "The rules need a connection: they are at the vault." else "" }, []) else (m, [.rules m.gen])

/-- What a rule caught, newest first, 200 to a page, also what expired and may still come back. -/
def showRuled (m : Model) (mark : String) : Step :=
  if m.net != .ok then ({ m with error := "What a rule caught needs a connection: it is at the vault." }, []) else
  ({ m with page := .ruled, ruled := some (mark, #[], none), busy := "Asking the vault", error := "" }, [.ruled m.gen mark none])

def moreRuled (m : Model) : Step :=
  match m.ruled with
  | some (mark, _, some next) => if m.busy.isEmpty then ({ m with busy := "Asking the vault" }, [.ruled m.gen mark (some next)]) else (m, [])
  | _ => (m, [])

/-- How many operations a Return may take: 500 messages each, as many as one action takes (BULK-05). -/
def RETURNS : Nat := Vault.Bulk.LIMIT / Vault.Bulk.PART

/-- What a Return says when the rule caught more than one Return takes (RULE-03). -/
def returnsLeft (n : Nat) : String :=
  s!"{num n} returned, the most one Return takes. More of what the rule caught is still away from the Inbox: Return them again for the rest."

/-- Return and Remove, asked first. Return sends what the rule caught back to the Inbox, by operations the vault does,
so that one Undo takes it all back; Remove stops the rule, and leaves what it caught where it is (RULE-03). -/
def ruleSure (m : Model) : Step :=
  match m.ask with
  | .returnRule mark sender =>
    if m.net != .ok then ({ m with ask := .none, error := "Return needs a connection: the vault knows what the rule caught." }, []) else
    let ops := (List.range RETURNS).map fun i => s!"{m.nonce}-{m.next + 1 + i}"
    -- the operations' ids are made here, as every operation's is; the action's own is made when the answer comes
    ({ m with ask := .none, next := m.next + 1 + RETURNS, busy := s!"Returning what {sender} caught", error := "" }, [.returnRuled m.gen mark sender ops])
  | .removeRule mark sender =>
    if m.net != .ok then ({ m with ask := .none, error := "Removing a rule needs a connection." }, []) else
    ({ m with ask := .none, busy := "Removing the rule", error := "", rules := m.rules.map (·.filter (·.mark != mark)) }, [.setRules m.gen [(sender, none)]])
  | _ => (m, [])

/-- A page of what a rule caught came: its rows are held, as a search's are, for the page to show. -/
def onRuled (m : Model) (mark : String) (after : Option String) (rows : List Row) (next : Option String) : Step :=
  match m.ruled with
  | some (k, ids, _) =>
    if k != mark then (m, []) else
    let held := rows.foldl (init := m.held) fun h r => if h.rows.contains r.id then h else h.put r
    let fresh := (rows.map (·.id)).toArray
    ({ m with busy := "", net := .ok, held, ruled := some (mark, if after.isSome then ids ++ fresh else fresh, next) }, [])
  | none => ({ m with busy := "" }, [])

/-- What a rule caught went back to the Inbox: one action, with its own Undo bar that lasts 7 days and survives a restart,
which takes back every operation it took, the newest first (RULE-03, BULK-04). -/
def onReturned (m : Model) (sender : String) (ops : List String) (changed : List String) : Step :=
  let m := { m with busy := "", net := .ok }
  let (ids, _) := changed.foldl (init := ((#[] : Array String), ({} : Std.HashSet String))) fun (out, seen) id =>
    if seen.contains id then (out, seen) else (out.push id, seen.insert id)
  if ops.isEmpty || ids.isEmpty then ({ m with error := "Nothing it caught was away from the Inbox." }, []) else
  let was := before m ids.toList
  -- the screen shows it at once; the log says the same soon after
  let rows := ids.foldl (init := m.held.rows) fun rows id => match rows[id]? with
    | some r => rows.insert id { r with marks := { r.marks with done := none, state := .live, left := none } }
    | none => rows
  let n := ops.length
  let b : Bulk := { id := s!"{m.nonce}-{m.next}", target := sender, act := .undone, ids, made := m.now, sent := n, answered := n,
                    ends := (List.range n).map (fun i => if i + 1 == n then ids.size else min ((i + 1) * Vault.Bulk.PART) ids.size),
                    ops, changed := ids.size, was := match ops.getLast? with | some o => [(o, was)] | none => [] }
  let m := { m with next := m.next + 1, held := ({ m.held with rows }.touch ids.toList).setBulk b }
  let (m, cs) := sync "after an action" m
  (m, [.persist ([b.line] ++ (match ops.getLast? with | some o => [b.wasLine o was] | none => []))] ++ cs)

/-- A refused list's page, from its newest message: opened in the browser, never for mail that looks off (UNS-09). -/
def listPageOf (m : Model) (mark : String) : Step :=
  match m.lists.find? (·.mark == mark) with
  | none => (m, [])
  | some l =>
    if l.lastMsg.isEmpty then ({ m with error := "No message of it is known, so neither is its page." }, []) else
    if m.net != .ok then ({ m with error := "Its page needs a connection: its newest message is at the vault." }, []) else
    ({ m with busy := "Finding its page", error := "" }, [.listPage m.gen l.lastMsg (aroundOf m (written m) l.sender)])

/-- A message of rules and of lists' results. -/
def ruleStep (msg : Msg) (m : Model) : Step :=
  match msg with
  | .rulesPage => rulesPage m
  | .showRuled mark => showRuled m mark
  | .moreRuled => moreRuled m
  | .returnRuleAsk mark sender => ({ m with ask := .returnRule mark sender }, [])
  | .removeRuleAsk mark sender => ({ m with ask := .removeRule mark sender }, [])
  | .ruleSure => ruleSure m
  | .listPageOf mark => if m.busy.isEmpty then listPageOf m mark else (m, [])
  | .writeAgain goes => ({ m with writeAgain := if goes == "done" || goes == "expire30" then goes else "junk" }, [])
  | .leaveThen expire => leaveThen m expire
  | _ => (m, [])

end MV
