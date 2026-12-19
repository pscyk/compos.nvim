-- The daemon owns group identity and todos. Each write checks and mutates in
-- one request so an agent can keep working while Neovim has an older view.
local rpc = require('compos.rpc')
local str = rpc.str
local M = {}

local function line(s)
  return type(s) == 'string' and vim.trim(s) ~= '' and not s:find('[%c]')
end

local function group_id(id)
  return line(id) and id:match('^grp:')
end

-- The native assignment brief embeds this value in a quoted todo-get call.
-- Accommodate imported IDs, but never treat arbitrary prose as an ID.
function M.valid_id(id)
  return type(id) == 'string' and id:match('^[%w][%w_:%.%-]*$') ~= nil
end

-- Read existing settings without evaluating a project config or opening a
-- buffer. group-list returns only real groups, never the pseudo-groups.
local describe_group = [[
  (lambda (g)
    (let ((d (or (group-setting g 'cwd) (group-record-origin (group-record-by-id g))))
          (h (if (boundp 'group-home-dir) (group-home-dir g) "")))
      (list 'id g 'name (group-name g)
            'dir (if (and (string? d) (not (equal? d ""))) (expand-path d) "")
            'home (if (and (string? h) (not (equal? h ""))) (expand-path h) ""))))]]

local function normalize_group(g)
  if g.dir ~= '' then
    g.dir = vim.uv.fs_realpath(g.dir) or g.dir
  end
  if type(g.home) == 'string' and g.home ~= '' then
    g.home = vim.uv.fs_realpath(g.home) or g.home
  else
    g.home = nil
  end
  return g
end

function M.list(cb)
  return rpc.request('(map ' .. describe_group .. ' (map car (group-list)))', function(err, groups)
    if err then
      return cb(err)
    end
    for _, g in ipairs(groups) do
      normalize_group(g)
    end
    cb(nil, groups)
  end)
end

function M.create(name, dir, cb)
  if not line(name) or vim.trim(name):match('^[/~*]') or group_id(vim.trim(name)) then
    return cb('Choose a workspace name, not an ID or path')
  end
  local path = line(dir) and vim.uv.fs_realpath(vim.fs.normalize(dir, { expand_env = false }))
  if not path or vim.fn.isdirectory(path) == 0 then
    return cb('Choose an existing folder')
  end
  -- group-config-set! visits the file and can move focus. Only seed the
  -- config of a newly created group. Never retarget a named workspace.
  local expr = ([[
    (with-group-records-lock (lambda ()
      (let* ((name %s) (dir %s) (describe %s)
             (groups (map describe (map car (group-list))))
             (named (group-resolve-id name))
             (match (find (lambda (g)
                       (let ((d (plist-get g 'dir)))
                         (and (not (equal? d "")) (equal? (group-cwd-slash d) (group-cwd-slash dir)))))
                     groups)))
        (unless (file-directory? dir) (error "Directory is missing on the daemon host"))
        (when (and named (not (and match (equal? (plist-get match 'id) named))))
          (error "Workspace name is already in use for another directory"))
        (or match
            (let ((id (group-record-create! name)))
              (unless id (error "Could not create workspace"))
              (make-directory! (group-home-dir id))
              (let ((cfg (group-config-file id)))
                (when (file-exists? cfg) (error "Existing Compos configuration, refusing to overwrite"))
                (write-file! cfg (group-config--defaults-text (list 'cwd dir)))
                (unless (and (group-config-load! id) (equal? dir (group-setting id 'cwd)))
                  (error "Check the new workspace's directory setting"))
                (desktop-dirty!)
                (describe id)))))))
  ]]):format(str(vim.trim(name)), str(path), describe_group)
  return rpc.request(expr, function(err, group)
    if err then
      return cb(err)
    end
    cb(nil, normalize_group(group))
  end)
end

-- "done" can mean the fit check is complete. Legacy records may name the
-- receipt or report a manual submission in prose without a structured tag.
local function submitted(t)
  if t.project ~= 'applications' or t.state ~= 'done' then
    return false
  end
  -- Reopening resets the user confirmation. A receipt issued by the
  -- employer for the same application is still useful on re-close.
  local reopened, new_status = false, false
  for i = #t.log, 1, -1 do
    local l = t.log[i]
    if
      l:match(' Taskdesk Record as already submitted$') or l:match(' Neovim Record as already submitted$')
    then
      return true
    end
    if l:match(' state done %-> todo$') or l:match(' state cancelled %-> todo$') then
      reopened = true
      break
    end
    if l:match(' status updated$') then
      new_status = true
    end
  end
  local notes = (t.notes or ''):lower()
  if not reopened and ('\n' .. notes):find('\napplication submitted — %S') then
    return true
  end
  if reopened then
    local receipts = {}
    for sentence in notes:gmatch('[^.!?\n]+') do
      if sentence:find('%f[%a]employer portal confirmed application%f[%A]') then
        receipts[#receipts + 1] = sentence
      end
    end
    notes = table.concat(receipts, '\n')
  end
  local status = (not reopened or new_status) and t.status or ''
  local s = (notes .. '\n' .. status .. '\n' .. (not reopened and t.goal or '')):lower()
  for _, negative in ipairs({
    'not submitted',
    'no submission',
    'no application',
    'not applied',
    'never submitted',
    'no form submitted',
    'nothing submitted',
  }) do
    if s:find(negative, 1, true) then
      return false
    end
  end
  -- A negation in the same sentence reverses these otherwise positive
  -- phrases. Match whole words so "unconfirmed" is never a confirmation.
  for sentence in s:gmatch('[^.!?\n]+') do
    local phrase = sentence:find('%f[%a]reported submitting the application%f[%A]')
      or sentence:find('%f[%a]confirmed application already received%f[%A]')
      or sentence:find('%f[%a]confirmed application received%f[%A]')
    if
      phrase
      and not (
        sentence:find('%f[%a]not%f[%A]')
        or sentence:find('%f[%a]never%f[%A]')
        or sentence:find('%f[%a]no%f[%A]')
        or sentence:find("n't%f[%A]")
        or sentence:find('n’t%f[%A]')
      )
    then
      return true
    end
  end
  return false
end

local function normalize_task(t)
  for _, key in ipairs({ 'parent', 'assignee', 'deadline', 'scheduled', 'priority' }) do
    if not t[key] then
      t[key] = nil
    end
  end
  for _, key in ipairs({ 'source', 'goal', 'notes', 'status', 'created', 'project' }) do
    t[key] = t[key] or ''
  end
  t.log = t.log or {}
  t.updated = (t.log[#t.log] or ''):match('^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d') or t.created
  t.applied = submitted(t)
  return t
end

local function scoped(group, body)
  return ([[
    (let ((g %s))
      (unless (group-record-by-id g) (error "Workspace is gone. Refresh first."))
      %s)
  ]]):format(str(group), body)
end

-- Fetch the global attention list and this workspace's answerable questions
-- in the same request. Never attach a response token from another workspace.
function M.list_tasks(group, cb)
  if not group_id(group) then
    return cb('Select a workspace')
  end
  local expr = scoped(group, [[
    (let* ((all (todo-tasks))
           (rows (filter (lambda (t) (equal? (plist-get t 'group) g)) all))
           (qs (and (boundp 'questions-open) (ignore-errors (lambda () (questions-open)))))
           (inbox (and qs (ignore-errors (lambda () (]] .. require('compos.inbox').expression .. [[ all qs)))))
           (questions (and qs (ignore-errors (lambda ()
             (map (lambda (q)
                    (let ((refs (plist-get q 'todos)))
                      (list 'id (plist-get q 'id) 'question (plist-get q 'question)
                            'revision (]] .. require('compos.answers').revision .. [[ q)
                            'chat (plist-get q 'chat) 'kind (symbol->string (plist-get q 'kind))
                            'todos refs 'options (plist-get q 'options)
                            'task (if (eq? (plist-get q 'kind) 'blocked)
                                      (plist-get q 'id) (and (pair? refs) (car refs))))))
                  (filter (lambda (q)
                            (and (equal? (plist-get q 'group) g)
                                 (member (plist-get q 'kind) '(filed blocked))))
                          qs)))))))
      (list 'inbox inbox 'native (and (boundp 'compos-inbox-helper)
                             (file-exists? compos-inbox-helper) (boundp 'compos-inbox-refresh!))
            'questions questions 'ids (map (lambda (t) (plist-get t 'id)) all)
            'rows (map (lambda (t) (plist-put t 'dirty (todo--via-buffer? (plist-get t 'file)))) rows))) ]])
  return rpc.request(expr, function(err, result)
    if err then
      return cb(err)
    end
    local counts = {}
    for _, id in ipairs(result.ids) do
      counts[id] = (counts[id] or 0) + 1
    end
    for _, t in ipairs(result.rows) do
      normalize_task(t)
      t.duplicate_id = not M.valid_id(t.id) or counts[t.id] ~= 1
      if not t.id then
        t.id = 'missing/' .. tostring(t.from)
      end
    end
    cb(nil, result.rows, result.questions, result.inbox, result.native)
  end)
end

-- Reject duplicate task IDs anywhere in the daemon: native todo-get and
-- todo-update take an ID alone. A dirty file would otherwise accept a write
-- in an unsaved desktop buffer while the plugin reports a persisted change.
local function locked(body)
  return ([[
    (with-todo-lock (lambda ()
      (let* ((clean (lambda (p)
                      (when (todo--via-buffer? p) (error "Save pending edits to the Compos todo file first"))))
             (get (lambda (id)
                    (let ((rows (filter (lambda (t) (equal? id (plist-get t 'id))) (todo-tasks))))
                      (unless (= (length rows) 1) (error "Missing or duplicate task ID. Refresh first."))
                      (let ((t (car rows)))
                        (unless (equal? g (plist-get t 'group)) (error "Task is in a different workspace"))
                        (clean (plist-get t 'file))
                        t)))))
        (clean (todo--group-file g))
        %s)))
  ]]):format(body)
end

-- Used by updates, contextual chat sends and native assignments. Keep the
-- check inside the daemon's reentrant lock, together with the operation.
function M.task_expr(id, expected_state, body)
  local check = expected_state
      and ("(unless (equal? (plist-get t 'state) " .. str(expected_state) .. ') (error "Task state changed. Refresh first."))')
    or ''
  return locked(([[
    (let* ((id %s) (t (get id)) (parent (plist-get t 'parent)))
      %s
      (when parent (get parent))
      %s)]]):format(str(id), check, body))
end

local function mutate(group, body, cb)
  if not group_id(group) then
    return cb('Select a workspace')
  end
  return rpc.request(scoped(group, body), function(err, t)
    if err then
      return cb(err)
    end
    cb(nil, normalize_task(t))
  end)
end

-- Strip tracking variants only for known ATS routes. On other sites a query
-- may be the only thing distinguishing one vacancy from the next.
local link_key = [[
  (lambda (source)
    (let* ((url (car (string-split source "#"))) (base (car (string-split url "?"))))
      (if (re-match? "^https://(jobs[.]lever[.]co|jobs[.]ashbyhq[.]com|boards[.]greenhouse[.]io|job-boards[.]greenhouse[.]io)/" base)
          (re-replace "/(application|apply)$" (strip-trailing-slash base) "")
          (strip-trailing-slash url))))]]

-- Notes live inside Markdown. Protect task boundaries, metadata and fences
-- even when a pasted note contains complete headings or Compos log lines.
local function safe_notes(s)
  local lines = vim.split(s, '\n', { plain = true })
  for i, l in ipairs(lines) do
    if l:match('^%s*[#`~]') or l:match('^%s*DEADLINE:') or l:match('^%s*SCHEDULED:') then
      lines[i] = '> ' .. l
    end
  end
  return table.concat(lines, '\n')
end

local function title_ok(s)
  return line(s) and not s:match('%s:[%w_@:%-]+:%s*$')
end

-- The source is visible in the shared task file. Do not persist credentials.
function M.public_link(s)
  if not line(s) then
    return false
  end
  local authority = s:match('^https://([^/?#]+)')
  if
    not authority
    or not (authority:match('^[%w.%-]+$') or authority:match('^[%w.%-]+:%d+$'))
    or s:find('[%s\\<>]')
  then
    return false
  end
  -- Only a bare Greenhouse embed can use token as its public job number.
  if authority == 'boards.greenhouse.io' or authority == 'job-boards.greenhouse.io' then
    local query = s:match('^https://[^/]+/embed/job_app%?(.+)$')
    if query then
      local tenant, id = query:match('^for=([%w][%w_%-]*)&token=([1-9]%d*)$')
      if not tenant then
        id, tenant = query:match('^token=([1-9]%d*)&for=([%w][%w_%-]*)$')
      end
      return tenant ~= nil and #tenant <= 100 and #id <= 18
    end
  end
  -- Inspect decoded parameter names, including fragment and redirect
  -- parameters. Preserve the original URL byte-for-byte when it is public.
  local decoded = vim.uri_decode(vim.uri_decode(s)):lower()
  for raw in decoded:gmatch('[?&#;]([^?&#;=]+)=') do
    local k = raw:gsub('[^a-z0-9]', '')
    if
      k:find('token')
      or k:find('password')
      or k:find('secret')
      or k:match('apikey$')
      or k == 'key'
      or k == 'auth'
      or k == 'authcode'
      or k == 'authorization'
      or k == 'session'
      or k == 'sessionid'
      or k == 'sig'
      or k:match('signature$')
    then
      return false
    end
  end
  return true
end

function M.create_task(group, args, cb)
  if not title_ok(args.title) then
    return cb('Use a one-line title without trailing :tags:')
  end
  for _, key in ipairs({ 'project', 'goal', 'source', 'parent' }) do
    if args[key] and args[key] ~= '' and not line(args[key]) then
      return cb('Invalid ' .. key)
    end
  end
  if args.parent and args.parent ~= '' and not M.valid_id(args.parent) then
    return cb('Invalid parent ID')
  end
  local source = vim.trim(args.source or '')
  if source ~= '' and not M.public_link(source) then
    return cb('Use a public HTTPS link')
  end
  if args.notes and (type(args.notes) ~= 'string' or args.notes:find('[%z\r]')) then
    return cb('Invalid notes')
  end
  local props = { '\'group g \'by "Neovim" \'state "todo"' }
  for _, key in ipairs({ 'project', 'goal', 'parent' }) do
    if args[key] and args[key] ~= '' then
      table.insert(props, "'" .. key .. ' ' .. str(vim.trim(args[key])))
    end
  end
  if args.notes then
    table.insert(props, "'notes " .. str(safe_notes(args.notes)))
  end
  if source ~= '' then
    table.insert(props, "'source src")
  end
  local body = ([[
    (let ((src %s) (canonical (if (boundp 'bf-apply-key) bf-apply-key %s)))
      %s
      (when (and (not (equal? src ""))
                 (find (lambda (t)
                         (let ((old (plist-get t 'source)))
                           (and (string? old) (equal? (canonical old) (canonical src)))))
                       (todo-tasks)))
        (error "Already tracked. Check open and closed tasks."))
      (get (todo-create %s (list %s))))]]):format(
    str(source),
    link_key,
    args.parent and args.parent ~= '' and '(get ' .. str(args.parent) .. ')' or '',
    str(vim.trim(args.title)),
    table.concat(props, ' ')
  )
  return mutate(group, locked(body), cb)
end

local function update(group, id, fields, cb, evidence)
  if not M.valid_id(id) then
    return cb('Select a valid task ID')
  end
  if fields.title ~= nil and not title_ok(fields.title) then
    return cb('Invalid task title')
  end
  local props = {}
  for _, key in ipairs({ 'state', 'title', 'status', 'note' }) do
    local v = fields[key]
    if v ~= nil then
      if type(v) ~= 'string' or v:find('[%z\r]') then
        return cb('Invalid ' .. key)
      end
      if key == 'note' then
        v = safe_notes(v)
      end
      table.insert(props, "'" .. key .. ' ' .. str(v))
    end
  end
  if #props == 0 then
    return cb('No changes requested')
  end
  local check = ''
  if evidence then
    check = [[(unless (equal? (plist-get t 'project) "applications") (error "Not an application"))]]
    table.insert(props, [['log "Record as already submitted"]])
  end
  local body = check
    .. [[
      (todo-update id (list 'by "Neovim" ]]
    .. table.concat(props, ' ')
    .. [[))
      (get id)]]
  return mutate(group, M.task_expr(id, fields.expected_state, body), cb)
end

function M.update(group, id, fields, cb)
  return update(group, id, fields, cb)
end

function M.mark_applied(group, id, evidence, expected_state, cb)
  if type(expected_state) == 'function' then
    cb, expected_state = expected_state, nil
  end
  if not line(evidence) then
    return cb('Provide a submission confirmation')
  end
  return update(group, id, {
    state = 'done',
    expected_state = expected_state,
    note = 'Application submitted — ' .. vim.trim(evidence),
  }, cb, true)
end

return M
