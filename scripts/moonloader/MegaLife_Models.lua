script_name('MegaLife_Models')
script_author('MegaLife')
local SCRIPT = '19'
script_version(SCRIPT)

-- Custom vehicles, skins and objects with their own number (PC, SA-MP 0.3.7 R1, GTA SA 1.0 US). Does nothing on a server without it.
-- The server (components/megalife.so) says which vehicle / player is which custom model. This script adds the model to the game
-- as a new one (copy of the settings of the GTA model, own .dff / .txd) and gives it to that vehicle / player. No GTA model is replaced.
--   files : MegaModels\<file>.dff and .txd in the game folder, <file> = the name in custom_models.txt; without them the
--           files with this name inside models\gta3.img (the launcher puts the Mega Life models there)
--   log   : moonloader\MegaLife_Models.log
--   map   : MegaModels\megamap.dat = the fixed objects of the map; this script puts the near ones into the game, the server does not send them
-- Protocol: top of component/megalife.cpp.

local ffi = require 'ffi'
if jit then jit.off(true, true) end                  -- only calls into the game: nothing to gain, less to go wrong

local MLP, VERSION = 249, 8                   -- 3: draws custom objects too (the server sends their number only from 3), 4: custom weapons (message 6), 5: tells the server what works here (report), 6: photos of the phone, 7: moves the phone, 8: camera from his eyes
local DIR = 'MegaModels\\'
local CAR, SKIN, OBJ, WEAPON = 1, 2, 3, 4
local list, models, pending = {}, {}, {}             -- id -> { kind, base, file }, id -> new model number, vehicle -> { id, tries }
local skins, tried = {}, {}                          -- player -> custom skin (0 = back to the GTA one), id -> { n = tries, at = time of the next one }
local bad, broken, off = {}, {}, nil                 -- id -> why it cannot be shown, part of the script -> errors, why nothing works here
local weapons, weaponsOff, weaponGeometry = {}, {}, {}   -- player -> custom weapon, player -> frames left to give the GTA model back, geometry -> id
local drives, handlings = {}, {}                     -- id -> { ride, top, accel }, id -> own handling
local hello, toLoad, helloAt, gotList = false, false, 0, false
local hellos, nextHello = 0, nil                    -- times sent on this connection, time of the next one
local logFile
local LOG_MAX = 400000                               -- bytes: a bigger log starts again

local function log(...)
	if not logFile then
		local path = getWorkingDirectory() .. '\\MegaLife_Models.log'
		logFile = io.open(path, 'a')
		if logFile and (logFile:seek('end') or 0) > LOG_MAX then logFile:close() logFile = io.open(path, 'w') end
	end
	if logFile then logFile:write(os.date('[%H:%M:%S] '), string.format(...), '\n') logFile:flush() end      -- flushed: the last line is what ran before a crash
end

-- An error in one part (one vehicle, one player) must not stop the whole script: it did, and everything went back to the GTA models until
-- the next start of the game. true = done with this one.
local function try(part, f, ...)
	local n = broken[part] or 0
	if n >= 100 then return true end                    -- this part stays off, the others go on
	local good, a = pcall(f, ...)
	if good then return a end
	broken[part] = n + 1
	if n < 3 then log('ERROR in %s: %s', part, tostring(a)) end
	return true
end

-- ---- game (addresses checked in gta_sa.exe 1.0 US) -----------------------------------------------------------
ffi.cdef [[ void *VirtualAlloc(void *a, size_t n, uint32_t type, uint32_t protect);
            int VirtualProtect(void *a, size_t n, uint32_t protect, uint32_t *old); ]]
local function fn(t, a) return ffi.cast(t, a) end
local game = {
	AddTxdSlot      = fn('int(__cdecl*)(const char*)', 0x731C80),
	FindTxdSlot     = fn('int(__cdecl*)(const char*)', 0x731850),
	LoadTxd         = fn('uint8_t(__cdecl*)(int, void*)', 0x731DD0),
	AddTxdRef       = fn('void(__cdecl*)(int)', 0x731A00),
	SetCurrentTxd   = fn('void(__cdecl*)(int)', 0x7319C0),
	PushCurrentTxd  = fn('void(__cdecl*)()', 0x7316A0),
	PopCurrentTxd   = fn('void(__cdecl*)()', 0x7316B0),
	RwStreamOpen    = fn('void*(__cdecl*)(int, int, const void*)', 0x7ECEF0),
	RwStreamClose   = fn('int(__cdecl*)(void*, void*)', 0x7ECE20),
	LoadClumpFile   = fn('uint8_t(__cdecl*)(void*, uint32_t)', 0x5372D0),
	LoadAtomicFile  = fn('uint8_t(__cdecl*)(void*, uint32_t)', 0x5371F0),
	ColModelInit    = fn('void*(__thiscall*)(void*)', 0x40FB60),
	LoadCollision   = fn('void(__cdecl*)(const char*, void*)', 0x537580),                                    -- the oldest kind ("COLL"), from its radius on
	WorldRemove     = fn('void(__cdecl*)(void*)', 0x563280),
	WorldAdd        = fn('void(__cdecl*)(void*)', 0x563220),
	InitGearRatios  = fn('void(__thiscall*)(void*)', 0x6D0460),
	AudioTerminate  = fn('void(__thiscall*)(void*)', 0x4FB8C0),
	AudioInitialise = fn('void(__thiscall*)(void*, void*)', 0x4F7670),
	RwTextureDestroy = fn('int(__cdecl*)(void*)', 0x7F3820),
	GetFirstAtomic  = fn('uint32_t(__cdecl*)(uint32_t)', 0x734820),
	RpClumpClone    = fn('uint32_t(__cdecl*)(uint32_t)', 0x749F70),
	Malloc          = fn('uint32_t(__cdecl*)(uint32_t)', 0x72F420),                                          -- CMemoryMgr::Malloc
	GetSeats        = fn('uint32_t(__cdecl*)(int)', 0x4C89B0),                                               -- passengers of a GTA vehicle
	RpClumpDestroy  = fn('int(__cdecl*)(uint32_t)', 0x74A310),
}
local infos   = ffi.cast('uint32_t*', 0xA9B0C8)      -- CModelInfo::ms_modelInfoPtrs[20000]
local STREAM  = 0x8E4CC0                             -- CStreaming::ms_aInfoForModel, 20 bytes each
local INFO_SIZE = { 0x308, 0x44, 0x24, 0x28 }        -- CVehicleModelInfo, CPedModelInfo, objects (atomic 0x20, damage / time / clump 0x24), CWeaponModelInfo
local VT_AUTO, VT_BIKE = 0x871120, 0x871360
local function u8p(a) return ffi.cast('uint8_t*', a) end
local function u16p(a) return ffi.cast('uint16_t*', a) end
local function u32p(a) return ffi.cast('uint32_t*', a) end
local function f32p(a) return ffi.cast('float*', a) end

local function supported()
	return u8p(0x5372D7)[0] == 0x8B and u32p(0x5372DA)[0] == 0xA9B0C8 and u32p(VT_AUTO + 48 * 4)[0] == 0x6A65D0
end

-- objects: LoadAtomicFile reads CModelInfo::ms_modelInfoPtrs near its start. Not found: objects stay their GTA base.
local function atomicOk()
	for i = 0, 48 do if u32p(0x5371F0 + i)[0] == 0xA9B0C8 then return true end end
	return false
end

local function alloc(size, protect) return tonumber(ffi.cast('uint32_t', ffi.C.VirtualAlloc(nil, size, 0x3000, protect or 0x04))) end

-- The game keeps the structures of the loaded vehicles in a small store, and SA-MP loads all 212 of them: ours have their
-- own store, put in the place of the game's one only while our file is read.
local STRUCTS, STRUCT_SIZE, store = 64, 0x314, 0
local function withOwnStore(f)
	if store == 0 then
		store = alloc(4096 + STRUCTS * STRUCT_SIZE)
		if store == 0 then return end
		u32p(store)[0], u32p(store + 4)[0], u32p(store + 8)[0], u32p(store + 12)[0] = store + 4096, store + 64, STRUCTS, 0xFFFFFFFF
		ffi.fill(ffi.cast('void*', store + 64), STRUCTS, 0x80)
	end
	local free = false
	for i = 0, STRUCTS - 1 do free = free or u8p(store + 64 + i)[0] >= 128 end
	if not free then return end
	local old = u32p(0xB4E680)[0]
	u32p(0xB4E680)[0] = store
	local ok = f()
	u32p(0xB4E680)[0] = old
	return ok
end

local function freeModel()
	for x = 612, 18000 do
		if infos[x] == 0 and u32p(STREAM + x * 20 + 12)[0] == 0 and u8p(STREAM + x * 20 + 16)[0] == 0 then return x end
	end
end

-- ---- /dl: "type: 22100" instead of the internal number -------------------------------------------------------
local shown                                          -- int[20000]: internal number -> number to show
local function patchLabel()
	local samp = getModuleHandle('samp.dll')
	if samp == 0 then return end
	local call = samp + 0x712D4
	if u8p(call)[0] ~= 0xE8 or u8p(call - 6)[0] ~= 0x68 or u32p(call - 5)[0] ~= samp + 0xD83A8 then return log('/dl: another samp.dll, label not changed') end
	local target = (call + 5 + u32p(call + 1)[0]) % 4294967296
	if u32p(target - 8)[0] == 0x444D4C4D then shown = ffi.cast('int*', u32p(target - 4)[0]) return end          -- script reloaded: already there
	local page, map = alloc(4096, 0x40), alloc(80000)
	if page == 0 or map == 0 then return end
	shown = ffi.cast('int*', map)
	u32p(page)[0], u32p(page + 4)[0] = 0x444D4C4D, map
	local code = page + 8
	-- mov eax,[esp+16] / cmp eax,20000 / jae end / mov eax,[eax*4+map] / test eax,eax / jz end / mov [esp+16],eax / end: jmp sprintf
	local b = { 0x8B,0x44,0x24,0x10, 0x3D,0x20,0x4E,0,0, 0x73,0x0F, 0x8B,0x04,0x85,0,0,0,0, 0x85,0xC0, 0x74,0x04, 0x89,0x44,0x24,0x10, 0xE9,0,0,0,0 }
	for i, v in ipairs(b) do u8p(code + i - 1)[0] = v end
	u32p(code + 14)[0] = map
	u32p(code + 27)[0] = (target - (code + 31)) % 4294967296
	local old = ffi.new('uint32_t[1]')
	if ffi.C.VirtualProtect(ffi.cast('void*', call), 5, 0x40, old) == 0 then return end
	u32p(call + 1)[0] = (code - (call + 5)) % 4294967296
	ffi.C.VirtualProtect(ffi.cast('void*', call), 5, old[0], old)
	log('/dl shows the custom numbers')
end

