script_name('MegaLife_Tab')
script_author('MegaLife')
script_version('5')

-- Mega Life TAB: replaces the SA-MP scoreboard.
-- Columns: Name, ID (= the UID, never changes), Level, Ping (no session ID). The server sends score = UID * 1000 + level (0 = masked).
-- TAB opens / closes it (ESC closes too). The SA-MP scoreboard is kept closed.

local imgui = require 'mimgui'
local ffi = require 'ffi'
local vk = { TAB = 0x09, ESC = 0x1B }

local show = imgui.new.bool(false)
local search = imgui.new.char[32]()
local rows, online, myId = {}, 0, -1
local lastScan = 0
local fontBig, fontMain

local C = {
	bg     = imgui.ImVec4(0.055, 0.063, 0.086, 0.96),
	panel  = imgui.ImVec4(0.086, 0.098, 0.133, 1.00),
	row    = imgui.ImVec4(0.110, 0.122, 0.165, 1.00),
	me     = imgui.ImVec4(0.130, 0.300, 0.420, 1.00),
	accent = imgui.ImVec4(0.133, 0.827, 0.933, 1.00),
	gold   = imgui.ImVec4(0.984, 0.749, 0.141, 1.00),
	text   = imgui.ImVec4(0.945, 0.961, 0.976, 1.00),
	dim    = imgui.ImVec4(0.580, 0.639, 0.722, 1.00),
	green  = imgui.ImVec4(0.290, 0.871, 0.502, 1.00),
	red    = imgui.ImVec4(0.973, 0.443, 0.443, 1.00),
}

local function scale()
	local _, h = getScreenResolution()
	return math.max(0.75, h / 1080)
end

imgui.OnInitialize(function()
	local io = imgui.GetIO()
	io.IniFilename = nil
	local s = scale()
	local ranges = io.Fonts:GetGlyphRangesCyrillic()
	local f1 = getFolderPath(0x14) .. '\\arialbd.ttf'
	local f2 = getFolderPath(0x14) .. '\\arial.ttf'
	if doesFileExist(f1) and doesFileExist(f2) then
		fontMain = io.Fonts:AddFontFromFileTTF(f2, math.floor(17 * s), nil, ranges)
		fontBig = io.Fonts:AddFontFromFileTTF(f1, math.floor(26 * s), nil, ranges)
	end
	local st = imgui.GetStyle()
	st.WindowRounding = 14 * s
	st.ChildRounding = 10 * s
	st.FrameRounding = 8 * s
	st.ScrollbarRounding = 8 * s
	st.WindowBorderSize = 0
	st.ScrollbarSize = 8 * s
	st.WindowPadding = imgui.ImVec2(18 * s, 16 * s)
	st.ItemSpacing = imgui.ImVec2(8 * s, 6 * s)
	local col = st.Colors
	col[imgui.Col.WindowBg] = C.bg
	col[imgui.Col.ChildBg] = C.panel
	col[imgui.Col.FrameBg] = C.row
	col[imgui.Col.FrameBgHovered] = C.row
	col[imgui.Col.FrameBgActive] = C.row
	col[imgui.Col.Text] = C.text
	col[imgui.Col.TextDisabled] = C.dim
	col[imgui.Col.ScrollbarBg] = imgui.ImVec4(0, 0, 0, 0)
	col[imgui.Col.ScrollbarGrab] = imgui.ImVec4(0.25, 0.28, 0.36, 1)
	col[imgui.Col.Separator] = imgui.ImVec4(0.18, 0.20, 0.27, 1)
end)

local function argbToVec(c)
	local r = bit.band(bit.rshift(c, 16), 0xFF) / 255
	local g = bit.band(bit.rshift(c, 8), 0xFF) / 255
	local b = bit.band(c, 0xFF) / 255
	return imgui.ImVec4(r, g, b, 1)
end

-- scores and pings of the other players only come when the client asks for them (the SA-MP scoreboard
-- does it while it is open): RPC 155 with no data
local lastAsk = 0
local function askScores()
	if os.clock() - lastAsk < 2.0 then return end
	lastAsk = os.clock()
	local bs = raknetNewBitStream()
	raknetSendRpc(155, bs)
	raknetDeleteBitStream(bs)
end

