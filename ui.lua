local package = ...
--[[ Advanced Behavior Formatter
    Adds alignment tools to the Behavior (Program) editor.

    Buttons (top right of the editor):
      - Align horizontally  (Ctrl+L)        : leftmost node is the anchor, nodes are laid out in execution order,
                                              branching flows become a tree; without a selection the whole behavior is tidied up
      - Align vertically    (Ctrl+Shift+L)  : stacks the selected nodes in one column below each other
      - Options                             : spacing / overlap settings (saved in the local profile)
      - Line mode                           : curved or right-angled connection lines (see lines.lua)  (Ctrl+K)
      - Group                               : named frame around the selected nodes (see frames.lua)  (Ctrl+G)

    Changelog 1.1:
      - fixed crash when a selection contains instructions with variable arguments (e.g. "Switch")
      - fixed layout of instructions with multiple exec outputs
      - added vertical alignment (community suggestion)
      - added keyboard shortcuts
      - settings are remembered between sessions
      - alignment is a single undo step
      - connection lines can be edited: extra points, curve handles, right-angled mode
      - right-angled lines run around nodes
      - group frames
      - tidy up the whole behavior
]]

local LOG_PREFIX <const> = "[AdvancedCodingTools]"
local DEBUG = false

local DEFAULT_SETTINGS <const> = {
    avoid_overlap = true,
    equidistant = true,
    node_gap = 40,    -- horizontal gap between nodes
    node_y_gap = 40,  -- vertical gap between branches / stacked nodes
    clear_points = false, -- aligning removes the extra points of the lines between aligned nodes
}

local settings = {}
for k, v in pairs(DEFAULT_SETTINGS) do settings[k] = v end

local function log(...)
    print(LOG_PREFIX, ...)
end

local function debug_log(...)
    if DEBUG then print(LOG_PREFIX, ...) end
end

---------------------------------------------------------------------------
-- Settings persistence (Game.GetProfile returns a mod specific table)
---------------------------------------------------------------------------

local function get_profile()
    if not Game or not Game.GetProfile then return nil end
    local ok, profile = pcall(Game.GetProfile, "AdvancedCodingTools")
    if ok and type(profile) == "table" then return profile end
    return nil
end

local function load_settings()
    local profile = get_profile()
    local stored = profile and profile.align_settings
    if type(stored) ~= "table" then return end
    for k, default in pairs(DEFAULT_SETTINGS) do
        if type(stored[k]) == type(default) then settings[k] = stored[k] end
    end
end

local function save_settings()
    local profile = get_profile()
    if not profile then return end
    local stored = {}
    for k in pairs(DEFAULT_SETTINGS) do stored[k] = settings[k] end
    profile.align_settings = stored
end

local function parse_gap(text)
    local value = tonumber(text)
    if not value then return nil end
    return math.max(0, math.floor(value + 0.5))
end

---------------------------------------------------------------------------
-- Graph helpers (mirror the exec-pin logic of BuildGraph in Main/ui/Program.lua)
---------------------------------------------------------------------------

local function NextIdx(code, inst_idx, arg)
    if arg ~= nil then return arg end
    return inst_idx < #code and inst_idx + 1
end

