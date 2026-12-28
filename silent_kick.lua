--[[
	Ragdoll Soccer - Silent Kick loader
	https://github.com/burgueralt07-crypto/VapeV4ForRoblox

	Usage:
		loadstring(game:HttpGet("https://raw.githubusercontent.com/burgueralt07-crypto/VapeV4ForRoblox/main/silent_kick.lua", true))()

	Loads Vape V4 if needed, then registers and enables the Silent Kick module
	on every Ragdoll Soccer place (Ragdoll Athletics group 305006599).
]]

local RAGDOLL_PLACES = {
	[106931373443671] = 'Ragdoll Soccer',
	[76989843787467] = 'Ragdoll Soccer 8v8',
	[134415766792804] = 'Ragdoll Soccer Private Servers',
	[70593266696746] = 'TESTING RDS',
	[72650430465932] = 'TESTING RDS 8v8',
	[117282521899372] = 'TESTING RDS Private Server Pass'
}
local RAGDOLL_UNIVERSES = {
	[10770730129] = 'Ragdoll Soccer',
	[10776073480] = 'TESTING RDS'
}

local REPO_RAW = 'https://raw.githubusercontent.com/burgueralt07-crypto/VapeV4ForRoblox/main/'
local VAPE_URL = REPO_RAW .. 'NewMainScript.lua'
local MODULE_URL = REPO_RAW .. 'src/games/universal%20-%20base/Combat/SilentKick.lua'

local function notify(message)
	local vape = shared.vape
	if vape and type(vape.CreateNotification) == 'function' then
		pcall(vape.CreateNotification, vape, 'Silent Kick', message, 5)
	end
	print('[Silent Kick] ' .. tostring(message))
end

local place_name = RAGDOLL_PLACES[game.PlaceId] or RAGDOLL_UNIVERSES[game.GameId]
if not place_name then
	notify('Unsupported place (' .. tostring(game.PlaceId) .. ')')
	return
end

if not (shared.vape and shared.vape.Modules) then
	local ok, err = pcall(function()
		loadstring(game:HttpGet(VAPE_URL, true))()
	end)
	if not ok then
		notify('Failed to load Vape: ' .. tostring(err))
		return
	end
end

for _ = 1, 100 do
	local vape = shared.vape
	if vape and vape.Modules and vape.Categories then
		break
	end
	task.wait(0.05)
end

local vape = shared.vape
if not (vape and vape.Modules and vape.Categories) then
	notify('Vape did not finish loading')
	return
end

local module = vape.Modules['Silent Kick']
if not module then
	local ok, err = pcall(function()
		local source = game:HttpGet(MODULE_URL, true)
		if type(source) ~= 'string' or #source < 100 then
			error('module download failed')
		end
		local shim = table.concat({
			'local vape = shared.vape',
			"local replicatedStorage = game:GetService('ReplicatedStorage')",
			"local runService = game:GetService('RunService')",
			"local playersService = game:GetService('Players')",
			'local run = function(func) func() end',
			''
		}, '\n')
		local chunk, compileErr = loadstring(shim .. source, 'SilentKick')
		if not chunk then
			error(compileErr or 'compile failed')
		end
		chunk()
	end)
	if not ok then
		notify('Failed to load module: ' .. tostring(err))
		return
	end
	module = vape.Modules['Silent Kick']
end

if not module then
	notify('Module not found after load')
	return
end

if not module.Enabled then
	local ok, err = pcall(module.Toggle, module)
	if not ok then
		notify('Failed to enable: ' .. tostring(err))
		return
	end
end

notify('Loaded on ' .. place_name .. (module.Enabled and ' (enabled)' or ''))
