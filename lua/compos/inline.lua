-- A single visible conversation per editable buffer. Closing the view only
-- forgets the local projection. The daemon owns the transcript and agent.
local api = vim.api
local regions = require('compos.inline_region')
local context = require('compos.inline_context')
local stream = require('compos.inline_stream')
local view = require('compos.inline_view')
local ui = require('compos.inline_ui')
local keys = require('compos.inline_keys')
local M = {}
local attached = {}
local group = api.nvim_create_augroup('ComposInline', { clear = true })

local function warn(msg)
  vim.notify(msg, vim.log.levels.WARN, { title = 'Compos' })
end

local function drop(s)
  if s.job then
    stream.detach(s.job)
    regions.clear(s.job.region)
    view.clear(s.buf)
    s.job = nil
  end
end

local function release(s)
  if s.pending then
    regions.clear(s.pending)
  end
  s.pending = nil
end

local function cleanup(s)
  release(s)
  drop(s)
  keys.clear(s.buf)
  attached[s.buf] = nil
  api.nvim_clear_autocmds({ group = group, buffer = s.buf })
end

-- A live request must never move across socket configurations.
function M.reset()
  for _, s in pairs(attached) do
    if s.pending or (s.job and stream.running(s.job)) then
      error('Wait for the inline request to finish or dismiss it before reconfiguring Compos.')
    end
  end
  for _, s in pairs(attached) do
    cleanup(s)
  end
end

local function paint(job)
  local buf = job.region.buf
  if job.detached or not api.nvim_buf_is_loaded(buf) then
    return
  end
  local h = job.handle or {}
  local hint = keys.menu(buf) .. ' actions'
  if job.state == 'blocked' then
    hint = hint .. '  :ComposInbox requests'
    if not job.alerted and job.config.question_notifications ~= false then
      job.alerted = true
      warn('Inline agent needs you in ' .. job.dest.name .. '. Open :ComposInbox or :ComposReply chat.')
    end
  else
    job.alerted = nil
  end
  view.render(buf, regions.anchor(job.region), {
    state = job.state,
    text = job.text,
    title = job.title,
    error = job.error,
    model = h.model,
    connector = h.connector,
    effort = h.effort,
    turn = h.turn,
    message = h.message,
    truncated = h.truncated,
    stale = not regions.locate(job.region),
    max_lines = job.opts.max_lines,
    collapsed = job.collapsed,
    hint = hint,
  })
end

function M.attach(buf, config, gid)
  if not config.inline.enabled or vim.bo[buf].buftype ~= '' then
    return
  end
  local s = attached[buf]
  if s then
    if gid then
      s.gid = gid
    end
    return s
  end
  s = { buf = buf, gid = gid, config = config }
  attached[buf] = s
  keys.attach(buf, config.inline.keys)
  api.nvim_create_autocmd({ 'BufReadPost', 'BufFilePost', 'BufUnload', 'BufWipeout' }, {
    group = group,
    buffer = buf,
    callback = function()
      cleanup(s)
    end,
  })
  api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI', 'BufWinEnter', 'BufEnter' }, {
    group = group,
    buffer = buf,
    callback = function()
      if s.job then
        paint(s.job)
      end
    end,
  })
  return s
end

api.nvim_create_autocmd({ 'WinResized', 'VimResized' }, {
  group = group,
  callback = function()
    for buf, s in pairs(attached) do
      if s.job and #vim.fn.win_findbuf(buf) > 0 then
        paint(s.job)
      end
    end
  end,
})

local function focused(s, win)
  return attached[s.buf] == s and api.nvim_get_current_win() == win and api.nvim_get_current_buf() == s.buf
end

local function submit(s, region, dest, question, prior)
  local pos, problem = context.current(dest, region)
  if not pos then
    return warn(problem)
  end
  if #question > 16384 or question:find('%z') then
    return warn('Use up to 16 KiB of plain text for your question.')
  end
  local prompt = context.prompt(dest, region, prior and prior.region, question)
  local job = {
    -- A failed follow-up can still open its chat. Never reuse the old
    -- turn handle for polling, stopping, or resending this request.
    prior_chat = prior and { id = prior.handle.id, gid = prior.handle.gid },
    dest = dest,
    region = region,
    title = vim.trim(question:match('[^\n]+') or ''),
    config = s.config,
    opts = s.config.inline,
    text = '',
    update = paint,
  }
  drop(s)
  s.job = job
  stream.start(job, prompt, prior and prior.handle)
  return true
end

