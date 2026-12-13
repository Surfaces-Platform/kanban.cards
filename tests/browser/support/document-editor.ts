import { expect, type Page } from "@playwright/test";
import { parseCardDocument, updateCardDocument } from "../../../src/card-document";

export async function openCardMenu(page: Page): Promise<void> {
  await page.getByLabel("Card actions", { exact: true }).click();
}

export async function cardAction(page: Page, name: string): Promise<void> {
  const action = page.getByRole("button", { name, exact: true });
  if (!(await action.isVisible())) await openCardMenu(page);
  await action.click();
}

export async function openMarkdownSource(page: Page) {
  const source = page.getByRole("textbox", { name: "Markdown source", exact: true });
  if (!(await source.isVisible())) await cardAction(page, "Edit Markdown source");
  await expect(source).toBeVisible();
  return source;
}

export async function showDocument(page: Page): Promise<void> {
  await page.getByRole("button", { name: "Document", exact: true }).click();
}

export async function editMarkdown(page: Page, changes: Parameters<typeof updateCardDocument>[1]): Promise<void> {
  const source = await openMarkdownSource(page);
  await source.fill(updateCardDocument(await source.inputValue(), changes));
}

export async function readMarkdown(page: Page) {
  const source = await openMarkdownSource(page);
  return parseCardDocument(await source.inputValue());
}
