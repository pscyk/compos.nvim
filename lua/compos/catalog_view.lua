local text = require('compos.view_text')
local M = {}

local titles = {
  apps = 'Compos · Apps',
  commands = 'Compos · Commands',
  packages = 'Compos · Packages (read only)',
}

local function field(value)
  if type(value) == 'table' then
    return table.concat(vim.tbl_map(text.clean, value), ', ')
  end
  return vim.trim(text.clean(value))
end

local function item(row)
  local title = row.name
  local label = field(row.tier or row.package or row.section)
  if row.loaded or row.autoload then
    label = label .. (row.loaded and ' · loaded' or ' · on demand')
  end
  local doc = field(row.doc)
  local lines = { title, label, '' }
  if doc ~= '' then
    vim.list_extend(lines, { doc, '' })
  end
  for _, key in ipairs({ 'entry', 'section', 'modes', 'commands', 'effects', 'repo', 'pin', 'file' }) do
    local value = field(row[key])
    if value ~= '' then
      lines[#lines + 1] = key:sub(1, 1):upper() .. key:sub(2) .. '   ' .. value
    end
  end
  return {
    name = title,
    label = label,
    entry = row.entry,
    doc = doc,
    text = table.concat({ title, label, doc, field(row.repo), field(row.commands) }, ' '),
    preview = { text = table.concat(lines, '\n'), loc = false },
  }
end

local function format(i)
  return { { i.name, 'Function' }, { '  ' .. i.label, 'Type' }, { '  ' .. i.doc, 'Comment' } }
end

function M.open(kind, rows, on_choose, query)
  local items = vim.tbl_map(item, rows)
  local function choose(i)
    if not i then
      return
    end
    if kind == 'packages' then
      vim.notify(i.preview.text, vim.log.levels.INFO, { title = titles[kind] })
    else
      on_choose(i.entry)
    end
  end

  if vim.o.columns >= 90 and vim.o.lines >= 16 then
    local ok, snacks = pcall(require, 'snacks')
    if ok and snacks.picker and snacks.picker.pick then
      return snacks.picker.pick({
        title = titles[kind],
        items = items,
        pattern = query or '',
        auto_confirm = false,
        -- A long command description should never rank "watchers" below
        -- "watchers-mode" for the literal name, including as the user types.
        matcher = {
          on_match = function(matcher, row)
            row.exact = row.name == matcher.pattern and 1 or 0
          end,
        },
        sort = { fields = { 'exact:desc', 'score:desc', '#name', 'idx' } },
        format = format,
        preview = 'preview',
        win = { preview = { wo = { wrap = true, linebreak = true } } },
        confirm = function(picker, selected)
          picker:close()
          vim.schedule(function()
            choose(selected)
          end)
        end,
      })
    end
  end

  if query and query ~= '' then
    items = vim.fn.matchfuzzy(items, query, { key = 'text' })
    for index, row in ipairs(items) do
      if row.name == query then
        table.insert(items, 1, table.remove(items, index))
        break
      end
    end
  end
  if #items == 0 then
    return vim.notify('No matching Compos ' .. kind, vim.log.levels.INFO)
  end
  vim.ui.select(items, {
    prompt = titles[kind],
    snacks = { auto_confirm = false },
    format_item = function(i)
      return text.fit(i.name .. '  ' .. i.label .. '  ' .. i.doc, math.max(24, vim.o.columns - 8))
    end,
  }, choose)
end

return M
