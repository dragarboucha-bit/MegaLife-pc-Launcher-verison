script_name('MegaLife_Carry')
script_author('MegaLife')
script_version('1')

-- Carried / dragged player, his own screen (PC): his body lies on the shoulder of the player who holds him,
-- as everybody else sees it. Same work as MegaAttach.cpp in the Mega Life mobile client.
-- Server: gamemodes/Modules/Interact/CarryDrag.pwn. Packet 252: action 1 = attach, 0 = let go; answer: action 2.
-- Without this script the body stays on the ground behind that player.

local ffi = require 'ffi'
local PKT = 252
local att, off, holding = nil, false, false

local function u8(bs) return raknetBitStreamReadInt8(bs) % 256 end
local function u16(bs) return raknetBitStreamReadInt16(bs) % 65536 end
local function good(v, max) return v == v and math.abs(v) <= max end

function onReceivePacket(id, bs)
	if id ~= PKT then return end
	raknetBitStreamResetReadPointer(bs)
	local action = u8(bs)
	if action == PKT then action = u8(bs) end
	local target = u16(bs)
	if action == 0 then
		att = nil
		off = true                      -- done in main(), not inside the network event
	elseif action == 1 then
		local a = { target = target, holder = u16(bs) }
		a.x, a.y, a.z = raknetBitStreamReadFloat(bs), raknetBitStreamReadFloat(bs), raknetBitStreamReadFloat(bs)
		a.rot, a.walk = raknetBitStreamReadFloat(bs), u8(bs)
		if a.holder < 1004 and good(a.x, 5) and good(a.y, 5) and good(a.z, 5) and good(a.rot, 720) then att = a end
	end
	return false
end

local function ack(target)
	local bs = raknetNewBitStream()
	raknetBitStreamWriteInt8(bs, PKT)
	raknetBitStreamWriteInt8(bs, 2)
	raknetBitStreamWriteInt16(bs, target)
	raknetSendBitStream(bs)
	raknetDeleteBitStream(bs)
end

local function matrixOf(ped)
	local p = getCharPointer(ped)
	if p == 0 then return nil end
	local m = readMemory(p + 0x14, 4, false)
	if m == 0 then return nil end
	return ffi.cast('float*', m), p
end

-- gravity: CPhysical flags (+0x40) bit 1. Speed: +0x44 (3 floats)
local function physics(p, on)
	local f = ffi.cast('uint32_t*', p + 0x40)
	if on then f[0] = bit.bor(f[0], 2) else f[0] = bit.band(f[0], bit.bnot(2)) end
	local v = ffi.cast('float*', p + 0x44)
	v[0], v[1], v[2] = 0, 0, 0
end

local function release()
	off = false
	if not holding then return end
	holding = false
	local _, p = matrixOf(PLAYER_PED)
	if p then physics(p, true) end
	setCharCollision(PLAYER_PED, true)
end

local function step()
	local a = att
	if not a then return end
	if isCharInAnyCar(PLAYER_PED) or isCharDead(PLAYER_PED) then return release() end
	local ok, ped = sampGetCharHandleBySampPlayerId(a.holder)
	if not ok or not doesCharExist(ped) or isCharInAnyCar(ped) then return release() end
	local hm = matrixOf(ped)
	local mm, me = matrixOf(PLAYER_PED)
	if not hm or not mm then return end
	local fx, fy = hm[4], hm[5]                               -- forward of the player who holds
	local l = math.sqrt(fx * fx + fy * fy)
	if l < 0.001 then return end
	fx, fy = fx / l, fy / l
	local rx, ry = fy, -fx                                    -- right
	if not a.told then
		a.told = true
		ack(a.target)                                         -- from now on the server leaves this body alone
	end
	if not holding then
		holding = true
		setCharCollision(PLAYER_PED, false)
	end
	local h = math.atan2(-fx, fy) + math.rad(a.rot)
	setCharHeading(PLAYER_PED, math.deg(h) % 360)
	local c, s = math.cos(h), math.sin(h)
	mm[0], mm[1], mm[2] = c, s, 0
	mm[4], mm[5], mm[6] = -s, c, 0
	mm[8], mm[9], mm[10] = 0, 0, 1
	mm[12] = hm[12] + rx * a.x + fx * a.y
	mm[13] = hm[13] + ry * a.x + fy * a.y
	mm[14] = hm[14] + a.z
	physics(me, false)
	if a.walk == 0 and not isCharPlayingAnim(PLAYER_PED, 'DROWN') and os.clock() - (a.anim or -1) > 0.5 then
		a.anim = os.clock()
		taskPlayAnim(PLAYER_PED, 'DROWN', 'PED', 4.0, false, false, false, true, -1)
	end
end

function main()
	if not isSampLoaded() or not isSampfuncsLoaded() then return end
	while not isSampAvailable() do wait(100) end
	while true do
		wait(0)
		if att and sampGetGamestate() ~= 3 then att = nil off = true end   -- not connected any more
		if off then pcall(release) end
		if att and not pcall(step) then att = nil off = true end
	end
end

function onScriptTerminate(s)
	if s == thisScript() then pcall(release) end
end
