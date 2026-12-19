// npm run fold   writes lean/Vault/fold.txt: every letter, digit and accent that src/derive/card.ts's `fold` changes, each
// line the character and what it becomes. Lean folds what a person types with it, so both sides of a search agree.
// test/workers/card.test.ts holds the file to the code, in the runtime the code runs in.
import { writeFileSync } from "node:fs";
import { letters, table } from "../src/derive/card.ts";
writeFileSync(new URL("../lean/Vault/fold.txt", import.meta.url), table());
writeFileSync(new URL("../lean/Vault/letters.txt", import.meta.url), letters());
