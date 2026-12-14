/// <reference lib="dom" />

import { expect, test, type Locator } from "@playwright/test";

import {
  assertChromiumInstalled,
  authenticate,
  cardButton,
  expectNoHorizontalOverflow,
  expectNoUnexpectedBrowserErrors,
  monitorBrowserErrors,
  openCard,
  readSeededProject,
  seedBrowserWorkspace,
  signInToWorkspace,
  startBrowserHarness,
  updateSeededCard,
  type BrowserHarness,
  type SeededWorkspace
} from "./support/context-dock-harness";

import { cardAction, editMarkdown, showDocument, openCardMenu, openMarkdownSource } from "./support/document-editor";
let harness: BrowserHarness;
let seed: SeededWorkspace;

async function expectNoOverlap(toast: Locator, control: Locator, context: string): Promise<void> {
  const [toastBox, controlBox] = await Promise.all([toast.boundingBox(), control.boundingBox()]);
  expect(toastBox, `${context}: visible toast geometry`).not.toBeNull();
  expect(controlBox, `${context}: visible control geometry`).not.toBeNull();
  const overlaps = toastBox!.x < controlBox!.x + controlBox!.width
    && toastBox!.x + toastBox!.width > controlBox!.x
    && toastBox!.y < controlBox!.y + controlBox!.height
    && toastBox!.y + toastBox!.height > controlBox!.y;
  expect(overlaps, `${context}: toast must not cover ${await control.getAttribute("aria-label") || await control.textContent()}`).toBe(false);
}

test.beforeAll(async () => {
  await assertChromiumInstalled();
  harness = await startBrowserHarness();
  try {
    seed = await seedBrowserWorkspace(harness);
  } catch (error) {
    await harness.stop();
    throw error;
  }
});

test.afterAll(async () => {
  await harness?.stop();
});

test("desktop opens an adjacent Card inspector, saves explicitly, and restores source focus", async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 1000 });
  const errors = monitorBrowserErrors(page);
  await authenticate(page, harness);

  const board = page.locator(".board-pane");
  const inspector = page.getByRole("complementary");
  await expect(board).toBeVisible();
  await expect(inspector).toHaveCount(0);
  await expect(page.locator("dialog, [role='dialog']")).toHaveCount(0);

  const source = cardButton(page, seed.cards.desktopDraft.title);
  await source.click();
  await expect(page.getByLabel("Title", { exact: true })).toBeFocused();
  await expect(inspector).toBeVisible();
  await expect(board).toBeVisible();
  const [boardBox, inspectorBox] = await Promise.all([board.boundingBox(), inspector.boundingBox()]);
  expect(boardBox).not.toBeNull();
  expect(inspectorBox).not.toBeNull();
  expect(inspectorBox!.x).toBeGreaterThan(boardBox!.x);
  expect(inspectorBox!.x).toBeGreaterThanOrEqual(boardBox!.x + boardBox!.width - 1);

  await page.setViewportSize({ width: 1024, height: 800 });
  const [compactBoardBox, compactInspectorBox] = await Promise.all([board.boundingBox(), inspector.boundingBox()]);
  expect(compactBoardBox).not.toBeNull();
  expect(compactInspectorBox).not.toBeNull();
  expect(compactBoardBox!.x + compactBoardBox!.width).toBeLessThanOrEqual(compactInspectorBox!.x + 1);
  await expect(page.getByRole("button", { name: "Open account panel" })).toBeHidden();

  await page.setViewportSize({ width: 800, height: 900 });
  const tabletInspectorBox = await inspector.boundingBox();
  expect(tabletInspectorBox).not.toBeNull();
  expect(tabletInspectorBox!.x).toBe(0);
  expect(tabletInspectorBox!.width).toBe(800);
  await expect(board).toBeHidden();
  await expect(page.getByLabel("Active Project")).toBeHidden();
  await page.setViewportSize({ width: 1440, height: 1000 });

  const savedBody = "Stored desktop body — explicit browser save";
  await page.getByLabel("Description", { exact: true }).fill(savedBody);
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await cardAction(page, "Activity");
  await expect(page.getByRole("region", { name: "Card activity" })).toBeVisible();
  await expect.poll(async () => {
    const stored = await readSeededProject(harness, seed.projectId);
    return stored.cards.find((card) => card.id === seed.cards.desktopDraft.id)?.body;
  }).toBe(savedBody);
  await showDocument(page);
  await page.getByRole("button", { name: "Close Card and return to Next" }).click();
  await expect(cardButton(page, seed.cards.desktopDraft.title)).toBeFocused();

  await cardButton(page, seed.cards.desktopDraft.title).click();
  await expect(page.getByLabel("Description", { exact: true })).toHaveText(savedBody);
  await page.getByRole("button", { name: "Close Card and return to Next" }).click();
  await expect(cardButton(page, seed.cards.desktopDraft.title)).toBeFocused();

  await openCard(page, seed.overflowTitle);
  await expect(page.getByLabel("Title", { exact: true })).toHaveValue(seed.overflowTitle);
  await expectNoHorizontalOverflow(page, "1440px desktop Card inspector");
  await page.getByRole("button", { name: "Close Card and return to Next" }).click();
  await expect(cardButton(page, seed.overflowTitle)).toBeFocused();
  expectNoUnexpectedBrowserErrors(errors);
});

