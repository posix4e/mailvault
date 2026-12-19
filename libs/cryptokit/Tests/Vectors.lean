import CryptoKitVectors

def main : IO UInt32 := do
  let n ← CryptoKit.Vectors.run
  IO.println (if n == 0 then "vectors: all hold" else s!"vectors: {n} FAILED")
  return if n == 0 then 0 else 1
