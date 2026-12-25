# Phuket field notes

Run `:ComposDemo notes`. The left pane shows a local photograph and links to Wikipedia and Google Maps. The right pane opens in Normal mode on an editable note.

1. Type `gg0ciwAzure` and press Esc to change the first word. Try `u` to undo and Ctrl-R to redo.
2. Run `:w` to save the note in the running Compos daemon. Close the app with `:ComposLiveClose`, then run `:ComposDemo notes` again. Your edit stays in the scratch buffer.
3. Press Ctrl-W h to focus the photo pane. Press `]a` once for Wikipedia or twice for Google Maps, then Enter to open the selected link in your browser. Ctrl-W l returns to the note.

The example starts no agents and writes no document to disk. Only opening a web link needs a network connection. The photo has a text alternative for terminals without graphics.

## How it works

[The Scheme app](field-notes.scm) draws the reference page with `anchor-page!` and seeds the note only on first use. `apply-layout!` places the panes side by side and gives focus to the note. To load it manually in Compos, load the Scheme file, call `(nvim-field-notes-photo! PATH)` with the absolute path to [longtails.jpg](../phuket/Dashboard/images/longtails.jpg), then run `M-x nvim-field-notes`.

Photograph by 小 葵, [CC0 1.0](../phuket/README.md#photographs). The map covers Phuket province. The exact camera location is unknown.
