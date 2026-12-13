import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import vm from "node:vm";

// Exercise the exact resource embedded in both app bundles, without a browser or Node globals.
const realm = vm.createContext({});
vm.runInContext(readFileSync(new URL("CardDocument.js", import.meta.url), "utf8"), realm);
const codec = realm.KanbanDocument;
const displayed = doc => codec.rendering(doc).runs.map(run => run.text).join("");

test("native edits retain Markdown source, reference links, line endings and unknown metadata", () => {
  const source = "---\r\nteam: Release\r\ncustom: [one, two] # keep\r\n---\r\n# Notes\r\n\r\n## Launch\r\n\r\nSee [the guide][guide] and **the notes**.\r\n\r\n[guide]: https://example.com/guide\r\n";
  const rendered = displayed(source);
  assert.match(rendered, /^Notes\nLaunch\nSee the guide and the notes\.$/);
  assert.ok(codec.rendering(source).runs.some(run => run.link && run.text === "the guide"));
  assert.ok(codec.rendering(source).runs.some(run => run.strong && run.text === "the notes"));
  const offset = rendered.indexOf("guide");
  const changed = codec.editing(source, offset, offset+5, "book");
  assert.equal(changed.document, source.replace("[the guide][guide]", "[the book][guide]"));
  const retitled = codec.editing(changed.document, 0, 5, "Release notes");
  assert.equal(retitled.document, changed.document.replace("# Notes", "# Release notes"));
});

test("native selection positions use UTF-16 and preserve neighboring emoji and composed Unicode", () => {
  const source = "# 😀\n\nA👩🏽‍💻B e\u0301";
  const offset = displayed(source).indexOf("B");
  const result = codec.editing(source, offset, offset+1, "Z");
  assert.equal(result.document, source.replace("B","Z"));
  assert.equal(result.caret, offset+1);
});

test("keyboard entry supports titles with spaces, body focus, list continuation and headings", () => {
  let source = codec.legacy({title:"",body:"",priority:null,nextActor:null,nextAction:"",blockedReason:""});
  let pos = 0;
  for (const key of ["A"," ","c","a","r","d","\n","-"," ","O","n","e","\n","T","w","o"]) {
    const changed = codec.editing(source,pos,pos,key);
    source = changed.document; pos = changed.caret;
  }
  assert.equal(codec.values(source).title,"A card");
  assert.equal(displayed(source),"A card\n• One\n• Two");
  assert.match(codec.values(source).body,/^[*+-] One\n[*+-] Two$/);
  const empty = "# Work\n\n";
  let next = codec.editing(empty,5,5,"##");
  next = codec.editing(next.document,next.caret,next.caret," ");
  next = codec.editing(next.document,next.caret,next.caret,"Heading");
  assert.equal(codec.values(next.document).body,"## Heading");
});

test("merging independent device edits preserves an unknown property and explicit state keys", () => {
  const base = "---\nteam: Blue\next: opaque\n---\n# Card\n\nOriginal sentence.";
  const draft = codec.editing(base, displayed(base).indexOf("Original"), displayed(base).indexOf("Original")+8, "Revised").document;
  const saved = codec.updating(base, { team: "Red" });
  const result = codec.merge(base, draft, saved);
  assert.equal(result.conflict,false);
  assert.equal(result.draft,saved.replace("Original","Revised"));
  assert.equal(codec.values(result.draft).team,"Red");
  assert.equal(codec.merge(base, draft, base.replace("Original","Other")).conflict,true);
});

test("the native demo reports production contract findings with source line locations", () => {
  const raw = "# Handoff\n\nNotes";
  assert.equal(codec.findings(raw,"handoff@1",false).length,0);
  const missing = codec.findings(raw,"handoff@1",true);
  assert.deepEqual(Array.from(missing, f => f.field), ["next_action","acceptance_checks"]);
  assert.ok(missing.every(f => f.line >= 1));
  const ready = codec.updating(raw,{ nextAction:"Review", body:"## Acceptance checks\n\n- Passes" });
  assert.equal(codec.findings(ready,"handoff@1",true).length,0);
  const malformed = "---\nteam: Blue";
  assert.equal(codec.rendering(malformed).raw,true);
  assert.equal(displayed(malformed), malformed);
  assert.equal(codec.findings(malformed,"basic@1",false)[0].field,"frontmatter");
});

