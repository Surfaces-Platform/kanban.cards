import { documentFromLegacy, parseCardDocument, updateCardDocument, type CardDocumentValues } from "./card-document";
import { contractId, type ContractId } from "./card-contracts";
import type { Card, Project } from "./types";

export type LegacyCardContent = Pick<Card, "title" | "body" | "nextActor" | "nextAction" | "priority" | "blockedReason">;
export const legacyContentKeys = ["title", "body", "nextActor", "nextAction", "priority", "blockedReason"] as const;

export function documentFields(document: string, id: ContractId, blocked: boolean) {
  const { title, body, team, nextActor, nextAction, priority, blocker } = parseCardDocument(document);
  return {
    document, contractId: id, blocked, title, body, team, nextActor, nextAction, priority,
    blockedReason: blocked ? blocker || "Blocked" : ""
  };
}

export function publicCard(card: Card) {
  if (card.document !== undefined) return card;
  // Produce the source for legacy reads without rewriting the stored card or
  // changing its revision. A document-specific mutation opts it into storage.
  return { ...card, document: documentFromLegacy(card), contractId: "basic@1" as const, team: "", blocked: Boolean(card.blockedReason) };
}

export function publicProject(project: Project) {
  return { ...project, defaultContractId: project.defaultContractId ?? "basic@1", reviewColumnId: project.reviewColumnId ?? null, cards: project.cards.map(publicCard) };
}

export function applyLegacyChanges(card: Card, changes: Partial<LegacyCardContent>): void {
  if (card.document === undefined) {
    Object.assign(card, changes);
    return;
  }
  const patch: Partial<CardDocumentValues> = {};
  for (const field of ["title", "body", "priority", "nextActor", "nextAction"] as const) {
    if (changes[field] !== undefined && changes[field] !== card[field]) Object.assign(patch, { [field]: changes[field] });
  }
  let blocked = Boolean(card.blocked);
  if (changes.blockedReason !== undefined && changes.blockedReason !== card.blockedReason) {
    blocked = Boolean(changes.blockedReason);
    if (blocked) patch.blocker = changes.blockedReason;
  }
  Object.assign(card, documentFields(updateCardDocument(card.document, patch), contractId(card.contractId), blocked));
}
