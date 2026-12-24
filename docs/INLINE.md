# Ask about a selection while editing

Open a file in a workspace with **Enter** in Files or **e** from a Markdown preview. Stay in your ordinary, editable Neovim buffer. Select two rows with **Vj**, press **g!**, and type your question. The prompt names the workspace, file and line range. Press **Ctrl-S** to send it, or **Esc** then **q** to cancel.

A real Compos agent answers below the selection. Keep typing elsewhere. The reply moves with the selected passage without entering the file, changing undo history or pulling focus back from another window.

## Starting a request

| Input | Source |
| --- | --- |
| `g!iw` or `g!ip` | Word or paragraph under the cursor |
| `g!!` or `3g!!` | Current line or three lines |
| Visual `g!` | Selected characters or lines |
| `:ComposInline` | Current line, with a question prompt |
| `:12,18ComposInline What is the assumption here?` | Send a question directly about lines 12 through 18 |

Every `:ComposInline` range sends whole lines, including `:'<,'>ComposInline` from Visual mode. To ask about only the selected characters, press **g!** while the selection is active.

The source is the current buffer, including unsaved edits. A blank line is an insertion point. Use a character or line selection of at most 16 KiB. Blockwise selections are unsupported. No text goes to an agent until you submit a prompt or explicitly provide a question to the command.

Files opened outside the dashboard can use the command directly. The client resolves the most specific registered workspace containing the file. Use `:ComposFolder` to register a missing directory. An unnamed draft or a tie asks you to choose a workspace. Compos routes the model, keeps the transcript, and can provide its own context and tools. An inline prompt requests a text answer. Your daemon's existing tool permissions still apply.

## Working with an answer

Press **g.** or run `:ComposReply` to see available actions. The same actions work by name.

| Action | Behavior |
| --- | --- |
| `follow` | Continue the same chat. Add a question to send directly, such as `:ComposReply follow What would change on cotton?` |
| `chat` | Open this exact conversation in Agents. Use the normal question and permission controls there. |
| `view` | Read a longer response in a scrollable window. Press **q** to close. |
| `edit` | Revise the suggested text locally. **Ctrl-S** updates the suggestion. The file and agent transcript stay as they were. |
| `insert` | Insert below the selection or fill an empty line. |
| `replace` | Replace only the selected characters or lines. |
| `copy` or `code` | Copy the answer or a complete fenced code block into the unnamed register. |
| `toggle` | Collapse or expand the preview. |
| `stop` | Interrupt this turn. Available partial text stays readable. |
| `refresh` | After a failed read, check the existing turn again. |
| `dismiss` | Remove the local preview. The conversation remains in Agents. |

Insertion and replacement are single undoable edits. **u** reverses an edit and **:w** saves it. Only a complete answer against unchanged text can be inserted or substituted. Check the result before saving.

When you edit the quoted lines you will see **Source changed**. Choose **follow** to inspect the exact difference. **Enter** includes it in your follow-up, **q** cancels. If Neovim has lost the range, make a new selection. If a follow-up fails, use `:ComposReply chat` to inspect the original conversation. If delivery of the first message is uncertain, check the workspace’s Agents list before sending again. **Refresh** checks an acknowledged turn after a read failure. It never retries a send.

One inline conversation can be visible in each buffer. Starting another question after completion replaces that preview. Dismissing a turn, unloading a file or quitting Neovim leaves daemon work running. Choose **stop** first to cancel. Reopening a file does not recreate its previous virtual lines.

## Keyboard preferences

The shortcuts attach only to files opened through Compos and buffers where you explicitly start an inline request. An existing user mapping wins. Regular editor motions including **K**, **gm** and **ga** remain available. The dashboard preview has its own [Markdown shortcuts](MARKDOWN.md).

Set any shortcut to `false`, or set `inline.keys = false` for commands and plug mappings only. Use the following inside your plugin options.

```lua
inline = {
  enabled = true,
  keys = { ask = 'g!', line = 'g!!', menu = 'g.' },
  max_lines = 10,  -- includes the header and action hint, from 3 to 40
  poll_ms = 350,   -- running turns, at least 100
},
```

To opt into a personal shortcut before opening any dashboard, map a plug target in your own Neovim config. Lazy.nvim can load the plugin on the first use.

```lua
vim.keymap.set({ 'n', 'x' }, '<leader>iq', '<Plug>(ComposInlineAsk)')
vim.keymap.set('n', '<leader>il', '<Plug>(ComposInlineLine)')
vim.keymap.set('n', '<leader>ir', '<Plug>(ComposInlineReply)')
```
