import Mvault

def main (args : List String) : IO UInt32 :=
  if args == ["selftest"] then Mvault.selftest else Mvault.main args
