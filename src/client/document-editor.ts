import { diffChars } from "diff";
import { Fragment, Schema, Slice, type Node as RichNode } from "prosemirror-model";
import { EditorState, TextSelection } from "prosemirror-state";
import { EditorView } from "prosemirror-view";
import { MarkdownParser, MarkdownSerializer, defaultMarkdownParser, defaultMarkdownSerializer, schema as commonmark } from "prosemirror-markdown";
import { baseKeymap, toggleMark } from "prosemirror-commands";
import { keymap } from "prosemirror-keymap";
import { history, redo, undo } from "prosemirror-history";
import { splitListItem, sinkListItem, liftListItem } from "prosemirror-schema-list";
import { inputRules, textblockTypeInputRule, wrappingInputRule } from "prosemirror-inputrules";

// Block identity ties rendered edits to the original source, including Markdown
// which has several equivalent spellings or lacks a visual representation.
let nodes = commonmark.spec.nodes;
commonmark.spec.nodes.forEach((name, spec) => {
  if (spec.group === "block") nodes = nodes.update(name, { ...spec, attrs: { ...spec.attrs, sourceIndex: { default: null } } });
});
nodes = nodes.update("image", {
  ...nodes.get("image")!,
  parseDOM: [],
  toDOM: node => ["span", {class: "markdown-image-placeholder"}, node.attrs.alt ? `Image not shown: ${node.attrs.alt}` : "Image not shown"]
});
const marks = commonmark.spec.marks.update("link", {
  ...commonmark.spec.marks.get("link")!,
  toDOM: mark => {
    const href = String(mark.attrs.href);
    try {
      const url = new URL(href);
      if (["https:", "http:", "mailto:"].includes(url.protocol)) {
        return ["a", { href: url.href, target: "_blank", rel: "noopener noreferrer", title: "Opens in a new tab" }, 0];
      }
    } catch { /* Relative and invalid destinations remain readable. */ }
    return ["span", 0];
  }
});
const schema = new Schema({ nodes, marks });
const parser = new MarkdownParser(schema, defaultMarkdownParser.tokenizer, defaultMarkdownParser.tokens);
const serializer = new MarkdownSerializer({
  ...defaultMarkdownSerializer.nodes,
  hard_break(state, node, parent, index) {
    // Queue the break as inline text. Writing a block delimiter while inline
    // content is buffered can duplicate the surrounding quote or list prefix.
    for (let next = index + 1; next < parent.childCount; next++) {
      if (parent.child(next).type !== node.type) {
        state.text("\\\n", false);
        break;
      }
    }
  }
}, defaultMarkdownSerializer.marks);

function serialize(node: RichNode | RichNode[]): string {
  return serializer.serialize(schema.topNodeType.create(null, node));
}

