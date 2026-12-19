-- nvim --headless -u NONE -i NONE -n --cmd 'set rtp^=.' -l tests/model_picker.lua
local compos = require('compos')
local controller = require('compos.controller')
local layout = require('compos.layout')
local tasks = require('compos.tasks')
local chats = require('compos.chats')
local state = require('compos.state')

require('compos.rpc').request = function()
  error('Unexpected daemon request')
end
state.load = function()
  return { groups = {} }
end
state.save = function()
  return true
end

local grp = { id = 'grp:m', name = 'Research', dir = '' }
local live_chat = {
  id = 'chat:m1',
  title = 'Dashboard Designer',
  state = 'idle',
  connector = 'claude-code',
  model = 'claude-sonnet-4-6',
  effort = 'medium',
}
local arch_chat = {
  id = 'archive:old.chat',
  title = 'Old thread',
  state = 'archived',
}
local chat_rows = { live_chat, arch_chat }

tasks.list = function(cb)
  cb(nil, { grp })
end
tasks.list_tasks = function(_, cb)
  cb(nil, {})
end
chats.list = function(_, cb)
  cb(nil, chat_rows)
end
chats.read = function(_, id, cb)
  for _, row in ipairs(chat_rows) do
    if row.id == id then
      return cb(nil, vim.tbl_extend('force', {}, row, { text = 'Hello' }))
    end
  end
  cb('Missing chat')
end

local mock_info = {
  id = live_chat.id,
  title = live_chat.title,
  connector = 'claude-code',
  model = 'claude-sonnet-4-6',
  effort = 'medium',
  preset = '',
  turn_active = false,
  efforts = { 'low', 'medium', 'high' },
  default_effort = 'medium',
  connectors = {
    {
      name = 'claude-code',
      current = true,
      models = {
        {
          id = 'claude-sonnet-4-6',
          label = 'Sonnet 4.6',
          efforts = { 'low', 'medium', 'high' },
          default_effort = 'medium',
        },
        {
          id = 'claude-opus-4-6',
          label = 'Opus 4.6',
          efforts = { 'medium', 'high', 'max' },
          default_effort = 'high',
        },
      },
    },
    {
      name = 'codex-app-server',
      current = false,
      models = {
        {
          id = 'gpt-6.3-astra',
          label = 'GPT 6.3 Astra',
          efforts = { 'medium', 'high', 'xhigh' },
          default_effort = 'high',
        },
      },
    },
  },
  presets = {
    { name = 'deep-review', connector = 'codex-app-server', model = 'gpt-6.3-astra', effort = 'xhigh' },
  },
}

local set_calls = {}
chats.model_options = function(gid, id, cb)
  assert(gid == grp.id)
  if vim.startswith(id, 'archive:') then
    return cb('Restore archived chats in Compos before changing their model.')
  end
  cb(nil, vim.deepcopy(mock_info))
