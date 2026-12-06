-- Keys from ~/.config/tmux/tmux.conf. Rex calls tmux windows "tabs".
local terminal = "com.superlogical.terminal"

local function process()
    local info = rex.block.call(terminal, "process", {})
    return info and info.foreground or {}
end

local function shell_layout(command, cwd, label)
    return { block = { flavor = terminal .. ".shell", label = label,
        options = { command = command, shell = command and "none" or nil, login = not command, cwd = cwd } } }
end

local function focused_window()
    local view = assert(rex.session.view{})
    for _, window in ipairs(view.windows) do
        if window.window_id == view.active_window_id then return window end
    end
end

local function popup(label, command, size)
    local margin = (1 - size) / 2
    return assert(rex.session.new_layer{
        layout = shell_layout(command, process().cwd, label),
        bounds = { margin, margin, size, size }, focus = true,
    })
end

local function action(name, title, run)
    rex.action{ name = name, title = title, run = run }
end

local function prefix(key, target, args)
    rex.bind("tmux-prefix/" .. key, target, args)
end

rex.mode("tmux-prefix", { exclusive = true })
action("english_prefix", "Show Prefix Shortcuts", function()
    local result = assert(rex.exec({ os.getenv("HOME") .. "/.config/rex/bin/select-abc" }))
    assert(result.ok, result.stderr)
    rex.client.queue("client.mode.enter", { name = "tmux-prefix", once = true })
end)
rex.bind("ctrl+[KeyA]", "english_prefix")
prefix("ctrl+a", "pane.send_key", { key = "ctrl+a" })
prefix("r", "client.config.reload")
prefix("m", "pane.zoom")
prefix("shift+9", "pane.copy_mode.enter")
rex.bind("alt+v", "pane.copy_mode.enter")

-- Preserve familiar tmux defaults under the new prefix as well.
prefix("c", "client.tab.new")
prefix("n", "client.tab.next")
prefix("p", "client.tab.previous")
prefix(",", "client.tab.rename")
prefix("[", "pane.copy_mode.enter")
prefix("]", "pane.paste")
prefix("z", "pane.zoom")
for i = 1, 9 do prefix(tostring(i), "client.tab.goto", { index = i }) end

for key, direction in pairs({ h = "left", j = "down", k = "up", l = "right" }) do
    prefix("shift+" .. key, "pane.resize", { direction = direction, amount = 5 })
    rex.bind("alt+[Key" .. key:upper() .. "]", function(ctx)
        local name = process().name or ""
        if name == "tmux" or name:find("vim") or name == "view" or name:find("fzf") then
            return false
        end
        if direction == "up" or direction == "down" then
            assert(rex.session.focus_direction{ direction = direction, wrap = false })
        else
            local window = focused_window()
            if not window or window.focused_block_id ~= ctx.block_id then return false end
            assert(rex.session.focus_direction{ direction = direction, wrap = false })
            if focused_window().focused_block_id == ctx.block_id then
                local result = assert(rex.exec({ "/opt/homebrew/bin/omniwmctl", "command", "focus", direction }))
                assert(result.ok, result.stderr)
            end
        end
        return true
    end)
end

for key, axis in pairs({ ["alt+\\"] = "horizontal", ["alt+-"] = "vertical" }) do
    rex.bind(key, function(ctx)
        local fg = process()
        if fg.name == "tmux" or (axis == "horizontal" and fg.name == "yazi") then return false end
        assert(rex.session.new_split{ anchor_id = ctx.block_id, direction = axis,
            side = "after", layout = shell_layout(nil, fg.cwd), focus = true })
        return true
    end)
end

rex.bind("alt+,", "client.tab.previous")
rex.bind("alt+.", "client.tab.next")
rex.bind("alt+shift+,", "session.previous")
rex.bind("alt+shift+.", "session.next")

action("last_tab", "Last Used Tab", function(ctx)
    assert(rex.call("focus_history.reverse", { session_id = ctx.session_id,
        not_window_id = focused_window().window_id }))
end)
prefix("tab", "last_tab")
action("last_session", "Last Used Session", function(ctx)
    local last = assert(rex.call("focus_history.reverse", { not_session_id = ctx.session_id }))
    if last.reversed then rex.client.queue("session.select", { session_id = last.session_id }) end
end)
rex.bind("ctrl+[Backslash]", "last_session")

