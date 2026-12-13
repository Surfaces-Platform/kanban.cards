# Kanban.cards card document audit

**Keep the project board. Make the card itself an editable document.** A person should be able to open a card, change a sentence in place, and see the saved change reflected wherever that card appears. Give the person and the agent one Markdown source to edit. Give the board a small set of values it can reliably read from that source.

This is a source audit against local `main` at `f09391d`, including web, Mac, iPhone, the API, and the agent plugin. The supplied working checkout contains an older Direction A editor with read-first windows and blur autosave. Main already has editable-on-open cards, explicit Save/Revert, and recoverable local drafts on all three clients. The proposal builds on that behavior. [Shared editing baseline][editing] · [Direction A scope][direction]

## Where the complexity comes from

| Today | Change |
| --- | --- |
| The agent skill asks for a concrete next action in the handoff and tells the writer to keep the body and structured fields in sync. A card can give its reader one instruction and its board another. [Handoff instructions][skill] | Write the next action once in the card's Markdown frontmatter. Both the board tile and the agent response read that value. |
| Title, Description, next actor, next action, priority, and blocker each have dedicated controls in three clients. Web adds Write and Preview for Description. [Web][web] · [Mac][mac] · [iPhone][ios] | Replace the content form and mode switch with one directly editable page. Keep keyboard navigation, local draft recovery, Save, and Revert. |
| The server enumerates content fields on create, patch, and filter. The store reconstructs a fixed Card shape. Merely adding an editor leaves those rules in place. [Card type][card] · [Write path][patch] · [Normalizer][normalize] | Read the pinned contract on the server, validate the submitted document, and derive the values needed by the board. The existing workspace store can hold the Markdown string. |
| Projects own ordered columns and cards. Workspaces are private. A cross-project team board would be a new view. [Product model][model] · [Project card query][query] | Keep one home project, card ID, and URL. Let several boards refer to that card. |

## What someone edits

**New Card** in a project column opens a blank page with the cursor in its title. A title is enough to create a basic card. Enter continues into an ordinary paragraph. The rendered writing surface consists of the title and body, including any headings and lists the writer adds. Comments retain their authors below the document. Save commits the document draft. A current-column button in the toolbar opens the home project’s destinations. The card menu provides access to Markdown source and actions such as Block or Archive.

For example, the person editing **Prepare the release notes** can edit the acceptance check directly on the page. To change which team board lists the card, they open **Edit Markdown source** in the card menu and edit the `team` line. Both views edit the same draft the agent can read after Save.

```markdown
---
team: release
next_actor: human
next_action: Check the draft against the merged changes.
---
# Prepare the release notes

Explain the changes a customer will notice in this release.

## Acceptance checks

- Each change links to its merged pull request.
```

The header between the dashes is optional Markdown frontmatter. The team label, suggested next actor, next action, priority, and optional explanation of a blocker live there. Opening this card normally shows the title, the paragraph, and the acceptance checks. The project and team boards can show the next action from the header. A basic card can start with its title heading alone.

## What the contract decides

Start with one built-in, versioned definition, **basic v1**. It requires a nonempty title when a card is created or saved. Next actor accepts human or agent, priority accepts High, Medium, or Low, and next action and blocker accept text. All four are optional. The board can use the team label for grouping and the next actor and priority as descriptive filters. Today the Blocked filter infers state from nonempty blocker text. Move that filter to an explicit stored flag that **Block** and **Unblock** change. Writers can edit the explanation in Markdown independently. [Current filter][query] The writer can add any other notes, headings, or code blocks.

For a project that hands work to a reviewer, **handoff v1** could add two requirements. Here is what the contract would declare for that project's Review column.

| Rule | Where to look | What must be present |
| --- | --- | --- |
| Next action | The `next_action` value in the document header | Text describing the next step |
| Acceptance checks | A level-two heading named “Acceptance checks” | At least one nonempty list item in that section |

Bind the rules to the project's column ID so renaming Review preserves them. Both requirements can be unfinished in a draft. An attempted move checks the saved document and can say **“Add an acceptance check before moving to Review”** with an action that focuses or inserts the section. A missing next action links to the corresponding place in the Markdown frontmatter. Saving the fix leaves the card in its current column. To move it, open **Doing ▾** again and choose **Review**. The server checks the observed card version, validates the saved document, and writes the new placement in one operation. A concurrent edit or failed rule leaves the placement intact. Creating or saving directly in Review gets the same checks. The agent receives the same finding with a rule ID and document location. The validator can establish that criteria were recorded. The reviewer judges whether the work met them.

Let a project choose the default for new cards and pin the contract ID and version on each card. Existing cards can adopt a later version explicitly after a preview of its findings. Opening the same card on a team board uses the pinned version. Start with bundled definitions and a shared set of examples across clients. A second real card type should justify adding a new contract capability.

## What belongs to the board and server

