local package = ...
--[[ Right-angled routing around nodes and spreading of overlapping lines. No game API in here.

    Obstacles are rectangles { l, t, r, b }. Directions: 1 right, 2 down, 3 left, 4 up.
]]

local MARGIN <const> = 14      -- wanted distance to nodes
local TOUCH <const> = 4        -- closer than this counts as running through a node
local BEND_COST <const> = 60
local MAX_OBSTACLES <const> = 40
local LANE <const> = 10        -- distance between parallel lines

local abs, min, max = math.abs, math.min, math.max

local function opposite(d) return (d + 1) % 4 + 1 end

-- Does the axis-aligned segment run through the rectangle grown by m?
local function segment_hits(x1, y1, x2, y2, o, m)
    return max(x1, x2) > o[1] - m + 0.5 and min(x1, x2) < o[3] + m - 0.5
        and max(y1, y2) > o[2] - m + 0.5 and min(y1, y2) < o[4] + m - 0.5
end

-- Distance to keep from an obstacle so that no way point is inside; nil if a way point is on the node itself
local function usable_margin(o, way, wanted)
    local m = wanted
    for _, p in ipairs(way) do
        local d = max(o[1] - p[1], p[1] - o[3], o[2] - p[2], p[2] - o[4])
        if d <= 0.5 then return nil end
        m = min(m, d)
    end
    return m
end