-- Keep a previously completed answer until the replacement is submitted.
-- Neither a delayed group lookup nor a picker result can target a new file.
local function ask(s, region, question, prior)
  local win = api.nvim_get_current_win()
  s.pending = region
  local function valid()
    if s.pending ~= region then
      return false
    end
    if not focused(s, win) or prior and s.job ~= prior then
      release(s)
      return false
    end
    return true
  end
  local function deliver(dest, answer)
    if not valid() then
      return
    end
    if answer and vim.trim(answer) ~= '' and submit(s, region, dest, vim.trim(answer), prior) then
      s.pending = nil
    else
      release(s)
    end
  end
  local function compose(dest)
    if not valid() then
      return
    end
    if not dest then
      return release(s)
    end
    local pos, err = context.current(dest, region)
    if not pos then
      release(s)
      return warn(err)
    end
    local label, quote = context.preview(dest, region, prior and prior.region)
    local function prompt()
      if not valid() then
        return
      end
      if question and vim.trim(question) ~= '' then
        return deliver(dest, question)
      end
      if vim.fn.mode() ~= 'n' then
        return release(s)
      end
      ui.open({
        title = (prior and 'Follow up' or 'Ask') .. ' · ' .. dest.name .. ' · ' .. label,
        editable = true,
        prompt = true,
        action = 'send',
      }, function(answer)
        deliver(dest, answer)
      end)
    end
    if prior and quote ~= '' then
      ui.open(
        { title = 'Source changed · ' .. label, text = quote, diff = true, action = 'include changes' },
        function(ok)
          if ok then
            prompt()
          elseif s.pending == region then
            release(s)
          end
        end
      )
    else
      prompt()
    end
  end
  if prior then
    return compose(prior.dest)
  end
  require('compos.tasks').list(function(err, groups)
    if not valid() then
      return
    end
    if err then
      release(s)
      return warn(err)
    end
    local choices = context.matches(groups, region.path, s.gid)
    if #choices == 0 then
      release(s)
      return warn('No Compos workspace for this file. Register its folder with :ComposFolder first.')
    end
    if region.path ~= '' and #choices == 1 then
      return compose(choices[1])
    end
    if vim.fn.mode() ~= 'n' then
      return release(s)
    end
    vim.ui.select(choices, {
      prompt = 'Send this selection to which workspace?',
      format_item = function(dest)
        return dest.name .. '   ' .. dest.root
      end,
    }, compose)
  end)
end

function M.ask(config, spec, question)
  local buf = api.nvim_get_current_buf()
  if not config.inline.enabled then
    return warn('Inline requests are disabled in Compos options.')
  end
  local s = attached[buf]
  if s and (s.pending or (s.job and stream.running(s.job))) then
    return warn('This buffer already has a request. Use :ComposReply for actions.')
  end
  local region, err = regions.capture(buf, spec)
  if not region then
    return warn(err)
  end
  if spec and spec.visual and vim.fn.mode() == spec.visual then
    vim.cmd.normal({ args = { vim.keycode('<Esc>') }, bang = true })
  end
  s = s or M.attach(buf, config)
  ask(s, region, question)
end

function M.status(buf)
  local s = attached[buf and buf ~= 0 and buf or api.nvim_get_current_buf()]
  if not s or not s.job then
    return
  end
  local job = s.job
  local h = job.handle or job.prior_chat or {}
  return {
    id = h.id,
    gid = job.dest.gid,
    state = job.state,
    text = job.text,
    title = job.title,
    error = job.error,
    turn = h.turn,
    truncated = h.truncated or false,
    collapsed = job.collapsed or false,
    stale = not regions.locate(job.region),
    row = regions.anchor(job.region),
  }
end

local function open_chat(client, job)
  if client.writing or client.resolving then
    return warn('Finish the current Compos action first.')
  end
  local chat = job.handle or job.prior_chat
  local id, gid = chat.id, chat.gid
  client:open(gid, 'Agents', function()
    if not client:active() or not client.group or client.group.id ~= gid then
      return
    end
    for _, chat in ipairs(client.chats) do
      if chat.id == id then
        client.active_chat_id = id
        client:change_tab('Agents', { kind = 'chat', id = id })
        local layout = require('compos.layout')
        if not layout.valid(client, 'detail') then
          client.show_detail = true
          layout.resize(client)
          client:render()
        end
        layout.focus(client, 'detail')
        return
      end
    end
    client:message('This inline conversation is no longer listed in this workspace.', true)
  end)
end

local function copy(text)
  vim.fn.setreg('"', text, 'v')
  vim.notify('Copied to the unnamed register.', vim.log.levels.INFO, { title = 'Compos' })
end