test("Rendered editing preserves unseen Markdown through Create, explicit Save, Activity, and reopening", async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 1000 });
  const errors = monitorBrowserErrors(page);
  await authenticate(page, harness);
  const title = "Markdown lifecycle proof";
  const raw = [
    "---", "# retain this comment", "team: Studio", "extension: [one, two]", "---",
    "# " + title, "", "    indented code", "", "## Lifecycle", "", "Edit this paragraph", "",
    "Line with hard break  ", "Next line", "", "[definition]: https://example.com", ""
  ].join("\n");
  const writes: Array<{ method: string; body: Record<string, unknown> }> = [];
  page.on("request", request => {
    if (new URL(request.url()).pathname.startsWith(`/api/projects/${seed.projectId}/cards`) && ["POST","PATCH"].includes(request.method())) {
      writes.push({method:request.method(), body:request.postDataJSON()});
    }
  });
  await page.getByRole("button", { name: "Actions", exact: true }).click();
  await page.getByRole("button", { name: "New Card", exact: true }).click();
  const body = page.getByRole("textbox", {name:"Description"});
  await expect(body).toHaveAttribute("contenteditable","true");
  await expect(page.getByLabel("Markdown source")).toHaveCount(0);
  await (await openMarkdownSource(page)).fill(raw);
  await showDocument(page);
  await expect(body.getByRole("heading", {name:"Lifecycle"})).toBeVisible();
  await expect(page.getByRole("complementary")).not.toContainText("extension: [one, two]");
  await page.getByRole("complementary").getByRole("button", { name: "Create Card", exact: true }).click();
  await expect(page.getByText("Card created", {exact:true})).toBeVisible();
  expect(writes).toEqual([{method:"POST",body:{document:raw,columnId:"next"}}]);
  const paragraph = body.getByText("Edit this paragraph",{exact:true});
  await paragraph.click();
  await page.keyboard.press("End");
  await page.keyboard.type(" in place");
  await page.keyboard.press("Control+z");
  await expect(paragraph).toBeVisible();
  await page.keyboard.press("Control+Shift+z");
  await expect(body.getByText("Edit this paragraph in place",{exact:true})).toBeVisible();
  const edited = raw.replace("Edit this paragraph","Edit this paragraph in place");
  await cardAction(page,"Activity");
  await showDocument(page);
  expect(writes).toHaveLength(1);
  expect(await (await openMarkdownSource(page)).inputValue()).toBe(edited);
  await showDocument(page);
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await expect(page.getByText("Card updated", {exact:true})).toBeVisible();
  expect(writes[1]).toEqual({method:"PATCH",body:{document:edited}});
  expect(writes).toHaveLength(2);
  const stored = await readSeededProject(harness,seed.projectId);
  expect(stored.cards.find(card => card.title === title)?.document).toBe(edited);
  await page.getByRole("button", { name: /Close Card/ }).click();
  await openCard(page,title);
  await expect(body.getByRole("heading", {name:"Lifecycle"})).toBeVisible();
  await expect(page.getByRole("textbox", {name:"Title"})).toBeFocused();
  await page.keyboard.press("Tab");
  await expect(body).toBeFocused();
  await page.keyboard.press("Control+End");
  await page.keyboard.press("Enter");
  await body.evaluate(element => {
    const clipboard = new DataTransfer();
    clipboard.setData("text/plain","- First pasted item\n- Second pasted item");
    element.dispatchEvent(new ClipboardEvent("paste", {clipboardData:clipboard,bubbles:true,cancelable:true}));
  });
  await expect(body.locator("ul li")).toHaveText(["First pasted item","Second pasted item"]);
  await page.keyboard.press("Control+z");
  await expect(body.locator("ul li")).toHaveCount(0);
  expect(writes).toHaveLength(2);
  expectNoUnexpectedBrowserErrors(errors);
});

test("retained drafts leave Card-local recovery cues instead of a workspace banner", async ({ page }) => {
  const title = "Retained draft confirmation proof";
  const storedSource = "Stored source remains authoritative.";
  await postHarnessResource(
    harness,
    `/projects/${seed.projectId}/cards`,
    { title, body: storedSource, columnId: "next" },
    "browser:retained-draft-confirmation"
  );
  const errors = monitorBrowserErrors(page);
  await page.setViewportSize({ width: 1440, height: 1000 });
  await authenticate(page, harness);
  await page.clock.install();

  await openCard(page, title);
  const draftSource = "Unsaved source returns when this Card reopens.";
  const description = page.getByLabel("Description", { exact: true });
  const closeCard = page.getByRole("button", { name: "Close Card and return to Next" });
  await description.fill(draftSource);
  await closeCard.click();

  const toastRegion = page.locator("#toast-region");
  const draftCard = cardButton(page, title);
  await expect(toastRegion.getByText("Draft retained", { exact: true })).toBeVisible();
  await expect(page.locator(".project-status-wrap").getByText("Draft retained", { exact: true })).toHaveCount(0);
  await expect(draftCard.locator(".card-draft-state")).toHaveText("Draft retained");

  await page.clock.fastForward(5_100);
  await expect(toastRegion.locator(".toast")).toHaveCount(0);
  await expect(draftCard.locator(".card-draft-state")).toHaveText("Draft retained");

  await openCard(page, title);
  await expect(page.getByText("Local draft", { exact: true })).toBeVisible();
  await expect(page.locator(".card-status")).toHaveCount(0);
  await expect(page.getByLabel("Description", { exact: true })).toHaveText(draftSource);

  const savedSource = "Autosaved source clears the retained-draft cue.";
  await page.getByLabel("Description", { exact: true }).fill(savedSource);
  const titleField = page.getByLabel("Title", { exact: true });
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await titleField.focus();
  await expect.poll(async () => {
    const stored = await readSeededProject(harness, seed.projectId);
    return stored.cards.find((card) => card.title === title)?.body;
  }).toBe(savedSource);
  await expect(draftCard.locator(".card-draft-state")).toHaveCount(0);
  await expect(page.locator(".document-draft-state")).toBeHidden();
  await expect(titleField).toBeFocused();
  expectNoUnexpectedBrowserErrors(errors);
});

