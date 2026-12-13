import MarkdownIt from "markdown-it";
import { CardDocumentError, documentLine, parseCardDocument, type DocumentFinding } from "./card-document";
import type { Card, Project } from "./types";

export type ContractId = "basic@1" | "handoff@1";
type Requirement =
  | { ruleId: string; kind: "text"; field: "next_action"; message: string }
  | { ruleId: string; kind: "section-list"; field: "acceptance_checks"; heading: string; message: string };

export const cardContracts: ReadonlyArray<{ id: ContractId; rules: Requirement[] }> = [
  { id: "basic@1", rules: [] },
  { id: "handoff@1", rules: [
    { ruleId: "handoff.next-action", kind: "text", field: "next_action", message: "Add a next action to the Markdown header." },
    { ruleId: "handoff.acceptance-checks", kind: "section-list", field: "acceptance_checks", heading: "Acceptance checks", message: "Add a list item under Acceptance checks." }
  ] }
];
const markdown = new MarkdownIt("commonmark");
export function contractId(value: unknown): ContractId {
  if (value === "basic@1" || value === "handoff@1") return value;
  throw Object.assign(new Error("Choose a supported Card contract."), { status: 400 });
}

export function validateReviewBinding(project: Pick<Project, "columns" | "cards" | "reviewColumnId" | "defaultContractId">, requested?: ContractId): void {
  if (project.reviewColumnId && !project.columns.some(column => column.id === project.reviewColumnId)) {
    throw Object.assign(new Error("Review column must be a column in this project."), { status: 400 });
  }
  if (!project.reviewColumnId && (requested === "handoff@1" || project.defaultContractId === "handoff@1" || project.cards.some(card => card.contractId === "handoff@1"))) {
    throw Object.assign(new Error("Set the project's reviewColumnId before using a handoff contract."), { status: 400 });
  }
}

export function validateCardAtColumn(project: Project, card: Card): void {
  if (!card.document || card.columnId !== project.reviewColumnId) return;
  const rules = cardContracts.find(contract => contract.id === card.contractId)?.rules || [];
  if (!rules.length) return;
  const source = card.document;
  const doc = parseCardDocument(source);
  const bodyLine = documentLine(source, doc.bodyStart);
  const tokens = markdown.parse(doc.body, {});
  const findings: DocumentFinding[] = [];
  for (const rule of rules) {
    if (rule.kind === "text") {
      if (!doc.nextAction) findings.push({ ruleId: rule.ruleId, field: rule.field, line: doc.frontmatter ? 2 : 1, message: rule.message });
      continue;
    }
    const heading = tokens.findIndex((token, i) => token.type === "heading_open" && token.tag === "h2" && token.level === 0 && tokens[i + 1]?.content.trim() === rule.heading);
    let valid = false;
    for (let i = heading + 3; heading !== -1 && i < tokens.length; i++) {
      const token = tokens[i];
      if (token.level === 0 && token.type === "heading_open" && (token.tag === "h1" || token.tag === "h2")) break;
      if (token.type === "list_item_open" && token.level === 1) {
        for (let j = i + 1; j < tokens.length && tokens[j].type !== "list_item_close"; j++) {
          if (tokens[j].type === "inline" && tokens[j].content.trim()) { valid = true; break; }
        }
      }
      if (valid) break;
    }
    if (!valid) {
      const line = heading < 0 ? documentLine(source, source.length) : bodyLine + (tokens[heading].map?.[0] ?? 0);
      findings.push({ ruleId: rule.ruleId, field: rule.field, line, message: rule.message });
    }
  }
  if (findings.length) throw new CardDocumentError(findings);
}
