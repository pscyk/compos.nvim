-- The browser helper is optional. Never run npm at plugin load or on app launch.
local uv = vim.uv
local M = {}
local source = vim.fs.dirname(assert(uv.fs_realpath(debug.getinfo(1, 'S').source:sub(2)))) .. '/support/live'
local busy

local function paths()
  local lock = table.concat(vim.fn.readfile(source .. '/package-lock.json', 'b'), '\n')
  local root = vim.fn.stdpath('data') .. '/compos.nvim/live'
  return root, root .. '/' .. vim.fn.sha256(lock):sub(1, 16)
end

local function module(dir)
  return dir .. '/node_modules/playwright-core'
end

function M.argv()
  local _, dir = paths()
  local node = vim.fn.exepath('node')
  if node == '' then
    return nil, 'Live apps require Node.js 20 or newer'
  end
  if vim.fn.filereadable(module(dir) .. '/index.js') == 0 then
    return nil, 'Run :ComposLiveInstall once for interactive Compos apps'
  end
  return { node, source .. '/client.cjs', module(dir) }
end

function M.install(opts, done)
  if busy then
    return done('Compos live install is already running')
  end
  local root, dir = paths()
  local node, npm = vim.fn.exepath('node'), vim.fn.exepath('npm')
  if node == '' or npm == '' then
    return done('Install Node.js 20+ and npm first')
  end
  vim.fn.mkdir(root, 'p', 448)
  local tmp = uv.fs_mkdtemp(root .. '/.install-XXXXXX')
  if not tmp then
    return done('Could not create a private installer directory')
  end
  busy = true
  local function finish(err)
    vim.fn.delete(tmp, 'rf')
    busy = nil
    done(err)
  end
  local function exec(args, next_step)
    local ok = pcall(
      vim.system,
      args,
      {
        cwd = tmp,
        env = { PLAYWRIGHT_SKIP_BROWSER_GC = '1' },
        timeout = 900000,
        stdout = false,
        stderr = false,
      },
      vim.schedule_wrap(function(result)
        if result.code ~= 0 then
          return finish(
            'Install failed during ' .. vim.fs.basename(args[1]) .. ' (exit ' .. result.code .. ')'
          )
        end
        next_step()
      end)
    )
    if not ok then
      finish('Could not run the installer')
    end
  end
  local function installed()
    if not M.argv() and not uv.fs_rename(tmp, dir) then
      return finish('Could not publish the Compos runtime in ' .. dir)
    end
    finish()
  end
  for _, name in ipairs({ 'package.json', 'package-lock.json' }) do
    if not uv.fs_copyfile(source .. '/' .. name, tmp .. '/' .. name) then
      return finish('Could not copy ' .. name)
    end
  end
  exec({ npm, 'ci', '--ignore-scripts', '--no-audit', '--no-fund' }, function()
    if opts.executable then
      return installed()
    end
    exec({ node, module(tmp) .. '/cli.js', 'install', '--only-shell', 'chromium' }, installed)
  end)
end

return M
