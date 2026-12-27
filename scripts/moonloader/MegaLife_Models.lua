script_name('MegaLife_Models')
script_author('MegaLife')
local SCRIPT = '14'
script_version(SCRIPT)

-- Custom vehicles, skins and objects with their own number (PC, SA-MP 0.3.7 R1, GTA SA 1.0 US). Does nothing on a server without it.
-- The server (components/megalife.so) says which vehicle / player is which custom model. This script adds the model to the game
-- as a new one (copy of the settings of the GTA model, own .dff / .txd) and gives it to that vehicle / player. No GTA model is replaced.
--   files : MegaModels\<file>.dff and .txd in the game folder, <file> = the name in custom_models.txt; without them the
--           files with this name inside models\gta3.img (the launcher puts the Mega Life models there)
--   log   : moonloader\MegaLife_Models.log
-- Protocol: top of component/megalife.cpp.

local ffi = require 'ffi'
if jit then jit.off(true, true) end                  -- only calls into the game: nothing to gain, less to go wrong

local MLP, VERSION = 249, 5                   -- 3: draws custom objects too (the server sends their number only from 3), 4: custom weapons (message 6), 5: tells the server what works here (report)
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
local function u8(bs) return raknetBitStreamReadInt8(bs) % 256 end
local function u16(bs) return raknetBitStreamReadInt16(bs) % 65536 end

function onReceiveRpc(id, bs)
	if off and id ~= 139 then return end
	if id == 139 then                                  -- InitGame: a new connection
		hello, helloAt, gotList, pending, skins = true, os.clock(), false, {}, {}
		hellos, nextHello = 0, nil
		weapons, weaponsOff = {}, {}
	elseif id == 164 or id == 165 then
		raknetBitStreamResetReadPointer(bs)
		pending[u16(bs)] = nil
		raknetBitStreamResetReadPointer(bs)
	elseif id == 163 or id == 138 then                 -- the player is out of sight / left
		raknetBitStreamResetReadPointer(bs)
		local pid = u16(bs)
		skins[pid], weapons[pid], weaponsOff[pid] = nil, nil, nil
		raknetBitStreamResetReadPointer(bs)
	elseif id == 44 then                               -- CreateObject: a custom number becomes our model, or its GTA base
		raknetBitStreamResetReadPointer(bs)
		u16(bs)
		local num = raknetBitStreamReadInt32(bs)
		raknetBitStreamResetReadPointer(bs)
		if num > 20000 and num <= 30000 then
			local m = list[num]
			local x = m and m.kind == OBJ and (models[num] or m.base) or 18631
			local data = tonumber(ffi.cast('uint32_t', raknetBitStreamGetDataPtr(bs)))
			if data and data ~= 0 then ffi.cast('int32_t*', data + 2)[0] = x end                     -- u16 objectid, then the model
			if x ~= models[num] then log('object %d shown as %d', num, x) end
		end
	elseif id == MLP then
		raknetBitStreamResetReadPointer(bs)
		local what = u8(bs)
		if what == 1 then
			for _ = 1, u16(bs) do
				local kind, num, base, len = u8(bs), u16(bs), u16(bs), u8(bs)
				local file = len > 0 and raknetBitStreamReadString(bs, len) or ''
				local good = kind == CAR and base >= 400 and base <= 611 or kind == SKIN and base > 0 and base <= 311 or kind == OBJ and base >= 321 and base <= 19999 or kind == WEAPON and base >= 321 and base <= 372
				if good and num > 20000 and file:match('^[%w_-]+$') then list[num] = { kind = kind, base = base, file = file } end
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
		for vid, p in pairs(pending) do
			p.tries = p.tries + 1
			local waiting = tried[p.id] and not models[p.id]                                                       -- its file is tried again: up to 82 s
			if gotList and try('vehicles', setModel, vid, p.id) or p.tries > (waiting and 6000 or 600) then if pending[vid] == p then pending[vid] = nil end end
		end
	end
end