-- Adds all obstacles hit by the sections to the list, returns the number of new ones.
-- The first and last coordinate are the pins, they sit on the border of their own node.
local function add_hits(sections, obstacles, way, used, list)
    local added = 0
    for si, s in ipairs(sections) do
        local from, to = (si == 1 and 5 or 3), (si == #sections and #s - 2 or #s)
        for i = from, to, 2 do
            local x1, y1, x2, y2 = s[i - 2], s[i - 1], s[i], s[i + 1]
            if abs(x1 - x2) > 0.5 or abs(y1 - y2) > 0.5 then
                for _, o in ipairs(obstacles) do
                    if not used[o] and segment_hits(x1, y1, x2, y2, o, TOUCH) then
                        local touch = usable_margin(o, way, TOUCH)
                        if touch and segment_hits(x1, y1, x2, y2, o, touch) then
                            used[o] = true
                            list[#list + 1] = { o[1], o[2], o[3], o[4], usable_margin(o, way, MARGIN) }
                            added = added + 1
                        end
                    end
                end
            end
        end
    end
    return added
end

local function sorted_unique(values)
    table.sort(values)
    local res = {}
    for _, v in ipairs(values) do
        if #res == 0 or v - res[#res] > 0.01 then res[#res + 1] = v end
    end
    return res
end

local function index_of(values, v)
    for i, x in ipairs(values) do if abs(x - v) <= 0.01 then return i end end
end

-- Shortest path with few bends from u to v (Dijkstra on the grid spanned by the obstacle borders).
-- states[d] = cost of arriving at u in direction d. Returns the same for v plus { from, path } per direction.
local function search(u, v, states, list, stats)
    local xs, ys = { u[1], v[1], (u[1] + v[1]) / 2 }, { u[2], v[2], (u[2] + v[2]) / 2 }
    for _, o in ipairs(list) do
        local m = o[5]
        xs[#xs + 1], xs[#xs + 2] = o[1] - m, o[3] + m
        ys[#ys + 1], ys[#ys + 2] = o[2] - m, o[4] + m
    end
    xs, ys = sorted_unique(xs), sorted_unique(ys)
    local nx, ny = #xs, #ys

    -- edges (i,j)-(i+1,j) and (i,j)-(i,j+1) running through an obstacle
    local hblock, vblock = {}, {}
    for _, o in ipairs(list) do
        local m = o[5]
        local l, t, r, b = o[1] - m + 0.5, o[2] - m + 0.5, o[3] + m - 0.5, o[4] + m - 0.5
        for i = 1, nx do
            local x, x2 = xs[i], xs[i + 1]
            local in_h, in_v = x2 and x2 > l and x < r, x > l and x < r
            if in_h or in_v then
                for j = 1, ny do
                    local y, y2 = ys[j], ys[j + 1]
                    if in_h and y > t and y < b then hblock[i * ny + j] = true end
                    if in_v and y2 and y2 > t and y < b then vblock[i * ny + j] = true end
                end
            end
        end
    end

    -- binary heap of { cost, key }; key = ((i * ny + j) * 4 + d)
    local heap_cost, heap_key, heap_size = {}, {}, 0
    local function push(cost, key)
        heap_size = heap_size + 1
        local i = heap_size
        while i > 1 do
            local p = i // 2
            if heap_cost[p] <= cost then break end
            heap_cost[i], heap_key[i] = heap_cost[p], heap_key[p]
            i = p
        end
        heap_cost[i], heap_key[i] = cost, key
    end
    local function pop()
        local cost, key = heap_cost[1], heap_key[1]
        local last_cost, last_key = heap_cost[heap_size], heap_key[heap_size]
        heap_size = heap_size - 1
        local i = 1
        while true do
            local c = i * 2
            if c > heap_size then break end
            if c < heap_size and heap_cost[c + 1] < heap_cost[c] then c = c + 1 end
            if heap_cost[c] >= last_cost then break end
            heap_cost[i], heap_key[i] = heap_cost[c], heap_key[c]
            i = c
        end
        if heap_size > 0 then heap_cost[i], heap_key[i] = last_cost, last_key end
        return cost, key
    end

    local best, parent, done = {}, {}, {}
    local start, goal = index_of(xs, u[1]) * ny + index_of(ys, u[2]), index_of(xs, v[1]) * ny + index_of(ys, v[2])
    for d, cost in pairs(states) do
        local key = start * 4 + d - 1
        best[key] = cost
        push(cost, key)
    end

    local new_states, back, limit = {}, {}, math.huge
    while heap_size > 0 do
        local cost, key = pop()
        if cost > limit then break end
        if not done[key] then
            done[key] = true
            stats.steps = stats.steps + 1
            local cell, d = key // 4, key % 4 + 1
            if cell == goal then
                if not new_states[d] then
                    local rev, k = {}, key
                    while parent[k] do
                        rev[#rev + 1] = k // 4
                        k = parent[k]
                    end
                    local path = {}
                    for n = #rev, 1, -1 do
                        local c = rev[n] - 1
                        path[#path + 1] = xs[c // ny]
                        path[#path + 1] = ys[c % ny + 1]
                    end
                    new_states[d], back[d] = cost, { from = k % 4 + 1, path = path }
                    limit = min(limit, cost + 3 * BEND_COST)
                end
            else
                local c = cell - 1
                local i, j = c // ny, c % ny + 1
                for nd = 1, 4 do
                    if nd ~= opposite(d) then
                        local ni, nj, free = i, j, false
                        if nd == 1 then ni, free = i + 1, i < nx and not hblock[i * ny + j]
                        elseif nd == 3 then ni, free = i - 1, i > 1 and not hblock[(i - 1) * ny + j]
                        elseif nd == 2 then nj, free = j + 1, j < ny and not vblock[i * ny + j]
                        else nj, free = j - 1, j > 1 and not vblock[i * ny + j - 1] end
                        if free then
                            local ncost = cost + abs(xs[ni] - xs[i]) + abs(ys[nj] - ys[j]) + (nd ~= d and BEND_COST or 0)
                            local nkey = (ni * ny + nj) * 4 + nd - 1
                            if not done[nkey] and (not best[nkey] or ncost < best[nkey]) then
                                best[nkey], parent[nkey] = ncost, key
                                push(ncost, nkey)
                            end
                        end
                    end
                end
            end
        end
    end
    return new_states, back
end

-- Spreads segments of different lines that lie on top of each other. Lines with the same target may overlap.
-- lines: { poly = flat coordinates, q = fixed points, target = any }
local function spread(lines, obstacles)
    local used = { {}, {} } -- per orientation: occupied segments in buckets of their fixed coordinate

    local function register(axis, c, lo, hi, line)
        local bucket = c // LANE
        local list = used[axis][bucket]
        if not list then list = {} used[axis][bucket] = list end
        list[#list + 1] = { c, lo, hi, line }
    end
    local function is_free(axis, c, lo, hi, line)
        for bucket = c // LANE - 1, c // LANE + 1 do
            for _, s in ipairs(used[axis][bucket] or {}) do
                if s[4] ~= line and s[4].target ~= line.target and abs(s[1] - c) < LANE - 1 and s[2] < hi - 4 and lo < s[3] - 4 then
                    return false
                end
            end
        end
        return true
    end

    local movable = {}
    for _, line in ipairs(lines) do
        local pl = line.poly
        local count = #pl // 2
        for k = 1, count - 1 do
            local i = k * 2 - 1
            local x1, y1, x2, y2 = pl[i], pl[i + 1], pl[i + 2], pl[i + 3]
            local vertical = abs(x1 - x2) < 0.5
            local fixed = k == 1 or k == count - 1
            for n = 2, #line.q - 1 do
                local p = line.q[n]
                fixed = fixed or segment_hits(x1, y1, x2, y2, { p[1], p[2], p[1], p[2] }, 2)
            end
            if fixed then
                if vertical then register(1, x1, min(y1, y2), max(y1, y2), line) else register(2, y1, min(x1, x2), max(x1, x2), line) end
            else
                movable[#movable + 1] = { line = line, i = i, vertical = vertical, first = k == 2, last = k == count - 2 }
            end
        end
    end

    for _, seg in ipairs(movable) do
        local line, i = seg.line, seg.i
        local pl = line.poly
        local axis, a, b = 1, i, i + 1 -- a: index of the shared coordinate, b: index of the running one
        if not seg.vertical then axis, a, b = 2, i + 1, i end
        local c, lo, hi = pl[a], min(pl[b], pl[b + 2]), max(pl[b], pl[b + 2])
        local before, after = pl[a - 2], pl[a + 4]

        local function allowed(nc)
            -- neighbor segments must keep their direction and some length
            if (nc - before) * (c - before) <= 0 or abs(nc - before) < (seg.first and 8 or 4) then return false end
            if (after - nc) * (after - c) <= 0 or abs(after - nc) < (seg.last and 8 or 4) then return false end
            local x1, y1, x2, y2 = nc, lo, nc, hi
            if axis == 2 then x1, y1, x2, y2 = lo, nc, hi, nc end
            for _, o in ipairs(obstacles) do
                if segment_hits(x1, y1, x2, y2, o, TOUCH) then return false end
            end
            return true
        end

        if not is_free(axis, c, lo, hi, line) then
            for n = 1, 8 do
                local nc = c + (n % 2 == 1 and 1 or -1) * ((n + 1) // 2) * LANE
                if is_free(axis, nc, lo, hi, line) and allowed(nc) then
                    pl[a], pl[a + 2], c = nc, nc, nc
                    break
                end
            end
        end
        register(axis, c, lo, hi, line)
    end
end

package.router = {
    MAX_OBSTACLES = MAX_OBSTACLES,
    add_hits = add_hits,
    search = search,
    spread = spread,
}
