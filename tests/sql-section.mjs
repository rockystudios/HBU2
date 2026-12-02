import { readFileSync } from "node:fs";

const all = readFileSync(new URL("../supabase/all.sql", import.meta.url), "utf8");

export function sqlSection(name) {
  const marker = `-- ========== ${name} ==========`;
  const start = all.indexOf(marker);
  if (start < 0) throw new Error(`Missing SQL section ${name}`);
  const next = all.indexOf("\n-- ========== ", start + marker.length);
  return all.slice(start, next < 0 ? undefined : next);
}