end
chats.set_model = function(gid, id, opts, cb)
  assert(gid == grp.id and id == live_chat.id)
  set_calls[#set_calls + 1] = vim.deepcopy(opts)
  if opts.preset == 'deep-review' then
    live_chat.connector = 'codex-app-server'
    live_chat.model = 'gpt-6.3-astra'
    live_chat.effort = 'xhigh'
    return cb(nil, {
      id = id,
      connector = live_chat.connector,
      model = live_chat.model,
      effort = live_chat.effort,
      delivery = 'preset',
      preset = 'deep-review',
    })
  end
  if opts.connector then
    live_chat.connector = opts.connector
  end
  if opts.model == 'default' then
    live_chat.model = nil
  elseif opts.model then
    live_chat.model = opts.model
  end
  if opts.effort == 'default' then
    live_chat.effort = nil
  elseif opts.effort then
    live_chat.effort = opts.effort
  end
  cb(nil, {
    id = id,
    connector = live_chat.connector,
    model = live_chat.model,
    effort = live_chat.effort,
    delivery = opts.connector and 'reattached' or 'in-place',
  })
end

vim.cmd('runtime plugin/compos.lua')
vim.o.columns, vim.o.lines = 185, 42

local session
local real_new = controller.new
controller.new = function(opts)
  session = real_new(opts)
  return session
end
compos.setup({ refresh_ms = 60000, chat_ms = 30000 })
controller.new = real_new

local function press(pane, key)
  assert(layout.focus(session, pane), 'Missing pane ' .. pane)
  local map = vim.fn.maparg(key, 'n', false, true)
  assert(map.callback, 'Missing key ' .. key .. ' in ' .. pane)
  map.callback()
end

compos.open(grp.name, 'Agents')
assert(session.chat and session.chat.id == live_chat.id)

-- 1. Interactive M picker: pick Opus 4.6 -> pick effort 'high'.
local select_queue = {}
local orig_select = vim.ui.select
vim.ui.select = function(items, opts, on_choice)
  local step = table.remove(select_queue, 1)
  assert(step, 'Unexpected vim.ui.select: ' .. tostring(opts and opts.prompt))
  step(items, opts, on_choice)
end

select_queue = {
  function(items, opts, on_choice)
    assert(opts.prompt:find('claude%-sonnet%-4%-6'))
    local found
    for _, item in ipairs(items) do
      if item.kind == 'model' and item.model == 'claude-opus-4-6' then
        found = item
        break
      end
    end
    assert(found, 'Missing claude-opus-4-6 in picker')
    on_choice(found)
  end,
  function(items, opts, on_choice)
    assert(opts.prompt:find('Effort'))
    local found
    for _, item in ipairs(items) do
      if item.effort == 'high' then
        found = item
        break
      end
    end
    assert(found, 'Missing high effort option')
    on_choice(found)
  end,
}
press('detail', 'M')
assert(#set_calls == 1 and set_calls[1].model == 'claude-opus-4-6' and set_calls[1].effort == 'high')
assert(session.chat.model == 'claude-opus-4-6' and session.chat.effort == 'high')
assert(session.notice and session.notice:find('in%-place'))

-- 2. Interactive M picker: switch backend -> choose model -> choose effort.
select_queue = {
  function(items, _, on_choice)
    for _, item in ipairs(items) do
      if item.kind == 'connector' and item.conn.name == 'codex-app-server' then
        return on_choice(item)
      end
    end
    error('Missing codex-app-server backend option')
  end,
  function(items, _, on_choice)
    for _, item in ipairs(items) do
      if item.model == 'gpt-6.3-astra' then
        return on_choice(item)
      end
    end
    error('Missing gpt-6.3-astra model option')
  end,
  function(items, _, on_choice)
    for _, item in ipairs(items) do
      if item.effort == 'xhigh' then
        return on_choice(item)
      end
    end
    error('Missing xhigh effort option')
  end,
}
press('board', 'M')
assert(#set_calls == 2)
assert(set_calls[2].connector == 'codex-app-server' and set_calls[2].model == 'gpt-6.3-astra')
assert(set_calls[2].effort == 'xhigh')
assert(session.chat.connector == 'codex-app-server' and session.chat.model == 'gpt-6.3-astra')

-- 3. Direct :ComposModel preset & model shortcut.
vim.cmd('ComposModel deep-review')
assert(#set_calls == 3 and set_calls[3].preset == 'deep-review')
assert(session.notice and session.notice:find('Preset: deep%-review'))

-- 4. Reject while a turn is actively running.
mock_info.turn_active = true
press('detail', 'M')
assert(#set_calls == 3, 'Must refuse switching while turn_active is true')
assert(session.error and session.error:find('Stop the running turn with x'))
mock_info.turn_active = false

-- 5. Reject archived chats cleanly without calling RPC.
session:select({ kind = 'chat', id = arch_chat.id })
press('board', 'M')
assert(#set_calls == 3, 'Must refuse archived chats')
assert(session.error and session.error:find('archived'))

vim.ui.select = orig_select
compos.close()
print('Model picker tests passed')
