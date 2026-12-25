-- Real Neovim panes and mappings. No desktop, model, prompt or RPC.
local c, tasks, chats = require('compos'), require('compos.tasks'), require('compos.chats')
local state, live = require('compos.state'), require('compos.live_questions')
local api = vim.api
local group = { id = 'grp:one', name = 'Lab', dir = '' }
local chat = {
  id = 'chat:1',
  group = group.id,
  kind = 'question',
  title = 'Waiting chat',
  state = 'blocked',
  attention = true,
  message = 'Which option?',
  text = 'Transcript',
}
local q = {
  id = 81,
  slug = 'chat-1',
  question = chat.message,
  answers = { 'Cancel', 'Two ✓' },
  revision = string.rep('a', 64),
}
chat.live_question = q
local other = { id = 'chat:2', group = group.id, title = 'Unrelated chat', state = 'idle' }
local inbox_revision = q.revision
local function unexpected()
  error('Unexpected write')
end
require('compos.rpc').request = unexpected
require('compos.permissions').respond = unexpected
require('compos.answers').send = unexpected
chats.send = unexpected
state.load = function()
  return { groups = {} }
end
state.save = function() end
tasks.list = function(cb)
  cb(nil, { group })
end
tasks.list_tasks = function(_, cb)
  cb(nil, {}, {}, {
    {
      group = group.id,
      kind = 'live',
      id = chat.id,
      detail = chat.message,
      title = chat.title,
      revision = inbox_revision,
    },
  })
end
chats.list = function(_, cb)
  cb(nil, { chat, other })
end
chats.read = function(_, id, cb)
  cb(nil, vim.deepcopy(id == chat.id and chat or other))
end

local sent, picker, input = {}
live.respond = function(gid, id, ask, answer, cb)
  assert(gid == group.id and id == chat.id and vim.deep_equal(ask, q))
  sent[#sent + 1] = answer
  cb(nil, { delivery = 'sent' })
end
vim.ui.select = function(options, opts, cb)
  picker = {
    options = options,
    opts = opts,
    choose = function(i)
      cb(options[i], i)
    end,
  }
end
vim.ui.input = function(_, cb)
  input = cb
end

local function press(key)
  local map = vim.fn.maparg(key, 'n', false, true)
  assert(map.callback, key)
  map.callback()
end
local function detail()
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local buf = api.nvim_win_get_buf(win)
    if vim.b[buf].compos_pane == 'detail' then
      return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
    end
  end
end

vim.o.columns, vim.o.lines = 172, 46
c.setup({ question_notifications = false, refresh_ms = 60000, chat_ms = 60000 })
c.open(group.name, 'Agents')
assert(not picker and not input and #sent == 0)
assert(
  detail():find('LIVE QUESTION')
    and detail():find('• Cancel', 1, true)
    and detail():find('• Two ✓', 1, true)
)
press('<C-c>')
assert(not picker and #sent == 0)
press('i')
assert(picker.opts.prompt:find(q.question, 1, true))
assert(picker.opts.format_item(picker.options[3]):find(q.answers[2], 1, true))
picker.choose(nil)
picker.choose(3)
press('i')
picker.choose(1)
press('i')
picker.choose(4)
input(nil)
input('ignored')
assert(#sent == 0)
press('i')
q.revision = string.rep('b', 64)
c.refresh()
picker.choose(2)
assert(#sent == 0, 'Replacement inherited an old selection')
press('i')
picker.choose(4)
q.answers[2] = 'Changed while typing'
c.refresh()
input('unsent')
assert(#sent == 0)
press('i')
picker.choose(2)
picker.choose(3)
assert(#sent == 1 and sent[1].index == 1, 'A choice labelled Cancel is distinct from the cancel action')
press('i')
picker.choose(4)
input('A typed response')
assert(#sent == 2 and sent[2].text == 'A typed response')

-- Inbox and chat snapshots come from different reads. Opening a replacement
-- must never target the selected row's old revision or a different chat.
picker = nil
press('gb')
press('<CR>')
assert(not picker)
inbox_revision = q.revision
c.refresh()
press('gb')
press('<CR>')
assert(picker and #sent == 2)
picker.choose(3)
assert(#sent == 3 and sent[3].index == 2)
press('i')
c.close()
picker.choose(3)
assert(#sent == 3)
print('Live question choices, typed replies, cancellation, stale picks and inbox routing passed')
