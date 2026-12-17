-- Snacks owns the prompts and filesystem operations. Compos owns the
-- selection, workspace boundary and dirty-buffer check across both editors.
local api, uv = vim.api, vim.uv
local files = require('compos.files')
local M = {}

local function available(s)
  if pcall(require, 'snacks') and pcall(require, 'snacks.explorer.actions') then
    return true
  end
  s:message('Enable Snacks Explorer for file actions.', true)
end

local function current(s, generation)
  return s:active() and s.generation == generation and s.tab == 'Files' and not s.resolving
end

local function reload(s, destination)
  s.files, s.error = files.list(s.group, s.directory)
  if destination then
    s.filter = ''
    s:select({ kind = 'file', id = destination })
  end
  s:render()
end

local function edited(source, dest)
  for _, b in ipairs(api.nvim_list_bufs()) do
    if vim.bo[b].modified then
      local name = api.nvim_buf_get_name(b)
      if name == source or name == dest or uv.fs_realpath(name) == source then
        return true
      end
    end
  end
end

function M.modify(s, action)
  local file, generation = s.file, s.generation
  if not file or file.dir then
    return s:message('Select a file. Use E for folders in Snacks.', true)
  end
  local source = file.path
  local original = uv.fs_lstat(source)
  if not original or original.type ~= 'file' or files.resolve(s.group, source) ~= source then
    return s:message('File moved. Press R to refresh.', true)
  end
  if vim.fs.normalize(source) ~= source then
    return s:message('Snacks would expand this path. Choose another file.', true)
  end
  if not available(s) then
    return
  end
  local function selected()
    return current(s, generation) and s.file and s.file.path == source
  end
  local function finish(dest)
    if selected() then
      s.notice = dest and 'Renamed ' .. file.name or 'Deleted ' .. file.name
      reload(s, dest)
    end
  end
  local function apply(dest)
    if not selected() then
      return
    end
    files.edit(s.group, file, function(err)
      if not selected() then
        return
      end
      if err then
        return s:message(err, true)
      end
      -- The prompt and RPC both yield. Do not apply old intent to a replaced
      -- file, a new destination, or a buffer edited while they were open.
      local now = uv.fs_lstat(source)
      if
        not now
        or now.dev ~= original.dev
        or now.ino ~= original.ino
        or not vim.deep_equal(now.mtime, original.mtime)
      then
        return s:message('File changed. Refresh before continuing.', true)
      end
      if edited(source, dest) then
        return s:message('Save unsaved Neovim edits before continuing.', true)
      end
      if dest then
        if uv.fs_lstat(dest) then
          return s:message('A file with that name already exists.', true)
        end
        Snacks.rename.rename_file({
          from = source,
          to = dest,
          on_rename = function(_, _, ok)
            if ok then
              finish(dest)
            end
          end,
        })
      else
        local ok, reason = require('snacks.explorer.actions').trash(source)
        if not ok then
          return s:message(reason, true)
        end
        Snacks.bufdelete({ file = source })
        finish()
      end
    end, dest)
  end
  if action == 'delete' then
    Snacks.picker.util.confirm(('Delete "%s"?'):format(file.name), apply)
  else
    vim.ui.input({ prompt = 'Rename file', default = file.name }, function(name)
      if not name or name == '' or name == file.name or not selected() then
        return
      end
      local dest = vim.fs.joinpath(vim.fs.dirname(source), name)
      if name == '.' or name == '..' or name:find('[%c/]') or vim.fs.normalize(dest) ~= dest then
        return s:message('Enter a single filename in this folder.', true)
      end
      apply(dest)
    end)
  end
end

function M.explore(s)
  local root, err = files.resolve(s.group)
  if not root then
    return s:message(err, true)
  end
  if vim.fs.normalize(root) ~= root then
    return s:message('Snacks would expand the working folder.', true)
  end
  if not available(s) then
    return
  end
  local generation = s.generation
  local path = s.file and files.resolve(s.group, s.file.path)
  local function guarded(action)
    return function(picker, item, spec)
      if not current(s, generation) then
        return
      end
      -- Rename acts on the cursor even when other rows are marked.
      local entries = action == 'explorer_rename' and { item } or picker:selected({ fallback = true })
      for _, entry in ipairs(entries) do
        if not entry.file or entry.file == root or files.resolve(s.group, entry.file) ~= entry.file then
          return vim.notify('Select entries inside the workspace.', vim.log.levels.WARN)
        end
        if edited(entry.file) then
          return vim.notify('Save unsaved Neovim edits before continuing.', vim.log.levels.WARN)
        end
      end
      return require('snacks.explorer.actions').actions[action](picker, item, spec)
    end
  end
  Snacks.explorer({
    actions = { explorer_del = guarded('explorer_del'), explorer_rename = guarded('explorer_rename') },
    cwd = root,
    follow_file = false,
    main = { current = true },
    layout = { preset = 'vertical', preview = false },
    on_show = function()
      if path and path ~= root and vim.fs.normalize(path) == path then
        Snacks.explorer.reveal({ file = path })
      end
    end,
    on_close = function()
      if current(s, generation) then
        if not files.resolve(s.group, s.directory) then
          s.directory = nil
        end
        reload(s)
      end
    end,
    config = function(opts)
      -- Keep the explorer's directory and search navigation. Open real
      -- files like the Files board, never over a dashboard pane.
      local confirm = opts.actions and opts.actions.confirm
      if not confirm then
        return
      end
      opts.actions.confirm = function(picker, item, action)
        if not item or item.dir or picker.input.filter.meta.searching then
          return confirm(picker, item, action)
        end
        picker:close()
        files.edit(s.group, { path = item.file }, function(problem, target)
          if current(s, generation) then
            if problem then
              return s:message(problem, true)
            end
            files.tabedit(target)
          end
        end)
      end
    end,
  })
end

return M
