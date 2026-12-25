# Concurrent edits in workspace files

Files opened for editing through Compos use regular Neovim buffers. The plugin remembers the disk revision at open and after each successful read or save. While the file is active, Compos checks for filesystem changes and unsaved edits in the daemon. A warning appears when a conflict is detected. Your cursor, selection and edited text stay in place.

## When someone else edits the file

1. Run `:ComposConflict diff`. The read-only window compares your current buffer against disk and, when available, the unsaved Compos buffer. Removed lines come from Neovim. Added lines come from the named snapshot. Press **q** to close it.
2. If your Neovim buffer is clean, run `:ComposConflict reload` to read the current disk file. If Compos has unsaved changes, save or resolve them in Compos first.
3. If you have local edits, merge the parts you want in your original buffer. After reviewing the current disk revision, use `:ComposConflict resolve` to acknowledge it. Then save normally with `:write`. Neovim can still show its own timestamp confirmation. If someone changes the disk file again, review the new revision first.

You can always preserve a separate copy with `:write path/to/new-copy.md`. This leaves your original buffer and its conflict checks in place. Use `:saveas path/to/new-copy.md` to keep editing under a new name. The check ends when the buffer changes names.

| Buffer command | Effect |
| --- | --- |
| `:ComposConflict` or `:ComposConflict check` | Check both editors and the source path. |
| `:ComposConflict diff disk` | Compare with disk, or the last readable disk snapshot if the path is gone. |
| `:ComposConflict diff compos` | Compare with the daemon's unsaved text. |
| `:ComposConflict reload` | Reload a regular file when both editors are clean. |
| `:ComposConflict resolve` | Acknowledge the exact disk revision shown in the diff. This performs no write. |
| `:ComposConflict resolve external` | Acknowledge the disk metadata after comparing a large or binary file elsewhere. |

When a version cannot be compared as text, the diff window shows available metadata and states that no text was compared. Inspect the file separately and run `:ComposConflict resolve external` only after deciding what to keep. A newer disk revision requires a fresh comparison. Neither resolution command saves or discards a buffer.

If the file was moved or deleted, the plugin blocks writes to the old path. Save local edits under a new name and reopen the intended file through Files. New files use the same checks from the moment they open. Explore creates its Dashboard directory only on the first save to the original path, after checking for disk and Compos edits. Writing a copy elsewhere leaves the original draft uncreated.

## Scope and limits

- The command is buffer-local. The plugin adds no normal-mode keys. A background check never opens a diff or writes a file. Neovim's own `autoread` behavior for clean buffers still applies.
- The disk check compares file identity, size, modification time and change time. Diffs use text snapshots up to 512 KiB per version. The plugin asks for the daemon's unsaved text only when requesting a diff that includes it.
- A save waits up to 180 ms for a local daemon recheck. When the daemon is unreachable, normal writes can proceed if the disk revision still matches and no known Compos edit is pending. Use `:ComposConflict check` after reconnecting. An edit that began while disconnected may be unknown.
- Neovim performs normal writes with its usual formatting hooks, options and encoding. The editor does not lock the file. Another writer can still act between the last check and the actual write. Commands that bypass Neovim autocommands, external writers and plugins that implement their own `BufWriteCmd` can bypass these checks.
