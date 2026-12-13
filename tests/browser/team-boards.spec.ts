import { expect, test } from "@playwright/test";
import { startBrowserHarness, signInToWorkspace, updateSeededCard, type BrowserCard, type BrowserProject } from "./support/context-dock-harness";

test("team board groups by home project, opens the canonical card and refreshes on Back", async ({ page }) => {
  const harness = await startBrowserHarness();
  try {
    async function create<T>(resource: string, body: Record<string, unknown>): Promise<T> {
      const result = await page.request.post(harness.baseUrl + "/api" + resource, {
        data: body, headers: { Authorization: `Bearer ${harness.ownerKey}`, "Idempotency-Key": crypto.randomUUID() }
      });
      expect(result.ok(), await result.text()).toBeTruthy();
      return result.json();
    }

    const source = (team: string, title: string) => `---\nteam: ${team}\nnext_action: Check the links\n---\n# ${title}\n\nNotes.\n`;
    const { project: web } = await create<{ project: BrowserProject }>("/projects", { name: "Website", columns: [{ id: "web-review", name: "Review" }] });
    const { project: ios } = await create<{ project: BrowserProject }>("/projects", { name: "Mobile", columns: [{ id: "backlog", name: "Backlog" }, { id: "ios-review", name: "Review" }] });
    const { card } = await create<{ card: BrowserCard }>(`/projects/${web.id}/cards`, { document: source("Release", "Prepare release notes") });
    const { card: moved } = await create<{ card: BrowserCard }>(`/projects/${ios.id}/cards`, { document: source("Release", "Review copy"), columnId: "backlog" });
    await create(`/projects/${ios.id}/cards`, { document: source("Release", "Review screenshots"), columnId: "ios-review" });
    await create(`/projects/${ios.id}/cards`, { document: source("Research", "Interview participants") });

    await updateSeededCard(harness, ios.id, moved.id, moved.version, { columnId: "ios-review" });
    await signInToWorkspace(page, harness);
    await page.getByRole("button", { name: "Actions", exact: true }).click();
    await page.getByRole("button", { name: "Team boards", exact: true }).click();
    await page.getByRole("link", { name: "Release", exact: true }).click();
    await expect(page.getByRole("heading", { name: "Release", exact: true })).toBeVisible();
    for (const name of ["Website", "Mobile"]) {
      await expect(page.getByRole("region", { name, exact: true }).getByRole("heading", { name: "Review", exact: true })).toBeVisible();
    }
    await expect(page.getByRole("link", { name: /Review screenshots/ })).toBeVisible();
    await expect(page.getByRole("region", { name: "Mobile", exact: true }).getByRole("link")).toHaveText([/Review screenshots/, /Review copy/]);
    await expect(page.getByText("Interview participants")).toHaveCount(0);
    const tile = page.getByRole("link", { name: /Prepare release notes/ });
    await expect(tile).toContainText("Check the links");
    await expect(tile).toHaveAttribute("href", `/projects/${web.id}/cards/${card.id}`);
    await tile.click();
    await expect(page).toHaveURL(harness.baseUrl + `/projects/${web.id}/cards/${card.id}`);
    await page.getByRole("button", { name: "Close Card and return to Release team board" }).click();
    await expect(tile).toBeVisible();
    await tile.click();
    await expect(page).toHaveURL(harness.baseUrl + `/projects/${web.id}/cards/${card.id}`);
    await updateSeededCard(harness, web.id, card.id, card.version, { document: source("Research", "Prepare release notes") });
    await page.goBack();
    await expect(page.getByRole("heading", { name: "Release", exact: true })).toBeVisible();
    await expect(page.getByRole("link", { name: /Review screenshots/ })).toBeVisible();
    await expect(tile).toHaveCount(0);
    await page.reload();
    await expect(page.getByRole("link", { name: /Review screenshots/ })).toBeVisible();
  } finally { await harness.stop(); }
});
