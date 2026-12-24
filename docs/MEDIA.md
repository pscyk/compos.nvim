# Document and image previews

Use a local PNG or JPEG for the figure. The preview reads the first frame. Keep the original article or interactive HTML alongside it and link that file from the report. The image renderer accepts no remote URLs, SVG, HTML or executable content.

## What runs where

- **Kitty and Rex** support the [Kitty graphics protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol/). See the [Rex changelog](https://www.superlogical.com/rex/changelog) for the Mac client and server versions. In a direct terminal, the adapter uses the existing [image.nvim](https://github.com/3rd/image.nvim) setup. Configure its Kitty backend and the `magick_cli` processor. No second image plugin is needed.
- **Other terminals**, headless clients and multiplexers use a colored half-block preview. Each cell carries two samples, so fine labels can be hard to read. Retain an informative caption and the underlying data.
- Both paths require ImageMagick 7 (`magick` on the Neovim host). Check the active route with `:lua print(require('compos.media').available())`. A direct Rex terminal normally sets `TERM_PROGRAM=rex`. An overlapping floating window can temporarily hide an image when image.nvim's overlap handling is enabled.

## Files

- **Markdown** uses the public `render` API from [render-markdown.nvim](https://github.com/MeanderingProgrammer/render-markdown.nvim) and the Markdown Tree-sitter parsers. Without the plugin, the built-in dashboard renderer handles Markdown. See [Markdown actions](MARKDOWN.md) for source editing, tasks and agent questions. The read-only preview keeps the document separate from the board, has no edit-time filetype events, and does not download linked images.
- **HTML** uses macOS WebKit in a private, offscreen view. The local installer builds the helper with `xcrun swiftc`. No browser profile is opened. Preview supports UTF-8 documents up to 2 MiB and 512 screens. It displays inline CSS and data images. Scripts, navigation, local file loads and external requests are blocked. WebKit lays out the document in memory and the helper paints only the requested viewport. If rendering is unavailable, the pane shows the HTML source. Press **P** to switch views and **gx** to open the file in the default browser.
- **PDF** uses [Poppler](https://poppler.freedesktop.org/). Install it with `brew install poppler` on macOS. The adapter verifies a local file up to 32 MiB and sends its bytes to `pdfinfo`, `pdftotext` and `pdftoppm`. It renders a single page at a time. Encrypted documents require an external reader. Image-only pages have no text layer. Use **P** for text when available, or **gx** for the external viewer.

Use **[p** and **]p** to move through HTML screens and PDF pages. The right end of the header shows your position. Moving to another file cancels the pending page request. For Markdown and HTML, **Enter** opens the actual file for editing. For PDFs, **Enter** focuses the preview. **Tab** also focuses the preview on a narrow screen.

## Rendering contract

The controller resolves the workspace path and reserves blank detail-buffer lines. After painting the buffer, call `require('compos.media').show(win, buf, path, first_line, height)`. The line is one-based. Supply the same arguments on later renders, including after resizing or reentering a tab. Unchanged requests reuse the existing placement. The method returns `true, backend` when scheduled, or `nil, reason` if refused. Call `clear(win)` when switching away from an image.

For a document page, supply the generated PNG bytes as a sixth argument. This uses the same image placement and cleanup. The original HTML or PDF is never sent to ImageMagick.

For local image files the adapter checks the extension, file identity, regular-file type, size and signature. The input limit is 16 MiB and 8,192 pixels on either axis. Decoding uses explicit raster formats on stdin with resource and time limits. Large images may exceed the decode budget even under the input limit. The native backend receives a private PNG snapshot stripped of metadata, with dimensions limited to 2,048 by 1,536 pixels. Replacing or clearing a figure drops its placement and snapshot. The user's original stays unchanged.

Run `nvim --headless -u NONE -i NONE -n --cmd 'set runtimepath^=.' -l tests/media.lua` for local fixture tests. In a graphical terminal also open a real figure, navigate to another tab and return, then verify only the new selection is visible and the cursor is still in the original pane.
