import Journeys.Desk
import Journeys.Host
import Journeys.Phone

open Day in
def main (args : List String) : IO UInt32 :=
  LeanNative.Journey.main [phone (v3 "phone"), desk (v3 "desk")] args
