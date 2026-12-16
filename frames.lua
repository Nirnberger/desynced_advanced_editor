local package = ...
--[[ Group frames for the Behavior (Program) editor

    A group is stored in its nodes only: inst.act_group = { id = "g1", n = "name", c = color index }.
    The frame is calculated from the position of its nodes, so it always fits and disappears with the last node.
    Every node has its own copy of the table, this way groups survive copying nodes to other behaviors.
]]

local PADDING <const> = 20
local TITLE_HEIGHT <const> = 30

local COLORS <const> = { "#3FA7D6", "#59CD90", "#FAC05E", "#F79D84", "#EE6352", "#B28DFF" }

local TITLE_LAYOUT <const> = [[
	<Box height=30 padding=2 tooltip="Drag to move the group, right-click for options" on_mouse_button_down={act_frame_down} on_mouse_button_up={act_frame_up} on_double_click={act_frame_rename} on_drag_start={act_frame_drag} on_drag_cancel={act_frame_cancel}>
		<Text text={title} x=6 valign=center/>
	</Box>
]]

local function each_member(self, id, fn)
    for inst_idx, inst in ipairs(self.code) do
        if inst.act_group and inst.act_group.id == id then fn(inst, inst_idx) end
    end
end

local function unused_id(used)
    local n = 1
    while used["g" .. n] do n = n + 1 end
    used["g" .. n] = true
    return "g" .. n
end

local function used_ids(self)
    local used, count = {}, 0
    for _, inst in ipairs(self.code) do
        local g = inst.act_group
        if g and not used[g.id] then used[g.id], count = true, count + 1 end
    end
    return used, count
end

