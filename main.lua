-- Files.app controller (Kahlua Lua 5.5 — elementary OS 8 Pantheon Files)
-- Uses only Kahlua's freestanding stdlib subset and Milotic's ui_* / fs_* host bindings.

local MAX_TABS = 8
local VOLUME_CAPACITY_BYTES = 16777216 -- Default 16 MiB GFS volume
local GRID_COLUMNS = 5

-- Global preferences & view state
local show_hidden = false
local sort_by = "name"     -- "name" | "size" | "type"
local sort_asc = true

-- Tab state: each tab owns its path, navigation history, view mode, selection, and search query
local tabs = {
    {
        path = "/",
        history = { "/" },
        hist_idx = 1,
        view_mode = "grid",
        selected_idx = 0,
        search = "",
    },
}
local active_tab_idx = 1

-- Current directory caches & dynamic node lookup tables
local visible_entries = {}
local miller_parent_entries = {}
local miller_parent_dir_path = ""
local miller_right_entries = {}
local miller_right_dir_path = ""
local crumb_paths = {}
local grid_label_nids = {}

-- Interactive LocationBar, prompt bar & confirmation dialog state
local location_mode = "crumbs"  -- "crumbs" | "edit" | "search"
local path_edit_text = "/"
local prompt_mode = nil         -- nil | "mkdir" | "rename"
local prompt_text = ""
local prompt_target_path = ""
local prompt_target_name = ""
local pending_delete_path = ""
local pending_delete_name = ""
local pending_delete_mode = "permanent" -- "trash" | "permanent"

-- Known `.app` bundle icons (verified present in assets/rayquaza/icons/icons.gvp)
local APP_ICON_MAP = {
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
}

-- ============================================================================
-- Pure String, Path, Size, Icon & Sorting Helpers (Kahlua stdlib subset only)
-- ============================================================================

local function active_tab()
    return tabs[active_tab_idx]
end

local function has_mod(mods, bit)
    if mods == nil then
        return false
    end
    return (math.floor(mods / bit) % 2) == 1
end

local function trim(s)
    if s == nil then
        return ""
    end
    local n = string.len(s)
    local lo = 1
    while lo <= n do
        local c = string.sub(s, lo, lo)
        if c ~= " " and c ~= "\t" then
            break
        end
        lo = lo + 1
    end
    local hi = n
    while hi >= lo do
        local c = string.sub(s, hi, hi)
        if c ~= " " and c ~= "\t" then
            break
        end
        hi = hi - 1
    end
    if hi < lo then
        return ""
    end
    return string.sub(s, lo, hi)
end

local function ends_with(s, suffix)
    local sl = string.len(s)
    local sufl = string.len(suffix)
    if sl < sufl then
        return false
    end
    return string.sub(s, sl - sufl + 1, sl) == suffix
end

local function split_ext(name)
    local n = string.len(name)
    local dot = 0
    for i = n, 2, -1 do
        if string.sub(name, i, i) == "." then
            dot = i
            break
        end
    end
    if dot == 0 then
        return name, ""
    end
    return string.sub(name, 1, dot - 1), string.sub(name, dot, n)
end

local function normalize_path(raw)
    local p = trim(raw)
    if p == "" then
        return "/"
    end
    if string.sub(p, 1, 1) ~= "/" then
        p = "/" .. p
    end
    while string.len(p) > 1 and string.sub(p, string.len(p), string.len(p)) == "/" do
        p = string.sub(p, 1, string.len(p) - 1)
    end
    return p
end

local function join_path(base, name)
    if base == "/" or base == "" then
        return "/" .. name
    end
    return base .. "/" .. name
end

local function parent_path(path)
    if path == "/" or path == "" then
        return "/"
    end
    local last_slash = 1
    local n = string.len(path)
    for i = 2, n do
        if string.sub(path, i, i) == "/" then
            last_slash = i
        end
    end
    if last_slash <= 1 then
        return "/"
    end
    return string.sub(path, 1, last_slash - 1)
end

local function split_segments(path)
    local segs = {}
    local n = string.len(path)
    local i = 1
    while i <= n do
        while i <= n and string.sub(path, i, i) == "/" do
            i = i + 1
        end
        if i > n then
            break
        end
        local start_i = i
        while i <= n and string.sub(path, i, i) ~= "/" do
            i = i + 1
        end
        table.insert(segs, string.sub(path, start_i, i - 1))
    end
    return segs
end

