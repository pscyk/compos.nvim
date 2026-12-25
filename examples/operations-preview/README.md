# Operations preview

Run `:ComposDemo` in Neovim to open a three-pane Compos app with four synthetic incidents. This registers the bundled example in your daemon if needed. It leaves your configuration unchanged and contacts no external services.

## Try it

1. In the initial **Checkout timeout** view, the chart shows 41 failed requests between 11:00 and noon UTC. Press `]r` to move to **Stale prices**. Its failures peak two hours later.
2. Press `Ctrl-W l` to focus the middle split. Press `]a` to move to **Resolve** and **Enter** to activate it. The open count drops by one and the service turns green. The chart keeps the recorded failures.
3. Use `]a` to select **Open runbook**, then press **Enter**. The button also works with a mouse. Use `g.` to pick another action or `:ComposKey r` to reopen the issue.

Plain `r`, `o` and `q` keep their Vim meanings. Use `:q` to close one split, `:ComposRefresh` to restore it and `:ComposLiveClose` to leave the app.

The list buffer remembers your selection and changes. Once registered, the app also opens with `:ComposApp operations-preview` or `M-x operations-preview`.

## Adapt it

Copy [operations-preview.scm](operations-preview.scm) and edit `operations-preview-rows` to change a diagnosis or the six hourly counts. Use `M-x load-file` in Compos to load your copy, then reopen the app. The list uses `define-list-mode!`, the detail and metrics pages use `anchor-page!`, and the request diagram and chart are SVG blocks. Compos handles app actions. Neovim renders its buffers and controls.

To test the example without loading it into your personal daemon, run `./scripts/test-daemon.sh tests/live_example.lua` from the repository root.
