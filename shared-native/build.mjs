import { build } from "esbuild";
import { readdir, readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
const directory = path.dirname(fileURLToPath(import.meta.url));
const output = new URL("CardDocument.js", import.meta.url);
const result = await build({
  absWorkingDir: directory, entryPoints: ["card-document.ts"], format: "iife", globalName: "KanbanDocument",
  platform: "browser", bundle: true, minify: true, legalComments: "eof", charset: "ascii",
  target: "safari18", metafile: true, write: false
});
// Ship the copyright and permission notices alongside the code in each offline app.
const inputs = Object.entries(Object.values(result.metafile.outputs)[0].inputs);
const packages = new Set(inputs.filter(([, value]) => value.bytesInOutput > 0)
  .map(([file]) => file.match(/^(.*?node_modules\/(?:@[^/]+\/)?[^/]+)/)?.[1]).filter(Boolean));
const notices = await Promise.all([...packages].sort().map(async name => {
  const root = path.resolve(directory, name);
  const licenses = (await readdir(root)).filter(file => /^(licen[cs]e|copying)([.-]|$)/i.test(file)).sort();
  if (!licenses.length) throw Error("Missing dependency license in " + name);
  const contents = await Promise.all(licenses.map(file => readFile(path.join(root, file), "utf8")));
  return name.split("node_modules/").at(-1) + "\n" + contents.join("\n").trim();
}));
const script = result.outputFiles[0].text + "/*\n" + notices.join("\n\n").replaceAll("*/", "* /") + "\n*/\n";
if (process.argv.includes("--check")) {
  if (await readFile(output, "utf8") !== script) throw Error("Refresh CardDocument.js with node shared-native/build.mjs");
} else await writeFile(output, script);
