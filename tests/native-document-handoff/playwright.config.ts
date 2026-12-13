import { defineConfig } from "@playwright/test";

export default defineConfig({
  testDir: ".",
  testMatch: "**/web.spec.ts",
  outputDir: "../../.local/native-document-handoff/web-results",
  use: { browserName: "chromium", headless: true, trace: "retain-on-failure" }
});