-- Returns all instruction indices reachable through the exec outputs of inst_idx, in pin order
local function get_exec_targets(self, inst_idx)
    local code = self.code
    local inst = code and code[inst_idx]
    if not inst then return {} end

    local inst_def = data.instructions[inst.op]
    if not inst_def then return {} end

    -- var_args returns the complete argument list and must be called as a method
    local arg_defs = inst_def.args
    if inst_def.var_args then
        local ok, res = pcall(inst_def.var_args, inst_def, inst, code, self.library)
        if not ok then
            log("could not read arguments of", inst.op, res)
            return {}
        end
        arg_defs = res
    end

    local argc = arg_defs and #arg_defs or 0
    local has_exec = inst_def.exec_arg ~= false
    local i_next = inst_def.exec_arg and inst_def.exec_arg[1] - 1 or 0

    local targets = {}
    for i = (has_exec and 0 or 1), argc do
        local arg_idx = (i ~= i_next) and (i + (i < i_next and 1 or 0)) or "next"
        local arg_def = (i ~= i_next) and arg_defs[arg_idx] or inst_def.exec_arg
        local arg_type = arg_def and arg_def[1]
        if i == i_next or arg_type == "exec" then
            local target = NextIdx(code, inst_idx, inst[arg_idx])
            if type(target) == "number" and code[target] and code[target].op ~= "cmt" then
                targets[#targets + 1] = target
            end
        end
    end
    return targets
end

-- Exec links restricted to the selection
local function build_selected_link_graph(self, selection)
    local selected_map, children_by_idx, incoming_count, has_branching = {}, {}, {}, false

    for _, node in ipairs(selection) do
        selected_map[node.inst_idx] = true
        incoming_count[node.inst_idx] = 0
    end

    for _, node in ipairs(selection) do
        local children, seen = {}, {}
        for _, target in ipairs(get_exec_targets(self, node.inst_idx)) do
            if selected_map[target] and not seen[target] then
                seen[target] = true
                children[#children + 1] = target
                incoming_count[target] = incoming_count[target] + 1
            end
        end
        children_by_idx[node.inst_idx] = children
        if #children > 1 then has_branching = true end
    end

    return children_by_idx, incoming_count, has_branching
end

local function get_node_size(node)
    local w, h = node:GetDesiredSize()
    if not w or w <= 0 then w = node.width or 160 end
    if not h or h <= 0 then h = node.height or 60 end
    return w, h
end

-- Prepares one entry per selected node; makes the nodes free floating so their position can be set
local function collect_items(self, selection)
    local items, item_by_idx, made_floating = {}, {}, false
    for _, node in ipairs(selection) do
        local inst = self.code and self.code[node.inst_idx]
        if inst then
            if not inst.nx then
                self:MakeFreeFloating(node.inst_idx, node.x, node.y)
                made_floating = true
            end
            local w, h = get_node_size(node)
            local item = { idx = node.inst_idx, inst = inst, x = node.x, y = node.y, w = w, h = h }
            items[#items + 1] = item
            item_by_idx[item.idx] = item
        end
    end
    return items, item_by_idx, made_floating
end

local function apply_items(self, items, made_floating)
    local changed = made_floating
    for _, item in ipairs(items) do
        local x, y = item.x // 1, item.y // 1
        if item.inst.nx ~= x or item.inst.ny ~= y then
            item.inst.nx, item.inst.ny = x, y
            changed = true
            debug_log("set node", item.idx, "to", x, y)
        end
    end
    if settings.clear_points then
        for _, item in ipairs(items) do
            if package.lines.clear_points(item.inst) then changed = true end
        end
    end
    -- Refresh rebuilds the graph and stores a single undo step
    if changed then self:Refresh() end
end

---------------------------------------------------------------------------
-- Horizontal alignment
---------------------------------------------------------------------------

local function layout_tree(item_by_idx, children_by_idx, idx, x, y, placed)
    local item = item_by_idx[idx]
    if not item then return y end
    if placed[idx] then return item.y + item.h end

    placed[idx] = true
    item.x, item.y = x, y

    local children = children_by_idx[idx] or {}
    local child_x = x + item.w + settings.node_gap
    local bottom, current_y = y + item.h, y

    for i, child_idx in ipairs(children) do
        local child_bottom = layout_tree(item_by_idx, children_by_idx, child_idx, child_x, current_y, placed)
        bottom = math.max(bottom, child_bottom)
        current_y = child_bottom + settings.node_y_gap
    end
    return bottom
end

-- Order of the selection when following the exec chain, starting at nodes without incoming links
local function chain_rank(items, children_by_idx, incoming_count)
    local roots, order, visited = {}, {}, {}
    for _, item in ipairs(items) do
        if incoming_count[item.idx] == 0 then roots[#roots + 1] = item.idx end
    end
    table.sort(roots)

    local function walk(idx)
        while idx and not visited[idx] do
            visited[idx] = true
            order[#order + 1] = idx
            idx = children_by_idx[idx] and children_by_idx[idx][1]
        end
    end
    for _, idx in ipairs(roots) do walk(idx) end

    -- cycles without a root: fall back to instruction order
    local rest = {}
    for _, item in ipairs(items) do if not visited[item.idx] then rest[#rest + 1] = item.idx end end
    table.sort(rest)
    for _, idx in ipairs(rest) do walk(idx) end

    local rank = {}
    for i, idx in ipairs(order) do rank[idx] = i end
    return rank
end

-- Arranges all nodes: columns follow the execution order, so connections run from left to right except for
-- the ones going back. Branches are placed below each other.
local function tidy_all(self)
    local nodes, comments = {}, {}
    for _, node in ipairs(self.graph) do
        local inst = node.inst_idx and self.code[node.inst_idx]
        if inst then
            local list = inst.op == "cmt" and comments or nodes
            list[#list + 1] = node
        end
    end
    if #nodes == 0 then return end
    local items, item_by_idx, made_floating = collect_items(self, nodes)
    local children, incoming = build_selected_link_graph(self, nodes)
    for _, item in ipairs(items) do item.old_x, item.old_y = item.x, item.y end

    local roots = { items[1].idx }
    table.sort(items, function(a, b) return a.idx < b.idx end)
    roots[1] = items[1].idx
    for _, item in ipairs(items) do
        if incoming[item.idx] == 0 and item.idx ~= roots[1] then roots[#roots + 1] = item.idx end
    end
    for _, item in ipairs(items) do roots[#roots + 1] = item.idx end -- cycles that nothing leads to

    -- depth first search: finds the connections going back and the order for the columns
    local state, back, finished = {}, {}, {}
    for _, root in ipairs(roots) do
        local stack = { not state[root] and { root, 1 } or nil }
        if stack[1] then state[root] = 1 end
        while #stack > 0 do
            local top = stack[#stack]
            local idx, n = top[1], top[2]
            local child = children[idx][n]
            top[2] = n + 1
            if not child then
                state[idx] = 2
                finished[#finished + 1] = idx
                stack[#stack] = nil
            elseif state[child] == 1 then
                back[idx] = back[idx] or {}
                back[idx][child] = true
            elseif not state[child] then
                state[child] = 1
                stack[#stack + 1] = { child, 1 }
            end
        end
    end
    local column = {}
    for i = #finished, 1, -1 do
        local idx = finished[i]
        column[idx] = column[idx] or 0
        for _, child in ipairs(children[idx]) do
            if not (back[idx] and back[idx][child]) then column[child] = math.max(column[child] or 0, column[idx] + 1) end
        end
    end

    local width = 0
    for _, item in ipairs(items) do width = math.max(width, item.w) end
    local pitch = width + math.max(settings.node_gap, 80) -- lines need some room between the columns
    local bottom, placed = {}, {}
    local function place(idx, y)
        local item, col = item_by_idx[idx], column[idx]
        placed[idx] = true
        y = math.max(y, bottom[col] or y)
        item.x, item.y = 300 + col * pitch, y
        bottom[col] = y + item.h + settings.node_y_gap
        local lowest, child_y = y + item.h, y
        for _, child in ipairs(children[idx]) do
            if not placed[child] then
                local child_bottom = place(child, child_y)
                lowest = math.max(lowest, child_bottom)
                child_y = child_bottom + settings.node_y_gap
            end
        end
        return lowest
    end
    local y = 0
    for _, root in ipairs(roots) do
        if not placed[root] then y = math.max(y, place(root, y) + 2 * settings.node_y_gap) end
    end

    -- comments stay next to the node they were closest to
    if #comments > 0 then
        local comment_items, _, floated = collect_items(self, comments)
        made_floating = made_floating or floated
        for _, c in ipairs(comment_items) do
            local best, near = math.huge, nil
            for _, item in ipairs(items) do
                local d = (item.old_x - c.x) ^ 2 + (item.old_y - c.y) ^ 2
                if d < best then best, near = d, item end
            end
            c.new_x, c.new_y = c.x + near.x - near.old_x, c.y + near.y - near.old_y
        end
        for _, c in ipairs(comment_items) do
            c.x, c.y = c.new_x, c.new_y
            items[#items + 1] = c
        end
    end
    apply_items(self, items, made_floating)
end

local function align_horizontal(self)
    local selection = self.selection or {}
    if #selection == 0 then return tidy_all(self) end
    if #selection < 2 then return end

    local items, item_by_idx, made_floating = collect_items(self, selection)
    if #items < 2 then return end

    local anchor = items[1]
    for _, item in ipairs(items) do
        if item.x < anchor.x or (item.x == anchor.x and item.y < anchor.y) then anchor = item end
    end
    local base_x, target_y = anchor.x, anchor.y

    local children_by_idx, incoming_count, has_branching = build_selected_link_graph(self, selection)

    if has_branching then
        local roots = {}
        for _, item in ipairs(items) do
            if incoming_count[item.idx] == 0 then roots[#roots + 1] = item.idx end
        end
        table.sort(roots, function(a, b)
            local ia, ib = item_by_idx[a], item_by_idx[b]
            if ia.y ~= ib.y then return ia.y < ib.y end
            return a < b
        end)

        local placed, current_y = {}, target_y
        local function place(idx)
            current_y = layout_tree(item_by_idx, children_by_idx, idx, base_x, current_y, placed) + settings.node_y_gap
        end
        for _, idx in ipairs(roots) do place(idx) end
        for _, item in ipairs(items) do if not placed[item.idx] then place(item.idx) end end
    else
        local rank = chain_rank(items, children_by_idx, incoming_count)
        table.sort(items, function(a, b)
            local ra, rb = rank[a.idx] or math.huge, rank[b.idx] or math.huge
            if ra ~= rb then return ra < rb end
            return a.idx < b.idx
        end)

        for _, item in ipairs(items) do item.y = target_y end

        if settings.equidistant then
            local x = base_x
            for _, item in ipairs(items) do
                item.x = x
                x = x + item.w + settings.node_gap
            end
        elseif settings.avoid_overlap then
            local right_edge
            for _, item in ipairs(items) do
                if right_edge and item.x < right_edge + settings.node_gap then
                    item.x = right_edge + settings.node_gap
                end
                right_edge = item.x + item.w
            end
        end
    end

    apply_items(self, items, made_floating)
end

---------------------------------------------------------------------------
-- Vertical alignment: one column at the leftmost x, keeping the current top-to-bottom order
---------------------------------------------------------------------------

local function align_vertical(self)
    local selection = self.selection or {}
    if #selection < 2 then return end

    local items, _, made_floating = collect_items(self, selection)
    if #items < 2 then return end

    table.sort(items, function(a, b)
        if a.y ~= b.y then return a.y < b.y end
        return a.idx < b.idx
    end)

    local target_x = items[1].x
    for _, item in ipairs(items) do target_x = math.min(target_x, item.x) end
    for _, item in ipairs(items) do item.x = target_x end

    if settings.equidistant then
        local y = items[1].y
        for _, item in ipairs(items) do
            item.y = y
            y = y + item.h + settings.node_y_gap
        end
    elseif settings.avoid_overlap then
        local bottom_edge
        for _, item in ipairs(items) do
            if bottom_edge and item.y < bottom_edge + settings.node_y_gap then
                item.y = bottom_edge + settings.node_y_gap
            end
            bottom_edge = item.y + item.h
        end
    end

    apply_items(self, items, made_floating)
end

---------------------------------------------------------------------------
-- Options popup
---------------------------------------------------------------------------

local function on_click_align_options(self, btn)
    local popup_ref

    local function read_inputs()
        local popup = popup_ref
        if not popup then return end
        local gap = popup.node_gap_input and parse_gap(popup.node_gap_input.text)
        if gap then settings.node_gap = gap end
        local y_gap = popup.node_y_gap_input and parse_gap(popup.node_y_gap_input.text)
        if y_gap then settings.node_y_gap = y_gap end
        save_settings()
    end

    UI.MenuPopup([[
<Box bg=popup_box_bg blur=true padding=10 width=320>
    <VerticalList child_padding=8>
        <Text text="Align Options" halign=center/>

        <CheckBox id=equidistant text="Use equal spacing" on_change={on_change_equidistant}/>
        <CheckBox id=avoid_overlap text="Avoid overlapping boxes" on_change={on_change_avoid_overlap}/>

        <CheckBox id=clear_points text="Reset line points on align" on_change={on_change_clear_points}/>

        <Text text="Horizontal gap between nodes:"/>
        <InputText id=node_gap_input/>

        <Text text="Vertical gap between branches / rows:"/>
        <InputText id=node_y_gap_input/>

        <Text text="Shortcuts: Ctrl+L horizontal / tidy up everything, Ctrl+Shift+L vertical, Ctrl+K line mode, Ctrl+G group" wrap=true/>

        <HorizontalList child_padding=8 halign=center>
            <Button text="Reset" on_click={reset_defaults}/>
            <Button text="Close" on_click={close_popup}/>
        </HorizontalList>
    </VerticalList>
</Box>
    ]], {
        construct = function(popup)
            popup_ref = popup
            popup.avoid_overlap.check = settings.avoid_overlap
            popup.equidistant.check = settings.equidistant
            popup.clear_points.check = settings.clear_points
            popup.node_gap_input.text = tostring(settings.node_gap)
            popup.node_y_gap_input.text = tostring(settings.node_y_gap)
            popup.node_gap_input.on_enter = read_inputs
            popup.node_y_gap_input.on_enter = read_inputs
            popup.node_gap_input:Focus()
        end,

        on_change_avoid_overlap = function(popup)
            settings.avoid_overlap = popup.avoid_overlap.check and true or false
            save_settings()
        end,

        on_change_equidistant = function(popup)
            settings.equidistant = popup.equidistant.check and true or false
            save_settings()
        end,

        on_change_clear_points = function(popup)
            settings.clear_points = popup.clear_points.check and true or false
            save_settings()
        end,

        reset_defaults = function()
            for k, v in pairs(DEFAULT_SETTINGS) do settings[k] = v end
            save_settings()
            local popup = popup_ref
            if popup then
                popup.avoid_overlap.check = settings.avoid_overlap
                popup.equidistant.check = settings.equidistant
            popup.clear_points.check = settings.clear_points
                popup.node_gap_input.text = tostring(settings.node_gap)
                popup.node_y_gap_input.text = tostring(settings.node_y_gap)
            end
        end,

        close_popup = function()
            read_inputs()
            UI.CloseMenuPopup()
        end,
    }, btn, "LEFT", "TOP", 32, 36)
end

---------------------------------------------------------------------------
-- Program editor patch
---------------------------------------------------------------------------

local function on_click_align_horizontal(self, btn) align_horizontal(self) end
local function on_click_align_vertical(self, btn) align_vertical(self) end

local BUTTONS_LAYOUT <const> = [[
						<Button
							width=32 height=32
							halign=right margin_top=40 margin_right=4
							icon=icon_small_arrow_right
							tooltip="Align selected nodes horizontally, or tidy up the whole behavior if nothing is selected (Ctrl+L)"
							id=btnactalignh
							on_click={on_click_act_align_h}/>
						<Button
							width=32 height=32
							halign=right margin_top=76 margin_right=4
							icon=icon_small_arrow_down
							tooltip="Align selected nodes vertically (Ctrl+Shift+L)"
							id=btnactalignv
							on_click={on_click_act_align_v}/>
						<Button
							width=32 height=32
							halign=right margin_top=112 margin_right=4
							icon=icon_cog
							tooltip="Alignment options"
							id=btnactoptions
							on_click={on_click_act_options}/>
						<Button
							width=32 height=32
							halign=right margin_top=148 margin_right=4
							icon="AdvancedCodingTools/icons/lines.png"
							tooltip="Right-angled lines on/off for the selected nodes or line, or the whole behavior if nothing is selected (Ctrl+K)"
							id=btnactlines
							on_click={on_click_act_lines}/>
						<Button
							width=32 height=32
							halign=right margin_top=184 margin_right=4
							icon="AdvancedCodingTools/icons/group.png"
							tooltip="Group selected nodes, or dissolve the selected group (Ctrl+G)"
							id=btnactgroup
							on_click={on_click_act_group}/>
]]

local function patch_program_class(cls)
    cls.on_click_act_align_h = on_click_align_horizontal
    cls.on_click_act_align_v = on_click_align_vertical
    cls.on_click_act_options = on_click_align_options
    package.lines.patch_class(cls)
    package.frames.patch_class(cls)

    -- keyboard shortcuts (wrap the original handler only once, also across hot reloads)
    if not cls.act_orig_on_key_down then cls.act_orig_on_key_down = cls.on_key_down end
    cls.on_key_down = function(self, key, is_modifier)
        if not is_modifier and key == "L" and Input.IsControlDown() then
            if Input.IsShiftDown() then align_vertical(self) else align_horizontal(self) end
            return
        end
        if not is_modifier and key == "K" and Input.IsControlDown() then return package.lines.toggle_mode(self) end
        if not is_modifier and key == "G" and Input.IsControlDown() then return package.frames.group_selection(self) end
        return cls.act_orig_on_key_down(self, key, is_modifier)
    end
end

local function patch_program_layout()
    local cls = UI.GetRegisteredLayoutClass("Program")
    if not cls then
        log("Program class not found")
        return
    end
    patch_program_class(cls)

    local layout = UI.GetRegisteredLayoutString("Program")
    if not layout or layout == "" then
        log("Program layout not found")
        return
    end
    if layout:find("id=btnactalignh", 1, true) then
        debug_log("layout already patched")
        return
    end

    local marker_start = layout:find("icon=icon_small_zoom_out", 1, true)
    local button_start = marker_start and layout:sub(1, marker_start):match(".*()<Button")
    if not button_start then
        log("zoom-out button not found, editor layout may have changed")
        return
    end

    layout = layout:sub(1, button_start - 1) .. BUTTONS_LAYOUT .. layout:sub(button_start)

    local _, pan_end = layout:find(package.lines.PAN_MARKER, 1, true)
    if pan_end then
        layout = layout:sub(1, pan_end) .. package.lines.PAN_LAYOUT .. layout:sub(pan_end + 1)
    else
        log("graph view not found, lines cannot be edited")
    end
    local graph_start = layout:find(package.frames.GRAPH_MARKER, 1, true)
    if graph_start then
        layout = layout:sub(1, graph_start - 1) .. package.frames.GRAPH_LAYOUT .. layout:sub(graph_start)
    else
        log("graph canvas not found, groups cannot be shown")
    end
    -- Only replace the layout string. Registering the tag again with UI.Register(..., true) is avoided
    -- on purpose: the class table stays the one Main/ui/Program.lua registered.
    UI.SetRegisteredLayoutString("Program", layout)
    debug_log("Program layout patched")
end

-- called by package:init_ui() in data.lua, after Main/UI has registered its layouts
function package.setup_editor()
    debug_log("setup_editor")
    load_settings()
    if DEBUG then package.lines.self_test() end
    patch_program_layout()
end