| Owner | Values and behavior |
| --- | --- |
| Editable Markdown | The rendered title and body, plus optional frontmatter for the team label, suggested next actor, next action, priority, and blocker explanation. |
| Derived from saved Markdown | Tile title and excerpt, search text, team/actor/priority filter values, and contract findings. Derive them at the same version as the saved card. Both project and team boards read the same values. |
| Stored and enforced by the application | Workspace authority, home project, stable card ID and URL, external key, pinned contract, column and order, blocked and archived state, revision and timestamps. Comments have their own identities and authors. Activity records who performed each operation. [Card model][card] · [Comment write][comment] · [Object URLs][urls] |

For a first **team board**, use one optional team key per card inside the current workspace. Selecting Release shows its active cards grouped by home project, with each project's real columns and order. A card can move from Next to Doing within its project from either board. Create from Release preselects the team and asks for the destination project when ambiguous. A unified set of lanes across projects can follow if projects explicitly map their columns. Two columns called “Review” can mean different things. The existing Workspace Activity feed provides a precedent for an authorized read across projects. [Workspace feed][feed] · [Column checks][patch]

A team label and suggested next actor describe work. Assigning responsibility to an actual person or agent would need a separate action. A frontmatter key such as `status: done` is inert, and a successful content check leaves state intact. This assumes *team* means “whose work am I looking at?” If it also means “which people can open or change this work?”, shared membership and permissions are a separate product decision. Changing the team value on a page must never grant access. [Workspace boundary][model]

## Smallest implementation worth testing

1. **Prove old cards can make the trip.** Adapt the six legacy fields to basic v1 and its separate workflow state. Initialize the blocked flag once from the existing structured blocker and keep the text as its explanation. Build the title from the stored title and copy the original body as its own span. One existing fixture contains a body that says `Priority: High` while its actual priority is unset. Another contains a heading inside the body, indented code, and significant whitespace. Both must come back with the same body and filter values. Include archived cards, old drafts, and cached create responses. Update storage readers and writers before persisting the new shape, including any backend used for rollback. [Legacy fixtures][legacy] · [Markdown round trip][roundtrip] · [Cached responses][cache]
2. **Pilot one existing card end to end on web and in the CLI.** Let the CLI read and submit exact Markdown and discover the selected contract. Keep field-based callers working through the adapter. An older iPhone sends all six known values on Save, so compare the submitted values to the current version’s legacy projection before writing. Send an empty `blockedReason` when unblocked, or the explanation (falling back to `Blocked`) when blocked. Only an intentional change to that legacy field can change block state. A full save that echoes the fallback must preserve the empty Markdown explanation. Use a source-aware editor. The current HTML renderer substitutes image placeholders and rewrites links for display, so serializing its output loses source. Keep its rendering protections and preserve unfamiliar syntax verbatim during unrelated edits. [Native writer][writer] · [Renderer][renderer]
3. **Exercise competing edits before replacing the native forms.** Keep the existing baseline/draft/latest comparison. Combine an agent's next-action change with a person's independent paragraph edit. If both change the same passage, retain both versions for an explicit choice. A Comment or Move can advance the card version during editing. Saving the page must preserve that Comment and the latest placement. Run these cases, draft recovery, keyboard and screen-reader editing, and Markdown round trips through web, Mac, and iPhone. Update the UI checks that currently require Write/Preview as part of the editor change. [Reconciliation cases][cases] · [UI checks][checks]
4. **Prove reuse with a second contract and a team view.** Add the handoff requirement by changing a definition. Confirm web, native, and CLI return the same finding and accept the same corrected card. Open that card from both boards and compare its URL, next action, and placement after a save and refresh. If a new required section still needs a new control in each client, the design has moved the form into configuration and missed the simplification.

The first milestone is a person and an agent editing one existing card through different clients, with the board reflecting the result and the original Markdown surviving the trip. That establishes the core interaction before investing in a contract designer or a new board hierarchy.

[editing]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/docs/shared-interactions/slice-1.md#L3
[direction]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/docs/shared-interactions/README.md#L5
[skill]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/plugins/kanban-cards/skills/kanban-cards/SKILL.md#L114
[web]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/src/client/context-dock.ts#L1597
[mac]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/macos/KanbanCards/UI/SharedCardEditor.swift#L220
[ios]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/ios/KanbanCards/UI/DirectEditors.swift#L73
[card]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/src/types.ts#L27
[patch]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/src/server.ts#L838
[normalize]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/src/state-store.ts#L317
[model]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/docs/product-vision.md#L25
[query]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/src/server.ts#L728
[comment]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/src/server.ts#L902
[urls]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/src/object-urls.ts#L14
[feed]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/src/server.ts#L673
[legacy]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/tests/state-store.test.ts#L36
[roundtrip]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/tests/browser/context-dock.spec.ts#L115
[cache]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/src/state-store.ts#L393
[writer]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/ios/KanbanCards/Core/KanbanAPIClient.swift#L382
[renderer]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/src/client/markdown.ts#L51
[cases]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/tests/fixtures/shared-editing.json#L43
[checks]: https://github.com/Surfaces-Platform/kanban.cards/blob/f09391df72cb8432b15966e6066b9a06ccc3f47c/scripts/check-ui-contract.ts#L433