test("Markdown summaries and recovery states stay plain and contained at narrow widths", async ({ page }) => {
  const title = "Markdown edge-state proof";
  const initialSource = "# Readable summary\n\n**Bold** [Safe link](https://example.com) and `code`.";
  const created = await postHarnessResource<{ card: { id: string } }>(
    harness,
    `/projects/${seed.projectId}/cards`,
    { title, body: initialSource, columnId: "next" },
    "browser:markdown-edge-state"
  );
  const errors = monitorBrowserErrors(page);
  const externalRequests: string[] = [];
  page.on("request", (request) => {
    if (new URL(request.url()).hostname === "example.com") externalRequests.push(request.url());
  });
  await page.setViewportSize({ width: 1440, height: 1000 });
  await authenticate(page, harness);

  const summary = cardButton(page, title).locator(".card-summary");
  await expect(summary).toHaveText("Readable summary Bold Safe link and code.");
  expect(await summary.textContent()).not.toMatch(/[#*`\[\]]/);

  await openCard(page, title);
  const description = page.getByLabel("Description", { exact: true });
  await description.fill("");
  await expect(description).toHaveText("");

  const longToken = "UnbrokenMarkdownCodeToken".repeat(24);
  const longUrl = `https://example.com/${"long-path-segment".repeat(24)}`;
  const longSource = `# Wide content\n\n*Emphasis* and **strong text**\n\n- Unordered item\n\n1. Ordered item\n\n> Quoted context\n\n[Long destination](${longUrl})\n\n[Unsafe script](javascript:alert(1))\n\n[Unsafe data](data:text/html,unsafe)\n\nInline \`code\`\n\n\`\`\`text\n${longToken}\n\`\`\`\n\n---\n\n![remote image](${longUrl}.png)\n\n<script>window.__markdownExecuted = true</script>`;
  await editMarkdown(page,{body:longSource});
  await showDocument(page);
  const safeLink = description.getByRole("link", { name: "Long destination", exact: true });
  await expect(safeLink).toHaveAttribute("rel", "noopener noreferrer");
  await expect(safeLink).toHaveAttribute("target", "_blank");
  await expect(description.locator("a")).toHaveCount(1);
  await expect(description).toContainText("Unsafe script");
  await expect(description).toContainText("Unsafe data");
  await expect(description.locator("strong")).toHaveText("strong text");
  await expect(description.locator("em")).toHaveText("Emphasis");
  await expect(description.locator("blockquote")).toContainText("Quoted context");
  await expect(description.locator("ul li")).toHaveText("Unordered item");
  await expect(description.locator("ol li")).toHaveText("Ordered item");
  await expect(description.locator("hr")).toHaveCount(1);
  await expect(description.locator("img[src], script, style, iframe")).toHaveCount(0);
  await expect(page.getByText("Image not shown: remote image", { exact: true })).toBeVisible();
  expect(await page.evaluate(() => (window as Window & { __markdownExecuted?: boolean }).__markdownExecuted)).toBeUndefined();
  expect(externalRequests).toEqual([]);
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await expect.poll(async () => {
    const stored = await readSeededProject(harness, seed.projectId);
    return stored.cards.find((card) => card.id === created.card.id)?.body;
  }).toBe(longSource);

  await page.setViewportSize({ width: 390, height: 844 });
  await expectNoHorizontalOverflow(page, "390px Markdown Preview");
  await page.setViewportSize({ width: 320, height: 720 });
  await expectNoHorizontalOverflow(page, "320px Markdown Preview");
  const codeMetrics = await description.locator("pre").evaluate((element) => ({
    clientWidth: element.clientWidth,
    overflowX: window.getComputedStyle(element).overflowX,
    scrollWidth: element.scrollWidth
  }));
  expect(codeMetrics.overflowX).toBe("auto");
  expect(codeMetrics.scrollWidth).toBeGreaterThan(codeMetrics.clientWidth);

  const draftSource = "# Browser draft\n\n<script>draft must remain source</script>";
  await editMarkdown(page, { body: draftSource });
  await showDocument(page);
  const beforeConflict = await readSeededProject(harness, seed.projectId);
  const current = beforeConflict.cards.find((card) => card.id === created.card.id)!;
  const storedSource = `# Stored source\n\n<img src="${longUrl}.png" onerror="alert(1)">`;
  await updateSeededCard(harness, seed.projectId, current.id, current.version, { body: storedSource });
  await page.getByRole("button", { name: "Save", exact: true }).click();

  await expect(page.getByRole("heading", { name: "The stored Card changed" })).toBeVisible();
  await expect(description.getByRole("heading", {name:"Browser draft"})).toBeVisible();
  await expect(page.getByRole("button", {name:"Save",exact:true})).toHaveCount(0);
  await expect(page.locator(".stale-review")).toContainText(storedSource);
  await expect(page.locator(".stale-review img, .stale-review script, .stale-review h1")).toHaveCount(0);
  await expectNoHorizontalOverflow(page, "320px Markdown stale recovery");
  expectNoUnexpectedBrowserErrors(errors, [/status of 409/i, /409 \(Conflict\)/i]);
});

test("desktop exposes an explicit Move chooser and a visible new-Card destination", async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 1000 });
  const errors = monitorBrowserErrors(page);
  await authenticate(page, harness);

  await openCard(page, seed.cards.desktopDraft.title);
  await expect(page.getByLabel("Create in", { exact: true })).toHaveCount(0);
  const move = page.getByRole("button", { name: /^Move from / });
  await expect(move).toHaveAttribute("aria-expanded", "false");

  const patchBodies: Array<Record<string, unknown>> = [];
  let releaseMove!: () => void;
  const moveGate = new Promise<void>((resolve) => { releaseMove = resolve; });
  await page.route(`**/api/projects/${seed.projectId}/cards/${seed.cards.desktopDraft.id}`, async (route) => {
    if (route.request().method() !== "PATCH") return route.continue();
    const body = route.request().postDataJSON() as Record<string, unknown>;
    patchBodies.push(body);
    if (body.columnId) await moveGate;
    await route.continue();
  });

  const beforeMove = await readSeededProject(harness, seed.projectId);
  const savedBodyBeforeMove = beforeMove.cards.find(card => card.id === seed.cards.desktopDraft.id)!.body;
  const sequencedBody = "Body draft remains local during the explicit move";
  await page.getByLabel("Description", { exact: true }).fill(sequencedBody);
  await move.click();
  await expect(move).toHaveAttribute("aria-expanded", "true");
  await expect(page.getByRole("heading", { name: "Move Card", exact: true })).toBeVisible();
  await expect(page.getByText("Current Column: Next", { exact: true })).toBeVisible();
  await expect(page.getByRole("button", { name: "Move to Doing", exact: true })).toBeFocused();
  expect(patchBodies).toHaveLength(0);
  await page.keyboard.press("Escape");
  await expect(move).toBeFocused();
  await expect(move).toHaveAttribute("aria-expanded", "false");

  await move.click();
  await page.getByRole("button", { name: "Move to Doing", exact: true }).click();
  await expect(page.locator("body")).toHaveAttribute("data-state", "saving");
  await expect(page.locator("#card-status")).toBeFocused();
  await expect(page.getByRole("button", { name: /^Move from / })).toBeDisabled();
  await expect(page.getByRole("button", { name: "Close Card and return to Next" })).toBeDisabled();
  await expect.poll(() => patchBodies.length).toBe(1);
  await expect(page.getByText("Moving Card", { exact: true })).toBeVisible();
  releaseMove();

  await expect(page.locator("#toast-region").getByText("Card moved", { exact: true })).toBeVisible();
  await expect(page.locator("#toast-region").getByText(`${seed.cards.desktopDraft.title} moved to Doing.`, { exact: true })).toBeVisible();
  await expect(page.getByRole("button", { name: "Close Card and return to Doing" })).toBeVisible();
  await expect.poll(async () => {
    const stored = await readSeededProject(harness, seed.projectId);
    const card = stored.cards.find((candidate) => candidate.id === seed.cards.desktopDraft.id);
    return { body: card?.body, columnId: card?.columnId };
  }).toEqual({ body: savedBodyBeforeMove, columnId: "doing" });
  await expect(page.getByLabel("Description", { exact: true })).toHaveText(sequencedBody);
  expect(Object.hasOwn(patchBodies[0] || {}, "body")).toBe(false);
  expect(patchBodies.at(-1)).toEqual({ columnId: "doing" });

  await cardAction(page, "Activity");
  await expect(page.getByText(`Moved ${seed.cards.desktopDraft.title} from Next to Doing.`, { exact: true })).toBeVisible();
  await showDocument(page);
  await page.getByRole("button", { name: "Close Card and return to Doing" }).click();
  await expect(cardButton(page, seed.cards.desktopDraft.title)).toBeFocused();

  await page.getByRole("button", { name: "Actions", exact: true }).click();
  await page.getByRole("button", { name: "New Card", exact: true }).click();
  const createIn = page.getByLabel("Create in", { exact: true });
  await expect(createIn).toBeVisible();
  await expect(createIn).toHaveValue("next");
  await createIn.selectOption("done");
  await page.getByLabel("Title", { exact: true }).fill("Explicit Done destination");
  await page.getByRole("complementary").getByRole("button", { name: "Create Card", exact: true }).click();
  await expect(page.locator("#toast-region").getByText("Card created", { exact: true })).toBeVisible();
  const stored = await readSeededProject(harness, seed.projectId);
  expect(stored.cards.find((card) => card.title === "Explicit Done destination")?.columnId).toBe("done");
  expectNoUnexpectedBrowserErrors(errors);
});

