import Journeys.Asking
import Journeys.Beside
import Journeys.Day
import Journeys.Edges
import Journeys.Finding
import Journeys.Host
import Journeys.Quick
import Journeys.Sorting
import Journeys.Writing

open Day in
def main (args : List String) : IO UInt32 :=
  LeanNative.Journey.main [day (v3 "day"), edges (v3 "edges") (v3 "empty" (empty := true)), beside (v3 "beside"), writing (v3 "writing"), finding (v3 "finding"), splitting (v3 "splits"), sorting (v3 "sorting"), quick (v3 "quick"), escaping (v3 "escaping"), choosing (v3 "choosing"), asking (v3 "asking")] args
