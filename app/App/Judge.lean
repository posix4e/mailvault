import Lean.Data.Json
import LeanNative.Native

/-! # Asking Apple's language models about a message

The app's Swift bridge (`app/ios/JunkJudge.swift`, behind `app.invoke`) asks the model on the device on a Mac, and
Private Cloud Compute on an iPhone or iPad with iOS 27 or later (the device's model when it cannot). Here are the two
questions and what their answers mean in Lean. Not yet called by the app: the rules and the model are combined
elsewhere.

Both wait for the shell's answer: call them from a task of their own, never from the shell's main thread. -/

namespace MV.Judge
open Lean LeanNative.Native

/-- Which model would judge on this device. -/
inductive Model where
  | device
  | pcc
  | none
  deriving Repr, BEq, Inhabited

/-- Whether a model can judge here, and why not when it cannot: `deviceNotEligible`, `appleIntelligenceNotEnabled`,
`modelNotReady`, `osTooOld`, or `unsupported` when the app has no bridge. -/
structure Availability where
  model : Model
  reason : Option String := none
  deriving Repr, BEq, Inhabited

inductive Kind where
  | clean
  | spam
  | phishing
  deriving Repr, BEq, Inhabited

/-- Who judged: the model on the device, or Private Cloud Compute. -/
inductive How where
  | model
  | pcc
  deriving Repr, BEq, Inhabited

/-- A model's verdict on one message. `sure` is the model's own word, not a probability. -/
structure ModelVerdict where
  kind : Kind
  sure : Bool
  reasons : List String
  how : How
  deriving Repr, BEq, Inhabited

/-- What the model is shown of a message. `auth` is one line on what the receiving server found (SPF, DKIM, DMARC);
`hosts` are the hosts its links go to. -/
structure Mail where
  sender : String
  auth : String
  subject : String
  hosts : List String
  text : String
  deriving Inhabited

/-- At most the first 2,000 characters of the text go: the bridge cuts there too. -/
def Mail.request (m : Mail) : Json :=
  Json.mkObj [("op", "junk.judge"), ("sender", m.sender), ("auth", m.auth), ("subject", m.subject),
    ("hosts", Json.arr (m.hosts.map Json.str).toArray), ("text", (m.text.take 2000).toString)]

def availableRequest : Json := Json.mkObj [("op", "junk.available")]

private def str? (j : Json) (k : String) : Option String := (j.getObjValAs? String k).toOption

/-- `{ok, model, reason}`. An answer without `ok` is the shell's own (`{"error":"unsupported"}`: no bridge linked). -/
def parseAvailability (j : Json) : Availability :=
  match (j.getObjValAs? Bool "ok").toOption, str? j "model" with
  | some true, some "pcc" => { model := .pcc }
  | some true, some "device" => { model := .device }
  | _, _ => { model := .none, reason := some ((str? j "reason" <|> str? j "error").getD "unknown") }

/-- `{ok: true, kind, sure, reasons, how}`, or the error's name: a model error (`guardrailViolation`, `refusal`,
`rateLimited`, `networkFailure`, …), `unavailable`, `unsupported`, or `badAnswer` for an answer of another shape. -/
def parseVerdict (j : Json) : Except String ModelVerdict :=
  if (j.getObjValAs? Bool "ok").toOption != some true then
    .error ((str? j "error").getD "badAnswer")
  else
    let kind := match str? j "kind" with
      | some "clean" => some Kind.clean | some "spam" => some .spam | some "phishing" => some .phishing | _ => none
    let how := match str? j "how" with
      | some "model" => some How.model | some "pcc" => some .pcc | _ => none
    let reasons := (j.getObjValAs? (Array String) "reasons").toOption.getD #[]
    match kind, how, (j.getObjValAs? Bool "sure").toOption with
    | some kind, some how, some sure => .ok { kind, sure, reasons := reasons.toList, how }
    | _, _, _ => .error "badAnswer"

/-- Can a model judge here, and which? -/
def available (fx : Effects Host) : IO Availability := do
  return parseAvailability (← IO.wait (← fx.ask "app.invoke" availableRequest))

/-- The model's verdict on one message, or why there is none. -/
def judge (fx : Effects Host) (m : Mail) : IO (Except String ModelVerdict) := do
  return parseVerdict (← IO.wait (← fx.ask "app.invoke" m.request))

private def json! (s : String) : Json := (Json.parse s).toOption.getD .null
private def errorOf : Except String α → Option String
  | .error e => some e
  | .ok _ => none

#guard parseAvailability (json! "{\"ok\":true,\"model\":\"device\"}") == { model := .device }
#guard parseAvailability (json! "{\"ok\":true,\"model\":\"pcc\"}") == { model := .pcc }
#guard parseAvailability (json! "{\"ok\":false,\"model\":\"none\",\"reason\":\"modelNotReady\"}") ==
  { model := .none, reason := some "modelNotReady" }
#guard parseAvailability (json! "{\"error\":\"unsupported\"}") == { model := .none, reason := some "unsupported" }
#guard (parseVerdict (json! "{\"ok\":true,\"kind\":\"phishing\",\"sure\":true,\"reasons\":[\"a look-alike bank\"],\"how\":\"pcc\"}")).toOption ==
  some ({ kind := .phishing, sure := true, reasons := ["a look-alike bank"], how := .pcc } : ModelVerdict)
#guard (parseVerdict (json! "{\"ok\":true,\"kind\":\"clean\",\"sure\":false,\"reasons\":[],\"how\":\"model\"}")).toOption ==
  some ({ kind := .clean, sure := false, reasons := [], how := .model } : ModelVerdict)
#guard errorOf (parseVerdict (json! "{\"ok\":false,\"error\":\"guardrailViolation\"}")) == some "guardrailViolation"
#guard errorOf (parseVerdict (json! "{\"error\":\"unsupported\"}")) == some "unsupported"
#guard errorOf (parseVerdict (json! "{\"ok\":true,\"kind\":\"ham\",\"sure\":true,\"reasons\":[],\"how\":\"model\"}")) == some "badAnswer"
#guard ((Mail.request { sender := "a", auth := "", subject := "", hosts := [], text := String.ofList (List.replicate 3000 'x') }).getObjValAs? String "text").toOption.map (·.length) == some 2000

end MV.Judge
