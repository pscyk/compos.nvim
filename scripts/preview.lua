local root = vim.env.COMPOS_PREVIEW_ROOT
vim.env.COMPOS_PREVIEW_ROOT = nil
if package.loaded.compos then
  error('Compos already loaded during startup. Run preview.sh -u NORC.')
end
for name, kind in vim.fs.dir(root .. '/lua/compos') do
  if kind == 'file' and name:match('%.lua$') then
    local mod = name == 'init.lua' and 'compos' or 'compos.' .. name:sub(1, -5)
    package.preload[mod] = assert(loadfile(root .. '/lua/compos/' .. name))
  end
end
vim.g.loaded_compos_nvim = nil
dofile(root .. '/plugin/compos.lua')
vim.cmd('ComposOverview')
