# Work from Markdown

Compos keeps each workspace's tasks, agent conversations, model choices and approvals. Neovim gives you a cursor and text objects to decide which part of a document to act on. No special markup is required.

Open a workspace with `:ComposFolder`, then press **gO** for Overview. If there is no dashboard, **gD** drafts a design request. Review it and press **Ctrl+S** to send. You can also create `Dashboard/dashboard.md` yourself. To work with a regular note, select it in **Files** and press **Tab** to focus its preview.

## Try it on a research result

Move to an experiment row. Press **K** to read the record, see its current Compos owner and inspect a few lines from a linked note. **K** again closes the preview. A link such as `[run log](../runs/19.md#L42)` anchors the excerpt and opens at line 42. Web links are listed without downloading their contents.

![The selected trial, its linked task, the active agent and the supporting note in Neovim](markdown-peek.png)

To compare two runs, press **V**, **j**, **g!**. The composer quotes the selected records with their column names. Check the source lines and the destination in the header. Type a question such as “Why did the second fold improve?” and press **Ctrl+S** when ready. Normal-mode **M** changes the draft model where supported. **Esc** followed by **q** hides the draft without sending.

![Two Markdown records quoted together in an editable question beside the document](markdown-ask.png)

Both images are terminal captures of a synthetic workspace with a scripted assistant.

## Keys

| Intent | Interaction |
| --- | --- |
| Find actions | **g.** or right-click a record. The status line follows the cursor. |
| Ask about the current record | **i** on a row, paragraph, heading or checklist item. A heading can include its section. |
| Ask about a motion | **g!iw** quotes a word, **g!ip** a paragraph and **g!_** the current logical row. You can also select text or rows first, then press **g!**. |
| Make a task | **g+** proposes a title for the current record or a selection. Confirm the title to save a workspace task with the source reference and quote. **g+** reopens a linked task. |
| Work with an agent | **gm** on the linked row reopens the existing owner. An unassigned open task offers a confirmation before dispatch. **q** on the linked board goes back to the document. |
| Check progress | **Enter** on a checkbox changes the actual Markdown file. **[x** and **]x** jump between unchecked items. The checkbox and the Compos task have independent states. |
| Navigate | **go** picks a heading. **[[** and **]]** jump between sections. In Overview, **Enter** or **za** folds a heading and **zM** or **zR** folds or opens all sections. |
| Follow a link | **gx** opens a link. **gf** limits the choice to local files and anchors. **e** opens the actual source at the selected line. **gy** yanks the Markdown to the unnamed register. |
| Work with a table | In Overview, **gs** sorts by the current column. Repeat to reverse. **gS** filters one table. **Esc** restores source order. Sorting and filtering never rearrange the file. |
| Propose a change | **Enter** on a table value or **g=** on a row opens an editor. Review the inline change. **ga** applies it, **gX** discards it and **gy** copies the proposed line. Escape leaves the proposal alone. |
| Undo or redo a document change | **u** and **Ctrl+R** operate on recent local Markdown changes. They never undo a task, chat or other external action. |
| Keep working with Compos | **gp** pins a workspace chat, **gb** opens questions and permissions, **gK** opens the existing Overview dossier action. Standard task and file management keys remain on their own boards. |

## What gets sent or saved

- A selection opens a draft. The quote is visible and editable. An unchanged quote alone cannot be sent. A pinned, eligible workspace chat is the target when available. Otherwise the composer labels a new chat. It will not reroute a draft to a different owner.
- Character selections use the visible text. Whole rows use the original Markdown, including the table header when applicable. Multi-row quotes follow the current display order. Excerpts longer than about 4 KB are marked as truncated.
- Only a user-requested edit touches the source file. Editing checks the workspace path, source revision, unsaved changes and file identity. When a pending edit conflicts with a new save, copy or discard it and reselect the current line. Use the source editor for multiline changes or a truncated preview.
- Linked records are ordinary Compos tasks. Their notes contain a reference and a quote, so a uniquely matching row can move without losing the link. Ambiguous matches require manual review. Checking a document box never dispatches an agent, completes an application or grants a permission.

The interaction model follows the [Compos workflow demo](https://compos.svs.io/#how) and its [workspace and agent features](https://compos.svs.io/#features). The terminal client uses the existing local Compos RPC and Neovim APIs. The document itself stays plain Markdown.

## Customize shortcuts

Put `markdown = { keys = { ask = 'gQ', peek = false } }` in your plugin options to use **gQ** for motions and selections and release **K**. Use `markdown = { keys = false }` to turn off all extra document shortcuts. Core controls such as **i**, **e**, **u** and **Enter** remain available. On a pending change **Enter** opens the review menu, even on a checkbox or link.

See [all key names and defaults](../doc/compos.nvim.txt) or `:help compos-markdown`. Use distinct mappings. Setup rejects conflicts with other configured actions and reserved dashboard keys.
