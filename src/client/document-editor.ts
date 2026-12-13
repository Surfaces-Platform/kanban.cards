import { Schema, Slice, type Node as RichNode } from "prosemirror-model";
import { EditorState, TextSelection } from "prosemirror-state";
import { EditorView } from "prosemirror-view";
import { MarkdownParser, defaultMarkdownParser, defaultMarkdownSerializer, schema as commonmark } from "prosemirror-markdown";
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
function serialize(node: RichNode): string {
  return defaultMarkdownSerializer.serialize(schema.topNodeType.create(null, node));
}

interface Block { node: RichNode; before: string; raw: string }
export class MarkdownBody {
  readonly doc: RichNode;
  private readonly blocks: Block[] = [];
  private readonly end: string;
  constructor(readonly source: string) {
    const doc = parser.parse(source);
    const lines = [0];
    for (const m of source.matchAll(/\r\n|\n|\r/g)) lines.push(m.index! + m[0].length);
    const spans = documentBlockTokens(source).filter(t => t.level === 0 && t.nesting >= 0 && t.map);
    const children: RichNode[] = [];
    let priorEnd = 0;
    doc.forEach((node, _offset, index) => {
      const map = spans[index]?.map;
      const start = map ? lines[map[0]] ?? source.length : source.length;
      let end = map ? lines[map[1]] ?? source.length : source.length;
      // Keep trailing line separators in the gap, including for fenced code.
      while (end > start && /[\r\n]/.test(source[end - 1])) end--;
      const tagged = node.type.create({ ...node.attrs, sourceIndex: index }, node.content, node.marks);
      this.blocks.push({ node: tagged, before: source.slice(priorEnd, start), raw: source.slice(start, end) });
      children.push(tagged);
      priorEnd = end;
    });
    this.doc = doc.type.create(null, children);
    this.end = source.slice(priorEnd);
  }

  write(doc: RichNode): string {
    if (this.doc.eq(doc)) return this.source;
    let out = "", previous = -1;
    doc.forEach((node, _offset, index) => {
      const original = node.attrs.sourceIndex;
      const block = typeof original === "number" && original > previous ? this.blocks[original] : undefined;
      // Recover definitions or unfamiliar source in gaps after deleted blocks.
      if (block) {
        for (let i = previous + 1; i < original; i++) if (this.blocks[i].before.trim()) out += this.blocks[i].before;
        const gap = block.before;
        out += index && !gap ? "\n\n" : gap;
        previous = original;
      } else if (index) out += "\n\n";
      out += block && node.eq(block.node) ? block.raw : block ? editBlock(block, node) : serialize(node);
    });
    for (let i = previous + 1; i < this.blocks.length; i++) if (this.blocks[i].before.trim()) out += this.blocks[i].before;
    return out + this.end;
  }
}

function editBlock(block: Block, node: RichNode): string {
  const oldText = serialize(block.node), newText = serialize(node);
  if (block.raw === oldText) return newText;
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
    const candidate = block.raw.slice(0, at) + before + newText.slice(left,newText.length-right) + after + block.raw.slice(at+needle.length);
    const parsed = parser.parse(candidate);
    if (parsed.childCount === 1 && serialize(parsed.firstChild!) === newText) return candidate;
  }
  return newText;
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
export function mountDocumentEditor(host: HTMLElement, key: string, body: string, readonly: boolean, onEdit: () => void): void {
  if (!session || session.key !== key || session.current !== body) {
    const markdown = new MarkdownBody(body);
    session = { key, body: markdown, current: body, state: EditorState.create({ doc: markdown.doc, plugins }) };
  }
  const editing = session;
  view = new EditorView({ mount: host }, {
    state: editing.state, editable: () => !readonly,
    attributes: { "aria-label": "Description", role: "textbox", "aria-multiline": "true", spellcheck: "true" },
    handleDOMEvents: {
      paste(editor, event) {
        if (readonly || !event.clipboardData) return false;
        // Prefer text and the same safe Markdown parser for all paste sources.
        event.preventDefault();
        const text = event.clipboardData.getData("text/plain");
        if (!text) return true;
        if (!text.includes("\n") || editor.state.selection.$from.parent.type.spec.code) {
          editor.dispatch(editor.state.tr.insertText(text).scrollIntoView());
        } else {
          editor.dispatch(editor.state.tr.replaceSelection(Slice.maxOpen(parser.parse(text).content)).scrollIntoView());
        }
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
