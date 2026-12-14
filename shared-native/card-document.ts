import { EditorState, NodeSelection, TextSelection } from "prosemirror-state";
import { Node as RichNode, Slice, Fragment } from "prosemirror-model";
import { defaultMarkdownParser } from "prosemirror-markdown";
import { lift, setBlockType, splitBlock, toggleMark, wrapIn } from "prosemirror-commands";
import { liftListItem, splitListItem, wrapInList } from "prosemirror-schema-list";
import { CardDocumentError, documentFromLegacy, parseCardDocument, updateCardDocument } from "../src/card-document";
import { validateCardAtColumn } from "../src/card-contracts";
import { MarkdownBody } from "../src/client/document-editor";
import { mergeDocument } from "../src/client/document-merge";
import { diffChars } from "diff";
import type { Card, Project } from "../src/types";

export { documentFromLegacy as legacy, updateCardDocument as updating, mergeDocument as merge };

// TextKit positions count UTF-16 code units. Keep selections and scroll anchors
// attached to surviving text, including when an update changes several passages.
export function mapTextPositions(before: string, after: string, positions: number[]) {
  let parts = diffChars(before, after, { timeout: 25 });
  if (!parts) {
    let left = 0, oldEnd = before.length, newEnd = after.length;
    while (left < oldEnd && left < newEnd && before[left] === after[left]) left++;
    while (oldEnd > left && newEnd > left && before[oldEnd-1] === after[newEnd-1]) { oldEnd--; newEnd--; }
    const anchors = [before.slice(0, left), before.slice(left, oldEnd), after.slice(left, newEnd), before.slice(oldEnd)];
    parts = anchors.map((value, index) => ({ value, count: value.length, removed: index === 1, added: index === 2 }));
  }
  const edits: { start: number; end: number; inserted: number }[] = [];
  let offset = 0;
  for (let i = 0; i < parts.length;) {
    const part = parts[i];
    if (!part.removed && !part.added) { offset += part.value.length; i++; continue; }
    const start = offset;
    let inserted = 0;
    while (i < parts.length && (parts[i].added || parts[i].removed)) {
      if (parts[i].added) inserted += parts[i].value.length;
      else offset += parts[i].value.length;
      i++;
    }
    edits.push({ start, end: offset, inserted });
  }
  return positions.map((position, index) => {
    let shift = 0;
    // A caret or a selection's trailing edge stays before text appended at
    // that boundary. A selection's leading edge follows the selected text.
    const followInsertion = index === 2 || (index === 0 && positions[0] !== positions[1]);
    for (const edit of edits) {
      if (position < edit.start || (position === edit.start && !followInsertion)) break;
      if (position < edit.end) return edit.start + shift;
      shift += edit.inserted - (edit.end - edit.start);
    }
    return Math.max(0, Math.min(after.length, position + shift));
  });
}

export function values(source: string) {
  const { title, body, team, nextActor, nextAction, priority, blocker } = parseCardDocument(source, { draft: true });
  return { title, body, team, nextActor, nextAction, priority, blocker };
}

export function findings(document: string, contractId: string, isReview: boolean) {
  try {
    parseCardDocument(document);
    if (isReview) validateCardAtColumn({ reviewColumnId: "review" } as Project, { document, columnId: "review", contractId } as Card);
    return [];
  } catch (error) {
    if (error instanceof CardDocumentError) return error.findings;
    throw error;
  }
}

interface Style {
  role?: "title" | "heading" | "code" | "rule";
  level?: number;
  strong?: boolean;
  emphasis?: boolean;
  mono?: boolean;
  link?: boolean;
  quote?: boolean;
}
interface Run extends Style { text: string }
interface Page {
  text: string;
  runs: Run[];
  title: string;
  body: MarkdownBody;
  doc: RichNode;
  offsets: number[];
  prefixes: Array<{ start: number; end: number; kind: string }>;
}

