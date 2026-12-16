local package = ...
--[[ TODO:
    [x] change icon to more expressiv
    [x] add button to fix overlapping nodes that are aligned
    [ ] fix alignment problem of multible outputs
    [x] add options menu for changing default behaviour of dragging components onto eachother
    [x] add to undo list
    [x] set dirty after alignment
]]

local ALIGN_AVOID_OVERLAP = true
local NODE_GAP = 40
local NODE_Y_GAP = 40
local ALIGN_EQUIDISTANT = true

local function NextIdx(code, inst_idx, arg)
    if arg ~= nil then
        return arg
    end
    return inst_idx < #code and inst_idx + 1
end


local function get_selected_exec_children(self, inst_idx, selected_map)
    local code = self.code
    local inst = code and code[inst_idx]
    if not inst then
        return {}
    end

    local inst_def = data.instructions[inst.op]
    if not inst_def then
        return {}
    end

    local arg_defs = inst_def.args
    local argc = arg_defs and #arg_defs or 0
    local var_args = nil

    if inst_def.var_args then
        var_args = inst_def.var_args(inst, code, self.library or {})
        argc = argc + (var_args and #var_args or 0) // 2
    end

    local has_exec = inst_def.exec_arg ~= false
    local i_next = (inst_def.exec_arg and inst_def.exec_arg[1] - 1 or 0)

    local children = {}
    local seen = {}

    for i = (has_exec and 0 or 1), argc do
        local arg_idx = (i ~= i_next and (i + (i < i_next and 1 or 0)) or "next")
        local val = inst[arg_idx]

        local arg_type
        if not var_args or i == i_next or arg_idx <= (arg_defs and #arg_defs or 0) then
            local arg_def = (i ~= i_next and arg_defs[arg_idx] or inst_def.exec_arg)
            arg_type = arg_def and arg_def[1]
        else
            local p = i - (arg_defs and #arg_defs or 0)
            arg_type = var_args[p * 2 - 1] and "out" or "in"
        end

        if i == i_next or arg_type == "exec" then
            local next_idx = NextIdx(code, inst_idx, val)
            if next_idx and type(next_idx) ~= "table" and code[next_idx] and selected_map[next_idx] and not seen[next_idx] then
                seen[next_idx] = true
                children[#children + 1] = next_idx
            end
        end
    end

    return children
end

local function build_selected_link_graph(self, selection)
    local selected_map = {}
    local children_by_idx = {}
    local incoming_count = {}
    local has_branching = false

    for _, node in ipairs(selection) do
        local inst_idx = node.inst_idx
        selected_map[inst_idx] = true
        incoming_count[inst_idx] = 0
    end

    for _, node in ipairs(selection) do
        local inst_idx = node.inst_idx
        local children = get_selected_exec_children(self, inst_idx, selected_map)
        children_by_idx[inst_idx] = children

        if #children > 1 then
            has_branching = true
        end

        for _, child_idx in ipairs(children) do
            incoming_count[child_idx] = (incoming_count[child_idx] or 0) + 1
        end
    end

    return selected_map, children_by_idx, incoming_count, has_branching
end

local function layout_selected_tree(item_by_idx, children_by_idx, inst_idx, x, y, placed)
    if placed[inst_idx] then
        local item = item_by_idx[inst_idx]
        return item and (item.y + item.h) or y
    end

    local item = item_by_idx[inst_idx]
    if not item then
        return y
    end

    placed[inst_idx] = true
    item.x = x
    item.y = y

    local children = children_by_idx[inst_idx] or {}
    if #children == 0 then
        return y + item.h
    end

    local child_x = x + item.w + NODE_GAP

    if #children == 1 then
        local child_bottom = layout_selected_tree(item_by_idx, children_by_idx, children[1], child_x, y, placed)
        return math.max(y + item.h, child_bottom)
    end

    local current_y = y
    local max_bottom = y + item.h

    for i, child_idx in ipairs(children) do
        local child_bottom = layout_selected_tree(item_by_idx, children_by_idx, child_idx, child_x, current_y, placed)
        max_bottom = math.max(max_bottom, child_bottom)
        current_y = child_bottom

        if i < #children then
            current_y = current_y + NODE_Y_GAP
        end
    end

    return max_bottom
end

local function get_node_size(node)
    local w, h = node:GetDesiredSize()
    if not w or w <= 0 then w = node.width or 160 end
    if not h or h <= 0 then h = node.height or 60 end
    return w, h
end


local function get_primary_next_idx(self, inst_idx)
    local code = self.code
    local inst = code and code[inst_idx]
    if not inst then
        return nil
    end

    local inst_def = data.instructions[inst.op]
    if not inst_def then
        return nil
    end

    local next_idx = NextIdx(code, inst_idx, inst.next)
    if next_idx and code[next_idx] and type(next_idx) ~= "table" then
        return next_idx
    end

    return nil
end

local function build_selected_order_by_linkchain(self, selection)
    local selected_map = {}
    local incoming_count = {}
    local order = {}
    local visited = {}

    for _, node in ipairs(selection) do
        local inst_idx = node.inst_idx
        selected_map[inst_idx] = true
        incoming_count[inst_idx] = 0
    end

    for _, node in ipairs(selection) do
        local inst_idx = node.inst_idx
        local next_idx = get_primary_next_idx(self, inst_idx)
        if next_idx and selected_map[next_idx] then
            incoming_count[next_idx] = (incoming_count[next_idx] or 0) + 1
        end
    end

    local roots = {}
    for _, node in ipairs(selection) do
        local inst_idx = node.inst_idx
        if (incoming_count[inst_idx] or 0) == 0 then
            roots[#roots + 1] = inst_idx
        end
    end

    table.sort(roots)

    local function walk(inst_idx)
        while inst_idx and selected_map[inst_idx] and not visited[inst_idx] do
            visited[inst_idx] = true
            order[#order + 1] = inst_idx
            inst_idx = get_primary_next_idx(self, inst_idx)
        end
    end

    for _, inst_idx in ipairs(roots) do
        walk(inst_idx)
    end

    for _, node in ipairs(selection) do
        local inst_idx = node.inst_idx
        if not visited[inst_idx] then
            order[#order + 1] = inst_idx
            visited[inst_idx] = true
        end
    end

    local rank = {}
    for i, inst_idx in ipairs(order) do
        rank[inst_idx] = i
    end

    return rank
end

local function on_click_align_options(self, btn)
    local popup_ref
    UI.MenuPopup([[
<Box bg=popup_box_bg blur=true padding=10 width=320>
    <VerticalList child_padding=8>
        <Text text="Align Options" halign=center/>

        <CheckBox id=avoid_overlap text="Avoid overlapping boxes" on_change={on_change_avoid_overlap}/>
        <CheckBox id=equidistant text="Use equal horizontal spacing" on_change={on_change_equidistant}/>

        <Text text="X-Gap between node boxes:"/>
        <TextSearch id=node_gap_input />

        <Text text="Vertical gap between branches:"/>
        <TextSearch id=node_y_gap_input />

        <Button text="Close" on_click={close_popup}/>
    </VerticalList>
</Box>
    ]], {
        construct = function(popup)
            popup_ref = popup
            popup.avoid_overlap.check = ALIGN_AVOID_OVERLAP
            popup.equidistant.check = ALIGN_EQUIDISTANT
            popup.node_gap_input.inp.text = tostring(NODE_GAP)
            popup.node_y_gap_input.inp.text = tostring(NODE_Y_GAP)
            popup.node_gap_input:Focus()

            popup.node_gap_input.inp.on_enter = function()
                local value = tonumber(popup.node_gap_input.inp.text)
                if not value then
                    print("invalid NODE_GAP value")
                    return
                end

                if value < 0 then
                    value = 0
                end

                NODE_GAP = math.floor(value + 0.5)
            end

            popup.node_y_gap_input.inp.on_enter = function()
                local value = tonumber(popup.node_y_gap_input.inp.text)
                if not value then
                    print("invalid NODE_Y_GAP value")
                    return
                end
        
                if value < 0 then
                    value = 0
                end
        
                NODE_Y_GAP = math.floor(value + 0.5)
            end
        end,

        on_change_avoid_overlap = function(popup)
            ALIGN_AVOID_OVERLAP = popup.avoid_overlap.check and true or false
            print("ALIGN_AVOID_OVERLAP =", ALIGN_AVOID_OVERLAP)
        end,

        on_change_equidistant = function(popup)
            ALIGN_EQUIDISTANT = popup.equidistant.check and true or false
            print("ALIGN_EQUIDISTANT =", ALIGN_EQUIDISTANT)
        end,

        apply_gap = function(popup_btn)
            local popup = popup_btn.root
            if not popup or not popup.node_gap_input or not popup.node_gap_input.inp then
                print("could not access node_gap_input")
                return
            end

            local value = tonumber(popup.node_gap_input.inp.text)
            if not value then
                print("invalid NODE_GAP value")
                return
            end

            if value < 0 then
                value = 0
            end

            NODE_GAP = math.floor(value + 0.5)
            print("NODE_GAP =", NODE_GAP)
        end,

        close_popup = function()
            local popup = popup_ref
        
            if popup then
                if popup.node_gap_input and popup.node_gap_input.inp then
                    local value = tonumber(popup.node_gap_input.inp.text)
                    if value then
                        if value < 0 then
                            value = 0
                        end
                        NODE_GAP = math.floor(value + 0.5)
                        print("NODE_GAP =", NODE_GAP)
                    end
                end
        
                if popup.node_y_gap_input and popup.node_y_gap_input.inp then
                    local value = tonumber(popup.node_y_gap_input.inp.text)
                    if value then
                        if value < 0 then
                            value = 0
                        end
                        NODE_Y_GAP = math.floor(value + 0.5)
                        print("NODE_Y_GAP =", NODE_Y_GAP)
                    end
                end
            end
        
            UI.CloseMenuPopup()
        end,
    }, btn, "LEFT", "TOP", 32, 36)
end

local function align_selected_nodes_to_leftmost_y(self, avoid_overlap, equidistant)
    local selection = self.selection or {}
    if #selection < 2 then
        print("need at least 2 selected nodes")
        return
    end

    local anchor = selection[1]
    for i = 2, #selection do
        local node = selection[i]
        if node.x < anchor.x then
            anchor = node
        end
    end

    local target_y = anchor.y
    print("anchor:", anchor.inst_idx, "x=", anchor.x, "y=", target_y)

    local items = {}
    for _, node in ipairs(selection) do
        local inst_idx = node.inst_idx
        local inst = self.code and self.code[inst_idx]
        if inst then
            if not inst.nx then
                self:MakeFreeFloating(inst_idx, node.x, node.y)
            end

            local w, h = get_node_size(node)
            items[#items + 1] = {
                node = node,
                inst = inst,
                x = node.x,
                y = target_y,
                w = w,
                h = h,
            }
        end
    end

    local item_by_idx = {}
    for _, item in ipairs(items) do
        item_by_idx[item.node.inst_idx] = item
    end

    local selected_map, children_by_idx, incoming_count, has_branching = build_selected_link_graph(self, selection)

    if has_branching then
        local roots = {}
        for _, item in ipairs(items) do
            local inst_idx = item.node.inst_idx
            if (incoming_count[inst_idx] or 0) == 0 then
                roots[#roots + 1] = inst_idx
            end
        end

        table.sort(roots, function(a, b)
            local ia = item_by_idx[a]
            local ib = item_by_idx[b]
            if ia.y == ib.y then
                return a < b
            end
            return ia.y < ib.y
        end)

        local root_anchor = roots[1] or anchor.inst_idx
        local base_x = (item_by_idx[root_anchor] and item_by_idx[root_anchor].x) or anchor.x
        local current_y = (item_by_idx[root_anchor] and item_by_idx[root_anchor].y) or anchor.y
        local placed = {}

        for i, root_idx in ipairs(roots) do
            current_y = layout_selected_tree(item_by_idx, children_by_idx, root_idx, base_x, current_y, placed)
            if i < #roots then
                current_y = current_y + NODE_Y_GAP
            end
        end

        for _, item in ipairs(items) do
            local inst_idx = item.node.inst_idx
            if not placed[inst_idx] then
                current_y = layout_selected_tree(item_by_idx, children_by_idx, inst_idx, base_x, current_y, placed)
                current_y = current_y + NODE_Y_GAP
            end
        end
    else
        local rank = build_selected_order_by_linkchain(self, selection)

        table.sort(items, function(a, b)
            local ra = rank[a.node.inst_idx] or math.huge
            local rb = rank[b.node.inst_idx] or math.huge
            if ra == rb then
                return a.node.inst_idx < b.node.inst_idx
            end
            return ra < rb
        end)

        if equidistant then
            local current_x = items[1].x
            items[1].x = current_x

            for i = 2, #items do
                current_x = current_x + items[i - 1].w + NODE_GAP
                items[i].x = current_x
            end
        elseif avoid_overlap then
            local right_edge = nil
            for _, item in ipairs(items) do
                if right_edge and item.x < right_edge + NODE_GAP then
                    item.x = right_edge + NODE_GAP
                end
                right_edge = item.x + item.w
            end
        end
    end

    local changed = false
    for _, item in ipairs(items) do
        if item.inst.nx ~= item.x or item.inst.ny ~= item.y then
            item.inst.nx = item.x
            item.inst.ny = item.y
            changed = true
            print("set node", item.node.inst_idx, "to", item.x, item.y)
        end
    end

    if changed then
        self:set_dirty(true)
        self:Refresh(true)
    end
end

local function on_click_modtest(self, btn)
    align_selected_nodes_to_leftmost_y(self, ALIGN_AVOID_OVERLAP, ALIGN_EQUIDISTANT)
end

local function patch_program_layout()
    local layout = UI.GetRegisteredLayoutString("Program")
    if not layout or layout == "" then
        print("[BehaviorButtonMod] Program layout not found")
        return
    end

    if layout:find('id=btnmodtest', 1, true) or layout:find('id=btnalignoptions', 1, true) then
        print("[BehaviorButtonMod] already patched")
        return
    end

    local marker = 'icon=icon_small_zoom_out'
    local marker_start = layout:find(marker, 1, true)
    if not marker_start then
        print("[BehaviorButtonMod] zoom-out marker not found")
        return
    end

    -- find the start of the <Button .../> that contains icon_small_zoom_out
    local button_start = layout:sub(1, marker_start):match(".*()<Button")
    if not button_start then
        print("[BehaviorButtonMod] zoom-out button start not found")
        return
    end

    local insert =
    [[						<Button
							width=32 height=32
							halign=right margin_top=40 margin_right=4
							icon=icon_small_edit
							tooltip="Align selected nodes."
							id=btnmodtest
							on_click={on_click_modtest}/>

                            <Button
							width=32 height=32
							halign=right margin_top=76 margin_right=4
							icon=icon_cog
							tooltip="Alignment options."
							id=btnalignoptions
							on_click={on_click_align_options}/>
                            ]]

    layout = layout:sub(1, button_start - 1) .. insert .. layout:sub(button_start)

    local cls = UI.GetRegisteredLayoutClass("Program")
    if not cls then
        print("[BehaviorButtonMod] Program class not found")
        return
    end

    cls.on_click_modtest = on_click_modtest
    cls.on_click_align_options = on_click_align_options

    UI.Register("Program", layout, cls, true)
    print("[BehaviorButtonMod] Program layout patched")
end

function UIMsg.OnSetup()
    patch_program_layout()
end

function package:init_ui()
end
