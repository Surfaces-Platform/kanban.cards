/// <reference lib="dom" />
import test from "node:test";
import assert from "node:assert/strict";
import { EditorState, TextSelection } from "prosemirror-state";
import { MarkdownBody } from "../src/client/document-editor";
import { mergeDocument } from "../src/client/document-merge";
import { documentFromLegacy, parseCardDocument, updateCardDocument } from "../src/card-document";

test("rendered edits retain untouched Markdown blocks, definitions, spacing, and code fences", () => {
  const source = "First paragraph\r\n\r\n[link]: https://example.com/a\r\n\r\n___\r\n\r\n~~~js\r\n  const answer = 42;  \r\n~~~\r\n\r\nFinal paragraph  \r\n";
  const body = new MarkdownBody(source);
  assert.equal(body.write(body.doc),source);
  const editor = EditorState.create({doc:body.doc});
  const first = editor.tr.insertText(" changed",1+"First paragraph".length);
  const second = first.insertText(" edited",first.doc.content.size-1);
  assert.equal(body.write(second.doc),source.replace("First paragraph","First paragraph changed").replace("Final paragraph","Final paragraph edited"));
});

test("editing a paragraph with named references preserves its original Markdown spelling", () => {
  const source = "[named]: https://example.com\n\nUse [this link][named] when checking.\n";
  const body = new MarkdownBody(source);
  const editor = EditorState.create({doc:body.doc});
  const edit = editor.tr.insertText(" again",body.doc.content.size-2);
  assert.equal(body.write(edit.doc),source.replace("checking.","checking again."));
});

test("new paragraphs and empty documents accept keyboard edits without losing the surrounding structure", () => {
  const empty = new MarkdownBody("");
  const state = EditorState.create({doc:empty.doc});
  assert.equal(empty.write(state.tr.insertText("Hello").doc),"Hello");
  const body = new MarkdownBody("Paragraph\n\n- item one\n- item two\n");
  const split = EditorState.create({doc:body.doc}).tr.split(1+"Paragraph".length);
  split.setSelection(TextSelection.create(split.doc,1+"Paragraph".length+2)).insertText("Extra");
  assert.equal(body.write(split.doc),"Paragraph\n\nExtra\n\n- item one\n- item two\n");
});

test("both choices for overlapping Markdown edits preserve independent concurrent document changes", () => {
  const base = documentFromLegacy({title:"Release notes",body:"Opening paragraph\n\nOriginal ending",nextActor:"human",nextAction:"Review details",priority:"High",blockedReason:"Waiting for info"});
  const draft = updateCardDocument(base,{nextAction:"Draft action",body:"Updated paragraph\n\nOriginal ending"});
  const latest = updateCardDocument(base,{nextActor:"agent",nextAction:"Stored action",priority:"Medium",blocker:"Stored blocker",body:"Opening paragraph\n\nRevised ending"});
  const merged = mergeDocument(base,draft,latest);
  assert.equal(merged.conflict,true);
  for (const [text,action] of [[merged.draft,"Draft action"],[merged.saved,"Stored action"]] as const) {
    const doc = parseCardDocument(text);
    assert.equal(doc.nextActor,"agent");
    assert.equal(doc.priority,"Medium");
    assert.equal(doc.blocker,"Stored blocker");
    assert.equal(doc.nextAction,action);
    assert.equal(doc.body,"Updated paragraph\n\nRevised ending");
  }
});

test("a new metadata header and an independently edited paragraph merge", () => {
  const base = "# Confirm build\n\nOriginal paragraph.";
  const draft = updateCardDocument(base,{body:"Edited paragraph."});
  const latest = updateCardDocument(base,{nextAction:"Review reports",team:"Build"});
  const result = mergeDocument(base,draft,latest);
  assert.equal(result.conflict,false);
  assert.equal(result.draft,updateCardDocument(latest,{body:"Edited paragraph."}));
});

test("successive edits in a rendered quotation preserve its references and the document envelope byte-for-byte", () => {
  const source = [
    "---", "team: 'Release' # keep the quotes", "misc: [a, b]", "---", "# Prepare the release", "",
    "Checks", "======", "",
    ">   Draft [instructions][guide] and ![screenshot][shot].  ",
    ">   Before we ship.", "",
    "[guide]: https://example.com/guide \"Release guide\"", "[shot]: ./screen.png", "",
    "    code with trailing spaces  ", ""
  ].join("\r\n");
  const page = parseCardDocument(source);
  const body = new MarkdownBody(page.body);
  const transaction = EditorState.create({ doc: body.doc }).tr;
  for (const [oldText, newText] of [["Draft", "Revise"], ["ship", "publish"]]) {
    let position = -1;
    transaction.doc.descendants((node, start) => {
      if (node.isText && node.text?.includes(oldText)) position = start + node.text.indexOf(oldText);
    });
    assert.ok(position >= 0);
    transaction.insertText(newText, position, position + oldText.length);
  }
  const result = updateCardDocument(source, { body: body.write(transaction.doc) });
  assert.equal(result, source.replace("Draft", "Revise").replace("ship.", "publish."));
});