test("success confirmation never covers visible Card actions at desktop or narrow widths", async ({ page }) => {
  const geometryHarness = await startBrowserHarness();
  const errors = monitorBrowserErrors(page);
  try {
    const geometrySeed = await seedBrowserWorkspace(geometryHarness);
    await page.setViewportSize({ width: 1440, height: 1000 });
    await authenticate(page, geometryHarness);
    await page.clock.install();
    await openCard(page, geometrySeed.cards.archive.title);

    await page.getByRole("button", { name: /^Move from / }).click();
    await page.getByRole("button", { name: "Move to Done", exact: true }).click();

    const toast = page.locator("#toast-region .toast.jk-status[data-kind='receipt']");
    const archive = page.getByRole("button", { name: "Archive", exact: true });
    const move = page.getByRole("button", { name: /^Move from / });
    const close = page.getByRole("button", { name: "Close Card and return to Done", exact: true });
    await expect(page.locator("#toast-region").getByText("Card moved", { exact: true })).toBeVisible();

    await openCardMenu(page);
    await archive.scrollIntoViewIfNeeded();
    for (const control of [archive, move, close]) await expect(control).toBeVisible();
    await expectNoOverlap(toast, archive, "desktop Archive");
    await expectNoOverlap(toast, move, "desktop sticky Move");
    await expectNoOverlap(toast, close, "desktop sticky Close");

    await page.setViewportSize({ width: 900, height: 900 });
    await archive.scrollIntoViewIfNeeded();
    await expectNoHorizontalOverflow(page, "900px Card confirmation geometry");
    for (const control of [archive, move, close]) await expect(control).toBeVisible();
    await expectNoOverlap(toast, archive, "900px Archive");
    await expectNoOverlap(toast, move, "900px sticky Move");
    await expectNoOverlap(toast, close, "900px sticky Close");

    await page.setViewportSize({ width: 390, height: 844 });
    await archive.scrollIntoViewIfNeeded();
    await expectNoHorizontalOverflow(page, "390px Card confirmation geometry");
    for (const control of [archive, move, close]) await expect(control).toBeVisible();
    await expectNoOverlap(toast, archive, "390px Archive");
    await expectNoOverlap(toast, move, "390px sticky Move");
    await expectNoOverlap(toast, close, "390px sticky Close");
    expectNoUnexpectedBrowserErrors(errors);
  } finally {
    await geometryHarness.stop();
  }
});

test("desktop Move keeps every stored destination reachable in a many-Column Project", async ({ page }) => {
  const manyColumnHarness = await startBrowserHarness();
  const errors = monitorBrowserErrors(page);
  try {
    const columns = Array.from({ length: 18 }, (_, index) => ({
      id: `column-${index + 1}`,
      name: `Column ${index + 1}`,
      position: index
    }));
    const createdProject = await postHarnessResource<{ project: { id: string } }>(
      manyColumnHarness,
      "/projects",
      { name: "Many destination Project", columns },
      "browser:many-columns:project"
    );
    const projectId = createdProject.project.id;
    const createdCard = await postHarnessResource<{ card: { id: string } }>(
      manyColumnHarness,
      `/projects/${projectId}/cards`,
      { title: "Reach the final Column", body: "Every destination stays available.", columnId: "column-1" },
      "browser:many-columns:card"
    );

    await page.setViewportSize({ width: 1440, height: 600 });
    await signInToWorkspace(page, manyColumnHarness);
    await expect(page.getByRole("heading", { name: "Many destination Project", exact: true })).toBeVisible();
    await openCard(page, "Reach the final Column");
    await page.getByRole("button", { name: /^Move from / }).click();

    const panel = page.locator("#move-card-panel");
    await expect(panel).toBeVisible();
    const panelMetrics = await panel.evaluate((element) => {
      const style = window.getComputedStyle(element);
      const rect = element.getBoundingClientRect();
      return {
        bottom: rect.bottom,
        clientHeight: element.clientHeight,
        overflowY: style.overflowY,
        scrollHeight: element.scrollHeight
      };
    });
    expect(panelMetrics.bottom).toBeLessThanOrEqual(601);
    expect(panelMetrics.overflowY).toBe("auto");
    expect(panelMetrics.scrollHeight).toBeGreaterThan(panelMetrics.clientHeight);

    const lastDestination = page.getByRole("button", { name: "Move to Column 18", exact: true });
    await lastDestination.scrollIntoViewIfNeeded();
    await lastDestination.focus();
    await expect(lastDestination).toBeFocused();
    await expect(lastDestination).toBeVisible();
    await lastDestination.click();
    await expect(page.locator("#toast-region").getByText("Card moved", { exact: true })).toBeVisible();
    const stored = await readSeededProject(manyColumnHarness, projectId);
    expect(stored.cards.find((card) => card.id === createdCard.card.id)?.columnId).toBe("column-18");
    expectNoUnexpectedBrowserErrors(errors);
  } finally {
    await manyColumnHarness.stop();
  }
});

test("Move keeps an unsaved Card text draft local until explicit Save", async ({ page }) => {
  await authenticate(page, harness);
  await openCard(page, seed.cards.privacy.title);
  const before = await readSeededProject(harness, seed.projectId);
  const original = before.cards.find(card => card.id === seed.cards.privacy.id)!;
  await page.getByLabel("Description", { exact: true }).fill("Text draft survives an independent Move");
  await page.getByRole("button", { name: /^Move from / }).click();
  await page.getByRole("button", { name: "Move to Doing", exact: true }).click();
  await expect(page.getByRole("button", { name: "Close Card and return to Doing" })).toBeVisible();
  const moved = (await readSeededProject(harness, seed.projectId)).cards.find(card => card.id === original.id)!;
  expect(moved.body).toBe(original.body);
  await expect(page.getByLabel("Description", { exact: true })).toHaveText("Text draft survives an independent Move");
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await expect(page.getByText("Card updated", { exact: true })).toBeVisible();
  const saved = (await readSeededProject(harness, seed.projectId)).cards.find(card => card.id === original.id)!;
  expect(saved).toMatchObject({ body: "Text draft survives an independent Move", columnId: "doing" });
  await updateSeededCard(harness, seed.projectId, saved.id, saved.version, { body: original.body, columnId: original.columnId });
});

