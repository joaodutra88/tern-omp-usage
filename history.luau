-- Dashboard data: hourly usage series from `omp usage --history --json` and cost totals from the days the
-- window half records in tern.kv. No tern calls, so tests/history_test.luau runs it directly.
local M = {}

-- omp's provider ids as people know them.
local NAMES = {
	anthropic = "Claude",
	["openai-codex"] = "Codex",
	["google-antigravity"] = "Gemini",
	["xai-oauth"] = "xAI",
	["opencode-go"] = "OpenCode Go",
}

function M.name(provider: string): string
	return NAMES[provider] or provider
end

-- Short names for the windows the plugin has always shown, in this order; any other limit shows omp's label.
local SHORT = {
	{ "anthropic:5h", "5h" },
	{ "anthropic:7d", "wk" },
	{ "anthropic:7d:fable", "Fable" },
	{ "openai-codex:primary", "5h" },
	{ "openai-codex:secondary", "wk" },
}
local RANK = { anthropic = 1, ["openai-codex"] = 2 }

-- The providers in the history with their limits: Claude, Codex, then the rest by name, each limit as
-- `{ id, label }`. A label two limits of one provider share (Gemini's 5h and weekly) gets omp's window name; a
-- label and window seen already (Antigravity reports its shared Claude & GPT quota once per model family) is left out.
function M.groups(entries: { any }): { { name: string, limits: { { id: string, label: string } } } }
	local providers: { [string]: { ids: { string }, label: { [string]: string }, window: { [string]: string } } } = {}
	for _, e in entries do
		local id = e.limitId
		local provider = if type(e.provider) == "string" then e.provider elseif type(id) == "string" then string.match(id, "^([^:]+):") else nil
		if type(id) == "string" and provider then
			local p = providers[provider] or { ids = {}, label = {}, window = {} }
			providers[provider] = p
			if not p.label[id] then
				table.insert(p.ids, id)
				p.label[id] = if type(e.label) == "string" then e.label else id
				p.window[id] = if type(e.windowLabel) == "string" then e.windowLabel else ""
			end
		end
	end
	local order: { string } = {}
	for provider in providers do
		table.insert(order, provider)
	end
	table.sort(order, function(a, b)
		local ra, rb = RANK[a] or 99, RANK[b] or 99
		return if ra ~= rb then ra < rb else M.name(a) < M.name(b)
	end)
	local out = {}
	for _, provider in order do
		local p = providers[provider]
		local limits = {}
		for _, pair in SHORT do
			if p.label[pair[1]] then
				table.insert(limits, { id = pair[1], label = pair[2] })
			end
		end
		local uses: { [string]: number } = {}
		for _, id in p.ids do
			uses[p.label[id]] = (uses[p.label[id]] or 0) + 1
		end
		local seen: { [string]: boolean } = {}
		for _, id in p.ids do
			local known = false
			for _, pair in SHORT do
				known = known or pair[1] == id
			end
			local label = p.label[id]
			label = if uses[label] > 1 and p.window[id] ~= "" then label .. " · " .. p.window[id] else label
			if not known and not seen[label] then
				seen[label] = true
				table.insert(limits, { id = id, label = label })
			end
		end
		table.insert(out, { name = M.name(provider), limits = limits })
	end
	return out
end

-- Per limit id, one `{ account, points }` per account in the order the history first saw it, points
-- `{ hour start (epoch s), used fraction }` oldest first. Only accountId, limitId, usedFraction and recordedAt are
-- read (entries also carry emails); each hour keeps the account's last reading, `account` nil when omp has no id.
function M.account_series(entries: { any }): { [string]: { { account: string?, points: { { number } } } } }
	local by: { [string]: { order: { string }, hours: { [string]: { [number]: { number } } } } } = {}
	for _, e in entries do
		local f, at = e.usedFraction, e.recordedAt
		if type(e.limitId) == "string" and type(f) == "number" and type(at) == "number" then
			local acct = if type(e.accountId) == "string" then e.accountId else ""
			local l = by[e.limitId] or { order = {}, hours = {} }
			by[e.limitId] = l
			if not l.hours[acct] then
				l.hours[acct] = {}
				table.insert(l.order, acct)
			end
			local hour = at // 3600000
			local last = l.hours[acct][hour]
			if not last or at >= last[2] then
				l.hours[acct][hour] = { f, at }
			end
		end
	end
	local out = {}
	for id, l in by do
		local list = {}
		for _, acct in l.order do
			local hours: { number } = {}
			for h in l.hours[acct] do
				table.insert(hours, h)
			end
			table.sort(hours)
			local points: { { number } } = {}
			for _, h in hours do
				table.insert(points, { h * 3600, l.hours[acct][h][1] })
			end
			table.insert(list, { account = if acct ~= "" then acct else nil, points = points })
		end
		out[id] = list
	end
	return out
end

local function cost_of(d: any): number
	return if type(d) == "table" and type(d.cost) == "number" then d.cost else 0
end

-- Cost today, over the last 7 days (today included) and this calendar month, plus the last 7 days oldest first
-- as `{ "MM-DD", cost }`. `days` maps "YYYY-MM-DD" (local) to `{ tokens, cost }`.
function M.costs(days: { [string]: any }, now: number): { today: number, week: number, month: number, last7: { { any } } }
	local month = os.date("%Y-%m", now) :: string
	local r = { today = 0, week = 0, month = 0, last7 = {} }
	for key, d in days do
		if string.sub(key, 1, 7) == month then
			r.month += cost_of(d)
		end
	end
	for i = 6, 0, -1 do
		local t = now - i * 86400
		local cost = cost_of(days[os.date("%Y-%m-%d", t) :: string])
		r.week += cost
		table.insert(r.last7, { os.date("%m-%d", t), cost })
		if i == 0 then
			r.today = cost
		end
	end
	return r
end

-- Tokens since Monday (local), today included, from the same `days`.
function M.week_tokens(days: { [string]: any }, now: number): number
	local since_monday = ((os.date("*t", now) :: any).wday + 5) % 7 -- Monday 0 … Sunday 6
	local total = 0
	for i = 0, since_monday do
		local d = days[os.date("%Y-%m-%d", now - i * 86400) :: string]
		total += if type(d) == "table" and type(d.tokens) == "number" then d.tokens else 0
	end
	return total
end

local AVG = { "avgTokensPerSecond", "avgTtft", "cacheRate", "cacheSavings" }

local function n(x: any): number
	return if type(x) == "number" then x else 0
end

-- Adds one reply's requests to `acc`, and its averages weighted by them; `averaged` turns the sums back.
local function weigh(acc: { [string]: any }, from: { [string]: any })
	local reqs = n(from.totalRequests)
	acc.totalRequests = (acc.totalRequests or 0) + reqs
	for _, k in AVG do
		if type(from[k]) == "number" then
			acc[k] = (acc[k] or 0) + from[k] * reqs
		end
	end
end

local function averaged(acc: { [string]: any }): { [string]: any }
	for _, k in AVG do
		if acc[k] then
			acc[k] = if acc.totalRequests > 0 then acc[k] / acc.totalRequests else nil
		end
	end
	return acc
end

-- One `omp stats --json` reply out of every profile's: hours and models added up, speed, latency and cache rates
-- averaged by requests, the earliest first request. One reply comes back as it is.
function M.merge_stats(replies: { any }): any?
	if #replies <= 1 then
		return replies[1]
	end
	local hours: { [number]: { [string]: number } } = {}
	local series: { { [string]: number } } = {}
	local models: { [string]: { [string]: any } } = {}
	local rows: { { [string]: any } } = {}
	local overall: { [string]: any } = {}
	local first: number? = nil
	for _, r in replies do
		for _, b in (if type(r.timeSeries) == "table" then r.timeSeries else {}) do
			local at = type(b) == "table" and b.timestamp
			if type(at) == "number" then
				local h = hours[at]
				if not h then
					h = { timestamp = at, tokens = 0, cost = 0, requests = 0 }
					hours[at] = h
					table.insert(series, h)
				end
				h.tokens += n(b.tokens)
				h.cost += n(b.cost)
				h.requests += n(b.requests)
			end
		end
		for _, m in (if type(r.byModel) == "table" then r.byModel else {}) do
			if type(m) == "table" and type(m.model) == "string" then
				local key = m.model .. "\0" .. tostring(m.provider)
				local acc = models[key]
				if not acc then
					acc = { model = m.model, provider = m.provider, totalCost = 0 }
					models[key] = acc
					table.insert(rows, acc)
				end
				acc.totalCost += n(m.totalCost)
				weigh(acc, m)
			end
		end
		if type(r.overall) == "table" then
			weigh(overall, r.overall)
			local f = r.overall.firstTimestamp
			if type(f) == "number" and (not first or f < first) then
				first = f
			end
		end
	end
	table.sort(series, function(a, b)
		return a.timestamp < b.timestamp
	end)
	for _, acc in rows do
		averaged(acc)
	end
	overall = averaged(overall)
	overall.firstTimestamp = first
	return { overall = overall, timeSeries = series, byModel = rows }
end

return M