local function leaf_segment(path)
    local segs = split_segments(path)
    if #segs == 0 then
        return ""
    end
    return segs[#segs]
end

local function folder_display_name(path)
    if path == "/" or path == "" then
        return "Groudon HD"
    end
    if path == "/.trash" then
        return "Trash"
    end
    local segs = split_segments(path)
    if #segs == 0 then
        return "Groudon HD"
    end
    return segs[#segs]
end

local function format_size(bytes)
    local b = bytes or 0
    if b < 0 then
        b = 0
    end
    if b >= 1048576 then
        local tenths = math.floor((b * 10) / 1048576)
        local whole = math.floor(tenths / 10)
        local frac = tenths % 10
        if frac == 0 or whole >= 10 then
            return tostring(whole) .. " MiB"
        end
        return tostring(whole) .. "." .. tostring(frac) .. " MiB"
    elseif b >= 1024 then
        local tenths = math.floor((b * 10) / 1024)
        local whole = math.floor(tenths / 10)
        local frac = tenths % 10
        if frac == 0 or whole >= 10 then
            return tostring(whole) .. " KiB"
        end
        return tostring(whole) .. "." .. tostring(frac) .. " KiB"
    end
    return tostring(b) .. " B"
end

local function format_exact_bytes(bytes)
    local b = bytes or 0
    return format_size(b) .. " (" .. tostring(b) .. " B)"
end

local function is_text_or_code_file(name)
    local lo = string.lower(name)
    return ends_with(lo, ".lua")
        or ends_with(lo, ".hydro")
        or ends_with(lo, ".asm")
        or ends_with(lo, ".toml")
        or ends_with(lo, ".uiml")
        or ends_with(lo, ".css")
        or ends_with(lo, ".md")
        or ends_with(lo, ".txt")
        or ends_with(lo, ".gvec")
end

local function is_image_file(name)
    local lo = string.lower(name)
    return ends_with(lo, ".png") or ends_with(lo, ".bmp") or ends_with(lo, ".jpg")
end

local function is_previewable_media(ent)
    if ent == nil or ent.is_dir then
        return false
    end
    local lo = string.lower(ent.name or "")
    return ent.is_app
        or ends_with(lo, ".app")
        or ends_with(lo, ".gvec")
        or ends_with(lo, ".gvecb")
        or ends_with(lo, ".png")
end

local function entry_icon(ent)
    local name = ent.name or ""
    local lo = string.lower(name)
    if ent.is_dir then
        if lo == "documents" then
            return "folder-documents"
        elseif lo == "downloads" then
            return "folder-download"
        elseif lo == "home" then
            return "user-home"
        elseif lo == ".trash" then
            return "user-trash"
        end
        return "folder"
    end
    if ent.is_app or ends_with(lo, ".app") then
        local mapped = APP_ICON_MAP[lo]
        if mapped ~= nil then
            return mapped
        end
        return "application-default-icon"
    end
    if ends_with(lo, ".gex") then
        return "application-x-executable"
    elseif ends_with(lo, ".lua") or ends_with(lo, ".hydro") or ends_with(lo, ".asm") then
        return "text-x-script"
    elseif ends_with(lo, ".css") then
        return "text-css"
    elseif ends_with(lo, ".md") then
        return "text-markdown"
    elseif ends_with(lo, ".gvec") or ends_with(lo, ".gvecb") then
        return "applications-graphics"
    elseif is_image_file(name) then
        return "image-x-generic"
    elseif ends_with(lo, ".toml") or ends_with(lo, ".uiml") or ends_with(lo, ".txt") then
        return "text-x-generic"
    end
    return "text-x-generic"
end

local function entry_kind(ent)
    local name = ent.name or ""
    local lo = string.lower(name)
    if ent.is_dir then
        return "Folder"
    end
    if ent.is_app or ends_with(lo, ".app") then
        return "Application"
    end
    if ends_with(lo, ".gex") then
        return "Executable"
    elseif ends_with(lo, ".lua") then
        return "Lua Script"
    elseif ends_with(lo, ".hydro") then
        return "Hydro Source"
    elseif ends_with(lo, ".asm") then
        return "Kyogre Assembly"
    elseif ends_with(lo, ".toml") then
        return "TOML Config"
    elseif ends_with(lo, ".uiml") then
        return "UIML Layout"
    elseif ends_with(lo, ".css") then
        return "Stylesheet"
    elseif ends_with(lo, ".md") then
        return "Markdown"
    elseif ends_with(lo, ".gvec") or ends_with(lo, ".gvecb") then
        return "GVEC Graphic"
    elseif is_image_file(name) then
        return "Image"
    elseif ends_with(lo, ".txt") then
        return "Plain Text"
    elseif ends_with(lo, ".grd") or ends_with(lo, ".gvp") or ends_with(lo, ".gfnt") then
        return "Archive"
    end
    return "File"
end

-- Compare two entries (directories always grouped first)
local function entry_before(a, b)
    if a.is_dir and not b.is_dir then
        return true
    end
    if b.is_dir and not a.is_dir then
        return false
    end

    local cmp = 0
    if sort_by == "size" then
        local sa = a.size or 0
        local sb = b.size or 0
        if sa < sb then
            cmp = -1
        elseif sa > sb then
            cmp = 1
        end
    elseif sort_by == "type" then
        local ta = string.lower(entry_kind(a))
        local tb = string.lower(entry_kind(b))
        if ta < tb then
            cmp = -1
        elseif ta > tb then
            cmp = 1
        end
    end

    if cmp == 0 then
        local na = string.lower(a.name or "")
        local nb = string.lower(b.name or "")
        if na < nb then
            cmp = -1
        elseif na > nb then
            cmp = 1
        end
    end

    if sort_asc then
        return cmp < 0
    end
    return cmp > 0
end

local function sort_entries(list)
    local n = #list
    for i = 2, n do
        local key = list[i]
        local j = i - 1
        while j >= 1 and entry_before(key, list[j]) do
            list[j + 1] = list[j]
            j = j - 1
        end
        list[j + 1] = key
    end
end

local function filter_and_sort(raw, query, path, force_include_name)
    local out = {}
    if raw == nil then
        return out
    end
    local q = string.lower(trim(query or ""))
    for i = 1, #raw do
        local ent = raw[i]
        local name = ent.name or ""
        local hidden = (string.len(name) > 0 and string.sub(name, 1, 1) == ".")
        local allow_hidden = show_hidden or (path == "/.trash") or (force_include_name ~= nil and name == force_include_name)
        if (not hidden) or allow_hidden then
            if q == "" or string.find(string.lower(name), q) ~= nil then
                table.insert(out, ent)
            end
        end
    end
    sort_entries(out)
    return out
end

local function parse_index_from_id(node_id, prefix)
    if type(node_id) ~= "string" then
        return 0
    end
    local plen = string.len(prefix)
    if string.len(node_id) <= plen then
        return 0
    end
    if string.sub(node_id, 1, plen) ~= prefix then
        return 0
    end
    local idx = tonumber(string.sub(node_id, plen + 1, string.len(node_id)))
    if idx == nil or idx < 1 then
        return 0
    end
    return idx
end

local function view_mode_to_index(mode)
    if mode == "list" then
        return 1
    elseif mode == "miller" then
        return 2
    end
    return 0
end

local function unique_dest_name(dir_path, desired_name)
    local raw = ui_list_dir(dir_path)
    if raw == nil then
        return desired_name
    end
    local existing = {}
    for i = 1, #raw do
        existing[raw[i].name] = true
    end
    if not existing[desired_name] then
        return desired_name
    end
    local stem, ext = split_ext(desired_name)
    local n = 2
    local candidate = stem .. " (" .. tostring(n) .. ")" .. ext
    while existing[candidate] do
        n = n + 1
        candidate = stem .. " (" .. tostring(n) .. ")" .. ext
    end
    return candidate
end

-- ============================================================================
-- Storage Usage, Chrome, LocationBar, Tabs & Status Bar Updaters
-- ============================================================================

local function refresh_volume_info()
    local total_bytes = 0
    local visited = 0
    local max_dirs = 32
    local queue = { { path = "/", depth = 0 } }
    local head = 1

    while head <= #queue and visited < max_dirs do
        local cur = queue[head]
        head = head + 1
        visited = visited + 1

        local entries = ui_list_dir(cur.path)
        if entries ~= nil then
            for i = 1, #entries do
                local ent = entries[i]
                if ent.is_dir then
                    if cur.depth < 3 and #queue < max_dirs then
                        table.insert(queue, {
                            path = join_path(cur.path, ent.name),
                            depth = cur.depth + 1,
                        })
                    end
                else
                    total_bytes = total_bytes + (ent.size or 0)
                end
            end
        end
    end

    if total_bytes == 0 then
        local info = fs_volume_info()
        if info ~= nil and info.used_bytes ~= nil then
            total_bytes = info.used_bytes
        end
    end

    local permille = math.floor((total_bytes * 1000) / VOLUME_CAPACITY_BYTES)
    if total_bytes > 0 and permille < 10 then
        permille = 10
    end
    if permille > 1000 then
        permille = 1000
    end

    ui_set_value("disk-usage-bar", permille)
    ui_set_text("disk-usage-label", format_size(total_bytes) .. " / 16 MiB used")
end

local function update_nav_buttons()
    local tab = active_tab()
    ui_set_disabled("btn-back", tab.hist_idx <= 1)
    ui_set_disabled("btn-forward", tab.hist_idx >= #tab.history)
end

local function update_view_switcher()
    ui_set_value("view-switcher", view_mode_to_index(active_tab().view_mode))
end

local function update_sort_headers()
    local arrow = " ↑"
    if not sort_asc then
        arrow = " ↓"
    end
    if sort_by == "name" then
        ui_set_text("col-sort-name", "Name" .. arrow)
        ui_set_text("col-sort-size", "Size")
        ui_set_text("col-sort-type", "Type")
    elseif sort_by == "size" then
        ui_set_text("col-sort-name", "Name")
        ui_set_text("col-sort-size", "Size" .. arrow)
        ui_set_text("col-sort-type", "Type")
    else
        ui_set_text("col-sort-name", "Name")
        ui_set_text("col-sort-size", "Size")
        ui_set_text("col-sort-type", "Type" .. arrow)
    end
end

local function update_places_highlight(path)
    ui_set_checked("place-home", path == "/home")
    ui_set_checked("place-apps", path == "/apps")
    ui_set_checked("place-settings", path == "/settings")
    ui_set_checked("place-trash", path == "/.trash")
    ui_set_checked("place-root", path == "/")
end

local function rebuild_breadcrumbs()
    local tab = active_tab()
    local segs = split_segments(tab.path)
    crumb_paths = {}
    ui_clear("crumb-list")

    -- Root crumb: "Groudon HD"
    crumb_paths[1] = "/"
    local root_cls = "flat crumb-btn"
    if #segs == 0 then
        root_cls = "flat crumb-btn crumb-current"
    end
    ui_add("crumb-list", {
        tag = "button",
        id = "crumb-1",
        class = root_cls,
        text = "Groudon HD",
        on_click = "on_crumb_click",
    })

    local built = ""
    for i = 1, #segs do
        local seg = segs[i]
        built = built .. "/" .. seg
        local cidx = i + 1
        crumb_paths[cidx] = built

        ui_add("crumb-list", {
            tag = "label",
            class = "crumb-sep",
            text = "›",
        })

        local label_txt = seg
        if built == "/.trash" then
            label_txt = "Trash"
        end
        local cls = "flat crumb-btn"
        if i == #segs then
            cls = "flat crumb-btn crumb-current"
        end
        ui_add("crumb-list", {
            tag = "button",
            id = "crumb-" .. tostring(cidx),
            class = cls,
            text = label_txt,
            on_click = "on_crumb_click",
        })
    end
end

local function set_location_mode(mode, focus_input)
    location_mode = mode
    if mode == "edit" then
        path_edit_text = active_tab().path
        ui_set_value("path-input", path_edit_text)
        ui_add_class("breadcrumb-bar", "hidden")
        ui_add_class("search-input", "hidden")
        ui_remove_class("path-input", "hidden")
        ui_remove_class("btn-search", "tool-active")
        if focus_input ~= false then
            ui_focus("path-input")
        end
    elseif mode == "search" then
        ui_set_value("search-input", active_tab().search)
        ui_add_class("breadcrumb-bar", "hidden")
        ui_add_class("path-input", "hidden")
        ui_remove_class("search-input", "hidden")
        ui_add_class("btn-search", "tool-active")
        if focus_input ~= false then
            ui_focus("search-input")
        end
    else
        location_mode = "crumbs"
        ui_add_class("path-input", "hidden")
        ui_add_class("search-input", "hidden")
        ui_remove_class("breadcrumb-bar", "hidden")
        ui_remove_class("btn-search", "tool-active")
        rebuild_breadcrumbs()
        if focus_input == false then
            ui_focus(nil)
        end
    end
end

local function rebuild_tabs()
    ui_clear("tab-list")
    if #tabs <= 1 then
        ui_add_class("tab-bar", "hidden")
        return
    end
    ui_remove_class("tab-bar", "hidden")
    for i = 1, #tabs do
        local t = tabs[i]
        local is_act = (i == active_tab_idx)
        local item_cls = "tab-item"
        local lbl_cls = "tab-title"
        if is_act then
            item_cls = "tab-item tab-active"
            lbl_cls = "tab-title tab-title-active"
        end
        local tid = ui_add("tab-list", {
            tag = "box",
            id = "tab-" .. tostring(i),
            class = item_cls,
            on_click = "on_tab_click",
        })
        if tid ~= nil then
            ui_add(tid, {
                tag = "label",
                class = lbl_cls,
                text = folder_display_name(t.path),
            })
            ui_add(tid, {
                tag = "button",
                id = "tab-close-" .. tostring(i),
                class = "flat tab-close-btn",
                icon = "window-close-symbolic",
                tooltip = "Close Tab",
                on_click = "on_tab_close",
            })
        end
    end
end

local function update_status_bar()
    local tab = active_tab()
    local total = #visible_entries
    local noun = " items"
    if total == 1 then
        noun = " item"
    end
    local left = tostring(total) .. noun
    if tab.search ~= "" then
        left = left .. " matching \"" .. tab.search .. "\""
    end
    if tab.selected_idx >= 1 and tab.selected_idx <= total then
        local ent = visible_entries[tab.selected_idx]
        if ent.is_dir then
            left = left .. "  •  " .. ent.name .. " (Folder)"
        else
            left = left .. "  •  " .. ent.name .. " (" .. format_size(ent.size or 0) .. ")"
        end
    end
    ui_set_text("status-bar-text", left)
    ui_set_text("status-bar-right", tab.path)
end

-- ============================================================================
-- Dynamic View Renderers (Icon Grid, List View, 3-Column Miller View)
-- ============================================================================

local function render_miller_parent_column()
    local tab = active_tab()
    ui_clear("miller-parent-list")
    miller_parent_entries = {}
    miller_parent_dir_path = ""

    if tab.path == "/" then
        ui_add_class("miller-parent-col", "hidden")
        return
    end

    ui_remove_class("miller-parent-col", "hidden")
    local pdir = parent_path(tab.path)
    local cur_leaf = leaf_segment(tab.path)
    miller_parent_dir_path = pdir
    ui_set_text("miller-parent-title", folder_display_name(pdir))

    local raw = ui_list_dir(pdir)
    local entries = filter_and_sort(raw, "", pdir, cur_leaf)
    miller_parent_entries = entries

    for i = 1, #entries do
        local pe = entries[i]
        local row_nid = ui_add("miller-parent-list", {
            tag = "box",
            id = "mparent-" .. tostring(i),
            checked = (pe.name == cur_leaf),
            on_click = "on_miller_parent_click",
            on_double_click = "on_miller_parent_dblclick",
        })
        if row_nid ~= nil then
            ui_add(row_nid, {
                tag = "icon",
                icon = entry_icon(pe),
                size = 18,
            })
            ui_add(row_nid, {
                tag = "label",
                class = "miller-row-name",
                text = pe.name,
            })
            if pe.is_dir then
                ui_add(row_nid, {
                    tag = "icon",
                    icon = "pan-end-symbolic",
                    size = 12,
                })
            end
        end
    end
end

local function update_miller_right_pane()
    local tab = active_tab()
    local sel = tab.selected_idx
    ui_clear("miller-right-list")
    ui_scroll_to("miller-right-scroll", 0)
    miller_right_entries = {}
    miller_right_dir_path = ""

    if sel < 1 or sel > #visible_entries then
        ui_set_text("miller-right-title", "Inspector")
        ui_add_class("miller-inspector", "hidden")
        ui_add_class("miller-right-list", "hidden")
        ui_remove_class("miller-right-empty", "hidden")
        ui_set_text("miller-right-empty-lbl", "Select an item to preview")
        return
    end

    local ent = visible_entries[sel]
    local full_path = join_path(tab.path, ent.name)

    if ent.is_dir then
        ui_set_text("miller-right-title", ent.name)
        ui_add_class("miller-inspector", "hidden")
        local sub_raw = ui_list_dir(full_path)
        local sub = filter_and_sort(sub_raw, "", full_path)
        miller_right_entries = sub
        miller_right_dir_path = full_path

        if #sub == 0 then
            ui_add_class("miller-right-list", "hidden")
            ui_remove_class("miller-right-empty", "hidden")
            ui_set_text("miller-right-empty-lbl", "Folder is empty")
            return
        end

        ui_add_class("miller-right-empty", "hidden")
        ui_remove_class("miller-right-list", "hidden")
        for i = 1, #sub do
            local ce = sub[i]
            local row_nid = ui_add("miller-right-list", {
                tag = "box",
                id = "mchild-" .. tostring(i),
                on_click = "on_miller_right_click",
                on_double_click = "on_miller_right_dblclick",
            })
            if row_nid ~= nil then
                ui_add(row_nid, {
                    tag = "icon",
                    icon = entry_icon(ce),
                    size = 18,
                })
                ui_add(row_nid, {
                    tag = "label",
                    class = "miller-row-name",
                    text = ce.name,
                })
                if ce.is_dir then
                    ui_add(row_nid, {
                        tag = "icon",
                        icon = "pan-end-symbolic",
                        size = 12,
                    })
                end
            end
        end
    else
        -- File / .app 64pt Preview & Metadata Inspector
        local kind = entry_kind(ent)
        local lo = string.lower(ent.name)
        ui_set_text("miller-right-title", "Preview & Info")
        ui_add_class("miller-right-list", "hidden")
        ui_add_class("miller-right-empty", "hidden")
        ui_remove_class("miller-inspector", "hidden")

        -- Attempt live GVEC / PNG / GRD1 .app icon.gvec preview via ui_load_media
        local media_res = nil
        if is_previewable_media(ent) and type(ui_load_media) == "function" then
            media_res = ui_load_media("inspector-media", full_path)
        end

        if media_res ~= nil and media_res.ok then
            ui_remove_class("inspector-media", "hidden")
            ui_add_class("insp-icon", "hidden")
        else
            ui_add_class("inspector-media", "hidden")
            ui_remove_class("insp-icon", "hidden")
            ui_set_icon("insp-icon", entry_icon(ent))
        end

        ui_set_text("insp-name", ent.name)
        ui_set_text("insp-kind", kind)
        ui_set_text("insp-size", format_exact_bytes(ent.size or 0))
        ui_set_text("insp-path", full_path)

        if ent.is_app or ends_with(lo, ".app") then
            ui_set_text("insp-type-detail", "Isolated GRD1 App Bundle")
            ui_set_text("btn-insp-open", "Launch")
            ui_add_class("btn-insp-code", "hidden")
        elseif media_res ~= nil and media_res.ok and media_res.kind == "png" and media_res.width and media_res.height then
            ui_set_text("insp-type-detail", "PNG (" .. tostring(media_res.width) .. " × " .. tostring(media_res.height) .. ")")
            ui_set_text("btn-insp-open", "Open")
            ui_add_class("btn-insp-code", "hidden")
        elseif media_res ~= nil and media_res.ok and media_res.kind == "gvec" and media_res.width and media_res.height then
            ui_set_text("insp-type-detail", "GVEC v1 (" .. tostring(media_res.width) .. " × " .. tostring(media_res.height) .. ")")
            ui_set_text("btn-insp-open", "Open")
            if is_text_or_code_file(ent.name) then
                ui_remove_class("btn-insp-code", "hidden")
            else
                ui_add_class("btn-insp-code", "hidden")
            end
        elseif is_text_or_code_file(ent.name) then
            ui_set_text("insp-type-detail", kind .. " (UTF-8)")
            ui_set_text("btn-insp-open", "Open")
            ui_remove_class("btn-insp-code", "hidden")
        else
            ui_set_text("insp-type-detail", kind)
            ui_set_text("btn-insp-open", "Open")
            ui_add_class("btn-insp-code", "hidden")
        end

        if tab.path == "/.trash" then
            ui_set_text("btn-insp-delete", "Delete")
            ui_set_icon("btn-insp-delete", "edit-delete-symbolic")
        else
            ui_set_text("btn-insp-delete", "Trash")
            ui_set_icon("btn-insp-delete", "user-trash-symbolic")
        end
    end
end

local function empty_copy_for_tab(tab)
    if tab.search ~= "" then
        return "No Matching Files", "No items match \"" .. tab.search .. "\"."
    elseif tab.path == "/.trash" then
        return "Trash is Empty", "Files moved to Trash will appear here."
    end
    return "This Folder is Empty", "Right-click or press Ctrl+Shift+N to create a folder."
end

local function render_active_view()
    local tab = active_tab()
    local mode = tab.view_mode
    local count = #visible_entries

    -- Keep inactive views empty so Milotic's node arena stays lean for large directories
    ui_clear("icon-grid")
    ui_clear("file-list")
    ui_clear("miller-parent-list")
    ui_clear("miller-left-list")
    ui_clear("miller-right-list")
    grid_label_nids = {}

    if mode == "grid" then
        ui_set_active("view-stack", "view-grid-pane")
        if count == 0 then
            ui_remove_class("grid-empty", "hidden")
            local etitle, esub = empty_copy_for_tab(tab)
            ui_set_text("grid-empty-title", etitle)
            ui_set_text("grid-empty-sub", esub)
        else
            ui_add_class("grid-empty", "hidden")
            for i = 1, count do
                local ent = visible_entries[i]
                local is_sel = (i == tab.selected_idx)
                local tile_cls = "grid-item"
                local lbl_cls = "grid-label"
                if is_sel then
                    tile_cls = "grid-item grid-item-selected"
                    lbl_cls = "grid-label grid-label-selected"
                end
                local tile_nid = ui_add("icon-grid", {
                    tag = "box",
                    id = "gitem-" .. tostring(i),
                    class = tile_cls,
                    tooltip = ent.name,
                    on_click = "on_grid_click",
                    on_double_click = "on_item_dblclick",
                    on_context_menu = "on_item_context",
                })
                if tile_nid ~= nil then
                    ui_add(tile_nid, {
                        tag = "icon",
                        icon = entry_icon(ent),
                        size = 48,
                    })
                    local lbl_nid = ui_add(tile_nid, {
                        tag = "label",
                        class = lbl_cls,
                        text = ent.name,
                    })
                    grid_label_nids[i] = lbl_nid
                end
            end
        end

    elseif mode == "list" then
        ui_set_active("view-stack", "view-list-pane")
        update_sort_headers()
        if count == 0 then
            ui_remove_class("list-empty", "hidden")
            local etitle, esub = empty_copy_for_tab(tab)
            ui_set_text("list-empty-title", etitle)
            ui_set_text("list-empty-sub", esub)
        else
            ui_add_class("list-empty", "hidden")
            for i = 1, count do
                local ent = visible_entries[i]
                local size_str = "—"
                if not ent.is_dir then
                    size_str = format_size(ent.size or 0)
                end
                local row_nid = ui_add("file-list", {
                    tag = "box",
                    id = "litem-" .. tostring(i),
                    class = "file-row",
                    checked = (i == tab.selected_idx),
                    on_click = "on_list_click",
                    on_double_click = "on_item_dblclick",
                    on_context_menu = "on_item_context",
                })
                if row_nid ~= nil then
                    ui_add(row_nid, {
                        tag = "icon",
                        icon = entry_icon(ent),
                        size = 20,
                    })
                    ui_add(row_nid, {
                        tag = "label",
                        class = "list-row-name",
                        text = ent.name,
                    })
                    ui_add(row_nid, {
                        tag = "label",
                        class = "caption list-row-size",
                        text = size_str,
                    })
                    ui_add(row_nid, {
                        tag = "label",
                        class = "caption list-row-type",
                        text = entry_kind(ent),
                    })
                end
            end
        end

    else
        -- 3-Column Miller View (Parent | Current | Child Folder or 64pt Inspector)
        ui_set_active("view-stack", "view-miller-pane")
        render_miller_parent_column()
        ui_set_text("miller-current-title", folder_display_name(tab.path))
        if count == 0 then
            ui_remove_class("miller-empty", "hidden")
            if tab.search ~= "" then
                ui_set_text("miller-empty-title", "No matches")
            elseif tab.path == "/.trash" then
                ui_set_text("miller-empty-title", "Trash is empty")
            else
                ui_set_text("miller-empty-title", "Empty folder")
            end
        else
            ui_add_class("miller-empty", "hidden")
            for i = 1, count do
                local ent = visible_entries[i]
                local row_nid = ui_add("miller-left-list", {
                    tag = "box",
                    id = "mitem-" .. tostring(i),
                    checked = (i == tab.selected_idx),
                    on_click = "on_miller_left_click",
                    on_double_click = "on_item_dblclick",
                    on_context_menu = "on_item_context",
                })
                if row_nid ~= nil then
                    ui_add(row_nid, {
                        tag = "icon",
                        icon = entry_icon(ent),
                        size = 18,
                    })
                    ui_add(row_nid, {
                        tag = "label",
                        class = "miller-row-name",
                        text = ent.name,
                    })
                    if ent.is_dir then
                        ui_add(row_nid, {
                            tag = "icon",
                            icon = "pan-end-symbolic",
                            size = 12,
                        })
                    end
                end
            end
        end
        update_miller_right_pane()
    end

    update_status_bar()
end

local function select_item(new_idx)
    local tab = active_tab()
    local prev = tab.selected_idx
    if new_idx < 0 or new_idx > #visible_entries then
        new_idx = 0
    end
    tab.selected_idx = new_idx

    if tab.view_mode == "grid" then
        if prev >= 1 and prev <= #visible_entries then
            ui_remove_class("gitem-" .. tostring(prev), "grid-item-selected")
            if grid_label_nids[prev] ~= nil then
                ui_remove_class(grid_label_nids[prev], "grid-label-selected")
            end
        end
        if new_idx >= 1 and new_idx <= #visible_entries then
            ui_add_class("gitem-" .. tostring(new_idx), "grid-item-selected")
            if grid_label_nids[new_idx] ~= nil then
                ui_add_class(grid_label_nids[new_idx], "grid-label-selected")
            end
        end
    elseif tab.view_mode == "list" then
        if prev >= 1 and prev <= #visible_entries and prev ~= new_idx then
            ui_set_checked("litem-" .. tostring(prev), false)
        end
        if new_idx >= 1 and new_idx <= #visible_entries then
            ui_set_checked("litem-" .. tostring(new_idx), true)
        end
    elseif tab.view_mode == "miller" then
        if prev >= 1 and prev <= #visible_entries and prev ~= new_idx then
            ui_set_checked("mitem-" .. tostring(prev), false)
        end
        if new_idx >= 1 and new_idx <= #visible_entries then
            ui_set_checked("mitem-" .. tostring(new_idx), true)
        end
        update_miller_right_pane()
    end

    update_status_bar()
end

-- ============================================================================
-- Directory Navigation & Tab Management
-- ============================================================================

local function load_directory(path, push_history, select_name)
    local tab = active_tab()
    local prev_path = tab.path
    local target = normalize_path(path)
    tab.path = target
    tab.selected_idx = 0

    if target ~= prev_path then
        tab.search = ""
        ui_set_value("search-input", "")
    end

    if push_history then
        while #tab.history > tab.hist_idx do
            table.remove(tab.history)
        end
        if tab.history[tab.hist_idx] ~= target then
            table.insert(tab.history, target)
            tab.hist_idx = #tab.history
        end
    end

    if tab.search ~= "" then
        set_location_mode("search", false)
    elseif location_mode ~= "crumbs" then
        set_location_mode("crumbs", false)
    else
        rebuild_breadcrumbs()
    end

    ui_set_text("files-window", folder_display_name(target) .. " — Files")
    update_nav_buttons()
    update_view_switcher()
    update_places_highlight(target)
    rebuild_tabs()

    ui_scroll_to("grid-scroll", 0)
    ui_scroll_to("list-scroll", 0)
    ui_scroll_to("miller-parent-scroll", 0)
    ui_scroll_to("miller-left-scroll", 0)
    ui_scroll_to("miller-right-scroll", 0)

    local raw = ui_list_dir(target)
    visible_entries = filter_and_sort(raw, tab.search, target)
    if select_name ~= nil then
        for i = 1, #visible_entries do
            if visible_entries[i].name == select_name then
                tab.selected_idx = i
                break
            end
        end
    end
    render_active_view()
end

local function create_tab(start_path)
    if #tabs >= MAX_TABS then
        ui_show_toast("Maximum of " .. tostring(MAX_TABS) .. " tabs open")
        return
    end
    local cur = active_tab()
    local target = normalize_path(start_path or cur.path)
    table.insert(tabs, {
        path = target,
        history = { target },
        hist_idx = 1,
        view_mode = cur.view_mode,
        selected_idx = 0,
        search = "",
    })
    active_tab_idx = #tabs
    ui_set_value("search-input", "")
    set_location_mode("crumbs", false)
    load_directory(target, false)
end

local function switch_to_tab(idx)
    if idx < 1 or idx > #tabs then
        return
    end
    active_tab_idx = idx
    local tab = active_tab()
    ui_set_value("search-input", tab.search)
    if tab.search ~= "" then
        set_location_mode("search", false)
    else
        set_location_mode("crumbs", false)
    end
    load_directory(tab.path, false)
end

local function close_tab(idx)
    if #tabs <= 1 then
        return
    end
    if idx < 1 or idx > #tabs then
        return
    end
    table.remove(tabs, idx)
    if active_tab_idx > #tabs then
        active_tab_idx = #tabs
    elseif idx < active_tab_idx then
        active_tab_idx = active_tab_idx - 1
    end
    switch_to_tab(active_tab_idx)
end

-- ============================================================================
-- File Actions, Inline Prompts, Trash Workflow & Context Menus
-- ============================================================================

local function open_entry(ent, base_dir)
    if ent == nil then
        return
    end
    local dir = base_dir or active_tab().path
    local full_path = join_path(dir, ent.name)
    local lo = string.lower(ent.name)

    if ent.is_dir then
        load_directory(full_path, true)
    elseif ent.is_app or ends_with(lo, ".app") then
        ui_launch_app(full_path)
        ui_show_toast("Launching " .. ent.name)
    elseif is_text_or_code_file(ent.name) then
        ui_launch_app("/apps/Code.app")
        ui_show_toast("Opening " .. ent.name .. " in Code")
    elseif is_image_file(ent.name) then
        ui_launch_app("/apps/ImageViewer.app")
        ui_show_toast("Opening " .. ent.name .. " in Image Viewer")
    else
        ui_show_toast(ent.name .. " (" .. format_size(ent.size or 0) .. ")")
    end
end

local function open_prompt(mode, label, initial, btn_text, icon_name)
    prompt_mode = mode
    prompt_text = initial or ""
    ui_set_icon("prompt-icon", icon_name)
    ui_set_text("prompt-label", label)
    ui_set_text("btn-prompt-ok", btn_text)
    ui_set_value("prompt-input", prompt_text)
    ui_remove_class("prompt-bar", "hidden")
    ui_focus("prompt-input")
end

local function close_prompt()
    prompt_mode = nil
    prompt_text = ""
    prompt_target_path = ""
    prompt_target_name = ""
    ui_add_class("prompt-bar", "hidden")
    ui_focus(nil)
end

local function start_new_folder()
    open_prompt("mkdir", "New Folder:", "Untitled Folder", "Create", "folder-new-symbolic")
end

local function start_rename_selected()
    local tab = active_tab()
    local ent = visible_entries[tab.selected_idx]
    if ent == nil then
        ui_show_toast("Select an item to rename")
        return
    end
    prompt_target_name = ent.name
    prompt_target_path = join_path(tab.path, ent.name)
    open_prompt("rename", "Rename:", ent.name, "Rename", "document-edit-symbolic")
end

local function duplicate_selected()
    local tab = active_tab()
    local ent = visible_entries[tab.selected_idx]
    if ent == nil then
        return
    end
    if ent.is_dir then
        ui_show_toast("Duplicate is available for files")
        return
    end
    local stem, ext = split_ext(ent.name)
    local existing = {}
    for i = 1, #visible_entries do
        existing[visible_entries[i].name] = true
    end
    local candidate = stem .. " (copy)" .. ext
    local n = 2
    while existing[candidate] do
        candidate = stem .. " (copy " .. tostring(n) .. ")" .. ext
        n = n + 1
    end
    local src_path = join_path(tab.path, ent.name)
    local dst_path = join_path(tab.path, candidate)
    local ok = fs_copy(src_path, dst_path)
    if ok then
        load_directory(tab.path, false, candidate)
        refresh_volume_info()
        ui_show_toast("Duplicated as " .. candidate)
    else
        ui_show_toast("Could not duplicate " .. ent.name)
    end
end

local function ensure_dir_exists(dir_path)
    local entries = ui_list_dir(dir_path)
    if entries ~= nil then
        return true
    end
    return fs_mkdir(dir_path)
end

local function request_delete_selected(force_permanent)
    local tab = active_tab()
    local ent = visible_entries[tab.selected_idx]
    if ent == nil then
        return
    end
    pending_delete_name = ent.name
    pending_delete_path = join_path(tab.path, ent.name)

    -- Regular files outside /.trash can be safely moved to /.trash via atomic copy + delete
    local can_trash = (not force_permanent) and (not ent.is_dir) and (tab.path ~= "/.trash")
    if can_trash then
        pending_delete_mode = "trash"
        ui_show_dialog({
            title = "Move \"" .. ent.name .. "\" to Trash?",
            body = "You can restore \"" .. ent.name .. "\" later from Trash, or permanently delete it there.",
            icon = "user-trash-symbolic",
            cancel_label = "Cancel",
            confirm_label = "Move to Trash",
            destructive = false,
            on_confirm = "on_confirm_delete",
        })
        return
    end

    pending_delete_mode = "permanent"
    local body = "This will permanently remove \"" .. ent.name .. "\" from Groudon HD. This action cannot be undone."
    if ent.is_dir then
        body = "Folders are removed permanently and cannot be moved to Trash. Permanently delete \"" .. ent.name .. "\"?"
    end
    ui_show_dialog({
        title = "Delete \"" .. ent.name .. "\"?",
        body = body,
        icon = "dialog-warning-symbolic",
        cancel_label = "Cancel",
        confirm_label = "Delete",
        destructive = true,
        on_confirm = "on_confirm_delete",
    })
end

local function restore_from_trash_selected()
    local tab = active_tab()
    local ent = visible_entries[tab.selected_idx]
    if ent == nil or ent.is_dir or tab.path ~= "/.trash" then
        return
    end
    local restore_dir = "/home"
    if not ensure_dir_exists(restore_dir) then
        restore_dir = "/"
    end
    local src_path = join_path("/.trash", ent.name)
    local dst_name = unique_dest_name(restore_dir, ent.name)
    local dst_path = join_path(restore_dir, dst_name)
    local ok_cp = fs_copy(src_path, dst_path)
    if ok_cp then
        local ok_del = fs_delete(src_path)
        if ok_del then
            load_directory("/.trash", false)
            refresh_volume_info()
            ui_show_toast("Restored \"" .. dst_name .. "\" to " .. restore_dir)
            return
        else
            fs_delete(dst_path)
        end
    end
    ui_show_toast("Could not restore \"" .. ent.name .. "\"")
end

local function show_properties_selected()
    local tab = active_tab()
    local ent = visible_entries[tab.selected_idx]
    if ent == nil then
        return
    end
    local full_path = join_path(tab.path, ent.name)
    local kind = entry_kind(ent)
    local body = "Path: " .. full_path .. " | Type: " .. kind
    if ent.is_dir then
        local sub = ui_list_dir(full_path)
        local cnt = 0
        if sub ~= nil then
            cnt = #sub
        end
        body = body .. " | Contents: " .. tostring(cnt) .. " items"
    else
        body = body .. " | Size: " .. format_exact_bytes(ent.size or 0)
        if ent.is_app or ends_with(string.lower(ent.name), ".app") then
            body = body .. " | Isolated GRD1 application bundle"
        end
    end
    ui_show_dialog({
        title = ent.name,
        body = body,
        icon = "dialog-information-symbolic",
        cancel_label = "Close",
        confirm_label = "OK",
        destructive = false,
        on_confirm = "on_props_close",
    })
end

local function copy_path_selected()
    local tab = active_tab()
    local ent = visible_entries[tab.selected_idx]
    if ent == nil then
        return
    end
    local full_path = join_path(tab.path, ent.name)
    ui_clipboard_copy(full_path)
    ui_show_toast("Copied path: " .. full_path)
end

local function set_sort(col)
    if sort_by == col then
        sort_asc = not sort_asc
    else
        sort_by = col
        sort_asc = true
    end
    local tab = active_tab()
    local raw = ui_list_dir(tab.path)
    visible_entries = filter_and_sort(raw, tab.search, tab.path)
    tab.selected_idx = 0
    render_active_view()
end

local function set_view_mode(mode)
    local tab = active_tab()
    if tab.view_mode ~= mode then
        tab.view_mode = mode
        update_view_switcher()
        render_active_view()
    end
end

local function toggle_hidden_files()
    show_hidden = not show_hidden
    load_directory(active_tab().path, false)
    if show_hidden then
        ui_show_toast("Showing hidden files")
    else
        ui_show_toast("Hiding hidden files")
    end
end

local function open_terminal_here()
    ui_launch_app("/apps/Terminal.app")
    ui_show_toast("Opening Terminal in " .. active_tab().path)
end

-- ============================================================================
-- Global UI Event Callbacks (wired from view.uiml & dynamic ui_add nodes)
-- ============================================================================

function on_nav_back()
    local tab = active_tab()
    if tab.hist_idx > 1 then
        tab.hist_idx = tab.hist_idx - 1
        load_directory(tab.history[tab.hist_idx], false)
    end
end

function on_nav_forward()
    local tab = active_tab()
    if tab.hist_idx < #tab.history then
        tab.hist_idx = tab.hist_idx + 1
        load_directory(tab.history[tab.hist_idx], false)
    end
end

function on_nav_up()
    local tab = active_tab()
    local p = parent_path(tab.path)
    if p ~= tab.path then
        load_directory(p, true)
    end
end

function on_view_mode(idx)
    if idx == 1 then
        set_view_mode("list")
    elseif idx == 2 then
        set_view_mode("miller")
    else
        set_view_mode("grid")
    end
end

function on_crumb_click(node_id)
    local idx = parse_index_from_id(node_id, "crumb-")
    local target = crumb_paths[idx]
    if target ~= nil then
        load_directory(target, true)
    end
end

function on_open_path_edit()
    if location_mode ~= "edit" then
        set_location_mode("edit", true)
    end
end

function on_toggle_path_edit()
    if location_mode == "edit" then
        set_location_mode("crumbs", false)
    else
        set_location_mode("edit", true)
    end
end

function on_path_input(text)
    path_edit_text = text or ""
end

function on_path_submit(text)
    local target = normalize_path(text or path_edit_text)
    set_location_mode("crumbs", false)
    load_directory(target, true)
end

function on_toggle_search()
    if location_mode == "search" then
        local tab = active_tab()
        local had_query = (tab.search ~= "")
        tab.search = ""
        ui_set_value("search-input", "")
        set_location_mode("crumbs", false)
        if had_query then
            load_directory(tab.path, false)
        end
    else
        set_location_mode("search", true)
    end
end

function on_search_input(text)
    local tab = active_tab()
    tab.search = text or ""
    tab.selected_idx = 0
    local raw = ui_list_dir(tab.path)
    visible_entries = filter_and_sort(raw, tab.search, tab.path)
    render_active_view()
end

function on_search_submit(text)
    on_search_input(text)
    if #visible_entries == 1 then
        select_item(1)
        open_entry(visible_entries[1])
    end
end

function on_open_app_menu()
    local hidden_lbl = "Show Hidden Files"
    if show_hidden then
        hidden_lbl = "Hide Hidden Files"
    end
    local name_lbl = "Sort by Name"
    local size_lbl = "Sort by Size"
    local type_lbl = "Sort by Type"
    if sort_by == "name" then
        name_lbl = "✓ Sort by Name"
    elseif sort_by == "size" then
        size_lbl = "✓ Sort by Size"
    else
        type_lbl = "✓ Sort by Type"
    end
    -- Passing x=9999 lets Milotic's menu_finish clamp cleanly to the right window edge at any width
    ui_show_menu(9999, 44, {
        { id = "new_folder", label = "New Folder…",        icon = "folder-new-symbolic",         accel = "Ctrl+Shift+N" },
        { id = "new_tab",    label = "New Tab",            icon = "tab-new-symbolic",            accel = "Ctrl+T" },
        { separator = true },
        { id = "hidden",     label = hidden_lbl,                                                 accel = "Ctrl+H" },
        { separator = true },
        { id = "sort_name",  label = name_lbl },
        { id = "sort_size",  label = size_lbl },
        { id = "sort_type",  label = type_lbl },
        { separator = true },
        { id = "refresh",    label = "Refresh",            icon = "view-refresh-symbolic",       accel = "F5" },
        { id = "terminal",   label = "Open Terminal Here", icon = "utilities-terminal-symbolic" },
    }, "on_app_menu_action")
end

function on_app_menu_action(action_id)
    if action_id == "new_folder" then
        start_new_folder()
    elseif action_id == "new_tab" then
        create_tab(active_tab().path)
    elseif action_id == "hidden" then
        toggle_hidden_files()
    elseif action_id == "sort_name" then
        set_sort("name")
    elseif action_id == "sort_size" then
        set_sort("size")
    elseif action_id == "sort_type" then
        set_sort("type")
    elseif action_id == "refresh" then
        load_directory(active_tab().path, false)
        refresh_volume_info()
        ui_show_toast("Refreshed " .. active_tab().path)
    elseif action_id == "terminal" then
        open_terminal_here()
    end
end

function on_new_tab()
    create_tab(active_tab().path)
end

function on_tab_click(node_id)
    local idx = parse_index_from_id(node_id, "tab-")
    if idx >= 1 and idx <= #tabs then
        switch_to_tab(idx)
    end
end

function on_tab_close(node_id)
    local idx = parse_index_from_id(node_id, "tab-close-")
    if idx >= 1 and idx <= #tabs then
        close_tab(idx)
    end
end

function on_prompt_input(text)
    prompt_text = text or ""
end

function on_prompt_cancel()
    close_prompt()
end

function on_prompt_confirm()
    local name = trim(prompt_text)
    if name == "" then
        ui_show_toast("Please enter a valid name")
        return
    end
    if string.find(name, "/") ~= nil or name == "." or name == ".." then
        ui_show_toast("Name cannot contain '/' or '..'")
        return
    end

    local tab = active_tab()
    local mode = prompt_mode
    local old_path = prompt_target_path
    local old_name = prompt_target_name
    close_prompt()

    if mode == "mkdir" then
        local dst = join_path(tab.path, name)
        local ok = fs_mkdir(dst)
        if ok then
            load_directory(tab.path, false, name)
            refresh_volume_info()
            ui_show_toast("Created folder \"" .. name .. "\"")
        else
            ui_show_toast("Could not create folder \"" .. name .. "\"")
        end
    elseif mode == "rename" then
        if name == old_name then
            return
        end
        local dst = join_path(tab.path, name)
        local ok = fs_rename(old_path, dst)
        if ok then
            load_directory(tab.path, false, name)
            refresh_volume_info()
            ui_show_toast("Renamed to \"" .. name .. "\"")
        else
            ui_show_toast("Could not rename \"" .. old_name .. "\"")
        end
    end
end

function on_prompt_submit(text)
    prompt_text = text or prompt_text
    on_prompt_confirm()
end

-- Sidebar navigation
function on_place_home()     load_directory("/home", true)     end
function on_place_apps()     load_directory("/apps", true)     end
function on_place_settings() load_directory("/settings", true) end
function on_place_trash()    load_directory("/.trash", true)   end
function on_place_root()     load_directory("/", true)         end

-- List column sorting
function on_sort_name() set_sort("name") end
function on_sort_size() set_sort("size") end
function on_sort_type() set_sort("type") end

-- Item click / double-click / context menu handlers
function on_grid_click(node_id)
    local idx = parse_index_from_id(node_id, "gitem-")
    if idx >= 1 then
        select_item(idx)
    end
end

function on_list_click(sel_idx, node_id)
    local idx = parse_index_from_id(node_id, "litem-")
    if idx < 1 and type(sel_idx) == "number" then
        idx = sel_idx + 1
    end
    if idx >= 1 then
        select_item(idx)
    end
end

function on_miller_parent_click(sel_idx, node_id)
    local idx = parse_index_from_id(node_id, "mparent-")
    if idx < 1 and type(sel_idx) == "number" then
        idx = sel_idx + 1
    end
    local pe = miller_parent_entries[idx]
    if pe == nil then
        return
    end
    if pe.is_dir then
        local target = join_path(miller_parent_dir_path, pe.name)
        if target ~= active_tab().path then
            load_directory(target, true)
        end
    else
        load_directory(miller_parent_dir_path, true, pe.name)
    end
end

function on_miller_parent_dblclick(node_id)
    local idx = parse_index_from_id(node_id, "mparent-")
    local pe = miller_parent_entries[idx]
    if pe ~= nil then
        open_entry(pe, miller_parent_dir_path)
    end
end

function on_miller_left_click(sel_idx, node_id)
    local idx = parse_index_from_id(node_id, "mitem-")
    if idx < 1 and type(sel_idx) == "number" then
        idx = sel_idx + 1
    end
    if idx >= 1 then
        select_item(idx)
    end
end

function on_miller_right_click(sel_idx, node_id)
    local idx = parse_index_from_id(node_id, "mchild-")
    if idx < 1 and type(sel_idx) == "number" then
        idx = sel_idx + 1
    end
    local ce = miller_right_entries[idx]
    if ce ~= nil then
        ui_set_text("status-bar-text", ce.name .. " (" .. entry_kind(ce) .. ")")
    end
end

function on_miller_right_dblclick(node_id)
    local idx = parse_index_from_id(node_id, "mchild-")
    local ce = miller_right_entries[idx]
    if ce ~= nil then
        open_entry(ce, miller_right_dir_path)
    end
end

function on_item_dblclick(node_id)
    local idx = parse_index_from_id(node_id, "gitem-")
    if idx < 1 then idx = parse_index_from_id(node_id, "litem-") end
    if idx < 1 then idx = parse_index_from_id(node_id, "mitem-") end
    if idx >= 1 and idx <= #visible_entries then
        select_item(idx)
        open_entry(visible_entries[idx])
    end
end

function on_item_context(node_id, x, y)
    local idx = parse_index_from_id(node_id, "gitem-")
    if idx < 1 then idx = parse_index_from_id(node_id, "litem-") end
    if idx < 1 then idx = parse_index_from_id(node_id, "mitem-") end
    if idx < 1 or idx > #visible_entries then
        return
    end
    select_item(idx)
    local tab = active_tab()
    local ent = visible_entries[idx]

    local open_lbl = "Open"
    if ent.is_app or ends_with(string.lower(ent.name), ".app") then
        open_lbl = "Launch Application"
    end

    local items = {
        { id = "open", label = open_lbl, icon = "document-open-symbolic", accel = "Enter" },
    }
    if ent.is_dir then
        table.insert(items, { id = "open_tab", label = "Open in New Tab", icon = "tab-new-symbolic" })
    end
    if tab.path == "/.trash" and not ent.is_dir then
        table.insert(items, { id = "restore", label = "Restore to Home", icon = "edit-undo-symbolic" })
    end
    table.insert(items, { id = "rename", label = "Rename…", icon = "document-edit-symbolic", accel = "F2" })
    if not ent.is_dir and tab.path ~= "/.trash" then
        table.insert(items, { id = "duplicate", label = "Duplicate", icon = "edit-copy-symbolic" })
    end
    table.insert(items, { id = "copy_path", label = "Copy Path", icon = "edit-copy-symbolic" })
    table.insert(items, { separator = true })
    table.insert(items, { id = "properties", label = "Properties…", icon = "document-properties-symbolic" })
    if (not ent.is_dir) and (tab.path ~= "/.trash") then
        table.insert(items, { id = "trash", label = "Move to Trash…", icon = "user-trash-symbolic", accel = "Del" })
        table.insert(items, { id = "delete_perm", label = "Delete Permanently…", icon = "edit-delete-symbolic", accel = "Shift+Del", destructive = true })
    else
        table.insert(items, { id = "delete_perm", label = "Delete…", icon = "edit-delete-symbolic", accel = "Del", destructive = true })
    end

    ui_show_menu(x or 260, y or 160, items, "on_item_menu_action")
end

function on_item_menu_action(action_id)
    local tab = active_tab()
    local ent = visible_entries[tab.selected_idx]
    if ent == nil then
        return
    end
    if action_id == "open" then
        open_entry(ent)
    elseif action_id == "open_tab" then
        create_tab(join_path(tab.path, ent.name))
    elseif action_id == "restore" then
        restore_from_trash_selected()
    elseif action_id == "rename" then
        start_rename_selected()
    elseif action_id == "duplicate" then
        duplicate_selected()
    elseif action_id == "copy_path" then
        copy_path_selected()
    elseif action_id == "properties" then
        show_properties_selected()
    elseif action_id == "trash" then
        request_delete_selected(false)
    elseif action_id == "delete_perm" then
        request_delete_selected(true)
    end
end

function on_bg_context_menu(node_id, x, y)
    local hidden_lbl = "Show Hidden Files"
    if show_hidden then
        hidden_lbl = "Hide Hidden Files"
    end
    ui_show_menu(x or 300, y or 180, {
        { id = "new_folder", label = "New Folder…",        icon = "folder-new-symbolic",         accel = "Ctrl+Shift+N" },
        { id = "new_tab",    label = "New Tab",            icon = "tab-new-symbolic",            accel = "Ctrl+T" },
        { separator = true },
        { id = "refresh",    label = "Refresh",            icon = "view-refresh-symbolic",       accel = "F5" },
        { id = "hidden",     label = hidden_lbl,                                                 accel = "Ctrl+H" },
        { id = "terminal",   label = "Open Terminal Here", icon = "utilities-terminal-symbolic" },
    }, "on_bg_menu_action")
end

function on_bg_menu_action(action_id)
    on_app_menu_action(action_id)
end

-- Miller Inspector quick action buttons
function on_insp_open()
    local ent = visible_entries[active_tab().selected_idx]
    if ent ~= nil then
        open_entry(ent)
    end
end

function on_insp_open_code()
    local ent = visible_entries[active_tab().selected_idx]
    if ent ~= nil then
        ui_launch_app("/apps/Code.app")
        ui_show_toast("Opening " .. ent.name .. " in Code")
    end
end

function on_insp_delete()
    request_delete_selected(false)
end

-- Modal Dialog confirmations
function on_confirm_delete()
    if pending_delete_path == "" then
        return
    end
    local path = pending_delete_path
    local name = pending_delete_name
    local mode = pending_delete_mode
    pending_delete_path = ""
    pending_delete_name = ""
    pending_delete_mode = "permanent"

    if mode == "trash" then
        if not ensure_dir_exists("/.trash") then
            ui_show_toast("Could not access Trash folder")
            return
        end
        local dst_name = unique_dest_name("/.trash", name)
        local dst_path = join_path("/.trash", dst_name)
        local ok_cp = fs_copy(path, dst_path)
        if ok_cp then
            local ok_del = fs_delete(path)
            if ok_del then
                load_directory(active_tab().path, false)
                refresh_volume_info()
                ui_show_toast("Moved \"" .. name .. "\" to Trash")
                return
            else
                fs_delete(dst_path)
            end
        end
        ui_show_toast("Could not move \"" .. name .. "\" to Trash")
        return
    end

    local ok = fs_delete(path)
    if ok then
        load_directory(active_tab().path, false)
        refresh_volume_info()
        ui_show_toast("Deleted \"" .. name .. "\"")
    else
        ui_show_toast("Could not delete \"" .. name .. "\"")
    end
end

function on_props_close()
    -- No-op: dialog already dismissed by Milotic
end

-- ============================================================================
-- Keyboard Shortcuts (EVENT_KEY_ACCEL -> on_key(key_name, mods))
-- Modifiers: SHIFT = 1, CTRL = 4, ALT = 8, SUPER = 16
-- ============================================================================

function on_key(key, mods)
    local shift = has_mod(mods, 1)
    local ctrl = has_mod(mods, 4)
    local alt = has_mod(mods, 8)

    if key == "escape" then
        if prompt_mode ~= nil then
            close_prompt()
            return
        end
        if location_mode == "edit" then
            set_location_mode("crumbs", false)
            return
        end
        local tab = active_tab()
        if location_mode == "search" or tab.search ~= "" then
            local had_query = (tab.search ~= "")
            tab.search = ""
            ui_set_value("search-input", "")
            set_location_mode("crumbs", false)
            if had_query then
                load_directory(tab.path, false)
            end
        end
        return
    end

    if alt then
        if key == "up" then
            on_nav_up()
        elseif key == "left" then
            on_nav_back()
        elseif key == "right" then
            on_nav_forward()
        end
        return
    end

    if ctrl then
        if key == "t" then
            create_tab(active_tab().path)
        elseif key == "w" then
            if #tabs > 1 then
                close_tab(active_tab_idx)
            end
        elseif key == "tab" then
            if #tabs > 1 then
                local nxt = (active_tab_idx % #tabs) + 1
                switch_to_tab(nxt)
            end
        elseif key == "l" then
            if location_mode == "edit" then
                set_location_mode("crumbs", false)
            else
                set_location_mode("edit", true)
            end
        elseif key == "f" then
            if location_mode == "search" and active_tab().search == "" then
                set_location_mode("crumbs", false)
            else
                set_location_mode("search", true)
            end
        elseif key == "h" then
            toggle_hidden_files()
        elseif key == "n" and shift then
            start_new_folder()
        elseif key == "1" then
            set_view_mode("grid")
        elseif key == "2" then
            set_view_mode("list")
        elseif key == "3" then
            set_view_mode("miller")
        end
        return
    end

    if key == "f5" then
        load_directory(active_tab().path, false)
        refresh_volume_info()
        ui_show_toast("Refreshed " .. active_tab().path)
    elseif key == "f2" then
        start_rename_selected()
    elseif key == "backspace" then
        on_nav_up()
    elseif key == "delete" then
        request_delete_selected(shift)
    elseif key == "enter" then
        local ent = visible_entries[active_tab().selected_idx]
        if ent ~= nil then
            open_entry(ent)
        end
    elseif key == "right" then
        local tab = active_tab()
        if #visible_entries > 0 then
            local nxt = tab.selected_idx + 1
            if nxt > #visible_entries then
                nxt = 1
            end
            select_item(nxt)
        end
    elseif key == "left" then
        local tab = active_tab()
        if #visible_entries > 0 then
            local prv = tab.selected_idx - 1
            if prv < 1 then
                prv = #visible_entries
            end
            select_item(prv)
        end
    elseif key == "down" then
        local tab = active_tab()
        if #visible_entries > 0 then
            local step = 1
            if tab.view_mode == "grid" then
                step = GRID_COLUMNS
            end
            local nxt = tab.selected_idx + step
            if tab.selected_idx == 0 then
                nxt = 1
            elseif nxt > #visible_entries then
                nxt = #visible_entries
            end
            select_item(nxt)
        end
    elseif key == "up" then
        local tab = active_tab()
        if #visible_entries > 0 then
            local step = 1
            if tab.view_mode == "grid" then
                step = GRID_COLUMNS
            end
            local prv = tab.selected_idx - step
            if prv < 1 then
                prv = 1
            end
            select_item(prv)
        end
    end
end

-- ============================================================================
-- Startup Initialization
-- ============================================================================

load_directory("/", false)
refresh_volume_info()