-- keep_titles: only move the title bars, the one being dragged must not be removed
local function rebuild_frames(self, keep_titles)
    if not self.actframes then return end
    local titles = {}
    if keep_titles then
        for _, title in ipairs(self.actframes) do titles[title.act_id] = title end
    else
        self.actframes:Clear()
    end
    self.actframedraw:Reset()

    local groups, order = {}, {}
    for inst_idx, inst in ipairs(self.code) do
        local g, node = inst.act_group, package.lines.node_at(self, inst_idx)
        if g and node then
            local b = groups[g.id]
            local x, y, w, h = package.lines.node_rect(self, node)
            local r, d = x + w, y + h
            if not b then
                groups[g.id] = { g = g, x = x, y = y, r = r, d = d }
                order[#order + 1] = groups[g.id]
            else
                b.x, b.y, b.r, b.d = math.min(b.x, x), math.min(b.y, y), math.max(b.r, r), math.max(b.d, d)
            end
        end
    end

    for _, b in ipairs(order) do
        local color = COLORS[b.g.c] or COLORS[1]
        local x, y, w, h = b.x - PADDING, b.y - PADDING - TITLE_HEIGHT, b.r - b.x + 2 * PADDING, b.d - b.y + 2 * PADDING + TITLE_HEIGHT
        self.actframedraw:AddLine(x, y + h / 2, x + w, y + h / 2, color .. "20", h)
        self.actframedraw:AddLines(x, y, x + w, y, x + w, y + h, x, y + h, x, y, color .. "C0", 2)
        local title = titles[b.g.id]
        if title then
            title.x, title.y, title.width = x, y, w
        else
            title = self.actframes:Add(TITLE_LAYOUT, { x = x, y = y, width = w, color = color, title = NOLOC(b.g.n ~= "" and b.g.n or " ") })
            title.act_id = b.g.id
        end
    end
end

local function select_members(self, id, add)
    if not add then self:ModifySelection() end
    each_member(self, id, function(_, inst_idx)
        local node = self.graph[inst_idx]
        if node then self:ModifySelection(node, true, true) end
    end)
end

local function rename_group(self, id)
    local current
    each_member(self, id, function(inst) current = current or inst.act_group.n end)
    if not current then return end
    InputBox("Name of the group", "Behavior", function(text)
        text = text or ""
        if text == current then return end
        each_member(self, id, function(inst) inst.act_group.n = text end)
        self:Refresh()
    end, current)
end

local function open_menu(self, w)
    local id = w.act_id
    UI.MenuPopup([[
<Box bg=popup_box_bg blur=true padding=8>
	<VerticalList child_padding=6>
		<Button text="Rename" on_click={rename}/>
		<HorizontalList id=colors child_padding=4/>
		<Button text="Ungroup" on_click={ungroup}/>
	</VerticalList>
</Box>]], {
        construct = function(pop)
            for i, color in ipairs(COLORS) do
                pop.colors:Add("<Image width=28 height=28 on_click={pick}/>", { color = color, color_idx = i })
            end
        end,
        rename = function()
            UI.CloseMenuPopup()
            rename_group(self, id)
        end,
        pick = function(_, box)
            UI.CloseMenuPopup()
            each_member(self, id, function(inst) inst.act_group.c = box.color_idx end)
            self:Refresh()
        end,
        ungroup = function()
            UI.CloseMenuPopup()
            each_member(self, id, function(inst) inst.act_group = nil end)
            self:Refresh()
        end,
    }, w)
end

-- Groups the selected nodes. If exactly one whole group is selected it is dissolved instead.
local function group_selection(self)
    local insts, first, same = {}, nil, true
    for _, node in ipairs(self.selection or {}) do
        local inst = node.inst_idx and self.code[node.inst_idx]
        if inst then
            local id = inst.act_group and inst.act_group.id
            if #insts == 0 then first = id end
            same = same and id ~= nil and id == first
            insts[#insts + 1] = inst
        end
    end
    if #insts == 0 then
        Notification.Warning("Select node(s) to group")
        return
    end
    if same then
        local count = 0
        each_member(self, first, function() count = count + 1 end)
        if count == #insts then
            for _, inst in ipairs(insts) do inst.act_group = nil end
            self:Refresh()
            return
        end
    end
    InputBox("Name of the group", "Behavior", function(text)
        local used, count = used_ids(self)
        local id = unused_id(used)
        for _, inst in ipairs(insts) do
            inst.act_group = { id = id, n = text or "", c = count % #COLORS + 1 }
        end
        self:Refresh()
    end, "")
end

-- Pasted nodes become a group of their own instead of joining the one they were copied from
local function separate_pasted_groups(self)
    local known = self.act_known
    if not known then return end
    local old_ids, used, map = {}, used_ids(self), {}
    for _, inst in ipairs(self.code) do
        if inst.act_group and known[inst] then old_ids[inst.act_group.id] = true end
    end
    for _, inst in ipairs(self.code) do
        local g = inst.act_group
        if g and not known[inst] and old_ids[g.id] then
            map[g.id] = map[g.id] or unused_id(used)
            g.id = map[g.id]
        end
    end
end

package.frames = {
    group_selection = group_selection,

    GRAPH_MARKER = "<Canvas id=graph/>",
    GRAPH_LAYOUT = "<Draw id=actframedraw/><Canvas id=actframes/>",

    patch_class = function(cls)
        cls.on_click_act_group = group_selection

        cls.act_frame_down = function(self, w, button)
            if button == "LEFTMOUSEBUTTON" then select_members(self, w.act_id, Input.IsControlDown()) end
        end
        cls.act_frame_up = function(self, w, button)
            if button == "RIGHTMOUSEBUTTON" then open_menu(self, w) end
        end
        cls.act_frame_rename = function(self, w) rename_group(self, w.act_id) end

        cls.act_frame_drag = function(self, w, is_click_drag)
            if is_click_drag then return end
            local node
            each_member(self, w.act_id, function(_, inst_idx) node = node or self.graph[inst_idx] end)
            if not node then return end
            local nodes = {}
            for i, n in ipairs(self.graph) do nodes[i] = n end
            local visual, no_animation = self:node_on_drag_start(node)
            if visual then
                visual.act_group_drag = true
                if visual.program_drag_node then package.lines.begin_live(self, nodes, visual) end -- not when copying with Ctrl
            end
            return visual, no_animation
        end
        -- dropping a group outside of the editor puts it back, nodes would be deleted there
        cls.act_frame_cancel = function(self, w, visual) self:graph_on_drag_cancel(w, visual, true) end

        for _, name in ipairs({ "Refresh", "every_frame_update", "graph_on_drag_over" }) do
            local key = "act_frames_orig_" .. name
            if not cls[key] then cls[key] = cls[name] end
        end

        cls.Refresh = function(self, rebuild_only, is_initialize, ...)
            if not rebuild_only and not is_initialize then separate_pasted_groups(self) end
            cls.act_frames_orig_Refresh(self, rebuild_only, is_initialize, ...)
            local known = {}
            for _, inst in ipairs(self.code) do known[inst] = true end
            self.act_known, self.act_frames_dirty = known, true
        end

        cls.every_frame_update = function(self, ...)
            if self.act_frames_dirty then
                self.act_frames_dirty = false
                rebuild_frames(self)
            elseif self.act_live and package.lines.update_live(self) then
                rebuild_frames(self, true)
            end
            return cls.act_frames_orig_every_frame_update(self, ...)
        end

        -- a whole group is only moved, never inserted into a connection
        cls.graph_on_drag_over = function(self, pan, payload, visual, ...)
            local res = cls.act_frames_orig_graph_on_drag_over(self, pan, payload, visual, ...)
            if visual and visual.act_group_drag then
                visual.drag_pin, visual.drag_no_move = nil, nil
                self.drawdrag:Reset()
            end
            return res
        end
    end,
}