test("390px mobile presents a full-height Card view, saves explicitly, and restores source focus", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  const errors = monitorBrowserErrors(page);
  await authenticate(page, harness);

  await expect(page.locator("#mobile-column")).toHaveCount(1);
  await expect(page.locator("section.column:visible")).toHaveCount(1);
  await expectNoHorizontalOverflow(page, "390px mobile board");

  await openCard(page, seed.cards.mobileAutosave.title);
  await expect(page.locator(".board-pane")).toBeHidden();
  await expect(page.getByLabel("Active Project")).toBeHidden();
  await expect(page.getByRole("button", { name: "Open account panel" })).toBeHidden();
  await expect(page.locator("dialog, [role='dialog']")).toHaveCount(0);
  await expect(page.getByRole("button", { name: "Close Card and return to Next" })).toBeVisible();
  const mobileBody = "Stored mobile body — explicit mobile save";
  await page.getByLabel("Description", { exact: true }).fill(mobileBody);
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await cardAction(page, "Activity");
  await expect.poll(async () => {
    const stored = await readSeededProject(harness, seed.projectId);
    return stored.cards.find((card) => card.id === seed.cards.mobileAutosave.id)?.body;
  }).toBe(mobileBody);
  await showDocument(page);
  await expect(page.getByLabel("Description", { exact: true })).toHaveText(mobileBody);
  await expectNoHorizontalOverflow(page, "390px mobile Card view");

  await page.getByRole("button", { name: "Close Card and return to Next" }).click();
  await expect(cardButton(page, seed.cards.mobileAutosave.title)).toBeFocused();
  await expect(page.locator("#mobile-column")).toHaveValue("next");
  await expect(page.locator("section.column:visible").getByRole("heading", { name: "Next" })).toBeVisible();
  await expectNoHorizontalOverflow(page, "390px mobile source Column");
  expectNoUnexpectedBrowserErrors(errors);
});

test("390px mobile uses the same explicit Move command and returns to the destination Column", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  const errors = monitorBrowserErrors(page);
  await authenticate(page, harness);

  await openCard(page, seed.cards.mobileAutosave.title);
  const move = page.getByRole("button", { name: /^Move from / });
  await expect(move).toBeVisible();
  await move.click();
  const panel = page.locator("#move-card-panel");
  await expect(panel).toBeVisible();
  const panelBox = await panel.boundingBox();
  expect(panelBox).not.toBeNull();
  expect(panelBox!.x).toBeGreaterThanOrEqual(-1);
  expect(panelBox!.x + panelBox!.width).toBeLessThanOrEqual(391);
  await expectNoHorizontalOverflow(page, "390px Move Card choices");

  await page.getByRole("button", { name: "Move to Done", exact: true }).click();
  await expect(page.locator("#toast-region").getByText("Card moved", { exact: true })).toBeVisible();
  await expect(page.getByRole("button", { name: "Close Card and return to Done" })).toBeVisible();
  await page.getByRole("button", { name: "Close Card and return to Done" }).click();
  await expect(page.locator("#mobile-column")).toHaveValue("done");
  await expect(page.locator("section.column:visible").getByRole("heading", { name: "Done" })).toBeVisible();
  await expect(cardButton(page, seed.cards.mobileAutosave.title)).toBeFocused();
  const stored = await readSeededProject(harness, seed.projectId);
  expect(stored.cards.find((card) => card.id === seed.cards.mobileAutosave.id)?.columnId).toBe("done");
  expectNoUnexpectedBrowserErrors(errors);
});

test("390px new-Card destination does not change the launch Column return context", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  const errors = monitorBrowserErrors(page);
  await authenticate(page, harness);

  await page.locator("#mobile-column").selectOption("done");
  await expect(page.locator("section.column:visible").getByRole("heading", { name: "Done", exact: true })).toBeVisible();
  await page.getByRole("button", { name: "Actions", exact: true }).click();
  await page.getByRole("button", { name: "New Card", exact: true }).click();
  const createIn = page.getByLabel("Create in", { exact: true });
  await expect(createIn).toHaveValue("done");
  await expect(page.getByRole("button", { name: "Close Card and return to Done" })).toBeVisible();

  await createIn.selectOption("next");
  await page.getByRole("complementary").getByRole("button", { name: "Create Card", exact: true }).click();
  await expect(page.locator("body")).toHaveAttribute("data-state", "validation-error");
  await expect(createIn).toHaveValue("next");
  await expect(page.getByRole("button", { name: "Close Card and return to Done" })).toBeVisible();
  await page.getByRole("button", { name: "Close Card and return to Done" }).click();

  await expect(page.locator("#mobile-column")).toHaveValue("done");
  await expect(page.locator("section.column:visible").getByRole("heading", { name: "Done", exact: true })).toBeVisible();
  await expect(page.getByRole("button", { name: "Actions", exact: true })).toBeFocused();
  expectNoUnexpectedBrowserErrors(errors);
});

test("320px narrow mobile contains unbroken Card content without document overflow", async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 720 });
  const errors = monitorBrowserErrors(page);
  await authenticate(page, harness);

  await page.locator("#mobile-column").selectOption("next");
  await expectNoHorizontalOverflow(page, "320px narrow board");
  await openCard(page, seed.overflowTitle);
  await expect(page.getByRole("button", { name: "Close Card and return to Next" })).toBeVisible();
  await expectNoHorizontalOverflow(page, "320px narrow Card view");

  const controlsFit = await page.locator(".card-inspector input, .card-inspector select, .card-inspector textarea").evaluateAll((controls) =>
    controls.every((control) => {
      const rect = control.getBoundingClientRect();
      return rect.left >= -1 && rect.right <= window.innerWidth + 1;
    })
  );
  expect(controlsFit).toBe(true);
  await page.getByRole("button", { name: "Close Card and return to Next" }).click();
  await expect(cardButton(page, seed.overflowTitle)).toBeFocused();
  expectNoUnexpectedBrowserErrors(errors);
});

test("a stale move preserves only the requested destination for explicit retry or cancel", async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 1000 });
  const errors = monitorBrowserErrors(page);
  await authenticate(page, harness);
  await openCard(page, seed.cards.moveConflict.title);

  const moveBodies: Array<Record<string, unknown>> = [];
  page.on("request", (request) => {
    if (request.method() !== "PATCH" || !request.url().endsWith(`/cards/${seed.cards.moveConflict.id}`)) return;
    moveBodies.push(request.postDataJSON() as Record<string, unknown>);
  });
  await page.getByRole("button", { name: /^Move from / }).click();
  const before = await readSeededProject(harness, seed.projectId);
  const current = before.cards.find((card) => card.id === seed.cards.moveConflict.id)!;
  await updateSeededCard(harness, seed.projectId, current.id, current.version, { body: "Stored API body must survive move retry" });
  await page.getByRole("button", { name: "Move to Doing", exact: true }).click();

  await expect(page.locator("body")).toHaveAttribute("data-state", "stale");
  await expect(page.getByRole("heading", { name: "The stored Card moved or changed" })).toBeFocused();
  await openCardMenu(page);
  await expect(page.getByRole("button", {name:"Activity",exact:true})).toBeDisabled();
  await page.getByRole("button", {name:"Activity",exact:true}).dispatchEvent("click");
  await expect(page.getByRole("heading", { name: "The stored Card moved or changed" })).toBeVisible();
  await expect(page.getByRole("button", { name: "Retry move to Doing", exact: true })).toBeVisible();
  await expect(page.getByRole("button", { name: "Cancel move", exact: true })).toBeVisible();
  await expect(page.getByRole("button", { name: /^Move from / })).toBeDisabled();
  await expect(page.getByRole("button", { name: "Archive", exact: true })).toBeDisabled();
  await openCardMenu(page);

  await page.getByRole("button", { name: "Retry move to Doing", exact: true }).click();
  await expect(page.locator("#toast-region").getByText("Card moved", { exact: true })).toBeVisible();
  const stored = await readSeededProject(harness, seed.projectId);
  const moved = stored.cards.find((card) => card.id === seed.cards.moveConflict.id);
  expect(moved?.body).toBe("Stored API body must survive move retry");
  expect(moved?.columnId).toBe("doing");
  expect(moveBodies).toEqual([{ columnId: "doing" }, { columnId: "doing" }]);
  expectNoUnexpectedBrowserErrors(errors, [/status of 409/i, /409 \(Conflict\)/i]);
});

