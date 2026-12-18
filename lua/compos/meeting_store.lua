-- Personal data belongs to this local daemon/workspace, outside the project
-- directory and its agents' normal working tree. No answers go into config.
local uv = vim.uv
local M = {}
local function path(group, key)
  local id = vim.fn.sha256(require('compos.rpc').socket() .. '\n' .. group.id .. '\n' .. group.dir)
  return vim.fs.joinpath(vim.fn.stdpath('state'), 'compos.nvim', 'meetings', id, key .. '.json')
end

local function data_ok(key, obj)
  if key == 'agenda' then
    return type(obj.events) == 'table'
      and vim.islist(obj.events)
      and type(obj.as_of) == 'number'
      and obj.as_of > 0
      and obj.as_of < 32503680000
      and type(obj.source) == 'string'
  end
  if key ~= 'people' then
    return false
  end
  for hash, profile in pairs(obj) do
    if
      type(hash) ~= 'string'
      or #hash ~= 64
      or type(profile) ~= 'table'
      or type(profile.name) ~= 'string'
      or (profile.meeting ~= nil and type(profile.meeting) ~= 'string')
      or type(profile.links) ~= 'table'
      or not vim.islist(profile.links)
      or (profile.organization and type(profile.organization) ~= 'string')
    then
      return false
    end
    for _, link in ipairs(profile.links) do
      if
        type(link) ~= 'table'
        or type(link.title) ~= 'string'
        or type(link.url) ~= 'string'
        or not require('compos.tasks').public_link(link.url)
        or link.url:find('[?#]')
      then
        return false
      end
      for _, field in ipairs({ 'bio', 'role', 'organization' }) do
        if link[field] and type(link[field]) ~= 'string' then
          return false
        end
      end
      if
        link.reviewed
        and (type(link.reviewed) ~= 'number' or link.reviewed < 0 or link.reviewed >= 32503680000)
      then
        return false
      end
    end
  end
  return true
end

function M.read(group, key)
  local file = path(group, key)
  local st = uv.fs_lstat(file)
  if not st then
    return {}, 'new'
  end
  if st.type ~= 'file' or st.size > 4 * 1024 * 1024 then
    return nil, 'Unusable local meeting cache.'
  end
  local ok, data = pcall(function()
    return table.concat(vim.fn.readfile(file, 'b'), '\n')
  end)
  if not ok then
    return nil, 'Could not read the local meeting cache.'
  end
  local valid, decoded = pcall(vim.json.decode, data, { luanil = { object = true, array = true } })
  if not valid or type(decoded) ~= 'table' or not data_ok(key, decoded) then
    return nil, 'Invalid local meeting cache.'
  end
  return decoded, vim.fn.sha256(data)
end

-- Prevent a second Neovim process from replacing decisions made since load.
function M.write(group, key, obj, expected)
  local file = path(group, key)
  local dir = vim.fs.dirname(file)
  if not pcall(vim.fn.mkdir, dir, 'p', 448) then
    return nil, 'Cannot create a private meeting directory.'
  end
  local st = uv.fs_lstat(dir)
  if not st or st.type ~= 'directory' or bit.band(st.mode, 63) ~= 0 then
    return nil, 'Meeting storage requires a private folder.'
  end
  if not data_ok(key, obj) then
    return nil, 'Incomplete or invalid meeting data.'
  end
  local encoded = vim.json.encode(obj)
  if #encoded > 4 * 1024 * 1024 then
    return nil, 'Meeting data exceeds 4 MiB.'
  end
  local lock = file .. '.tmp'
  local fd = uv.fs_open(lock, 'wx', 384)
  if not fd then
    return nil, 'A meeting save is already in progress.'
  end
  local previous, rev = M.read(group, key)
  if rev ~= expected or not previous then
    uv.fs_close(fd)
    uv.fs_unlink(lock)
    return nil, 'Meeting data changed. Refresh and try again.'
  end
  local size = uv.fs_write(fd, encoded, 0)
  uv.fs_close(fd)
  if size ~= #encoded or not uv.fs_rename(lock, file) then
    uv.fs_unlink(lock)
    return nil, 'Unable to save meeting data.'
  end
  return vim.fn.sha256(encoded)
end
return M
