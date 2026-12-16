local package = ...
--[[ Editable connection lines for the Behavior (Program) editor

    The game draws all connections in BuildGraph. After every Refresh the lines that were customized are
    replaced by our own shape (same draw ids, so hovering and rewiring keep working). Right-angled lines are
    routed around nodes by router.lua; points set by the user always come first.

    Saved data (part of the behavior, so it is copied, shared and undone with it):
      code.act_ortho          true = lines of this behavior are right-angled by default
      inst.act_lines[key]     one record per exec output; key = "next", "e<arg index>" or
                              "start" (first instruction only: line coming from "Program Start")
        m   "o" / "c"         line specific mode (right-angled / curve), nil = behavior default
        p   { {x,y,ax,ay,bx,by}, ... }
                              extra points; x,y is the offset to the evenly divided direct line between both
                              pins, which makes points follow when a node moves. a/b = curve handle in/out
        s,e { x, y }          curve handle of the start / end pin
]]

local STUB <const> = 20        -- right-angled lines leave and enter pins at least this far horizontally
local DETOUR <const> = 30
local BEND_COST <const> = 60
local CORNER <const> = 6
local SNAP <const> = 10
local MAX_LINES <const> = 150  -- no handles when more lines than this are selected

local SEARCH_STEPS <const> = 15000 -- path finding work per frame, remaining lines are done in the next frames
local LIVE_STEPS <const> = 3000    -- the same while nodes are dragged, remaining lines ignore nodes until it is dropped
local PIN_SIZE <const> = 7      -- same as PINSZ in Main/ui/Program.lua
local GRAB <const> = 8         -- how close to a line a click has to be
local DOUBLE_CLICK <const> = 0.4

local abs, min, max, sqrt = math.abs, math.min, math.max, math.sqrt
local router = package.router

---------------------------------------------------------------------------
-- Geometry (no game API in here)
---------------------------------------------------------------------------

-- directions: 1 right, 2 down, 3 left, 4 up
local function opposite(d) return (d + 1) % 4 + 1 end

-- Cheapest axis-aligned connection from q to r for every pair of start/end direction
local function section_routes(qx, qy, rx, ry)
    local best = { {}, {}, {}, {} }
    local lx, hx, ly, hy = min(qx, rx), max(qx, rx), min(qy, ry), max(qy, ry)
    local xs = { (qx + rx) / 2, qx, rx, hx + DETOUR, lx - DETOUR }
    local ys = { (qy + ry) / 2, qy, ry, hy + DETOUR, ly - DETOUR }
    local leg = {}
    for i1, x1 in ipairs(xs) do
        for iy, y1 in ipairs(ys) do
            for i2, x2 in ipairs(xs) do
                leg[1], leg[2], leg[3], leg[4], leg[5] = x1 - qx, y1 - qy, x2 - x1, ry - y1, rx - x2
                local first, last, valid = nil, nil, true
                local cost = (i1 > 1 and 4 or 0) + (iy > 1 and 4 or 0) + (i2 > 1 and 4 or 0) -- prefer centered bends
                for i = 1, 5 do
                    local d = leg[i]
                    if abs(d) >= 0.5 then
                        local dir = (i % 2 == 1) and (d > 0 and 1 or 3) or (d > 0 and 2 or 4)
                        if last and dir == opposite(last) then valid = false break end
                        if last and dir ~= last then cost = cost + BEND_COST end
                        first, last, cost = first or dir, dir, cost + abs(d)
                    end
                end
                if valid and first then
                    local old = best[first][last]
                    if not old or cost < old.cost then
                        best[first][last] = { cost = cost, x1, qy, x1, y1, x2, y1, x2, ry }
                    end
                end
            end
        end
    end
    return best
end