test("a Card archived during move preparation returns to a visible board outcome", async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 1000 });
  const errors = monitorBrowserErrors(page);
  await authenticate(page, harness);
  await openCard(page, seed.cards.moveArchived.title);

  await page.getByRole("button", { name: /^Move from / }).click();
  const before = await readSeededProject(harness, seed.projectId);
  const current = before.cards.find((card) => card.id === seed.cards.moveArchived.id)!;
  await updateSeededCard(harness, seed.projectId, current.id, current.version, { archivedAt: new Date().toISOString() });
  await page.getByRole("button", { name: "Move to Doing", exact: true }).click();

  await expect(page.getByRole("complementary")).toHaveCount(0);
  await expect(page.getByText("Move not completed", { exact: true })).toBeVisible();
  await expect(page.getByText(`${seed.cards.moveArchived.title} is archived and no longer appears on the active board.`, { exact: true })).toBeVisible();
  await expect(page.locator("#project-status")).toBeFocused();
  await expect(cardButton(page, seed.cards.moveArchived.title)).toHaveCount(0);
  await expect(page.getByRole("heading", { name: "The stored Card moved or changed" })).toHaveCount(0);
  const stored = await readSeededProject(harness, seed.projectId);
  const archived = stored.cards.find((card) => card.id === seed.cards.moveArchived.id);
  expect(archived?.archivedAt).not.toBeNull();
  expect(archived?.columnId).toBe("next");
  expectNoUnexpectedBrowserErrors(errors, [/status of 409/i, /409 \(Conflict\)/i]);
});

test("a committed move stays visible when its follow-up Refresh fails", async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 1000 });
  const errors = monitorBrowserErrors(page);
  await authenticate(page, harness);
  await openCard(page, seed.cards.archive.title);

  let failNextProjectList = false;
  let movePatchCount = 0;
  page.on("request", (request) => {
    if (request.method() === "PATCH" && request.url().endsWith(`/cards/${seed.cards.archive.id}`)) {
      const body = request.postDataJSON() as Record<string, unknown>;
      if (body.columnId === "done") movePatchCount += 1;
    }
  });
  await page.route("**/api/**", async (route) => {
    const request = route.request();
    const pathname = new URL(request.url()).pathname;
    if (failNextProjectList && request.method() === "GET" && pathname === "/api/projects") {
      failNextProjectList = false;
      await route.fulfill({ status: 503, contentType: "application/json", body: JSON.stringify({ error: "Deterministic follow-up Refresh failure" }) });
      return;
    }
    await route.continue();
  });

  await page.getByRole("button", { name: /^Move from / }).click();
  failNextProjectList = true;
  await page.getByRole("button", { name: "Move to Done", exact: true }).click();
  await expect(page.getByText("Card moved; refresh needed", { exact: true })).toBeVisible();
  await expect(page.getByText(new RegExp(`${seed.cards.archive.title} is stored in Done`))).toBeVisible();
  await expect(page.getByRole("button", { name: "Close Card and return to Done" })).toBeVisible();
  expect(movePatchCount).toBe(1);
  const stored = await readSeededProject(harness, seed.projectId);
  expect(stored.cards.find((card) => card.id === seed.cards.archive.id)?.columnId).toBe("done");
  await page.getByRole("button", { name: "Close Card and return to Done" }).click();
  await expect(cardButton(page, seed.cards.archive.title)).toBeFocused();
  expectNoUnexpectedBrowserErrors(errors, [/503 .*\/api\/projects/i, /status of 503/i, /503 \(Service Unavailable\)/i]);
});

test("stale edits require field choices or an explicit Revert without writing", async ({ page }) => {
  await authenticate(page, harness);
  await openCard(page, seed.cards.staleDiscard.title);
  await page.getByLabel("Title", { exact: true }).fill("Browser draft to revert");
  await updateSeededCard(harness, seed.projectId, seed.cards.staleDiscard.id, seed.cards.staleDiscard.version, { title: "Stored API change for revert" });
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await expect(page.getByRole("heading", { name: "The stored Card changed" })).toBeVisible();
  await expect(page.getByLabel("Title", { exact: true })).toHaveValue("Browser draft to revert");
  page.once("dialog", dialog => dialog.accept());
  await page.getByRole("button", { name: "Revert draft", exact: true }).click();
  await expect(page.getByLabel("Title", { exact: true })).toHaveValue("Stored API change for revert");
  await page.getByRole("button", { name: /Close Card/ }).click();
  await openCard(page, seed.cards.staleRetry.title);
  await page.getByLabel("Title", { exact: true }).fill("Browser title chosen explicitly");
  await updateSeededCard(harness, seed.projectId, seed.cards.staleRetry.id, seed.cards.staleRetry.version, { title: "Other saved title", columnId: "doing" });
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await page.getByRole("button", { name: "Keep draft", exact: true }).click();
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await expect(page.getByText("Card updated", { exact: true })).toBeVisible();
  const saved = (await readSeededProject(harness, seed.projectId)).cards.find(card => card.id === seed.cards.staleRetry.id)!;
  expect(saved).toMatchObject({ title: "Browser title chosen explicitly", columnId: "doing" });
});

