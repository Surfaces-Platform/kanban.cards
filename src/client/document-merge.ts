import { diffLines } from "diff";

interface Change { start: number; end: number; text: string }
function edits(base: string, other: string): Change[] {
  const parts = diffLines(base, other, { timeout: 100 });
  if (!parts) return [{ start: 0, end: base.length, text: other }];
  let offset = 0, i = 0;
  const result: Change[] = [];
  while (i < parts.length) {
    const part = parts[i];
    if (!part.added && !part.removed) { offset += part.value.length; i++; continue; }
    let start = offset, added = "";
    while (i < parts.length && (parts[i].added || parts[i].removed)) {
      if (parts[i].removed) offset += parts[i].value.length;
      else added += parts[i].value;
      i++;
    }
    let end = offset, from = 0, to = added.length;
    while (start < end && from < to && base[start] === added[from]) { start++; from++; }
    while (end > start && to > from && base[end - 1] === added[to - 1]) { end--; to--; }
    result.push({ start, end, text: added.slice(from,to) });
  }
  return result;
}

function overlap(a: Change, b: Change): boolean {
  return a.start === b.start || (a.start < b.end && b.start < a.end);
}
function apply(base: string, changes: Change[]): string {
  let result = "", end = 0;
  for (const c of changes.sort((a,b) => a.start-b.start)) {
    result += base.slice(end,c.start) + c.text;
    end = c.end;
  }
  return result + base.slice(end);
}

export function mergeDocument(base: string, draft: string, saved: string): { draft: string; saved: string; conflict: boolean } {
  if (draft === base || draft === saved) return { draft: saved, saved, conflict: false };
  if (saved === base) return { draft, saved: draft, conflict: false };
  const ours = edits(base,draft), theirs = edits(base,saved);
  const identical = (a: Change, b: Change) => a.start === b.start && a.end === b.end && a.text === b.text;
  const conflicting = (a: Change,b: Change) => overlap(a,b) && !identical(a,b);
  const merged = apply(base,[...ours,...theirs.filter(t => !ours.some(o => overlap(o,t)))]);
  const conflict = ours.some(o => theirs.some(t => conflicting(o,t)));
  return { draft: merged, conflict, saved: conflict
    ? apply(base,[...theirs,...ours.filter(o => !theirs.some(t => overlap(o,t)))]) : merged };
}
