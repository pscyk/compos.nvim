# Research, meetings and people

## Switch workspaces

The workspace strip lives in the board's window bar, leaving your Neovim tabline free. Click a group name, step through groups with **[w** or **]w**, or open all groups with **gw**. Duplicate names have numbers to help tell them apart. The **more** count opens the same picker.

**!** counts items waiting on you. **×** marks technical blockers. On wider boards, the number after **more** shows requests waiting in hidden groups. Zoom replaces the strip with pane controls until you restore the layout. Set `workspace_tabs = false` to hide the strip while keeping the shortcuts.

Each group remembers its view and selection. During a dashboard session it also keeps the focused pane, zoom, list filter and open folders. Press **[t** or **]t** to step through views in the current group.

## Open a desk

A desk is a regular Compos workspace with extra views. Your existing tasks, file tree, agents, draft editor and permissions work in the same tab.

| Command | Destination |
| --- | --- |
| `:ComposDesign [workspace]` | Draft or incrementally refresh a workspace's bespoke AI dashboard |
| `:ComposResearch` | **Deep Research** |
| `:ComposResearch Project name` | The Research tab of a named workspace |
| `:ComposMeetings` | Upcoming meetings |
| `:ComposPeople` | Saved public profiles and new searches |
| `:ComposGoogleConnect` | Request a Google sign-in through the local Compos daemon |
| `:ComposCalendarConnect` | Request Apple Calendar access on a Mac |

For a new installation, use `:ComposFolder` to register folders named **Deep Research** and **Meetings**. Existing groups can be selected with the setup options `research_workspace` and `meetings_workspace`. A group with a local `Research/` directory also gets the research view. Opening a group does not create a research task or issue a people lookup.

From a shell, run `compos-nvim --research`, `compos-nvim --meetings` or `compos-nvim --people`. In small terminals press **Enter** to show details. Press **q** there to return to the list. Use **[t** and **]t** to switch views.

## Per-workspace AI dashboards

Every workspace — including **Job Applications**, **Deep Research**, **Meetings**, and folderless workspaces backed by Compos's `group-home-dir` — can render a bespoke AI-designed dashboard on **Overview**.

1. Press **gD** (or run `:ComposDesign`) to open a reviewable **Dashboard Designer** draft in the right-hand chat pane. Before opening the draft, `compos.nvim` exports `Dashboard/cache.json` with the workspace snapshot, cached facts, and any incremental delta since the last design.
2. Domain-aware checklists tailor the dashboard layout:
   - **Job Applications:** applied roles table, expected comp, expected vs. current inbox round steppers, blockers, and expected next-round interview questions.
   - **Research / Paper:** hypotheses and falsifiers, live experiment scoreboard, embedded local result plots (`{{img:relative/path.png}}`), learnings vs. pending runs, target conferences and deadlines, acceptance confidence gauge, and paper pros/cons.
   - **Meetings:** upcoming schedule, attendee dossier cards with cached local avatars (`{{img:Dashboard/avatars/<slug>.jpg}}` or monogram fallback), role/company bios, public social badges, and talking points.
   - **General workspaces:** executive KPIs, active workstreams, blockers/risks, artifacts, and next milestones.
3. Saving `Dashboard/dashboard.html` and `Dashboard/dashboard.md` reloads **Overview** automatically into a full-pane Retina 2× viewer (`[p`/`]p` turn pages, **P** toggles searchable Markdown text, **gx** opens extracted HTTPS links or the local file, **e** edits the Markdown/HTML). All HTML renders offline in WebKit with zero JavaScript, zero external URLs, strict workspace containment for `{{img:...}}`, and a `#10171c` dark canvas fill across multi-page slices.
4. Fingerprints, rendered PNGs (LRU-bounded), extracted facts (`Dashboard/dashboard-facts.json`), and the latest 10 revisions per workspace are persisted in `stdpath('state')/compos.nvim/dashboard-cache.sqlite` (mode `0600`, WAL mode, parameterized queries, atomic JSON fallback). Compos agents can also query cached facts directly via `(sqlite-open! path)` + `(db-query ...)`.

## Research

1. Press **D** on the Research board and type your question. An editable agent brief opens. Review the question, evidence requirements and output paths. **Ctrl+S** sends it to Compos. **q** in Normal mode hides the draft.
2. The brief asks the agent to split research and verification into independent subtasks, use the daemon's [Orchestrate](https://github.com/compos-dev/compos-orchestrate) support when available, and synthesize the evidence. The agent decides how to execute the brief. Starting an agent may consume provider credits. Track its work in **Agents** and **Open**.
3. The final report appears when a valid `Research/*.report.json` file is saved. The board reloads changed reports on refresh. **j/k** changes the selection. **Enter** focuses a report. **gx** opens a source or full article. **i** drafts a follow-up. **e** edits the report data. Save with **:w** and return with **:q**.

