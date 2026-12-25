# Operations preview

Run `:ComposDemo` in Neovim to open a three-pane Compos app with four synthetic incidents. This registers the bundled example in your daemon if needed. It leaves your configuration unchanged and contacts no external services.

## Try it

1. Use **j/k** to select **Checkout timeout**. The chart shows 41 failed requests between 11:00 and noon UTC.
2. Move to **Stale prices**. Its failures peak two hours later. Press **o** to open the runbook.
3. Press **r** or click **Resolve**. The open count drops by one and the service turns green. Press **r** again to reopen it. The chart keeps the recorded failures.

The list buffer remembers your selection and changes. Once registered, the app also opens with `:ComposApp operations-preview` or `M-x operations-preview`.

## Adapt it

Copy [operations-preview.scm](operations-preview.scm) and edit `operations-preview-rows` to change a diagnosis or the six hourly counts. Use `M-x load-file` in Compos to load your copy, then reopen the app. The list uses `define-list-mode!`, the detail and metrics pages use `anchor-page!`, and the request diagram and chart are SVG blocks. Compos handles key bindings, clicks and rendering.

To test the example without loading it into your personal daemon, run `./scripts/test-daemon.sh tests/live_example.lua` from the repository root.