test("a Return in the title keeps the old body as its own paragraph, and an empty source permits body-first edits", () => {
  const source = "---\r\nteam: QA\r\n---\r\n# Two parts\r\n\r\nOriginal **body**.";
  const split = codec.editing(source, 4, 4, "\n");
  assert.equal(split.document, source.replace("# Two parts", "# Two \r\n\r\nparts"));
  assert.equal(split.caret,5);
  assert.equal(codec.editing("", 1, 1, "First body").document,"# \n\nFirst body");
});

test("a native selection can remove a rule and paste a Markdown list without affecting the header", () => {
  const source = "---\ncustom: yes\n---\n# T\n\n---\n\nText";
  let edit = codec.editing(source,2,3,"");
  assert.equal(displayed(edit.document),"T\nText");
  const simple = "# T\n\n";
  edit = codec.editing(simple,2,2,"- **First**\n- Second");
  assert.equal(displayed(edit.document),"T\n• First\n• Second");
  assert.ok(codec.rendering(edit.document).runs.some(run => run.strong && run.text === "First"));
});

test("native selected-text formatting toggles a mark and preserves frontmatter and other paragraphs", () => {
  const source = "---\ncustom: keep\n---\n# Name\n\nFormat these words\n\n[reference]: /docs\n";
  const at = displayed(source).indexOf("these");
  const bold = codec.formatting(source, at, at + 5, "strong");
  assert.equal(bold, source.replace("these", "**these**"));
  assert.equal(codec.formatting(bold, at, at + 5, "strong"),source);
  assert.equal(codec.formatting(source, 0, 2, "em"),source);
});

test("each native key preserves the exact title, Return, and every space between words", () => {
  const session = "typing";
  const visible = source => codec.rendering(source, session).runs.map(run => run.text).join("");
  let source = "# ", caret = 0;
  function type(key) {
    const next = codec.editing(source, caret, caret, key, session);
    source = next.document;
    caret = next.caret;
  }
  for (const key of "Finish this Card") type(key);
  assert.equal(source, "# Finish this Card");
  assert.equal(visible(source), "Finish this Card\n");
  type("\n");
  assert.equal(caret, "Finish this Card\n".length);
  let body = "";
  for (const key of "Writing worth  keeping. ") {
    type(key);
    body += key;
    assert.equal(source, "# Finish this Card\n\n" + body);
    assert.equal(visible(source), "Finish this Card\n" + body);
    assert.equal(caret, visible(source).length);
  }
  type("\n");
  for (const key of "Next line") type(key);
  assert.equal(source, "# Finish this Card\n\nWriting worth  keeping. \n\nNext line");
  assert.equal(visible(source), "Finish this Card\nWriting worth  keeping. \nNext line");
  codec.endSession(session);
});

test("interleaved and reopened native editors retain pending spaces and verbatim existing Markdown", () => {
  const base = '---\r\nteam: QA\r\nx: [1, 2] # keep\r\n---\r\n# Notes\r\n\r\nHard  \r\nbreak with [notes][n].\r\n\r\n- Final word\r\n\r\n[n]: /docs\r\n';
  const view = (source, session) => codec.rendering(source, session).runs.map(r => r.text).join("");
  const hardBreak = view(base, "hard-break").indexOf("break");
  const pastBreak = codec.editing(base, hardBreak, hardBreak + "break".length, "return", "hard-break");
  assert.equal(pastBreak.document, base.replace("break with", "return with"));
  codec.endSession("hard-break");
  const caret = view(base, "a").indexOf("Final word") + "Final word".length;
  let first = codec.editing(base, caret, caret, " ", "a");
  assert.equal(first.document, base.replace("Final word", "Final word "));
  const other = codec.editing("# Other\n\nUnrelated", 5, 5, " title", "b");
  assert.equal(view(other.document, "b"), "Other title\nUnrelated");
  let next = codec.editing(first.document, first.caret, first.caret, "new", "a");
  assert.equal(next.document, base.replace("Final word", "Final word new"));
  codec.endSession("a");
  const reopened = view(first.document, "a");
  assert.match(reopened, /Final word $/);
  next = codec.editing(first.document, reopened.length, reopened.length, "week", "a");
  assert.equal(next.document, base.replace("Final word", "Final word week"));
  codec.endSession("a");
  codec.endSession("b");
});