interface Block { node: RichNode; before: string; raw: string; synthetic: boolean }
export class MarkdownBody {
  readonly doc: RichNode;
  private readonly blocks: Block[] = [];
  private readonly end: string;
  private readonly newline: string;
  private readonly environment = {};
  constructor(readonly source: string, options: { editableWhitespace?: boolean } = {}) {
    const doc = parser.parse(source, this.environment);
    this.newline = /\r\n|\n|\r/.exec(source)?.[0] ?? "\n";
    const lines = [0];
    for (const m of source.matchAll(/\r\n|\n|\r/g)) lines.push(m.index! + m[0].length);
    const tokens = documentBlockTokens(source);
    const spans = tokens.filter(t => t.level === 0 && t.nesting >= 0 && t.map);
    // In a reopened native draft the insertion point can follow a literal space
    // that CommonMark trims at the end of a paragraph. Keep its original bytes
    // in the editing tree without changing line breaks, code or source syntax.
    const whitespace: string[] = [];
    if (options.editableWhitespace && /[ \t](?:\r?\n|$)/.test(source)) {
      for (const token of tokens) {
        if (token.type !== "paragraph_open" || !token.map) continue;
        const line = token.map[1] - 1;
        const raw = source.slice(lines[line], lines[line+1] ?? source.length).replace(/[\r\n]+$/, "");
        whitespace.push(raw.match(/[ \t]+$/)?.[0] ?? "");
      }
    }
    let paragraph = 0;
    function restoreSpaces(node: RichNode): RichNode {
      if (node.type.name === "paragraph") {
        const tail = whitespace[paragraph++];
        return tail ? node.copy(node.content.append(Fragment.from(schema.text(tail)))) : node;
      }
      if (node.isLeaf) return node;
      const children: RichNode[] = [];
      node.forEach(child => children.push(restoreSpaces(child)));
      return node.copy(Fragment.from(children));
    }
    const children: RichNode[] = [];
    let priorEnd = 0;
    doc.forEach((node, _offset, index) => {
      const map = spans[index]?.map;
      const start = map ? lines[map[0]] ?? source.length : source.length;
      let end = map ? lines[map[1]] ?? source.length : source.length;
      // Keep trailing line separators in the gap, including for fenced code.
      while (end > start && /[\r\n]/.test(source[end - 1])) end--;
      const editable = whitespace.length ? restoreSpaces(node) : node;
      const tagged = node.type.create({ ...node.attrs, sourceIndex: index }, editable.content, node.marks);
      this.blocks.push({ node: tagged, before: source.slice(priorEnd, start), raw: source.slice(start, end), synthetic: !map });
      children.push(tagged);
      priorEnd = end;
    });
    this.doc = doc.type.create(null, children);
    this.end = source.slice(priorEnd);
  }

  write(doc: RichNode): string {
    if (this.doc.eq(doc)) return this.source;
    let out = "", previous = -1;
    for (let index = 0; index < doc.childCount;) {
      const node = doc.child(index);
      const original = node.attrs.sourceIndex;
      const block = typeof original === "number" && original > previous ? this.blocks[original] : undefined;
      // Recover definitions or unfamiliar source in gaps after deleted blocks.
      if (block) {
        for (let i = previous + 1; i < original; i++) if (this.blocks[i].before.trim()) out += this.blocks[i].before;
        const gap = block.before;
        out += index && !gap ? this.newline.repeat(2) : gap;
        if (block.synthetic && gap && !/[\r\n]$/.test(gap)) out += this.newline;
        previous = original;
      } else if (index) out += this.newline.repeat(2);
      // Enter splits a source block into two nodes with the same identity.
      // Transfer this as one source edit so links on either side retain their spelling.
      const group = [node];
      index++;
      while (block && index < doc.childCount && doc.child(index).attrs.sourceIndex === original) {
        group.push(doc.child(index++));
      }
      out += block && group.length === 1 && node.eq(block.node) ? block.raw
        : block ? editBlock(block, group, this.environment, this.newline)
        : serialize(node).replace(/\n/g, this.newline);
    }
    for (let i = previous + 1; i < this.blocks.length; i++) if (this.blocks[i].before.trim()) out += this.blocks[i].before;
    return out + this.end;
  }
}

