import assert from "node:assert/strict";
import test from "node:test";
import { documentFromLegacy, parseCardDocument, updateCardDocument } from "../src/card-document";

test("legacy title and body round-trip independently, even when the body resembles metadata", () => {
  for (const title of ["A title", "# **Quoted** &amp; &#10;\nsecond line\rline", "---"]) {
    for (const body of ["", "\n\n", "  indented\r\n  hard break  \n", "---\nteam: unexpected\n---\n# Old heading"]) {
      const source = documentFromLegacy({ title, body, nextAction: "", blockedReason: "", nextActor: null, priority: null });
      const result = parseCardDocument(source);
      assert.equal(result.title, title);
      assert.equal(result.body, body);
      assert.equal(result.team, "");
      assert.equal(updateCardDocument(source, { title, body }), source);
    }
  }
});

test("source edits preserve YAML comments, unknown structures, blank lines, and Markdown after the touched field", () => {
  const source = "---\r\n# preserve this\r\ncustom:\r\n  color: blue\r\nnext_action: # later\r\n---\r\n# Original\r\n\r\n    untouched  \r\n";
  const edited = updateCardDocument(source, { nextAction: "Check: one\ntwo", title: "New" });
  const result = parseCardDocument(edited);
  assert.equal(result.nextAction, "Check: one\ntwo");
  assert.equal(result.body, "    untouched  \r\n");
  assert.equal(edited, source.replace("next_action: # later", 'next_action: "Check: one\\ntwo" # later').replace("# Original", "# New"));
  assert.equal(parseCardDocument(updateCardDocument("---\n{custom: yes}\n---\n# A", { team: "Studio" })).team, "Studio");
  assert.equal(parseCardDocument(updateCardDocument("# A\nbody", { body: "\n\nNew\n" })).body, "\n\nNew\n");
  const empty = updateCardDocument("", { title: "Blank draft", team: "Studio", body: "Body" });
  assert.equal(parseCardDocument(empty).body, "Body");
  assert.equal(parseCardDocument(empty).team, "Studio");
});

test("source validation returns actionable locations and keeps workflow-like source descriptive", () => {
  for (const source of ["---\nteam: one\nteam: two\n---\n# A", "---\npriority: Critical\n---\n# A", "---\nteam: [one, two]\n---\n# A", "# "]) {
    assert.throws(() => parseCardDocument(source), (error: any) => error.status === 422 && Boolean(error.findings[0].ruleId) && error.findings[0].line >= 1);
  }
  const source = "---\nstatus: Done\nblocked: true\n---\n# A";
  assert.equal(updateCardDocument(source, {}), source);
  assert.equal(parseCardDocument(source).blocker, "");
});
