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
      title = 'Codex',
      desc = 'Codex App Server',
      current = false,
      models = {
        {
          id = 'gpt-6.3-astra',
          label = 'GPT-6.3-Astra',
          efforts = { 'medium', 'high', 'xhigh' },
          default_effort = 'high',
        },
      },
    },
    {
      name = 'antigravity',
      title = 'Antigravity',
      desc = 'Antigravity CLI — Gemini models',
      current = false,
      models = {
        {
          id = 'gemini-4-neon',
          label = 'Gemini 4 Neon',
          efforts = {},
          default_effort = '',
        },
      },
    },
    {
      name = 'rex-agy',
      title = 'Rex AGY',
      desc = 'Antigravity (agy), live in a Rex block',
      current = false,
      models = {},
    },
  },
  presets = {
    { name = 'deep-review', connector = 'codex-app-server', model = 'gpt-6.3-astra', effort = 'xhigh' },
  },
}

local set_calls = {}
local send_calls = {}
chats.model_options = function(gid, id, cb)
  if type(id) == 'function' then
    cb, id = id, nil
  end
  assert(gid == grp.id)
  if id and vim.startswith(id, 'archive:') then
    return cb('Restore archived chats in Compos before changing their model.')
  end
  cb(nil, vim.deepcopy(mock_info))
end
chats.send = function(gid, id, text, opts, cb)
  send_calls[#send_calls + 1] = { gid = gid, id = id, text = text, opts = vim.deepcopy(opts) }
  cb(nil, { id = id or 'chat:new', title = opts.title or 'New chat', delivery = 'sent' })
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

-- 2. Interactive M picker: flat cross-connector list shows BOTH gpt-6.3-astra and antigravity gemini-4-neon at top level!
select_queue = {
  function(items, _, on_choice)
    local has_neon, has_astra
    for _, item in ipairs(items) do
      if item.kind == 'model' and item.connector == 'antigravity' and item.model == 'gemini-4-neon' then
        assert(item.label:find('agy', 1, true), 'antigravity label should be searchable via agy')
        has_neon = item
      elseif
        item.kind == 'model'
        and item.connector == 'codex-app-server'
        and item.model == 'gpt-6.3-astra'
      then
        has_astra = item
      end
    end
    assert(has_neon, 'Missing antigravity gemini-4-neon in top-level picker')
    assert(has_astra, 'Missing codex-app-server gpt-6.3-astra in top-level picker')
    return on_choice(has_astra)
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

-- 2b. One-click switch to antigravity gemini-4-neon (no efforts -> applies immediately) from rail pane too.
select_queue = {
  function(items, _, on_choice)
    for _, item in ipairs(items) do
      if item.kind == 'model' and item.connector == 'antigravity' and item.model == 'gemini-4-neon' then
        return on_choice(item)
      end
    end
    error('Missing gemini-4-neon in rail M picker')
  end,
}
press('rail', 'M')
assert(#set_calls == 3)
assert(set_calls[3].connector == 'antigravity' and set_calls[3].model == 'gemini-4-neon')
assert(session.chat.connector == 'antigravity' and session.chat.model == 'gemini-4-neon')

-- 3. Direct :ComposModel preset & multi-word cross-connector queries.
vim.cmd('ComposModel deep-review')
assert(#set_calls == 4 and set_calls[4].preset == 'deep-review')
assert(session.notice and session.notice:find('Preset: deep%-review'))

vim.cmd('ComposModel agy neon')
assert(#set_calls == 5 and set_calls[5].connector == 'antigravity' and set_calls[5].model == 'gemini-4-neon')

vim.cmd('ComposModel gpt 6.3 astra')
assert(
  #set_calls == 6 and set_calls[6].connector == 'codex-app-server' and set_calls[6].model == 'gpt-6.3-astra'
)

-- 4. Reject while a turn is actively running.
mock_info.turn_active = true
press('detail', 'M')
assert(#set_calls == 6, 'Must refuse switching while turn_active is true')
assert(session.error and session.error:find('Stop the running turn with x'))
mock_info.turn_active = false

-- 5. Reject archived chats cleanly without calling RPC.
session:select({ kind = 'chat', id = arch_chat.id })
press('board', 'M')
assert(#set_calls == 6, 'Must refuse archived chats')
assert(session.error and session.error:find('archived'))

-- 6. Composer draft model picking (C -> M -> pick agy neon -> Ctrl+s sends model_choice).
session:select({ kind = 'chat', id = live_chat.id })
press('board', 'C')
assert(session.composing and session.compose and not session.compose.id)
select_queue = {
  function(items, _, on_choice)
    for _, item in ipairs(items) do
      if item.kind == 'model' and item.connector == 'antigravity' and item.model == 'gemini-4-neon' then
        return on_choice(item)
      end
    end
    error('Missing gemini-4-neon in composer M picker')
  end,
}
press('composer', 'M')
assert(
  session.compose.model_choice
    and session.compose.model_choice.connector == 'antigravity'
    and session.compose.model_choice.model == 'gemini-4-neon'
)
vim.api.nvim_buf_set_lines(session.buffers.composer, 0, -1, false, { 'Hello from neon draft' })
press('composer', '<C-s>')
assert(#send_calls == 1)
assert(
  send_calls[1].opts.model_choice
    and send_calls[1].opts.model_choice.connector == 'antigravity'
    and send_calls[1].opts.model_choice.model == 'gemini-4-neon'
)

-- 7. Promoting a draft:... chat to chat:... during set_model updates active chat & composer IDs.
local draft_chat = {
  id = 'draft:abc123',
  title = '*chat:Research:2*',
  state = 'idle',
  connector = 'codex-app-server',
  model = 'gpt-6.2-sol',
}
chat_rows[#chat_rows + 1] = draft_chat
local orig_set_model = chats.set_model
chats.set_model = function(gid, id, opts, cb)
  if id == 'draft:abc123' then
    draft_chat.id = 'chat:999:2'
    draft_chat.connector = opts.connector or 'antigravity'
    draft_chat.model = opts.model or 'gemini-4-neon-high'
    return cb(nil, {
      id = 'chat:999:2',
      connector = draft_chat.connector,
      model = draft_chat.model,
      delivery = 'reattached',
    })
  end
  return orig_set_model(gid, id, opts, cb)
end
compos.refresh()
session:select({ kind = 'chat', id = 'draft:abc123' })
press('detail', 'i')
assert(session.composing and session.compose.id == 'draft:abc123')
vim.cmd('ComposModel agy neon')
assert(session.chat.id == 'chat:999:2' and session.compose.id == 'chat:999:2', vim.inspect(session.compose))
vim.api.nvim_buf_set_lines(session.buffers.composer, 0, -1, false, { 'Send after model switch' })
press('composer', '<C-s>')
assert(#send_calls == 2 and send_calls[2].id == 'chat:999:2', vim.inspect(send_calls[2]))
chats.set_model = orig_set_model

vim.ui.select = orig_select
compos.close()
print('Model picker tests passed')