-- Right-angled route through all points q (q[1] = out pin, q[#q] = in pin)
-- Returns one flat coordinate list per section between neighboring points. With a list of obstacles the route
-- runs around them, or nil is returned if there is no way.
local function route_ortho(q, top_y, list, stats)
    local n = #q
    local a, b = q[1], q[n]
    local ax, bx = a[1] + STUB, b[1] - STUB

    if n == 2 and bx < ax and not list then -- going back: run above the nodes like the game does
        return { { a[1], a[2], ax, a[2], ax, top_y, bx, top_y, bx, b[2], b[1], b[2] } }
    end

    local way = { { ax, a[2] } }
    for i = 2, n - 1 do way[i] = q[i] end
    way[n] = { bx, b[2] }

    local states, history = { [1] = 0 }, {}
    for i = 1, n - 1 do
        local u, v = way[i], way[i + 1]
        local new_states, back = {}, {}
        if abs(u[1] - v[1]) < 0.5 and abs(u[2] - v[2]) < 0.5 then
            for d, cost in pairs(states) do new_states[d], back[d] = cost, { from = d, path = {} } end
        elseif list then
            new_states, back = router.search(u, v, states, list, stats)
            if not next(new_states) then return nil end
        else
            local routes = section_routes(u[1], u[2], v[1], v[2])
            for d = 1, 4 do
                local cost = states[d]
                for first = 1, 4 do
                    if cost and first ~= opposite(d) then
                        for last = 1, 4 do
                            local r = routes[first][last]
                            local c = r and cost + r.cost + (first ~= d and BEND_COST or 0)
                            if c and (not new_states[last] or c < new_states[last]) then
                                new_states[last], back[last] = c, { from = d, path = r }
                            end
                        end
                    end
                end
            end
        end
        states, history[i] = new_states, back
    end

    local dir, dir_cost
    for d = 1, 4 do
        local c = states[d]
        if c and d ~= 3 then
            if d ~= 1 then c = c + BEND_COST end
            if not dir_cost or c < dir_cost then dir, dir_cost = d, c end
        end
    end

    if list and not dir then return nil end

    local sections = {}
    for i = n - 1, 1, -1 do
        local u, v = way[i], way[i + 1]
        local s = {}
        if i == 1 then s[1], s[2] = a[1], a[2] end
        s[#s + 1] = u[1] s[#s + 1] = u[2]
        local step = dir and history[i][dir]
        if step then
            for _, c in ipairs(step.path) do s[#s + 1] = c end
            dir = step.from
        end
        s[#s + 1] = v[1] s[#s + 1] = v[2]
        if i == n - 1 then s[#s + 1] = b[1] s[#s + 1] = b[2] end
        sections[i] = s
    end
    return sections
end

-- For long lines with very many nodes in the way: one straight run above or below them
local function route_corridor(q, obstacles, way, stats)
    if #q > 2 then return nil end
    local x1, y1, x2, y2 = way[1][1], way[1][2], way[2][1], way[2][2]
    local l, r, seen, rows = min(x1, x2), max(x1, x2), {}, {}
    for _, o in ipairs(obstacles) do
        if o[3] > l and o[1] < r then
            for _, y in ipairs({ o[2] - 14, o[4] + 14 }) do
                if not seen[y] then
                    seen[y] = true
                    rows[#rows + 1] = { y, abs(y - y1) + abs(y - y2) }
                end
            end
        end
    end
    table.sort(rows, function(a, b) return a[2] < b[2] or (a[2] == b[2] and a[1] < b[1]) end)
    for i = 1, min(#rows, 20) do
        local y = rows[i][1]
        local sections = { { q[1][1], y1, x1, y1, x1, y, x2, y, x2, y2, q[2][1], y2 } }
        stats.steps = stats.steps + 100
        if router.add_hits(sections, obstacles, way, {}, {}) == 0 then return sections end
    end
end

-- Like route_ortho, but avoids running through nodes where possible
local function route_around(q, top_y, obstacles, stats)
    local simple = route_ortho(q, top_y)
    if not obstacles then return simple end
    local way = { { q[1][1] + STUB, q[1][2] } }
    for i = 2, #q - 1 do way[i] = q[i] end
    way[#q] = { q[#q][1] - STUB, q[#q][2] }

    local used, list, sections = {}, {}, simple
    for _ = 1, 10 do
        -- only nodes that are in the way are looked at, this keeps the search small
        if router.add_hits(sections, obstacles, way, used, list) == 0 then return sections end
        if #list > router.MAX_OBSTACLES then break end
        sections = route_ortho(q, top_y, list, stats)
        if not sections then break end
    end
    return route_corridor(q, obstacles, way, stats) or simple
end

-- Joins sections and drops duplicate and collinear points
local function join_sections(sections)
    local out = {}
    local function add(x, y)
        local n = #out
        if n >= 2 and abs(out[n - 1] - x) < 0.5 and abs(out[n] - y) < 0.5 then return end
        if n >= 4 then
            local px, py, lx, ly = out[n - 3], out[n - 2], out[n - 1], out[n]
            if (abs(px - lx) < 0.5 and abs(lx - x) < 0.5) or (abs(py - ly) < 0.5 and abs(ly - y) < 0.5) then
                out[n - 1], out[n] = x, y
                return
            end
        end
        out[n + 1], out[n + 2] = x, y
    end
    for _, s in ipairs(sections) do
        for i = 1, #s, 2 do add(s[i], s[i + 1]) end
    end
    return out
end

-- Straight lines with slightly rounded corners as bezier list: x,y, (c1x,c1y, c2x,c2y, x,y)...
local function polyline_to_bezier(pl)
    local res = { pl[1], pl[2] }
    local cx, cy = pl[1], pl[2]
    local function line_to(x, y)
        table.move({ cx, cy, x, y, x, y }, 1, 6, #res + 1, res)
        cx, cy = x, y
    end
    for i = 3, #pl - 3, 2 do
        local x, y = pl[i], pl[i + 1]
        local px, py, nx, ny = pl[i - 2], pl[i - 1], pl[i + 2], pl[i + 3]
        local din, dout = abs(x - px) + abs(y - py), abs(nx - x) + abs(ny - y)
        local r = min(CORNER, din / 2, dout / 2)
        line_to(x - (x - px) / din * r, y - (y - py) / din * r)
        local ex, ey = x + (nx - x) / dout * r, y + (ny - y) / dout * r
        table.move({ x, y, x, y, ex, ey }, 1, 6, #res + 1, res)
        cx, cy = ex, ey
    end
    line_to(pl[#pl - 1], pl[#pl])
    return res
end

local function polyline_middle(s)
    local total = 0
    for i = 3, #s, 2 do total = total + abs(s[i] - s[i - 2]) + abs(s[i + 1] - s[i - 1]) end
    local rest = total / 2
    for i = 3, #s, 2 do
        local len = abs(s[i] - s[i - 2]) + abs(s[i + 1] - s[i - 1])
        if len > 0 and len >= rest then
            local t = rest / len
            return s[i - 2] + (s[i] - s[i - 2]) * t, s[i - 1] + (s[i + 1] - s[i - 1]) * t
        end
        rest = rest - len
    end
    return s[1], s[2]
end

local function dist(a, b) return sqrt((a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2) end

-- Curve handles (offsets to the point) of q[i]: in x,y, out x,y
local function curve_handles(line, q, i)
    local n = #q
    if i == 1 or i == n then
        local other = q[i == 1 and 2 or n - 1]
        local len = n == 2 and (abs(q[2][1] - q[1][1]) + 200) * 0.25 or max(40, dist(q[i], other) * 0.4)
        if i == 1 then
            local s = line.s
            return 0, 0, s and s[1] or len, s and s[2] or 0
        end
        local e = line.e
        return e and e[1] or -len, e and e[2] or 0, 0, 0
    end
    local p = line.p[i - 1]
    if p.ax then return p.ax, p.ay, p.bx, p.by end
    local prev, nxt = q[i - 1], q[i + 1]
    local tx, ty = nxt[1] - prev[1], nxt[2] - prev[2]
    local len = sqrt(tx * tx + ty * ty)
    if len < 1 then tx, ty, len = 1, 0, 1 end
    local din, dout = dist(q[i], prev) / 3 / len, dist(q[i], nxt) / 3 / len
    return -tx * din, -ty * din, tx * dout, ty * dout
end

local function curve_bezier(line, q)
    local res = { q[1][1], q[1][2] }
    for i = 1, #q - 1 do
        local u, v = q[i], q[i + 1]
        local _, _, ox, oy = curve_handles(line, q, i)
        local ix, iy = curve_handles(line, q, i + 1)
        table.move({ u[1] + ox, u[2] + oy, v[1] + ix, v[2] + iy, v[1], v[2] }, 1, 6, #res + 1, res)
    end
    return res
end

local function bezier_middle(bz, i) -- middle of the i-th curve
    local o = (i - 1) * 6
    return (bz[o + 1] + 3 * bz[o + 3] + 3 * bz[o + 5] + bz[o + 7]) / 8,
           (bz[o + 2] + 3 * bz[o + 4] + 3 * bz[o + 6] + bz[o + 8]) / 8
end

local function line_points(line)
    local q = { { line.ax, line.ay } }
    for _, p in ipairs(line.p) do q[#q + 1] = { p.x, p.y } end
    q[#q + 1] = { line.bx, line.by }
    return q
end

-- Saved record -> line with absolute positions
local function load_record(rec, ax, ay, bx, by)
    local line = { ax = ax, ay = ay, bx = bx, by = by, p = {}, m = rec and rec.m, s = rec and rec.s, e = rec and rec.e }
    local pts = rec and rec.p
    local n = pts and #pts or 0
    for i = 1, n do
        local r, t = pts[i], i / (n + 1)
        line.p[i] = { x = ax + (bx - ax) * t + r.x, y = ay + (by - ay) * t + r.y, ax = r.ax, ay = r.ay, bx = r.bx, by = r.by }
    end
    return line
end

local function to_record(line)
    local n, pts = #line.p, nil
    for i, p in ipairs(line.p) do
        pts = pts or {}
        local t = i / (n + 1)
        pts[i] = {
            x = p.x - (line.ax + (line.bx - line.ax) * t), y = p.y - (line.ay + (line.by - line.ay) * t),
            ax = p.ax, ay = p.ay, bx = p.bx, by = p.by,
        }
    end
    if not (pts or line.m or line.s or line.e) then return nil end
    return { m = line.m, p = pts, s = line.s, e = line.e }
end

---------------------------------------------------------------------------
-- Connections of the open behavior
---------------------------------------------------------------------------

local function pin_key(pin)
    if not pin.inst_idx then return "start" end
    return pin.arg_idx == "next" and "next" or ("e" .. pin.arg_idx)
end

local function pin_inst(self, pin) return self.code[pin.inst_idx or 1] end

local function get_record(self, pin)
    local inst = pin_inst(self, pin)
    return inst and inst.act_lines and inst.act_lines[pin_key(pin)]
end

local function set_record(inst, key, rec)
    local lines = inst.act_lines
    if not lines then
        if not rec then return end
        lines = {}
        inst.act_lines = lines
    end
    lines[key] = rec
    if not next(lines) then inst.act_lines = nil end
end

local function is_ortho(self, rec)
    if rec and rec.m then return rec.m == "o" end
    return self.code.act_ortho and true or false
end

-- While nodes are dragged they are no children of the graph, self.act_live knows where they are:
-- { nodes = all nodes by index, moving = { [inst_idx] = { x, y } }, pins, lines, dx, dy }
local function node_at(self, idx)
    return (self.act_live and self.act_live.nodes or self.graph)[idx]
end

local function node_rect(self, node)
    local live = self.act_live
    local from = live and live.moving[node.inst_idx or 0]
    local x, y = node.x or 0, node.y or 0
    if from then x, y = from[1] + live.dx, from[2] + live.dy end
    return x, y, node.width or 200, node.height or 60
end

local function get_line(self, pin)
    if not pin.is_out or not pin.conn_id or not pin.next_idx then return nil end
    local target = node_at(self, pin.next_idx)
    if not target or not target.inpin_id then return nil end
    local ax, ay = self.draw:GetPoint(pin.pin_id)
    local bx, by = self.draw:GetPoint(target.inpin_id)
    if not ax or not bx then return nil end

    local rec = get_record(self, pin)
    local line = load_record(rec, ax, ay, bx, by)
    local source = pin.inst_idx and node_at(self, pin.inst_idx)
    line.pin, line.ortho = pin, is_ortho(self, rec)
    -- height for lines going back: between both nodes if there is room, otherwise above them
    local sy, sh, _ = 0, 60, nil
    if source then _, sy, _, sh = node_rect(self, source) end
    local _, ty, _, th = node_rect(self, target)
    line.game_top = min(sy, ty) - 25
    line.top = line.game_top
    if ty - (sy + sh) >= 20 then
        line.top = (sy + sh + ty) / 2
    elseif sy - (ty + th) >= 20 then
        line.top = (ty + th + sy) / 2
    end
    line.custom = line.ortho or #line.p > 0 or line.s or line.e
    -- shape the game uses for untouched lines
    local src_inst, dst_inst = pin.inst_idx and self.code[pin.inst_idx], self.code[pin.next_idx]
    line.game_detour = not line.custom and not ((src_inst and src_inst.nx) or dst_inst.nx) and (bx < ax or bx > ax + 300)
    return line
end

-- same colors as GetLevelColor in Main/ui/Program.lua
local LEVEL_COLORS <const> = { [2] = { "#DAC78E", "#786428" }, [3] = { "#DA8EB5", "#782851" }, [4] = { "#8EDAA9", "#287844" } }

local function line_colors(self, pin)
    local node = pin.inst_idx and node_at(self, pin.inst_idx)
    local inst = pin.inst_idx and self.code[pin.inst_idx]
    local def = inst and data.instructions[inst.op]
    local level = node and node.level
    if def and def.next then
        local arg_def = def.exec_arg
        if pin.arg_idx ~= "next" then
            local args = def.args
            if def.var_args then
                local ok, res = pcall(def.var_args, def, inst, self.code, self.library)
                args = ok and res or nil
            end
            arg_def = args and args[pin.arg_idx]
        end
        if not (arg_def and arg_def[2]) then level = (level or 1) + 1 end
    end
    if not level then return "white", "dark_gray" end
    local c = LEVEL_COLORS[level]
    if c then return c[1], c[2] end
    return "#DAA08E", "#783B28"
end

-- Where on the polyline a point lies: segment index and fraction
local function locate(poly, x, y)
    local best, seg, frac = math.huge, 1, 0
    for i = 3, #poly, 2 do
        local x1, y1, dx, dy = poly[i - 2], poly[i - 1], poly[i] - poly[i - 2], poly[i + 1] - poly[i - 1]
        local len2 = dx * dx + dy * dy
        local f = len2 > 0 and max(0, min(1, ((x - x1) * dx + (y - y1) * dy) / len2)) or 0
        local d = (x1 + dx * f - x) ^ 2 + (y1 + dy * f - y) ^ 2
        if d < best then best, seg, frac = d, i - 2, f end
    end
    return best, seg, frac
end

-- Calculates line.q (points), line.bezier and line.mid (position of the "+" of every section)
local function shape_line(line, obstacles, stats)
    local q, mid = line_points(line), {}
    line.q, line.mid = q, mid
    if line.ortho then
        local sections = line.sections or route_around(q, line.top, obstacles, stats or { steps = 0 })
        line.sections = sections
        line.poly = join_sections(sections)
        for i, s in ipairs(sections) do mid[i] = { polyline_middle(s) } end
        line.bezier = polyline_to_bezier(line.poly)
    else
        line.bezier = curve_bezier(line, q)
        for i = 1, #q - 1 do mid[i] = { bezier_middle(line.bezier, i) } end
        if line.game_detour then mid[1] = { (line.ax + line.bx) / 2, line.game_top } end
    end
end

-- Moves overlapping parallel lines apart; the "+" stay on their line
local function spread_lines(lines, obstacles)
    local ortho = {}
    for _, line in ipairs(lines) do
        if line.ortho then
            ortho[#ortho + 1] = line
            line.mid_pos = {}
            for i, m in ipairs(line.mid) do
                local _, seg, frac = locate(line.poly, m[1], m[2])
                line.mid_pos[i] = { seg, frac }
            end
        end
    end
    router.spread(ortho, obstacles)
    for _, line in ipairs(ortho) do
        local poly = line.poly
        for i, m in ipairs(line.mid_pos) do
            local s, f = m[1], m[2]
            line.mid[i] = { poly[s] + (poly[s + 2] - poly[s]) * f, poly[s + 1] + (poly[s + 3] - poly[s + 1]) * f }
        end
        line.bezier = polyline_to_bezier(poly)
    end
end
local function draw_line(self, line)
    local id = line.pin.conn_id
    if not line.fg then line.fg, line.bg = line_colors(self, line.pin) end
    self.draw:SetBezierCurves(id, line.bezier, line.bg, 6)
    self.draw:SetBezierCurves(id + 1, line.bezier, line.fg, 2)
end

local function collect_obstacles(self)
    local res, sig = {}, {}
    for i, node in ipairs(self.act_live and self.act_live.nodes or self.graph) do
        local x, y, w, h = node_rect(self, node)
        res[i] = { x, y, x + w, y + h }
        sig[i] = string.format("%d,%d,%d,%d", x // 1, y // 1, w // 1, h // 1)
    end
    return res, table.concat(sig, ";")
end

-- Calculates all lines of the behavior and draws the ones that differ from what the game has drawn.
-- Found routes are kept until a node moves. If there is too much to search the rest follows in the next frames.
local function layout_lines(self)
    local obstacles, sig = collect_obstacles(self)
    if self.act_route_sig ~= sig then self.act_route_sig, self.act_routes = sig, {} end
    local routes, lines, stats, pending = self.act_routes, {}, { steps = 0 }, false
    for _, pin in ipairs(self.pins or {}) do
        local line = get_line(self, pin)
        if line then
            lines[#lines + 1] = line
            if line.ortho then
                local key = { line.ax, line.ay, line.bx, line.by }
                for _, p in ipairs(line.p) do key[#key + 1] = p.x key[#key + 1] = p.y end
                for i, v in ipairs(key) do key[i] = string.format("%.1f", v) end
                key = table.concat(key, ",")
                line.sections = routes[key]
                line.target = self.graph[pin.next_idx]
                if line.sections or stats.steps < SEARCH_STEPS then
                    shape_line(line, obstacles, stats)
                    routes[key] = line.sections
                else
                    shape_line(line)
                    pending = true
                end
            end
        end
    end
    spread_lines(lines, obstacles)
    for _, line in ipairs(lines) do
        if line.custom then
            if not line.bezier then shape_line(line) end
            draw_line(self, line)
        end
    end
    self.act_lines, self.act_obstacles, self.act_pending = lines, obstacles, pending
end

-- Pins, lines and frames stay where they are while the game drags nodes, so they are moved along here.
-- nodes: copy of the graph's children, made before the drag started
local function begin_live(self, nodes, visual)
    local live = { nodes = nodes, moving = {}, pins = {}, lines = {}, dx = 0, dy = 0, visual = visual }
    for _, node in ipairs(visual) do
        live.moving[node.inst_idx] = { node.old_x, node.old_y }
        if node.bpnt then
            local x, y, color = self.draw:GetPoint(node.bpnt)
            if x then live.pins[#live.pins + 1] = { node.bpnt, x, y, 10, color } end
        end
    end
    for _, pin in ipairs(self.pins or {}) do
        local source = pin.inst_idx and nodes[pin.inst_idx]
        if source and live.moving[pin.inst_idx] then
            local x, y, color = self.draw:GetPoint(pin.pin_id)
            if x then live.pins[#live.pins + 1] = { pin.pin_id, x, y, PIN_SIZE, color } end
        end
        if pin.is_out and pin.conn_id and (live.moving[pin.inst_idx or 0] or live.moving[pin.next_idx or 0]) then
            live.lines[#live.lines + 1] = { pin = pin }
        end
    end
    self.act_live = live
    if self.actcanvas then
        self.actcanvas:Clear()
        self.actdraw:Reset()
    end
end

local function move_live_pins(self, dx, dy)
    for _, p in ipairs(self.act_live.pins) do self.draw:SetCircle(p[1], p[2] + dx, p[3] + dy, p[4], p[5]) end
end

-- Returns true if the dragged nodes have moved since the last call
local function update_live(self)
    local live = self.act_live
    local first = live and live.visual[1]
    if not first then return false end
    local x, y = first:GetViewportPosition(self.draw) -- nil in the first frame
    if not x then return false end
    local dx, dy = x - first.old_x, y - first.old_y
    if abs(dx - live.dx) < 0.5 and abs(dy - live.dy) < 0.5 then return false end
    live.dx, live.dy = dx, dy

    move_live_pins(self, dx, dy)
    local obstacles, stats = collect_obstacles(self), { steps = 0 }
    for _, entry in ipairs(live.lines) do
        local line = get_line(self, entry.pin)
        if line then
            line.fg, line.bg = entry.fg, entry.bg
            shape_line(line, stats.steps < LIVE_STEPS and obstacles or nil, stats)
            draw_line(self, line)
            entry.fg, entry.bg = line.fg, line.bg
        end
    end
    return true
end

-- A rewired connection starts with the default line again. Targets are compared by instruction table because
-- the indices change whenever the game sorts the program.
local function get_target(code, inst_idx, key)
    if key == "start" then return inst_idx == 1 and code[1] or nil end
    local idx = code[inst_idx][key == "next" and "next" or tonumber(key:sub(2))]
    if idx == nil then idx = inst_idx + 1 end
    return type(idx) == "number" and code[idx] or nil
end

local function drop_rewired_lines(self)
    local code, known = self.code, self.act_targets or {}
    for inst_idx, inst in ipairs(code) do
        if inst.act_lines then
            local drop = {}
            for key in pairs(inst.act_lines) do
                local target, old = get_target(code, inst_idx, key), known[inst] and known[inst][key]
                if not target or (old and old ~= target) then drop[#drop + 1] = key end
            end
            for _, key in ipairs(drop) do set_record(inst, key, nil) end
        end
    end
end

local function remember_targets(self)
    local known, code = {}, self.code
    for _, pin in ipairs(self.pins or {}) do
        local inst = pin.is_out and pin.next_idx and pin_inst(self, pin)
        if inst then
            known[inst] = known[inst] or {}
            known[inst][pin_key(pin)] = code[pin.next_idx]
        end
    end
    self.act_targets = known
end

---------------------------------------------------------------------------
-- Handles
---------------------------------------------------------------------------

local HANDLE_LAYOUT <const> = [[
	<Image width=22 height=22 color=transparent on_mouse_button_down={act_handle_down} on_mouse_button_up={act_handle_up} on_drag_start={act_handle_drag} on_drag_cancel={act_handle_drop}/>
]]

local TOOLTIPS <const> = {
    point = "Drag to move, right-click to remove",
    add   = "Drag to add a point",
    start = "Drag to bend, right-click to reset",
    stop  = "Drag to bend, right-click to reset",
    hin   = "Drag to bend, right-click to reset",
    hout  = "Drag to bend, right-click to reset",
}

local function is_active_point(self, line, i)
    local a = self.act_active
    return a and a.i == i and a.key == pin_key(line.pin) and a.inst == pin_inst(self, line.pin)
end

local function set_active_point(self, line, i)
    self.act_active = i and { i = i, key = pin_key(line.pin), inst = pin_inst(self, line.pin) } or nil
end

-- Calls fn(kind, i, x, y, anchor_x, anchor_y) for every handle of a line
local function each_handle(self, line, fn)
    local q = line.q
    for i, m in ipairs(line.mid) do fn("add", i, m[1], m[2]) end
    if not line.ortho then
        local _, _, ox, oy = curve_handles(line, q, 1)
        fn("start", 0, q[1][1] + ox, q[1][2] + oy, q[1][1], q[1][2])
        local n = #q
        local ix, iy = curve_handles(line, q, n)
        fn("stop", 0, q[n][1] + ix, q[n][2] + iy, q[n][1], q[n][2])
    end
    for i, p in ipairs(line.p) do
        if not line.ortho and is_active_point(self, line, i) then
            local hx, hy, kx, ky = curve_handles(line, q, i + 1)
            fn("hin", i, p.x + hx, p.y + hy, p.x, p.y)
            fn("hout", i, p.x + kx, p.y + ky, p.x, p.y)
        end
        fn("point", i, p.x, p.y)
    end
end

local function draw_handle(d, kind, x, y, anchor_x, anchor_y, active)
    if kind == "add" then
        d:AddCircle(x, y, 6, "dark_gray")
        d:AddLine(x - 4, y, x + 4, y, "white", 2)
        d:AddLine(x, y - 4, x, y + 4, "white", 2)
    elseif kind == "point" then
        d:AddCircle(x, y, 7, active and "yellow" or "ui_light")
    else
        d:AddLine(anchor_x, anchor_y, x, y, "yellow", 1)
        d:AddCircle(x, y, 5, "yellow")
    end
end

-- the line that was clicked last shows its handles without selecting a node
local function is_hot(self, line)
    local hot = self.act_hot
    return hot and hot.key == pin_key(line.pin) and hot.inst == pin_inst(self, line.pin)
end

local function selected_lines(self)
    local selected, res = {}, {}
    for _, node in ipairs(self.selection or {}) do if node.inst_idx then selected[node.inst_idx] = true end end
    local has_nodes = next(selected) ~= nil
    if not has_nodes and not self.act_hot then return res, false end
    for _, line in ipairs(self.act_lines or {}) do
        local pin = line.pin
        if selected[pin.inst_idx or 0] or selected[pin.next_idx] or is_hot(self, line) then res[#res + 1] = line end
    end
    return res, #res > 0 or has_nodes
end

local function rebuild_handles(self)
    if not self.actcanvas then return end
    self.actcanvas:Clear()
    self.actdraw:Reset()

    local lines, has_selection = selected_lines(self)
    local all_ortho = #lines > 0
    for _, line in ipairs(lines) do all_ortho = all_ortho and line.ortho end
    if not has_selection then all_ortho = self.code.act_ortho and true or false end
    self.btnactlines.active = all_ortho

    if #lines > MAX_LINES then return end
    for _, line in ipairs(lines) do
        if not line.bezier then shape_line(line) end
        each_handle(self, line, function(kind, i, x, y, anchor_x, anchor_y)
            draw_handle(self.actdraw, kind, x, y, anchor_x, anchor_y, is_active_point(self, line, i))
            local w = self.actcanvas:Add(HANDLE_LAYOUT, { x = x - 11, y = y - 11, tooltip = TOOLTIPS[kind] })
            w.act_line, w.act_kind, w.act_i = line, kind, i
        end)
    end
end

local function store_line(self, line)
    set_record(pin_inst(self, line.pin), pin_key(line.pin), to_record(line))
    self:Refresh()
end

local function snap_to_neighbors(self, line, i, x, y)
    local range = SNAP / (self.pan.zoom or 1)
    local prev, nxt = line.p[i - 1], line.p[i + 1]
    local best_x, best_y = range, range
    local sx, sy = x, y
    local function try(nx, ny)
        if nx and abs(nx - x) < best_x then best_x, sx = abs(nx - x), nx end
        if ny and abs(ny - y) < best_y then best_y, sy = abs(ny - y), ny end
    end
    try(prev and prev.x, prev and prev.y or line.ay) -- pins are entered horizontally, only their height matters
    try(nxt and nxt.x, nxt and nxt.y or line.by)
    return sx, sy
end

-- Moves one curve handle; the opposite one keeps its length and stays in line so the curve remains smooth
local function bend_point(line, i, kind, dx, dy)
    local p = line.p[i]
    local ax, ay, bx, by = curve_handles(line, line.q, i + 1)
    local len = sqrt(dx * dx + dy * dy)
    if len < 1 then return end
    if kind == "hin" then
        local other = sqrt(bx * bx + by * by) / len
        p.ax, p.ay, p.bx, p.by = dx, dy, -dx * other, -dy * other
    else
        local other = sqrt(ax * ax + ay * ay) / len
        p.ax, p.ay, p.bx, p.by = -dx * other, -dy * other, dx, dy
    end
end

local function update_drag(self, drag)
    if self.act_drag ~= drag then return end
    local x, y = UI.GetMousePosition(self.graph)
    if not x then return end
    local line, kind, i = drag.line, drag.kind, drag.i
    if kind == "point" then
        if line.ortho then x, y = snap_to_neighbors(self, line, i, x, y) end
        line.p[i].x, line.p[i].y = x, y
    elseif kind == "start" then
        line.s = { x - line.ax, y - line.ay }
    elseif kind == "stop" then
        line.e = { x - line.bx, y - line.by }
    else
        bend_point(line, i, kind, x - line.p[i].x, y - line.p[i].y)
    end
    line.game_detour, line.sections = nil, nil
    shape_line(line, self.act_obstacles)
    draw_line(self, line)
    -- only show the handles of the line being edited
    self.actdraw:Reset()
    each_handle(self, line, function(k, n, hx, hy, anchor_x, anchor_y)
        draw_handle(self.actdraw, k, hx, hy, anchor_x, anchor_y, is_active_point(self, line, n))
    end)
end

local function handle_up(self, w, button)
    local line, kind, i = w.act_line, w.act_kind, w.act_i
    if not line or self.act_drag then return end
    if button == "RIGHTMOUSEBUTTON" then
        if kind == "point" then
            table.remove(line.p, i)
            set_active_point(self)
        elseif kind == "start" then
            if not line.s then return end
            line.s = nil
        elseif kind == "stop" then
            if not line.e then return end
            line.e = nil
        elseif kind == "hin" or kind == "hout" then
            local p = line.p[i]
            if not p.ax then return end
            p.ax, p.ay, p.bx, p.by = nil, nil, nil, nil
        else
            return
        end
        store_line(self, line)
    elseif kind == "point" then
        set_active_point(self, line, i)
        self.act_handles_dirty = true
    end
end

local function begin_drag(self, line, kind, i, x, y)
    if kind == "add" then
        table.insert(line.p, i, { x = x, y = y })
        kind = "point"
    end
    if kind == "point" then set_active_point(self, line, i) end
    self.act_hot = { key = pin_key(line.pin), inst = pin_inst(self, line.pin) }
    local drag = { line = line, kind = kind, i = i }
    self.act_drag = drag
    return UI.New("Spacer", { act_line_drag = true, every_frame_update = function() update_drag(self, drag) end })
end

local function end_drag(self, was_aborted)
    local drag = self.act_drag
    self.act_drag = nil
    if not drag then return end
    if was_aborted then self:Refresh(true) else store_line(self, drag.line) end
end

local function handle_drag(self, w, is_click_drag)
    local line, kind, i = w.act_line, w.act_kind, w.act_i
    if is_click_drag or not line then return end
    local mid = line.mid[i]
    return begin_drag(self, line, kind, i, mid and mid[1], mid and mid[2])
end

local function handle_drop(self, w, visual, was_aborted) end_drag(self, was_aborted) end

---------------------------------------------------------------------------
-- Grabbing a line directly: drag = new point, click = show handles, double-click = default line
---------------------------------------------------------------------------

-- Flat polyline per section, only used to find the line below the mouse
local function outline(line)
    if line.outline then return line.outline end
    if not line.bezier then shape_line(line) end
    local res = {}
    if line.ortho then
        res[1] = line.poly
    elseif line.game_detour then
        local ax, ay, bx, by, top = line.ax, line.ay, line.bx, line.by, line.game_top
        res[1] = { ax, ay, ax + 25, ay, ax + 25, top, bx - 25, top, bx - 25, by, bx, by }
    else
        local bz = line.bezier
        for s = 1, (#bz - 2) // 6 do
            local o, pl = (s - 1) * 6, {}
            for n = 0, 16 do
                local t = n / 16
                local a, b, c, d = (1 - t) ^ 3, 3 * t * (1 - t) ^ 2, 3 * t * t * (1 - t), t ^ 3
                pl[#pl + 1] = a * bz[o + 1] + b * bz[o + 3] + c * bz[o + 5] + d * bz[o + 7]
                pl[#pl + 1] = a * bz[o + 2] + b * bz[o + 4] + c * bz[o + 6] + d * bz[o + 8]
            end
            res[s] = pl
        end
    end
    line.outline = res
    return res
end

-- Returns the line at x,y and the number of the section between two points
local function find_line(self, x, y)
    local best, found, section = (GRAB / min(1, self.pan.zoom or 1)) ^ 2, nil, nil
    for _, line in ipairs(self.act_lines or {}) do
        for s, pl in ipairs(outline(line)) do
            local d = locate(pl, x, y)
            if d < best then best, found, section = d, line, s end
        end
    end
    if found and found.ortho then
        local nearest = math.huge -- sections are stored before lines were spread, the closest one is the right one
        for s, pl in ipairs(found.sections) do
            local d = locate(pl, x, y)
            if d < nearest then nearest, section = d, s end
        end
    end
    return found, section
end

local function reset_line(self, line)
    if #line.p == 0 and not line.s and not line.e then return end
    line.p, line.s, line.e = {}, nil, nil
    store_line(self, line)
end

local function is_double_click(self, last, inst, key)
    return last and last.inst == inst and last.key == key and (self.act_time or 0) - last.time < DOUBLE_CLICK
end

-- Having a handler keeps the click away from the graph (selection, instruction menu).
-- The second click of a double-click can land on the "+" that has just appeared.
local function handle_down(self, w, button)
    local line = w.act_line
    if button ~= "LEFTMOUSEBUTTON" or w.act_kind ~= "add" or not line then return end
    if is_double_click(self, self.act_press, pin_inst(self, line.pin), pin_key(line.pin)) then
        self.act_press = nil
        reset_line(self, line)
    end
end

local function press_graph(self)
    local x, y = UI.GetMousePosition(self.graph)
    local last, now = self.act_press, self.act_time or 0
    self.act_press = nil
    local line, section
    if x then line, section = find_line(self, x, y) end
    self.act_handles_dirty = true
    if not line then self.act_hot = nil return end

    local inst, key = pin_inst(self, line.pin), pin_key(line.pin)
    self.act_hot = { inst = inst, key = key }
    if is_double_click(self, last, inst, key) then reset_line(self, line) return end

    self.act_press = { line = line, section = section, x = x, y = y, inst = inst, key = key, time = now }
end

-- Removes the points and handles of all lines leaving an instruction, returns true if there were any
local function clear_points(inst)
    local changed, keys = false, {}
    for key in pairs(inst.act_lines or {}) do keys[#keys + 1] = key end
    for _, key in ipairs(keys) do
        local rec = inst.act_lines[key]
        if rec.p or rec.s or rec.e then
            changed = true
            set_record(inst, key, rec.m and { m = rec.m } or nil)
        end
    end
    return changed
end
---------------------------------------------------------------------------
-- Mode button: lines of the selected nodes, or the whole behavior without a selection
---------------------------------------------------------------------------

local function toggle_mode(self)
    local lines, has_selection = selected_lines(self)
    if has_selection then
        if #lines == 0 then return end
        local all_ortho = true
        for _, line in ipairs(lines) do all_ortho = all_ortho and line.ortho end
        local behavior_ortho = self.code.act_ortho and true or false
        for _, line in ipairs(lines) do
            line.m = nil
            if behavior_ortho == all_ortho then line.m = all_ortho and "c" or "o" end
            set_record(pin_inst(self, line.pin), pin_key(line.pin), to_record(line))
        end
    else
        self.code.act_ortho = not self.code.act_ortho or nil
        for _, inst in ipairs(self.code) do
            local keys = {}
            for key in pairs(inst.act_lines or {}) do keys[#keys + 1] = key end
            for _, key in ipairs(keys) do
                local rec = inst.act_lines[key]
                rec.m = nil
                if not next(rec) then set_record(inst, key, nil) end
            end
        end
    end
    self:Refresh()
end

---------------------------------------------------------------------------
-- Self test of the geometry, only run with DEBUG
---------------------------------------------------------------------------

local function self_test()
    local failed, checks = 0, 0
    local function check(ok, what, n)
        checks = checks + 1
        if not ok then failed = failed + 1 if failed < 10 then print("[AdvancedCodingTools] FAILED", what, n) end end
    end
    local seed = 7
    local function rnd(lo, hi) seed = (seed * 1103515245 + 12345) % 2147483648 return lo + (seed // 65536) % (hi - lo + 1) end
    for n = 1, 400 do
        local line = { ax = 0, ay = 0, bx = rnd(-600, 900), by = rnd(-400, 400), p = {}, ortho = true, top = -450 }
        for i = 1, n % 5 do line.p[i] = { x = rnd(-8, 12) * 50, y = rnd(-6, 6) * 50 } end
        local q = line_points(line)
        local pl = join_sections(route_ortho(q, line.top))
        for i = 3, #pl, 2 do
            check(abs(pl[i] - pl[i - 2]) < 0.5 or abs(pl[i + 1] - pl[i - 1]) < 0.5, "segment is not horizontal/vertical", n)
        end
        check(pl[3] > pl[1] and pl[#pl - 1] > pl[#pl - 3], "pins are not connected from the right side", n)
        for _, p in ipairs(q) do
            local hit
            for i = 3, #pl, 2 do
                hit = hit or (p[1] >= min(pl[i], pl[i - 2]) - 1 and p[1] <= max(pl[i], pl[i - 2]) + 1
                    and p[2] >= min(pl[i + 1], pl[i - 1]) - 1 and p[2] <= max(pl[i + 1], pl[i - 1]) + 1)
            end
            check(hit, "route misses a point", n)
        end
        local copy = load_record(to_record(line), 0, 0, line.bx, line.by)
        local moved = load_record(to_record(line), 30, 40, line.bx + 30, line.by + 40)
        for i, p in ipairs(line.p) do
            check(abs(copy.p[i].x - p.x) < 0.01 and abs(copy.p[i].y - p.y) < 0.01, "record does not restore a point", n)
            check(abs(moved.p[i].x - p.x - 30) < 0.01 and abs(moved.p[i].y - p.y - 40) < 0.01, "point does not follow", n)
        end
        for _, ortho in ipairs({ true, false }) do
            line.ortho = ortho
            shape_line(line)
            local bz, finite = line.bezier, true
            for _, v in ipairs(bz) do finite = finite and v == v and abs(v) < 1e6 end
            check(finite and #bz % 6 == 2 and #line.mid == #q - 1, "invalid curve data", n)
            check(abs(bz[#bz - 1] - line.bx) < 1 and abs(bz[#bz] - line.by) < 1, "curve does not end at the pin", n)
        end
    end
    local no_way = 0
    for n = 1, 200 do
        local obstacles = {}
        for c = 0, 4 do for r = 0, 3 do
            if rnd(1, 3) > 1 then
                local x, y = 120 + c * 300 + rnd(0, 40), r * 220 - 300 + rnd(0, 60)
                obstacles[#obstacles + 1] = { x, y, x + 200, y + rnd(60, 140) }
            end
        end end
        local line = { ax = 0, ay = rnd(-200, 300), bx = 1700, by = rnd(-200, 300), p = {}, ortho = true, top = -450 }
        if n % 2 == 0 then line.p[1] = { x = 85 + 300 * rnd(1, 4), y = rnd(-300, 400) } end
        shape_line(line, obstacles)
        local free = router.add_hits(line.sections, obstacles, line.q, {}, {}) == 0
        if not free then no_way = no_way + 1 end
        local pl = line.poly
        for i = 3, #pl, 2 do
            check(abs(pl[i] - pl[i - 2]) < 0.5 or abs(pl[i + 1] - pl[i - 1]) < 0.5, "detour is not horizontal/vertical", n)
        end
    end
    check(no_way <= 2, "lines run through nodes", no_way)

    local row = {}
    for i = 1, 60 do row[i] = { i * 280, 0, i * 280 + 240, 100 + i % 5 * 20 } end
    local long = { ax = 240, ay = 50, bx = 280 * 61, by = 50, p = {}, ortho = true, top = -60 }
    shape_line(long, row)
    check(router.add_hits(long.sections, row, long.q, {}, {}) == 0, "long line runs through nodes", 0)

    local a = { poly = { 0, 0, 50, 0, 50, 100, 100, 100 }, q = { {}, {} }, target = 1 }
    local b = { poly = { 0, 20, 50, 20, 50, 80, 100, 80 }, q = { {}, {} }, target = 2 }
    router.spread({ a, b }, {})
    check(abs(a.poly[3] - b.poly[3]) >= 9 and b.poly[3] == b.poly[5], "parallel lines overlap", b.poly[3])
    print("[AdvancedCodingTools] geometry self test:", checks, "checks,", failed, "failed")
end

---------------------------------------------------------------------------
-- Hooks used by ui.lua
---------------------------------------------------------------------------

package.lines = {
    self_test = self_test,
    clear_points = clear_points,
    toggle_mode = toggle_mode,
    node_at = node_at,
    node_rect = node_rect,
    update_live = update_live,

    PAN_MARKER = "<Draw id=drawdrag/>",
    PAN_LAYOUT = "<Draw id=actdraw/><Canvas id=actcanvas/>",

    patch_class = function(cls)
        cls.act_handle_down, cls.act_handle_up = handle_down, handle_up
        cls.act_handle_drag, cls.act_handle_drop = handle_drag, handle_drop
        cls.on_click_act_lines = toggle_mode

        -- wrap the original functions only once, also across hot reloads
        for _, name in ipairs({ "Refresh", "ModifySelection", "every_frame_update", "graph_on_mouse_button_down",
            "graph_on_drag_start", "graph_on_drop", "graph_on_drag_cancel", "node_on_drag_start", "graph_on_drag_over" }) do
            local key = "act_orig_" .. name
            if not cls[key] then cls[key] = cls[name] end
        end

        cls.Refresh = function(self, rebuild_only, ...)
            self.act_drag, self.act_press, self.act_live = nil, nil, nil
            if not rebuild_only then drop_rewired_lines(self) end -- before the undo step is stored
            cls.act_orig_Refresh(self, rebuild_only, ...)
            remember_targets(self)
            layout_lines(self)
            self.act_handles_dirty = true
        end

        cls.ModifySelection = function(self, node, ...)
            self.act_handles_dirty = true
            if node then self.act_hot = nil end
            return cls.act_orig_ModifySelection(self, node, ...)
        end

        cls.graph_on_mouse_button_down = function(self, pan, button, ...)
            local res = cls.act_orig_graph_on_mouse_button_down(self, pan, button, ...)
            if button == "LEFTMOUSEBUTTON" then press_graph(self) end
            return res
        end

        cls.graph_on_drag_start = function(self, pan, is_click_drag, ...)
            local press = self.act_press
            if press and not is_click_drag then
                self.act_press = nil
                return begin_drag(self, press.line, "add", press.section, press.x, press.y)
            end
            return cls.act_orig_graph_on_drag_start(self, pan, is_click_drag, ...)
        end

        cls.node_on_drag_start = function(self, node, ...)
            local nodes = {}
            for i, n in ipairs(self.graph) do nodes[i] = n end
            local visual, no_animation = cls.act_orig_node_on_drag_start(self, node, ...)
            if visual and visual.program_drag_node then begin_live(self, nodes, visual) end -- not when copying with Ctrl
            return visual, no_animation
        end

        -- the game looks for the closest pin to connect to and expects the pins of dragged nodes at their old place
        cls.graph_on_drag_over = function(self, ...)
            local live = self.act_live
            if live then move_live_pins(self, 0, 0) end
            local res = cls.act_orig_graph_on_drag_over(self, ...)
            if live then move_live_pins(self, live.dx, live.dy) end
            return res
        end

        cls.graph_on_drop = function(self, pan, payload, visual, ...)
            if visual and visual.act_line_drag then end_drag(self) return end
            return cls.act_orig_graph_on_drop(self, pan, payload, visual, ...)
        end

        cls.graph_on_drag_cancel = function(self, payload, visual, was_aborted, ...)
            if visual and visual.act_line_drag then end_drag(self, was_aborted) return end
            return cls.act_orig_graph_on_drag_cancel(self, payload, visual, was_aborted, ...)
        end

        cls.every_frame_update = function(self, dt, ...)
            self.act_time = (self.act_time or 0) + (dt or 0)
            -- the graph misses nodes while the game drags some of them
            if self.act_pending and not self.act_drag and not self.act_live and #self.graph >= #self.code then
                layout_lines(self)
                self.act_handles_dirty = true
            end
            if self.act_handles_dirty and not self.act_drag and not self.act_live then
                self.act_handles_dirty = false
                rebuild_handles(self)
            end
            return cls.act_orig_every_frame_update(self, dt, ...)
        end
    end,
}