test("Project confirmations replace, expire, and preserve focus while resource changes remain visible", async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 1000 });
  const errors = monitorBrowserErrors(page);
  await authenticate(page, harness);
  await page.clock.install();
  // Keep locator/viewport work from consuming the 100ms margin in the 4.9s assertion.
  await page.clock.pauseAt(await page.evaluate(() => Date.now() + 1_000));
  const toastRegion = page.locator("#toast-region");
  await expect(toastRegion).toHaveAttribute("role", "status");
  await expect(toastRegion).toHaveAttribute("aria-live", "polite");
  await expect(toastRegion).toHaveAttribute("aria-atomic", "true");

  await page.getByRole("button", { name: "Actions", exact: true }).click();
  await page.getByRole("button", { name: "New Project", exact: true }).click();
  await page.getByLabel("Name", { exact: true }).fill("Browser focus Project");
  await page.getByRole("button", { name: "Save Project", exact: true }).click();
  await expect(toastRegion.getByText("Project created", { exact: true })).toBeVisible();
  await expect(toastRegion.locator(".toast.jk-status[data-kind='receipt']")).toHaveCount(1);
  await expect(page.getByLabel("Active Project").locator("option:checked")).toHaveText("Browser focus Project");
  await expect(page.getByLabel("Active Project")).toBeFocused();

  await page.getByRole("button", { name: "Actions", exact: true }).click();
  await page.getByRole("button", { name: "Edit Project", exact: true }).click();
  await page.getByLabel("Name", { exact: true }).fill("Browser focus Project updated");
  await page.getByRole("button", { name: "Save Project", exact: true }).click();
  await expect(toastRegion.getByText("Project updated", { exact: true })).toBeVisible();
  await expect(toastRegion.getByText("Project created", { exact: true })).toHaveCount(0);
  await expect(toastRegion.locator(".toast.jk-status[data-kind='receipt']")).toHaveCount(1);
  await expect(page.getByLabel("Active Project").locator("option:checked")).toHaveText("Browser focus Project updated");
  await expect(page.getByLabel("Active Project")).toBeFocused();

  await page.setViewportSize({ width: 390, height: 844 });
  await expectNoHorizontalOverflow(page, "390px transient Project confirmation");
  const toastBox = await toastRegion.locator(".toast").boundingBox();
  expect(toastBox).not.toBeNull();
  expect(toastBox!.x).toBeGreaterThanOrEqual(-1);
  expect(toastBox!.x + toastBox!.width).toBeLessThanOrEqual(391);
  await expect(page.getByLabel("Active Project")).toBeFocused();

  await page.clock.fastForward(4_900);
  await expect(toastRegion.getByText("Project updated", { exact: true })).toBeVisible();
  await page.setViewportSize({ width: 1440, height: 1000 });
  await page.getByRole("button", { name: "Actions", exact: true }).click();
  await page.getByRole("button", { name: "Edit Project", exact: true }).click();
  await page.getByLabel("Name", { exact: true }).fill("");
  await page.getByRole("button", { name: "Save Project", exact: true }).click();
  const persistentError = page.locator("#project-editor-status");
  await expect(persistentError.getByText("Project needs attention", { exact: true })).toBeVisible();
  await expect(toastRegion.locator(".toast")).toHaveCount(0);
  await expect(page.getByLabel("Name", { exact: true })).toBeFocused();
  await page.clock.fastForward(200);
  await page.clock.fastForward(5_000);
  await expect(persistentError.getByText("Project needs attention", { exact: true })).toBeVisible();
  await expect(toastRegion).toBeAttached();

  await page.getByLabel("Name", { exact: true }).fill("Browser focus Project updated");
  await page.getByRole("button", { name: "Save Project", exact: true }).click();
  await expect(toastRegion.getByText("Project updated", { exact: true })).toBeVisible();
  await expect(page.getByLabel("Active Project")).toBeFocused();
  await page.clock.fastForward(5_100);
  await expect(toastRegion.locator(".toast")).toHaveCount(0);
  await expect(toastRegion).toBeAttached();
  await expect(page.getByLabel("Active Project")).toBeFocused();

  await page.getByLabel("Active Project").selectOption({ label: "Context Dock regression" });
  await expect(page.getByRole("heading", { name: "Context Dock regression" })).toBeVisible();
  await expect(page.getByText("Opening Project", { exact: true })).toHaveCount(0);
  await expect(page.getByLabel("Active Project")).toBeFocused();

  await openCard(page, seed.cards.desktopColumnContext.title);
  await page.getByRole("button", { name: "Close Card and return to Doing" }).click();
  await page.getByRole("button", { name: "Actions", exact: true }).click();
  await page.getByRole("button", { name: "New Card", exact: true }).click();
  await page.getByLabel("Title", { exact: true }).fill("Desktop defaults to first Column");
  await page.getByRole("complementary").getByRole("button", { name: "Create Card", exact: true }).click();
  await expect(toastRegion.getByText("Card created", { exact: true })).toBeVisible();
  const stored = await readSeededProject(harness, seed.projectId);
  expect(stored.cards.find((card) => card.title === "Desktop defaults to first Column")?.columnId).toBe("next");
  expectNoUnexpectedBrowserErrors(errors);
});

test("archive removes the active Card and Undo restores both resource and focus", async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 1000 });
  const errors = monitorBrowserErrors(page);
  await authenticate(page, harness);
  await page.clock.install();

  await openCard(page, seed.cards.archive.title);
  await cardAction(page, "Archive");
  await expect(cardButton(page, seed.cards.archive.title)).toHaveCount(0);
  const undo = page.getByRole("button", { name: "Undo archive" });
  await expect(undo).toBeVisible();
  await expect(undo).toBeFocused();
  await page.clock.fastForward(5_100);
  await expect(undo).toBeVisible();
  await expect(undo).toBeFocused();

  await undo.click();
  await expect(cardButton(page, seed.cards.archive.title)).toBeVisible();
  await expect(cardButton(page, seed.cards.archive.title)).toBeFocused();
  const toastRegion = page.locator("#toast-region");
  await expect(toastRegion.getByText("Card restored", { exact: true })).toBeVisible();
  await expect(toastRegion.getByText(`${seed.cards.archive.title} returned to its stored Column.`, { exact: true })).toBeVisible();
  await page.clock.fastForward(5_100);
  await expect(toastRegion.locator(".toast")).toHaveCount(0);
  await expect(cardButton(page, seed.cards.archive.title)).toBeFocused();
  const stored = await readSeededProject(harness, seed.projectId);
  expect(stored.cards.find((card) => card.id === seed.cards.archive.id)?.archivedAt).toBeNull();
  expectNoUnexpectedBrowserErrors(errors);
});

test("sign-out hides private DOM during revocation and retains unsent drafts without writing", async ({ page, context }) => {
  const target = await startBrowserHarness();
  try {
    const resource = await seedBrowserWorkspace(target);
    await authenticate(page, target); await openCard(page, resource.cards.privacy.title);
    await page.getByLabel("Description", { exact: true }).fill("Private local draft across sign-out");
    await page.getByRole("button", { name: /Close Card/ }).click();
    let release!: () => void; const gate = new Promise<void>(resolve => { release = resolve; });
    await page.route("**/api/session", async route => { if (route.request().method() === "DELETE") await gate; await route.continue(); });
    await page.getByRole("button", { name: "Open account panel" }).click();
    await page.getByRole("button", { name: "Sign out", exact: true }).click();
    try {
      await expect(page.locator("body")).toHaveAttribute("data-state", "signing-out");
      await expect(page.locator("body")).not.toContainText("Private local draft");
      await expect(page.locator("body")).not.toContainText(resource.cards.privacy.title);
      expect((await readSeededProject(target, resource.projectId)).cards.find(card => card.id === resource.cards.privacy.id)?.body).toBe(resource.cards.privacy.body);
    } finally { release(); }
    await expect(page.getByLabel("Owner key")).toBeVisible();
    expect((await context.cookies()).some(cookie => cookie.name === "kanban_cards_session")).toBe(false);
    await page.getByLabel("Owner key").fill(target.ownerKey); await page.getByRole("button", { name: "Open workspace", exact: true }).click();
    await openCard(page, resource.cards.privacy.title); await expect(page.getByLabel("Description", { exact: true })).toHaveText("Private local draft across sign-out");
  } finally { await page.unrouteAll({ behavior: "wait" }); await target.stop(); }
});

