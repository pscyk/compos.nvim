# Public profile lookup

Choose a meeting attendee and review their public name before searching. Add an organization only when you know it belongs to them. If the invitation shows only an email address, supply a name first. Compare the listed work and source URLs before confirming a candidate. Similar names and matching handles are weak evidence, especially when a handle is common.

The lookup module uses the existing `curl` executable. Without a key it uses [Exa's hosted MCP](https://exa.ai/docs/get-started/exa-mcp), which has a free rate limit. It requests the web search tool on demand and installs no server. With `EXA_API_KEY` in Neovim's environment it uses the [Exa Search API](https://exa.ai/docs/reference/search). This can consume API credits. To check the active option without displaying credentials, run `:lua print(require('compos.people').provider())`.

One search sends up to four requests, spaced one second apart. It asks for professional profiles, GitHub accounts, personal sites and X accounts. A rate-limit or authentication refusal stops queued queries. The keyed API uses category and domain filters. The keyless service gets equivalent instructions in its search text. Public indexing varies by source. Missing evidence does not establish that a profile does not exist.

Only the supplied name and optional organization go into query text, along with the generic search instructions. The module does not send invite addresses, event descriptions, meeting links, notes or local files. Queries and credentials go through the subprocess's standard input. The module never logs raw responses, opens the pages automatically or acts on their text.

A personal site suggestion needs a homepage or bio URL and evidence linking it to the name, such as a matching domain or a first-person introduction. Conference and directory pages remain separate sources. A site label is a lead to check. A missing X profile stays blank even when another site reports the person's username.

If you already know a profile, attach its direct HTTPS URL without searching. Accepted URLs include individual LinkedIn pages under `/in/`, GitHub and X user pages, and personal homepages or About pages. Remove login links, credentials, private tokens and fragments. Common tracking parameters are discarded.

Each suggestion retains its source URL. Separate URLs are kept separate, even when they show the same name. A GitHub repository or X post cannot stand in for a profile. Titles, snippets and listed roles come from the index and might be stale. Treat them as untrusted information and verify the source page.

## Neovim interface

```lua
local people = require('compos.people')
local cancel = people.search({ name = 'Ada Fictional', organization = 'Red Planet Ltd' },
  function(err, matches, warning)
    if err then return vim.notify(err, vim.log.levels.WARN) end
    if warning then vim.notify(warning, vim.log.levels.WARN) end
    vim.notify(('%d suggestions to review'):format(#matches))
  end)
```

The callback runs on Neovim's main loop. An empty list means no matching pages passed validation. A warning means some searches failed. Calling `cancel()` stops outstanding requests and suppresses the callback. Each result has `name`, `bio`, and `sources` (a list of URL strings). Optional fields are `role`, `organization`, `linkedin`, `github`, `x` and `website`. The module keeps no disk cache. Calling `people.manual(url)` returns a local `{title, url}` source or `nil, reason` and never contacts the site.

Run `nvim --headless -u NONE -i NONE -n --cmd 'set runtimepath^=.' -l tests/people.lua` from the repository root. The test replaces the process launcher and uses fictional data.
