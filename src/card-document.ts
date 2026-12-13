import { isMap, isScalar, parseDocument } from "yaml";
import type { CardNextActor, CardPriority } from "./types";

export interface DocumentFinding {
  ruleId: string;
  field: string;
  line: number;
  message: string;
}

export class CardDocumentError extends Error {
  readonly status = 422;
  constructor(readonly findings: DocumentFinding[]) {
    super(findings[0].message);
  }
}

function invalid(field: string, line: number, message: string): never {
  throw new CardDocumentError([{ ruleId: `document.${field}`, field, line, message }]);
}

const metadataKeys = {
  team: "team",
  nextActor: "next_actor",
  nextAction: "next_action",
  priority: "priority",
  blocker: "blocker"
} as const;
type MetadataField = keyof typeof metadataKeys;
const metadataFields = Object.keys(metadataKeys) as MetadataField[];

export interface CardDocumentValues {
  title: string;
  body: string;
  team: string;
  nextActor: CardNextActor | null;
  nextAction: string;
  priority: CardPriority | null;
  blocker: string;
}

interface Span { start: number; end: number }
interface Frontmatter {
  start: number;
  close: number;
  flowEnd?: number;
  fields: Partial<Record<MetadataField, Span>>;
}

export interface ParsedCardDocument extends CardDocumentValues {
  titleStart: number;
  titleEnd: number;
  bodyStart: number;
  frontmatter?: Frontmatter;
}

export function documentLine(source: string, offset: number): number {
  return source.slice(0, offset).split(/\r\n|\n|\r/).length;
}