A report needs a title and summary. This is a small example showing optional fields. The values are illustrative.

```json
{
  "title": "How many test cases have a result?",
  "summary": "The camera case still needs a second reading.",
  "topic": "Bench test",
  "updated": "2026-06-12",
  "findings": ["The first three cases produced readable traces."],
  "questions": ["Does the missing reading repeat?"],
  "bars": [{"label":"Checks","value":3,"total":4}],
  "article": "Research/Review.md",
  "image": "Visuals/Trace.png",
  "caption": "Sensor trace over the first 20 seconds.",
  "sources": [{"title":"Measurements","path":"Research/checks.csv"}]
}
```

Use relative file paths under the workspace. A source can have a public HTTPS `url` instead of `path`. Reports are data and cannot run scripts. Keep JSON files below 256 KiB. Keep longer prose in the article. Choose **gx** to open a trusted local HTML lab in the system browser. Its JavaScript executes there. A desktop Compos user can edit a trusted HTML file with `M-x html-edit`. Edits in that mode save automatically.

### Optional OSINT intelligence fields

Reports may include bounded optional fields that feed both the Research detail view and the **Graph** / **Overview** tabs (every field is optional and validated independently):

- `claims` (max 40): `{ id, text, confidence (0..1), status ("verified"|"disputed"|"unverified"), sources[], counter }`
- `entities` (max 60): `{ name, kind ("person"|"org"|"repo"|"paper"|"asset"|"topic"|"location"), role, org, summary, links[] }` (public HTTPS URLs or workspace-relative paths only)
- `timeline` (max 40): `{ date, event, source }`
- `figures` (max 12): `{ path, caption }` (workspace-relative PNG/JPEG, merged after legacy `image`/`caption`; cycle with **[f** / **]f** and pin with **P**)
- `matrix`: `{ sources[] (max 8), rows[] (max 30 of { claim, cells[], diff }) }` where cells are `"yes"|"no"|"partial"|"unknown"` and `diff` holds `{ left_title, left_quote, right_title, right_quote }`

Use **K** for a floating mini-dossier, **X** to draft a red-team counter-evidence brief, and **G** (outside a docked chat transcript) to draft a target OSINT dossier brief. The **Graph** tab renders an offline, script-free SVG link-analysis graph with `html-preview` when available and a Unicode fallback otherwise.

[Compos Chart](https://github.com/compos-dev/compos-chart) produces SVG. Export the chart as PNG or JPEG for an inline report. Local images in Files use the same [image renderer](MEDIA.md). No remote downloads are required to read a report. Research data stays in its workspace, independent of the model session.

## Meetings and People

- **Meetings** reads a bounded agenda on open and on **r**. The header shows its source and timestamp. A failed refresh keeps the last good local copy. See [Calendar sources](CALENDAR.md) for sign-in and scope details.
- Use **p** on an event to choose an attendee, or **p** on People to search someone else. Check the name and optional organization before confirming. Only these search terms go to Exa. No association is saved until you choose a source, press **s** and confirm the identity.
- Review each suggested URL with **gx**. Press **A** for an exact public LinkedIn, GitHub, X or personal-site URL. This skips the external search. Use **s** to save the link or remove a previously saved source. **Esc** exits results or clears a filter.
- If an invite has no names, search or add a URL from that meeting, select **s** and choose **Save for this meeting locally**. The person appears under **Local prep contacts** for that occurrence. The invitation and attendee list stay unchanged.
- The same meeting can show several distinct people. Ambiguous invite entries remain separate, as do search results for namesakes. A matching mailbox and display name let future invitations show previously confirmed sources. Recheck the linked page for changes in role or affiliation.
- **i** prepares a meeting brief in the composer. Check the names, reviewed URLs and meeting topic before sending it. A saved profile is not proof that the guest will attend. There are no automatic emails, invitations or messages to attendees.

The local cache is under `stdpath('state')/compos.nvim/meetings` and keyed by daemon and group. It is private to the local account and is not encrypted. It contains the agenda and confirmed sources. Search results stay in memory until you leave the results. Calendar replies, tokens and OAuth client files are never stored by this cache. See [public profile lookup](PEOPLE.md) and [Recall](RECALL.md) for details.