function editBlock(block: Block, group: RichNode[], environment: object, newline: string): string {
  const oldText = serialize(block.node), newText = serialize(group);
  const lineEnding = /\r\n|\n|\r/.exec(block.raw)?.[0] ?? newline;
  const serialized = newText.replace(/\n/g, lineEnding);
  if (block.raw === oldText) return serialized;
  const expected = parser.parse(newText);
  function preservesContent(candidate: string): boolean {
    const parsed = parser.parse(candidate, environment);
    return parsed.childCount === group.length && (serializer.serialize(parsed) === newText || parsed.content.eq(expected.content));
  }
  // Preserve inline syntax for ordinary edits inside an existing block. Locate
  // the edit with surrounding context, and verify its CommonMark interpretation.
  let left = 0, right = 0;
  while (left < oldText.length && left < newText.length && oldText[left] === newText[left]) left++;
  while (right < oldText.length-left && right < newText.length-left && oldText[oldText.length-right-1] === newText[newText.length-right-1]) right++;
  for (const padding of [12, 6, 3, 1, 0]) {
    const before = oldText.slice(Math.max(0, left-padding), left);
    const after = oldText.slice(oldText.length-right, oldText.length-right+padding);
    const needle = before + oldText.slice(left, oldText.length-right) + after;
    if (!needle) continue;
    const at = block.raw.indexOf(needle);
    if (at < 0 || block.raw.indexOf(needle, at+1) !== -1) continue;
    const replacement = newText.slice(left, newText.length-right).replace(/\n/g, lineEnding);
    const candidate = block.raw.slice(0, at) + before + replacement + after + block.raw.slice(at+needle.length);
    if (preservesContent(candidate)) return candidate;
  }
  // Multiple visits to the same block can change distant words on either side
  // of a reference, list marker or hard break. Align the serialized text to
  // the original once and transfer only the changed character ranges.
  const alignment = diffChars(oldText, block.raw, { timeout: 25 });
  const changes = alignment && diffChars(oldText, newText, { timeout: 25 });
  if (alignment && changes) {
    const matches = new Map<number, number>();
    let sourceOffset = 0, renderedOffset = 0;
    for (const part of alignment) {
      if (!part.added && !part.removed) {
        for (let i = 0; i < part.value.length; i++) matches.set(renderedOffset+i, sourceOffset+i);
      }
      if (!part.removed) sourceOffset += part.value.length;
      if (!part.added) renderedOffset += part.value.length;
    }
    const edits: Array<{start: number; end: number; text: string}> = [];
    renderedOffset = 0;
    let valid = true;
    for (let i = 0; i < changes.length;) {
      if (!changes[i].added && !changes[i].removed) { renderedOffset += changes[i++].value.length; continue; }
      const start = renderedOffset;
      let added = "";
      while (i < changes.length && (changes[i].added || changes[i].removed)) {
        if (changes[i].added) added += changes[i].value;
        else renderedOffset += changes[i].value.length;
        i++;
      }
      // For insertions next to markup, prefer the preceding content boundary.
      const before = matches.get(start-1);
      const rawStart = start === renderedOffset && before !== undefined ? before+1 : matches.get(start);
      const rawLast = matches.get(renderedOffset-1);
      if (rawStart === undefined || (start < renderedOffset && rawLast === undefined)) { valid = false; break; }
      edits.push({start: rawStart, end: start === renderedOffset ? rawStart : rawLast!+1, text: added.replace(/\n/g, lineEnding)});
    }
    if (valid) {
      let candidate = block.raw;
      for (const edit of edits.reverse()) candidate = candidate.slice(0,edit.start)+edit.text+candidate.slice(edit.end);
      if (preservesContent(candidate)) return candidate;
    }
  }
  return serialized;
}