-- ---- more pictures on the screen -------------------------------------------------------------------------------
-- SA-MP 0.3.7 R1 has room for 100 pictures of textdraws at one time. HUD + phone (or a live) are more: the last ones stayed empty, and the HUD came back
-- without pictures when the phone was put away. Its two lists move to a bigger place, the three functions that count to 100 count to SPRITES.
local SPRITES = 600
local function patchSprites()
	local samp = getModuleHandle('samp.dll')
	if not samp or samp == 0 then return end
	local USED, TEX = samp + 0x2161E8, samp + 0x216058
	local list = { { 0xAC4B8, 1, USED }, { 0xAC4C4, 1, TEX }, { 0xAC4E2, 3, USED }, { 0xAC4F7, 3, USED }, { 0xAC51E, 3, TEX }, { 0xAC525, 3, USED }, { 0xAC84C, 3, TEX }, { 0xACA1B, 3, TEX }, { 0xACA37, 3, TEX }, { 0x27BA13, 3, TEX }, { 0x30A08E, 3, TEX } }
	if u8p(samp + 0xAC4E0)[0] == 0xE9 then return end                                  -- script reloaded: already done
	for _, c in ipairs(list) do if u32p(samp + c[1] + c[2])[0] ~= c[3] then return log('pictures: another samp.dll, 100 at one time') end end
	if u32p(samp + 0xAC4B4)[0] ~= 100 or u32p(samp + 0xAC4C0)[0] ~= 100 or u32p(samp + 0xAC4EE)[0] ~= 0x7564F883 or u32p(samp + 0xAC518)[0] ~= 0x7D64F883 then return log('pictures: another samp.dll, 100 at one time') end
	local data, code = alloc(SPRITES * 8 + 64), alloc(4096, 0x40)
	if data == 0 or code == 0 then return end
	local used, tex = data, data + SPRITES * 4
	ffi.copy(ffi.cast('void*', used), ffi.cast('void*', USED), 400)
	ffi.copy(ffi.cast('void*', tex), ffi.cast('void*', TEX), 400)
	local p = code
	local function b(...) for _, v in ipairs { ... } do u8p(p)[0] = v p = p + 1 end end
	local function d(v) u32p(p)[0] = v % 4294967296 p = p + 4 end
	b(0x33, 0xC0, 0x83, 0x3C, 0x85) d(used) b(0x00, 0x74, 0x0C)                               -- xor eax,eax / L: cmp [used+eax*4],0 / je found
	b(0x40, 0x3D) d(SPRITES) b(0x75, 0xEE, 0x83, 0xC8, 0xFF, 0xC3)                            -- inc eax / cmp eax,SPRITES / jne L / or eax,-1 / ret
	b(0xC7, 0x04, 0x85) d(used) d(1) b(0xC3)                                                 -- found: [used+eax*4] = 1 / ret
	local free = p
	b(0x3D) d(SPRITES) b(0x0F, 0x8D) d(samp + 0xAC546 - (p + 4)) b(0xE9) d(samp + 0xAC51D - (p + 4))      -- cmp eax,SPRITES / jge out / jmp back
	local old = ffi.new('uint32_t[1]')
	local function put(at, bytes)
		if ffi.C.VirtualProtect(ffi.cast('void*', samp + at), #bytes, 0x40, old) == 0 then return end
		for i, v in ipairs(bytes) do u8p(samp + at + i - 1)[0] = v end
		ffi.C.VirtualProtect(ffi.cast('void*', samp + at), #bytes, old[0], old)
	end
	local function four(v) v = v % 4294967296 return { v % 256, math.floor(v / 256) % 256, math.floor(v / 65536) % 256, math.floor(v / 16777216) } end
	local function jump(at, to) local f = four(to - (samp + at + 5)) return { 0xE9, f[1], f[2], f[3], f[4] } end
	for _, c in ipairs(list) do put(c[1] + c[2], four(c[3] == USED and used or tex)) end
	put(0xAC4B4, four(SPRITES)) put(0xAC4C0, four(SPRITES))
	put(0xAC518, jump(0xAC518, free))
	put(0xAC4E0, jump(0xAC4E0, code))
	log('pictures: %d at one time (was 100)', SPRITES)
end

-- ---- siren: the game knows police cars and ambulances by their model number ------------------------------------
local bases                                          -- int[20000]: internal number -> GTA number
local function patchSiren()
	bases = ffi.cast('int*', alloc(80000))
	local page = alloc(4096, 0x40)
	if page == 0 or bases == nil then return end
	local map = tonumber(ffi.cast('uint32_t', bases))
	-- cmp eax,20000 / jae do / push ecx / mov ecx,[eax*4+map] / test ecx,ecx / jz no / mov eax,ecx / no: pop ecx / do: <the replaced instruction> / ret
	local head = { 0x3D,0x20,0x4E,0,0, 0x73,0x0F, 0x51, 0x8B,0x0C,0x85,0,0,0,0, 0x85,0xC9, 0x74,0x02, 0x8B,0xC1, 0x59, }
	local sites = { { 0x6D8474, { 0x05,0x69,0xFE,0xFF,0xFF } }, { 0x6D2374, { 0x05,0x55,0xFE,0xFF,0xFF } }, { 0x6AB354, { 0x8D,0xB8,0x69,0xFE,0xFF,0xFF } } }
	local old, n = ffi.new('uint32_t[1]'), 0
	for i, site in ipairs(sites) do                   -- UsesSiren, IsLawEnforcementVehicle, lights in CAutomobile::PreRender
		local at, code, same = site[1], page + i * 64, true
		for k, v in ipairs(site[2]) do same = same and u8p(at + k - 1)[0] == v end
		if same then
			local p = code
			for _, v in ipairs(head) do u8p(p)[0] = v p = p + 1 end
			u32p(code + 11)[0] = map
			for _, v in ipairs(site[2]) do u8p(p)[0] = v p = p + 1 end
			u8p(p)[0] = 0xC3
			if ffi.C.VirtualProtect(ffi.cast('void*', at), 6, 0x40, old) ~= 0 then
				u8p(at)[0] = 0xE8
				u32p(at + 1)[0] = (code - (at + 5)) % 4294967296
				if #site[2] == 6 then u8p(at + 5)[0] = 0x90 end
				ffi.C.VirtualProtect(ffi.cast('void*', at), 6, old[0], old)
				n = n + 1
			end
		end
	end
	log('siren: %d of 3 places', n)
end

-- ---- models\gta3.img ------------------------------------------------------------------------------------------
local img                                            -- name -> { first sector, sectors }
local function u32s(s, i) local a, b, c, d = s:byte(i, i + 3) return a + b * 256 + c * 65536 + d * 16777216 end
local function fromImg(name)
	local f = io.open(getGameDirectory() .. '\\models\\gta3.img', 'rb')
	if not f then return end
	if not img then
		local head = f:read(8)
		if not head or #head < 8 or head:sub(1, 4) ~= 'VER2' then f:close() return end
		local n = u32s(head, 5)
		local dir = n <= 100000 and f:read(n * 32) or ''
		if #dir < n * 32 then f:close() return end
		img = {}
		for i = 0, n - 1 do
			local p = i * 32 + 1
			local stream, arch = dir:byte(p + 4) + dir:byte(p + 5) * 256, dir:byte(p + 6) + dir:byte(p + 7) * 256
			img[dir:sub(p + 8, p + 31):match('^[^%z]*'):lower()] = { u32s(dir, p), stream ~= 0 and stream or arch }
		end
	end
	local e, data = img[name:lower()]
	if e and e[2] > 0 and f:seek('set', e[1] * 2048) then data = f:read(e[2] * 2048) end
	f:close()
	if data and #data == e[2] * 2048 then return data end
end

-- ---- GTA skins back --------------------------------------------------------------------------------------------
-- These numbers had Mega Life skins inside gta3.img; the gang skins have their own numbers now (22030 ...). The launcher
-- wrote its models at the END of the archive: the original one is still inside, at its old place. It is found with the copy
-- the launcher made before its first change (_MegaLife\backup\img\gta3.img), and only the game's table in memory is pointed
-- at it. No file is changed, and nothing is done when anything is not exactly as expected.
local GTA_SKINS = { ryder = 271, sweet = 270, smoke = 269, smokev = 149, dwayne = 268, ryder3 = 86, cesar = 292, ogloc = 293,
                    zero = 289, paul = 291, forelli = 272, torino = 295, rose = 290, jizzy = 296 }
local SECTOR = 2048
local function originalPlace(f, holes, data)         -- first sector of the original, only when every byte is the same
	local n = #data / SECTOR
	for _, h in ipairs(holes) do
		for at = h[1], h[2] - n do
			if f:seek('set', at * SECTOR) and f:read(64) == data:sub(1, 64) and f:seek('set', at * SECTOR) and f:read(#data) == data then return at, n end
		end
	end
end

local function gtaSkinsBack()
	local game = getGameDirectory()
	local todo = {}
	for name, model in pairs(GTA_SKINS) do
		for _, ext in ipairs { '.dff', '.txd' } do
			local b = io.open(game .. '\\_MegaLife\\backup\\img\\gta3.img\\' .. name .. ext, 'rb')
			if b then
				local data = b:read('*a')
				b:close()
				if data and #data > 0 and #data % SECTOR == 0 then todo[#todo + 1] = { name = name, file = name .. ext, model = model, data = data } end
			end
		end
	end
	if #todo == 0 then return log('GTA skins: no copies of the launcher, nothing to do') end
	fromImg('sweet.dff')                               -- reads the directory
	local f = img and io.open(game .. '\\models\\gta3.img', 'rb')
	if not f then return log('GTA skins: gta3.img cannot be read') end
	local used, holes, last = {}, {}, 1
	for _, e in pairs(img) do used[#used + 1] = e end
	table.sort(used, function(a, b) return a[1] < b[1] end)
	for _, e in ipairs(used) do                        -- the places nobody uses any more
		if e[1] > last then holes[#holes + 1] = { last, e[1] } end
		last = math.max(last, e[1] + e[2])
	end
	local done, same, bad = 0, 0, 0
	local pairsOk = {}                                 -- the body and its textures together, or none of them
	for _, t in ipairs(todo) do
		local e = img[t.file]
		local at, n
		if e and e[2] * SECTOR == #t.data and f:seek('set', e[1] * SECTOR) and f:read(#t.data) == t.data then t.same = true
		elseif e then at, n = originalPlace(f, holes, t.data) end
		local x = t.model
		if t.file:sub(-4) == '.txd' then
			local slot = infos[t.model] ~= 0 and u16p(infos[t.model] + 0x0A)[0] or 0xFFFF
			x = slot ~= 0xFFFF and 20000 + slot or nil
		end
		local s = x and STREAM + x * 20
		-- the game's table must say the same as the archive, and the model must not be in use yet
		t.ok = t.same or at and s and infos[t.model] ~= 0 and u32p(s + 8)[0] % 0x1000000 == e[1] % 0x1000000 and u32p(s + 12)[0] == e[2] and u8p(s + 16)[0] == 0
		t.s, t.at, t.n = s, at, n
		if not t.ok then
			log('GTA skins: %s stays (%s, table %d / %d, archive %d / %d, state %d)', t.file, at and 'original found' or 'original not found',
				s and u32p(s + 8)[0] or -1, s and u32p(s + 12)[0] or -1, e and e[1] or -1, e and e[2] or -1, s and u8p(s + 16)[0] or -1)
		end
		pairsOk[t.name] = (pairsOk[t.name] or 0) + (t.ok and 1 or 0)
	end
	f:close()
	for _, t in ipairs(todo) do
		if pairsOk[t.name] ~= 2 then bad = bad + 1
		elseif t.same then same = same + 1
		else
			u32p(t.s + 8)[0], u32p(t.s + 12)[0] = u32p(t.s + 8)[0] - u32p(t.s + 8)[0] % 0x1000000 + t.at, t.n
			img[t.file] = { t.at, t.n }
			done = done + 1
		end
	end
	log('GTA skins: %d files back, %d already right, %d left', done, same, bad)
end

-- .dff / .txd of a model: a path (string file) or the bytes from the .img
local function findFile(name)
	local path = getGameDirectory() .. '\\' .. DIR .. name
	if doesFileExist(path) then return { path = path } end
	-- gta_<x>: the model of GTA itself, from the copy the launcher made before it put ours in gta3.img
	if name:sub(1, 4) == 'gta_' then
		name = name:sub(5)
		path = getGameDirectory() .. '\\_MegaLife\\backup\\img\\gta3.img\\' .. name
		if doesFileExist(path) then return { path = path } end
	elseif name:sub(1, 9) == 'ml_lambo.' then name = 'infernus' .. name:sub(9) end                              -- on PC the Lamborghini is in gta3.img as infernus
	local data = fromImg(name)
	return data and { data = data }
end

local function openStream(file)                      -- 2 = file name, 3 = memory { start, length }; 1 = read
	if file.path then return game.RwStreamOpen(2, 1, file.path) end
	file.mem = ffi.new('uint32_t[2]', tonumber(ffi.cast('uint32_t', ffi.cast('const char*', file.data))), #file.data)
	return game.RwStreamOpen(3, 1, file.mem)
end

local function haveFile(name)                         -- as findFile, without reading it
	if doesFileExist(getGameDirectory() .. '\\' .. DIR .. name) then return true end
	if name:sub(1, 4) == 'gta_' then
		name = name:sub(5)
		if doesFileExist(getGameDirectory() .. '\\_MegaLife\\backup\\img\\gta3.img\\' .. name) then return true end
	elseif name:sub(1, 9) == 'ml_lambo.' then name = 'infernus' .. name:sub(9) end
	if not img then fromImg('sweet.dff') end
	return img ~= nil and img[name:lower()] ~= nil
end

-- ---- a new model ---------------------------------------------------------------------------------------------
local function fail(id, ...)
	local why = string.format(...)
	if bad[id] ~= why then log('%d: %s', id, why) end
	bad[id] = why
end
local function texturesOf(slot)                      -- RwTexDictionary of a slot of CTxdStore, 0 = nothing loaded in it
	return u32p(u32p(u32p(0xC8800C)[0])[0] + slot * 12)[0]
end

-- Open interiors (hospital, LSPD, bank): the parts oi<x>_<name> share the pictures oi<x>.txd and have walls of their own, <file>.col.
-- Without the .col the object is not used at all: it would be a picture people walk through, or the walls of another object.
local function ownWalls(m)
	local path = getGameDirectory() .. '\\' .. DIR .. m.file .. '.col'
	local f = io.open(path, 'rb')
	local data = f and f:read('*a')
	if f then f:close() end
	if not data or #data < 92 or data:sub(1, 4) ~= 'COLL' or ffi.cast('const uint32_t*', ffi.cast('const char*', data) + 4)[0] + 8 ~= #data then return end
	return data
end
local function colLoaderOk()                         -- mov ebp, [esp+2Ch] / mov esi, [esp+28h] / mov eax, [esi] / mov [ebp+24h], eax
	return u32p(0x53759C)[0] == 0x2C246C8B and u32p(0x5375A0)[0] == 0x2824748B and u32p(0x5375A4)[0] == 0x4589068B
end

local function loadModel(id, m)
	local shared = m.kind == OBJ and m.file:match('^(oi%a)_')
	local dff, txd = findFile(m.file .. '.dff'), findFile((shared or m.file) .. '.txd')
	local walls = shared and ownWalls(m)
	if shared and not walls then return fail(id, 'no walls (%s.col)', m.file) end
	if shared and not colLoaderOk() then return fail(id, 'objects with walls off (another gta_sa.exe)') end
	if not dff or not txd then return fail(id, 'no files for %s', m.file) end
	local base = infos[m.base]
	if base == 0 then return fail(id, 'GTA model %d is not in this game', m.base) end
	local atomic = false
	if m.kind == OBJ then
		if not atomicOk() then return fail(id, 'objects off (another gta_sa.exe)') end
		local vt = u32p(u32p(base)[0])
		atomic = tonumber(ffi.cast('uint32_t', fn('void*(__thiscall*)(void*)', vt[1])(ffi.cast('void*', base)))) == base   -- AsAtomicModelInfoPtr
	end
	local x = freeModel()
	if not x then return fail(id, 'no free model number') end
	log('%d: loading %s as model %d (settings of %d, %s)', id, m.file, x, m.base, dff.path and 'MegaModels' or 'gta3.img')

	local name = 'mlm_' .. (shared or m.file)                      -- two models with the same file share the textures
	local slot = game.FindTxdSlot(name)
	if slot == -1 then slot = game.AddTxdSlot(name) end
	if slot == -1 then return fail(id, 'no free place for textures') end
	if texturesOf(slot) == 0 then                      -- new, or it could not be read the last time
		local stream, ok = openStream(txd), 0
		if stream == nil then return fail(id, '%s.txd cannot be opened (another program holds it, or it was deleted)', m.file) end
		ok = game.LoadTxd(slot, stream)
		game.RwStreamClose(stream, txd.mem)
		if ok == 0 then return fail(id, '%s.txd is damaged', m.file) end
		game.AddTxdRef(slot)                           -- ours: never unloaded
	end
	log('%d: textures ok (slot %d)', id, slot)

	local mi = alloc(4096)
	if mi == 0 then return fail(id, 'no memory') end
	ffi.copy(ffi.cast('void*', mi), ffi.cast('void*', base), INFO_SIZE[m.kind])
	u16p(mi + 0x08)[0] = 0                             -- used by nobody
	u16p(mi + 0x0A)[0] = slot
	u8p(mi + 0x0D)[0] = 0                              -- lights etc.: counted again from the new file
	u16p(mi + 0x0E)[0] = 0xFFFF
	u32p(mi + 0x1C)[0] = 0                             -- 3D model
	if m.kind == CAR then
		u32p(mi + 0x14)[0] = 0                         -- collision: inside the .dff
		u32p(mi + 0x24)[0] = 0                         -- plate material
		u32p(mi + 0x5C)[0] = 0                         -- vehicle structure
		ffi.fill(ffi.cast('void*', mi + 0x230), 0x80)  -- dirt materials
	elseif m.kind == SKIN then
		u32p(mi + 0x20)[0] = 0xFFFFFFFF                -- no animation file to wait for
		u32p(mi + 0x34)[0] = 0                         -- hit boxes: made from the new body (the collision is the one all people share)
	elseif m.kind == WEAPON then
		u32p(mi + 0x20)[0] = 0xFFFFFFFF
	end
	if shared then
		local col = alloc(4096)
		if col == 0 then return fail(id, 'no memory') end
		game.ColModelInit(ffi.cast('void*', col))
		game.LoadCollision(ffi.cast('const char*', walls) + 32, ffi.cast('void*', col))
		u32p(mi + 0x14)[0] = col
		u8p(mi + 0x12)[0] = bit.band(u8p(mi + 0x12)[0], 0x7F)                       -- not freed by the game
		f32p(mi + 0x18)[0] = 300                                                    -- drawn from this far
	end
	infos[x] = mi

	game.PushCurrentTxd()
	game.SetCurrentTxd(slot)
	local ok, stream = 0, openStream(dff)
	if stream ~= nil then
		if m.kind == CAR then ok = withOwnStore(function() return game.LoadClumpFile(stream, x) end) or 0
		elseif atomic then ok = game.LoadAtomicFile(stream, x)                            -- object: the collision stays the one of its base
		else ok = game.LoadClumpFile(stream, x) end
		game.RwStreamClose(stream, dff.mem)
	end
	game.PopCurrentTxd()
	local col = u32p(mi + 0x14)[0]
	if ok == 0 or u32p(mi + 0x1C)[0] == 0 or m.kind == CAR and (u32p(mi + 0x5C)[0] == 0 or col == 0 or u32p(col + 0x2C)[0] == 0) then
		if u32p(mi + 0x1C)[0] == 0 then infos[x] = 0 end
		if stream == nil then return fail(id, '%s.dff cannot be opened (another program holds it, or it was deleted)', m.file) end
		return fail(id, '%s.dff cannot be used (damaged, or no collision inside)', m.file)
	end
	-- loaded and kept: the game must not unload it (its data is not in an .img)
	u8p(STREAM + x * 20 + 6)[0] = 0x0A
	u8p(STREAM + x * 20 + 16)[0] = 1
	u8p(STREAM + (20000 + slot) * 20 + 6)[0] = 0x0A
	models[id] = x
	if m.kind == CAR and shown then shown[x] = id end
	if m.kind == CAR and bases then bases[x] = m.base end
	if m.kind == WEAPON then
		local a = game.GetFirstAtomic(u32p(mi + 0x1C)[0])
		if a ~= 0 then weaponGeometry[u32p(a + 0x18)[0]] = id end
	end
	bad[id] = nil
	log('%d: ready', id)
	return true
end

-- the new model number of a custom model, loaded when it is needed. nil = it cannot be shown (second value true: not yet, it is tried
-- again). Up to version 11 it was tried once: a file held by the antivirus at that moment meant the GTA model until the next start.
local RETRY = { 2, 5, 15, 60 }                       -- seconds until the next try
local function modelOf(id)
	if models[id] then return models[id] end
	local m, t = list[id], tried[id]
	if not m then return nil end
	if t and os.clock() < t.at then return nil, t.n <= #RETRY end
	t = t or { n = 0 }
	tried[id] = t
	t.n = t.n + 1
	t.at = RETRY[t.n] and os.clock() + RETRY[t.n] or math.huge
	if loadModel(id, m) then return models[id] end
	return nil, t.n <= #RETRY
end

-- ---- engine: the car itself, no push from the server --------------------------------------------------------
-- own copy of the handling of the GTA vehicle it drives like. top = its top speed (longer gears, less air drag),
-- accel = its engine power. What belongs to the body (doors, lights, wheels, seats) stays the one of the base vehicle.
local HANDLINGS, HANDLING_SIZE, BIKES = 0xC2B9DC, 0xE0, 0xC3491C
local function handlingId(model) return u8p(infos[model] + 0x4A)[0] end
local function handlingOf(id)
	if handlings[id] then return handlings[id] end
	local d, base = drives[id], list[id].base
	local ride = d.ride ~= 0 and d.ride or base
	if infos[ride] == 0 then return nil end
	local h, from, body = alloc(4096), HANDLINGS + handlingId(ride) * HANDLING_SIZE, HANDLINGS + handlingId(base) * HANDLING_SIZE
	if h == 0 then return nil end
	ffi.copy(ffi.cast('void*', h), ffi.cast('void*', from), HANDLING_SIZE)
	u32p(h)[0] = u32p(body)[0]
	for o = 0xCC, 0xDC, 4 do u32p(h + o)[0] = u32p(body + o)[0] end
	local k, max = d.accel / 100, f32p(h + 0x84)[0]
	local s = (d.top > 0 and max > 0.01) and d.top / 181.5 / max or 1
	f32p(h + 0x7C)[0] = f32p(h + 0x7C)[0] * k                              -- engine
	f32p(h + 0x10)[0] = f32p(h + 0x10)[0] * k / (s * s)                    -- air drag: the engine still reaches the top speed
	f32p(h + 0x84)[0], f32p(h + 0x88)[0] = max * s, f32p(h + 0x88)[0] * s
	game.InitGearRatios(ffi.cast('void*', h + 0x2C))
	handlings[id] = h
	log('%d: drives like %d, top %d km/h (was %d), engine %d %%', id, ride, max * s * 181.5 + 0.5, max * 181.5 + 0.5, d.accel)
	return h
end

local function setHandling(v, vt, id, base)
	local h, ride = id ~= 0 and drives[id] and handlingOf(id), base
	if h then ride = drives[id].ride ~= 0 and drives[id].ride or base else h = HANDLINGS + handlingId(base) * HANDLING_SIZE end
	u32p(v + 0x384)[0] = h
	f32p(v + 0x8C)[0], f32p(v + 0x90)[0] = f32p(h + 0x04)[0], f32p(h + 0x0C)[0]                               -- weight
	f32p(v + 0x98)[0] = f32p(h + 0x10)[0] / 2000                                                             -- air drag
	f32p(v + 0xA0)[0] = f32p(h + 0x24)[0]
	for o = 0, 8, 4 do f32p(v + 0xA4 + o)[0] = f32p(h + 0x14 + o)[0] end
	if vt == VT_BIKE then u32p(v + 0x63C)[0] = BIKES + handlingId(ride) * 64 end
	return ride
end

-- GTA cuts the engine to a quarter in the high gears: 100 - 300 km/h takes for ever. Ours keeps pulling: PULL_LOW times the
-- top gear at the start, PULL_HIGH at the top speed. Only the engine of the car he drives, no speed is ever set.
local PULL_LOW, PULL_HIGH = 4, 3
local driven                                         -- { id, handling }: engine changed for this one
local function engine()
	local v = 0
	if isCharInAnyCar(PLAYER_PED) then
		local car = storeCarCharIsInNoSave(PLAYER_PED)
		if getDriverOfCar(car) == PLAYER_PED then v = getCarPointer(car) end
	end
	local model, id = v ~= 0 and u16p(v + 0x22)[0] or 0, nil
	if model >= 612 then for i, x in pairs(models) do if x == model then id = i end end end
	local h = id and handlings[id]
	if driven and driven.h ~= h then f32p(driven.h + 0x7C)[0] = driven.power driven = nil end
	if not h or u32p(v + 0x384)[0] ~= h then return end
	if not driven then driven = { h = h, power = f32p(h + 0x7C)[0] } end
	local gears, gear, power = u8p(h + 0x2C + 0x4A)[0], u8p(v + 0x4B4)[0], driven.power
	if gear >= 1 and gears >= 2 and gear <= gears then
		local flags, x = u32p(h + 0x78)[0], 1 - (gear - 1) / (gears - 1)
		local gta = x * x * (bit.band(flags, 1) ~= 0 and 5 or bit.band(flags, 2) ~= 0 and 4 or 3) + 1         -- what the game multiplies with
		local sx, sy, sz = f32p(v + 0x44)[0], f32p(v + 0x48)[0], f32p(v + 0x4C)[0]
		local part = math.min(math.sqrt(sx * sx + sy * sy + sz * sz) / f32p(h + 0x84)[0], 1)
		power = power * (PULL_LOW + (PULL_HIGH - PULL_LOW) * part) / gta
	end
	f32p(h + 0x7C)[0] = power
end

-- ---- one vehicle on the street -------------------------------------------------------------------------------
local function baseOf(model)
	if model < 612 then return model end
	for id, x in pairs(models) do if x == model then return list[id] and list[id].base end end
end

-- true = done (or impossible), false = not there yet
local function setModel(vid, id)
	local found, car = sampGetCarHandleBySampVehicleId(vid)
	if not found or not doesVehicleExist(car) then return false end
	local v = getCarPointer(car)
	if v == 0 then return false end
	local now, want = u16p(v + 0x22)[0], id
	if id ~= 0 then local later want, later = modelOf(id) if not want then return not later end else want = baseOf(now) end
	if not want or want == now then return true end
	if id ~= 0 and baseOf(now) ~= list[id].base then log('vehicle %d is a %d, not the base of %d', vid, now, id) return true end
	local vt = u32p(v)[0]
	if vt ~= VT_AUTO and vt ~= VT_BIKE then log('vehicle %d: only cars and bikes for now', vid) return true end
	if id == 0 then requestModel(want) loadAllModelsNow() end
	if u32p(infos[want] + 0x1C)[0] == 0 then return false end

	-- the 4 suspension lines of a bike are made when the bike is made, before it gets our model: a model without them stops the game
	if vt == VT_BIKE then
		local col = u32p(infos[want] + 0x14)[0]
		local data = col ~= 0 and u32p(col + 0x2C)[0] or 0
		if data == 0 then return true end
		if u32p(data + 0x10)[0] == 0 then
			local lines = game.Malloc(0x80)
			if lines == 0 then return true end
			ffi.fill(ffi.cast('void*', lines), 0x80)
			u32p(lines + 0x08)[0], u32p(lines + 0x28)[0] = 0x47C34FFF, 0x47C34FFF
			u8p(data + 6)[0], u32p(data + 0x10)[0] = 4, lines
		end
	end
	-- SetModelIndex counts the seats again from the doors of the .dff and the GTA number: ours keep the seats of the GTA vehicle
	local gta = list[id] and list[id].base or want
	local seats = now == gta and u8p(v + 0x488)[0] or game.GetSeats(gta) % 256
	log('vehicle %d: %d -> %d (%d), %d passengers', vid, now, want, id, seats)
	local p, tab = ffi.cast('void*', v), u32p(vt)
	local plate = u32p(v + 0x588)[0]
	u32p(v + 0x1C)[0] = bit.bor(u32p(v + 0x1C)[0], 0x80)                                                       -- visible: an invisible one gets no 3D model
	game.WorldRemove(p)
	fn('void(__thiscall*)(void*)', tab[8])(p)                                                                  -- DeleteRwObject
	fn('void(__thiscall*)(void*, uint32_t)', tab[5])(p, want)                                                  -- SetModelIndex
	if id ~= 0 then
		u8p(v + 0x488)[0] = seats
		local own, from = u32p(infos[want] + 0x5C)[0], u32p(infos[gta] + 0x5C)[0]                             -- places: 4 = front seat, 5 = back seat
		if own ~= 0 and from ~= 0 then
			for i = 4, 5 do
				local a, b = own + i * 12, from + i * 12
				if u32p(a)[0] == 0 and u32p(a + 4)[0] == 0 and u32p(a + 8)[0] == 0 then ffi.copy(ffi.cast('void*', a), ffi.cast('void*', b), 12) end
			end
		end
	end
	local ride = setHandling(v, vt, id, gta)
	fn('void(__thiscall*)(void*)', tab[48])(p)                                                                 -- SetupSuspensionLines
	local new = u32p(v + 0x588)[0]
	if plate ~= 0 and new ~= plate then
		if new ~= 0 then game.RwTextureDestroy(ffi.cast('void*', new)) end
		u32p(v + 0x588)[0] = plate
	end
	if vt == VT_AUTO then
		local doors, panels = 0, u32p(v + 0x5A0 + 20)[0]
		for i = 9, 14 do doors = doors + u8p(v + 0x5A0 + i)[0] end
		if doors + panels ~= 0 then fn('void(__thiscall*)(void*)', tab[51])(p) end                             -- damage it already had
	end
	if id ~= 0 and ride ~= list[id].base and u32p(v + 0x460)[0] == 0 then                                     -- nobody drives: the sound of the engine too
		local audio = ffi.cast('void*', v + 0x138)
		game.AudioTerminate(audio)
		u16p(v + 0x22)[0] = ride
		game.AudioInitialise(audio, p)
		u16p(v + 0x22)[0] = want
	end
	game.WorldAdd(p)
	log('vehicle %d: ok', vid)
	return true
end

-- ---- one player ----------------------------------------------------------------------------------------------
-- called again and again while he has the custom skin: SA-MP puts the GTA skin back at every spawn / SetPlayerSkin
local function setSkin(pid, id)
	local found, ped = sampGetCharHandleBySampPlayerId(pid)
	if not found then
		local own, me = sampGetPlayerIdByCharHandle(PLAYER_PED)
		if not own or me ~= pid then return false end
		ped = PLAYER_PED
	end
	if not doesCharExist(ped) or isCharDead(ped) or isCharInAnyCar(ped) then return false end                  -- in a car he would lose his seat: after it
	local p = getCharPointer(ped)
	if p == 0 or u32p(u32p(p)[0] + 5 * 4)[0] ~= 0x5E4880 then return false end
	local now, want = u16p(p + 0x22)[0], nil
	if id == 0 then
		want = baseOf(now)
		if not want or want == now then return true end
		requestModel(want) loadAllModelsNow()
	else
		if now ~= list[id].base and now ~= models[id] then return false end                                    -- the server gives him his GTA skin first
		local later
		want, later = modelOf(id)
		if not want then return not later end
	end
	if want == now then return id == 0 end
	if u32p(infos[want] + 0x1C)[0] == 0 then return false end
	log('player %d: skin %d -> %d (%d)', pid, now, want, id)
	local tab = u32p(u32p(p)[0])
	fn('void(__thiscall*)(void*)', tab[8])(ffi.cast('void*', p))                                               -- the same 3 steps as SA-MP
	u16p(p + 0x22)[0] = want
	fn('void(__thiscall*)(void*, uint32_t)', tab[5])(ffi.cast('void*', p), want)
	log('player %d: ok', pid)
	return id == 0
end

-- ---- weapon in the hand ----------------------------------------------------------------------------------------
-- Only the 3D model in the hand changes: the game goes on with the GTA weapon (animations, hits) and removes ours like its own,
-- because ours carries the model info of the GTA weapon. Every frame: the game makes a new model at every weapon change.
-- addresses: CPed::AddWeaponModel 0x5E5ED0 (ped + 0x4F4 = 3D model, + 0x4F8 = muzzle flash), RemoveWeaponModel 0x5E3990
-- 3 places of the game use ped + 0x4F4: a mod that changed one of them (it hooks a function) does not turn our weapons off any more.
local weaponsGood                                    -- nil = not looked at yet
local function weaponsOk()
	local a, b, c, plugin = u32p(0x5E5F24)[0], u32p(0x5E5EFF)[0], u32p(0x5E39CE)[0], u32p(0x8D6090)[0]
	local good = (a == 0x4F4 or b == 0x4F4 or c == 0x4F4) and plugin > 0 and plugin < 0x1000 and plugin % 4 == 0
	if good ~= weaponsGood then weaponsGood = good log('custom weapons: %s (%X %X %X, %X, clone %X)', good and 'ready' or 'OFF, another mod changed the game code', a, b, c, plugin, u8p(0x749F70)[0]) end
	return good
end
local function geometryOf(clump)
	local a = clump ~= 0 and game.GetFirstAtomic(clump) or 0
	return a ~= 0 and u32p(a + 0x18)[0] or 0
end
local function setWeapon(pid, id)
	local found, ped = sampGetCharHandleBySampPlayerId(pid)
	if not found then
		local own, me = sampGetPlayerIdByCharHandle(PLAYER_PED)
		if not own or me ~= pid then return end
		ped = PLAYER_PED
	end
	if not doesCharExist(ped) then return end
	local p = getCharPointer(ped)
	local clump = p ~= 0 and u32p(p + 0x4F4)[0] or 0
	if clump == 0 then return end
	-- GetClumpModelInfo (0x732AC0) reads the model info from the FRAME of the clump (clump + 4), not from the clump itself.
	-- Versions 9 and older read the clump: never the GTA weapon, so the custom one was never drawn.
	local plugin, frame = u32p(0x8D6090)[0], u32p(clump + 4)[0]
	if frame == 0 then return end
	local info = u32p(frame + plugin)[0]
	if info == 0 then return end
	local m, target = id ~= 0 and list[id], 0
	if m and m.kind == WEAPON and infos[m.base] == info then
		local x = modelOf(id)
		if x then target = u32p(infos[x] + 0x1C)[0] end
	end
	local now = geometryOf(clump)
	if target == 0 then
		if not weaponGeometry[now] then return end
		target = u32p(info + 0x1C)[0]                                                                         -- back to the GTA one
	end
	if target == 0 or geometryOf(target) == now then return end
	local fresh = game.RpClumpClone(target)
	if fresh == 0 then return end
	u32p(u32p(fresh + 4)[0] + plugin)[0] = info
	game.RpClumpDestroy(clump)
	u32p(p + 0x4F4)[0], u32p(p + 0x4F8)[0] = fresh, 0
	log('player %d: weapon %d', pid, id)
end

-- ---- server --------------------------------------------------------------------------------------------------
-- ---- the fixed objects of the map (MegaModels\megamap.dat, made by tools/localmap of the server; the same on the phone: MegaMapCore.h).
-- They are made by SA-MP itself: this script gives it the message the server would have sent (CreateObject / DestroyObject), with an object
-- number from 999 down; the server starts from 1, and a number it uses is always his. Only when the list of the server has an object "localmap".
local MAP_FIRST, MAP_LAST, CELL = 150, 999, 200
local map = { on = false }                           -- raw, n, x y z sd (arrays), int; number[object] -> its object number, slots[number] -> object / -1 the server's
local mapSprite, mapStart = 0, 0                     -- time of the last sprite of our pictures, time of the connection

local function mapReset()
	map.refused, map.bad = {}, 0
	map.number, map.slots, map.todo, map.next = {}, {}, {}, 1
	map.ax, map.at, map.jump = nil, -10, -10
end
mapReset()

local function mapRead()
	map.read = true
	local f = io.open(getGameDirectory() .. '\\' .. DIR .. 'megamap.dat', 'rb')
	local d = f and f:read('*a')
	if f then f:close() end
	local objects, mats, bytes
	if d and #d >= 20 and d:sub(1, 4) == 'MLMP' and u32s(d, 5) == 1 then objects, mats, bytes = u32s(d, 9), u32s(d, 13), u32s(d, 17) end
	if not objects or 20 + bytes + objects * 44 ~= #d then bad[0] = 'megamap.dat is missing or damaged: the buildings of the map are not there' return log(bad[0]) end
	local place, p = {}, 21
	for i = 0, mats - 1 do
		local n = d:byte(p) + d:byte(p + 1) * 256
		place[i], p = { p + 2, p + 1 + n }, p + 2 + n
	end
	local x, y, z, sd, int = {}, {}, {}, {}, {}
	local v = ffi.new('float[4]')
	for i = 1, objects do
		local at = 20 + bytes + (i - 1) * 44
		ffi.copy(v, d:sub(at + 5, at + 16), 12)
		x[i], y[i], z[i] = v[0], v[1], v[2]
		ffi.copy(v, d:sub(at + 29, at + 32), 4)
		sd[i], int[i] = v[0], d:byte(at + 41)
	end
	bad[0] = nil
	map.data, map.place, map.start, map.n, map.x, map.y, map.z, map.sd, map.int, map.cells = d, place, 20 + bytes, objects, x, y, z, sd, int, {}
	log('map: %d objects', objects)
end

-- The two functions of SA-MP (0.3.7 R1) that read these messages, called directly. SAMPFUNCS looks for them in the network object of SA-MP, and SampVoice
-- puts its own object there: with SampVoice every object ended in "unhandled exception" and there was no local map (27 Dec 2026).
local direct
local function mapHandlers()
	direct = false
	local samp = getModuleHandle('samp.dll')
	if not samp or samp == 0 then return end
	local function there(at, seh) return u32p(at)[0] % 0x1000000 == 0x68FF6A % 0x1000000 and u32p(at + 3)[0] == samp + seh and u32p(at + 7)[0] == 0xA164 end
	local new, gone = samp + 0x17980, samp + 0x18260
	if u8p(new)[0] == 0x6A and there(new, 0xCF9FB) and u8p(gone)[0] == 0x6A and u8p(gone + 2)[0] == 0x68 and u32p(gone + 7)[0] == 0xA164 then
		direct = { [44] = ffi.cast('void(__cdecl*)(uint32_t*)', new), [47] = ffi.cast('void(__cdecl*)(uint32_t*)', gone) }
	end
	log('map: %s', direct and 'SA-MP is asked directly' or 'through SAMPFUNCS')
end
local function mapSend(id, bytes)
	if direct == nil then mapHandlers() end
	if direct then
		local buf, message = ffi.new('uint8_t[?]', #bytes + 8), ffi.new('uint32_t[8]')
		ffi.copy(buf, bytes, #bytes)
		message[0], message[1] = tonumber(ffi.cast('uintptr_t', ffi.cast('void*', buf))), #bytes * 8
		map.own = true
		direct[id](message)
		map.own = false
		return
	end
	local bs = raknetNewBitStream()
	local buf = ffi.new('uint8_t[?]', #bytes)
	ffi.copy(buf, bytes, #bytes)
	raknetBitStreamWriteBuffer(bs, tonumber(ffi.cast('uintptr_t', ffi.cast('void*', buf))), #bytes)
	map.own = true
	local ok, e = pcall(raknetEmulRpcReceiveBitStream, id, bs)
	map.own = false
	raknetDeleteBitStream(bs)
	if not ok then error(e, 0) end
end

-- SA-MP stopped on an object: the others go on. Its model is tried again after 15 s (something may not be ready yet), at most 4 times. Before, 100 of
-- them switched the whole map off.
local function mapRefused(num, i, e)
	local model = u32s(map.data, map.start + (i - 1) * 44 + 1)
	local r = map.refused[model] or { n = 0 }
	r.n, r.at = r.n + 1, r.n < 3 and os.clock() + 15 or 1e9
	map.refused[model], map.number[i], map.slots[num] = r, nil, -1
	map.bad = map.bad + 1
	if map.bad <= 40 then log('map: SA-MP refused object %d, model %d, number %d, try %d (%.1f %.1f %.1f): %s', i, model, num, r.n, map.x[i], map.y[i], map.z[i], tostring(e)) end
end

if jit then jit.off(mapSend) end
local function i16s(n) return string.char(n % 256, math.floor(n / 256)) end
local function mapCreate(num, i)
	local d, at = map.data, map.start + (i - 1) * 44
	local model, first, k = u32s(d, at + 1), u32s(d, at + 37), d:byte(at + 42)
	if model > 20000 and model <= 30000 then
		local m = list[model]
		model = m and m.kind == OBJ and (models[model] or m.base) or 18631
	end
	local t = { i16s(num), i16s(model), '\0\0', d:sub(at + 5, at + 28), d:sub(at + 33, at + 36), '\0\255\255\255\255', string.char(k) }
	for j = first, first + k - 1 do t[#t + 1] = d:sub(map.place[j][1], map.place[j][2]) end
	mapSend(44, table.concat(t))
end

local function mapLook(x, y, z, interior)
	local cx, cy = math.floor(x / CELL), math.floor(y / CELL)
	local key = cx * 1000 + cy
	local X, Y, Z, SD, INT, number = map.x, map.y, map.z, map.sd, map.int, map.number
	local near = map.cells[key]
	if not near then                                    -- objects that can be seen from this square: looked up once
		near = {}
		local x0, y0 = cx * CELL, cy * CELL
		for i = 1, map.n do
			local r = SD[i] + 14
			if X[i] > x0 - r and X[i] < x0 + CELL + r and Y[i] > y0 - r and Y[i] < y0 + CELL + r then near[#near + 1] = i end
		end
		map.cells[key] = near
	end
	local room = MAP_LAST - MAP_FIRST + 1
	for _, i in pairs(map.slots) do if i == -1 then room = room - 1 end end
	local bins, want = {}, {}
	for k = 1, #near do
		local i = near[k]
		if INT[i] == 255 or INT[i] == interior then
			local dx, dy, dz = X[i] - x, Y[i] - y, Z[i] - z
			local d, r = dx * dx + dy * dy + dz * dz, SD[i] + (number[i] and 12 or 0)
			if d < r * r then
				local b = math.floor(math.sqrt(d) / 4)
				local t = bins[b]
				if t then t[#t + 1] = i else bins[b] = { i } end
			end
		end
	end
	local todo = {}
	for b = 0, 300 do
		local t = bins[b]
		if t then
			if #t > room then break end
			room = room - #t
			for k = 1, #t do want[t[k]] = true if not number[t[k]] then todo[#todo + 1] = t[k] end end
		end
	end
	for num = MAP_FIRST, MAP_LAST do
		local i = map.slots[num]
		if i and i ~= -1 and not want[i] then map.slots[num], number[i] = nil, nil mapSend(47, i16s(num)) end
	end
	map.todo, map.next, map.free = todo, 1, MAP_LAST
	map.ax, map.ay, map.az, map.int0, map.at = x, y, z, interior, os.clock()
end

local function mapProcess()
	if not map.on or toLoad then return end
	local now = os.clock()
	if not map.go then                                  -- the pictures first: SA-MP looks for them when the object is made (PcTxdPreload.pwn)
		if now - mapStart < 10 and (now - mapStart < 2 or mapSprite == 0 or now - mapSprite < 1) then return end
		map.go = true
	end
	if not map.read then mapRead() end
	if not map.data then return end
	local x, y, z = getActiveCameraCoordinates()
	if not (x == x and math.abs(x) < 20000 and math.abs(y) < 20000) then return end
	local interior = getActiveInterior()
	local far = not map.ax and 1e9 or (x - map.ax) ^ 2 + (y - map.ay) ^ 2 + (z - map.az) ^ 2
	if far > 3600 then map.jump = now + 1.5 end
	if far > 25 or interior ~= map.int0 or now - map.at > 2 then mapLook(x, y, z, interior) end
	local todo = map.todo
	for _ = 1, now < map.jump and 60 or 8 do
		local i = todo[map.next]
		if not i then return end
		map.next = map.next + 1
		local no = not map.number[i] and map.refused[u32s(map.data, map.start + (i - 1) * 44 + 1)]
		if not map.number[i] and not (no and now < no.at) then
			local num = map.free
			while num >= MAP_FIRST and map.slots[num] do num = num - 1 end
			if num < MAP_FIRST then return end
			map.free, map.slots[num], map.number[i] = num - 1, i, num
			local good, e = pcall(mapCreate, num, i)
			if not good then mapRefused(num, i, e) return end
		end
	end
end

-- a CreateObject that is not ours with one of our numbers: the server's object is there now
local function mapTaken(num, at)
	local i = map.slots[num]
	if map.own or num < MAP_FIRST or num > MAP_LAST or not map.on then return end
	if i and i ~= -1 then
		if at and map.data and map.data:sub(map.start + (i - 1) * 44 + 5, map.start + (i - 1) * 44 + 28) == at then return end      -- our own message, seen late
		map.number[i] = nil
	end
	map.slots[num] = -1
end

local function u8(bs) return raknetBitStreamReadInt8(bs) % 256 end
local function u16(bs) return raknetBitStreamReadInt16(bs) % 65536 end


-- ---- photos of the phone ------------------------------------------------------------------------------------------
-- The server (Phone/Photos.pwn) says "shoot" and gives a link that is good once. The picture is copied on the graphics card between the 3D scene and the
-- HUD, so there is no chat, no HUD and no phone on it. Then it becomes a JPEG (GDI+), a copy stays in moonloader\MegaPhotos, and Windows sends it
-- (WinHttpRequest, asked once per frame: the game never waits for the internet).
local photo = { requests = {}, orders = nil, shot = nil, views = {}, esc = nil }
do
	ffi.cdef [[
		typedef struct { uint32_t a, b, c, d; } ML_VAR;                       /* VARIANT, given in 4 parts to the functions */
		typedef struct { uint16_t dims, features; uint32_t element, locks; void *data; uint32_t count; int32_t first; } ML_ARRAY;
		int MultiByteToWideChar(uint32_t cp, uint32_t flags, const char *s, int n, uint16_t *w, int max);
		int CreateDirectoryA(const char *path, void *sec);
		int __stdcall CoInitializeEx(void *r, uint32_t how);
		int __stdcall CoCreateInstance(const void *clsid, void *outer, uint32_t ctx, const void *iid, uint32_t *out);
		uint32_t __stdcall SysAllocString(const uint16_t *s);
		void __stdcall SysFreeString(uint32_t s);
		uint32_t __stdcall SysStringLen(uint32_t s);
		ML_ARRAY * __stdcall SafeArrayCreateVector(uint16_t vt, int32_t first, uint32_t n);
		int __stdcall SafeArrayDestroy(ML_ARRAY *a);
		int __stdcall GdiplusStartup(uint32_t *token, const uint32_t *input, void *out);
		int __stdcall GdipCreateBitmapFromScan0(int w, int h, int stride, int format, void *data, uint32_t *bitmap);
		int __stdcall GdipSaveImageToFile(uint32_t image, const uint16_t *file, const void *clsid, const void *params);
		int __stdcall GdipDisposeImage(uint32_t image);
	]]
	local function guid(s)
		local p = {} for h in s:gsub('%-', ''):gmatch('%x%x') do p[#p + 1] = tonumber(h, 16) end
		return ffi.new('uint8_t[16]', { p[4], p[3], p[2], p[1], p[6], p[5], p[8], p[7], p[9], p[10], p[11], p[12], p[13], p[14], p[15], p[16] })
	end
	local function wide(s)
		local w = ffi.new('uint16_t[?]', #s + 1)
		ffi.C.MultiByteToWideChar(0, 0, s, #s, w, #s)
		return w
	end
	-- function n of a COM object. The type is made once: LuaJIT keeps every type it reads and stops at 65,536 of them.
	local types = {}
	local function com(o, n, kind, ...) types[kind] = types[kind] or ffi.typeof(kind) return ffi.cast(types[kind], u32p(u32p(o)[0] + n * 4)[0])(ffi.cast('void*', o), ...) end
	local function release(o) if o and o ~= 0 then com(o, 2, 'uint32_t(__stdcall*)(void*)') end end
	local function folder() return getWorkingDirectory() .. '\\MegaPhotos' end
	local function nameOf(url) return url:match('^https://[%w%.%-:]+/[up]/%d+/(%d+%-%x+%.jpg)') end
	local function readFile(path) local f = io.open(path, 'rb') if not f then return end local d = f:read('*a') f:close() return d end

	-- ---- web -------------------------------------------------------------------------------------------------
	local ole, aut, started
	local OPEN = 'int(__stdcall*)(void*, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t)'
	local VAR1 = 'int(__stdcall*)(void*, uint32_t, uint32_t, uint32_t, uint32_t)'
	local function ask(how, url, body, done)
		if not started then
			ole, aut, started = ffi.load('ole32'), ffi.load('oleaut32'), true
			ole.CoInitializeEx(nil, 2)
		end
		local out = ffi.new('uint32_t[1]')
		if ole.CoCreateInstance(guid('2087C2F4-2CEF-4953-A8AB-66779B670495'), nil, 1, guid('016FE2EC-B2C8-45F8-B23B-39E53A75396B'), out) < 0 then return done(-1) end
		local o, m, u = out[0], aut.SysAllocString(wide(how)), aut.SysAllocString(wide(url))
		com(o, 23, 'int(__stdcall*)(void*, int, int, int, int)', 8000, 8000, 25000, 15000)
		local hr = com(o, 9, OPEN, m, u, 11, 0, 0xFFFF, 0)                                  -- Open, async = true
		aut.SysFreeString(m) aut.SysFreeString(u)
		com(o, 20, 'int(__stdcall*)(void*, int, uint32_t, uint32_t, uint32_t, uint32_t)', 9, 3, 0, 0x800, 0)      -- TLS 1.2, also on Windows 7
		if hr >= 0 then
			if body then
				local a = aut.SafeArrayCreateVector(17, 0, #body)
				ffi.copy(a.data, body, #body)
				hr = com(o, 13, VAR1, 0x2011, 0, tonumber(ffi.cast('uint32_t', a)), 0)
				aut.SafeArrayDestroy(a)
			else hr = com(o, 13, VAR1, 10, 0, 0x80020004, 0) end
		end
		if hr < 0 then release(o) return done(-2) end
		photo.requests[#photo.requests + 1] = { o = o, done = done, till = os.clock() + 45 }
	end
	-- finished = the body can be read (before that it answers E_PENDING). WaitForResponse(0) is there for what goes wrong: no internet, no such address.
	local function askTick()
		for i = #photo.requests, 1, -1 do
			local q, ok, code, v = photo.requests[i], ffi.new('int16_t[2]'), ffi.new('int32_t[1]', -3), ffi.new('ML_VAR')
			local hr = com(q.o, 21, 'int(__stdcall*)(void*, uint32_t, uint32_t, uint32_t, uint32_t, int16_t*)', 3, 0, 0, 0, ok)
			local got = hr >= 0 and com(q.o, 14, 'int(__stdcall*)(void*, int32_t*)', code) >= 0 and com(q.o, 17, 'int(__stdcall*)(void*, ML_VAR*)', v) >= 0
			if hr < 0 or got or os.clock() > q.till then
				table.remove(photo.requests, i)
				local data = ''
				if got and v.a % 65536 == 0x2011 and v.c ~= 0 then
					local a = ffi.cast('ML_ARRAY*', v.c)
					data = ffi.string(a.data, a.count)
					aut.SafeArrayDestroy(a)
				end
				if not got then com(q.o, 22, 'int(__stdcall*)(void*)') end                          -- Abort
				release(q.o)
				q.done(got and code[0] or -3, data)
			end
		end
	end

	local function answer(id, done, size, receipt)
		if not receipt or not receipt:match('^%x+$') or #receipt ~= 16 then done, receipt = 0, ('0'):rep(16) end
		local bs = raknetNewBitStream()
		raknetBitStreamWriteInt8(bs, MLP)
		raknetBitStreamWriteInt8(bs, 3)
		raknetBitStreamWriteInt16(bs, id)
		raknetBitStreamWriteInt8(bs, done)
		raknetBitStreamWriteInt32(bs, size)
		raknetBitStreamWriteString(bs, receipt)
		raknetSendBitStream(bs)
		raknetDeleteBitStream(bs)
		log('photo %d: %s (%d)', id, done == 1 and 'saved' or done == 2 and 'deleted' or 'FAILED', size)
	end

	-- ---- picture ----------------------------------------------------------------------------------------------
	-- cell: 0 what (0 nothing, 1 copy now, 2 copied), 4 back buffer, 8 our copy, 12 the answer of StretchRect
	local cell, DEVICE, CALL = nil, 0xC97C28, 0x53EB12                      -- CALL: Render2dStuff in Idle (the HUD, after the 3D scene)
	local function hook()
		if cell then return cell ~= 0 end
		cell = 0
		if u8p(CALL)[0] ~= 0xE8 then return log('photo: another gta_sa.exe') end
		local page = alloc(4096, 0x40)
		if page == 0 then return end
		local next = (CALL + 5 + u32p(CALL + 1)[0]) % 4294967296                    -- where it goes now (another script may have changed it)
		local p = page + 64
		local function b(...) for _, v in ipairs { ... } do u8p(p)[0] = v p = p + 1 end end
		local function d(v) u32p(p)[0] = v % 4294967296 p = p + 4 end
		b(0x83, 0x3D) d(page) b(0x01, 0x75, 0x2F)                                   -- cmp [what],1 / jne out
		b(0x6A, 0, 0x6A, 0, 0xFF, 0x35) d(page + 8) b(0x6A, 0, 0xFF, 0x35) d(page + 4)      -- filter, rect, copy, rect, back buffer
		b(0xA1) d(DEVICE) b(0x50, 0x8B, 0x00, 0xFF, 0x90) d(34 * 4)                 -- device->StretchRect
		b(0xA3) d(page + 12) b(0xC7, 0x05) d(page) d(2)                             -- answer, what = 2
		b(0xE9) d(next - (p + 4))                                                   -- out: jmp to the HUD
		local old = ffi.new('uint32_t[1]')
		if ffi.C.VirtualProtect(ffi.cast('void*', CALL), 5, 0x40, old) == 0 then return end
		u32p(CALL + 1)[0] = (page + 64 - (CALL + 5)) % 4294967296
		ffi.C.VirtualProtect(ffi.cast('void*', CALL), 5, old[0], old)
		cell = page
		return true
	end

	local gdi, JPEG, QUALITY
	local function saveJpeg(path, w, h, stride, data)
		if not gdi then
			local lib = ffi.load('gdiplus')
			if lib.GdiplusStartup(ffi.new('uint32_t[1]'), ffi.new('uint32_t[4]', { 1, 0, 0, 0 }), nil) ~= 0 then return end
			gdi, JPEG, QUALITY = lib, guid('557CF401-1A04-11D3-9A73-0000F81EF32E'), guid('1D5BE4B5-FA4A-452D-9CDD-5DB35105E7EB')
		end
		local value, params, image = ffi.new('uint32_t[1]', 86), ffi.new('uint32_t[8]'), ffi.new('uint32_t[1]')
		params[0] = 1
		ffi.copy(params + 1, QUALITY, 16)
		params[5], params[6], params[7] = 1, 4, tonumber(ffi.cast('uint32_t', value))
		if gdi.GdipCreateBitmapFromScan0(w, h, stride, 0x22009, data, image) ~= 0 then return end
		local good = gdi.GdipSaveImageToFile(image[0], wide(path), JPEG, params) == 0
		gdi.GdipDisposeImage(image[0])
		return good
	end

	local MAKE = 'int(__stdcall*)(void*, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t*, void*)'
	local function drop(s) for _, k in ipairs { 'back', 'full', 'small', 'mem' } do release(s[k]) s[k] = nil end end
	local function begin(s)                                                              -- the copy itself is made when this frame is drawn
		local dev, out, desc = u32p(DEVICE)[0], ffi.new('uint32_t[1]'), ffi.new('uint32_t[8]')
		if dev == 0 or not hook() then return end
		if com(dev, 18, 'int(__stdcall*)(void*, uint32_t, uint32_t, uint32_t, uint32_t*)', 0, 0, 0, out) < 0 then return end
		s.back = out[0]
		com(s.back, 12, 'int(__stdcall*)(void*, uint32_t*)', desc)
		s.W, s.H = desc[6], desc[7]
		if com(dev, 28, MAKE, s.W, s.H, desc[0], 0, 0, 0, out, nil) < 0 then return end
		s.full = out[0]
		u32p(cell + 4)[0], u32p(cell + 8)[0], u32p(cell + 12)[0], u32p(cell)[0] = s.back, s.full, 0, 1
		s.frames = 0
		return true
	end
	local function finish(s)                                                             -- cut, made smaller, read, JPEG
		local dev, out = u32p(DEVICE)[0], ffi.new('uint32_t[1]')
		if u32p(cell + 12)[0] >= 0x80000000 then return end
		local l, t = math.max(0, math.floor(s.x * s.W)), math.max(0, math.floor(s.y * s.H))
		local r, b = math.min(s.W, math.floor((s.x + s.w) * s.W)), math.min(s.H, math.floor((s.y + s.h) * s.H))
		if r - l < 32 or b - t < 32 then return end
		local k = math.min(1, 1280 / math.max(r - l, b - t))
		local w, h = math.floor((r - l) * k), math.floor((b - t) * k)
		if com(dev, 28, MAKE, w, h, 22, 0, 0, 0, out, nil) < 0 then return end
		s.small = out[0]
		if com(dev, 34, 'int(__stdcall*)(void*, uint32_t, const int32_t*, uint32_t, void*, uint32_t)', s.full, ffi.new('int32_t[4]', l, t, r, b), s.small, nil, 2) < 0 then return end
		if com(dev, 36, 'int(__stdcall*)(void*, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t*, void*)', w, h, 22, 2, out, nil) < 0 then return end
		s.mem = out[0]
		if com(dev, 32, 'int(__stdcall*)(void*, uint32_t, uint32_t)', s.small, s.mem) < 0 then return end
		local lock = ffi.new('uint32_t[2]')
		if com(s.mem, 13, 'int(__stdcall*)(void*, uint32_t*, void*, uint32_t)', lock, nil, 0x10) < 0 then return end
		ffi.C.CreateDirectoryA(folder(), nil)
		local good = saveJpeg(s.path, w, h, tonumber(ffi.cast('int32_t', lock[0])), ffi.cast('void*', lock[1]))
		com(s.mem, 14, 'int(__stdcall*)(void*)')
		return good and readFile(s.path)
	end

	-- ---- the picture on the phone -------------------------------------------------------------------------------
	local function sizeOf(d)                                                            -- width and height in a JPEG
		local i = 3
		while i + 8 < #d do
			local a, m, n = d:byte(i), d:byte(i + 1), d:byte(i + 2) * 256 + d:byte(i + 3)
			if a ~= 0xFF then return end
			if m >= 0xC0 and m <= 0xC2 then return d:byte(i + 7) * 256 + d:byte(i + 8), d:byte(i + 5) * 256 + d:byte(i + 6) end
			i = i + 2 + n
		end
	end
	local function hide(slot)                                                           -- nil = all of them
		for n, v in pairs(photo.views) do
			if not slot or n == slot then
				if v.tex then renderReleaseTexture(v.tex) end
				photo.views[n] = nil
			end
		end
	end
	local function open(v, d)
		local w, h = sizeOf(d)
		if w and h > 0 then v.tex, v.iw, v.ih, v.born = renderLoadTextureFromFile(v.path), w, h, os.clock() end
	end
	local function draw(v)                                                              -- comes in 0.22 s: a little smaller and see-through first
		if not v.tex then return end
		local W, H = getScreenResolution()
		local e = math.min(1, (os.clock() - v.born) / 0.22)
		e = 1 - (1 - e) ^ 3
		local k = math.min(v.w * W / v.iw, v.h * H / v.ih) * (0.86 + 0.14 * e)
		local w, h = v.iw * k, v.ih * k
		renderDrawTexture(v.tex, (v.x + v.w / 2) * W - w / 2, (v.y + v.h / 2) * H - h / 2, w, h, 0, math.floor(255 * e) * 0x1000000 + 0xFFFFFF)
	end

	function photo.read(what, bs)                                                        -- from the server
		local o = { what = what, id = u16(bs) }
		if what == 11 then photo.esc = o.id > 0 and os.clock() + o.id / 1000 or nil return end
		if what == 7 then o.wide = u8(bs) end
		if what == 7 or what == 8 then o.x, o.y, o.w, o.h = raknetBitStreamReadFloat(bs), raknetBitStreamReadFloat(bs), raknetBitStreamReadFloat(bs), raknetBitStreamReadFloat(bs) end
		local n = u16(bs)
		o.url = n > 0 and n < 512 and raknetBitStreamReadString(bs, n) or ''
		local list = photo.orders or {}
		if #list < 24 then list[#list + 1] = o end
		photo.orders = list
	end
	function photo.reset() photo.orders, photo.esc = nil, nil hide() end

	local function run(o)
		if o.what == 10 then if o.url ~= '' then setClipboardText(o.url) end return end
		if o.what == 8 then hide(o.id ~= 0 and o.id or nil) if o.id == 0 then return end end
		local name = nameOf(o.url)
		if not name then return o.what ~= 8 and answer(o.id, 0, -4) end
		o.path = folder() .. '\\' .. name
		if o.what == 7 then
			if photo.shot or not begin(o) then drop(o) return answer(o.id, 0, -5) end
			photo.shot = o
		elseif o.what == 8 then
			photo.views[o.id] = o
			local d = readFile(o.path)
			if d then return open(o, d) end
			ask('GET', o.url, nil, function(code, data)
				if code ~= 200 or #data < 500 then return log('photo: not shown (%d)', code) end
				ffi.C.CreateDirectoryA(folder(), nil)
				local f = io.open(o.path, 'wb')
				if f then f:write(data) f:close() if photo.views[o.id] == o then open(o, data) end end
			end)
		elseif o.what == 9 then
			ask('DELETE', o.url, nil, function(code, data)
				if code == 200 then os.remove(o.path) end
				answer(o.id, 2, code == 200 and 0 or code, code == 200 and data or nil)
			end)
		end
	end
	function photo.tick()
		local s = photo.shot
		if s then
			s.frames = s.frames + 1
			local copied = u32p(cell)[0] == 2
			if copied or s.frames > 90 then
				photo.shot = nil
				u32p(cell)[0] = 0
				local good, data = pcall(function() return copied and finish(s) end)
				drop(s)
				if not good then log('ERROR in photo: %s', tostring(data)) end
				if not good or not data then answer(s.id, 0, -6)
				else ask('PUT', s.url, data, function(code, text) answer(s.id, 1, code == 200 and #data or code, code == 200 and text or nil) end) end
			end
		end
		if photo.orders then
			local list = photo.orders
			photo.orders = nil
			for _, o in ipairs(list) do run(o) end
		end
		askTick()
		if not isPauseMenuActive() then for _, v in pairs(photo.views) do draw(v) end end
	end

	-- ESC while the mouse is away and the server waits for it (call card, camera): the server is told, the menu of GTA stays closed
	function onWindowMessage(msg, key)
		if key ~= 27 or (msg ~= 0x100 and msg ~= 0x101) then return end
		if msg == 0x101 then if photo.eaten then photo.eaten = nil consumeWindowMessage(true, false) end return end
		if photo.eaten then return consumeWindowMessage(true, false) end                    -- the key is held
		if not photo.esc or os.clock() < photo.esc or isPauseMenuActive() or sampIsCursorActive() or sampIsChatInputActive() or sampIsDialogActive() then return end
		photo.esc, photo.eaten = nil, true
		consumeWindowMessage(true, false)
		local bs = raknetNewBitStream()
		raknetBitStreamWriteInt8(bs, MLP)
		raknetBitStreamWriteInt8(bs, 4)
		raknetBitStreamWriteInt8(bs, 1)
		raknetSendBitStream(bs)
		raknetDeleteBitStream(bs)
	end
end

-- ---- the phone in the hand (server: Phone/Peek.pwn) ----------------------------------------------------------------
-- The server attaches the GTA phone 18868 (so old clients see one too). Here it becomes our model, and PED phone_in is stopped half way: he looks at it.
local hand = { base = 18868, file = 'ml_hphone', held = {} }
function hand.attached(bs)                                                              -- RPC 113: u16 player, i32 slot, 1 bit there / away, i32 model ...
	raknetBitStreamResetReadPointer(bs)
	local pid, slot, there = u16(bs), raknetBitStreamReadInt32(bs), raknetBitStreamReadBool(bs)
	local model = there and raknetBitStreamReadInt32(bs) or 0
	raknetBitStreamResetReadPointer(bs)
	if model ~= hand.base then
		if hand.held[pid] == slot then hand.held[pid] = nil end
		return
	end
	hand.held[pid] = slot
	local x
	for id, m in pairs(list) do if m.kind == OBJ and m.file == hand.file then x = models[id] end end
	local data = tonumber(ffi.cast('uint32_t', raknetBitStreamGetDataPtr(bs)))
	if not x or not data or data == 0 then return end
	for i = 0, 31 do                                                                     -- the model starts at bit 49: bit by bit
		local on = math.floor(x / 2 ^ (math.floor(i / 8) * 8 + 7 - i % 8)) % 2
		local at, mask = data + math.floor((49 + i) / 8), 2 ^ (7 - (49 + i) % 8)
		local b = u8p(at)[0]
		if math.floor(b / mask) % 2 ~= on then u8p(at)[0] = on == 1 and b + mask or b - mask end
	end
end
function hand.tick()
	for pid in pairs(hand.held) do
		local found, ped = sampGetCharHandleBySampPlayerId(pid)
		if not found then
			local own, me = sampGetPlayerIdByCharHandle(PLAYER_PED)
			ped = own and me == pid and PLAYER_PED or nil
		end
		if ped and doesCharExist(ped) and isCharPlayingAnim(ped, 'phone_in') and getCharAnimCurrentTime(ped, 'phone_in') >= 0.52 then
			setCharAnimSpeed(ped, 'phone_in', 0.0)
			if getCharAnimCurrentTime(ped, 'phone_in') > 0.62 then setCharAnimCurrentTime(ped, 'phone_in', 0.55) end
		end
	end
end

-- ---- the phone moves (server: Phone/Motion.pwn) --------------------------------------------------------------------
-- One message says how the next textdraws come in; they are moved here, in every frame, inside the memory of SA-MP. Before it is used once, a textdraw
-- of the server is compared with that memory: when it is not where we think, nothing is moved and the phone is just there.
-- Android has the same numbers in Net/MegaMotion.cpp: change both.
local motion = { ok = nil, win = false, was = {}, old = {}, tries = 0, items = {}, gone = {}, n = 0, left = 0, kind = 0, t = 0, pulse = 255 }
do
	local LAST = { 0.62, 0.30, 0.52, 0.56, 0.44, 0.44, 0.24, 0.62, 0.26, 0.55, 0.28, 60 }                  -- seconds of each kind
	local floor, min, max = math.floor, math.min, math.max
	local function clamp(v) return v < 0 and 0 or v > 1 and 1 or v end
	local function out(p) p = 1 - clamp(p) return 1 - p * p * p * p end                     -- fast, then soft
	local function soft(p) p = clamp(p) return p * p * (3 - 2 * p) end
	local function back(p, s) p = clamp(p) - 1 return 1 + (s + 1) * p * p * p + s * p * p end -- too far, then back

	-- where item i is at the time t: x, y, how much wider, how much higher, how much of it is seen, true = that much whatever its colour says
	function motion.place(i, t)
		local m, k = motion, motion.kind
		local x, y, w, h, X, Y, W, H = i.x, i.y, i.w, i.h, m.x, m.y, m.w, m.h
		local p = t / LAST[k]
		if k == 1 or k == 2 then                                                             -- the phone: from below, it grows a little; away: smaller and down
			local s, d
			if k == 1 then s, d = 0.86 + 0.14 * out(p), (1 - back(p, 1.15)) * H * 1.08
			else p = clamp(p) s, d = 1 - 0.12 * p, p * p * (1.6 - 0.6 * p) * H * 1.1 end
			local cx, cy = X + W / 2, Y + H
			return cx + (x - cx) * s, cy + (y - cy) * s + d, s, s, 1
		end
		if k == 12 then                                                                      -- the loading screen: iw = how many seconds it stays
			local D, a = m.iw, soft(t / 0.22) * soft((m.iw - t) / 0.28)
			local e = clamp(t / (D - 0.35))
			e = 0.55 * soft(e * 1.6) + 0.45 * soft(e * 1.9 - 0.9)                                -- quick, a short wait, then full
			if i.at == 0 then local s = 1 + 0.07 * (1 - clamp(t / D)) return x - w * (s - 1) / 2, y - h * (s - 1) / 2, s, s, a end
			if i.at == 1 then local s = 0.84 + 0.16 * back((t - 0.08) / 0.7, 1.7) return x + w * (1 - s) / 2, y + h * (1 - s) / 2, s, s, a * soft((t - 0.08) / 0.35) end
			a = a * soft((t - 0.28) / 0.3)
			if i.at == 2 then return x, y + 10 * (1 - out((t - 0.28) / 0.5)), 1, 1, a * (0.72 + 0.28 * math.cos(t * 5)) end
			if i.at == 4 then return x, y, max(0.004, e), 1, a end
			if i.at == 5 then return x - 237.2 * (1 - e), y, 1, 1, a end
			return x, y, 1, 1, a
		end
		if k == 10 then                                                                      -- any window of the server: the panel comes up, what is on it follows
			if i.w >= 600 and i.h >= 380 then return x, y, 1, 1, soft(p / 0.35) end              -- dark layer, whole screen
			local s, cx, cy = 0.86 + 0.14 * back(p * 1.15, 1.6), X + W / 2, Y + H / 2
			if i.w * i.h > W * H * 0.45 then return cx + (x - cx) * s, cy + (y - cy) * s, s, s, clamp(p * 6) end
			local q = p * 1.5 - 0.1 - 0.4 * clamp((x - X) / W * 0.3 + (y - Y) / H * 0.7)
			return cx + (x - cx) * s, cy + (y - cy) * s + (1 - back(q, 1.4)) * H * 0.06, s, s, soft(q / 0.36)
		end
		if k == 11 then                                                                      -- another page of it: only what is new moves
			if i.old == 2 then return x, y, 1, 1, 1 elseif i.old == 1 then return x, y, 1, 1, 0.45 + 0.55 * soft(p) end
			return x, y + (1 - back(p, 1.2)) * 9, 1, 1, soft(p / 0.7)
		end
		if k == 7 then return x, y, 1, 1, soft(p) end
		if k == 8 then return x + (1 - back(p, 1.9)) * W * 1.3, y, 1, 1, clamp(p * 5) end
		if k == 9 then p = clamp(p) return x + (2.6 * p * p * p - 1.2 * p * p) * W * 1.3, y, 1, 1, 1 end      -- a little back first, then away
		local full = w >= W * 0.95 and h >= H * 0.9
		if k == 4 and m.iw > 0 and i.at == m.n - 1 then                                       -- the application goes back into its icon
			local e = out(p * 1.15)
			return X + (m.ix - X) * e, Y + (m.iy - Y) * e, 1 + (m.iw / W - 1) * e, 1 + (m.ih / H - 1) * e, 1 - soft((p - 0.18) / 0.34), true
		end
		if w > W * 1.02 or y < Y + H * 0.045 and not full or y > Y + H * 0.95 then return x, y, 1, 1, 1 end      -- frame, status bar, bar at the bottom
		local far = clamp((y - Y) / H)
		if k == 3 then
			if full and (i.at == 0 or i.at == m.n - 1) then return x, y, 1, 1, 1 end             -- wallpaper, brightness
			local e = min(back(p * 1.3, 0.8), 1.012)
			local rx, ry, sx, sy = m.ix + (X - m.ix) * e, m.iy + (Y - m.iy) * e, (m.iw + (W - m.iw) * e) / W, (m.ih + (H - m.ih) * e) / H
			if full then return rx, ry, sx, sy, clamp(p * 6) end
			local q = p * 1.5 - 0.14 - far * 0.36                                              -- what is in it rises after it, from the top to the bottom
			return rx + (x - X) * sx, ry + (y - Y) * sy + (1 - back(q, 1.2)) * H * 0.08, sx, sy, soft(q / 0.42)
		end
		if full then return x, y, 1, 1, 1 end
		if k == 4 then                                                                       -- the icons fall into their places, the near ones first
			local cx, cy = X + W / 2, Y + H / 2
			local fx, fy = m.iw > 0 and m.ix + m.iw / 2 or cx, m.iw > 0 and m.iy + m.ih / 2 or Y + H
			local q = p * 1.5 - 0.5 * min(1, math.sqrt((x + w / 2 - fx) ^ 2 + (y + h / 2 - fy) ^ 2) / H)
			local s = 1 + 0.32 * (1 - back(q, 1.5))
			return cx + (x - cx) * s, cy + (y - cy) * s, s, s, soft((q - 0.03) / 0.36)
		end
		p = p * 1.45 - far * 0.45                                                            -- next, back: line after line
		return x + (k == 5 and 1 or -1) * (1 - back(p, 1.0)) * W * 0.34, y, 1, 1, soft((p - 0.02) / 0.4)
	end

	local function alpha(colour, a, own) return colour % 0x1000000 + floor((own and 255 or floor(colour / 0x1000000)) * a + 0.5) * 0x1000000 end
	-- the 5 numbers of the message or of the memory: x y, letters or size, colour, shadow colour
	local function write(i, x, y, w, h, colour, dark, at, off, box)
		f32p(at + off.x)[0], f32p(at + off.x + 4)[0] = x, y
		if i.pic then f32p(at + off.size)[0], f32p(at + off.size + 4)[0] = i.w * w, i.h * h
		else
			f32p(at)[0], f32p(at + 4)[0] = i.lw * w, i.lh * h
			if i.mid then f32p(at + off.size + 4)[0] = i.bh * w else f32p(at + off.size)[0] = x + (i.bw - i.x) * w end      -- width of the box: around x, or up to a place
			u32p(at + off.box)[0] = box or i.box
		end
		u32p(at + 8)[0], u32p(at + off.dark)[0] = colour, dark
	end
	local MESSAGE, MEMORY = { size = 12, x = 32, dark = 26, box = 20 }, { size = 15, x = 40, dark = 28, box = 23 }
	local function now(i, at, off)
		local x, y, w, h, a, own = i.x, i.y, 1, 1, 1
		if motion.moving then x, y, w, h, a, own = motion.place(i, motion.t) end
		if i.press then                                                                        -- the button goes in and comes back
			local s = 1 - 0.14 * math.sin(math.pi * clamp((os.clock() - i.press) / 0.2))
			x, y, w, h = i.px + (x - i.px) * s, i.py + (y - i.py) * s, w * s, h * s
		end
		write(i, x, y, w, h, alpha(i.colour, a, own), alpha(i.dark, a), at, off, not i.pic and alpha(i.box, a) or nil)
	end
	local function addressOf(id)
		local pool = sampGetTextdrawPoolPtr()
		if not pool or pool == 0 or id >= 2304 or u32p(pool + id * 4)[0] == 0 then return end
		local td = u32p(pool + 0x2400 + id * 4)[0]
		return td ~= 0 and td + motion.at or nil
	end
	local function look()                                                                   -- is the memory of SA-MP as expected?
		local s = motion.probe
		motion.probe = nil
		motion.at = 2403
		local at = addressOf(s.id)
		motion.tries = motion.tries + 1
		if at and f32p(at + 40)[0] == s.x and f32p(at + 44)[0] == s.y and u32p(at + 8)[0] == s.colour and f32p(at)[0] == s.lw and u8p(at + 36)[0] == s.font then
			motion.ok = true
			log('motion: ready')
		elseif motion.tries >= 8 then motion.ok = false log('motion: another samp.dll, the phone does not move') end
	end

	-- the old screen stays until the new one is complete (its textdraws can come one frame later): no moment without a phone
	local function clean(all)
		for id, till in pairs(motion.gone) do if all or os.clock() > till then motion.gone[id] = nil sampTextdrawDelete(id) end end
	end
	function motion.reset()
		motion.items, motion.moving, motion.left, motion.pulse, motion.probe, motion.gone = {}, false, 0, 255, nil, {}
		motion.win, motion.open, motion.was, motion.old = false, nil, {}, {}
	end
	function motion.begin(bs)
		local n, kind, pulse = u16(bs), u8(bs), u8(bs)
		local f = {}
		for i = 1, 8 do f[i] = raknetBitStreamReadFloat(bs) if not (f[i] > -5000 and f[i] < 5000) then return end end
		if kind > 12 or kind == 11 or kind == 12 and f[7] < 0.5 or f[3] <= 0 or f[4] <= 0 then return end
		if (kind == 2 or kind == 9) and motion.win then return end                              -- another window took the place of the phone
		if kind == 10 then return motion.window() end
		motion.win = false
		motion.x, motion.y, motion.w, motion.h, motion.ix, motion.iy, motion.iw, motion.ih = unpack(f)
		motion.kind, motion.t, motion.last, motion.n, motion.pulse = kind, 0, nil, n, pulse
		if not motion.ok or kind == 0 and pulse == 255 then motion.moving = false end
		if kind == 2 or kind == 9 then
			motion.left, motion.moving, motion.pulse = 0, motion.ok and next(motion.items) ~= nil, 255
			return
		end
		motion.items, motion.left, motion.moving, motion.till = {}, n, motion.ok and kind ~= 0, os.clock() + 1
	end
	-- kind 10: the textdraws that come now are a window. The same window again (another page, a click)? Then what was there stays still.
	function motion.window()
		local now = os.clock()
		if motion.win and motion.open and now - motion.open < 0.03 then return end               -- frame and content of one window
		local old, n = {}, 0
		if motion.win then
			for _, i in pairs(motion.items) do old[i.key] = i.text n = n + 1 end
			for key, w in pairs(motion.was) do if now - w.at < 0.2 and not old[key] then old[key] = w.text n = n + 1 end end
		end
		motion.old, motion.was, motion.items, motion.pulse, motion.left, motion.iw = old, {}, {}, 255, 0, 0
		motion.win, motion.open, motion.seen, motion.kind, motion.t, motion.last = true, now, now, n >= 5 and 11 or 10, 0, nil
		motion.moving = motion.ok == true
		motion.x, motion.y, motion.w, motion.h = 0, 0, 640, 448
	end
	-- the place of a window: around everything that is not the whole screen
	local function around()
		local x0, y0, x1, y1 = 1e9, 1e9, -1e9, -1e9
		for _, i in pairs(motion.items) do
			if i.w < 600 then x0, y0, x1, y1 = min(x0, i.x), min(y0, i.y), max(x1, i.x + i.w), max(y1, i.y + i.h) end
		end
		if x1 > x0 and y1 > y0 then motion.x, motion.y, motion.w, motion.h = x0, y0, x1 - x0, y1 - y0 end
	end
	-- RPC 134: u16 id, then the textdraw. What we move starts at its place, so it is never seen where it ends.
	function motion.shown(bs)
		local data, size = tonumber(ffi.cast('uint32_t', raknetBitStreamGetDataPtr(bs))), raknetBitStreamGetNumberOfBytesUsed(bs)
		if not data or data == 0 or size < 60 or motion.ok == false then return end
		local id, at = u16p(data)[0], data + 3                                                -- after id and flags
		local i = { x = f32p(at + 32)[0], y = f32p(at + 36)[0], w = f32p(at + 12)[0], h = f32p(at + 16)[0], lw = f32p(at)[0], lh = f32p(at + 4)[0], colour = u32p(at + 8)[0], dark = u32p(at + 26)[0], pic = u8p(at + 30)[0] == 4 or u8p(at + 30)[0] == 5, box = u32p(at + 20)[0], mid = floor(u8p(at - 1)[0] / 8) % 2 == 1 }
		if motion.ok == nil then motion.probe = motion.probe or { id = id, x = i.x, y = i.y, colour = i.colour, lw = i.lw, font = u8p(at + 30)[0] } end
		motion.gone[id] = nil
		local was = motion.items[id]
		if motion.win and motion.open and not was then
			i.at, motion.seen = 0, os.clock()
		elseif motion.left > 0 and os.clock() < (motion.till or 0) then
			i.at = motion.n - motion.left
			motion.left = motion.left - 1
			if motion.left == 0 then clean(true) end
		elseif was then i.at = was.at                                       -- shown again: another colour or text
		else motion.items[id] = nil return end
		if not i.pic then i.bw, i.bh, i.w, i.h = i.w, i.h, 0, 0 end
		if motion.win then
			i.key = string.format('%.0f %.0f %.0f %.0f', i.x * 2, i.y * 2, i.w * 2, i.h * 2)
			i.text = size > 67 and ffi.string(ffi.cast('const char*', data + 67), size - 67) or ''
			i.old = was and 2 or motion.old[i.key] and (motion.old[i.key] == i.text and 2 or 1) or 0
		end
		motion.items[id] = i
		if motion.ok and motion.moving then
			now(i, at, MESSAGE)
			if motion.win and motion.open and motion.kind == 10 then u32p(at + 8)[0], u32p(at + 26)[0] = alpha(i.colour, 0), alpha(i.dark, 0) if not i.pic then u32p(at + 20)[0] = alpha(i.box, 0) end end      -- its place is known when all of it is here
		end
	end
	function motion.hidden(bs)                                                               -- RPC 135. true = stays until the new screen is there
		raknetBitStreamResetReadPointer(bs)
		local id = u16(bs)
		raknetBitStreamResetReadPointer(bs)
		if not motion.items[id] then return end
		if motion.win then local i = motion.items[id] motion.was[i.key], motion.items[id] = { at = os.clock(), text = i.text }, nil return end
		motion.items[id] = nil
		if motion.kind == 12 then motion.moving = motion.moving and next(motion.items) ~= nil return end
		if motion.ok and motion.kind ~= 2 and motion.kind ~= 9 then motion.gone[id] = os.clock() + 0.15 return true end
	end
	-- he clicked a textdraw of the phone: it and what lies on it move, before the server has answered
	function motion.pressed(id)
		local b = motion.items[id]
		if not motion.ok or motion.moving or not b or not b.pic or b.w > motion.w * 0.6 then return end
		motion.pressTill = os.clock() + 0.2
		for _, i in pairs(motion.items) do
			local x, y = i.x + i.w / 2, i.y + i.h / 2
			if x >= b.x - 0.5 and x <= b.x + b.w + 0.5 and y >= b.y - 0.5 and y <= b.y + b.h + 0.5 and i.w <= b.w * 1.1 then i.press, i.px, i.py = os.clock(), b.x + b.w / 2, b.y + b.h / 2 end
		end
	end
	function motion.tick()
		if motion.probe then look() end
		if next(motion.gone) then clean() end
		if motion.pressTill then
			local over = os.clock() >= motion.pressTill
			for id, i in pairs(motion.items) do
				if i.press then
					if over then i.press = nil end
					local at = addressOf(id)
					if at and not motion.moving and i.at ~= motion.pulse and not (motion.kind == 4 and i.at == motion.n - 1 and motion.iw > 0) then now(i, at, MEMORY) end
				end
			end
			if over then motion.pressTill = nil end
		end
		if not motion.moving and motion.pulse == 255 then return end
		local clock = os.clock()
		motion.t = motion.t + min(motion.last and clock - motion.last or 0, 0.034)              -- a slow frame (new pictures) does not skip the movement
		motion.last = clock
		if motion.win and motion.open then
			around()
			if clock - motion.seen > 0.05 then motion.open = nil end
		end
		if motion.moving then
			local over = motion.t >= LAST[motion.kind]
			if over then motion.t = LAST[motion.kind] end
			for id, i in pairs(motion.items) do
				local at = addressOf(id)
				if at then
					if over and motion.kind >= 10 then write(i, i.x, i.y, 1, 1, i.colour, i.dark, at, MEMORY) else now(i, at, MEMORY) end
				end
			end
			if over then motion.moving = false end
		end
		if motion.pulse ~= 255 then                                                            -- the ring around the face while it rings
			for id, i in pairs(motion.items) do
				if i.at == motion.pulse then
					local at, p = addressOf(id), motion.t % 1.25 / 1.25
					local s = 0.76 + 0.62 * out(p)
					if at then
						local x, y, _, _, a = i.x, i.y, 1, 1, 1
						if motion.moving then x, y, _, _, a = motion.place(i, motion.t) end
						write(i, x + i.w * (1 - s) / 2, y + i.h * (1 - s) / 2, s, s, i.colour % 0x1000000 + floor(max(0, 1 - p) * 0.55 * a * 255) * 0x1000000, i.dark, at, MEMORY)
					end
				end
			end
		end
	end
end

-- ---- the camera of the phone from his eyes (server: Phone/Photos.pwn, [EYE]) ----------------------------------------
-- u16 0 = off, 1 = he walks and looks around with the mouse, the wheel is the zoom, 2 = the picture is held (the mouse is on the buttons)
local eye = { how = 0, yaw = 0, pitch = 0, fov = 70 }
function eye.set(how)
	if how == 1 and eye.how == 0 then eye.yaw, eye.pitch, eye.fov, eye.wide = -getCharHeading(PLAYER_PED), 0, 70, nil end
	if how == 0 and eye.how ~= 0 then
		cameraSetLerpFov(70, 70, 1, false)
		restoreCameraJumpcut()
	end
	eye.how = how
end
function eye.tick()
	if eye.want then local how = eye.want eye.want = nil eye.set(how) end
	if eye.how == 0 then return end
	if not doesCharExist(PLAYER_PED) or isCharInAnyCar(PLAYER_PED) then return eye.set(0) end
	if eye.how == 1 then
		if not isPauseMenuActive() and not sampIsCursorActive() and not sampIsChatInputActive() and not sampIsDialogActive() then
			local mx, my = getPcMouseMovement()
			local k = eye.fov / 70 / 5
			eye.yaw = (eye.yaw + mx * k) % 360
			eye.pitch = math.max(-75, math.min(75, eye.pitch + my * k))
			local wheel = getMousewheelDelta()
			if wheel ~= 0 then eye.fov = math.max(18, math.min(80, eye.fov - wheel * 6)) end
		end
		local x, y, z = getCharCoordinates(PLAYER_PED)
		local a = math.rad(eye.yaw)
		eye.x, eye.y, eye.z = x + 0.45 * math.sin(a), y + 0.45 * math.cos(a), z + 0.68
	end
	if not eye.x then return end
	local a, b = math.rad(eye.yaw), math.rad(eye.pitch)
	setFixedCameraPosition(eye.x, eye.y, eye.z, 0, 0, 0)
	pointCameraAtPoint(eye.x + math.sin(a) * math.cos(b), eye.y + math.cos(a) * math.cos(b), eye.z + math.sin(b), 2)
	if eye.wide ~= eye.fov then eye.wide = eye.fov cameraSetLerpFov(eye.fov, eye.fov, 1, true) end
end

function onSendRpc(id, bs)
	if off or id ~= 83 then return end                                                       -- a click on a textdraw
	raknetBitStreamResetReadPointer(bs)
	local td = u16(bs)
	raknetBitStreamResetReadPointer(bs)
	try('motion', motion.pressed, td)
end

function onReceiveRpc(id, bs)
	if off and id ~= 139 then return end
	if id == 139 then                                  -- InitGame: a new connection
		hello, helloAt, gotList, pending, skins = true, os.clock(), false, {}, {}
		hellos, nextHello = 0, nil
		weapons, weaponsOff = {}, {}
		mapReset()
		photo.reset()
		motion.reset()
		eye.want = 0
		hand.held = {}
		map.on, map.go, mapSprite, mapStart = false, false, 0, os.clock()
	elseif id == 164 or id == 165 then
		raknetBitStreamResetReadPointer(bs)
		pending[u16(bs)] = nil
		raknetBitStreamResetReadPointer(bs)
	elseif id == 163 or id == 138 then                 -- the player is out of sight / left
		raknetBitStreamResetReadPointer(bs)
		local pid = u16(bs)
		skins[pid], weapons[pid], weaponsOff[pid], hand.held[pid] = nil, nil, nil, nil
		raknetBitStreamResetReadPointer(bs)
	elseif id == 47 and map.on and not map.own then    -- DestroyObject of the server: that number is free again
		raknetBitStreamResetReadPointer(bs)
		local object = u16(bs)
		if map.slots[object] == -1 then map.slots[object] = nil end
		raknetBitStreamResetReadPointer(bs)
	end
	if id == 134 then try('motion', motion.shown, bs) end
	if id == 135 then local _, stays = pcall(motion.hidden, bs) if stays == true then return false end end
	if id == 134 and not map.go then               -- ShowTextDraw: a sprite of our pictures?
		raknetBitStreamResetReadPointer(bs)
		local data, size = tonumber(ffi.cast('uint32_t', raknetBitStreamGetDataPtr(bs))), raknetBitStreamGetNumberOfBytesUsed(bs)
		if data and data ~= 0 and size > 8 and ffi.string(ffi.cast('const char*', data), size):find('ml_%w+:') then mapSprite = os.clock() end
	elseif id == 44 then                               -- CreateObject: a custom number becomes our model, or its GTA base
		raknetBitStreamResetReadPointer(bs)
		local object = u16(bs)
		local num = raknetBitStreamReadInt32(bs)
		raknetBitStreamResetReadPointer(bs)
		if map.on and not map.own and object >= MAP_FIRST then
			local data = tonumber(ffi.cast('uint32_t', raknetBitStreamGetDataPtr(bs)))
			mapTaken(object, data and data ~= 0 and ffi.string(ffi.cast('const char*', data + 6), 24) or nil)
		end
		if num > 20000 and num <= 30000 then
			local m = list[num]
			local x = m and m.kind == OBJ and (models[num] or m.base) or 18631
			local data = tonumber(ffi.cast('uint32_t', raknetBitStreamGetDataPtr(bs)))
			if data and data ~= 0 then ffi.cast('int32_t*', data + 2)[0] = x end                     -- u16 objectid, then the model
			if x ~= models[num] then log('object %d shown as %d', num, x) end
		end
	elseif id == 113 then try('phone in the hand', hand.attached, bs)
	elseif id == MLP then
		raknetBitStreamResetReadPointer(bs)
		local what = u8(bs)
		if what == 1 then
			for _ = 1, u16(bs) do
				local kind, num, base, len = u8(bs), u16(bs), u16(bs), u8(bs)
				local file = len > 0 and raknetBitStreamReadString(bs, len) or ''
				local good = kind == CAR and base >= 400 and base <= 611 or kind == SKIN and base > 0 and base <= 311 or kind == OBJ and base >= 321 and base <= 19999 or kind == WEAPON and base >= 321 and base <= 372
				if good and kind == OBJ and file == 'localmap' then map.on = true
				elseif good and num > 20000 and file:match('^[%w_-]+$') then list[num] = { kind = kind, base = base, file = file } end
			end
			gotList, toLoad = true, true
		elseif what == 5 then
			for _ = 1, u16(bs) do
				local num, ride, top, accel = u16(bs), u16(bs), u16(bs), u8(bs)
				if (ride == 0 or ride >= 400 and ride <= 611) and top <= 400 and accel >= 10 and not handlings[num] then drives[num] = { ride = ride, top = top, accel = accel } end
			end
		elseif what == 2 then
			local vid = u16(bs)
			pending[vid] = { id = u16(bs), tries = 0 }
		elseif what == 3 then
			local pid = u16(bs)
			skins[pid] = u16(bs)
		elseif what == 6 then
			local pid, id = u16(bs), u16(bs)
			log('player %d: the server says weapon %d', pid, id)
			if id ~= 0 then weapons[pid], weaponsOff[pid] = id, nil
			elseif weapons[pid] then weapons[pid], weaponsOff[pid] = nil, 120 end
		elseif what >= 7 and what <= 11 then photo.read(what, bs)
		elseif what == 12 then try('motion', motion.begin, bs)
		elseif what == 13 then eye.want = u16(bs)
		end
		return false
	end
end

-- packet 249: u8 2, u8 version, u8 flags (1 list received, 2 weapons ready, 4 right gta_sa.exe, 8 an error in the script), u16 models ready,
-- u16 models that cannot be shown, u16 the first of them. The server shows it to the admins (/mlcheck) and tells the player what to do.
local reported, reportAt = nil, 0
local function report()
	local ready, failed, first = 0, 0, 0
	for _ in pairs(models) do ready = ready + 1 end
	for id in pairs(bad) do
		failed = failed + 1
		if first == 0 or id < first then first = id end
	end
	local flags = (gotList and 1 or 0) + (weaponsGood and 2 or 0) + (off and 0 or 4) + (next(broken) and 8 or 0)
	local now = flags .. ' ' .. failed .. ' ' .. first
	if now == reported or os.clock() < reportAt then return end
	reported, reportAt = now, os.clock() + 10
	local bs = raknetNewBitStream()
	raknetBitStreamWriteInt8(bs, MLP)
	raknetBitStreamWriteInt8(bs, 2)
	raknetBitStreamWriteInt8(bs, VERSION)
	raknetBitStreamWriteInt8(bs, flags)
	raknetBitStreamWriteInt16(bs, ready)
	raknetBitStreamWriteInt16(bs, failed)
	raknetBitStreamWriteInt16(bs, first)
	raknetSendBitStream(bs)
	raknetDeleteBitStream(bs)
end

local function sayHello()
	local bs = raknetNewBitStream()
	raknetBitStreamWriteInt8(bs, MLP)
	raknetBitStreamWriteInt8(bs, 1)
	raknetBitStreamWriteInt8(bs, VERSION)
	raknetSendBitStream(bs)
	raknetDeleteBitStream(bs)
end

-- SAMPFUNCS.asi needs CLEO.asi: without one of them no script can talk to SA-MP and the player sees only GTA models. Said on his screen,
-- because the chat needs SAMPFUNCS too.
local function noSampfuncs()
	local missing = {}
	for _, f in ipairs { 'SAMPFUNCS.asi', 'CLEO.asi' } do
		if not doesFileExist(getGameDirectory() .. '\\' .. f) then missing[#missing + 1] = f end
	end
	local what = #missing > 0 and table.concat(missing, ' + ') .. ' missing' or 'SAMPFUNCS.asi not loaded'
	log('OFF: %s. No custom cars, skins and weapons', what)
	for _ = 1, 5 do
		printStringNow('~r~MEGA LIFE: ~w~' .. what .. '. Close the game and press PLAY in the launcher', 10000)
		wait(60000)
	end
end

local function showState()
	local n, m, all, wrong = 0, 0, 0, {}
	for _ in pairs(models) do n = n + 1 end
	for _ in pairs(list) do all = all + 1 end
	for id in pairs(bad) do wrong[#wrong + 1] = id end
	table.sort(wrong)
	local function say(...) sampAddChatMessage('[MegaModels] ' .. string.format(...), 0x00D9FF) end
	say('version ' .. SCRIPT .. ', %d models of the server (%s), %d loaded, weapons %s', all, gotList and 'list ok' or 'NO LIST, asked ' .. hellos .. ' times', n, weaponsGood and 'ready' or weaponsGood == nil and 'not checked' or 'OFF')
	if off then say('OFF: %s', off) end
	if map.on then n = 0 for _, i in pairs(map.slots) do if i ~= -1 then n = n + 1 end end say('map: %d fixed objects, %d here now%s', map.n or 0, n, map.bad > 0 and ', ' .. map.bad .. ' refused by SA-MP (see the log)' or '') end
	for i = 1, math.min(#wrong, 6) do say('%d: %s', wrong[i], bad[wrong[i]]) end
	if #wrong > 6 then say('and %d more, see moonloader\\MegaLife_Models.log', #wrong - 6) end
	for part, k in pairs(broken) do say('%d errors in %s, see moonloader\\MegaLife_Models.log', k, part) end
end

function main()
	if not isSampLoaded() then return end
	for _ = 1, 40 do                                   -- 20 s: it can still be starting
		if isSampfuncsLoaded() then break end
		wait(500)
	end
	if not isSampfuncsLoaded() then return noSampfuncs() end
	while not isSampAvailable() do wait(100) end
	log('---- start ---- version %s, %s', SCRIPT, getGameDirectory())
	sampRegisterChatCommand('mlclient', showState)
	try('pictures', patchSprites)
	if not supported() then
		off = 'another gta_sa.exe (GTA SA 1.0 US needed)'
		log('OFF: %s', off)
		while true do                                    -- no hello, so the server sends nothing; only the reason
			wait(1000)
			if hello and os.clock() - helloAt > 5 then hello, reported = false, nil end
			if helloAt > 0 and not hello then report() end
		end
	end
	try('GTA skins', gtaSkinsBack)
	local retryAt = 0
	pcall(function()                                    -- MegaLine.asi (white line around a player, ALT): it lives exactly as long as the cursor of SA-MP
		ffi.cdef [[ void *GetModuleHandleA(const char *n); void *GetProcAddress(void *m, const char *n); ]]
		local m = ffi.C.GetModuleHandleA('MegaLine.asi'); if m == nil then return end
		local p = ffi.C.GetProcAddress(m, 'MegaLine_Cursor'); if p == nil then return end
		p = ffi.cast('int *', p); log('MegaLine: linked')
		lua_thread.create(function() while true do wait(60) p[0] = sampIsCursorActive() and 1 or 0 end end)
	end)
	while true do
		wait(0)
		-- Up to version 12 the hello was sent once: when that one message was lost, the player had GTA models until the next connection.
		-- Now it is sent again until the list is here (the server answers the first one only): 10 times every 3 s, then every 15 s, 40 in all.
		if hello and os.clock() - helloAt > 0.5 then hello, nextHello, reported = false, os.clock(), nil end
		if nextHello and gotList then nextHello = nil log('list of the server received (hello %d)', hellos) end
		if nextHello and os.clock() >= nextHello then
			hellos = hellos + 1
			nextHello = hellos < 40 and os.clock() + (hellos < 10 and 3 or 15) or nil
			sayHello()
			if hellos == 1 then log('hello sent') elseif hellos == 4 then log('NO answer of the server yet, asking again') elseif not nextHello then log('NO answer of the server after %d times', hellos) end
		end
		if toLoad then
			toLoad = false
			if not shown then try('/dl', patchLabel) end                                                           -- the game code is only changed on a server with custom models
			if not bases then try('siren', patchSiren) end
			local ids = {}
			for id, m in pairs(list) do
				ids[#ids + 1] = id
				if not models[id] and not (haveFile(m.file .. '.dff') and haveFile((m.kind == OBJ and m.file:match('^(oi%a)_') or m.file) .. '.txd')) then fail(id, 'no files for %s', m.file) end
			end
			table.sort(ids)
			for _, id in ipairs(ids) do if list[id].kind ~= SKIN and list[id].kind ~= WEAPON then try('loading', modelOf, id) wait(0) wait(0) end end             -- skins: when somebody wears one
			retryAt = os.clock() + 2
		end
		if gotList then
			for pid, id in pairs(skins) do
				if id ~= 0 and not list[id] then skins[pid] = nil elseif try('skins', setSkin, pid, id) and skins[pid] == id then skins[pid] = nil end
			end
			if weaponsOk() then
				for pid, id in pairs(weapons) do try('weapons', setWeapon, pid, id) end
				for pid, n in pairs(weaponsOff) do
					try('weapons', setWeapon, pid, 0)
					weaponsOff[pid] = n > 1 and n - 1 or nil
				end
			end
			if os.clock() > retryAt then                                                                           -- what could not be loaded, and the report
				retryAt = os.clock() + 1
				for id, t in pairs(tried) do if not models[id] and t.at <= os.clock() then try('loading', modelOf, id) break end end
				report()
			end
		end
		try('engine', engine)
		try('map', mapProcess)
		try('photo', photo.tick)
		try('motion', motion.tick)
		try('eye', eye.tick)
		try('phone in the hand', hand.tick)
		for vid, p in pairs(pending) do
			p.tries = p.tries + 1
			local waiting = tried[p.id] and not models[p.id]                                                       -- its file is tried again: up to 82 s
			if gotList and try('vehicles', setModel, vid, p.id) or p.tries > (waiting and 6000 or 600) then if pending[vid] == p then pending[vid] = nil end end
		end
	end
end