test("sign-out clears rendered, cookie, and local Project data before reauthentication", async ({ page, context }) => {
  await page.setViewportSize({ width: 1440, height: 1000 });
  const errors = monitorBrowserErrors(page);
  await authenticate(page, harness);
  await page.clock.install();

  await expect(page.getByLabel("Active Project")).toHaveValue(seed.projectId);
  await openCard(page, seed.cards.privacy.title);
  await page.getByRole("button", { name: "Close Card and return to Next" }).click();
  await page.getByRole("button", { name: "Open account panel" }).click();
  await expect(page.getByText("Browser QA Owner", { exact: true })).toBeVisible();
  await page.getByRole("button", { name: "Sign out" }).click();

  await expect(page.getByRole("heading", { name: "Open your workspace" })).toBeVisible();
  await expect(page.getByLabel("Owner key")).toBeFocused();
  await expect(page.getByText("Signed out", { exact: true })).toBeVisible();
  await page.clock.fastForward(5_100);
  await expect(page.getByText("Signed out", { exact: true })).toBeVisible();
  await expect(page.getByLabel("Owner key")).toBeFocused();
  await expect(page.locator("body")).not.toContainText("Context Dock regression");
  await expect(page.locator("body")).not.toContainText(seed.cards.privacy.title);
  await expect(page.locator("body")).not.toContainText(seed.cards.privacy.body);
  expect(await page.evaluate(() => window.localStorage.getItem("kanban.cards:project-id"))).toBeNull();
  expect((await context.cookies()).some((cookie) => cookie.name === "kanban_cards_session")).toBe(false);

  await page.getByLabel("Owner key").fill(harness.ownerKey);
  await page.getByRole("button", { name: "Open workspace" }).click();
  await expect(page.getByRole("heading", { name: "Context Dock regression" })).toBeVisible();
  await openCard(page, seed.cards.privacy.title);
  await expect(page.getByLabel("Description", { exact: true })).toHaveText(seed.cards.privacy.body);
  // Chromium can classify a successful bodyless 204 DELETE as aborted; cookie and privacy assertions gate the outcome above.
  expectNoUnexpectedBrowserErrors(errors, [/DELETE .*\/api\/session: net::ERR_ABORTED/i]);
});

async function postHarnessResource<T>(
  targetHarness: BrowserHarness,
  pathname: string,
  body: Record<string, unknown>,
  idempotencyKey: string
): Promise<T> {
  const response = await fetch(`${targetHarness.baseUrl}/api${pathname}`, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${targetHarness.ownerKey}`,
      "Content-Type": "application/json",
      "Idempotency-Key": idempotencyKey,
      "X-Kanban-Actor": "many-column-browser"
    },
    body: JSON.stringify(body)
  });
  if (!response.ok) throw new Error(`POST ${pathname} failed with ${response.status}: ${await response.text()}`);
  return await response.json() as T;
}

test("Review validates the saved handoff document; repairing it and saving keeps placement until an explicit Move", async ({ page }) => {
  const project = (await postHarnessResource<{project:{id:string}}>(harness, "/projects", {
    name: "Handoff contract review",
    columns: [{id:"doing",name:"Doing"},{id:"review",name:"Review"}],
    defaultContractId:"handoff@1", reviewColumnId:"review"
  }, "browser:doc-handoff-project")).project;
  const raw = "---\ncustom: keep-this\n---\n# Release instructions\n\nRelease the build";
  const card = (await postHarnessResource<{card:{id:string}}>(harness, `/projects/${project.id}/cards`,
    { document: raw, columnId: "doing" }, "browser:doc-handoff-card")).card;
  await signInToWorkspace(page,harness);
  await page.getByLabel("Active Project").selectOption(project.id);
  await openCard(page,"Release instructions");
  const editor = page.getByRole("textbox",{name:"Description",exact:true});
  await expect(editor).toHaveAttribute("contenteditable","true");
  for (const label of ["Next actor","Next action","Priority","Blocked reason","Team","Markdown source"]) {
    await expect(page.getByRole("complementary").getByLabel(label,{exact:true})).toHaveCount(0);
  }
  await page.getByRole("textbox",{name:"Title",exact:true}).press("Enter");
  await expect(editor).toBeFocused();
  await page.keyboard.press("End");
  await page.keyboard.type(" after approval");
  const saved = async () => (await readSeededProject(harness,project.id)).cards.find(item=>item.id===card.id)!;
  const moveToReview = async () => {
    await page.getByRole("button",{name:"Move from Doing",exact:true}).click();
    await page.getByRole("button",{name:"Move to Review",exact:true}).click();
  };
  await moveToReview();
  const finding = page.locator(".card-status");
  await expect(finding).toContainText("Add a next action");
  await expect(finding).toContainText("Add a list item under Acceptance checks.");
  expect(await saved()).toMatchObject({columnId:"doing",document:raw});
  await expect(editor).toContainText("after approval");
  await finding.getByRole("button",{name:"Edit Markdown source",exact:true}).click();
  const source = page.getByRole("textbox",{name:"Markdown source"});
  await expect(source).toBeFocused();
  await page.keyboard.type("Review the build");
  await showDocument(page);
  await page.getByRole("button",{name:"Save",exact:true}).click();
  await expect(page.getByText("Card updated",{exact:true})).toBeVisible();
  expect(await saved()).toMatchObject({columnId:"doing",nextAction:"Review the build"});
  await moveToReview();
  await expect(finding).toContainText("Add a list item under Acceptance checks.");
  await finding.getByRole("button",{name:"Add acceptance check",exact:true}).click();
  await expect(editor).toBeFocused();
  await page.keyboard.type("Verify release notes");
  await expect(editor.locator("li")).toHaveText("Verify release notes");
  await page.getByRole("button",{name:"Save",exact:true}).click();
  await expect.poll(async ()=>(await saved()).body).toContain("Verify release notes");
  const ready = await saved();
  expect(ready.columnId).toBe("doing");
  expect(ready.document).toContain("custom: keep-this");
  await moveToReview();
  await expect(page.getByRole("button",{name:"Move from Review",exact:true})).toBeVisible();
  expect(await saved()).toMatchObject({columnId:"review",document:ready.document});
});
