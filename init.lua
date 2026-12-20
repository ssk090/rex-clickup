-- ClickUp for Rex
--
-- Pick one of your ClickUp tasks from the command palette. The task moves
-- to In Progress and a window opens for it, named after it.
--
--   require("plugins.clickup").setup{
--     dir     = "~/code/app",
--     command = "git switch -c {branch} 2>/dev/null || git switch {branch}",
--   }
--
-- Run "ClickUp: Set API Key" once to store your key. The README has the rest.

local M = {}

local SHELL = "com.superlogical.terminal.shell"
local API = "https://api.clickup.com/api/v2"
local KEYCHAIN_ITEM = "clickup-api-key"

-- What `setup` can change. The README describes each one.
local config = {
  team = false,         -- a workspace id, or false to use yours (asked if you have several)
  statuses = false,     -- list only tasks in these status names, or false for every open one
  spaces = false,       -- list only tasks in these space ids, or false for every space
  folders = false,      -- list only tasks in these folder ids, or false for every folder
  limit = 50,           -- how many of your tasks to list at most
  all_limit = 500,      -- how many tasks "Browse" lists at most, across every space
  start = true,         -- move a picked task to In Progress
  dir = false,          -- folder the task's window opens in
  command = false,      -- typed into the window and run
  bind = false,         -- a key for "ClickUp: Start a Task"
  key_command = false,  -- a command that prints the API key
  on_pick = false,      -- function(task, ctx), in place of opening a window
}

local function fail(message)
  error("ClickUp: " .. message, 0)
end

local function trim(text)
  return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

---------------------------------------------------------------------------
-- The API key
---------------------------------------------------------------------------

-- Looked for in three places, in this order: the command in `key_command`,
-- the CLICKUP_API_KEY environment variable, and a macOS Keychain item named
-- clickup-api-key (which "ClickUp: Set API Key" creates).
local function find_key()
  if config.key_command then
    local r, err = rex.exec(config.key_command, { timeout = 15 })
    if not r then fail("key_command could not run: " .. tostring(err)) end
    local key = trim(r.stdout)
    if not r.ok or key == "" then
      fail("key_command did not print a key. " .. trim(r.stderr))
    end
    return key
  end

  local key = trim(os.getenv("CLICKUP_API_KEY"))
  if key ~= "" then return key end

  local r = rex.exec({ "/usr/bin/security", "find-generic-password", "-s", KEYCHAIN_ITEM, "-w" }, { timeout = 15 })
  if r and r.ok and trim(r.stdout) ~= "" then return trim(r.stdout) end

  fail('no API key found. Run "ClickUp: Set API Key" from the command palette.')
end

-- One action sends several requests, and a password manager can take a
-- second to answer. So the key is held in memory for up to HOLD seconds,
-- which is as long as an action may run. It is never written to a file.
local HOLD = 30
local held, held_at

local function api_key(override)
  if override then return override end
  if held and os.time() - held_at < HOLD then return held end
  held = nil

  local key = find_key()
  -- A key is one line. Anything else would not reach ClickUp as a header.
  if key:find("%c") then fail("the API key has a line break or a control character in it") end

  held, held_at = key, os.time()
  return key
end

---------------------------------------------------------------------------
-- Talking to ClickUp
---------------------------------------------------------------------------