function encodeTitle(title: string): string {
  return title.replace(/&/g, "&amp;").replace(/\r/g, "&#13;").replace(/\n/g, "&#10;");
}
function decodeTitle(title: string): string {
  return title.replace(/&(?:amp|#13|#10);/g, entity => entity === "&amp;" ? "&" : entity === "&#13;" ? "\r" : "\n");
}

export function parseCardDocument(source: string, options: { draft?: boolean } = {}): ParsedCardDocument {
  if (typeof source !== "string") invalid("source", 1, "Card document must be Markdown text.");
  const result: ParsedCardDocument = {
    title: "", body: "", team: "", nextActor: null, nextAction: "", priority: null, blocker: "",
    titleStart: 0, titleEnd: 0, bodyStart: 0
  };
  const opening = /^---[ \t]*\r?\n/.exec(source);
  let headingOffset = 0;
  if (opening) {
    const closing = /^---[ \t]*\r?$/gm;
    closing.lastIndex = opening[0].length;
    const delimiter = closing.exec(source);
    if (!delimiter) invalid("frontmatter", 1, "Close the Markdown header with a line containing ---.");
    const start = opening[0].length;
    const yaml = parseDocument(source.slice(start, delimiter.index), { prettyErrors: false, strict: true });
    const issue = yaml.errors[0] || yaml.warnings[0];
    if (issue) invalid("frontmatter", documentLine(source, start + issue.pos[0]), `Invalid Markdown header: ${issue.message}`);
    if (yaml.contents !== null && !isMap(yaml.contents)) invalid("frontmatter", 2, "Use named values in the Markdown header.");
    const header: Frontmatter = { start, close: delimiter.index, fields: {} };
    result.frontmatter = header;
    if (isMap(yaml.contents)) {
      if (yaml.contents.flow && yaml.contents.range) header.flowEnd = start + yaml.contents.range[1] - 1;
      for (const field of metadataFields) {
        const key = metadataKeys[field];
        const node = yaml.contents.get(key, true);
        if (node === undefined) continue;
        if (!isScalar(node) || !node.range) invalid(key, 2, `The ${key} value must be text.`);
        const range = { start: start + node.range[0], end: start + node.range[1] };
        header.fields[field] = range;
        const fieldLine = documentLine(source, range.start);
        const scalar: unknown = node.value;
        if (scalar !== null && typeof scalar !== "string") invalid(key, fieldLine, `The ${key} value must be text. Quote a numeric or boolean value to use it as text.`);
        const value = typeof scalar === "string" ? scalar.trim() : "";
        if (field === "nextActor") {
          if (value !== "" && value !== "human" && value !== "agent") invalid(key, fieldLine, "Next actor must be human or agent.");
          result.nextActor = value || null;
        } else if (field === "priority") {
          if (value !== "" && value !== "High" && value !== "Medium" && value !== "Low") invalid(key, fieldLine, "Priority must be High, Medium, or Low.");
          result.priority = value || null;
        } else {
          if (field === "team" && (/[\x00-\x1f\x7f/]/.test(value) || value === "." || value === ".." || value.length > 120)) {
            invalid(key, fieldLine, "Use a team name of up to 120 characters on one line without a slash.");
          }
          result[field] = value;
        }
      }
    }
    headingOffset = closing.lastIndex + (source[closing.lastIndex] === "\n" ? 1 : 0);
  }
  // Exactly one leading heading belongs to the envelope. The body can contain
  // its own headings, YAML examples, indentation and trailing blank lines.
  const heading = /^(?:[ \t]*\r?\n)*(#[ \t]+|#(?=\r?\n|$))([^\r\n]*)(\r?\n|$)/.exec(source.slice(headingOffset));
  if (!heading) {
    if (options.draft && !source.slice(headingOffset).trim()) {
      result.titleStart = result.titleEnd = result.bodyStart = source.length;
      return result;
    }
    invalid("title", documentLine(source, headingOffset), "Start the card with a level-one title heading (# Title).");
  }
  const afterHeading = headingOffset + heading[0].length;
  result.titleEnd = afterHeading - heading[3].length;
  result.titleStart = result.titleEnd - heading[2].length;
  result.title = decodeTitle(heading[2]).trim();
  if (!options.draft && !result.title) invalid("title", documentLine(source, result.titleStart), "Give the card a title.");
  const separator = /^[ \t]*\r?\n/.exec(source.slice(afterHeading));
  result.bodyStart = afterHeading + (separator?.[0].length || 0);
  result.body = source.slice(result.bodyStart);
  return result;
}

export function updateCardDocument(source: string, changes: Partial<CardDocumentValues>): string {
  const doc = parseCardDocument(source, { draft: true });
  const newline = source.includes("\r\n") ? "\r\n" : "\n";
  const edits: Array<Span & { text: string }> = [];
  const header = doc.frontmatter;
  const additions: string[] = [];
  for (const field of metadataFields) {
    const value = changes[field];
    if (value === undefined || doc[field] === value) continue;
    const scalar = value === "" || value === null ? "null" : JSON.stringify(value);
    const range = header?.fields[field];
    if (range) {
      const original = source.slice(range.start, range.end);
      const ending = /\r?\n$/.exec(original)?.[0] || "";
      const prefix = source[range.start - 1] === ":" ? " " : "";
      const suffix = source[range.end] === "#" && !ending ? " " : "";
      edits.push({ ...range, text: prefix + scalar + suffix + ending });
    } else if (value) {
      additions.push(`${metadataKeys[field]}: ${scalar}`);
    }
  }
  if (additions.length) {
    if (header?.flowEnd !== undefined) {
      const comma = /\{\s*$/.test(source.slice(header.start, header.flowEnd)) ? "" : ", ";
      edits.push({ start: header.flowEnd, end: header.flowEnd, text: comma + additions.join(", ") });
    } else {
      const offset = header?.close ?? 0;
      const lines = header ? additions : ["---", ...additions, "---"];
      edits.push({ start: offset, end: offset, text: lines.join(newline) + newline });
    }
  }
  if (changes.title !== undefined && changes.title !== doc.title) {
    const hasHeading = doc.titleStart > 0 && /#[ \t]*$/.test(source.slice(0, doc.titleStart));
    const prefix = hasHeading ? (source[doc.titleStart - 1] === "#" ? " " : "") : "# ";
    edits.push({ start: doc.titleStart, end: doc.titleEnd, text: prefix + encodeTitle(changes.title) });
  }
  if (changes.body !== undefined && changes.body !== doc.body) {
    let separator = "";
    if (doc.bodyStart === doc.titleEnd) separator = newline + newline;
    else if (/^\r?\n$/.test(source.slice(doc.titleEnd, doc.bodyStart)) && /^[ \t]*\r?\n/.test(changes.body)) separator = newline;
    edits.push({ start: doc.bodyStart, end: source.length, text: separator + changes.body });
  }
  // Reverse equal-offset insertions: a new header, heading, and body can all
  // start at offset zero in a completely blank local draft.
  let result = source;
  for (const { start, end, text } of edits.reverse().sort((a, b) => b.start - a.start)) {
    result = result.slice(0, start) + text + result.slice(end);
  }
  return result;
}

export function documentFromLegacy(card: Pick<CardDocumentValues, "title" | "body" | "priority" | "nextActor" | "nextAction"> & { blockedReason: string }): string {
  return updateCardDocument(`# ${encodeTitle(card.title)}\n\n${card.body}`, {
    nextActor: card.nextActor, priority: card.priority, nextAction: card.nextAction, blocker: card.blockedReason
  });
}
