-- Files.app controller (Kahlua Lua 5.5 — elementary OS 8 Pantheon Files)
-- Strictly uses Kahlua's freestanding stdlib subset and Milotic's ui_* / fs_* bindings.
-- Uses 3 top-level locals (C, S, F) to stay well below Kahlua's MAX_DECLS=96 & MAX_UPVALS=48.

local C = {
    MAX_TABS = 8,
    MAX_CLOSED_TABS = 10,
    MAX_UNDO = 10,
    VOLUME_CAP = 16777216, -- 16 MiB GFS volume
    GRID_ZOOMS = {
        { size = 48,  pct = 75,  cols = 6, gap = 14, cls = "grid-z48"  },
        { size = 64,  pct = 100, cols = 5, gap = 17, cls = "grid-z64"  },
        { size = 96,  pct = 150, cols = 4, gap = 24, cls = "grid-z96"  },
        { size = 128, pct = 200, cols = 3, gap = 28, cls = "grid-z128" },
        { size = 192, pct = 300, cols = 2, gap = 36, cls = "grid-z192" },
        { size = 256, pct = 400, cols = 2, gap = 40, cls = "grid-z256" },
    },
    LIST_ZOOMS = {
        { size = 16, pct = 50,  cls = "list-z16" },
        { size = 24, pct = 75,  cls = "list-z24" },
        { size = 32, pct = 100, cls = "list-z32" },
        { size = 48, pct = 150, cls = "list-z48" },
        { size = 64, pct = 200, cls = "list-z64" },
    },
    MILLER_ZOOMS = {
        { size = 16, pct = 50,  cls = "miller-z16" },
        { size = 24, pct = 75,  cls = "miller-z24" },
        { size = 32, pct = 100, cls = "miller-z32" },
        { size = 48, pct = 150, cls = "miller-z48" },
    },
    COLOR_TAGS = {
        { id = "none",   label = "No Tag"  },
        { id = "blue",   label = "Blue"    },
        { id = "mint",   label = "Mint"    },
        { id = "green",  label = "Green"   },
        { id = "yellow", label = "Yellow"  },
        { id = "orange", label = "Orange"  },
        { id = "red",    label = "Red"     },
        { id = "pink",   label = "Pink"    },
        { id = "purple", label = "Purple"  },
        { id = "brown",  label = "Brown"   },
        { id = "slate",  label = "Slate"   },
    },
    APP_ICONS = {
        ["terminal.app"]    = "utilities-terminal",
        ["files.app"]       = "system-file-manager",
        ["settings.app"]    = "preferences-system",
        ["code.app"]        = "accessories-text-editor",
        ["showcase.app"]    = "applications-development",
        ["onboarding.app"]  = "system-software-install",
        ["calculator.app"]  = "accessories-calculator",
        ["monitor.app"]     = "utilities-system-monitor",
        ["imageviewer.app"] = "multimedia-photo-viewer",
        ["photos.app"]      = "multimedia-photo-viewer",
    },
}

local S = {
    -- Preferences & zoom levels
    show_hidden = false,
    sort_by = "name",           -- "name" | "size" | "type" | "kind"
    sort_asc = true,
    sort_dirs_first = true,
    singleclick_select = false, -- false = elementary default (single-click folders)
    show_preview = true,
    bm_expanded = true,
    dev_expanded = true,
    grid_zoom = 2,              -- 64pt (100%)
    list_zoom = 3,              -- 32pt (100%)
    miller_zoom = 3,            -- 32pt (100%)
    win_width = 1000,           -- tracked viewport width for responsive icon grid
    grid_cols = 5,              -- active responsive column count

    -- Tabs, closed-tabs stack, bookmarks, tags & trash origin map
    tabs = {
        {
            path = "/Home", history = { "/Home" }, hist_idx = 1,
            view_mode = "grid", selected = {}, anchor_idx = 0, cursor_idx = 0,
            search = "", show_hidden_override = false, not_found = false,
        },
    },
    active_tab = 1,
    closed_tabs = {},
    bookmarks = {},
    color_tags = {},
    trash_origins = {},

    -- Directory & UI node caches
    raw_entries = {},
    visible = {},
    hidden_only = false,
    dir_counts = {},
    m_parent = {},
    m_parent_dir = "",
    m_right = {},
    m_right_dir = "",
    crumb_paths = {},
    grid_lbl_nids = {},
    grid_bdg_nids = {},
    list_bdg_nids = {},
    vol_used = 0,
    vol_permille = 10,

    -- LocationBar, search popover & overlay state
    loc_mode = "crumbs",        -- "crumbs" | "edit" | "search"
    path_text = "/Home",
    path_comp = "",
    search_res = {},
    search_cur = 0,
    overlay = nil,              -- nil | "app_menu" | "search" | "props" | "bulk_rename" | "conflict"

    -- Inline prompt bar
    prompt_mode = nil,          -- nil | "mkdir" | "rename" | "bookmark_rename"
    prompt_text = "",
    prompt_path = "",
    prompt_name = "",
    prompt_is_app = false,
    prompt_bm_idx = 0,

    -- Clipboard & Undo/Redo stacks
    clip = { mode = nil, items = {}, path_set = {} },
    undo = {},
    redo = {},

    -- Context menus & pending delete state
    ctx_tab = 0,
    ctx_crumb = 0,
    ctx_bm = 0,
    ctx_place = "",
    ctx_sibs = {},
    back_steps = {},
    fwd_steps = {},
    del_items = {},
    del_mode = "permanent",

    -- Properties modal
    props_items = {},
    props_dir = "/Home",
    props_name = "",
    props_orig = "",
    props_is_app = false,

    -- Bulk rename modal
    bulk_items = {},
    bulk_mode = 0,              -- 0=Keep, 1=Replace, 2=Modify
    bulk_replace = "",
    bulk_find = "",
    bulk_sub = "",
    bulk_prefix = "",
    bulk_suffix = "",
    bulk_seq = false,
    bulk_seq_start = 1,
    bulk_plan = {},
    bulk_err = false,

    -- Conflict resolution queue
    paste_q = nil,
    conflict_name = "",
    conflict_all = false,
}

local F = {}

-- ============================================================================
-- Pure String, Path, Formatting & Classification Helpers
-- ============================================================================

function F.tab()
    return S.tabs[S.active_tab]
end

function F.has_mod(mods, bit)
    if mods == nil then return false end
    return (math.floor(mods / bit) % 2) == 1
end

function F.trim(s)
    if s == nil then return "" end
    local n = string.len(s)
    local lo = 1
    while lo <= n do
        local c = string.sub(s, lo, lo)
        if c ~= " " and c ~= "\t" and c ~= "\r" and c ~= "\n" then break end
        lo = lo + 1
    end
    local hi = n
    while hi >= lo do
        local c = string.sub(s, hi, hi)
        if c ~= " " and c ~= "\t" and c ~= "\r" and c ~= "\n" then break end
        hi = hi - 1
    end
    if hi < lo then return "" end
    return string.sub(s, lo, hi)
end

function F.starts_with(s, prefix)
    local sl, pl = string.len(s), string.len(prefix)
    return sl >= pl and string.sub(s, 1, pl) == prefix
end

function F.ends_with(s, suffix)
    local sl, sufl = string.len(s), string.len(suffix)
    return sl >= sufl and string.sub(s, sl - sufl + 1, sl) == suffix
end

-- Plain substring search immune to Lua pattern metacharacters
function F.find_plain(hay, needle, init)
    local hl, nl = string.len(hay), string.len(needle)
    if nl == 0 then return init or 1 end
    local start_i = math.max(1, init or 1)
    local limit = hl - nl + 1
    for i = start_i, limit do
        if string.sub(hay, i, i + nl - 1) == needle then return i end
    end
    return nil
end

function F.replace_plain(s, needle, repl)
    if needle == nil or needle == "" then return s end
    local out = {}
    local pos, sl, nl = 1, string.len(s), string.len(needle)
    while pos <= sl do
        local found = F.find_plain(s, needle, pos)
        if found == nil then
            table.insert(out, string.sub(s, pos, sl))
            break
        end
        if found > pos then table.insert(out, string.sub(s, pos, found - 1)) end
        table.insert(out, repl or "")
        pos = found + nl
    end
    return table.concat(out)
end

function F.is_hidden(name)
    if name == nil or name == "" then return false end
    local a = string.sub(name, 1, 1)
    local z = string.sub(name, string.len(name), string.len(name))
    return a == "." or a == "~" or z == "~"
end

function F.split_ext(name)
    local lo = string.lower(name)
    local comp = { ".tar.gz", ".tar.xz", ".tar.bz2", ".tar.zst" }
    for i = 1, #comp do
        local ext = comp[i]
        if F.ends_with(lo, ext) and string.len(name) > string.len(ext) then
            local cut = string.len(name) - string.len(ext)
            return string.sub(name, 1, cut), string.sub(name, cut + 1, string.len(name))
        end
    end
    local n = string.len(name)
    for i = n, 2, -1 do
        if string.sub(name, i, i) == "." then
            return string.sub(name, 1, i - 1), string.sub(name, i, n)
        end
    end
    return name, ""
end

function F.split_segs(path)
    local segs = {}
    local n, i = string.len(path), 1
    while i <= n do
        while i <= n and string.sub(path, i, i) == "/" do i = i + 1 end
        if i > n then break end
        local s = i
        while i <= n and string.sub(path, i, i) ~= "/" do i = i + 1 end
        table.insert(segs, string.sub(path, s, i - 1))
    end
    return segs
end

function F.norm_path(raw, base_dir)
    local p = F.trim(raw or "")
    if p == "" then return "/" end
    if p == "~" or p == "/~" then
        p = "/Home"
    elseif F.starts_with(p, "~/") then
        p = "/Home/" .. string.sub(p, 3, string.len(p))
    elseif F.starts_with(p, "/~/") then
        p = "/Home/" .. string.sub(p, 4, string.len(p))
    elseif string.sub(p, 1, 1) ~= "/" then
        if base_dir ~= nil and base_dir ~= "" and base_dir ~= "/" then
            p = base_dir .. "/" .. p
        else
            p = "/" .. p
        end
    end
    local segs = F.split_segs(p)
    local out = {}
    for i = 1, #segs do
        local seg = segs[i]
        if seg == ".." then
            if #out > 0 then table.remove(out) end
        elseif seg ~= "." and seg ~= "" then
            table.insert(out, seg)
        end
    end
    if #out == 0 then return "/" end
    return "/" .. table.concat(out, "/")
end

function F.join(base, name)
    if base == "/" or base == "" then return "/" .. name end
    return base .. "/" .. name
end

function F.parent(path)
    if path == "/" or path == "" then return "/" end
    local segs = F.split_segs(path)
    if #segs <= 1 then return "/" end
    table.remove(segs)
    return "/" .. table.concat(segs, "/")
end

