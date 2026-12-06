-- Claude limits as lines, one per account: the share used, where an even pace would be by now, and where the pace so
-- far lands at the reset. A pure model, the widget views and their cards, and the CSS that draws them: the lines are
-- pseudo-elements of the bar style's `.wg-bar`, moved by custom properties this module writes into a style sheet.
local config = require("./config")
local M = {}

local MIN_E = 0.05 -- before 5% of a window is gone (15 min of 5h, 8 h of a week) its pace is mostly noise
local TIGHT = 0.9
local LINES = 2 -- the bar and the card draw this many accounts; the card's text lists every one

export type Metrics = { u: number, e: number, p: number?, left: number?, out: number?, verdict: string }
export type Account = { name: string, [string]: any }

-- `title` names the window in the widget's name (the card's head); `label` is the bar's short form.
M.WINDOWS = {
	{ key = "five", id = "5h", label = "5h", title = "5h" },
	{ key = "week", id = "week", label = "wk", title = nil },
	{ key = "fable", id = "fable", label = "Fable", title = "Fable" },
}

function M.title(w: { [string]: any }): string
	return w.title or config.labels.ln_week
end

local function hm(mins: number): string
	if mins >= 1440 then
		return string.format("%dd%02dh", mins // 1440, (mins % 1440) // 60)
	end
	return if mins >= 60 then string.format("%dh%02dm", mins // 60, mins % 60) else string.format("%dm", mins)
end

local function pct(f: number): number
	return math.floor(f * 100 + 0.5)
end

-- One window of one account. `e` is the share of the window gone, `p` the share used at the reset if the average
-- pace since the window opened holds, `out` the minutes until that pace uses it all.
function M.metrics(u: number, reset_ms: number?, dur_ms: number?, now: number): Metrics
	local m: Metrics = { u = u, e = 0, p = nil, left = nil, out = nil, verdict = "ok" }
	if reset_ms and dur_ms and dur_ms > 0 then
		m.left = math.max(0, math.floor((reset_ms / 1000 - now) / 60))
		m.e = math.clamp((now * 1000 - (reset_ms - dur_ms)) / dur_ms, 0, 1)
		if m.e >= MIN_E then
			m.p = u / m.e
		end
	end
	if u >= 1 then
		m.verdict = "locked"
	elseif m.p and m.p >= 1 then
		m.verdict = "out"
		m.out = math.floor(m.e * (dur_ms :: number) * (1 - u) / u / 60000)
	elseif m.p and m.p >= TIGHT then
		m.verdict = "tight"
	end
	return m
end

export type Row = { account: Account, m: Metrics }
export type Window = { id: string, label: string, rows: { Row } }

-- Per window, the accounts that have it, in omp's order.
function M.model(accounts: { Account }, now: number): { Window }
	local out: { Window } = {}
	for _, w in M.WINDOWS do
		local win: Window = { id = w.id, label = w.label, rows = {} }
		for _, a in accounts do
			local u = a[w.key]
			if type(u) == "number" then
				table.insert(win.rows, { account = a, m = M.metrics(u, a[w.key .. "_reset"], a[w.key .. "_dur"], now) })
			end
		end
		if #win.rows > 0 then
			table.insert(out, win)
		end
	end
	return out
end

local TONE = { ok = nil, tight = "warn", out = "error", locked = "error" }
local RANK = { ok = 0, tight = 1, out = 2, locked = 2 }

-- Two rows per account, share used and reset then what the pace says, and the dashboard's button last.
local function card_rows(win: Window): { any }
	local L = config.labels
	local rows = {}
	for i, r in win.rows do
		local m = r.m
		local used = string.format(L.ln_used, pct(m.u)) .. if m.left then " · " .. string.format(L.ln_resets, hm(m.left)) else ""
		table.insert(rows, { id = "u" .. i, label = r.account.name, text = used, tone = TONE[m.verdict] })
		local say
		if m.verdict == "locked" then
			say = string.format(L.ln_locked, hm(m.left or 0))
		elseif m.verdict == "out" then
			say = string.format(L.ln_out, hm(m.out :: number), hm(math.max(0, (m.left or 0) - (m.out :: number))))
		elseif m.p then
			say = string.format(if m.verdict == "tight" then L.ln_tight else L.ln_ok, pct(m.p))
		else
			say = L.ln_early
		end
		table.insert(rows, { id = "p" .. i, text = say, tone = if m.verdict == "ok" then "muted" else TONE[m.verdict] })
	end
	table.insert(rows, { id = "panel", text = L.ln_panel, actions = { { id = "open", label = L.ln_open } } })
	return rows
end

-- What one account's line draws, as the custom properties the base sheet reads.
local function slot(k: number, m: Metrics): string
	local color = if m.verdict == "locked" then "--ou-locked"
		elseif m.verdict == "out" then "--ou-out"
		elseif m.verdict == "tight" then "--ou-tight"
		else "--ou-ok"
	local u = math.clamp(m.u, 0, 1)
	local p = math.clamp(m.p or u, u, 1)
	return string.format(
		"--on%d: 1; --u%d: %.4f; --p%d: %.4f; --e%d: %.4f; --c%d: var(%s); --pv%d: var(%s);",
		k, k, u, k, p, k, m.e, k, color, k, if m.verdict == "out" then "--ou-cut" else "--ou-pv"
	)
end

-- Every line widget's view (`line-<window>`) and the sheet with their values: the same custom properties on the
-- widget in the bar and on its card, so both draw the same lines.
function M.render(wins: { Window }): ({ [string]: any }, string)
	local views: { [string]: any } = {}
	local css: { string } = {}
	for wi, win in wins do
		local vars = { string.format("--n: %d; --d: %dms;", math.min(#win.rows, LINES), (wi - 1) * 45) }
		local shares, worst, most = {}, 0, 0
		for k, r in win.rows do
			if k <= LINES then
				table.insert(vars, slot(k, r.m))
			end
			table.insert(shares, tostring(pct(r.m.u)))
			worst = math.max(worst, RANK[r.m.verdict])
			most = math.max(most, r.m.u)
		end
		local id = "line-" .. win.id
		-- "5h 40 · 25%": every share in omp's order, the lines' order; the tone is the worst verdict's.
		views[id] = {
			text = win.label .. " " .. table.concat(shares, " · ") .. "%",
			tone = if worst == 2 then "error" elseif worst == 1 then "warn" else nil,
			icon = "provider-anthropic",
			value = math.clamp(most, 0, 1),
			card = card_rows(win),
		}
		local body = table.concat(vars, " ")
		table.insert(css, string.format("#widgetbar .wg[data-widget='omp-usage/%s'], .wgc[data-widget='omp-usage/%s'] { %s }", id, id, body))
	end
	return views, table.concat(css, "\n")
end

-- The base sheet: colors from the design system, line geometry, and the spring every move uses. `spring(286ms, 0.2)`
-- in 425 ms is the design system's `--e-move` (snappy, 1.5% past the target): Tern has no `linear()` easing, and the
-- lab measured the two curves 0.04% of the move apart.
local MOVE = "425ms spring(286ms, 0.2)"
local FAST = "180ms cubic-bezier(0.23, 1, 0.32, 1)"
local CLAUDE = "#d97757"

function M.base_css(motion: boolean): string
	local W = "#widgetbar .wg[data-widget^='omp-usage/line-']"
	local C = ".wgc[data-widget^='omp-usage/line-']"
	local move = if motion then string.format("transition: clip-path %s, background-color %s;", MOVE, FAST) else ""
	local function enter(delay: string): string
		return if motion then string.format("animation: omp-usage-line-in %s backwards; animation-delay: %s;", MOVE, delay) else ""
	end
	local lines = {
		"@keyframes omp-usage-line-in { from { clip-path: inset(0 100% 0 0 round 2px); } }",
		W .. ", " .. C .. " {"
			.. " --ou-ok: #6fd08c; --ou-tight: #f2d64b; --ou-out: #f5a340; --ou-locked: #ff6b6b;"
			.. " --ou-pv: rgb(91 177 254 / 0.55);"
			.. " --ou-cut: repeating-linear-gradient(90deg, #ff6b6b 0 3px, transparent 3px 5px);"
			.. " --ou-track: rgb(237 241 245 / 0.1); --ou-band: rgb(237 241 245 / 0.16); --ou-tick: rgb(232 237 243 / 0.9); }",
		-- The logo first, then the lines, then the text.
		W .. " .wg-ico { order: -2; color: " .. CLAUDE .. "; }",
		C .. " .wgc-ico { color: " .. CLAUDE .. "; }",
		W .. " .wg-v { font-variant-numeric: tabular-nums;"
			.. (if motion then " -stencil-text-effect: numeric; -stencil-text-duration: 280ms; -stencil-text-blur: 3px; -stencil-text-offset: 0 6px;" else "")
			.. " }",
		-- Two lines of 3 px with 2 px between, or one of 4 px, centered in a 12 px rail: room for the pace ticks.
		W .. " { --h: calc(5px - var(--n, 1) * 1px); --y1: calc((12px - var(--n, 1) * var(--h) - (var(--n, 1) - 1) * 2px) / 2); --y2: calc(var(--y1) + var(--h) + 2px); }",
		W .. " .wg-bar { order: -1; position: relative; width: 64px; height: 12px; overflow: visible; border-radius: 0; background-color: transparent;"
			.. " background-image: linear-gradient(var(--ou-tick), var(--ou-tick)), linear-gradient(var(--ou-band), var(--ou-band)), linear-gradient(var(--ou-track), var(--ou-track)),"
			.. " linear-gradient(var(--ou-tick), var(--ou-tick)), linear-gradient(var(--ou-band), var(--ou-band)), linear-gradient(var(--ou-track), var(--ou-track));"
			.. " background-repeat: no-repeat;"
			.. " background-size: 1.5px calc(var(--h) + 4px), calc(var(--e1, 0) * 100%) var(--h), 100% var(--h),"
			.. " calc(var(--on2, 0) * 1.5px) calc(var(--h) + 4px), calc(var(--on2, 0) * var(--e2, 0) * 100%) var(--h), calc(var(--on2, 0) * 100%) var(--h);"
			.. " background-position: calc(var(--e1, 0) * 100%) calc(var(--y1) - 2px), 0 var(--y1), 0 var(--y1),"
			.. " calc(var(--e2, 0) * 100%) calc(var(--y2) - 2px), 0 var(--y2), 0 var(--y2);"
			.. (if motion then " transition: transform " .. MOVE .. ";" else "")
			.. " }",
		-- Thicker under the pointer, and while its card is pinned open.
		W .. ":hover .wg-bar, " .. W .. ".open .wg-bar { transform: scaleY(1.35); }",
		W .. " .wg-fill { position: absolute; left: 0; top: 0; width: 100%; height: 100%; clip-path: none; background: none; border-radius: 0; transition: none; }",
		W .. " .wg-bar::before, " .. W .. " .wg-bar::after, " .. W .. " .wg-fill::before, " .. W .. " .wg-fill::after {"
			.. " content: ''; position: absolute; left: 0; width: 100%; height: var(--h); border-radius: 2px; }",
		W .. " .wg-bar::before { top: var(--y1); background-color: var(--c1); clip-path: inset(0 calc(100% - var(--u1, 0) * 100%) 0 0 round 2px); " .. move .. " " .. enter("var(--d, 0ms)") .. " }",
		W .. " .wg-bar::after { top: var(--y1); background: var(--pv1); clip-path: inset(0 calc(100% - var(--p1, 0) * 100%) 0 calc(var(--u1, 0) * 100%) round 2px); " .. move .. " " .. enter("var(--d, 0ms)") .. " }",
		W .. " .wg-fill::before { top: var(--y2); opacity: var(--on2, 0); background-color: var(--c2); clip-path: inset(0 calc(100% - var(--u2, 0) * 100%) 0 0 round 2px); " .. move .. " " .. enter("calc(var(--d, 0ms) + 45ms)") .. " }",
		W .. " .wg-fill::after { top: var(--y2); opacity: var(--on2, 0); background: var(--pv2); clip-path: inset(0 calc(100% - var(--p2, 0) * 100%) 0 calc(var(--u2, 0) * 100%) round 2px); " .. move .. " " .. enter("calc(var(--d, 0ms) + 45ms)") .. " }",
	}
	-- In the card, each account's first row (rows 1 and 3) carries its line under the text, at the card's width.
	for k = 1, LINES do
		local row = string.format("%s .wgc-plugin-row:nth-child(%d)", C, 2 * k - 1)
		local delay = string.format("%dms", 60 + (k - 1) * 45)
		table.insert(lines, string.format("%s { position: relative; padding-bottom: calc(var(--on%d, 0) * 7px);", row, k)
			.. " background-image: linear-gradient(var(--ou-tick), var(--ou-tick)), linear-gradient(var(--ou-band), var(--ou-band)), linear-gradient(var(--ou-track), var(--ou-track));"
			.. " background-repeat: no-repeat;"
			.. string.format(" background-size: calc(var(--on%d, 0) * 1.5px) 10px, calc(var(--on%d, 0) * var(--e%d, 0) * 100%%) 4px, calc(var(--on%d, 0) * 100%%) 4px;", k, k, k, k)
			.. string.format(" background-position: calc(var(--e%d, 0) * 100%%) 100%%, 0 calc(100%% - 3px), 0 calc(100%% - 3px); }", k))
		table.insert(lines, row .. "::before, " .. row .. "::after { content: ''; position: absolute; left: 0; width: 100%; bottom: 3px; height: 4px; border-radius: 2px; }")
		table.insert(lines, string.format("%s::before { background-color: var(--c%d); clip-path: inset(0 calc(100%% - var(--u%d, 0) * 100%%) 0 0 round 2px); %s %s }",
			row, k, k, move, enter(delay)))
		table.insert(lines, string.format("%s::after { background: var(--pv%d); clip-path: inset(0 calc(100%% - var(--p%d, 0) * 100%%) 0 calc(var(--u%d, 0) * 100%%) round 2px); %s %s }",
			row, k, k, k, move, enter(delay)))
	end
	return table.concat(lines, "\n")
end

return M