-- Sends one request and returns the decoded answer. `body` makes it a PUT.
-- `key` is only given when checking a key that is not stored yet.
local function request(path, body, key)
  local args = {
    "curl", "--silent", "--show-error", "--max-time", "20", "--globoff",
    "--config", "-",
    "--header", "Content-Type: application/json",
  }
  if body then
    local encoded, encode_err = rex.json.encode(body)
    if not encoded then fail("could not build the request: " .. tostring(encode_err)) end
    for _, a in ipairs({ "--request", "PUT", "--data-binary", encoded }) do args[#args + 1] = a end
  end
  args[#args + 1] = API .. path

  -- curl reads the header from standard input, as a config file. Given as an
  -- argument, the key would show in the machine's process list.
  local secret = api_key(key):gsub('[\\"]', "\\%0")
  local r, run_err = rex.exec(args, { stdin = 'header = "Authorization: ' .. secret .. '"\n', timeout = 25 })
  if not r then fail("curl could not run: " .. tostring(run_err)) end
  if not r.ok then fail("could not reach ClickUp. " .. trim(r.stderr)) end

  local reply = rex.json.decode(r.stdout)
  if type(reply) ~= "table" then fail("the answer from ClickUp was not JSON") end

  if reply.err then
    if reply.ECODE == "OAUTH_019" or reply.ECODE == "OAUTH_017" or reply.ECODE == "OAUTH_025" then
      held = nil
      fail("the API key was not accepted")
    end
    fail(tostring(reply.err))
  end
  return reply
end

-- Sends many GET requests at once and returns the decoded answers in order.
-- ClickUp takes seconds per request and an action has 30 seconds, so a long
-- walk has to run in parallel. The key still goes in on standard input, and
-- curl reads it from a pipe, so it is not in the process list or on disk.
local SCRIPT = [[
read -r AUTH
dir=$(mktemp -d) || exit 1
i=0
for url in "$@"; do
  i=$((i+1))
  curl -s --globoff --max-time 25 --config <(printf 'header = "Authorization: %s"\n' "$AUTH") -o "$dir/$i" "$url" &
done
wait
for j in $(seq 1 $i); do cat "$dir/$j" 2>/dev/null; printf '\n\036\n'; done
rm -rf "$dir"
]]

local function request_many(paths)
  if #paths == 0 then return {} end
  local args = { "/bin/bash", "-c", SCRIPT, "_" }
  for _, path in ipairs(paths) do args[#args + 1] = API .. path end

  local secret = api_key():gsub('[\\"]', "\\%0")
  local r, run_err = rex.exec(args, { stdin = secret .. "\n", timeout = 28 })
  if not r then fail("curl could not run: " .. tostring(run_err)) end

  local replies = {}
  for chunk in r.stdout:gmatch("([^\030]*)\030") do
    local reply = rex.json.decode(trim(chunk))
    if type(reply) ~= "table" then fail("an answer from ClickUp was not JSON (too many requests at once?)") end
    if reply.err then fail(tostring(reply.err)) end
    replies[#replies + 1] = reply
  end
  return replies
end

-- A Date such as "2026-12-09" from ClickUp's millisecond timestamp string.
local function day(ms)
  local n = tonumber(ms)
  return n and os.date("!%Y-%m-%d", math.floor(n / 1000)) or ""
end

-- ClickUp's own branch name: CU-<id>_<title>, in lower case with dashes.
local function branch_name(id, title)
  local slug = title:lower():gsub("[^%w]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
  if #slug > 60 then slug = slug:sub(1, 60):gsub("%-[^%-]*$", "") end
  return "CU-" .. id .. (slug ~= "" and ("_" .. slug) or "")
end

-- A task as the rest of this file, `command` and `on_pick` see it.
local function task_from(node)
  local status = node.status or {}
  local id = node.custom_id or node.id
  local title = trim((node.name or ""):gsub("%c", " "))
  return {
    id = id,
    api_id = node.id,
    title = title,
    url = node.url or "",
    branch = branch_name(node.id, title),
    description = node.text_content or node.description or "",
    priority = (node.priority and node.priority.priority) or "",
    updated = day(node.date_updated),
    state = status.status or "",
    state_type = status.type or "",
    list = (node.list or {}).id,
    list_name = (node.list or {}).name or "",
    space = (node.space or {}).id,
    assignees = (function()
      local names = {}
      for _, a in ipairs(node.assignees or {}) do names[#names + 1] = a.username or a.email or "" end
      return table.concat(names, ", ")
    end)(),
  }
end

local me, workspace

--- The workspace to read tasks from: `team`, your only one, or one you pick.
local function team_id()
  if config.team then return tostring(config.team) end
  if workspace then return workspace end

  local teams = request("/team").teams or {}
  if #teams == 0 then fail("this key has no workspace") end
  if #teams == 1 then
    workspace = tostring(teams[1].id)
    return workspace
  end

  local items = {}
  for _, t in ipairs(teams) do
    items[#items + 1] = { id = tostring(t.id), title = t.name, subtitle = "workspace " .. t.id, icon = "globe" }
  end
  local picked = rex.ui.pick{ title = "Which ClickUp workspace?", items = items }
  if picked == nil then fail('no workspace chosen. Set `team` in setup to skip this question.') end
  workspace = picked
  return workspace
end

local function user_id()
  if not me then me = request("/user").user.id end
  return me
end

-- Fetches the pages of a task query together, drops done and closed tasks and
-- keeps `limit` of them. ClickUp pages hold 100 tasks, and one more page is
-- asked for because done tasks still take room in a page.
local function collect(base, query, limit)
  local paths = {}
  for page = 0, math.ceil(limit / 100) do paths[#paths + 1] = base .. "page=" .. page .. "&" .. query end

  local list = {}
  for _, reply in ipairs(request_many(paths)) do
    for _, node in ipairs(reply.tasks or {}) do
      local task = task_from(node)
      if task.state_type ~= "done" and task.state_type ~= "closed" and #list < limit then
        list[#list + 1] = task
      end
    end
  end
  return list
end

--- Open tasks, most recently updated first. Yours only, or with `all` every
--- task in the workspace, whatever space it is in.
function M.tasks(all)
  local limit = all and config.all_limit or config.limit
  local query = { "order_by=updated", "subtasks=true", "include_closed=false" }
  if not all then table.insert(query, 1, "assignees%5B%5D=" .. user_id()) end
  if type(config.statuses) == "table" then
    for _, s in ipairs(config.statuses) do
      query[#query + 1] = "statuses%5B%5D=" .. s:gsub("[^%w]", function(c) return string.format("%%%02X", c:byte()) end)
    end
  end
  -- The ids were checked in setup. ClickUp's API calls a folder a project.
  for _, id in ipairs(config.spaces or {}) do query[#query + 1] = "space_ids%5B%5D=" .. id end
  for _, id in ipairs(config.folders or {}) do query[#query + 1] = "project_ids%5B%5D=" .. id end

  return collect("/team/" .. team_id() .. "/task?", table.concat(query, "&"), limit)
end

--- Open tasks of one list, most recently updated first.
function M.list_tasks(list_id)
  return collect("/list/" .. list_id .. "/task?", "order_by=updated&subtasks=true&include_closed=false", config.all_limit)
end

--- Every list of the workspace as { id, path } with path "Space / Folder / List".
function M.lists()
  local spaces = request("/team/" .. team_id() .. "/space?archived=false").spaces or {}
  local paths = {}
  for _, sp in ipairs(spaces) do
    paths[#paths + 1] = "/space/" .. sp.id .. "/folder?archived=false"
    paths[#paths + 1] = "/space/" .. sp.id .. "/list?archived=false"
  end
  local replies = request_many(paths)

  local out = {}
  for i, sp in ipairs(spaces) do
    for _, f in ipairs(replies[2 * i - 1].folders or {}) do
      for _, l in ipairs(f.lists or {}) do
        out[#out + 1] = { id = l.id, path = sp.name .. " / " .. f.name .. " / " .. l.name }
      end
    end
    for _, l in ipairs(replies[2 * i].lists or {}) do
      out[#out + 1] = { id = l.id, path = sp.name .. " / " .. l.name }
    end
  end
  return out
end

-- Space names by id, for the list. A failure only costs the names.
local function space_names()
  local ok, reply = pcall(request, "/team/" .. team_id() .. "/space?archived=false")
  local names = {}
  if ok then
    for _, sp in ipairs(reply.spaces or {}) do names[sp.id] = sp.name end
  end
  return names
end

--- One task, by its id, such as "86abc123" or a custom id such as "ENG-12".
function M.task(id)
  -- The id goes into a URL path, so anything but an id's own characters is refused.
  if not id:match("^[%w%-_]+$") then fail(id .. " is not a task id") end
  local path = "/task/" .. id .. "?include_markdown_description=true"
  -- shortcut: a dash means a custom id, which assumes plain ids never have one.
  if id:find("-", 1, true) then path = path .. "&custom_task_ids=true&team_id=" .. team_id() end
  local ok, reply = pcall(request, path)
  -- ClickUp answers an unknown id with "Team not authorized" or "Task not found".
  if not ok then
    if tostring(reply):find("not authorized") or tostring(reply):find("not found") then
      fail("there is no task " .. id .. " that you can read")
    end
    error(reply, 0)
  end
  return task_from(reply)
end

--- Moves a task that is still open to its list's In Progress status: the one
--- named that, else the first custom status. A started or done task is left
--- alone. Returns the name of the status the task is in, and whether it moved.
function M.start(task)
  if task.state_type ~= "open" then return task.state, false end
  if not task.list then fail(task.id .. " has no list to read statuses from") end

  local target
  for _, s in ipairs(request("/list/" .. task.list).statuses or {}) do
    if s.type == "custom" then
      if s.status:lower() == "in progress" then target = s; break end
      if not target or tonumber(s.orderindex) < tonumber(target.orderindex) then target = s end
    end
  end
  if not target then fail(task.id .. " has no In Progress status to move to") end

  request("/task/" .. task.api_id, { status = target.status })
  return target.status, true
end

---------------------------------------------------------------------------
-- A window for a task
---------------------------------------------------------------------------

local function expand(path)
  if path:sub(1, 1) == "~" then return (os.getenv("HOME") or "") .. path:sub(2) end
  return path
end

-- One shell argument, whatever the text contains.
local function quote(text)
  return "'" .. tostring(text):gsub("'", "'\\''") .. "'"
end

-- The text to type into the task's window. In a string, {id}, {title},
-- {branch}, {url} and {description} stand for the task's values, already
-- quoted for the shell. A function is given the task and returns the text.
local function command_for(task)
  local command = config.command
  if type(command) == "function" then
    command = command(task)
  elseif type(command) == "string" then
    command = command:gsub("{(%a+)}", function(name)
      local value = ({ id = task.id, title = task.title, branch = task.branch, url = task.url, description = task.description })[name]
      if value then return quote(value) end
    end)
  end
  if type(command) ~= "string" or command == "" then return nil end
  return (command:gsub("\n*$", "")) .. "\n"
end

--- Opens a window named after the task, in `dir`, and runs `command` in it.
function M.open(task, ctx)
  local options = { initial_input = command_for(task) }
  if config.dir then options.cwd = expand(config.dir) end

  local window, err = rex.session.new_window{
    session_id = ctx and ctx.session_id,
    window_label = task.id,
    layout = rex.layout.block{ flavor = SHELL, options = options },
  }
  if err ~= nil then fail("could not open a window for " .. task.id .. ". " .. tostring(err)) end
  return window
end

-- Opens a link in the default browser.
local function browse(url)
  if not url:match("^https://") then fail("that task has no link") end
  for _, opener in ipairs({ "open", "xdg-open" }) do
    local r = rex.exec({ opener, url }, { timeout = 10 })
    if r and r.ok then return end
  end
  fail("could not open " .. url)
end

---------------------------------------------------------------------------
-- Setup of the key
---------------------------------------------------------------------------

--- Checks a key against ClickUp, then stores it in the macOS Keychain.
--- Returns the name of the account it belongs to.
function M.save_key(key)
  key = trim(key)
  if key == "" or key:find("%c") then fail("that is not an API key") end

  local user = request("/user", nil, key).user
  if not user then fail("the API key was not accepted") end

  -- `security -i` reads its command from standard input, so the key is not
  -- in the process list. -U replaces an earlier item.
  local safe = key:gsub("[\\\"]", "\\%0")
  local r, err = rex.exec({ "/usr/bin/security", "-i" }, {
    stdin = 'add-generic-password -U -a "' .. (os.getenv("USER") or "clickup") .. '" -s ' .. KEYCHAIN_ITEM .. ' -w "' .. safe .. '"\n',
    timeout = 15,
  })
  -- security exits non-zero on failure, such as a locked Keychain.
  if not r then fail("could not run security: " .. tostring(err)) end
  if not r.ok then fail("could not save the key in the Keychain. " .. trim(r.stderr)) end

  held, me, workspace = nil, nil, nil
  return user.username or user.email or "your account"
end

---------------------------------------------------------------------------
-- The command palette
---------------------------------------------------------------------------

local function second_line(task, spaces)
  local parts = {}
  if spaces then parts[#parts + 1] = (spaces[task.space] or "") .. (task.list_name ~= "" and (" / " .. task.list_name) or "") end
  parts[#parts + 1] = task.state
  if spaces and task.assignees ~= "" then parts[#parts + 1] = task.assignees end
  if task.priority ~= "" then parts[#parts + 1] = task.priority end
  if task.updated ~= "" then parts[#parts + 1] = task.updated end
  return table.concat(parts, " · ")
end

-- Shows your tasks and returns the ones chosen, or nil if you backed out.
local function choose(title, multiple, tasks, spaces)
  if #tasks == 0 then fail("there are no tasks to show") end

  local items, by_id = {}, {}
  for _, task in ipairs(tasks) do
    by_id[task.api_id] = task
    items[#items + 1] = {
      id = task.api_id,
      title = task.id .. " · " .. task.title,
      subtitle = second_line(task, spaces),
      icon = "tag",
    }
  end

  local picked, why = rex.ui.pick{ title = title, items = items, multiple = multiple }
  if picked == nil then
    if why and why ~= "cancelled" then fail("the list could not be shown (" .. tostring(why) .. ")") end
    return nil
  end
  if type(picked) ~= "table" then picked = { picked } end

  local chosen = {}
  for _, id in ipairs(picked) do
    if by_id[id] then chosen[#chosen + 1] = by_id[id] end
  end
  -- Confirming with nothing ticked is the same as backing out.
  if #chosen == 0 then return nil end
  return chosen
end

-- The board script that sits beside this file.
local function board_script()
  local here = debug and debug.getinfo and debug.getinfo(1, "S").source:match("^@(.*)/init%.lua$")
  return (here or (os.getenv("HOME") .. "/.config/rex/plugins/clickup")) .. "/bin/clickup-board"
end

local function define_actions()
  rex.action{
    name        = "clickup_setup",
    title       = "ClickUp: Set API Key",
    description = "Paste your ClickUp personal API token. It is checked, then stored in the macOS Keychain.",
    category    = "ClickUp",
    keywords    = "clickup api key token login setup",
    run         = function()
      local key, why = rex.ui.input{
        title       = "ClickUp personal API token (pk_...)",
        placeholder = "ClickUp, Settings, Apps, API Token",
        confirm     = "Save token",
      }
      if key == nil then
        if why and why ~= "cancelled" then fail("the question could not be shown (" .. tostring(why) .. ")") end
        return
      end
      return { saved_for = M.save_key(key) }
    end,
  }

  rex.action{
    name        = "clickup_start",
    title       = "ClickUp: Start a Task",
    description = "Pick from your tasks. Each one moves to In Progress and gets its own window.",
    category    = "ClickUp",
    keywords    = "clickup task ticket issue",
    args        = { id = "string?" },
    run         = function(ctx, args)
      local chosen
      if args.id then
        chosen = { M.task(args.id) }
      else
        chosen = choose("Start a ClickUp task", true, M.tasks())
      end
      if not chosen then return end

      local started = {}
      for _, task in ipairs(chosen) do
        if config.start then task.state = M.start(task) end
        if config.on_pick then config.on_pick(task, ctx) else M.open(task, ctx) end
        started[#started + 1] = task.id
      end
      return { started = started }
    end,
  }

  -- What the board in the terminal pane reads. Not meant for the palette.
  rex.action{
    name        = "clickup_list",
    title       = "ClickUp: List All Tasks (data)",
    description = "Every open task in every space, as data for the terminal board.",
    category    = "ClickUp",
    run         = function()
      local spaces = space_names()
      local out = {}
      for _, t in ipairs(M.tasks(true)) do
        local where = (spaces[t.space] or "") .. (t.list_name ~= "" and (" / " .. t.list_name) or "")
        out[#out + 1] = { id = t.id, title = t.title, where = where, state = t.state, state_type = t.state_type, priority = t.priority, assignees = t.assignees, url = t.url }
      end
      return { tasks = out }
    end,
  }

  -- One task's details, for the board to show in its own pane.
  rex.action{
    name        = "clickup_show",
    title       = "ClickUp: Show a Task (data)",
    description = "A task's fields and description, as data for the terminal board.",
    category    = "ClickUp",
    args        = { id = "string" },
    run         = function(ctx, args)
      return M.task(args.id)
    end,
  }

  rex.action{
    name        = "clickup_browse",
    title       = "ClickUp: Browse All Tasks",
    description = "Opens the list of every open task in every space in a side pane of the terminal.",
    category    = "ClickUp",
    keywords    = "clickup task ticket space list all browse board",
    run         = function(ctx)
      local split, err = rex.session.new_split{
        session_id = ctx and ctx.session_id,
        direction = "horizontal",
        side = "after",
        focus = true,
        layout = rex.layout.block{
          flavor = SHELL,
          options = { initial_input = quote(board_script()) .. "\n" },
        },
      }
      if err ~= nil then fail("could not open the side pane. " .. tostring(err)) end
      return { opened = "board" }
    end,
  }

  rex.action{
    name        = "clickup_palette",
    title       = "ClickUp: Browse All Tasks (Palette)",
    description = "The same list in the command palette. Each pick gets its own window.",
    category    = "ClickUp",
    keywords    = "clickup task ticket palette",
    run         = function(ctx)
      local chosen = choose("ClickUp tasks in every space", true, M.tasks(true), space_names())
      if not chosen then return end

      local opened = {}
      for _, task in ipairs(chosen) do
        if config.on_pick then config.on_pick(task, ctx) else M.open(task, ctx) end
        opened[#opened + 1] = task.id
      end
      return { opened = opened }
    end,
  }

  rex.action{
    name        = "clickup_status",
    title       = "ClickUp: Change a Task's Status",
    description = "Pick one of your tasks, then a status from its list. The task is moved when you pick.",
    category    = "ClickUp",
    keywords    = "clickup task status move transition",
    run         = function()
      local task = (choose("Change the status of", false, M.tasks()) or {})[1]
      if not task then return end

      local items = {}
      for _, st in ipairs(request("/list/" .. task.list).statuses or {}) do
        items[#items + 1] = { id = st.status, title = st.status, detail = st.type, icon = "tag" }
      end
      local status = rex.ui.pick{ title = task.id .. " is " .. task.state .. ". Move to", items = items }
      if status == nil then return end

      request("/task/" .. task.api_id, { status = status })
      return { task = task.id, status = status }
    end,
  }

  rex.action{
    name        = "clickup_open",
    title       = "ClickUp: Open a Task in the Browser",
    description = "Pick one of your tasks and open it on clickup.com.",
    category    = "ClickUp",
    keywords    = "clickup task ticket browser",
    args        = { id = "string?" },
    run         = function(ctx, args)
      local task
      if args.id then
        task = M.task(args.id)
      else
        task = (choose("Open a ClickUp task", false, M.tasks()) or {})[1]
      end
      if not task then return end

      browse(task.url)
      return { opened = task.id }
    end,
  }
end

function M.setup(opts)
  for name, value in pairs(opts or {}) do
    if config[name] == nil then
      rex.log("warn", "clickup: there is no option named " .. tostring(name))
    else
      config[name] = value
    end
  end

  if config.statuses and type(config.statuses) ~= "table" then
    error('clickup: statuses must be a list such as { "to do", "in progress" }', 0)
  end
  -- Ids are strings: Lua writes a long number rounded, such as 1.5e+15.
  for _, name in ipairs({ "spaces", "folders" }) do
    local ids = config[name]
    if ids then
      local ok = type(ids) == "table"
      for _, id in ipairs(ok and ids or {}) do
        if type(id) ~= "string" or not id:match("^%d+$") then ok = false end
      end
      if not ok then error("clickup: " .. name .. ' must be a list of ids as strings, such as { "90120000000" }', 0) end
    end
  end
  if config.key_command and type(config.key_command) ~= "table" then
    error('clickup: key_command must be a list such as { "pass", "show", "clickup" }', 0)
  end

  define_actions()
  if config.bind then rex.bind(config.bind, "clickup_start") end
end

return M
