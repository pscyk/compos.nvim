# Reuse successful workflows

[Recall](https://github.com/compos-dev/compos-recall) retrieves learned Scheme functions and command-palette phrases. A related request can carry a hint for the model to check. The visible transcript keeps the original message. The Neovim client includes this hint for ordinary prompts and explicit task assignments. Question answers and permission choices bypass the lookup.

Install the dependency before Recall in your Compos configuration.

```scheme
(use-package 'fast-code 'repo "compos-dev/compos-fast-code")
(use-package 'recall 'repo "compos-dev/compos-recall")
```

The package default is the Driver preset. The daemon setting `(set! agent-recall 'all)` includes ordinary chats. Setting it to `'off` disables matching by default. Per-chat on/off settings override the default. Open `M-x fast-learned` in desktop Compos to inspect the learned functions.

Retrieval and learning are separate. Loading Recall never mines the user's old chats. Creating a reusable function from a successful run is a separate teaching operation that can invoke an external model and store executable Scheme. Review any source material and use only general procedures that are safe to share across workspaces. Keep private answers, raw tool results and access tokens out of recipes. The Neovim client does not schedule teaching or run retrieved functions on its own.
