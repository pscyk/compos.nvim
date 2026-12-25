# Answer a waiting agent

When an agent pauses mid-turn, open its chat in **Agents**. The **LIVE QUESTION** card shows the question and its original choices. Press `i` to open the answer picker. You can also select the matching **Live chat** row in `:ComposInbox` and press Enter.

- Select a quoted choice to send that exact answer to the waiting agent.
- Choose **Type an answer…** to enter your own text. Press Enter to send it. This works even when the agent offers no choices.
- Choose **Cancel**, dismiss the picker or leave the input blank to keep the question pending.

Compos 0.9.46 removes the question card after you answer. Compos 0.9.47 keeps the answer on the card and reserves the exact lowercase text `cancelled` as a transcript marker. The picker leaves that value unsent on both versions. Choose another label or use a differently worded answer.

Opening a card sends nothing. Sending an answer lets that agent continue. Check its transcript to see what happened. A delivery acknowledgement alone cannot confirm that the agent completed its work.

A filed task question still opens an editable draft with `i`. Use `Ctrl+S` to review it. For a permission, use `Ctrl+C` and review the one-time grant or denial. Answering a question never changes the permission policy.

## When a card changes

If a request changes or disappears, refresh and check the current chat. Neovim can answer a live question only when Compos reports one matching open card on the requesting agent. An old transcript, a chat marked blocked without a verified card, or a desktop-only prompt cannot trigger an answer. Use desktop Compos for unresolved cases. If a connection fails during submission, check the transcript before trying again.

## Daemon operation

`compos.chats.list` and `compos.chats.read` expose `chat.live_question` with the native request ID, agent slug, prompt, ordered answers and revision. The inbox carries a preview and the revision without the choices. An explicit response uses `compos.live_questions.respond(group_id, chat_id, question, answer, callback)`. Supply either `{ index = 2 }` for the second native choice or `{ text = "Custom reply" }` for typed text.

Neovim clients share a daemon lock for question replies, one-time permission decisions and inline cancellations in the same workspace. This lets a second response see that the first already resolved the request. Desktop actions can still occur independently.

The daemon resolves the unique live chat and checks its workspace, runtime owner, pending question, session, turn, buffer and unanswered transcript block. It compares the entire displayed payload and revision, then calls Compos’s [native question responder](https://github.com/svs/compos/blob/v0.9.47/scheme/stdlib/agent/agent.scm#L657-L665) using the current native ID. It never sends an ordinary chat message, opens a desktop window, restarts an agent or retries a write.