const listItem = schema.nodes.list_item;
const plugins = [
  history(),
  inputRules({ rules: [
    textblockTypeInputRule(/^(#{1,6})\s$/, schema.nodes.heading, m => ({ level: m[1].length })),
    wrappingInputRule(/^\s*([-+*])\s$/, schema.nodes.bullet_list),
    wrappingInputRule(/^(\d+)\.\s$/, schema.nodes.ordered_list, m => ({ order: Number(m[1]) })),
    wrappingInputRule(/^>\s$/, schema.nodes.blockquote),
    textblockTypeInputRule(/^\x60\x60\x60$/, schema.nodes.code_block)
  ] }),
  keymap({ "Mod-z": undo, "Shift-Mod-z": redo, "Mod-y": redo, "Mod-b": toggleMark(schema.marks.strong),
    "Mod-i": toggleMark(schema.marks.em), Enter: splitListItem(listItem), "Mod-]": sinkListItem(listItem), "Mod-[": liftListItem(listItem) }),
  keymap(baseKeymap)
];

// Browsers expose textarea values with LF endings. Splice only the user's
// changed range into the original source so surrounding CRLF or mixed endings
// survive a source-mode edit, including a trip through rendered mode.
export function applyTextareaEdit(original: string, value: string): string {
  if (!original.includes("\r")) return value;
  const visible = original.replace(/\r\n?/g, "\n");
  if (visible === value) return original;
  let left = 0;
  let oldEnd = visible.length;
  let newEnd = value.length;
  while (left < oldEnd && left < newEnd && visible[left] === value[left]) left++;
  while (oldEnd > left && newEnd > left && visible[oldEnd-1] === value[newEnd-1]) {
    oldEnd--;
    newEnd--;
  }
  let oldStart = left;
  let sourceEnd = oldEnd;
  let skipped = 0;
  for (const match of original.matchAll(/\r\n/g)) {
    const visibleIndex = match.index! - skipped++;
    if (visibleIndex < left) oldStart++;
    if (visibleIndex < oldEnd) sourceEnd++;
  }
  const newline = original.match(/\r\n|\n|\r/)?.[0] || "\n";
  return original.slice(0,oldStart) + value.slice(left,newEnd).replace(/\n/g,newline) + original.slice(sourceEnd);
}

interface EditingSession { key: string; body: MarkdownBody; current: string; state: EditorState }
let session: EditingSession | undefined;
let view: EditorView | undefined;
export function detachDocumentEditor() { view?.destroy(); view = undefined; }
export function clearDocumentEditor() { detachDocumentEditor(); session = undefined; }
export function currentEditorBody(): string | undefined { return view ? session?.current : undefined; }
export function documentBlockTokens(body: string): Array<{type:string;level:number;nesting:number;map:[number, number] | null;content:string;tag:string}> { return parser.tokenizer.parse(body,{}); }
export function focusBodyList(heading: string): void {
  if (!view) return;
  let afterHeading = false, position = -1;
  view.state.doc.forEach((node,offset) => {
    if (node.type.name === "heading" && node.attrs.level <= 2) afterHeading = node.attrs.level === 2 && node.textContent === heading;
    if (afterHeading && node.type.name === "bullet_list") {
      node.descendants((child,childOffset) => { if (child.isTextblock) position = offset+childOffset+2+child.content.size; });
    }
  });
  view.dispatch(view.state.tr.setSelection(position < 0 ? TextSelection.atEnd(view.state.doc) : TextSelection.create(view.state.doc,position)));
  view.focus();
}
function insertTransferText(editor: EditorView, text: string, position?: number): void {
  if (!text) return;
  const transaction = editor.state.tr;
  if (position !== undefined) transaction.setSelection(TextSelection.near(transaction.doc.resolve(position)));
  if (!text.includes("\n") || transaction.selection.$from.parent.type.spec.code) transaction.insertText(text);
  else transaction.replaceSelection(Slice.maxOpen(parser.parse(text).content));
  editor.dispatch(transaction.scrollIntoView());
}

export function mountDocumentEditor(host: HTMLElement, key: string, body: string, readonly: boolean, onEdit: () => void): void {
  if (!session || session.key !== key || session.current !== body) {
    const markdown = new MarkdownBody(body);
    session = { key, body: markdown, current: body, state: EditorState.create({ doc: markdown.doc, plugins }) };
  }
  const editing = session;
  view = new EditorView({ mount: host }, {
    state: editing.state, editable: () => !readonly,
    attributes: { "aria-label": "Description", role: "textbox", "aria-readonly": String(readonly), "aria-multiline": "true", spellcheck: "true" },
    handleDOMEvents: {
      paste(editor, event) {
        if (readonly || !event.clipboardData) return false;
        // Prefer text and the same safe Markdown parser for all paste sources.
        event.preventDefault();
        insertTransferText(editor,event.clipboardData.getData("text/plain"));
        return true;
      },
      drop(editor,event) {
        if (readonly || editor.dragging || !event.dataTransfer) return false;
        event.preventDefault();
        const position = editor.posAtCoords({left:event.clientX,top:event.clientY})?.pos;
        insertTransferText(editor,event.dataTransfer.getData("text/plain"),position);
        return true;
      }
    },
    dispatchTransaction(transaction) {
      editing.state = editing.state.apply(transaction);
      view?.updateState(editing.state);
      if (transaction.docChanged) { editing.current = editing.body.write(editing.state.doc); onEdit(); }
    }
  });
}