function F.leaf(path)
    local segs = F.split_segs(path)
    return (#segs == 0) and "" or segs[#segs]
end

function F.display_name(path)
    if path == "/" or path == "" then return "Groudon HD" end
    if path == "/Home" then return "Home" end
    if path == "/Trash" then return "Trash" end
    local segs = F.split_segs(path)
    return (#segs == 0) and "Groudon HD" or segs[#segs]
end

function F.is_app_bundle(ent)
    if ent == nil then return false end
    local lo = string.lower(ent.name or "")
    return ent.is_app == true or F.ends_with(lo, ".app")
end

function F.is_plain_dir(ent)
    return ent ~= nil and ent.is_dir == true and (not F.is_app_bundle(ent))
end

function F.entry_display_name(dir_path, ent)
    if ent == nil then return "" end
    local name = ent.name or ""
    if F.norm_path(dir_path or "") == "/Applications" and F.is_app_bundle(ent) and F.ends_with(string.lower(name), ".app") and string.len(name) > 4 then
        return string.sub(name, 1, string.len(name) - 4)
    end
    return name
end

function F.is_descendant_or_same(anc, tgt)
    local a, t = F.norm_path(anc), F.norm_path(tgt)
    return a == t or a == "/" or F.starts_with(t, a .. "/")
end

function F.fmt_size(bytes)
    local b = math.max(0, bytes or 0)
    if b >= 1048576 then
        local t = math.floor((b * 10) / 1048576)
        local w, fr = math.floor(t / 10), t % 10
        return (fr == 0 or w >= 10) and (tostring(w) .. " MiB") or (tostring(w) .. "." .. tostring(fr) .. " MiB")
    elseif b >= 1024 then
        local t = math.floor((b * 10) / 1024)
        local w, fr = math.floor(t / 10), t % 10
        return (fr == 0 or w >= 10) and (tostring(w) .. " KiB") or (tostring(w) .. "." .. tostring(fr) .. " KiB")
    end
    return tostring(b) .. " B"
end

function F.fmt_bytes(bytes)
    local b = bytes or 0
    return F.fmt_size(b) .. " (" .. tostring(b) .. " B)"
end

function F.fmt_items(cnt)
    if cnt == 0 then return "Empty" end
    if cnt == 1 then return "1 item" end
    return tostring(cnt) .. " items"
end

function F.is_text_file(name)
    local lo = string.lower(name or "")
    local exts = { ".lua", ".hydro", ".asm", ".toml", ".uiml", ".css", ".md", ".txt", ".gvec" }
    for i = 1, #exts do
        if F.ends_with(lo, exts[i]) then return true end
    end
    return false
end

function F.is_image(name)
    local lo = string.lower(name or "")
    return F.ends_with(lo, ".png") or F.ends_with(lo, ".bmp") or F.ends_with(lo, ".jpg")
end

function F.is_previewable(ent)
    if ent == nil then return false end
    if F.is_app_bundle(ent) then return true end
    if ent.is_dir then return false end
    local lo = string.lower(ent.name or "")
    return F.ends_with(lo, ".gvec") or F.ends_with(lo, ".gvecb") or F.ends_with(lo, ".png")
end

function F.crumb_icon(path, seg)
    if path == "/" then return "drive-harddisk-symbolic" end
    if path == "/Home" then return "go-home-symbolic" end
    if path == "/Applications" then return "application-x-executable-symbolic" end
    if path == "/Settings" then return "preferences-system-symbolic" end
    if path == "/System" then return "applications-system-symbolic" end
    if path == "/Temp" then return "folder-symbolic" end
    if path == "/Trash" then return "user-trash-symbolic" end
    if path == "/Volumes" then return "drive-harddisk-symbolic" end
    local lo = string.lower(seg or "")
    if lo == "documents" then return "folder-documents-symbolic" end
    if lo == "downloads" then return "folder-download-symbolic" end
    if lo == "music" then return "folder-music-symbolic" end
    if lo == "pictures" then return "folder-pictures-symbolic" end
    if lo == "videos" then return "folder-videos-symbolic" end
    return nil
end

function F.entry_icon(ent)
    local lo = string.lower(ent.name or "")
    if F.is_app_bundle(ent) then
        return C.APP_ICONS[lo] or "application-default-icon"
    end
    if ent.is_dir then
        if lo == "home" then return "user-home" end
        if lo == "applications" then return "application-x-executable" end
        if lo == "settings" then return "preferences-system" end
        if lo == "system" then return "applications-system" end
        if lo == "temp" then return "folder" end
        if lo == "trash" then return "user-trash" end
        if lo == "volumes" then return "drive-harddisk" end
        if lo == "documents" then return "folder-documents" end
        if lo == "downloads" then return "folder-download" end
        if lo == "music" then return "folder-music" end
        if lo == "pictures" then return "folder-pictures" end
        if lo == "videos" then return "folder-videos" end
        return "folder"
    end
    if F.ends_with(lo, ".gex") then return "application-x-executable" end
    if F.ends_with(lo, ".lua") or F.ends_with(lo, ".hydro") or F.ends_with(lo, ".asm") then return "text-x-script" end
    if F.ends_with(lo, ".css") then return "text-css" end
    if F.ends_with(lo, ".md") then return "text-markdown" end
    if F.ends_with(lo, ".gvec") or F.ends_with(lo, ".gvecb") then return "applications-graphics" end
    if F.is_image(ent.name) then return "image-x-generic" end
    return "text-x-generic"
end

function F.entry_kind(ent)
    local lo = string.lower(ent.name or "")
    if F.is_app_bundle(ent) then return "Application" end
    if ent.is_dir then return "Folder" end
    if F.ends_with(lo, ".gex") then return "Executable" end
    if F.ends_with(lo, ".lua") then return "Lua Script" end
    if F.ends_with(lo, ".hydro") then return "Hydro Source" end
    if F.ends_with(lo, ".asm") then return "Kyogre Assembly" end
    if F.ends_with(lo, ".toml") then return "TOML Config" end
    if F.ends_with(lo, ".uiml") then return "UIML Layout" end
    if F.ends_with(lo, ".css") then return "Stylesheet" end
    if F.ends_with(lo, ".md") then return "Markdown" end
    if F.ends_with(lo, ".gvec") or F.ends_with(lo, ".gvecb") then return "GVEC Graphic" end
    if F.is_image(ent.name) then return "Image" end
    if F.ends_with(lo, ".txt") then return "Plain Text" end
    if F.ends_with(lo, ".grd") or F.ends_with(lo, ".gvp") or F.ends_with(lo, ".gfnt") then return "Archive" end
    return "File"
end

function F.storage_tag(ent)
    if ent.generation ~= nil and ent.generation > 0 then
        return "Gen #" .. tostring(ent.generation)
    end
    if F.is_app_bundle(ent) then return "Application Bundle" end
    if ent.is_dir then return "GFS Dir" end
    local lo = string.lower(ent.name or "")
    if F.ends_with(lo, ".gex") then return "GEX1 Image" end
    return "GFS CoW"
end

function F.parse_idx(node_id, prefix)
    if type(node_id) ~= "string" then return 0 end
    local pl = string.len(prefix)
    if string.len(node_id) <= pl or string.sub(node_id, 1, pl) ~= prefix then return 0 end
    local idx = tonumber(string.sub(node_id, pl + 1, string.len(node_id)))
    return (idx ~= nil and idx >= 1) and idx or 0
end

function F.valid_name(name)
    return name ~= nil and name ~= "" and name ~= "." and name ~= ".." and F.find_plain(name, "/") == nil
end

-- ============================================================================
-- GFS Existence, Child Counts & Bounded Recursive Operations
-- ============================================================================

function F.dir_exists(path)
    local target = F.norm_path(path)
    if target == "/" then return true end
    local raw = ui_list_dir(target)
    if raw == nil then return false end
    if #raw > 0 then return true end
    local praw = ui_list_dir(F.parent(target))
    if praw == nil then return false end
    local lf = F.leaf(target)
    for i = 1, #praw do
        if praw[i].name == lf and praw[i].is_dir then return true end
    end
    return false
end

function F.mkdir_p(path)
    local segs = F.split_segs(F.norm_path(path))
    local cur = ""
    for i = 1, #segs do
        cur = cur .. "/" .. segs[i]
        if not F.dir_exists(cur) then
            if not fs_mkdir(cur) then return false end
        end
    end
    return true
end

function F.find_in_dir(dir_path, name)
    local raw = ui_list_dir(dir_path)
    if raw == nil then return nil end
    for i = 1, #raw do
        if raw[i].name == name then return raw[i] end
    end
    return nil
end

function F.unique_name(dir_path, desired, copy_style)
    local raw = ui_list_dir(dir_path)
    if raw == nil then return desired end
    local ex = {}
    for i = 1, #raw do ex[raw[i].name] = true end
    if (not copy_style) and (not ex[desired]) then return desired end
    local stem, ext = F.split_ext(desired)
    if copy_style then
        local cand = stem .. " (copy)" .. ext
        local n = 2
        while ex[cand] do
            cand = stem .. " (copy " .. tostring(n) .. ")" .. ext
            n = n + 1
        end
        return cand
    end
    local n = 2
    local cand = stem .. " (" .. tostring(n) .. ")" .. ext
    while ex[cand] do
        n = n + 1
        cand = stem .. " (" .. tostring(n) .. ")" .. ext
    end
    return cand
end

function F.child_count(full_path, inc_hidden)
    local key = full_path .. (inc_hidden and "|1" or "|0")
    if S.dir_counts[key] ~= nil then return S.dir_counts[key] end
    local raw = ui_list_dir(full_path)
    local cnt = 0
    if raw ~= nil then
        for i = 1, #raw do
            if inc_hidden or (not F.is_hidden(raw[i].name)) then cnt = cnt + 1 end
        end
    end
    S.dir_counts[key] = cnt
    return cnt
end

function F.deep_stats(root_path)
    local dirs, files, bytes = 0, 0, 0
    local queue = { { path = root_path, depth = 0 } }
    local head, visited, max_dirs = 1, 0, 32
    while head <= #queue and visited < max_dirs do
        local cur = queue[head]
        head = head + 1
        visited = visited + 1
        local entries = ui_list_dir(cur.path)
        if entries ~= nil then
            for i = 1, #entries do
                local ent = entries[i]
                if ent.is_dir then
                    dirs = dirs + 1
                    if cur.depth < 3 and #queue < max_dirs then
                        table.insert(queue, { path = F.join(cur.path, ent.name), depth = cur.depth + 1 })
                    end
                else
                    files = files + 1
                    bytes = bytes + (ent.size or 0)
                end
            end
        end
    end
    return dirs, files, bytes
end

function F.copy_recursive(src, dst, is_dir)
    if not is_dir then return fs_copy(src, dst) end
    if F.is_descendant_or_same(src, dst) then return false end
    if (not F.dir_exists(dst)) and (not fs_mkdir(dst)) then return false end
    local queue = { { s = src, d = dst, depth = 0 } }
    local head, visited, max_dirs = 1, 0, 32
    while head <= #queue and visited < max_dirs do
        local cur = queue[head]
        head = head + 1
        visited = visited + 1
        local entries = ui_list_dir(cur.s)
        if entries ~= nil then
            for i = 1, #entries do
                local ent = entries[i]
                local cs, cd = F.join(cur.s, ent.name), F.join(cur.d, ent.name)
                if ent.is_dir then
                    if (not F.dir_exists(cd)) and (not fs_mkdir(cd)) then return false end
                    if cur.depth < 3 and #queue < max_dirs then
                        table.insert(queue, { s = cs, d = cd, depth = cur.depth + 1 })
                    end
                else
                    if not fs_copy(cs, cd) then return false end
                end
            end
        end
    end
    return true
end

function F.delete_recursive(path, is_dir)
    if not is_dir then return fs_delete(path) end
    local dirs = { { path = path, depth = 0 } }
    local head, max_dirs = 1, 32
    while head <= #dirs and head <= max_dirs do
        local cur = dirs[head]
        head = head + 1
        local entries = ui_list_dir(cur.path)
        if entries ~= nil then
            for i = 1, #entries do
                local ent = entries[i]
                local cp = F.join(cur.path, ent.name)
                if ent.is_dir then
                    if cur.depth < 3 and #dirs < max_dirs then
                        table.insert(dirs, { path = cp, depth = cur.depth + 1 })
                    end
                else
                    fs_delete(cp)
                end
            end
        end
    end
    for i = #dirs, 1, -1 do
        if not fs_delete(dirs[i].path) then return false end
    end
    return true
end

function F.move_item(src, dst, is_dir)
    if src == dst then return true end
    if is_dir and F.is_descendant_or_same(src, dst) then return false end
    if fs_rename(src, dst) then return true end
    if F.copy_recursive(src, dst, is_dir) then
        if F.delete_recursive(src, is_dir) then return true end
        F.delete_recursive(dst, is_dir)
    end
    return false
end

-- ============================================================================
-- Dotfile-Last Comparator & Filtering
-- ============================================================================

function F.cmp_names(a_raw, b_raw)
    local a, b = a_raw or "", b_raw or ""
    local ad = string.len(a) > 0 and (string.sub(a, 1, 1) == "." or string.sub(a, 1, 1) == "#")
    local bd = string.len(b) > 0 and (string.sub(b, 1, 1) == "." or string.sub(b, 1, 1) == "#")
    if ad ~= bd then return ad and 1 or -1 end
    local la, lb = string.lower(a), string.lower(b)
    if la < lb then return -1 elseif la > lb then return 1 end
    if a < b then return -1 elseif a > b then return 1 end
    return 0
end

function F.entry_before(a, b, base_dir, allow_h)
    local adir, bdir = F.is_plain_dir(a), F.is_plain_dir(b)
    if S.sort_dirs_first and (adir ~= bdir) then
        return adir == true
    end
    local cmp = 0
    if S.sort_by == "size" then
        if adir and bdir then
            local ca, cb = F.child_count(F.join(base_dir, a.name), allow_h), F.child_count(F.join(base_dir, b.name), allow_h)
            cmp = (ca < cb) and -1 or ((ca > cb) and 1 or 0)
        elseif adir ~= bdir then
            cmp = adir and -1 or 1
        else
            local sa, sb = a.size or 0, b.size or 0
            cmp = (sa < sb) and -1 or ((sa > sb) and 1 or 0)
        end
    elseif S.sort_by == "type" then
        local ta, tb = string.lower(F.entry_kind(a)), string.lower(F.entry_kind(b))
        cmp = (ta < tb) and -1 or ((ta > tb) and 1 or 0)
    elseif S.sort_by == "kind" then
        local ka, kb = string.lower(F.storage_tag(a)), string.lower(F.storage_tag(b))
        cmp = (ka < kb) and -1 or ((ka > kb) and 1 or 0)
    end
    if cmp == 0 then cmp = F.cmp_names(F.entry_display_name(base_dir, a), F.entry_display_name(base_dir, b)) end
    if S.sort_asc then return cmp < 0 end
    return cmp > 0
end

function F.filter_and_sort(raw, query, path, force_name, override_h)
    local out = {}
    if raw == nil then return out end
    local q = string.lower(F.trim(query or ""))
    local allow_h = S.show_hidden or (override_h == true) or (path == "/Trash")
    for i = 1, #raw do
        local ent = raw[i]
        local name = ent.name or ""
        local allow = (not F.is_hidden(name)) or allow_h or (force_name ~= nil and name == force_name)
        if allow and (q == "" or F.find_plain(string.lower(name), q) ~= nil) then
            table.insert(out, ent)
        end
    end
    for i = 2, #out do
        local key, j = out[i], i - 1
        while j >= 1 and F.entry_before(key, out[j], path, allow_h) do
            out[j + 1] = out[j]
            j = j - 1
        end
        out[j + 1] = key
    end
    return out
end

-- ============================================================================
-- Multi-Selection Helpers
-- ============================================================================

function F.sel_indices(t)
    local tab = t or F.tab()
    local list = {}
    for i = 1, #S.visible do
        if tab.selected[i] then table.insert(list, i) end
    end
    return list
end

function F.sel_count(t)
    local tab = t or F.tab()
    local c = 0
    for i = 1, #S.visible do
        if tab.selected[i] then c = c + 1 end
    end
    return c
end

function F.primary_sel(t)
    local tab = t or F.tab()
    if tab.cursor_idx >= 1 and tab.cursor_idx <= #S.visible and tab.selected[tab.cursor_idx] then
        return tab.cursor_idx
    end
    for i = 1, #S.visible do
        if tab.selected[i] then return i end
    end
    return 0
end

function F.clear_sel(t)
    local tab = t or F.tab()
    tab.selected = {}
    tab.anchor_idx = 0
    tab.cursor_idx = 0
end

-- ============================================================================
-- Sidebar, Volume Bar, HeaderBar, LocationBar & TabBar Updaters
-- ============================================================================

function F.sync_trash_icon()
    local raw = ui_list_dir("/Trash")
    ui_set_icon("place-trash-icon", (raw ~= nil and #raw > 0) and "user-trash-full-symbolic" or "user-trash-symbolic")
end

function F.refresh_volume()
    local _, _, used = F.deep_stats("/")
    if used == 0 then
        local info = fs_volume_info()
        if info ~= nil and info.used_bytes ~= nil then used = info.used_bytes end
    end
    S.vol_used = used
    local pm = math.floor((used * 1000) / C.VOLUME_CAP)
    if used > 0 and pm < 10 then pm = 10 end
    if pm > 1000 then pm = 1000 end
    S.vol_permille = pm
    ui_set_value("disk-usage-bar", pm)
    ui_remove_class("disk-usage-bar", "usage-warn")
    ui_remove_class("disk-usage-bar", "usage-crit")
    if pm >= 950 then ui_add_class("disk-usage-bar", "usage-crit")
    elseif pm >= 900 then ui_add_class("disk-usage-bar", "usage-warn") end
    local free_b = math.max(0, C.VOLUME_CAP - used)
    ui_set_tooltip("place-root", "/\n" .. F.fmt_size(free_b) .. " free\n" .. F.fmt_size(used) .. " used of " .. F.fmt_size(C.VOLUME_CAP))
    F.sync_trash_icon()
end

function F.rebuild_bookmarks()
    ui_clear("user-bookmarks-list")
    if #S.bookmarks == 0 then
        ui_add_class("user-bookmarks-list", "hidden")
        return
    end
    ui_remove_class("user-bookmarks-list", "hidden")
    local cur = F.tab().path
    for i = 1, #S.bookmarks do
        local bm = S.bookmarks[i]
        local nid = ui_add("user-bookmarks-list", {
            tag = "box", id = "ubm-" .. tostring(i), checked = (cur == bm.path), tooltip = bm.path,
            on_click = "on_user_bookmark_click", on_context_menu = "on_user_bookmark_context",
        })
        if nid ~= nil then
            ui_add(nid, { tag = "icon", icon = F.crumb_icon(bm.path, F.leaf(bm.path)) or "folder-symbolic", size = 16 })
            ui_add(nid, { tag = "label", class = "sidebar-row-label", text = bm.label })
        end
    end
end

function F.update_places(path)
    ui_set_checked("place-home", path == "/Home")
    ui_set_checked("place-documents", path == "/Home/Documents")
    ui_set_checked("place-downloads", path == "/Home/Downloads")
    ui_set_checked("place-pictures", path == "/Home/Pictures")
    ui_set_checked("place-projects", path == "/Home/Projects")
    ui_set_checked("place-apps", path == "/Applications")
    ui_set_checked("place-settings", path == "/Settings")
    ui_set_checked("place-trash", path == "/Trash")
    ui_set_checked("place-root", path == "/")
    for i = 1, #S.bookmarks do
        ui_set_checked("ubm-" .. tostring(i), path == S.bookmarks[i].path)
    end
end

function F.add_bookmark(path)
    local target = F.norm_path(path)
    if target == "/" or target == "/Home" or target == "/Home/Documents" or target == "/Home/Downloads" or target == "/Home/Pictures" or target == "/Home/Projects" or target == "/Applications" or target == "/Settings" or target == "/Trash" then
        ui_show_toast("Already pinned in sidebar")
        return
    end
    for i = 1, #S.bookmarks do
        if S.bookmarks[i].path == target then
            ui_show_toast("Already bookmarked: " .. S.bookmarks[i].label)
            return
        end
    end
    local lbl = F.display_name(target)
    table.insert(S.bookmarks, { path = target, label = lbl })
    F.rebuild_bookmarks()
    ui_show_toast("Bookmarked \"" .. lbl .. "\"")
end

function F.update_nav_buttons()
    local t = F.tab()
    ui_set_disabled("btn-back", t.hist_idx <= 1)
    ui_set_disabled("btn-forward", t.not_found or (t.hist_idx >= #t.history))
end

function F.update_view_switcher()
    local t = F.tab()
    local idx = (t.view_mode == "list") and 1 or ((t.view_mode == "miller") and 2 or 0)
    ui_set_value("view-switcher", idx)
    ui_set_disabled("view-switcher", t.not_found)
end

function F.update_sort_headers()
    local ico = S.sort_asc and "pan-up-symbolic" or "pan-down-symbolic"
    local cols = { { "name", "sort-icon-name" }, { "size", "sort-icon-size" }, { "type", "sort-icon-type" }, { "kind", "sort-icon-kind" } }
    for i = 1, #cols do
        if S.sort_by == cols[i][1] then
            ui_set_icon(cols[i][2], ico)
            ui_remove_class(cols[i][2], "hidden")
        else
            ui_add_class(cols[i][2], "hidden")
        end
    end
end

function F.rebuild_crumbs()
    local segs = F.split_segs(F.tab().path)
    S.crumb_paths = { "/" }
    ui_clear("crumb-list")
    ui_add("crumb-list", {
        tag = "button", id = "crumb-1",
        class = (#segs == 0) and "flat crumb-btn crumb-current" or "flat crumb-btn",
        icon = "drive-harddisk-symbolic", text = "Groudon HD", tooltip = "Go to Groudon HD (/)",
        on_click = "on_crumb_click", on_context_menu = "on_crumb_context",
    })
    local built = ""
    for i = 1, #segs do
        local seg = segs[i]
        built = built .. "/" .. seg
        local ci = i + 1
        S.crumb_paths[ci] = built
        ui_add("crumb-list", { tag = "icon", icon = "pan-end-symbolic", size = 12 })
        local txt = (built == "/Trash") and "Trash" or ((built == "/Home") and "Home" or seg)
        local spec = {
            tag = "button", id = "crumb-" .. tostring(ci),
            class = (i == #segs) and "flat crumb-btn crumb-current" or "flat crumb-btn",
            text = txt, tooltip = "Go to " .. built,
            on_click = "on_crumb_click", on_context_menu = "on_crumb_context",
        }
        local sp = F.crumb_icon(built, seg)
        if sp ~= nil then spec.icon = sp end
        ui_add("crumb-list", spec)
    end
    if #segs <= 1 then ui_remove_class("crumb-placeholder", "hidden")
    else ui_add_class("crumb-placeholder", "hidden") end
end

function F.update_completion(raw_text)
    S.path_comp = ""
    local t = F.trim(raw_text or "")
    if t == "" or F.find_plain(t, "/") == nil then
        ui_add_class("btn-path-complete", "hidden")
        return
    end
    local exp = F.starts_with(t, "~/") and ("/Home/" .. string.sub(t, 3, string.len(t))) or t
    local n, last_sl = string.len(exp), 0
    for i = n, 1, -1 do
        if string.sub(exp, i, i) == "/" then last_sl = i; break end
    end
    if last_sl == 0 or last_sl == n then
        ui_add_class("btn-path-complete", "hidden")
        return
    end
    local pdir = (last_sl > 1) and F.norm_path(string.sub(exp, 1, last_sl - 1)) or "/"
    local pref = string.lower(string.sub(exp, last_sl + 1, n))
    local entries = ui_list_dir(pdir)
    if entries == nil then ui_add_class("btn-path-complete", "hidden"); return end
    local matches = {}
    for i = 1, #entries do
        if entries[i].is_dir and F.starts_with(string.lower(entries[i].name), pref) then
            table.insert(matches, entries[i].name)
        end
    end
    if #matches == 0 then ui_add_class("btn-path-complete", "hidden"); return end
    local common = matches[1]
    for i = 2, #matches do
        local m = matches[i]
        local lim, k = math.min(string.len(common), string.len(m)), 0
        while k < lim and string.lower(string.sub(common, k + 1, k + 1)) == string.lower(string.sub(m, k + 1, k + 1)) do
            k = k + 1
        end
        common = string.sub(common, 1, k)
    end
    if string.len(common) <= string.len(pref) and #matches > 1 then
        ui_add_class("btn-path-complete", "hidden")
        return
    end
    S.path_comp = F.join(pdir, common) .. ((#matches == 1) and "/" or "")
    local suf = string.sub(common, string.len(pref) + 1, string.len(common)) .. ((#matches == 1) and "/" or "")
    ui_set_text("btn-path-complete", "Tab: " .. ((suf == "") and common or suf))
    ui_remove_class("btn-path-complete", "hidden")
end

function F.set_loc_mode(mode, focus_in)
    S.loc_mode = mode
    if mode == "edit" then
        S.path_text = F.tab().path
        ui_set_value("path-input", S.path_text)
        ui_add_class("breadcrumb-bar", "hidden")
        ui_add_class("search-bar", "hidden")
        ui_remove_class("path-edit-bar", "hidden")
        ui_add_class("location-bar", "location-bar-focus")
        F.update_completion(S.path_text)
        if S.overlay == "search" then F.close_overlays() end
        if focus_in ~= false then ui_focus("path-input") end
    elseif mode == "search" then
        ui_set_value("search-input", F.tab().search)
        ui_add_class("breadcrumb-bar", "hidden")
        ui_add_class("path-edit-bar", "hidden")
        ui_remove_class("search-bar", "hidden")
        ui_add_class("location-bar", "location-bar-focus")
        if focus_in ~= false then ui_focus("search-input") end
    else
        S.loc_mode = "crumbs"
        S.path_comp = ""
        ui_add_class("path-edit-bar", "hidden")
        ui_add_class("search-bar", "hidden")
        ui_add_class("btn-path-complete", "hidden")
        ui_remove_class("breadcrumb-bar", "hidden")
        ui_remove_class("location-bar", "location-bar-focus")
        if S.overlay == "search" then F.close_overlays() end
        F.rebuild_crumbs()
        if focus_in == false then ui_focus(nil) end
    end
end

function F.disambiguate_tabs()
    local labels, segs_all = {}, {}
    for i = 1, #S.tabs do
        labels[i] = F.display_name(S.tabs[i].path)
        segs_all[i] = F.split_segs(S.tabs[i].path)
    end
    local function tail_lbl(segs, depth)
        if #segs == 0 then return "/" end
        local parts = {}
        for k = math.max(1, #segs - depth + 1), #segs do table.insert(parts, segs[k]) end
        return table.concat(parts, "/")
    end
    for i = 1, #S.tabs do
        for j = i + 1, #S.tabs do
            if labels[i] == labels[j] and S.tabs[i].path ~= S.tabs[j].path then
                local sa, sb = segs_all[i], segs_all[j]
                local max_d = math.min(4, math.max(#sa, #sb))
                for d = 2, max_d do
                    local la, lb = tail_lbl(sa, d), tail_lbl(sb, d)
                    if la ~= lb then labels[i], labels[j] = la, lb; break end
                end
            end
        end
    end
    return labels
end

function F.push_closed_tab(path)
    local p = F.norm_path(path)
    for i = #S.closed_tabs, 1, -1 do
        if S.closed_tabs[i] == p then table.remove(S.closed_tabs, i) end
    end
    table.insert(S.closed_tabs, 1, p)
    while #S.closed_tabs > C.MAX_CLOSED_TABS do table.remove(S.closed_tabs) end
    ui_set_disabled("btn-closed-tabs", #S.closed_tabs == 0)
end

function F.rebuild_tabs()
    ui_clear("tab-list")
    ui_set_disabled("btn-closed-tabs", #S.closed_tabs == 0)
    if #S.tabs <= 1 then
        ui_add_class("tab-bar", "hidden")
        return
    end
    ui_remove_class("tab-bar", "hidden")
    local labels = F.disambiguate_tabs()
    for i = 1, #S.tabs do
        local is_act = (i == S.active_tab)
        local tid = ui_add("tab-list", {
            tag = "box", id = "tab-" .. tostring(i),
            class = is_act and "tab-item tab-active" or "tab-item",
            tooltip = S.tabs[i].path,
            on_click = "on_tab_click", on_context_menu = "on_tab_context",
        })
        if tid ~= nil then
            ui_add(tid, {
                tag = "button", id = "tab-close-" .. tostring(i), class = "flat tab-close-btn",
                icon = "window-close-symbolic", tooltip = "Close Tab (Ctrl+W)", on_click = "on_tab_close",
            })
            ui_add(tid, {
                tag = "label", class = is_act and "tab-title tab-title-active" or "tab-title", text = labels[i],
            })
        end
    end
end

-- ============================================================================
-- Floating Status Pill, Trash Action Bar, Zoom & Overlay Management
-- ============================================================================

function F.update_trash_bar()
    local t = F.tab()
    if t.path ~= "/Trash" or t.not_found then
        ui_add_class("trash-bar", "hidden")
        return
    end
    ui_remove_class("trash-bar", "hidden")
    local total, sc = #S.visible, F.sel_count(t)
    ui_set_disabled("btn-trash-restore", total == 0)
    ui_set_disabled("btn-trash-empty", total == 0)
    if sc > 0 then
        ui_set_text("btn-trash-restore", "Restore Selected")
        ui_set_text("btn-trash-empty", "Delete Selected")
        ui_set_text("trash-bar-info", tostring(sc) .. " selected in Trash")
    else
        ui_set_text("btn-trash-restore", "Restore All")
        ui_set_text("btn-trash-empty", "Empty the Trash")
        ui_set_text("trash-bar-info", (total == 0) and "Trash is empty" or (F.fmt_items(total) .. " in Trash"))
    end
end

function F.update_status_pill()
    local t = F.tab()
    local idxs = F.sel_indices(t)
    local sc = #idxs
    if t.not_found or sc == 0 then
        ui_add_class("floating-status-pill", "hidden")
        return
    end
    if t.view_mode == "miller" and S.show_preview and sc == 1 and (not F.is_plain_dir(S.visible[idxs[1]])) then
        ui_add_class("floating-status-pill", "hidden")
        return
    end
    local msg = ""
    if sc == 1 then
        local ent = S.visible[idxs[1]]
        local disp = F.entry_display_name(t.path, ent)
        if F.is_app_bundle(ent) then
            msg = disp .. " — Application"
        elseif ent.is_dir then
            local allow_h = S.show_hidden or t.show_hidden_override or (t.path == "/Trash")
            msg = disp .. " — Folder (" .. F.fmt_items(F.child_count(F.join(t.path, ent.name), allow_h)) .. ")"
        else
            msg = disp .. " — " .. F.entry_kind(ent) .. " (" .. F.fmt_size(ent.size or 0) .. ")"
        end
    else
        local dirs, files, bytes = 0, 0, 0
        for i = 1, sc do
            local ent = S.visible[idxs[i]]
            if F.is_plain_dir(ent) then dirs = dirs + 1 else files = files + 1; bytes = bytes + (ent.size or 0) end
        end
        if dirs > 0 and files > 0 then
            msg = tostring(dirs) .. " folders and " .. tostring(files) .. " files selected (" .. F.fmt_size(bytes) .. ")"
        elseif dirs > 0 then
            msg = tostring(dirs) .. " folders selected"
        else
            msg = tostring(files) .. " files selected (" .. F.fmt_size(bytes) .. ")"
        end
    end
    ui_set_text("floating-status-text", msg)
    ui_remove_class("floating-status-pill", "hidden")
end

function F.compute_grid_cols()
    local z = C.GRID_ZOOMS[S.grid_zoom] or C.GRID_ZOOMS[2]
    local avail = math.max(260, (S.win_width or 1000) - 191 - 24)
    local cell_w = math.max(96, z.size + 42)
    local gap = z.gap or 17
    local fit = math.floor((avail + gap) / (cell_w + gap))
    local cols = math.max(2, math.min(z.cols, fit))
    if cols > 6 then cols = 6 end
    return cols
end

function F.apply_zoom_classes()
    for i = 1, #C.GRID_ZOOMS do ui_remove_class("icon-grid", C.GRID_ZOOMS[i].cls) end
    ui_add_class("icon-grid", C.GRID_ZOOMS[S.grid_zoom].cls)
    for c = 2, 6 do ui_remove_class("icon-grid", "grid-cols-" .. tostring(c)) end
    S.grid_cols = F.compute_grid_cols()
    ui_add_class("icon-grid", "grid-cols-" .. tostring(S.grid_cols))
    for i = 1, #C.LIST_ZOOMS do ui_remove_class("file-list", C.LIST_ZOOMS[i].cls) end
    ui_add_class("file-list", C.LIST_ZOOMS[S.list_zoom].cls)
    local ml = { "miller-parent-list", "miller-left-list", "miller-right-list" }
    for m = 1, #ml do
        for i = 1, #C.MILLER_ZOOMS do ui_remove_class(ml[m], C.MILLER_ZOOMS[i].cls) end
        ui_add_class(ml[m], C.MILLER_ZOOMS[S.miller_zoom].cls)
    end
end

function on_resize(w, h)
    if w ~= nil and w > 0 then
        S.win_width = w
        local next_cols = F.compute_grid_cols()
        if next_cols ~= S.grid_cols then
            F.apply_zoom_classes()
        end
    end
end

function F.update_zoom_ui()
    local m = F.tab().view_mode
    local z, idx, mx = C.GRID_ZOOMS[S.grid_zoom], S.grid_zoom, #C.GRID_ZOOMS
    if m == "list" then z, idx, mx = C.LIST_ZOOMS[S.list_zoom], S.list_zoom, #C.LIST_ZOOMS
    elseif m == "miller" then z, idx, mx = C.MILLER_ZOOMS[S.miller_zoom], S.miller_zoom, #C.MILLER_ZOOMS end
    ui_set_text("btn-zoom-reset", tostring(z.pct) .. "%")
    ui_set_disabled("btn-zoom-out", idx <= 1)
    ui_set_disabled("btn-zoom-in", idx >= mx)
end

function F.step_zoom(delta)
    local m = F.tab().view_mode
    if m == "list" then
        local nxt = math.max(1, math.min(#C.LIST_ZOOMS, S.list_zoom + delta))
        if nxt == S.list_zoom then return end
        S.list_zoom = nxt
    elseif m == "miller" then
        local nxt = math.max(1, math.min(#C.MILLER_ZOOMS, S.miller_zoom + delta))
        if nxt == S.miller_zoom then return end
        S.miller_zoom = nxt
    else
        local nxt = math.max(1, math.min(#C.GRID_ZOOMS, S.grid_zoom + delta))
        if nxt == S.grid_zoom then return end
        S.grid_zoom = nxt
    end
    F.apply_zoom_classes()
    F.update_zoom_ui()
    F.render_view()
end

function F.reset_zoom()
    local m = F.tab().view_mode
    if m == "list" then S.list_zoom = 3 elseif m == "miller" then S.miller_zoom = 3 else S.grid_zoom = 2 end
    F.apply_zoom_classes()
    F.update_zoom_ui()
    F.render_view()
end

function F.update_undo_ui()
    local u, r = S.undo[#S.undo], S.redo[#S.redo]
    ui_set_disabled("btn-undo", u == nil)
    ui_set_tooltip("btn-undo", u ~= nil and ("Undo " .. u.label .. " (Ctrl+Z)") or "No operation to undo")
    ui_set_disabled("btn-redo", r == nil)
    ui_set_tooltip("btn-redo", r ~= nil and ("Redo " .. r.label .. " (Ctrl+Shift+Z)") or "No operation to redo")
end

function F.close_overlays()
    S.overlay = nil
    ui_add_class("app-menu-overlay", "hidden")
    ui_add_class("search-popover-overlay", "hidden")
    ui_add_class("props-overlay", "hidden")
    ui_add_class("bulk-rename-overlay", "hidden")
    ui_add_class("conflict-overlay", "hidden")
    ui_clear("search-results-list")
    ui_clear("bulk-preview-list")
end

function F.open_overlay(which)
    F.close_overlays()
    S.overlay = which
    if which == "app_menu" then
        F.update_zoom_ui()
        F.update_undo_ui()
        ui_set_checked("sw-dblclick", S.singleclick_select)
        ui_set_checked("sw-dirs-first", S.sort_dirs_first)
        ui_set_checked("chk-hidden", S.show_hidden)
        ui_set_checked("chk-preview", S.show_preview)
        ui_remove_class("app-menu-overlay", "hidden")
    elseif which == "search" then ui_remove_class("search-popover-overlay", "hidden")
    elseif which == "props" then ui_remove_class("props-overlay", "hidden")
    elseif which == "bulk_rename" then ui_remove_class("bulk-rename-overlay", "hidden")
    elseif which == "conflict" then ui_remove_class("conflict-overlay", "hidden") end
end

-- ============================================================================
-- View Renderers (Icon Grid, 4-Column List, Miller Columns + DetailsColumn)
-- ============================================================================

function F.state_cls(fp, name)
    if S.clip.mode == "cut" and S.clip.path_set[fp] then return " entry-cut" end
    if F.is_hidden(name) then return " entry-hidden" end
    return ""
end

function F.tag_cls(fp)
    local tag = S.color_tags[fp]
    return (tag ~= nil and tag ~= "" and tag ~= "none") and (" tag-" .. tag) or ""
end

function F.render_miller_parent()
    local t = F.tab()
    ui_clear("miller-parent-list")
    S.m_parent = {}
    S.m_parent_dir = ""
    if t.path == "/" then
        ui_add_class("miller-parent-col", "hidden")
        return
    end
    ui_remove_class("miller-parent-col", "hidden")
    local pdir, cur_leaf = F.parent(t.path), F.leaf(t.path)
    S.m_parent_dir = pdir
    local entries = F.filter_and_sort(ui_list_dir(pdir), "", pdir, cur_leaf, false)
    S.m_parent = entries
    local isz = C.MILLER_ZOOMS[S.miller_zoom].size
    for i = 1, #entries do
        local pe = entries[i]
        local fp = F.join(pdir, pe.name)
        local sc = F.state_cls(fp, pe.name)
        local rnid = ui_add("miller-parent-list", {
            tag = "box", id = "mparent-" .. tostring(i),
            class = (pe.name == cur_leaf) and "miller-row miller-row-ancestor" or "miller-row",
            on_click = "on_miller_parent_click", on_double_click = "on_miller_parent_dblclick",
        })
        if rnid ~= nil then
            ui_add(rnid, { tag = "icon", icon = F.entry_icon(pe), size = isz, class = F.trim(sc) })
            ui_add(rnid, { tag = "label", class = "miller-row-name" .. sc .. F.tag_cls(fp), text = F.entry_display_name(pdir, pe) })
            if F.is_plain_dir(pe) then ui_add(rnid, { tag = "icon", icon = "pan-end-symbolic", size = 12, class = "miller-chevron" }) end
        end
    end
end

function F.update_miller_right()
    local t = F.tab()
    local sc, sel = F.sel_count(t), F.primary_sel(t)
    ui_clear("miller-right-list")
    ui_scroll_to("miller-right-scroll", 0)
    S.m_right = {}
    S.m_right_dir = ""
    if sel < 1 or sel > #S.visible or sc > 1 then
        ui_add_class("miller-inspector", "hidden")
        ui_add_class("miller-right-list", "hidden")
        ui_remove_class("miller-right-empty", "hidden")
        ui_set_text("miller-right-empty-lbl", (sc > 1) and (tostring(sc) .. " items selected") or "Select an item to preview")
        F.update_status_pill()
        return
    end
    local ent = S.visible[sel]
    local fp = F.join(t.path, ent.name)
    local isz = C.MILLER_ZOOMS[S.miller_zoom].size
    if F.is_plain_dir(ent) then
        ui_add_class("miller-inspector", "hidden")
        local sub = F.filter_and_sort(ui_list_dir(fp), "", fp, nil, false)
        S.m_right, S.m_right_dir = sub, fp
        if #sub == 0 then
            ui_add_class("miller-right-list", "hidden")
            ui_remove_class("miller-right-empty", "hidden")
            ui_set_text("miller-right-empty-lbl", "This Folder does not contain any files")
        else
            ui_add_class("miller-right-empty", "hidden")
            ui_remove_class("miller-right-list", "hidden")
            for i = 1, #sub do
                local ce = sub[i]
                local cfp = F.join(fp, ce.name)
                local stc = F.state_cls(cfp, ce.name)
                local rnid = ui_add("miller-right-list", {
                    tag = "box", id = "mchild-" .. tostring(i), class = "miller-row",
                    on_click = "on_miller_right_click", on_double_click = "on_miller_right_dblclick",
                })
                if rnid ~= nil then
                    ui_add(rnid, { tag = "icon", icon = F.entry_icon(ce), size = isz, class = F.trim(stc) })
                    ui_add(rnid, { tag = "label", class = "miller-row-name" .. stc .. F.tag_cls(cfp), text = F.entry_display_name(fp, ce) })
                    if F.is_plain_dir(ce) then ui_add(rnid, { tag = "icon", icon = "pan-end-symbolic", size = 12, class = "miller-chevron" }) end
                end
            end
        end
    else
        if not S.show_preview then
            ui_add_class("miller-inspector", "hidden")
            ui_add_class("miller-right-list", "hidden")
            ui_remove_class("miller-right-empty", "hidden")
            ui_set_text("miller-right-empty-lbl", "File preview disabled in menu")
            F.update_status_pill()
            return
        end
        ui_add_class("miller-right-list", "hidden")
        ui_add_class("miller-right-empty", "hidden")
        ui_remove_class("miller-inspector", "hidden")
        local mres = (F.is_previewable(ent) and type(ui_load_media) == "function") and ui_load_media("inspector-media", fp) or nil
        if mres ~= nil and mres.ok then
            ui_remove_class("inspector-media", "hidden")
            ui_add_class("insp-icon", "hidden")
        else
            ui_add_class("inspector-media", "hidden")
            ui_remove_class("insp-icon", "hidden")
            ui_set_icon("insp-icon", F.entry_icon(ent))
        end
        local disp = F.entry_display_name(t.path, ent)
        ui_set_text("insp-name", disp)
        local sz_bytes = ent.size or 0
        if ent.is_dir and sz_bytes == 0 then
            local _, _, b = F.deep_stats(fp)
            sz_bytes = b
        end
        ui_set_text("insp-size", F.fmt_bytes(sz_bytes))
        ui_set_text("insp-kind", F.entry_kind(ent))
        ui_set_text("insp-path", fp)
        if mres ~= nil and mres.ok and mres.width and mres.height then
            ui_set_text("insp-res", tostring(mres.width) .. " × " .. tostring(mres.height) .. " px")
            ui_remove_class("insp-res-row", "hidden")
        else
            ui_add_class("insp-res-row", "hidden")
        end
        if F.is_app_bundle(ent) then
            ui_set_text("insp-type-detail", "Application Bundle")
            ui_set_text("btn-insp-open", "Launch")
            ui_add_class("btn-insp-code", "hidden")
            if ent.is_dir then ui_remove_class("btn-insp-contents", "hidden")
            else ui_add_class("btn-insp-contents", "hidden") end
        elseif F.is_text_file(ent.name) then
            ui_set_text("insp-type-detail", F.storage_tag(ent) .. " (UTF-8)")
            ui_set_text("btn-insp-open", "Open")
            ui_add_class("btn-insp-contents", "hidden")
            ui_remove_class("btn-insp-code", "hidden")
        else
            ui_set_text("insp-type-detail", F.storage_tag(ent))
            ui_set_text("btn-insp-open", "Open")
            ui_add_class("btn-insp-contents", "hidden")
            ui_add_class("btn-insp-code", "hidden")
        end
    end
    F.update_status_pill()
end

function F.config_empty(t, tid, sid, bid)
    if t.search ~= "" then
        ui_set_text(tid, "No Matching Files")
        if sid ~= nil then ui_set_text(sid, "No items match \"" .. t.search .. "\".") end
        if bid ~= nil then ui_add_class(bid, "hidden") end
    elseif S.hidden_only and (not S.show_hidden) and (not t.show_hidden_override) then
        ui_set_text(tid, "This folder only contains hidden files")
        if sid ~= nil then ui_set_text(sid, "Press Ctrl+H or click Show to reveal hidden items.") end
        if bid ~= nil then ui_set_text(bid, "Show"); ui_remove_class(bid, "hidden") end
    elseif t.path == "/Trash" then
        ui_set_text(tid, "Trash does not contain any files")
        if sid ~= nil then ui_set_text(sid, "Items moved to Trash will appear here.") end
        if bid ~= nil then ui_add_class(bid, "hidden") end
    else
        ui_set_text(tid, "This Folder does not contain any files")
        if sid ~= nil then ui_set_text(sid, "Right-click or press Ctrl+Shift+N to create a folder.") end
        if bid ~= nil then ui_add_class(bid, "hidden") end
    end
end

function F.render_view()
    local t = F.tab()
    F.apply_zoom_classes()
    F.update_trash_bar()
    ui_clear("icon-grid")
    ui_clear("file-list")
    ui_clear("miller-parent-list")
    ui_clear("miller-left-list")
    ui_clear("miller-right-list")
    S.grid_lbl_nids, S.grid_bdg_nids, S.list_bdg_nids = {}, {}, {}

    if t.not_found then
        ui_set_active("view-stack", "view-not-found-pane")
        ui_set_text("not-found-sub", "The folder \"" .. t.path .. "\" can't be found.")
        if t.path == "/Trash" then ui_add_class("btn-create-missing", "hidden")
        else ui_remove_class("btn-create-missing", "hidden") end
        F.update_status_pill()
        return
    end

    local count = #S.visible
    local allow_h = S.show_hidden or t.show_hidden_override or (t.path == "/Trash")

    if t.view_mode == "grid" then
        ui_set_active("view-stack", "view-grid-pane")
        if count == 0 then
            ui_remove_class("grid-empty", "hidden")
            F.config_empty(t, "grid-empty-title", "grid-empty-sub", "btn-grid-show-hidden")
        else
            ui_add_class("grid-empty", "hidden")
            local isz = C.GRID_ZOOMS[S.grid_zoom].size
            for i = 1, count do
                local ent = S.visible[i]
                local fp = F.join(t.path, ent.name)
                local disp = F.entry_display_name(t.path, ent)
                local sel = (t.selected[i] == true)
                local stc = F.state_cls(fp, ent.name)
                local lcls = "grid-label-pill" .. stc .. (sel and " grid-label-selected" or F.tag_cls(fp))
                local tile = ui_add("icon-grid", {
                    tag = "box", id = "gitem-" .. tostring(i),
                    class = sel and "grid-item grid-item-selected" or "grid-item",
                    tooltip = disp,
                    on_click = "on_grid_click", on_double_click = "on_item_dblclick", on_context_menu = "on_item_context",
                })
                if tile ~= nil then
                    local top = ui_add(tile, { tag = "box", class = "grid-tile-top" })
                    if top ~= nil then
                        S.grid_bdg_nids[i] = ui_add(top, {
                            tag = "button", id = "gsel-" .. tostring(i),
                            class = sel and "flat grid-sel-badge sel-badge-on" or "flat grid-sel-badge",
                            icon = sel and "selection-checked" or "selection-add",
                            tooltip = sel and "Deselect" or "Select", on_click = "on_badge_toggle",
                        })
                    end
                    ui_add(tile, { tag = "icon", icon = F.entry_icon(ent), size = isz, class = F.trim(stc) })
                    S.grid_lbl_nids[i] = ui_add(tile, { tag = "label", class = lcls, text = disp })
                end
            end
        end

    elseif t.view_mode == "list" then
        ui_set_active("view-stack", "view-list-pane")
        F.update_sort_headers()
        if count == 0 then
            ui_remove_class("list-empty", "hidden")
            F.config_empty(t, "list-empty-title", "list-empty-sub", "btn-list-show-hidden")
        else
            ui_add_class("list-empty", "hidden")
            local isz = C.LIST_ZOOMS[S.list_zoom].size
            for i = 1, count do
                local ent = S.visible[i]
                local fp = F.join(t.path, ent.name)
                local disp = F.entry_display_name(t.path, ent)
                local sel = (t.selected[i] == true)
                local stc = F.state_cls(fp, ent.name)
                local sz = F.is_plain_dir(ent) and F.fmt_items(F.child_count(fp, allow_h)) or ((ent.is_dir and (ent.size or 0) == 0) and "—" or F.fmt_size(ent.size or 0))
                local row = ui_add("file-list", {
                    tag = "box", id = "litem-" .. tostring(i),
                    class = sel and "file-row file-row-selected" or "file-row",
                    on_click = "on_list_click", on_double_click = "on_item_dblclick", on_context_menu = "on_item_context",
                })
                if row ~= nil then
                    S.list_bdg_nids[i] = ui_add(row, {
                        tag = "button", id = "lsel-" .. tostring(i), class = "flat row-sel-badge",
                        icon = sel and "selection-checked" or "selection-add",
                        tooltip = sel and "Deselect" or "Select", on_click = "on_badge_toggle",
                    })
                    ui_add(row, { tag = "icon", icon = F.entry_icon(ent), size = isz, class = F.trim(stc) })
                    local nw = ui_add(row, { tag = "box", class = "list-name-wrap" })
                    if nw ~= nil then
                        ui_add(nw, { tag = "label", class = "list-row-name" .. stc .. F.tag_cls(fp), text = disp })
                    end
                    ui_add(row, { tag = "label", class = "caption list-row-size" .. stc, text = sz })
                    ui_add(row, { tag = "label", class = "caption list-row-type" .. stc, text = F.entry_kind(ent) })
                    ui_add(row, { tag = "label", class = "caption list-row-rev" .. stc, text = F.storage_tag(ent) })
                end
            end
        end

    else
        ui_set_active("view-stack", "view-miller-pane")
        F.render_miller_parent()
        if count == 0 then
            ui_remove_class("miller-empty", "hidden")
            F.config_empty(t, "miller-empty-title", nil, "btn-miller-show-hidden")
        else
            ui_add_class("miller-empty", "hidden")
            local isz = C.MILLER_ZOOMS[S.miller_zoom].size
            for i = 1, count do
                local ent = S.visible[i]
                local fp = F.join(t.path, ent.name)
                local disp = F.entry_display_name(t.path, ent)
                local sel = (t.selected[i] == true)
                local stc = F.state_cls(fp, ent.name)
                local row = ui_add("miller-left-list", {
                    tag = "box", id = "mitem-" .. tostring(i),
                    class = sel and "miller-row miller-row-active" or "miller-row",
                    on_click = "on_miller_left_click", on_double_click = "on_item_dblclick", on_context_menu = "on_item_context",
                })
                if row ~= nil then
                    ui_add(row, { tag = "icon", icon = F.entry_icon(ent), size = isz, class = F.trim(stc) })
                    ui_add(row, { tag = "label", class = "miller-row-name" .. stc .. F.tag_cls(fp), text = disp })
                    if F.is_plain_dir(ent) then ui_add(row, { tag = "icon", icon = "pan-end-symbolic", size = 12, class = "miller-chevron" }) end
                end
            end
        end
        F.update_miller_right()
    end
    F.update_status_pill()
end

function F.sync_sel_visuals()
    local t = F.tab()
    for i = 1, #S.visible do
        local sel = (t.selected[i] == true)
        local fp = F.join(t.path, S.visible[i].name)
        local tag = S.color_tags[fp]
        if t.view_mode == "grid" then
            local gid, ln, bn = "gitem-" .. tostring(i), S.grid_lbl_nids[i], S.grid_bdg_nids[i]
            if sel then
                ui_add_class(gid, "grid-item-selected")
                if ln ~= nil then
                    if tag ~= nil and tag ~= "none" then ui_remove_class(ln, "tag-" .. tag) end
                    ui_add_class(ln, "grid-label-selected")
                end
                if bn ~= nil then ui_set_icon(bn, "selection-checked"); ui_add_class(bn, "sel-badge-on") end
            else
                ui_remove_class(gid, "grid-item-selected")
                if ln ~= nil then
                    ui_remove_class(ln, "grid-label-selected")
                    if tag ~= nil and tag ~= "none" then ui_add_class(ln, "tag-" .. tag) end
                end
                if bn ~= nil then ui_set_icon(bn, "selection-add"); ui_remove_class(bn, "sel-badge-on") end
            end
        elseif t.view_mode == "list" then
            local lid, bn = "litem-" .. tostring(i), S.list_bdg_nids[i]
            if sel then
                ui_add_class(lid, "file-row-selected")
                if bn ~= nil then ui_set_icon(bn, "selection-checked") end
            else
                ui_remove_class(lid, "file-row-selected")
                if bn ~= nil then ui_set_icon(bn, "selection-add") end
            end
        else
            local mid = "mitem-" .. tostring(i)
            if sel then ui_add_class(mid, "miller-row-active") else ui_remove_class(mid, "miller-row-active") end
        end
    end
    if t.view_mode == "miller" then F.update_miller_right() end
    F.update_trash_bar()
    F.update_status_pill()
end

function F.select_one(idx)
    local t = F.tab()
    t.selected = {}
    if idx >= 1 and idx <= #S.visible then
        t.selected[idx] = true
        t.anchor_idx, t.cursor_idx = idx, idx
    else
        t.anchor_idx, t.cursor_idx = 0, 0
    end
    F.sync_sel_visuals()
end

function F.toggle_sel(idx)
    local t = F.tab()
    if idx < 1 or idx > #S.visible then return end
    t.selected[idx] = (not t.selected[idx]) and true or nil
    t.anchor_idx, t.cursor_idx = idx, idx
    F.sync_sel_visuals()
end

function F.select_range(target)
    local t = F.tab()
    if target < 1 or target > #S.visible then return end
    if t.anchor_idx < 1 or t.anchor_idx > #S.visible then t.anchor_idx = target end
    t.selected = {}
    for i = math.min(t.anchor_idx, target), math.max(t.anchor_idx, target) do t.selected[i] = true end
    t.cursor_idx = target
    F.sync_sel_visuals()
end

-- ============================================================================
-- Navigation, Tabs & Recursive Search Popover
-- ============================================================================

function F.load_dir(path, push_hist, select_name)
    local t = F.tab()
    local prev = t.path
    local target = F.norm_path(path, prev)
    if push_hist and target ~= prev then
        while #t.history > t.hist_idx do table.remove(t.history) end
        if t.history[t.hist_idx] ~= target then
            table.insert(t.history, target)
            t.hist_idx = #t.history
        end
    end
    t.path = target
    F.clear_sel(t)
    S.dir_counts = {}
    if target ~= prev then
        t.search = ""
        t.show_hidden_override = false
        ui_set_value("search-input", "")
    end
    if t.search ~= "" then F.set_loc_mode("search", false)
    elseif S.loc_mode ~= "crumbs" then F.set_loc_mode("crumbs", false)
    else F.rebuild_crumbs() end

    local exists = F.dir_exists(target)
    t.not_found = not exists
    -- Window title ends with "Files" (preserves test_rayquaza_e2e.py Check 4)
    ui_set_text("files-window", F.display_name(target) .. " — Files")
    F.update_nav_buttons()
    F.update_view_switcher()
    F.update_places(target)
    F.rebuild_tabs()
    ui_scroll_to("grid-scroll", 0)
    ui_scroll_to("list-scroll", 0)
    ui_scroll_to("miller-parent-scroll", 0)
    ui_scroll_to("miller-left-scroll", 0)
    ui_scroll_to("miller-right-scroll", 0)

    if not exists then
        S.raw_entries, S.visible, S.hidden_only = {}, {}, false
        F.render_view()
        return
    end
    local raw = ui_list_dir(target) or {}
    S.raw_entries = raw
    S.visible = F.filter_and_sort(raw, t.search, target, nil, t.show_hidden_override)
    S.hidden_only = (#raw > 0 and #S.visible == 0 and t.search == "")
    if select_name ~= nil then
        for i = 1, #S.visible do
            if S.visible[i].name == select_name then
                t.selected[i] = true
                t.anchor_idx, t.cursor_idx = i, i
                break
            end
        end
    end
    F.render_view()
end

function F.create_tab(start_path, vm)
    if #S.tabs >= C.MAX_TABS then
        ui_show_toast("Maximum of " .. tostring(C.MAX_TABS) .. " tabs open")
        return
    end
    local target = F.norm_path(start_path or "/Home")
    table.insert(S.tabs, {
        path = target, history = { target }, hist_idx = 1,
        view_mode = vm or F.tab().view_mode, selected = {}, anchor_idx = 0, cursor_idx = 0,
        search = "", show_hidden_override = false, not_found = false,
    })
    S.active_tab = #S.tabs
    ui_set_value("search-input", "")
    F.set_loc_mode("crumbs", false)
    F.load_dir(target, false)
end

function F.switch_tab(idx)
    if idx < 1 or idx > #S.tabs then return end
    S.active_tab = idx
    local t = F.tab()
    ui_set_value("search-input", t.search)
    F.set_loc_mode((t.search ~= "") and "search" or "crumbs", false)
    F.load_dir(t.path, false)
end

function F.close_tab(idx)
    if idx < 1 or idx > #S.tabs then return end
    F.push_closed_tab(S.tabs[idx].path)
    if #S.tabs <= 1 then
        S.tabs[1].history, S.tabs[1].hist_idx = { "/Home" }, 1
        S.tabs[1].search, S.tabs[1].show_hidden_override = "", false
        F.load_dir("/Home", false)
        return
    end
    table.remove(S.tabs, idx)
    if S.active_tab > #S.tabs then S.active_tab = #S.tabs
    elseif idx < S.active_tab then S.active_tab = S.active_tab - 1 end
    F.switch_tab(S.active_tab)
end

function F.render_search_pop()
    ui_clear("search-results-list")
    if #S.search_res == 0 then
        if S.overlay == "search" then F.close_overlays() end
        return
    end
    F.open_overlay("search")
    local last_g = ""
    for i = 1, #S.search_res do
        local r = S.search_res[i]
        if r.group ~= last_g then
            last_g = r.group
            ui_add("search-results-list", { tag = "label", class = "search-group-hdr", text = r.group })
        end
        local rn = ui_add("search-results-list", {
            tag = "box", id = "sres-" .. tostring(i),
            class = (i == S.search_cur) and "search-result-row search-result-active" or "search-result-row",
            tooltip = r.full_path, on_click = "on_search_result_click",
        })
        if rn ~= nil then
            ui_add(rn, { tag = "icon", icon = r.icon, size = 16 })
            ui_add(rn, { tag = "label", class = "search-res-name", text = r.display_name or r.name })
            if r.rel ~= "" then ui_add(rn, { tag = "label", class = "caption search-res-path", text = r.rel }) end
        end
    end
end

function F.run_search(query)
    local t = F.tab()
    local q = string.lower(F.trim(query or ""))
    S.search_res, S.search_cur = {}, 0
    if q == "" then
        if S.overlay == "search" then F.close_overlays() end
        return
    end
    local p_here, s_here, p_sub, s_sub, bms = {}, {}, {}, {}, {}
    local allow_h = S.show_hidden or t.show_hidden_override or (t.path == "/Trash")
    local queue = { { path = t.path, depth = 0, rel = "" } }
    local head, visited, max_dirs = 1, 0, 32
    while head <= #queue and visited < max_dirs do
        local cur = queue[head]
        head = head + 1
        visited = visited + 1
        local entries = ui_list_dir(cur.path)
        if entries ~= nil then
            for i = 1, #entries do
                local ent = entries[i]
                if allow_h or (not F.is_hidden(ent.name)) then
                    local disp = F.entry_display_name(cur.path, ent)
                    local lo = string.lower(disp)
                    local lo_raw = string.lower(ent.name)
                    local fp = F.join(cur.path, ent.name)
                    local pre = F.starts_with(lo, q) or F.starts_with(lo_raw, q)
                    if pre or F.find_plain(lo, q) ~= nil or F.find_plain(lo_raw, q) ~= nil then
                        local rec = {
                            name = ent.name, display_name = disp, full_path = fp, parent_dir = cur.path, rel = cur.rel,
                            is_dir = F.is_plain_dir(ent), icon = F.entry_icon(ent),
                            group = (cur.depth == 0) and "In This Folder" or "Below This Folder",
                        }
                        if cur.depth == 0 then table.insert(pre and p_here or s_here, rec)
                        else table.insert(pre and p_sub or s_sub, rec) end
                    end
                    if F.is_plain_dir(ent) and cur.depth < 3 and #queue < max_dirs then
                        table.insert(queue, { path = fp, depth = cur.depth + 1, rel = (cur.rel == "") and ent.name or (cur.rel .. "/" .. ent.name) })
                    end
                end
            end
        end
    end
    for i = 1, #S.bookmarks do
        local bm = S.bookmarks[i]
        if F.find_plain(string.lower(bm.label), q) ~= nil then
            table.insert(bms, {
                name = bm.label, display_name = bm.label, full_path = bm.path, parent_dir = F.parent(bm.path), rel = bm.path,
                is_dir = true, icon = "folder-symbolic", group = "Bookmarks",
            })
        end
    end
    local function push_cap(a, b, cap)
        local n = 0
        for i = 1, #a do if n >= cap then return end; table.insert(S.search_res, a[i]); n = n + 1 end
        for i = 1, #b do if n >= cap then return end; table.insert(S.search_res, b[i]); n = n + 1 end
    end
    push_cap(p_here, s_here, 10)
    push_cap(p_sub, s_sub, 10)
    push_cap(bms, {}, 6)
    if #S.search_res > 0 then S.search_cur = 1 end
    F.render_search_pop()
end

function F.activate_search(idx)
    local r = S.search_res[idx]
    if r == nil then return end
    F.tab().search = ""
    ui_set_value("search-input", "")
    F.set_loc_mode("crumbs", false)
    if r.is_dir then F.load_dir(r.full_path, true) else F.load_dir(r.parent_dir, true, r.name) end
end

-- ============================================================================
-- 10-Step Undo / Redo, File Operations, Conflict Queue & Bulk Rename
-- ============================================================================

function F.push_undo(act)
    S.redo = {}
    table.insert(S.undo, act)
    while #S.undo > C.MAX_UNDO do table.remove(S.undo, 1) end
    F.update_undo_ui()
end

function F.purge_trash_undo()
    for _, stk in ipairs({ S.undo, S.redo }) do
        for i = #stk, 1, -1 do
            if stk[i].kind == "trash" or stk[i].kind == "restore" then table.remove(stk, i) end
        end
    end
    F.update_undo_ui()
end

function F.do_undo()
    if #S.undo == 0 then ui_show_toast("Nothing to undo"); return end
    local act = table.remove(S.undo)
    local ok = true
    if act.kind == "mkdir" then ok = F.delete_recursive(act.path, true)
    elseif act.kind == "rename" then ok = fs_rename(act.new_path, act.old_path)
    elseif act.kind == "bulk_rename" then
        for i = #act.pairs, 1, -1 do if not fs_rename(act.pairs[i].new_path, act.pairs[i].old_path) then ok = false end end
    elseif act.kind == "copy" then
        for i = #act.items, 1, -1 do if not F.delete_recursive(act.items[i].dst, act.items[i].is_dir) then ok = false end end
    elseif act.kind == "move" then
        for i = #act.items, 1, -1 do if not F.move_item(act.items[i].dst, act.items[i].src, act.items[i].is_dir) then ok = false end end
    elseif act.kind == "trash" then
        for i = #act.items, 1, -1 do
            local it = act.items[i]
            F.mkdir_p(it.orig_dir)
            if F.move_item(it.trash_path, F.join(it.orig_dir, it.orig_name), it.is_dir) then S.trash_origins[it.trash_name] = nil else ok = false end
        end
    elseif act.kind == "restore" then
        F.mkdir_p("/Trash")
        for i = #act.items, 1, -1 do
            local it = act.items[i]
            if F.move_item(it.restored_path, it.trash_path, it.is_dir) then
                S.trash_origins[it.trash_name] = { orig_dir = it.orig_dir, orig_name = it.orig_name, is_dir = it.is_dir }
            else ok = false end
        end
    end
    if ok then table.insert(S.redo, act); ui_show_toast("Undid " .. act.label)
    else ui_show_toast("Could not fully undo " .. act.label) end
    F.load_dir(F.tab().path, false)
    F.refresh_volume()
    F.update_undo_ui()
end

function F.do_redo()
    if #S.redo == 0 then ui_show_toast("Nothing to redo"); return end
    local act = table.remove(S.redo)
    local ok = true
    if act.kind == "mkdir" then ok = fs_mkdir(act.path)
    elseif act.kind == "rename" then ok = fs_rename(act.old_path, act.new_path)
    elseif act.kind == "bulk_rename" then
        for i = 1, #act.pairs do if not fs_rename(act.pairs[i].old_path, act.pairs[i].new_path) then ok = false end end
    elseif act.kind == "copy" then
        for i = 1, #act.items do if not F.copy_recursive(act.items[i].src, act.items[i].dst, act.items[i].is_dir) then ok = false end end
    elseif act.kind == "move" then
        for i = 1, #act.items do if not F.move_item(act.items[i].src, act.items[i].dst, act.items[i].is_dir) then ok = false end end
    elseif act.kind == "trash" then
        F.mkdir_p("/Trash")
        for i = 1, #act.items do
            local it = act.items[i]
            if F.move_item(F.join(it.orig_dir, it.orig_name), it.trash_path, it.is_dir) then
                S.trash_origins[it.trash_name] = { orig_dir = it.orig_dir, orig_name = it.orig_name, is_dir = it.is_dir }
            else ok = false end
        end
    elseif act.kind == "restore" then
        for i = 1, #act.items do
            local it = act.items[i]
            F.mkdir_p(it.orig_dir)
            if F.move_item(it.trash_path, it.restored_path, it.is_dir) then S.trash_origins[it.trash_name] = nil else ok = false end
        end
    end
    if ok then table.insert(S.undo, act); ui_show_toast("Redid " .. act.label)
    else ui_show_toast("Could not fully redo " .. act.label) end
    F.load_dir(F.tab().path, false)
    F.refresh_volume()
    F.update_undo_ui()
end

function F.open_entry(ent, base_dir)
    if ent == nil then return end
    local dir = base_dir or F.tab().path
    local fp = F.join(dir, ent.name)
    if F.is_app_bundle(ent) then
        ui_launch_app(fp)
        ui_show_toast("Launching " .. F.entry_display_name(dir, ent))
    elseif ent.is_dir then
        F.load_dir(fp, true)
    elseif F.is_text_file(ent.name) then
        ui_launch_app("/Applications/Code.app")
        ui_show_toast("Opening " .. ent.name .. " in Code")
    elseif F.is_image(ent.name) then
        ui_launch_app("/Applications/ImageViewer.app")
        ui_show_toast("Opening " .. ent.name .. " in Image Viewer")
    else
        ui_show_toast(ent.name .. " (" .. F.fmt_size(ent.size or 0) .. ")")
    end
end

function F.set_clipboard(mode)
    local t = F.tab()
    local idxs = F.sel_indices(t)
    if #idxs == 0 then ui_show_toast("Select items first"); return end
    if mode == "copy" and t.path == "/Trash" then
        mode = "cut"
        ui_show_toast("Items in Trash are cut rather than copied")
    end
    S.clip = { mode = mode, items = {}, path_set = {} }
    local lines = {}
    for i = 1, #idxs do
        local ent = S.visible[idxs[i]]
        local fp = F.join(t.path, ent.name)
        table.insert(S.clip.items, { path = fp, name = ent.name, is_dir = ent.is_dir, size = ent.size or 0 })
        S.clip.path_set[fp] = true
        table.insert(lines, fp)
    end
    ui_clipboard_copy(table.concat(lines, "\n"))
    if mode == "cut" then F.render_view(); ui_show_toast("Cut " .. F.fmt_items(#S.clip.items))
    else ui_show_toast("Copied " .. F.fmt_items(#S.clip.items)) end
end

function F.finish_paste()
    local q = S.paste_q
    S.paste_q = nil
    F.close_overlays()
    if q == nil then return end
    if #q.done > 0 then
        if q.mode == "cut" then
            F.push_undo({ kind = "move", label = "Move", items = q.done })
            S.clip = { mode = nil, items = {}, path_set = {} }
        else
            F.push_undo({ kind = "copy", label = "Copy", items = q.done })
        end
        F.load_dir(F.tab().path, false, F.leaf(q.done[#q.done].dst))
        F.refresh_volume()
        ui_show_toast(((q.mode == "cut") and "Moved " or "Copied ") .. F.fmt_items(#q.done))
    else
        F.load_dir(F.tab().path, false)
    end
end

function F.exec_paste_one(q, item, dst_name, replace_existing)
    local dst = F.join(q.dst_dir, dst_name)
    if replace_existing then
        local ex = F.find_in_dir(q.dst_dir, dst_name)
        if ex ~= nil then F.delete_recursive(dst, ex.is_dir) end
    end
    local ok = false
    if q.mode == "cut" then
        ok = F.move_item(item.path, dst, item.is_dir)
    else
        ok = F.copy_recursive(item.path, dst, item.is_dir)
    end
    if ok then table.insert(q.done, { src = item.path, dst = dst, is_dir = item.is_dir })
    else ui_show_toast("Could not paste \"" .. item.name .. "\"") end
end

function F.step_paste()
    local q = S.paste_q
    if q == nil then return end
    while q.idx <= #q.items do
        local item = q.items[q.idx]
        if F.parent(item.path) == q.dst_dir then
            if q.mode == "copy" then
                F.exec_paste_one(q, item, F.unique_name(q.dst_dir, item.name, true), false)
            end
            q.idx = q.idx + 1
        else
            local ex = F.find_in_dir(q.dst_dir, item.name)
            if ex == nil then
                F.exec_paste_one(q, item, item.name, false)
                q.idx = q.idx + 1
            elseif q.apply_all == "skip" then
                q.idx = q.idx + 1
            elseif q.apply_all == "replace" then
                F.exec_paste_one(q, item, item.name, true)
                q.idx = q.idx + 1
            elseif q.apply_all == "rename" then
                F.exec_paste_one(q, item, F.unique_name(q.dst_dir, item.name, true), false)
                q.idx = q.idx + 1
            else
                local sug = F.unique_name(q.dst_dir, item.name, true)
                S.conflict_name, S.conflict_all = sug, false
                ui_set_text("conflict-title", "Replace \"" .. item.name .. "\"?")
                ui_set_text("conflict-desc", "An item named \"" .. item.name .. "\" already exists in " .. q.dst_dir .. ".")
                ui_set_text("conflict-orig-info", ex.is_dir and "Folder" or (F.entry_kind(ex) .. " (" .. F.fmt_size(ex.size or 0) .. ")"))
                ui_set_text("conflict-src-info", item.is_dir and "Folder" or (F.entry_kind(item) .. " (" .. F.fmt_size(item.size or 0) .. ")"))
                ui_set_value("conflict-rename-input", sug)
                ui_set_checked("conflict-apply-all", false)
                F.open_overlay("conflict")
                ui_focus("conflict-rename-input")
                return
            end
        end
    end
    F.finish_paste()
end

function F.start_paste(dst_dir)
    if S.clip.mode == nil or #S.clip.items == 0 then ui_show_toast("Clipboard is empty"); return end
    local dst = F.norm_path(dst_dir or F.tab().path)
    if not F.dir_exists(dst) then ui_show_toast("Destination folder does not exist"); return end
    S.paste_q = { mode = S.clip.mode, dst_dir = dst, items = S.clip.items, idx = 1, apply_all = nil, done = {} }
    F.step_paste()
end

function F.duplicate_selected()
    local t = F.tab()
    local idxs = F.sel_indices(t)
    if #idxs == 0 then return end
    local recs = {}
    for i = 1, #idxs do
        local ent = S.visible[idxs[i]]
        local src = F.join(t.path, ent.name)
        local dst = F.join(t.path, F.unique_name(t.path, ent.name, true))
        if F.copy_recursive(src, dst, ent.is_dir) then table.insert(recs, { src = src, dst = dst, is_dir = ent.is_dir }) end
    end
    if #recs > 0 then
        F.push_undo({ kind = "copy", label = "Duplicate", items = recs })
        F.load_dir(t.path, false, F.leaf(recs[#recs].dst))
        F.refresh_volume()
        ui_show_toast("Duplicated " .. F.fmt_items(#recs))
    end
end

function F.open_prompt(mode, label, init, btn, ico)
    S.prompt_mode, S.prompt_text = mode, init or ""
    ui_set_icon("prompt-icon", ico)
    ui_set_text("prompt-label", label)
    ui_set_text("btn-prompt-ok", btn)
    ui_set_value("prompt-input", S.prompt_text)
    ui_remove_class("prompt-bar", "hidden")
    ui_focus("prompt-input")
end

function F.close_prompt()
    S.prompt_mode, S.prompt_text, S.prompt_path, S.prompt_name, S.prompt_is_app, S.prompt_bm_idx = nil, "", "", "", false, 0
    ui_add_class("prompt-bar", "hidden")
    ui_focus(nil)
end

function F.new_folder_now()
    local t = F.tab()
    if t.not_found or t.path == "/Trash" then ui_show_toast("Cannot create a folder here"); return end
    local name = F.unique_name(t.path, "untitled folder", false)
    local fp = F.join(t.path, name)
    if fs_mkdir(fp) then
        F.push_undo({ kind = "mkdir", label = "New Folder", path = fp })
        F.load_dir(t.path, false, name)
        F.refresh_volume()
        S.prompt_name, S.prompt_path, S.prompt_is_app = name, fp, false
        F.open_prompt("rename", "Rename Folder:", name, "Rename", "folder-new-symbolic")
    else
        F.open_prompt("mkdir", "New Folder:", name, "Create", "folder-new-symbolic")
    end
end

function F.update_bulk_preview()
    ui_clear("bulk-preview-list")
    S.bulk_plan = {}
    local t = F.tab()
    local ex, sel_names, seen = {}, {}, {}
    for i = 1, #S.raw_entries do ex[S.raw_entries[i].name] = true end
    for i = 1, #S.bulk_items do sel_names[S.bulk_items[i].name] = true end
    local chg, errs = 0, 0
    for i = 1, #S.bulk_items do
        local it = S.bulk_items[i]
        local stem, ext = F.split_ext(it.name)
        if F.is_plain_dir(it) then stem, ext = it.name, "" end
        local base = stem
        if S.bulk_mode == 1 then base = S.bulk_replace
        elseif S.bulk_mode == 2 then base = F.replace_plain(stem, S.bulk_find, S.bulk_sub) end
        local seq = S.bulk_seq and ("-" .. tostring(S.bulk_seq_start + i - 1)) or ""
        local nn = F.trim(S.bulk_prefix .. base .. S.bulk_suffix .. seq) .. ext
        local st, bcls = "VALID", "bulk-badge-ok"
        if not F.valid_name(nn) then st, bcls, errs = "INVALID", "bulk-badge-err", errs + 1
        elseif nn == it.name then st, bcls = "UNCHANGED", "bulk-badge-same"
        elseif seen[nn] or (ex[nn] and (not sel_names[nn])) then st, bcls, errs = "CONFLICT", "bulk-badge-err", errs + 1
        else chg = chg + 1 end
        seen[nn] = true
        table.insert(S.bulk_plan, { old_path = F.join(t.path, it.name), new_path = F.join(t.path, nn), status = st })
        if i <= 24 then
            local rn = ui_add("bulk-preview-list", { tag = "box", class = "bulk-preview-row" })
            if rn ~= nil then
                ui_add(rn, { tag = "label", class = "caption bulk-old", text = it.name })
                ui_add(rn, { tag = "icon", icon = "pan-end-symbolic", size = 12, class = "bulk-arrow" })
                ui_add(rn, { tag = "label", class = "bulk-new", text = nn })
                ui_add(rn, { tag = "label", class = bcls, text = st })
            end
        end
    end
    S.bulk_err = (errs > 0) or (chg == 0)
    ui_set_disabled("btn-bulk-apply", S.bulk_err)
    if errs > 0 then ui_set_text("bulk-status", tostring(errs) .. " conflict(s) must be resolved")
    elseif chg == 0 then ui_set_text("bulk-status", "Enter changes above to preview new names")
    else ui_set_text("bulk-status", tostring(chg) .. " item(s) ready to rename") end
end

function F.start_rename()
    local t = F.tab()
    local idxs = F.sel_indices(t)
    if #idxs == 0 then ui_show_toast("Select an item to rename"); return end
    if #idxs >= 2 then
        S.bulk_items = {}
        for i = 1, #idxs do table.insert(S.bulk_items, S.visible[idxs[i]]) end
        S.bulk_mode, S.bulk_replace, S.bulk_find, S.bulk_sub, S.bulk_prefix, S.bulk_suffix = 0, "", "", "", "", ""
        S.bulk_seq, S.bulk_seq_start = false, 1
        ui_set_text("bulk-subtitle", tostring(#S.bulk_items) .. " items selected")
        ui_set_value("bulk-mode", 0)
        ui_set_value("bulk-replace-input", "")
        ui_set_value("bulk-find-input", "")
        ui_set_value("bulk-sub-input", "")
        ui_set_value("bulk-prefix-input", "")
        ui_set_value("bulk-suffix-input", "")
        ui_set_checked("bulk-seq-chk", false)
        ui_set_value("bulk-seq-start", 1)
        ui_add_class("bulk-replace-row", "hidden")
        ui_add_class("bulk-modify-row", "hidden")
        F.open_overlay("bulk_rename")
        F.update_bulk_preview()
        return
    end
    local ent = S.visible[idxs[1]]
    local strip_app = (F.norm_path(t.path) == "/Applications" and F.is_app_bundle(ent) and F.ends_with(string.lower(ent.name), ".app"))
    S.prompt_name, S.prompt_path, S.prompt_is_app = ent.name, F.join(t.path, ent.name), strip_app
    local init_val = strip_app and F.entry_display_name(t.path, ent) or ent.name
    F.open_prompt("rename", "Rename:", init_val, "Rename", "document-edit-symbolic")
end

function F.trash_items(items)
    if #items == 0 or (not F.mkdir_p("/Trash")) then return end
    local recs = {}
    for i = 1, #items do
        local it = items[i]
        local tn = F.unique_name("/Trash", it.name, false)
        local tp = F.join("/Trash", tn)
        if F.move_item(it.path, tp, it.is_dir) then
            local od = F.parent(it.path)
            S.trash_origins[tn] = { orig_dir = od, orig_name = it.name, is_dir = it.is_dir }
            table.insert(recs, { orig_dir = od, orig_name = it.name, trash_name = tn, trash_path = tp, is_dir = it.is_dir })
        end
    end
    if #recs > 0 then
        F.push_undo({ kind = "trash", label = "Move to Trash", items = recs })
        F.load_dir(F.tab().path, false)
        F.refresh_volume()
        ui_show_toast("Moved " .. F.fmt_items(#recs) .. " to Trash")
    end
end

function F.restore_items(items)
    if #items == 0 then return end
    local recs = {}
    for i = 1, #items do
        local it = items[i]
        local meta = S.trash_origins[it.name]
        local dst_dir = (meta ~= nil and meta.orig_dir) or "/Home"
        local want = (meta ~= nil and meta.orig_name) or it.name
        if not F.mkdir_p(dst_dir) then dst_dir = "/" end
        local dst = F.join(dst_dir, F.unique_name(dst_dir, want, false))
        if F.move_item(it.path, dst, it.is_dir) then
            S.trash_origins[it.name] = nil
            table.insert(recs, { orig_dir = dst_dir, orig_name = want, trash_name = it.name, trash_path = it.path, restored_path = dst, is_dir = it.is_dir })
        end
    end
    if #recs > 0 then
        F.push_undo({ kind = "restore", label = "Restore from Trash", items = recs })
        F.load_dir(F.tab().path, false)
        F.refresh_volume()
        ui_show_toast("Restored " .. F.fmt_items(#recs))
    end
end

function F.request_delete(force_perm)
    local t = F.tab()
    local idxs = F.sel_indices(t)
    if #idxs == 0 then return end
    local items = {}
    for i = 1, #idxs do
        local ent = S.visible[idxs[i]]
        table.insert(items, { path = F.join(t.path, ent.name), name = ent.name, is_dir = ent.is_dir })
    end
    if (not force_perm) and t.path ~= "/Trash" then F.trash_items(items); return end
    S.del_items, S.del_mode = items, "permanent"
    local title = (#items == 1) and ("Delete \"" .. items[1].name .. "\" permanently?") or ("Delete " .. F.fmt_items(#items) .. " permanently?")
    ui_show_dialog({
        title = title, body = "Items will be permanently removed from Groudon HD. This action cannot be undone.",
        icon = "dialog-warning-symbolic", cancel_label = "Cancel", confirm_label = "Delete",
        destructive = true, on_confirm = "on_confirm_delete",
    })
end

function F.request_empty_trash()
    local raw = ui_list_dir("/Trash")
    if raw == nil or #raw == 0 then ui_show_toast("Trash is already empty"); return end
    S.del_items, S.del_mode = {}, "empty_trash"
    for i = 1, #raw do
        table.insert(S.del_items, { path = F.join("/Trash", raw[i].name), name = raw[i].name, is_dir = raw[i].is_dir })
    end
    ui_show_dialog({
        title = "Empty all items from Trash?",
        body = "All " .. F.fmt_items(#S.del_items) .. " in Trash will be permanently deleted. This action cannot be undone.",
        icon = "dialog-warning-symbolic", cancel_label = "Cancel", confirm_label = "Empty Trash",
        destructive = true, on_confirm = "on_confirm_delete",
    })
end

function F.open_properties(custom_path)
    local t = F.tab()
    S.props_items, S.props_dir, S.props_is_app = {}, t.path, false
    if custom_path ~= nil then
        local p = F.norm_path(custom_path)
        table.insert(S.props_items, { name = F.display_name(p), is_dir = true, size = 0, full_path = p, is_vol = (p == "/") })
        S.props_dir = F.parent(p)
    else
        local idxs = F.sel_indices(t)
        if #idxs == 0 then
            table.insert(S.props_items, { name = F.display_name(t.path), is_dir = true, size = 0, full_path = t.path, is_vol = (t.path == "/") })
            S.props_dir = F.parent(t.path)
        else
            for i = 1, #idxs do
                local ent = S.visible[idxs[i]]
                table.insert(S.props_items, { name = ent.name, is_dir = ent.is_dir, is_app = ent.is_app, size = ent.size or 0, full_path = F.join(t.path, ent.name), is_vol = false })
            end
        end
    end
    ui_set_value("props-tabs", 0)
    ui_set_active("props-stack", "props-tab-general")
    ui_add_class("props-res-row", "hidden")
    if #S.props_items == 1 then
        local it = S.props_items[1]
        local is_app = F.is_app_bundle(it)
        local strip_app = (F.norm_path(S.props_dir) == "/Applications" and is_app and F.ends_with(string.lower(it.name), ".app"))
        local disp = strip_app and F.entry_display_name(S.props_dir, it) or it.name
        ui_set_icon("props-icon", it.is_vol and "drive-harddisk" or F.entry_icon(it))
        S.props_orig, S.props_name, S.props_is_app = it.name, disp, strip_app
        if it.is_vol or t.path == "/Trash" then
            ui_add_class("props-name-input", "hidden")
            ui_remove_class("props-multi-title", "hidden")
            ui_set_text("props-multi-title", disp)
        else
            ui_remove_class("props-name-input", "hidden")
            ui_add_class("props-multi-title", "hidden")
            ui_set_value("props-name-input", disp)
        end
        ui_set_text("props-subtitle", it.is_vol and "Root GFS Volume" or F.entry_kind(it))
        ui_set_text("props-type", it.is_vol and "GFS Volume" or F.entry_kind(it))
        ui_set_text("props-location", it.full_path)
        if it.is_dir then
            local dc, fc, b = F.deep_stats(it.full_path)
            ui_set_text("props-size", F.fmt_bytes(b))
            ui_set_text("props-contains", tostring(dc) .. " folders, " .. tostring(fc) .. " files")
            ui_remove_class("props-contains-row", "hidden")
            if is_app then
                ui_add_class("props-usage-box", "hidden")
                ui_set_text("props-obj-kind", "Application Bundle")
                ui_set_text("props-isolation", "Isolated Proc / VmSpace / Job")
            else
                ui_remove_class("props-usage-box", "hidden")
                ui_set_value("props-usage-bar", S.vol_permille)
                ui_set_text("props-usage-caption", F.fmt_size(math.max(0, C.VOLUME_CAP - S.vol_used)) .. " free out of " .. F.fmt_size(C.VOLUME_CAP))
                ui_set_text("props-obj-kind", it.is_vol and "Root Directory (GFS)" or "Directory Inode (GFS)")
                ui_set_text("props-isolation", "Scoped handle traversal")
            end
        else
            ui_set_text("props-size", F.fmt_bytes(it.size))
            ui_add_class("props-contains-row", "hidden")
            ui_add_class("props-usage-box", "hidden")
            ui_set_text("props-obj-kind", F.storage_tag(it))
            ui_set_text("props-isolation", is_app and "Isolated Proc / VmSpace / Job" or "Read/Write under storage_folder")
        end
    else
        local dc, fc, b = 0, 0, 0
        for i = 1, #S.props_items do
            if F.is_plain_dir(S.props_items[i]) then dc = dc + 1 else fc = fc + 1; b = b + (S.props_items[i].size or 0) end
        end
        ui_set_icon("props-icon", "folder")
        ui_add_class("props-name-input", "hidden")
        ui_remove_class("props-multi-title", "hidden")
        ui_set_text("props-multi-title", F.fmt_items(#S.props_items))
        ui_set_text("props-subtitle", tostring(dc) .. " folders, " .. tostring(fc) .. " files")
        ui_set_text("props-size", F.fmt_bytes(b))
        ui_set_text("props-type", "Multiple items")
        ui_set_text("props-location", t.path)
        ui_add_class("props-contains-row", "hidden")
        ui_add_class("props-usage-box", "hidden")
        ui_set_text("props-obj-kind", "Mixed GFS objects")
        ui_set_text("props-isolation", "Scoped handle traversal")
    end
    F.open_overlay("props")
end

function F.set_sort(col)
    if S.sort_by == col then S.sort_asc = not S.sort_asc else S.sort_by, S.sort_asc = col, true end
    local t = F.tab()
    S.visible = F.filter_and_sort(S.raw_entries, t.search, t.path, nil, t.show_hidden_override)
    F.clear_sel(t)
    F.render_view()
end

function F.set_view_mode(mode)
    local t = F.tab()
    if t.view_mode ~= mode then
        t.view_mode = mode
        F.update_view_switcher()
        F.update_zoom_ui()
        F.render_view()
    end
end

function F.toggle_hidden()
    S.show_hidden = not S.show_hidden
    F.tab().show_hidden_override = false
    ui_set_checked("chk-hidden", S.show_hidden)
    F.load_dir(F.tab().path, false)
    ui_show_toast(S.show_hidden and "Showing hidden files" or "Hiding hidden files")
end

-- ============================================================================
-- Global UI Event Callbacks
-- ============================================================================

function on_noop() end
function on_close_all_overlays() F.close_overlays() end
function on_close_search_popover() if S.overlay == "search" then F.close_overlays() end end

function on_nav_back()
    local t = F.tab()
    if t.hist_idx > 1 then
        local lf = F.leaf(t.path)
        t.hist_idx = t.hist_idx - 1
        F.load_dir(t.history[t.hist_idx], false, lf)
    end
end

function on_nav_forward()
    local t = F.tab()
    if (not t.not_found) and t.hist_idx < #t.history then
        t.hist_idx = t.hist_idx + 1
        F.load_dir(t.history[t.hist_idx], false)
    end
end

function on_back_history_menu(nid, x, y)
    local t = F.tab()
    if t.hist_idx <= 1 then return end
    S.back_steps = {}
    local items, step = {}, 1
    for i = t.hist_idx - 1, 1, -1 do
        if step > 10 then break end
        S.back_steps[step] = i
        table.insert(items, { id = "b" .. tostring(step), label = t.history[i], icon = "folder-symbolic" })
        step = step + 1
    end
    ui_show_menu(x or 56, y or 46, items, "on_back_history_jump")
end

function on_back_history_jump(aid)
    local idx = S.back_steps[F.parse_idx(aid, "b")]
    local t = F.tab()
    if idx ~= nil and idx >= 1 and idx <= #t.history then
        t.hist_idx = idx
        F.load_dir(t.history[idx], false)
    end
end

function on_forward_history_menu(nid, x, y)
    local t = F.tab()
    if t.not_found or t.hist_idx >= #t.history then return end
    S.fwd_steps = {}
    local items, step = {}, 1
    for i = t.hist_idx + 1, #t.history do
        if step > 10 then break end
        S.fwd_steps[step] = i
        table.insert(items, { id = "f" .. tostring(step), label = t.history[i], icon = "folder-symbolic" })
        step = step + 1
    end
    ui_show_menu(x or 92, y or 46, items, "on_forward_history_jump")
end

function on_forward_history_jump(aid)
    local idx = S.fwd_steps[F.parse_idx(aid, "f")]
    local t = F.tab()
    if idx ~= nil and idx >= 1 and idx <= #t.history then
        t.hist_idx = idx
        F.load_dir(t.history[idx], false)
    end
end

function on_nav_up()
    local t = F.tab()
    local p = F.parent(t.path)
    if p ~= t.path then F.load_dir(p, true, F.leaf(t.path)) end
end

function on_view_mode(idx)
    F.set_view_mode((idx == 1) and "list" or ((idx == 2) and "miller" or "grid"))
end

function on_crumb_click(nid)
    local target = S.crumb_paths[F.parse_idx(nid, "crumb-")]
    if target ~= nil then F.load_dir(target, true) end
end

function on_crumb_context(nid, x, y)
    local idx = F.parse_idx(nid, "crumb-")
    local target = S.crumb_paths[idx]
    if target == nil then return end
    S.ctx_crumb, S.ctx_sibs = idx, {}
    local items = {
        { id = "open_tab", label = "Open in New Tab", icon = "tab-new-symbolic" },
        { id = "terminal", label = "Open Terminal Here", icon = "utilities-terminal-symbolic" },
    }
    if target ~= "/" then
        local pdir = F.parent(target)
        local raw = ui_list_dir(pdir) or {}
        local sibs = {}
        for i = 1, #raw do
            if raw[i].is_dir and (S.show_hidden or (not F.is_hidden(raw[i].name))) then table.insert(sibs, raw[i].name) end
        end
        for i = 2, #sibs do
            local k, j = sibs[i], i - 1
            while j >= 1 and string.lower(k) < string.lower(sibs[j]) do sibs[j + 1] = sibs[j]; j = j - 1 end
            sibs[j + 1] = k
        end
        if #sibs > 0 then
            table.insert(items, { separator = true })
            for i = 1, math.min(#sibs, 12) do
                S.ctx_sibs[i] = F.join(pdir, sibs[i])
                table.insert(items, { id = "sib-" .. tostring(i), label = sibs[i], icon = "folder-symbolic" })
            end
        end
    end
    ui_show_menu(x or 240, y or 46, items, "on_crumb_menu_action")
end

function on_crumb_menu_action(aid)
    local target = S.crumb_paths[S.ctx_crumb]
    if aid == "open_tab" and target ~= nil then F.create_tab(target)
    elseif aid == "terminal" then ui_launch_app("/Applications/Terminal.app"); ui_show_toast("Opening Terminal in " .. F.tab().path)
    else
        local sp = S.ctx_sibs[F.parse_idx(aid, "sib-")]
        if sp ~= nil then F.load_dir(sp, true) end
    end
end

function on_open_path_edit() if S.loc_mode ~= "edit" then F.set_loc_mode("edit", true) end end
function on_refresh_click() F.load_dir(F.tab().path, false); F.refresh_volume(); ui_show_toast("Refreshed " .. F.tab().path) end

function on_path_input(text)
    S.path_text = text or ""
    if S.path_text ~= "" and F.find_plain(S.path_text, "/") == nil and (not F.starts_with(S.path_text, "~")) then
        F.tab().search = S.path_text
        F.set_loc_mode("search", true)
        on_search_input(S.path_text)
        return
    end
    F.update_completion(S.path_text)
end

function on_accept_completion()
    if S.path_comp ~= "" then
        S.path_text = S.path_comp
        ui_set_value("path-input", S.path_text)
        F.update_completion(S.path_text)
        ui_focus("path-input")
    end
end

function on_path_submit(text)
    local target = F.norm_path(text or S.path_text, F.tab().path)
    F.set_loc_mode("crumbs", false)
    F.load_dir(target, true)
end

function on_path_go_click() on_path_submit(S.path_text) end

function on_search_input(text)
    local q = text or ""
    if F.starts_with(q, "/") or F.starts_with(q, "~/") then
        S.path_text = q
        F.tab().search = ""
        F.set_loc_mode("edit", true)
        ui_set_value("path-input", q)
        F.update_completion(q)
        return
    end
    local t = F.tab()
    t.search = q
    F.clear_sel(t)
    S.visible = F.filter_and_sort(S.raw_entries, t.search, t.path, nil, t.show_hidden_override)
    F.render_view()
    F.run_search(q)
end

function on_search_submit(text)
    if #S.search_res > 0 and S.search_cur >= 1 and S.search_cur <= #S.search_res then
        F.activate_search(S.search_cur)
        return
    end
    on_search_input(text)
    if #S.visible == 1 then F.select_one(1); F.open_entry(S.visible[1]) end
end

function on_clear_search()
    local t = F.tab()
    local had = (t.search ~= "")
    t.search = ""
    ui_set_value("search-input", "")
    F.set_loc_mode("crumbs", false)
    if had then F.load_dir(t.path, false) end
end

function on_search_result_click(nid) F.activate_search(F.parse_idx(nid, "sres-")) end

-- AppMenu popover callbacks
function on_toggle_app_menu()
    if S.overlay == "app_menu" then F.close_overlays() else F.open_overlay("app_menu") end
end
function on_zoom_out() F.step_zoom(-1) end
function on_zoom_in() F.step_zoom(1) end
function on_zoom_reset() F.reset_zoom() end
function on_undo_click() F.close_overlays(); F.do_undo() end
function on_redo_click() F.close_overlays(); F.do_redo() end
function on_toggle_dblclick(v) S.singleclick_select = (v == true) end
function on_toggle_dirs_first(v)
    S.sort_dirs_first = (v == true)
    local t = F.tab()
    S.visible = F.filter_and_sort(S.raw_entries, t.search, t.path, nil, t.show_hidden_override)
    F.render_view()
end
function on_toggle_hidden_chk(v) S.show_hidden = (v == true); F.tab().show_hidden_override = false; F.load_dir(F.tab().path, false) end
function on_toggle_preview_chk(v) S.show_preview = (v == true); if F.tab().view_mode == "miller" then F.update_miller_right() end end
function on_menu_new_folder() F.close_overlays(); F.new_folder_now() end
function on_menu_terminal() F.close_overlays(); ui_launch_app("/Applications/Terminal.app"); ui_show_toast("Opening Terminal in " .. F.tab().path) end

-- TabBar callbacks
function on_new_tab() F.create_tab("/Home") end
function on_tab_click(nid) F.switch_tab(F.parse_idx(nid, "tab-")) end
function on_tab_close(nid) F.close_tab(F.parse_idx(nid, "tab-close-")) end

function on_tab_context(nid, x, y)
    local idx = F.parse_idx(nid, "tab-")
    if idx < 1 or idx > #S.tabs then return end
    S.ctx_tab = idx
    ui_show_menu(x or 300, y or 78, {
        { id = "dup",         label = "Duplicate Tab",           icon = "tab-new-symbolic",      accel = "Ctrl+Shift+K" },
        { separator = true },
        { id = "close_right", label = "Close Tabs to the Right", disabled = (idx >= #S.tabs) },
        { id = "close_other", label = "Close Other Tabs",        disabled = (#S.tabs <= 1) },
        { id = "close",       label = "Close Tab",               icon = "window-close-symbolic", accel = "Ctrl+W" },
    }, "on_tab_menu_action")
end

function on_tab_menu_action(aid)
    local idx = S.ctx_tab
    if idx < 1 or idx > #S.tabs then return end
    if aid == "dup" then F.create_tab(S.tabs[idx].path, S.tabs[idx].view_mode)
    elseif aid == "close_right" then
        for i = #S.tabs, idx + 1, -1 do F.push_closed_tab(S.tabs[i].path); table.remove(S.tabs, i) end
        if S.active_tab > #S.tabs then S.active_tab = #S.tabs end
        F.switch_tab(S.active_tab)
    elseif aid == "close_other" then
        local keep = S.tabs[idx]
        for i = #S.tabs, 1, -1 do if i ~= idx then F.push_closed_tab(S.tabs[i].path) end end
        S.tabs, S.active_tab = { keep }, 1
        F.switch_tab(1)
    elseif aid == "close" then F.close_tab(idx) end
end

function on_open_closed_tabs_menu()
    if #S.closed_tabs == 0 then return end
    local items = {}
    for i = 1, math.min(#S.closed_tabs, 10) do
        table.insert(items, { id = "ct-" .. tostring(i), label = S.closed_tabs[i], icon = "folder-symbolic" })
    end
    ui_show_menu(9999, 78, items, "on_closed_tab_restore")
end

function on_closed_tab_restore(aid)
    local idx = F.parse_idx(aid, "ct-")
    if idx >= 1 and idx <= #S.closed_tabs then
        local p = table.remove(S.closed_tabs, idx)
        ui_set_disabled("btn-closed-tabs", #S.closed_tabs == 0)
        F.create_tab(p)
    end
end

-- Sidebar callbacks
function on_toggle_bookmarks_section()
    S.bm_expanded = not S.bm_expanded
    if S.bm_expanded then ui_remove_class("bookmarks-group", "hidden"); ui_set_icon("chev-bookmarks", "pan-down-symbolic")
    else ui_add_class("bookmarks-group", "hidden"); ui_set_icon("chev-bookmarks", "pan-end-symbolic") end
end

function on_toggle_devices_section()
    S.dev_expanded = not S.dev_expanded
    if S.dev_expanded then ui_remove_class("devices-group", "hidden"); ui_set_icon("chev-devices", "pan-down-symbolic")
    else ui_add_class("devices-group", "hidden"); ui_set_icon("chev-devices", "pan-end-symbolic") end
end

function on_place_home()      F.load_dir("/Home", true)           end
function on_place_documents() F.load_dir("/Home/Documents", true) end
function on_place_downloads() F.load_dir("/Home/Downloads", true) end
function on_place_pictures()  F.load_dir("/Home/Pictures", true)  end
function on_place_projects()  F.load_dir("/Home/Projects", true)  end
function on_place_apps()      F.load_dir("/Applications", true)   end
function on_place_settings()  F.load_dir("/Settings", true)       end
function on_place_trash()     F.load_dir("/Trash", true)          end
function on_place_root()      F.load_dir("/", true)               end

function on_place_context(nid, x, y)
    local map = {
        ["place-home"] = "/Home",
        ["place-documents"] = "/Home/Documents",
        ["place-downloads"] = "/Home/Downloads",
        ["place-pictures"] = "/Home/Pictures",
        ["place-projects"] = "/Home/Projects",
        ["place-apps"] = "/Applications",
        ["place-settings"] = "/Settings",
    }
    S.ctx_place = map[nid] or ""
    if S.ctx_place == "" then return end
    ui_show_menu(x or 140, y or 120, {
        { id = "open", label = "Open", icon = "document-open-symbolic" },
        { id = "open_tab", label = "Open in New Tab", icon = "tab-new-symbolic" },
        { separator = true },
        { id = "props", label = "Properties…", icon = "document-properties-symbolic" },
    }, "on_place_menu_action")
end

function on_place_menu_action(aid)
    if S.ctx_place == "" then return end
    if aid == "open" then F.load_dir(S.ctx_place, true)
    elseif aid == "open_tab" then F.create_tab(S.ctx_place)
    elseif aid == "props" then F.open_properties(S.ctx_place) end
end

function on_trash_sidebar_context(nid, x, y)
    local raw = ui_list_dir("/Trash")
    ui_show_menu(x or 140, y or 200, {
        { id = "open", label = "Open", icon = "document-open-symbolic" },
        { id = "open_tab", label = "Open in New Tab", icon = "tab-new-symbolic" },
        { separator = true },
        { id = "empty_trash", label = "Empty the Trash…", icon = "edit-delete-symbolic", destructive = true, disabled = (raw == nil or #raw == 0) },
    }, "on_trash_sidebar_menu_action")
end

function on_trash_sidebar_menu_action(aid)
    if aid == "open" then F.load_dir("/Trash", true)
    elseif aid == "open_tab" then F.create_tab("/Trash")
    elseif aid == "empty_trash" then F.request_empty_trash() end
end

function on_root_sidebar_context(nid, x, y)
    ui_show_menu(x or 140, y or 280, {
        { id = "open", label = "Open", icon = "document-open-symbolic" },
        { id = "open_tab", label = "Open in New Tab", icon = "tab-new-symbolic" },
        { separator = true },
        { id = "props", label = "Properties…", icon = "document-properties-symbolic" },
    }, "on_root_sidebar_menu_action")
end

function on_root_sidebar_menu_action(aid)
    if aid == "open" then F.load_dir("/", true)
    elseif aid == "open_tab" then F.create_tab("/")
    elseif aid == "props" then F.open_properties("/") end
end

function on_user_bookmark_click(sel_idx, nid)
    local idx = F.parse_idx(nid, "ubm-")
    if idx < 1 and type(sel_idx) == "number" then idx = sel_idx + 1 end
    if S.bookmarks[idx] ~= nil then F.load_dir(S.bookmarks[idx].path, true) end
end

function on_user_bookmark_context(nid, x, y)
    local idx = F.parse_idx(nid, "ubm-")
    if idx < 1 or idx > #S.bookmarks then return end
    S.ctx_bm = idx
    ui_show_menu(x or 140, y or 180, {
        { id = "open", label = "Open", icon = "document-open-symbolic" },
        { id = "open_tab", label = "Open in New Tab", icon = "tab-new-symbolic" },
        { separator = true },
        { id = "rename", label = "Rename…", icon = "document-edit-symbolic" },
        { id = "remove", label = "Remove", icon = "edit-delete-symbolic", destructive = true },
    }, "on_user_bookmark_menu_action")
end

function on_user_bookmark_menu_action(aid)
    local bm = S.bookmarks[S.ctx_bm]
    if bm == nil then return end
    if aid == "open" then F.load_dir(bm.path, true)
    elseif aid == "open_tab" then F.create_tab(bm.path)
    elseif aid == "rename" then S.prompt_bm_idx = S.ctx_bm; F.open_prompt("bookmark_rename", "Rename Bookmark:", bm.label, "Rename", "document-edit-symbolic")
    elseif aid == "remove" then table.remove(S.bookmarks, S.ctx_bm); F.rebuild_bookmarks(); ui_show_toast("Removed bookmark \"" .. bm.label .. "\"") end
end

-- Trash Action Bar, Empty/Hidden/Not-Found & Prompt callbacks
function on_trash_restore_action()
    local t = F.tab()
    if t.path ~= "/Trash" then return end
    local idxs = F.sel_indices(t)
    local items = {}
    if #idxs > 0 then
        for i = 1, #idxs do local e = S.visible[idxs[i]]; table.insert(items, { path = F.join("/Trash", e.name), name = e.name, is_dir = e.is_dir }) end
    else
        for i = 1, #S.visible do local e = S.visible[i]; table.insert(items, { path = F.join("/Trash", e.name), name = e.name, is_dir = e.is_dir }) end
    end
    F.restore_items(items)
end

function on_trash_empty_action()
    if F.tab().path ~= "/Trash" then return end
    if F.sel_count() > 0 then F.request_delete(true) else F.request_empty_trash() end
end

function on_toggle_folder_hidden()
    local t = F.tab()
    t.show_hidden_override = not t.show_hidden_override
    S.visible = F.filter_and_sort(S.raw_entries, t.search, t.path, nil, t.show_hidden_override)
    S.hidden_only = (#S.raw_entries > 0 and #S.visible == 0 and t.search == "")
    F.render_view()
end

function on_create_missing_folder()
    local t = F.tab()
    if t.path == "/Trash" then return end
    if F.mkdir_p(t.path) then
        F.push_undo({ kind = "mkdir", label = "Create Folder", path = t.path })
        F.load_dir(t.path, false)
        F.refresh_volume()
        ui_show_toast("Created \"" .. t.path .. "\"")
    else
        ui_show_toast("Could not create \"" .. t.path .. "\"")
    end
end

function on_prompt_input(text) S.prompt_text = text or "" end
function on_prompt_cancel() F.close_prompt() end
function on_prompt_submit(text) S.prompt_text = text or S.prompt_text; on_prompt_confirm() end

function on_prompt_confirm()
    local name = F.trim(S.prompt_text)
    if name == "" then ui_show_toast("Please enter a valid name"); return end
    local mode, old_path, old_name, is_app_rename, bm_idx = S.prompt_mode, S.prompt_path, S.prompt_name, S.prompt_is_app, S.prompt_bm_idx
    if mode == "bookmark_rename" then
        F.close_prompt()
        if S.bookmarks[bm_idx] ~= nil then S.bookmarks[bm_idx].label = name; F.rebuild_bookmarks() end
        return
    end
    if not F.valid_name(name) then ui_show_toast("Name cannot contain '/' or '..'"); return end
    if mode == "rename" and is_app_rename and (not F.ends_with(string.lower(name), ".app")) then
        name = name .. ".app"
    end
    local t = F.tab()
    F.close_prompt()
    if mode == "mkdir" then
        if F.find_in_dir(t.path, name) ~= nil then ui_show_toast("An item named \"" .. name .. "\" already exists"); return end
        local dst = F.join(t.path, name)
        if fs_mkdir(dst) then F.push_undo({ kind = "mkdir", label = "New Folder", path = dst }); F.load_dir(t.path, false, name); F.refresh_volume()
        else ui_show_toast("Could not create folder \"" .. name .. "\"") end
    elseif mode == "rename" and name ~= old_name then
        if F.find_in_dir(t.path, name) ~= nil then ui_show_toast("An item named \"" .. name .. "\" already exists"); return end
        local dst = F.join(t.path, name)
        if fs_rename(old_path, dst) then
            if S.color_tags[old_path] ~= nil then S.color_tags[dst] = S.color_tags[old_path]; S.color_tags[old_path] = nil end
            F.push_undo({ kind = "rename", label = "Rename", old_path = old_path, new_path = dst })
            F.load_dir(t.path, false, name)
            F.refresh_volume()
            local disp = is_app_rename and F.entry_display_name(t.path, { name = name, is_app = true }) or name
            ui_show_toast("Renamed to \"" .. disp .. "\"")
        else ui_show_toast("Could not rename \"" .. old_name .. "\"") end
    end
end

-- List sort, view item click, context menu & modal callbacks
function on_sort_name() F.set_sort("name") end
function on_sort_size() F.set_sort("size") end
function on_sort_type() F.set_sort("type") end
function on_sort_kind() F.set_sort("kind") end

function on_badge_toggle(nid)
    local idx = F.parse_idx(nid, "gsel-")
    if idx < 1 then idx = F.parse_idx(nid, "lsel-") end
    if idx >= 1 then F.toggle_sel(idx) end
end

function F.click_item(idx)
    local t = F.tab()
    local ent = S.visible[idx]
    if ent == nil then return end
    if (not S.singleclick_select) and (ent.is_dir or F.is_app_bundle(ent)) and F.sel_count(t) <= 1 and t.view_mode ~= "miller" then
        F.open_entry(ent)
        return
    end
    F.select_one(idx)
end

function on_grid_click(nid) local i = F.parse_idx(nid, "gitem-"); if i >= 1 then F.click_item(i) end end
function on_list_click(nid) local i = F.parse_idx(nid, "litem-"); if i >= 1 then F.click_item(i) end end
function on_miller_left_click(nid) local i = F.parse_idx(nid, "mitem-"); if i >= 1 then F.select_one(i) end end

function on_miller_parent_click(nid)
    local pe = S.m_parent[F.parse_idx(nid, "mparent-")]
    if pe == nil then return end
    if F.is_plain_dir(pe) then
        local target = F.join(S.m_parent_dir, pe.name)
        if target ~= F.tab().path then F.load_dir(target, true) end
    else
        F.load_dir(S.m_parent_dir, true, pe.name)
    end
end

function on_miller_parent_dblclick(nid)
    local pe = S.m_parent[F.parse_idx(nid, "mparent-")]
    if pe ~= nil then F.open_entry(pe, S.m_parent_dir) end
end

function on_miller_right_click(nid)
    local ce = S.m_right[F.parse_idx(nid, "mchild-")]
    if ce ~= nil then
        if F.is_plain_dir(ce) then F.load_dir(F.join(S.m_right_dir, ce.name), true)
        else F.load_dir(S.m_right_dir, true, ce.name) end
    end
end

function on_miller_right_dblclick(nid)
    local ce = S.m_right[F.parse_idx(nid, "mchild-")]
    if ce ~= nil then F.open_entry(ce, S.m_right_dir) end
end

function on_item_dblclick(nid)
    local idx = F.parse_idx(nid, "gitem-")
    if idx < 1 then idx = F.parse_idx(nid, "litem-") end
    if idx < 1 then idx = F.parse_idx(nid, "mitem-") end
    if idx >= 1 and idx <= #S.visible then F.select_one(idx); F.open_entry(S.visible[idx]) end
end

function on_item_context(nid, x, y)
    local idx = F.parse_idx(nid, "gitem-")
    if idx < 1 then idx = F.parse_idx(nid, "litem-") end
    if idx < 1 then idx = F.parse_idx(nid, "mitem-") end
    if idx < 1 or idx > #S.visible then return end
    local t = F.tab()
    if not t.selected[idx] then F.select_one(idx) end
    local ent, sc = S.visible[idx], F.sel_count(t)
    local has_clip = (S.clip.mode ~= nil and #S.clip.items > 0)
    local is_app = F.is_app_bundle(ent)
    local is_pdir = F.is_plain_dir(ent)
    local open_lbl = (sc == 1 and is_app) and "Launch Application" or "Open"
    local items = { { id = "open", label = open_lbl, icon = "document-open-symbolic", accel = "Enter" } }
    if sc == 1 and is_app and ent.is_dir then
        table.insert(items, { id = "package_contents", label = "Show Package Contents", icon = "folder-open-symbolic" })
    elseif sc == 1 and is_pdir then
        table.insert(items, { id = "open_tab", label = "Open in New Tab", icon = "tab-new-symbolic" })
    end
    if t.path == "/Trash" then
        table.insert(items, { id = "restore", label = "Restore", icon = "edit-undo-symbolic" })
    else
        table.insert(items, { separator = true })
        table.insert(items, { id = "cut", label = "Cut", icon = "edit-cut-symbolic", accel = "Ctrl+X" })
        table.insert(items, { id = "copy", label = "Copy", icon = "edit-copy-symbolic", accel = "Ctrl+C" })
        if sc == 1 and is_pdir and has_clip then
            table.insert(items, { id = "paste_into", label = "Paste into Folder", icon = "edit-paste-symbolic", accel = "Ctrl+Shift+V" })
        else
            table.insert(items, { id = "duplicate", label = "Duplicate", icon = "edit-copy-symbolic" })
        end
    end
    table.insert(items, { separator = true })
    table.insert(items, { id = "rename", label = (sc >= 2) and "Bulk Rename…" or "Rename…", icon = "document-edit-symbolic", accel = "F2" })
    table.insert(items, { id = "tag_color", label = "Tag Color…", icon = "tag-symbolic" })
    if sc == 1 and is_pdir and t.path ~= "/Trash" then
        table.insert(items, { id = "bookmark", label = "Add to Bookmarks", icon = "bookmark-new-symbolic", accel = "Ctrl+D" })
    end
    table.insert(items, { id = "copy_path", label = "Copy Path", icon = "edit-copy-symbolic" })
    table.insert(items, { id = "properties", label = "Properties…", icon = "document-properties-symbolic", accel = "Alt+Enter" })
    table.insert(items, { separator = true })
    if t.path ~= "/Trash" then
        table.insert(items, { id = "trash", label = "Move to Trash", icon = "user-trash-symbolic", accel = "Del" })
    else
        table.insert(items, { id = "delete_perm", label = "Delete Permanently…", icon = "edit-delete-symbolic", accel = "Del", destructive = true })
    end
    ui_show_menu(x or 260, y or 160, items, "on_item_menu_action")
end

function on_item_menu_action(aid)
    local t = F.tab()
    local ent = S.visible[F.primary_sel(t)]
    if ent == nil then return end
    if aid == "open" then F.open_entry(ent)
    elseif aid == "package_contents" then F.load_dir(F.join(t.path, ent.name), true)
    elseif aid == "open_tab" then F.create_tab(F.join(t.path, ent.name))
    elseif aid == "restore" then on_trash_restore_action()
    elseif aid == "cut" then F.set_clipboard("cut")
    elseif aid == "copy" then F.set_clipboard("copy")
    elseif aid == "paste_into" then F.start_paste(F.join(t.path, ent.name))
    elseif aid == "duplicate" then F.duplicate_selected()
    elseif aid == "rename" then F.start_rename()
    elseif aid == "tag_color" then
        local cur = S.color_tags[F.join(t.path, ent.name)] or "none"
        local menu = {}
        for i = 1, #C.COLOR_TAGS do
            local ct = C.COLOR_TAGS[i]
            table.insert(menu, { id = ct.id, label = ct.label, icon = (cur == ct.id) and "object-select-symbolic" or "tag-symbolic" })
        end
        ui_show_menu(340, 220, menu, "on_apply_color_tag")
    elseif aid == "bookmark" then F.add_bookmark(F.join(t.path, ent.name))
    elseif aid == "copy_path" then
        local idxs, lines = F.sel_indices(t), {}
        for i = 1, #idxs do table.insert(lines, F.join(t.path, S.visible[idxs[i]].name)) end
        ui_clipboard_copy(table.concat(lines, "\n"))
        ui_show_toast("Copied path: " .. (lines[1] or t.path))
    elseif aid == "properties" then F.open_properties(nil)
    elseif aid == "trash" then F.request_delete(false)
    elseif aid == "delete_perm" then F.request_delete(true) end
end

function on_apply_color_tag(tag_id)
    local t = F.tab()
    local idxs = F.sel_indices(t)
    for i = 1, #idxs do
        local fp = F.join(t.path, S.visible[idxs[i]].name)
        if tag_id == "none" then
            S.color_tags[fp] = nil
        else
            S.color_tags[fp] = tag_id
        end
    end
    F.render_view()
    ui_show_toast((tag_id == "none") and "Cleared color tag" or ("Tagged " .. tag_id))
end

function on_bg_context_menu(nid, x, y)
    local t = F.tab()
    local has_clip = (S.clip.mode ~= nil and #S.clip.items > 0)
    ui_show_menu(x or 300, y or 180, {
        { id = "new_folder", label = "New Folder", icon = "folder-new-symbolic", accel = "Ctrl+Shift+N", disabled = (t.path == "/Trash" or t.not_found) },
        { id = "new_tab", label = "New Tab", icon = "tab-new-symbolic", accel = "Ctrl+T" },
        { separator = true },
        { id = "paste", label = "Paste", icon = "edit-paste-symbolic", accel = "Ctrl+V", disabled = (not has_clip) or t.not_found },
        { id = "select_all", label = "Select All", icon = "edit-select-all-symbolic", accel = "Ctrl+A", disabled = (#S.visible == 0) },
        { separator = true },
        { id = "hidden", label = S.show_hidden and "Hide Hidden Files" or "Show Hidden Files", accel = "Ctrl+H" },
        { id = "refresh", label = "Refresh", icon = "view-refresh-symbolic", accel = "F5" },
        { id = "bookmark", label = "Bookmark This Folder", icon = "bookmark-new-symbolic", accel = "Ctrl+D" },
        { id = "terminal", label = "Open Terminal Here", icon = "utilities-terminal-symbolic" },
        { separator = true },
        { id = "props", label = "Properties…", icon = "document-properties-symbolic", accel = "Alt+Enter" },
    }, "on_bg_menu_action")
end

function on_bg_menu_action(aid)
    if aid == "new_folder" then F.new_folder_now()
    elseif aid == "new_tab" then F.create_tab("/Home")
    elseif aid == "paste" then F.start_paste(F.tab().path)
    elseif aid == "select_all" then
        local t = F.tab()
        t.selected = {}
        for i = 1, #S.visible do t.selected[i] = true end
        t.anchor_idx, t.cursor_idx = 1, #S.visible
        F.sync_sel_visuals()
    elseif aid == "hidden" then F.toggle_hidden()
    elseif aid == "refresh" then on_refresh_click()
    elseif aid == "bookmark" then F.add_bookmark(F.tab().path)
    elseif aid == "terminal" then ui_launch_app("/Applications/Terminal.app"); ui_show_toast("Opening Terminal in " .. F.tab().path)
    elseif aid == "props" then F.open_properties(F.tab().path) end
end

function on_insp_open() local e = S.visible[F.primary_sel()]; if e ~= nil then F.open_entry(e) end end
function on_insp_package_contents() local t = F.tab(); local e = S.visible[F.primary_sel(t)]; if e ~= nil and e.is_dir then F.load_dir(F.join(t.path, e.name), true) end end
function on_insp_open_code() local e = S.visible[F.primary_sel()]; if e ~= nil then ui_launch_app("/Applications/Code.app"); ui_show_toast("Opening " .. e.name .. " in Code") end end
function on_insp_properties() F.open_properties(nil) end

function on_props_tab_change(idx) ui_set_active("props-stack", (idx == 1) and "props-tab-storage" or "props-tab-general") end
function on_props_name_input(t) S.props_name = t or "" end

function on_props_name_submit(text)
    local nn = F.trim(text or S.props_name)
    if #S.props_items ~= 1 or nn == "" or (not F.valid_name(nn)) then return end
    if S.props_is_app and (not F.ends_with(string.lower(nn), ".app")) then nn = nn .. ".app" end
    if nn == S.props_orig then return end
    if F.find_in_dir(S.props_dir, nn) ~= nil then ui_show_toast("An item named \"" .. nn .. "\" already exists"); return end
    local it = S.props_items[1]
    local dst = F.join(S.props_dir, nn)
    if fs_rename(it.full_path, dst) then
        F.push_undo({ kind = "rename", label = "Rename", old_path = it.full_path, new_path = dst })
        it.full_path, it.name, S.props_orig = dst, nn, nn
        ui_set_text("props-location", dst)
        F.load_dir(F.tab().path, false, nn)
        local disp = S.props_is_app and F.entry_display_name(S.props_dir, it) or nn
        ui_show_toast("Renamed to \"" .. disp .. "\"")
    end
end

function on_bulk_mode_change(idx)
    S.bulk_mode = idx
    if idx == 1 then ui_remove_class("bulk-replace-row", "hidden"); ui_add_class("bulk-modify-row", "hidden")
    elseif idx == 2 then ui_add_class("bulk-replace-row", "hidden"); ui_remove_class("bulk-modify-row", "hidden")
    else ui_add_class("bulk-replace-row", "hidden"); ui_add_class("bulk-modify-row", "hidden") end
    F.update_bulk_preview()
end
function on_bulk_replace_input(t) S.bulk_replace = t or ""; F.update_bulk_preview() end
function on_bulk_find_input(t)    S.bulk_find = t or "";    F.update_bulk_preview() end
function on_bulk_sub_input(t)     S.bulk_sub = t or "";     F.update_bulk_preview() end
function on_bulk_prefix_input(t)  S.bulk_prefix = t or "";  F.update_bulk_preview() end
function on_bulk_suffix_input(t)  S.bulk_suffix = t or "";  F.update_bulk_preview() end
function on_bulk_seq_toggle(v)    S.bulk_seq = (v == true); F.update_bulk_preview() end
function on_bulk_seq_start(v)     S.bulk_seq_start = v or 1; F.update_bulk_preview() end

function on_bulk_apply()
    if S.bulk_err then return end
    local done = {}
    for i = 1, #S.bulk_plan do
        local p = S.bulk_plan[i]
        if p.status == "VALID" and p.old_path ~= p.new_path and fs_rename(p.old_path, p.new_path) then
            if S.color_tags[p.old_path] ~= nil then S.color_tags[p.new_path] = S.color_tags[p.old_path]; S.color_tags[p.old_path] = nil end
            table.insert(done, { old_path = p.old_path, new_path = p.new_path })
        end
    end
    F.close_overlays()
    if #done > 0 then
        F.push_undo({ kind = "bulk_rename", label = "Bulk Rename", pairs = done })
        F.load_dir(F.tab().path, false)
        ui_show_toast("Renamed " .. F.fmt_items(#done))
    end
end

function on_conflict_rename_input(t) S.conflict_name = t or "" end
function on_conflict_apply_all_toggle(v) S.conflict_all = (v == true) end
function on_conflict_cancel_btn() F.finish_paste() end

function on_conflict_skip_btn()
    local q = S.paste_q
    if q == nil then F.close_overlays(); return end
    if S.conflict_all then q.apply_all = "skip" end
    q.idx = q.idx + 1
    F.close_overlays()
    F.step_paste()
end

function on_conflict_replace_btn()
    local q = S.paste_q
    if q == nil then F.close_overlays(); return end
    if S.conflict_all then q.apply_all = "replace" end
    F.exec_paste_one(q, q.items[q.idx], q.items[q.idx].name, true)
    q.idx = q.idx + 1
    F.close_overlays()
    F.step_paste()
end

function on_conflict_rename_btn()
    local q = S.paste_q
    if q == nil then F.close_overlays(); return end
    local name = F.trim(S.conflict_name)
    if (not F.valid_name(name)) or F.find_in_dir(q.dst_dir, name) ~= nil then
        ui_show_toast("Choose a unique valid name")
        return
    end
    if S.conflict_all then q.apply_all = "rename" end
    F.exec_paste_one(q, q.items[q.idx], name, false)
    q.idx = q.idx + 1
    F.close_overlays()
    F.step_paste()
end

function on_confirm_delete()
    if #S.del_items == 0 then return end
    local items, mode = S.del_items, S.del_mode
    S.del_items, S.del_mode = {}, "permanent"
    local del = 0
    for i = 1, #items do
        if F.delete_recursive(items[i].path, items[i].is_dir) then
            del = del + 1
            if mode == "empty_trash" or F.parent(items[i].path) == "/Trash" then S.trash_origins[items[i].name] = nil end
        end
    end
    if mode == "empty_trash" then S.trash_origins = {}; F.purge_trash_undo() end
    F.load_dir(F.tab().path, false)
    F.refresh_volume()
    ui_show_toast((mode == "empty_trash") and "Emptied Trash" or ((del > 0) and ("Permanently deleted " .. F.fmt_items(del)) or "Could not delete selected items"))
end

-- ============================================================================
-- Complete Keyboard Shortcut Map (SHIFT=1, CTRL=4, ALT=8, SUPER=16)
-- ============================================================================

function on_key(key, mods)
    local shift, ctrl, alt = F.has_mod(mods, 1), F.has_mod(mods, 4), F.has_mod(mods, 8)

    if key == "escape" then
        if S.overlay == "conflict" then F.finish_paste(); return end
        if S.overlay ~= nil then F.close_overlays(); return end
        if S.prompt_mode ~= nil then F.close_prompt(); return end
        if S.loc_mode == "edit" then F.set_loc_mode("crumbs", false); return end
        if S.loc_mode == "search" or F.tab().search ~= "" then on_clear_search(); return end
        if F.sel_count() > 0 then F.clear_sel(); F.sync_sel_visuals() end
        return
    end

    if S.loc_mode == "edit" then
        if key == "tab" or (ctrl and key == "space") then on_accept_completion(); return
        elseif ctrl and key == "up" then
            S.path_text = F.parent(F.norm_path(S.path_text, F.tab().path))
            ui_set_value("path-input", S.path_text)
            F.update_completion(S.path_text)
            return
        elseif ctrl and key == "down" then F.set_loc_mode("crumbs", false); return end
    end

    if S.overlay == "search" and #S.search_res > 0 then
        if key == "down" then S.search_cur = (S.search_cur % #S.search_res) + 1; F.render_search_pop(); return
        elseif key == "up" then S.search_cur = (S.search_cur <= 1) and #S.search_res or (S.search_cur - 1); F.render_search_pop(); return
        elseif key == "enter" then F.activate_search(S.search_cur); return end
    end

    if alt and (not ctrl) then
        if key == "left" then on_nav_back()
        elseif key == "right" then on_nav_forward()
        elseif key == "up" then on_nav_up()
        elseif key == "down" then local e = S.visible[F.primary_sel()]; if e ~= nil and (e.is_dir or F.is_app_bundle(e)) then F.open_entry(e) end
        elseif key == "home" then F.load_dir("/Home", true)
        elseif key == "t" then F.load_dir("/Trash", true)
        elseif key == "/" then F.load_dir("/", true)
        elseif key == "enter" then F.open_properties(nil) end
        return
    end

    if ctrl then
        if key == "t" and shift then
            if #S.closed_tabs > 0 then on_closed_tab_restore("ct-1") else ui_show_toast("No recently closed tabs") end
        elseif key == "t" then F.create_tab("/Home")
        elseif key == "w" then F.close_tab(S.active_tab)
        elseif key == "k" and shift then F.create_tab(F.tab().path, F.tab().view_mode)
        elseif key == "tab" or key == "page_down" or key == "page_up" then
            if #S.tabs > 1 then
                local nxt = S.active_tab + ((shift or key == "page_up") and -1 or 1)
                if nxt > #S.tabs then nxt = 1 elseif nxt < 1 then nxt = #S.tabs end
                F.switch_tab(nxt)
            end
        elseif key == "l" then F.set_loc_mode((S.loc_mode == "edit") and "crumbs" or "edit", S.loc_mode ~= "edit")
        elseif key == "f" then F.set_loc_mode((S.loc_mode == "search" and F.tab().search == "") and "crumbs" or "search", true)
        elseif key == "r" then on_refresh_click()
        elseif key == "h" then F.toggle_hidden()
        elseif key == "d" then
            local t = F.tab()
            local e = S.visible[F.primary_sel(t)]
            F.add_bookmark((e ~= nil and F.is_plain_dir(e)) and F.join(t.path, e.name) or t.path)
        elseif key == "n" and shift then F.new_folder_now()
        elseif key == "1" then F.set_view_mode("grid")
        elseif key == "2" then F.set_view_mode("list")
        elseif key == "3" then F.set_view_mode("miller")
        elseif key == "+" or key == "=" then
            if alt then
                local t = F.tab()
                if t.cursor_idx >= 1 and t.cursor_idx <= #S.visible then t.selected[t.cursor_idx] = true; F.sync_sel_visuals() end
            else F.step_zoom(1) end
        elseif key == "-" then
            if alt then
                local t = F.tab()
                if t.cursor_idx >= 1 and t.cursor_idx <= #S.visible then t.selected[t.cursor_idx] = nil; F.sync_sel_visuals() end
            else F.step_zoom(-1) end
        elseif key == "0" then F.reset_zoom()
        elseif key == "a" and shift then
            local t = F.tab()
            for i = 1, #S.visible do t.selected[i] = (not t.selected[i]) and true or nil end
            F.sync_sel_visuals()
        elseif key == "a" then
            local t = F.tab()
            t.selected = {}
            for i = 1, #S.visible do t.selected[i] = true end
            t.anchor_idx, t.cursor_idx = 1, #S.visible
            F.sync_sel_visuals()
        elseif key == "c" then F.set_clipboard("copy")
        elseif key == "x" then F.set_clipboard("cut")
        elseif key == "v" and shift then
            local t = F.tab()
            local e = S.visible[F.primary_sel(t)]
            F.start_paste((e ~= nil and F.is_plain_dir(e) and F.sel_count(t) == 1) and F.join(t.path, e.name) or t.path)
        elseif key == "v" then F.start_paste(F.tab().path)
        elseif key == "z" and shift then F.do_redo()
        elseif key == "z" then F.do_undo() end
        return
    end

    if S.overlay ~= nil or S.prompt_mode ~= nil then return end
    local t, total = F.tab(), #S.visible

    if key == "f5" then on_refresh_click()
    elseif key == "f2" then F.start_rename()
    elseif key == "backspace" then on_nav_up()
    elseif key == "delete" then F.request_delete(shift)
    elseif key == "space" and total > 0 then F.toggle_sel((t.cursor_idx >= 1 and t.cursor_idx <= total) and t.cursor_idx or 1)
    elseif key == "enter" then
        local e = S.visible[F.primary_sel(t)]
        if e ~= nil then
            if shift and F.is_plain_dir(e) then F.create_tab(F.join(t.path, e.name)) else F.open_entry(e) end
        end
    elseif key == "home" and total > 0 then if shift then F.select_range(1) else F.select_one(1) end
    elseif key == "end" and total > 0 then if shift then F.select_range(total) else F.select_one(total) end
    elseif key == "right" then
        if t.view_mode == "miller" then
            local e = S.visible[F.primary_sel(t)]
            if e ~= nil and F.is_plain_dir(e) then F.load_dir(F.join(t.path, e.name), true) end
        elseif total > 0 then
            local nxt = (t.cursor_idx >= total) and 1 or (t.cursor_idx + 1)
            if shift then F.select_range(nxt) else F.select_one(nxt) end
        end
    elseif key == "left" then
        if t.view_mode == "miller" then on_nav_up()
        elseif total > 0 then
            local prv = (t.cursor_idx <= 1) and total or (t.cursor_idx - 1)
            if shift then F.select_range(prv) else F.select_one(prv) end
        end
    elseif key == "down" and total > 0 then
        local step = (t.view_mode == "grid") and (S.grid_cols or C.GRID_ZOOMS[S.grid_zoom].cols) or 1
        local nxt = (t.cursor_idx == 0) and 1 or math.min(total, t.cursor_idx + step)
        if shift then F.select_range(nxt) else F.select_one(nxt) end
    elseif key == "up" and total > 0 then
        local step = (t.view_mode == "grid") and (S.grid_cols or C.GRID_ZOOMS[S.grid_zoom].cols) or 1
        local prv = (t.cursor_idx <= 1) and 1 or math.max(1, t.cursor_idx - step)
        if shift then F.select_range(prv) else F.select_one(prv) end
    end
end

-- ============================================================================
-- Startup Initialization
-- ============================================================================

F.apply_zoom_classes()
F.update_zoom_ui()
F.update_undo_ui()
F.load_dir("/Home", false)
F.refresh_volume()