function pageFor(source: string, existing?: { body: MarkdownBody; doc: RichNode }): Page {
  const envelope = parseCardDocument(source, { draft: true });
  const title = source.slice(envelope.titleStart, envelope.titleEnd)
    .replace(/&(?:amp|#13|#10);/g, entity => entity === "&amp;" ? "&" : entity === "&#13;" ? "\r" : "\n");
  const body = existing?.body ?? new MarkdownBody(envelope.body, { editableWhitespace: true });
  const doc = existing?.doc ?? body.doc;
  const runs: Run[] = [{ text: title, role: "title" }, { text: "\n" }];
  // Map each visible UTF-16 boundary, the units used by TextKit, to a ProseMirror position.
  // Marker glyphs and block separators are presentation rather than editable Markdown bytes.
  const offsets: number[] = [];
  const prefixes: Page["prefixes"] = [];
  let index = 0;
  function append(text: string, from: number, to: number, style: Style) {
    offsets[index] = from;
    for (let i = 1; i <= text.length; i++) offsets[index+i] =
      to - from === text.length ? from + i : i === text.length ? to : from;
    index += text.length;
    if (text) runs.push({ ...style, text });
  }

  let previousEnd: number | undefined;
  function read(node: RichNode, pos: number, markers: Array<{ kind: string; text: string }>, quoted: boolean) {
    if (node.isTextblock || node.type.name === "horizontal_rule") {
      const first = node.isTextblock ? pos + 1 : pos;
      if (previousEnd !== undefined) append("\n", previousEnd, first, {});
      if (markers.length) {
        const start = index;
        for (const marker of markers) append(marker.text, first, first, { quote: quoted });
        prefixes.push({ start, end: index, kind: markers.at(-1)!.kind });
      }
      offsets[index] = first;
      const style: Style = {};
      if (node.type.name === "heading") { style.role = "heading"; style.level = node.attrs.level; }
      if (node.type.name === "code_block") style.role = "code";
      if (quoted) style.quote = true;
      if (node.type.name === "horizontal_rule") {
        append("―", pos, pos + node.nodeSize, { role: "rule" });
        previousEnd = pos + node.nodeSize;
        return;
      }
      node.forEach((child, off) => {
        const from = first + off;
        const marks = { ...style };
        for (const mark of child.marks) {
          if (mark.type.name === "strong") marks.strong = true;
          if (mark.type.name === "em") marks.emphasis = true;
          if (mark.type.name === "code") marks.mono = true;
          if (mark.type.name === "link") marks.link = true;
        }
        const value = child.isText ? child.text! : child.type.name === "hard_break" ? "\n" : (child.attrs.alt || "Image");
        append(value, from, from + child.nodeSize, marks);
      });
      previousEnd = first + node.content.size;
      return;
    }
    let ordered = Number(node.attrs.order) || 1;
    node.forEach((child, off, childIndex) => {
      const childPos = pos + 1 + off;
      let prefix = childIndex === 0 ? [...markers] : [];
      if (node.type.name === "blockquote") prefix.push({ kind: "quote", text: "│ " });
      if (node.type.name === "bullet_list") prefix.push({ kind: "list", text: "• " });
      if (node.type.name === "ordered_list") prefix.push({ kind: "list", text: String(ordered++) + ". " });
      read(child, childPos, prefix, quoted || node.type.name === "blockquote");
    });
  }
  read(doc, -1, [], false);
  return { text: runs.map(run => run.text).join(""), runs, title, body, doc, offsets, prefixes };
}

// As on the web, serialize each change against the original Markdown and keep
// the live editor tree. Re-parsing on every keystroke drops trailing spaces and
// empty paragraphs before the user can finish entering them.
const sessions = new Map<string, { source: string; page: Page }>();
export function endSession(session: string): boolean { return sessions.delete(session); }

function current(source: string, session: string): Page {
  const previous = sessions.get(session);
  if (previous?.source === source) return previous.page;
  const page = pageFor(source);
  sessions.set(session, { source, page });
  return page;
}

function remember(source: string, session: string, body: MarkdownBody, doc: RichNode): Page {
  const page = pageFor(source, { body, doc });
  sessions.set(session, { source, page });
  return page;
}

export function rendering(source: string, session = "") {
  try { return { raw: false, runs: current(source, session).runs }; }
  catch (error) {
    if (!(error instanceof CardDocumentError)) throw error;
    return { raw: true, runs: [{ text: source }] };
  }
}

function physicalPosition(page: Page, pos: number) {
  let index = page.offsets.findIndex(point => point >= pos);
  if (index < 0) index = page.offsets.length - 1;
  // Keep the insertion point on the text side of an automatically drawn bullet.
  while (page.offsets[index+1] === pos) index++;
  return page.title.length + 1 + index;
}

function editBody(page: Page, start: number, end: number, replacement: string) {
  const body = page.body;
  const schema = page.doc.type.schema;
  let state = EditorState.create({ doc: page.doc });
  const apply = (transaction: typeof state.tr) => { state = state.apply(transaction); };
  const prefix = page.prefixes.find(item => start >= item.start && end <= item.end && start < end);
  const from = page.offsets[start], to = page.offsets[end];
  if (from === undefined || to === undefined) throw Error("Invalid document selection.");
  const tr = state.tr;
  // TextSelection.between resolves positions beside leaf blocks (e.g. rules).
  const selectedNode = tr.doc.nodeAt(from);
  tr.setSelection(selectedNode?.isLeaf && !selectedNode.isText && to === from + selectedNode.nodeSize
    ? NodeSelection.create(tr.doc, from)
    : TextSelection.between(tr.doc.resolve(from), tr.doc.resolve(to)));
  apply(tr);
  if (prefix && !replacement) {
    const command = prefix.kind === "list" ? liftListItem(schema.nodes.list_item) : lift;
    command(state, apply);
  } else if (replacement === "\n" && !state.selection.$from.parent.type.spec.code) {
    if (!splitListItem(schema.nodes.list_item)(state, apply) && !liftListItem(schema.nodes.list_item)(state, apply)) {
      splitBlock(state, apply);
    }
  } else if (replacement.includes("\n") && !state.selection.$from.parent.type.spec.code) {
    // Recreate the parsed fragment in the source-tagged schema, using Markdown's marks and nesting.
    const parsed = defaultMarkdownParser.parse(replacement);
    const content = Fragment.fromJSON(schema, parsed.content.toJSON());
    apply(state.tr.replaceSelection(Slice.maxOpen(content)));
  } else {
    const { $from, $to } = state.selection;
    if (replacement && !state.selection.empty && $from.sameParent($to)) {
      // Replacing the last word of a link must inherit the selected link as well.
      // ProseMirror's ordinary typing behavior deliberately excludes trailing links.
      const marks = $from.nodeAfter?.marks.filter(mark => mark.isInSet($to.nodeBefore?.marks ?? [])) ?? [];
      apply(state.tr.replaceSelectionWith(schema.text(replacement, marks), false));
    } else {
      apply(replacement ? state.tr.insertText(replacement) : state.tr.deleteSelection());
    }
    if (replacement === " " && state.selection.empty && state.selection.$from.parent.type === schema.nodes.paragraph) {
      const cursor = state.selection.$from;
      const text = cursor.parent.textBetween(0, cursor.parentOffset);
      const heading = /^(#{1,6}) $/.exec(text);
      const ordered = /^(\d+)\. $/.exec(text);
      const command = heading ? setBlockType(schema.nodes.heading, {level: heading[1].length})
        : /^[-*+] $/.test(text) ? wrapInList(schema.nodes.bullet_list, { tight: true })
        : ordered ? wrapInList(schema.nodes.ordered_list, { order: Number(ordered[1]), tight: true })
        : text === "> " ? wrapIn(schema.nodes.blockquote) : undefined;
      if (command) {
        const clear = state.apply(state.tr.delete(cursor.start(), cursor.pos));
        command(clear, transaction => { state = clear.apply(transaction); });
      }
    }
  }
  return { body: body.write(state.doc), doc: state.doc, caret: state.selection.to };
}

function setTitle(source: string, title: string): string {
  const parsed = parseCardDocument(source, { draft: true });
  // Normalized board titles trim whitespace. A title still being typed must keep
  // trailing spaces, including an edit that restores the normalized spelling.
  if (title === parsed.title && parsed.titleStart < parsed.titleEnd) {
    const encoded = title.replace(/&/g, "&amp;").replace(/\r/g, "&#13;").replace(/\n/g, "&#10;");
    return source.slice(0, parsed.titleStart) + encoded + source.slice(parsed.titleEnd);
  }
  return updateCardDocument(source, { title });
}

function setBody(source: string, body: string) {
  const envelope = parseCardDocument(source, { draft: true });
  if (envelope.titleStart === source.length && !/#[ \t]*$/.test(source)) {
    // An empty source draft can be edited body-first, before it has a title.
    source += (source.length && !source.endsWith("\n") ? "\n" : "") + "# ";
  }
  return updateCardDocument(source, { body });
}

export function editing(source: string, start: number, end: number, inserted: string, session = "") {
  const page = current(source, session);
  function retitle(document: string, caret: number) {
    remember(document, session, page.body, page.doc);
    return { document, caret };
  }
  const titleEnd = page.title.length, bodyStart = titleEnd + 1;
  if (start < 0 || start > end || end > page.text.length) throw Error("Invalid document selection.");
  const replacement = inserted.replace(/\r\n?/g, "\n");
  if (start <= titleEnd) {
    if (end <= titleEnd && !replacement.includes("\n")) {
      return retitle(setTitle(source, page.title.slice(0,start) + replacement + page.title.slice(end)), start + replacement.length);
    }
    if (end <= titleEnd) {
      const parts = replacement.split("\n");
      const title = page.title.slice(0, start) + parts.shift()!;
      const insertedBody = parts.join("\n");
      const tail = insertedBody + page.title.slice(end);
      const next = setTitle(source, title);
      if (!tail) return retitle(next, title.length + 1);
      const oldBody = parseCardDocument(source, { draft: true }).body;
      const newline = source.includes("\r\n") ? "\r\n" : "\n";
      const document = setBody(next, tail.replace(/\n/g, newline) + (oldBody ? newline.repeat(2) + oldBody : ""));
      return { document, caret: Math.min(title.length + 1 + insertedBody.length, current(document, session).text.length) };
    }
    const titlePart = page.title.slice(0,start) + replacement + (end <= titleEnd ? page.title.slice(end) : "");
    const separator = titlePart.indexOf("\n");
    const title = separator < 0 ? titlePart : titlePart.slice(0,separator);
    const next = setTitle(source, title);
    if (separator < 0 && end === bodyStart && !replacement) return retitle(next, title.length);
    const result = editBody(page, 0, Math.max(0, end-bodyStart), separator < 0 ? "" : titlePart.slice(separator+1));
    const document = setBody(next, result.body);
    const edited = remember(document, session, page.body, result.doc);
    return { document, caret: separator < 0 ? title.length : physicalPosition(edited, result.caret) };
  }
  const result = editBody(page, start-bodyStart, end-bodyStart, replacement);
  const document = setBody(source, result.body);
  return { document, caret: physicalPosition(remember(document, session, page.body, result.doc), result.caret) };
}

export function formatting(source: string, start: number, end: number, style: string, session = ""): string {
  if (style !== "strong" && style !== "em") return source;
  const page = current(source, session);
  const first = page.title.length + 1;
  if (start < first || start >= end || end > page.text.length) return source;
  const body = page.body;
  const selection = TextSelection.between(page.doc.resolve(page.offsets[start-first]), page.doc.resolve(page.offsets[end-first]));
  if (selection.empty) return source;
  let state = EditorState.create({ doc: page.doc, selection });
  toggleMark(state.schema.marks[style])(state, tr => { state = state.apply(tr); });
  const document = setBody(source, body.write(state.doc));
  remember(document, session, body, state.doc);
  return document;
}
