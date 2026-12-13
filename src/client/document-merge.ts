import { diffLines, diffWordsWithSpace } from "diff";
import { parseCardDocument } from "../card-document";

interface Change { start: number; end: number; text: string }
function smallestChange(original: string, replacement: string, offset: number): Change {
  let left = 0;
  let oldEnd = original.length;
  let newEnd = replacement.length;
  while (left < oldEnd && left < newEnd && original[left] === replacement[left]) left++;
  while (oldEnd > left && newEnd > left && original[oldEnd - 1] === replacement[newEnd - 1]) {
    oldEnd--;
    newEnd--;
  }
  return { start: offset + left, end: offset + oldEnd, text: replacement.slice(left, newEnd) };
}

function lineEdits(original: string, replacement: string, offset: number, bodyStart: number): Change[] {
  if (offset < bodyStart || !original || !replacement) return [smallestChange(original, replacement, offset)];
  const parts = diffWordsWithSpace(original, replacement, { timeout: 25 });
  if (!parts) return [smallestChange(original, replacement, offset)];
  const result: Change[] = [];
  let removed = "", added = "";
  function flush() {
    if (removed !== added) result.push(smallestChange(removed, added, offset));
    offset += removed.length;
    removed = added = "";
  }
  for (const part of parts) {
    // A shared word anchors independent edits in the same paragraph. Keep
    // punctuation and whitespace with the surrounding replacement.
    if (!part.removed && !part.added && /[\p{L}\p{N}]/u.test(part.value)) {
      flush();
      offset += part.value.length;
    } else {
      if (!part.added) removed += part.value;
      if (!part.removed) added += part.value;
    }
  }
  flush();
  return result;
}

function edits(base: string, other: string, bodyStart: number): Change[] {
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
    const removed = base.slice(start, offset);
    const originalLines = removed.match(/[^\n]*\n|[^\n]+$/g) || [];
    const newLines = added.match(/[^\n]*\n|[^\n]+$/g) || [];
    if (originalLines.length === newLines.length && originalLines.length > 0) {
      for (let line = 0; line < originalLines.length; line++) {
        if (originalLines[line] !== newLines[line]) result.push(...lineEdits(originalLines[line], newLines[line], start, bodyStart));
        start += originalLines[line].length;
      }
    } else result.push(smallestChange(removed, added, start));
  }
  return result;
}

interface Span { start: number; end: number }

function envelope(base: string): { bodyStart: number; properties: Span[] } {
  try {
    const doc = parseCardDocument(base, { draft: true });
    return { bodyStart: doc.bodyStart, properties: [
      { start: doc.titleStart, end: doc.titleEnd },
      ...Object.values(doc.frontmatter?.fields || {})
    ] };
  } catch {
    return { bodyStart: 0, properties: [] };
  }
}

function touchesProperty(change: Change, property: Span): boolean {
  if (change.start === change.end) return property.start <= change.start && change.start <= property.end;
  return change.start < property.end && property.start < change.end;
}
function apply(base: string, changes: Change[]): string {
  let result = "", end = 0;
  for (const c of changes.sort((a,b) => a.start-b.start)) {
    result += base.slice(end,c.start) + c.text;
    end = c.end;
  }
  return result + base.slice(end);
}

interface MergeResult { draft: string; saved: string; conflict: boolean }

function mergeText(base: string, draft: string, saved: string): MergeResult {
  if (draft === base || draft === saved) return { draft: saved, saved, conflict: false };
  if (saved === base) return { draft, saved: draft, conflict: false };
  const { bodyStart, properties } = envelope(base);
  const ours = edits(base,draft,bodyStart), theirs = edits(base,saved,bodyStart);
  const overlap = (a: Change, b: Change) => a.start === b.start || (a.start < b.end && b.start < a.end)
    || properties.some(property => touchesProperty(a, property) && touchesProperty(b, property));
  const identical = (a: Change, b: Change) => a.start === b.start && a.end === b.end && a.text === b.text;
  const conflicting = (a: Change,b: Change) => overlap(a,b) && !identical(a,b);
  const merged = apply(base,[...ours,...theirs.filter(t => !ours.some(o => overlap(o,t)))]);
  const conflict = ours.some(o => theirs.some(t => conflicting(o,t)));
  return { draft: merged, conflict, saved: conflict
    ? apply(base,[...theirs,...ours.filter(o => !theirs.some(t => overlap(o,t)))]) : merged };
}

function splitHeader(source: string): [string, string] {
  const header = parseCardDocument(source, { draft: true }).frontmatter;
  if (!header) return ["", source];
  const newline = source.indexOf("\n", header.close);
  const end = newline < 0 ? source.length : newline + 1;
  return [source.slice(0, end), source.slice(end)];
}

export function mergeDocument(base: string, draft: string, saved: string): MergeResult {
  if (draft === base || saved === base || draft === saved) return mergeText(base, draft, saved);
  let sections: [string, string][];
  try {
    sections = [base, draft, saved].map(splitHeader);
  } catch {
    // Incomplete local source remains recoverable while its header is malformed.
    return mergeText(base, draft, saved);
  }
  const [original, local, remote] = sections;
  const header = mergeText(original[0], local[0], remote[0]);
  const page = mergeText(original[1], local[1], remote[1]);
  return {
    draft: header.draft + page.draft,
    saved: header.saved + page.saved,
    conflict: header.conflict || page.conflict
  };
}
