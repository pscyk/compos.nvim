#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
run() {
  printf '\n%s\n' "$1"
  nvim --headless -u NONE -i NONE -n --cmd 'set runtimepath^=.' -l "$1"
}
run tests/config.lua
run tests/md_keys.lua
run tests/inline_region.lua
run tests/inline_view.lua
run tests/inline.lua
run tests/rpc.lua
run tests/workspace_events.lua
run tests/view.lua
run tests/chat_views.lua
run tests/archives.lua
run tests/tool_output.lua
run tests/lifecycle.lua
run tests/file_tree.lua
run tests/file_conflicts.lua
(unset COMPOS_RENDER_MARKDOWN; run tests/markdown_preview.lua)
if [ -n "${COMPOS_RENDER_MARKDOWN:-}" ]; then
  run tests/markdown_preview.lua
fi
run tests/documents.lua
run tests/pdf.lua
run tests/calendar.lua
run tests/people.lua
run tests/media.lua
run tests/explore_source.lua
run tests/explore_view.lua
run tests/catalog.lua
run tests/app_edit.lua
run tests/app_render.lua
run tests/app_media.lua
run tests/app_graphics.lua
run tests/app_layout.lua
# Input dispatch needs the editor loop that script-only -l skips.
run_editor() {
  printf '\n%s\n' "$1"
  nvim --headless -u NONE -i NONE -n --cmd 'set runtimepath^=.' \
    -c "lua local ok, err = xpcall(function() dofile('$1') end, debug.traceback) if not ok then print(err); vim.cmd('cquit 1') end" -c 'qa!'
  printf '\n'
}
run_editor tests/explore.lua
run_editor tests/workspace_tabs.lua
run_editor tests/live.lua
run tests/dashboards.lua
run tests/intel.lua
run tests/osint_research.lua
run tests/cache.lua
run tests/designer.lua
run tests/checklist.lua
run tests/dash_markdown_map.lua
run tests/md_files.lua
(unset COMPOS_RENDER_MARKDOWN; run tests/interactive_markdown.lua)
if [ -n "${COMPOS_RENDER_MARKDOWN:-}" ]; then
  run tests/interactive_markdown.lua
fi
run tests/model_picker.lua
run tests/cockpit_layout.lua
if [ -n "${COMPOS_SNACKS:-}" ]; then
  run tests/file_actions.lua
fi
run tests/question_ui.lua
run tests/live_question_ui.lua
run tests/inbox.lua
run tests/owner.lua
run tests/apply_ui.lua
run tests/permission_ui.lua
if [ "${COMPOS_NVIM_SOCKET:-}" != "" ]; then
  if [ -n "${COMPOS_TEST_DAEMON_PID:-}" ]; then run tests/workspace_events_daemon.lua; fi
  run tests/inbox_daemon.lua
  run tests/tasks.lua
  run tests/chats.lua
  run tests/archives_daemon.lua
  run tests/answers.lua
  run tests/permissions.lua
  run tests/dashboard.lua
  run tests/md_workspace.lua
  run tests/research_flow.lua
  run tests/apply.lua
  run tests/inline_daemon.lua
  run tests/inline_workspace.lua
  run tests/file_conflicts_daemon.lua
  run tests/explore_workspace.lua
  if [ -n "${COMPOS_TEST_DAEMON_PID:-}" ]; then
    run tests/catalog_daemon.lua
    run tests/live_example.lua
    run_editor tests/live_daemon.lua
    run_editor tests/app_edit_daemon.lua
    run_editor tests/app_controls_daemon.lua
    run_editor tests/app_lifetime_daemon.lua
  fi
else
  echo 'Integration tests skipped. Set COMPOS_NVIM_SOCKET to a disposable daemon in a temporary directory.'
fi
