script_name('MegaLife_AltTabFix')
script_author('MegaLife')
script_version('1')

-- Crash 0x0053388E after Alt+Tab / Windows key (LastRendObj 19481/19483):
-- CEntity::CreateEffects (0x533790) calls CCustomRoadsignMgr::CreateRoadsignAtomic (0x6FF2D0)
-- and uses the result without checking it. While the D3D device is lost (window minimized)
-- the atomic can't be created, the call returns NULL and GTA reads [NULL+4].
-- Fix: at 0x53388C jump to a small cave that checks for NULL and skips that roadsign
-- (same exit as the normal path: restores edi/ebx and continues the 2dfx loop at 0x533B9C).

local ffi = require 'ffi'
pcall(ffi.cdef, [[void* VirtualAlloc(void* lpAddress, size_t dwSize, unsigned long flAllocationType, unsigned long flProtect);]])

local PATCH  = 0x53388C   -- 8B D8 (mov ebx,eax)  8B 7B 04 (mov edi,[ebx+4])
local BACK   = 0x533891   -- push edi
local NEXT   = 0x533B9C   -- next 2dfx

local function rel(from, to) return (to - (from + 5)) % 0x100000000 end

local function put32(t, v)
	for i = 0, 3 do t[#t + 1] = math.floor(v / 2 ^ (8 * i)) % 256 end
end

local function install()
	-- only on GTA SA 1.0 US with the original bytes
	if readMemory(PATCH, 1, true) ~= 0x8B or readMemory(PATCH + 1, 1, true) ~= 0xD8
	or readMemory(PATCH + 2, 1, true) ~= 0x8B or readMemory(PATCH + 3, 1, true) ~= 0x7B then
		return false
	end
	local mem = ffi.C.VirtualAlloc(nil, 64, 0x3000, 0x40) -- MEM_COMMIT|MEM_RESERVE, PAGE_EXECUTE_READWRITE
	if mem == nil then return false end
	local cave = tonumber(ffi.cast('uintptr_t', mem))
	local b = {
		0x8B, 0xD8,             -- mov ebx,eax
		0x85, 0xC0,             -- test eax,eax
		0x74, 0x08,             -- jz null
		0x8B, 0x7B, 0x04,       -- mov edi,[ebx+4]
		0xE9,                   -- jmp BACK
	}
	put32(b, rel(cave + 9, BACK))
	local tail = {
		0x83, 0xC4, 0x24,       -- null: add esp,24h (9 args of the call)
		0x8B, 0x7C, 0x24, 0x1C, -- mov edi,[esp+1Ch]
		0x8B, 0x5C, 0x24, 0x20, -- mov ebx,[esp+20h]
		0xC7, 0x46, 0x2C, 0, 0, 0, 0, -- mov dword [esi+2Ch],0 (no roadsign atomic)
		0xE9,                   -- jmp NEXT
	}
	for _, v in ipairs(tail) do b[#b + 1] = v end
	put32(b, rel(cave + #b - 1, NEXT))
	local p = ffi.cast('unsigned char*', mem)
	for i, v in ipairs(b) do p[i - 1] = v end
	-- jmp cave (5 bytes, replaces mov ebx,eax / mov edi,[ebx+4])
	local j = {}
	put32(j, rel(PATCH, cave))
	for i = 1, 4 do writeMemory(PATCH + i, 1, j[i], true) end
	writeMemory(PATCH, 1, 0xE9, true)
	return true
end

function main()
	install()
	wait(-1)
end
