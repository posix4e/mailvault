import App.SortView

/-! # The Rules page, and what a rule caught

Settings, under Rules: each rule with whom it is for, what it does, since when and how many it caught; Show opens what it
caught, Return sends that back to the Inbox with one Undo, and Remove stops the rule and leaves its mail where it is
(RULE-03). -/

namespace MV
open Lean LeanNative

private abbrev H := Html Msg
private def quiet (h : H) : H := Html.tone .secondary h
private def when' (c : Bool) (h : H) : List H := if c then [h] else []
private def idle (m : Model) : Bool := m.busy.isEmpty

private def problems (m : Model) : H := .col (when' (!m.busy.isEmpty) (.progress m.busy) ++ when' (!m.error.isEmpty) (.identified "error" (Html.tone .negative (.text m.error .footnote))))

/-- One rule: whom it is for has the whole width, and what can be done stands under it (LST-19). -/
def ruleRow (m : Model) (r : Rule) : H :=
  let since := let c := civil m.zone r.made; s!"{c.date} {c.year}"
  .identified s!"rule-{r.sender}" <| .col
    [ .text (ruledName r.sender) .body,
      quiet (.text s!"New mail is {r.does}. Since {since} · {plural r.caught "message" "messages"} caught" .caption),
      .identified s!"return-{r.sender}" (.button "Return them to the Inbox" .plain (if idle m && r.caught > 0 then some (.returnRuleAsk r.mark r.sender) else none)),
      .row [ .identified s!"show-{r.sender}" (Html.navigates (.button "Show" .plain (if idle m && r.caught > 0 then some (.showRuled r.mark) else none))), .spacer,
             .identified s!"remove-{r.sender}" (.button "Remove" .destructive (if idle m then some (.removeRuleAsk r.mark r.sender) else none)) ] ]

def rulesView (m : Model) : H :=
  .screen "Rules" (some (.page .settings))
    ([ problems m ] ++ undoBar m ++
     [ match m.rules with
       | none => if m.error.isEmpty then .progress "Asking the vault" else .spacer
       | some [] => .empty "No rules yet" "line.3.horizontal.decrease.circle"
           "In Everything from… a sender, tick “And from now on” to have their new mail marked done, or expire in 30 days, as it comes." []
       | some rs => .list [ .section "" "Junk comes first, and a contact's own address beats a rule on its domain. A rule's mail never notifies. Remove leaves what it caught where it is."
           (rs.map (ruleRow m)) ],
       sortAlert m ])
    (largeTitle := false) (depth := 2)

end MV