local function new_session(name, dir)
    local created = assert(rex.call("session.create", { label = name,
        initial_windows = {{ layout = shell_layout(nil, dir) }} }))
    rex.client.queue("session.select", { session_id = created.session_id })
end
action("named_session", "New Named Session", function()
    local name = rex.ui.input{ title = "New session name" }
    if name and name:match("%S") then new_session(name, process().cwd) end
end)
prefix("t", "named_session")
prefix("o", "session.switch")
prefix("shift+o", "session.switch")
action("project_session", "Switch Session or Open Project", function()
    local items = {}
    for _, session in ipairs(assert(rex.call("session.list")).sessions) do
        table.insert(items, { id = session.session_id, title = session.label, icon = "terminal" })
    end
    local dirs = rex.exec({ "/opt/homebrew/bin/zoxide", "query", "--list" })
    if dirs and dirs.ok then
        for dir in dirs.stdout:gmatch("[^\n]+") do
            if #items >= 2000 then break end
            table.insert(items, { id = dir, icon = "folder" })
        end
    end
    local choice = rex.ui.pick{ title = "Sessions and projects", items = items }
    if not choice then return end
    if choice:sub(1, 1) == "/" then
        new_session(choice:match("([^/]+)$") or choice, choice)
    else
        rex.client.queue("session.select", { session_id = choice })
    end
end)
prefix("shift+t", "project_session")

action("float_lazygit", "Open Lazygit", function() popup("lazygit", { "/opt/homebrew/bin/lazygit" }, 0.9) end)
action("float_yazi", "Open Yazi", function() popup("yazi", { "/opt/homebrew/bin/yazi" }, 0.9) end)
prefix("g", "float_lazygit")
prefix("ctrl+y", "float_yazi")

action("edit_config", "Edit Configuration File", function()
    local files = { ".zshrc", ".config/zsh/aliases.zsh", ".config/tmux/tmux.conf",
        ".config/nvim/init.lua", ".config/wezterm/wezterm.lua", ".config/rex/init.lua" }
    local file = rex.ui.pick{ title = "Edit configuration", items = files }
    if file then popup("nvim", { "/opt/homebrew/bin/nvim", os.getenv("HOME") .. "/" .. file }, 0.85) end
end)
prefix("shift+f", "edit_config")

local scratch_label = "Scratch Shell"

local function toggle_scratch_shell()
    local window = focused_window()
    for _, layer in ipairs(window.layers) do
        if layer.kind == "floating" then
            for _, block in ipairs(layer.blocks) do
                if block.label == scratch_label or block.label == "tmux-scratch" then
                    if block.label ~= scratch_label then
                        assert(rex.session.set_block_label{ block_id = block.block_id, label = scratch_label })
                    end
                    local show = block.block_id ~= window.focused_block_id
                    assert(rex.session.set_layer_state{ layer_id = layer.layer_id,
                        state = show and "normal" or "minimized", focus = show })
                    return
                end
            end
        end
    end
    popup(scratch_label, nil, 0.8)
end

action("scratch_shell", "Toggle Scratch Shell", toggle_scratch_shell)
rex.bind("alt+[KeyE]", "client.quick_terminal.toggle")

action("pick_urls", "Open URLs from Scrollback", function()
    local chunk = assert(rex.block.call(terminal, "format", {
        format = "text", unwrap = true, trim = true, max_bytes = 524288,
    }))
    -- Keep the most recent part of very large histories for the picker.
    local text = chunk.content
    if chunk.id then
        local offset = math.max(0, chunk.total - 524288)
        local parts = {}
        repeat
            local part = assert(rex.block.call(terminal, "blob_read", {
                id = chunk.id, offset = offset, max_bytes = 524288,
            }))
            parts[#parts + 1] = part.data
            offset = offset + #part.data
        until part.eof or #part.data == 0
        text = table.concat(parts)
    end
    local items, seen = {}, {}
    for url in text:gmatch("https?://[^%s<>\"']+") do
        url = url:gsub("[.,;:!]+$", "")
        if not seen[url] then
            seen[url] = true
            items[#items + 1] = url
            if #items == 2000 then break end
        end
    end
    if #items == 0 then return end
    local selected = rex.ui.pick{ title = "Open URLs", items = items, multiple = true }
    for _, url in ipairs(selected or {}) do rex.client.queue("client.url.open", { url = url }) end
end)
prefix("u", "pick_urls")
