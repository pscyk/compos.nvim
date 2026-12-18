# Figures in a workspace

Use a local PNG or JPEG for the figure. The preview reads the first frame. Keep the original article or interactive HTML alongside it and link that file from the report. The image renderer accepts no remote URLs, SVG, HTML or executable content.

## What runs where

- **Kitty and Rex** support the [Kitty graphics protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol/). See the [Rex changelog](https://www.superlogical.com/rex/changelog) for the Mac client and server versions. In a direct terminal, the adapter uses the existing [image.nvim](https://github.com/3rd/image.nvim) setup. Configure its Kitty backend and the `magick_cli` processor. No second image plugin is needed.
- **Other terminals**, headless clients and multiplexers use a colored half-block preview. Each cell carries two samples, so fine labels can be hard to read. Retain an informative caption and the underlying data.
- Both paths require ImageMagick 7 (`magick` on the Neovim host). Check the active route with `:lua print(require('compos.media').available())`. A direct Rex terminal normally sets `TERM_PROGRAM=rex`. An overlapping floating window can temporarily hide an image when image.nvim's overlap handling is enabled.

## Rendering contract

The controller resolves the workspace path and reserves blank detail-buffer lines. After painting the buffer, call `require('compos.media').show(win, buf, path, first_line, height)`. The line is one-based. Supply the same arguments on later renders, including after resizing or reentering a tab. Unchanged requests reuse the existing placement. The method returns `true, backend` when scheduled, or `nil, reason` if refused. Call `clear(win)` when switching away from an image.

The adapter checks the extension, file identity, regular-file type, size and signature. The input limit is 16 MiB and 8,192 pixels on either axis. Decoding uses explicit raster formats on stdin with resource and time limits. Large images may exceed the decode budget even under the input limit. The native backend receives a private PNG snapshot stripped of metadata, with dimensions limited to 2,048 by 1,536 pixels. Replacing or clearing a figure drops its placement and snapshot. The user's original stays unchanged.

Run `nvim --headless -u NONE -i NONE -n --cmd 'set runtimepath^=.' -l tests/media.lua` for local fixture tests. In a graphical terminal also open a real figure, navigate to another tab and return, then verify only the new selection is visible and the cursor is still in the original pane.