local function scan()
	askScores()
	rows, online = {}, 0
	local ok, id = sampGetPlayerIdByCharHandle(PLAYER_PED)
	myId = ok and id or -1
	for i = 0, 1003 do
		if i == myId or sampIsPlayerConnected(i) then
			local score = sampGetPlayerScore(i)
			local r = {
				id = i,
				name = sampGetPlayerNickname(i) or '?',
				ping = sampGetPlayerPing(i) or 0,
				color = argbToVec(sampGetPlayerColor(i) or 0xFFFFFFFF),
				masked = score <= 0,
				-- score = UID * 1000 + level; an older server sends the UID only (score < 1000)
				uid = (score >= 1000) and math.floor(score / 1000) or score,
				level = (score >= 1000) and (score % 1000) or nil,
			}
			rows[#rows + 1] = r
			online = online + 1
		end
	end
end

local function pingColor(p)
	if p < 80 then return C.green elseif p < 160 then return C.gold end
	return C.red
end

imgui.OnFrame(function() return show[0] end, function(self)
	local s = scale()
	local sw, sh = getScreenResolution()
	local w, h = 720 * s, 560 * s
	imgui.SetNextWindowPos(imgui.ImVec2(sw / 2, sh / 2), imgui.Cond.Always, imgui.ImVec2(0.5, 0.5))
	imgui.SetNextWindowSize(imgui.ImVec2(w, h), imgui.Cond.Always)
	imgui.Begin('##megatab', show, imgui.WindowFlags.NoDecoration + imgui.WindowFlags.NoMove + imgui.WindowFlags.NoSavedSettings)

	-- header
	if fontBig then imgui.PushFont(fontBig) end
	imgui.TextColored(C.accent, 'MEGA')
	imgui.SameLine(0, 6 * s)
	imgui.Text('LIFE')
	if fontBig then imgui.PopFont() end
	imgui.SameLine(w - 230 * s)
	imgui.BeginGroup()
	imgui.TextColored(C.dim, 'Players online')
	imgui.TextColored(C.green, string.format('%d', online))
	imgui.EndGroup()

	imgui.PushItemWidth(-1)
	imgui.InputTextWithHint('##search', 'Search name or ID...', search, 32)
	imgui.PopItemWidth()
	imgui.Spacing()

	-- columns
	local cx = { 0, 22 * s, 380 * s, 505 * s, 605 * s }
	local function headerCell(x, t) imgui.SetCursorPosX(x); imgui.TextColored(C.dim, t) end
	headerCell(cx[2], 'PLAYER'); imgui.SameLine()
	headerCell(cx[3], 'ID'); imgui.SameLine(); headerCell(cx[4], 'LEVEL'); imgui.SameLine(); headerCell(cx[5], 'PING')
	-- accent line under the header
	local hp = imgui.GetCursorScreenPos()
	imgui.GetWindowDrawList():AddRectFilled(hp, imgui.ImVec2(hp.x + w - 36 * s, hp.y + 2 * s), imgui.GetColorU32Vec4(C.accent), 1 * s)
	imgui.Dummy(imgui.ImVec2(0, 6 * s))

	imgui.BeginChild('##list', imgui.ImVec2(0, -28 * s), false)
	local q = ffi.string(search):lower()
	local dl = imgui.GetWindowDrawList()
	local rowH = 30 * s
	for _, r in ipairs(rows) do
		local hay = (r.name .. ' ' .. (r.masked and '' or r.uid)):lower()
		if q == '' or hay:find(q, 1, true) then
			local p = imgui.GetCursorScreenPos()
			local ww = imgui.GetWindowWidth()
			local x2 = p.x + ww - 12 * s
			dl:AddRectFilled(p, imgui.ImVec2(x2, p.y + rowH - 3 * s),
				imgui.GetColorU32Vec4(r.id == myId and C.me or C.row), 8 * s)
			-- colour strip of the player on the left
			dl:AddRectFilled(imgui.ImVec2(p.x, p.y), imgui.ImVec2(p.x + 4 * s, p.y + rowH - 3 * s), imgui.GetColorU32Vec4(r.color), 8 * s)
			local ty = imgui.GetCursorPosY() + (rowH - imgui.GetTextLineHeight()) / 2 - 1
			local function cell(x, col, t) imgui.SetCursorPos(imgui.ImVec2(x, ty)); imgui.TextColored(col, t) end
			cell(cx[2], r.color, r.name)
			if r.id == myId then imgui.SameLine(0, 8 * s); imgui.TextColored(C.accent, 'YOU') end
			if r.masked then
				cell(cx[3], C.dim, 'Masked'); cell(cx[4], C.dim, '-')
			else
				cell(cx[3], C.accent, '#' .. tostring(r.uid))
				-- level pill
				local lt = r.level and ('Lv ' .. tostring(r.level)) or '-'
				local tw = imgui.CalcTextSize(lt).x
				local py = p.y + 5 * s
				dl:AddRectFilled(imgui.ImVec2(p.x + cx[4] - 6 * s, py), imgui.ImVec2(p.x + cx[4] + tw + 6 * s, p.y + rowH - 8 * s),
					imgui.GetColorU32Vec4(imgui.ImVec4(0.984, 0.749, 0.141, 0.16)), 10 * s)
				cell(cx[4], C.gold, lt)
			end
			-- ping bars
			local pc = pingColor(r.ping)
			local bars = (r.ping < 80) and 3 or ((r.ping < 160) and 2 or 1)
			for b = 1, 3 do
				local bx = p.x + cx[5] - 22 * s + (b - 1) * 5 * s
				local bh = (3 + b * 3) * s
				local by = p.y + rowH / 2 + 6 * s
				dl:AddRectFilled(imgui.ImVec2(bx, by - bh), imgui.ImVec2(bx + 3 * s, by),
					imgui.GetColorU32Vec4(b <= bars and pc or imgui.ImVec4(0.3, 0.33, 0.4, 1)), 1 * s)
			end
			cell(cx[5], pc, tostring(r.ping))
			imgui.SetCursorPosY(ty - (rowH - imgui.GetTextLineHeight()) / 2 + 1 + rowH)
		end
	end
	imgui.EndChild()
	imgui.TextColored(C.dim, 'TAB / ESC to close   -   discord.gg/cygVHTvHU')
	imgui.End()
end)

function main()
	while not isSampAvailable() do wait(100) end
	while true do
		wait(0)
		-- the SA-MP scoreboard stays closed
		if sampIsScoreboardOpen() then sampToggleScoreboard(false) end
		if isKeyJustPressed(vk.TAB) and not sampIsChatInputActive() and not sampIsDialogActive()
		and not isSampfuncsConsoleActive() then
			show[0] = not show[0]
			if show[0] then scan(); lastScan = os.clock() end
		end
		if show[0] then
			if isKeyJustPressed(vk.ESC) then show[0] = false end
			if os.clock() - lastScan > 1.0 then scan(); lastScan = os.clock() end
		end
	end
end
