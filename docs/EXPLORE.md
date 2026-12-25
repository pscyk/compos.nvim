# Visual workspaces

Open a project with `:ComposFolder`. Run `:ComposExplore` to browse its collection. You can also press **gV** in a workspace. To start from a brief, try this command in the project.

```vim
:ComposExplore Plan three days in Phuket with a photo for each stop, map pins, Wikipedia links and a rainy-day alternative
```

This opens an editable agent draft. Review the destination, wording and scope, then press **Ctrl-S** to send. Compos needs a connector with suitable file and research tools to gather photos and write the document. You can also press **e** to start the file yourself. An empty workspace has no itinerary until you or the agent writes one.

## Try the included example

Copy [the Phuket example](../examples/phuket) to a writable directory. Keep its `Dashboard` folder, images and field notes together. The standalone installer includes this example at `~/.local/share/compos.nvim/current/examples/phuket`. The default lazy.nvim install includes it at `~/.local/share/nvim/lazy/compos.nvim/examples/phuket`. From that directory, run `:ComposFolder`, choose a name if prompted and press **gV**. The trip is a sample plan with four local photographs. Looking through it requires no model calls or live searches.

On a wide terminal the list is on the left, the selected entry in the center and the agent chat on the right. In a narrow window use **Backspace** to show the index, then **Enter** to return to the entry. On short terminals the gallery uses a counter and caption to leave room for links.

| Key | Action in the index or entry |
| --- | --- |
| **j**, **k** | Choose an item in the index. In the center these are ordinary vertical motions. |
| **[i**, **]i** | Switch items from either pane. |
| **Enter** | Focus the selected entry, follow a resource under the cursor, select a thumbnail or open the main image. |
| **[f**, **]f** | Switch photographs. Click a thumbnail to jump to it. |
| **gx** | Pick a map, article, local note or other resource. |
| **i** | Draft a change for this item. The draft identifies the visible photo by caption and filename. |
| **gD** | Draft a request for the full collection. |
| **e** | Edit the source at this entry. Save with **:w** and return with **:q**. |
| **gO** | Go back to the normal workspace overview. |

The collection refreshes from disk with the workspace. Selection follows a heading across reordering. The active photo follows its path. Agent questions and permissions continue to use the normal Compos inbox. Viewing an entry never makes a booking, changes a calendar or opens a website.

## Author a collection

Use `Dashboard/explore.md` inside the workspace, alongside any existing `Dashboard/dashboard.md`. A single `#` title and introduction describe the collection. Each `##` heading creates an item. Put a short status in bold below the heading and separate it from the body with a blank line.

```markdown
# Lab visits

Two stops near the coast.

## Phuket Old Town
**Day 1** · Morning walk

Location: 7.885714, 98.387558
Wikipedia: Phuket Old Town

![Street scene](images/shopfronts.jpg)
[[Field notes]]
[Phuket province](https://en.wikipedia.org/wiki/Phuket_province)

Keep the afternoon free.

## Afternoon
**Optional** · Pick a second stop

Add a photo or a link once the plan is settled.
```

- **Pictures** use workspace-local PNG and JPEG files. Relative paths resolve from the Markdown file. A remote image address is an ordinary resource link. The renderer makes no background web requests.
- **Maps** use decimal latitude followed by longitude. Valid coordinates add Google Maps and OpenStreetMap links. The interactive map opens in your browser. An offline map image can also appear as a gallery photo.
- **Articles and notes** use `Wikipedia: Article title`, normal HTTPS Markdown links, or `[[Field notes#Heading|Label]]` for a local Markdown note. Links to missing or out-of-workspace files stay inactive.
- **Research** can use the same layout. Give each experiment an item, use local plots as gallery photos, and link its paper and notebook. Locations are optional.

For smooth navigation keep the document under 32 KiB, 2,048 lines, 100 items and 256 explicit links or images. An item can display eight pictures and 24 resource links. Code examples in fenced blocks stay inert.

See [preview requirements](MEDIA.md) for terminal support. Direct Kitty and Rex sessions use image.nvim with ImageMagick. Multiplexers and text-only terminals use a lower-resolution half-block preview. Run `:checkhealth compos` to inspect the active backend.
