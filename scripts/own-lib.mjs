// The map behind scripts/own: placeholder -> real value. The repository holds placeholders only (YOUR_*, *.example.com,
// com.example.mailvault, 0000… ids); an owner's checkout and an owner's CI run put the real values in their place.
//
// A key that starts with "!" is checked by `guard` and masked by `mask`, and never put into a file: a domain, say, that no
// tracked file may name at all.

/** Reads a map from JSON text; throws with a reason when it is not one that can be undone exactly. */
export function parseMap(text, where = "the map") {
  let raw;
  try {
    raw = JSON.parse(text);
  } catch {
    // the parser's own message can quote the text, values and all
    throw new Error(`${where} is not JSON`);
  }
  if (raw === null || typeof raw !== "object" || Array.isArray(raw)) throw new Error(`${where} is not a JSON object`);
  const pairs = [];
  const guardOnly = [];
  for (const [key, value] of Object.entries(raw)) {
    if (typeof value !== "string" || value === "") throw new Error(`${where}: ${key} has no value`);
    if (/[\r\n]/.test(value)) throw new Error(`${where}: the value of ${key} is more than one line`);
    if (key.startsWith("!")) {
      guardOnly.push({ name: key, value });
      continue;
    }
    if (key === "" || /[\r\n]/.test(key)) throw new Error(`${where}: a placeholder is empty or more than one line`);
    if (key === value) throw new Error(`${where}: ${key} maps to itself`);
    pairs.push({ placeholder: key, real: value });
  }
  const problems = ambiguities(pairs);
  if (problems.length) throw new Error(`${where} cannot be undone exactly:\n  ${problems.join("\n  ")}`);
  return { pairs, guardOnly };
}

/**
 * What would make smudge and clean fail to undo each other: one placeholder or real value inside another, or a real value
 * inside a placeholder or the other way round. Names placeholders only, never values.
 */
export function ambiguities(pairs) {
  const problems = [];
  for (const a of pairs) {
    for (const b of pairs) {
      if (a === b) continue;
      if (b.placeholder.includes(a.placeholder)) problems.push(`placeholder ${a.placeholder} is inside placeholder ${b.placeholder}`);
      if (b.real.includes(a.real)) problems.push(`the value of ${a.placeholder} is inside the value of ${b.placeholder}`);
    }
    for (const b of pairs) {
      if (a.real.includes(b.placeholder)) problems.push(`the value of ${a.placeholder} contains placeholder ${b.placeholder}`);
      if (a !== b && a.placeholder.includes(b.real)) problems.push(`placeholder ${a.placeholder} contains the value of ${b.placeholder}`);
    }
  }
  return problems;
}

function replaceAll(text, pairs, from, to) {
  // longest first, in one pass, so nothing put in is looked at again
  const sorted = [...pairs].sort((x, y) => y[from].length - x[from].length || (x[from] < y[from] ? -1 : 1));
  if (!sorted.length) return text;
  const index = new Map(sorted.map((p) => [p[from], p[to]]));
  const pattern = new RegExp(sorted.map((p) => p[from].replace(/[.*+?^${}()|[\]\\]/g, "\\$&")).join("|"), "g");
  return text.replace(pattern, (m) => index.get(m));
}

/** Placeholder -> real. */
export const smudge = (text, map) => replaceAll(text, map.pairs, "placeholder", "real");

/** Real -> placeholder. */
export const clean = (text, map) => replaceAll(text, map.pairs, "real", "placeholder");

/** Every value to keep out of tracked content and logs, with the name it is reported by. */
export const secrets = (map) => [...map.pairs.map((p) => ({ name: p.placeholder, value: p.real })), ...map.guardOnly];

/** Where in a text each value is, as [name, line] with lines from 1, case ignored. */
export function findIn(text, map) {
  const hits = [];
  const lines = text.split("\n");
  for (const { name, value } of secrets(map)) {
    const v = value.toLowerCase();
    lines.forEach((line, i) => {
      if (line.toLowerCase().includes(v)) hits.push([name, i + 1]);
    });
  }
  return hits;
}