test("the first rendered paragraph after a reference-only body leaves the hidden definition intact", () => {
  for (const source of ["[guide]: ./guide", "[guide]: ./guide\r\n"]) {
    const body = new MarkdownBody(source);
    const edited = EditorState.create({ doc: body.doc }).tr.insertText("Read the guide.");
    const result = body.write(edited.doc);
    assert.equal(result, (source.endsWith("\n") ? source : source + "\n") + "Read the guide.");
    assert.equal(new MarkdownBody(result).doc.textContent, "Read the guide.");
  }
});

test("inserting a rendered paragraph between CRLF blocks preserves document line endings", () => {
  const body = new MarkdownBody("First\r\n\r\n## Second ##\r\n");
  const transaction = EditorState.create({ doc: body.doc }).tr.split(6);
  transaction.setSelection(TextSelection.create(transaction.doc, 8)).insertText("Middle");
  assert.equal(body.write(transaction.doc), "First\r\n\r\nMiddle\r\n\r\n## Second ##\r\n");
});

test("both source conflict choices keep independent CRLF frontmatter and reference-definition edits", () => {
  const source = [
    "---", "team: 'Release'  # preserve", "next_action: Review", "---", "# Release", "",
    "Read [the guide][docs].", "", "## Acceptance checks", "", "- Review the links.", "", "[docs]: /old", ""
  ].join("\r\n");
  const draft = source.replace("Review the links.", "Check new links.").replace("Read [", "See [");
  const saved = source.replace("Review the links.", "Verify current links.").replace("/old", "/new").replace("next_action: Review", "next_action: Approve");
  const result = mergeDocument(source, draft, saved);
  assert.equal(result.conflict, true);
  assert.equal(result.draft, draft.replace("/old", "/new").replace("next_action: Review", "next_action: Approve"));
  assert.equal(result.saved, saved.replace("Read [", "See ["));
});

test("three independent sentence edits merge even when the Markdown paragraph is on a single source line", () => {
  const base = "# Title\r\n\r\nOpening sentence. Middle sentence. Closing sentence.\r\n";
  const draft = base.replace("Opening", "Revised opening").replace("Closing", "Updated closing");
  const saved = base.replace("Middle", "Rewritten middle");
  const merged = mergeDocument(base, draft, saved);
  assert.equal(merged.conflict, false);
  assert.equal(merged.draft, draft.replace("Middle", "Rewritten middle"));
});

test("competing changes to a single next action ask the writer to choose a complete value", () => {
  const base = "---\nnext_action: Check the screenshots\n---\n# Review\n\nRead this.";
  const draft = base.replace("Check", "Publish");
  const saved = base.replace("screenshots", "private attachment");
  const merged = mergeDocument(base, draft, saved);
  assert.equal(merged.conflict, true);
  assert.equal(merged.draft, draft);
  assert.equal(merged.saved, saved);
});

test("splitting a rendered paragraph retains named links on both sides of the cursor", () => {
  const source = "Read [it][guide] then tell [them][guide].\r\n\r\n[guide]: /docs \"Manual\"\r\n";
  const body = new MarkdownBody(source);
  const split = EditorState.create({ doc: body.doc }).tr.split(1 + "Read it then ".length);
  assert.equal(body.write(split.doc), source.replace("then tell", "then \r\n\r\ntell"));
});

test("choosing either conflicting title retains a first-ever metadata header added by a concurrent writer", () => {
  const base = "# Autosave on desktop\n\nStored desktop body";
  const draft = updateCardDocument(base, { title: "My choice after a race" });
  const saved = updateCardDocument(base, { title: "External racing title", nextAction: "Independent external action" });
  const result = mergeDocument(base, draft, saved);
  assert.equal(result.conflict, true);
  assert.equal(result.draft, updateCardDocument(saved, { title: "My choice after a race" }));
  assert.equal(result.saved, saved);
});

test("pasting a blockquote with a hard line break retains exactly one level of quotation", () => {
  const source = "> First line.  \n> Second line.";
  const body = new MarkdownBody("");
  const quoted = new MarkdownBody(source).doc.firstChild!;
  const pastedQuote = quoted.type.create(null, quoted.content);
  const pasted = EditorState.create({ doc: body.doc }).tr.replaceWith(0, body.doc.content.size, pastedQuote);
  const saved = body.write(pasted.doc);
  assert.equal(saved, "> First line.\\\n> Second line.");
  assert.deepEqual(new MarkdownBody(saved).doc.toJSON(), new MarkdownBody(source).doc.toJSON());
});
