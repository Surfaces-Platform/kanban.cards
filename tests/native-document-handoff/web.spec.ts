import { test, expect } from "@playwright/test";
import path from "node:path";
import { readFile } from "node:fs/promises";
import { signInToWorkspace, startBrowserHarness } from "../browser/support/context-dock-harness";
import { openMarkdownSource } from "../browser/support/document-editor";

test("web reopens the card saved on iPhone and Mac in its original column on the Release team board", async ({ page }) => {
  const file = path.resolve(".local/native-document-handoff/workspace.json");
  const state = JSON.parse(await readFile(file, "utf8"));
  const project = state.projects[0];
  const card = project.cards[0];
  expect(card).toMatchObject({ title: "Native handoff", columnId: "next", team: "Release", version: 3, blocked: false });
  const initial = ["---", "team: Release", 'fixture_note: "keep exactly"', "---", "# Native handoff",
    "", "Edited on iPhone.", "", "- Preserve *this item*.", ""].join("\r\n");
  expect(card.document).toBe(initial);
  const harness = await startBrowserHarness({ savedWorkspace: file });
  try {
    await signInToWorkspace(page, harness);
    await page.getByRole("button", { name: "Actions", exact: true }).click();
    await page.getByRole("button", { name: "Team boards", exact: true }).click();
    await page.getByRole("link", { name: "Release", exact: true }).click();
    const next = page.getByRole("region", { name: project.name, exact: true }).getByRole("region", { name: "Next", exact: true });
    await next.getByRole("link", { name: card.title, exact: true }).click();
    await expect(page).toHaveURL(harness.baseUrl + `/projects/${project.id}/cards/${card.id}`);
    await expect(page.getByRole("button", { name: "Move from Next", exact: true })).toBeVisible();
    await expect(page.getByLabel("Description", { exact: true })).toContainText("Edited on iPhone.");
    await expect(await openMarkdownSource(page)).toHaveValue(initial.replaceAll("\r\n", "\n"));
  } finally { await harness.stop(); }
});
