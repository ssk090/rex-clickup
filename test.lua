-- Run: luajit test.lua  (mocks the rex API, no network)
local actions, calls = {}, {}
rex = {
  action = function(a) actions[a.name] = a end, bind = function() end, log = function() end,
  json = { encode = function(t) return "{}" end, decode = function(s) return load("return " .. s)() end },
  ui = { pick = function(o) return o.items[1].id end },
  exec = function(args, o)
    local url = args[#args]; calls[#calls + 1] = url
    if args[1] == "/bin/bash" then -- parallel fetch: one answer per url, split by \030
      local out = ""
      for i = 5, #args do
        local one = rex.exec({ "curl", args[i] }).stdout
        out = out .. one .. "\n\030\n"
      end
      return { ok = true, stdout = out, stderr = "" }
    end
    local out = "{}"
    if url:find("/user$") then out = "{user={id=7,username='me'}}"
    elseif url:find("/team$") then out = "{teams={{id=99,name='W'}}}"
    elseif url:find("/team/99/task") then
      out = "{tasks={{id='abc',name='Fix: the log-in page!',url='https://x',status={status='to do',type='open'},list={id=5},date_updated='1700000000000'},{id='zzz',name='done',status={status='complete',type='done'}}}}"
    elseif url:find("/list/5") then
      out = "{statuses={{status='to do',type='open',orderindex=0},{status='in progress',type='custom',orderindex=1}}}"
    end
    return { ok = true, stdout = out, stderr = "" }
  end,
}
package.path = "./?.lua;" .. package.path
local M = dofile("init.lua"); M.setup{ key_command = { "echo", "pk_x" } }
local t = M.tasks()
assert(calls[#calls - 1]:find("page=0") and calls[#calls]:find("page=1"), "pages are fetched together")
assert(#t >= 1 and t[1].branch == "CU-abc_fix-the-log-in-page", t[1] and t[1].branch)
assert(t[1].updated == "2023-11-14")
local s, moved = M.start(t[1]); assert(s == "in progress" and moved)
assert(calls[#calls]:find("/task/abc$"))
M.setup{ spaces = { "11" }, folders = { "22", "33" } }
M.tasks()
assert(calls[#calls]:find("&space_ids%5B%5D=11&project_ids%5B%5D=22&project_ids%5B%5D=33", 1, true), calls[#calls])
-- A failed setup keeps the value it refused, so each case clears the one before.
assert(not pcall(M.setup, { spaces = { "1&x=2" } }), "an id is digits only")
assert(not pcall(M.setup, { spaces = "11" }), "spaces is a list")
assert(not pcall(M.setup, { spaces = false, folders = { 1500630000004054 } }), "a numeric id is refused")
assert(pcall(M.setup, { folders = false }), "with both cleared, setup passes")
print("ok")
