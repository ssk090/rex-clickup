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
  limit = 50,           -- how many tasks to list at most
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

--- Your assigned tasks that are not done, most recently updated first.
function M.tasks()
  local query = { "assignees%5B%5D=" .. user_id(), "order_by=updated", "subtasks=true", "include_closed=false" }
  if type(config.statuses) == "table" then
    for _, s in ipairs(config.statuses) do
      query[#query + 1] = "statuses%5B%5D=" .. s:gsub("[^%w]", function(c) return string.format("%%%02X", c:byte()) end)
    end
  end

  local list = {}
  local page = 0
  while #list < config.limit do
    local nodes = request("/team/" .. team_id() .. "/task?page=" .. page .. "&" .. table.concat(query, "&")).tasks or {}
    for _, node in ipairs(nodes) do
      local task = task_from(node)
      if task.state_type ~= "done" and task.state_type ~= "closed" and #list < config.limit then
        list[#list + 1] = task
      end
    end
    -- ClickUp pages hold 100 tasks. A shorter page is the last one.
    if #nodes < 100 then break end
    page = page + 1
  end
  return list
end

--- One task, by its id, such as "86abc123" or a custom id such as "ENG-12".
function M.task(id)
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
  if not r or not r.ok or trim(r.stderr):find("rror") then
    fail("could not save the key in the Keychain. " .. trim(r and r.stderr or err))
  end

  held, me, workspace = nil, nil, nil
  return user.username or user.email or "your account"
end

---------------------------------------------------------------------------
-- The command palette
---------------------------------------------------------------------------

local function second_line(task)
  local parts = { task.state }
  if task.priority ~= "" then parts[#parts + 1] = task.priority end
  if task.updated ~= "" then parts[#parts + 1] = task.updated end
  return table.concat(parts, " · ")
end

-- Shows your tasks and returns the ones chosen, or nil if you backed out.
local function choose(title, multiple)
  local tasks = M.tasks()
  if #tasks == 0 then fail("you have no tasks to show") end

  local items, by_id = {}, {}
  for _, task in ipairs(tasks) do
    by_id[task.api_id] = task
    items[#items + 1] = {
      id = task.api_id,
      title = task.id .. " · " .. task.title,
      subtitle = second_line(task),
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
        chosen = choose("Start a ClickUp task", true)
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
        task = (choose("Open a ClickUp task", false) or {})[1]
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
  if config.key_command and type(config.key_command) ~= "table" then
    error('clickup: key_command must be a list such as { "pass", "show", "clickup" }', 0)
  end

  define_actions()
  if config.bind then rex.bind(config.bind, "clickup_start") end
end

return M
