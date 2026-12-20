# ClickUp for Rex
<img width="1915" height="1194" alt="image" src="https://github.com/user-attachments/assets/939ca581-e657-454f-bbf0-7cd90d5555bc" />

<img width="1897" height="2055" alt="image" src="https://github.com/user-attachments/assets/af86278e-266a-473d-99fc-ecdf93df6f4f" />

Pick one of your [ClickUp](https://clickup.com) tasks from the [Rex](https://www.superlogical.com/rex) command palette. The task moves to In Progress and a window opens for it, named after it.

| In the command palette | Action | What it does |
| --- | --- | --- |
| ClickUp: Set API Key | `clickup_setup` | Asks for your personal API token, checks it with ClickUp, and stores it in the macOS Keychain. |
| ClickUp: Start a Task | `clickup_start` | Lists the tasks assigned to you that are not done. Tick one or several. Each one moves to In Progress and gets its own window. |
| ClickUp: Browse All Tasks | `clickup_browse` | Opens a side pane in the terminal listing every open task in every space (or in `spaces` and `folders`), whoever it is assigned to. Type to filter. Enter shows the task (details and description) in the same pane, `q` goes back, `ctrl-o` opens it on clickup.com, `ctrl-s` starts them (In Progress plus a window each), `ctrl-r` reloads, `esc` closes. Needs `fzf` and `jq`. |
| ClickUp: Browse All Tasks (Palette) | `clickup_palette` | The same list in the command palette. Each pick gets its own window. |
| ClickUp: Change a Task's Status | `clickup_status` | Pick one of your tasks, then one of its list's statuses. The task moves when you pick. |
| ClickUp: Open a Task in the Browser | `clickup_open` | Lists the same tasks and opens the one you pick on clickup.com. |

Both task actions take a task id, so they also work from a terminal or a script without the list:

```sh
rex do clickup_start id=86abc123
rex do clickup_open id=ENG-12     # a custom task id works too
```

## Install

```sh
git clone https://github.com/ssk090/rex-clickup ~/.config/rex/plugins/clickup
```

Add this to `~/.config/rex/init.lua`:

```lua
require("plugins.clickup").setup()
```

The board needs `fzf`, `jq` and `python3` on your PATH. Reload, then run **ClickUp: Set API Key** from the command palette, and **ClickUp: Browse All Tasks** to open the board:

```sh
rex config reload
```

It needs `curl` and a ClickUp personal API token.

## The API key

Create a token in ClickUp under your avatar, Settings, Apps, API Token (it starts with `pk_`). The easiest way to store it is the **ClickUp: Set API Key** action: paste the token, it is checked against ClickUp, then saved in the macOS Keychain in an item named `clickup-api-key`. It is handed to `security` on standard input, so it is not in a process list.

Do not put the token in `init.lua`. The plugin looks for it in three places, in this order:

1. **A command you name.** Anything that prints the token works, which covers most password managers:

   ```lua
   require("plugins.clickup").setup{
     key_command = { "op", "read", "op://Private/ClickUp/api token" },
   }
   ```

2. **The `CLICKUP_API_KEY` environment variable**, if it is set where Rex starts. A variable set only in your shell's profile may not reach Rex.

3. **The macOS Keychain** item `clickup-api-key`, which the setup action creates. By hand:

   ```sh
   security add-generic-password -a "$USER" -s clickup-api-key -w
   ```

The token is read when an action needs it, held in memory for at most 30 seconds, and never written to a file. It is given to `curl` on standard input, so it is never part of a command line.

## Options

Every option is optional.

| Option | Default | What it does |
| --- | --- | --- |
| `team` | your workspace | A workspace id. Without it, your only workspace is used, and you are asked if you have several. |
| `statuses` | every open one | Only list tasks in these status names, such as `{ "to do", "in progress" }`. Done and closed tasks are never listed. |
| `spaces` | every space | Only list tasks in these spaces, by id, such as `{ "90120000000" }`. |
| `folders` | every folder | Only list tasks in these folders, by id. Given with `spaces`, a task has to be in both. |
| `all_limit` | `500` | How many tasks Browse lists at most, across every space. |
| `limit` | `50` | How many of your tasks to list at most. The most recently updated come first. |
| `start` | `true` | Move a picked task to In Progress. More exactly: a task in an open status moves to its list's status named In Progress, or else the list's first custom status. One that is already started or done is left alone. `false` changes nothing in ClickUp. |
| `dir` | Rex's own | The folder the task's window opens in. `~` works. |
| `command` | none | Text typed into the new window and run. See below. |
| `bind` | none | A key for ClickUp: Start a Task, such as `"cmd+shift+k"`. |
| `key_command` | none | A command that prints the API token, as a list. |
| `on_pick` | none | A function called with each picked task, in place of opening a window. See below. |

### Only some spaces or folders

When one workspace holds several products, `spaces` and `folders` keep the tasks to yours. They apply to every action that lists tasks, Browse included.

```lua
require("plugins.clickup").setup{
  folders = { "90121234567", "90127654321" },
}
```

An id is the number after `/s/` in a space's link, or after `/f/` in a folder's. Give ids as strings. Lua writes a long number rounded, such as `1.5e+15`.

### A command for each task

In `command`, `{id}`, `{title}`, `{branch}`, `{url}` and `{description}` stand for the task's values. Each arrives quoted for the shell as a single word, so a title with spaces, quotes or `$` is safe.

`{branch}` follows ClickUp's own convention: `CU-<task id>_<title>`, in lower case with dashes, such as `CU-86abc123_fix-the-log-in-page`.

```lua
require("plugins.clickup").setup{
  dir     = "~/code/app",
  command = "git switch -c {branch} 2>/dev/null || git switch {branch}",
}
```

Hand the task to a coding agent. A placeholder set right against other quoted text makes one argument:

```lua
require("plugins.clickup").setup{
  dir     = "~/code/app",
  command = "claude 'Work on ClickUp task '{id}': '{title}",
}
```

`command` can also be a function that takes the task and returns the text. Nothing is quoted for you then.

### Doing something else with a picked task

```lua
local clickup = require("plugins.clickup")

clickup.setup{
  on_pick = function(task, ctx)
    rex.log("info", "starting " .. task.id .. " on " .. task.branch)
    clickup.open(task, ctx)   -- what the plugin does when there is no on_pick
  end,
}
```

A task is a table with `id`, `api_id`, `title`, `url`, `branch`, `description`, `state`, `state_type`, `priority`, `list` and `updated` (a date, `2026-12-09`). The module also gives you `clickup.tasks()`, `clickup.task(id)`, `clickup.start(task)`, `clickup.open(task, ctx)` and `clickup.save_key(key)`.

## What it reads, writes and runs

- It sends requests to `api.clickup.com` with your token. It reads your user, workspaces, spaces, folders, lists, tasks and list statuses. With `start` on, or when you use Change a Task's Status, it changes the status of a task you picked. It writes nothing else to ClickUp.
- It runs `curl`, the `key_command` you gave it, `security` to read or write the Keychain item on a Mac, and `open` or `xdg-open` for a link.
- It types `command` into the window it opens.

These run on the machine your configuration file is on.

## Where it works

macOS with Rex. Only the Keychain parts are Mac specific: on Linux use `key_command` or `CLICKUP_API_KEY`. Not tested on Linux.

Browse sends its requests in parallel through `bash` and `curl`, because ClickUp answers in seconds and an action has 30. The token still goes in on standard input.

## Test

`luajit test.lua` runs the Lua logic and `./test.sh` the board scripts, each against a mocked `rex`, with no network.

## License

MIT. This is a community plugin, modeled on [rex-linear](https://github.com/bedirhangull/rex-linear) and [rex-jira](https://github.com/herenereh/rex-jira). It is not made or endorsed by ClickUp or by Superlogical.