local function choices(job)
  local items = {}
  local function add(id, label)
    items[#items + 1] = { id = id, label = label }
  end
  if job.state == 'complete' and not job.handle.truncated then
    add('follow', 'Ask a follow-up')
    if regions.locate(job.region) then
      add('insert', job.region.text == '' and 'Insert here' or 'Insert below the selection')
      add('replace', 'Replace the selected text')
    end
    add('edit', 'Edit the suggested answer')
  elseif stream.running(job) and job.state ~= 'stopping' then
    add('stop', 'Stop this turn')
  end
  if job.read_error and not job.busy then
    add('refresh', 'Check this turn again')
  end
  if job.text ~= '' then
    add('view', 'Read the full reply')
    add('copy', 'Copy the reply')
    if #context.blocks(job.text) > 0 then
      add('code', 'Copy a code block')
    end
  end
  if job.handle or job.prior_chat then
    add('chat', 'Open this chat in Agents')
  end
  add('toggle', job.collapsed and 'Expand the reply' or 'Collapse the reply')
  add('dismiss', stream.running(job) and 'Dismiss here and keep running in Compos' or 'Dismiss the reply')
  return items
end

local function perform(client, s, job, action, question)
  if s.job ~= job or job.detached or s.pending then
    return
  end
  if action == 'dismiss' then
    return drop(s)
  end
  if action == 'stop' then
    return stream.stop(job)
  end
  if action == 'refresh' then
    return stream.refresh(job)
  end
  if action == 'toggle' then
    job.collapsed = not job.collapsed
    return paint(job)
  end
  if action == 'chat' then
    return open_chat(client, job)
  end
  if action == 'copy' then
    return copy(job.text)
  end
  if action == 'view' then
    return ui.open({ title = job.title, text = job.text })
  end
  local win = api.nvim_get_current_win()
  local function current()
    return focused(s, win) and s.job == job and not s.pending
  end
  if action == 'code' then
    local blocks = context.blocks(job.text)
    if #blocks == 1 then
      return copy(blocks[1].text)
    end
    return vim.ui.select(blocks, {
      prompt = 'Copy which code block?',
      format_item = function(block)
        return (block.language ~= '' and block.language or 'code')
          .. '   '
          .. vim.fn.strcharpart(block.text:match('[^\n]+') or '', 0, 48)
      end,
    }, function(block)
      if block and current() then
        copy(block.text)
      end
    end)
  end
  if action == 'edit' then
    return ui.open({
      title = 'Edit suggestion · ' .. job.dest.source,
      text = job.text,
      editable = true,
      action = 'keep edits',
    }, function(value)
      if value and current() then
        job.text = value
        paint(job)
      end
    end)
  end
  if action == 'follow' then
    local fresh, err = regions.recapture(job.region)
    if not fresh then
      return warn(err)
    end
    return ask(s, fresh, question, job)
  end
  if action == 'insert' or action == 'replace' then
    local ok, err = context.current(job.dest, job.region)
    if not ok then
      return warn(err)
    end
    local applied, problem = regions.apply(job.region, job.text, action == 'insert' and 'below' or 'replace')
    if not applied then
      return warn(problem)
    end
    drop(s)
  end
end

function M.reply(client, action, question)
  local s = attached[api.nvim_get_current_buf()]
  if not s or not s.job then
    if not action or action == '' then
      return M.ask(client.config)
    end
    return warn('No inline reply here. Ask with :ComposInline first.')
  end
  if s.pending then
    return warn('Finish the current inline prompt first.')
  end
  local job = s.job
  if action and action ~= '' then
    for _, item in ipairs(choices(job)) do
      if item.id == action then
        return perform(client, s, job, action, question)
      end
    end
    if (action == 'insert' or action == 'replace') and not regions.locate(job.region) then
      return warn('Source changed. Copy the reply or ask a follow-up.')
    end
    return warn('That action is unavailable for this turn. Use :ComposReply to see available actions.')
  end
  local win = api.nvim_get_current_win()
  vim.ui.select(choices(job), {
    prompt = 'Compos · ' .. job.dest.name,
    format_item = function(item)
      return item.label
    end,
  }, function(item)
    if item and focused(s, win) and s.job == job then
      M.reply(client, item.id)
    end
  end)
end

function M.complete(prefix)
  local s = attached[api.nvim_get_current_buf()]
  local matches = {}
  if s and s.job then
    for _, choice in ipairs(choices(s.job)) do
      if vim.startswith(choice.id, prefix) then
        matches[#matches + 1] = choice.id
      end
    end
  end
  return matches
end

return M
