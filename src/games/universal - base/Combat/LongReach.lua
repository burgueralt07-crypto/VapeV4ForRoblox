run(function()
	-- Every place of Ragdoll Soccer (Ragdoll Athletics group 305006599).
	local RAGDOLL_PLACES = {
		[106931373443671] = true, -- Ragdoll Soccer (main / 4v4)
		[76989843787467] = true,  -- Ragdoll Soccer 8v8
		[134415766792804] = true, -- Ragdoll Soccer Private Servers
		[70593266696746] = true,  -- TESTING RDS
		[72650430465932] = true,  -- TESTING RDS 8v8
		[117282521899372] = true  -- TESTING RDS Private Server Pass
	}
	local RAGDOLL_UNIVERSES = {
		[10770730129] = true, -- Ragdoll Soccer
		[10776073480] = true  -- TESTING RDS
	}
	if not (RAGDOLL_PLACES[game.PlaceId] or RAGDOLL_UNIVERSES[game.GameId]) then
		return
	end

	local LongReach
	local Range

	local run_service = game:GetService('RunService')
	local players_service = game:GetService('Players')

	local rules = nil
	local original_close = nil
	local overridden = false
	local bound = false
	local last_possessor = nil
	local own_release_at = nil
	-- After we pass or shoot, Pickup.KickLock (0.25s) ends while the ball can
	-- still be inside the slider range. Without this guard the module would
	-- snatch our own pass back. Ignore the ball until it leaves range or the
	-- guard expires.
	local OWN_RELEASE_GUARD = 1.0

	local function resolve_rules()
		if rules then
			return true
		end
		local ok, result = pcall(function()
			local replicated = game:GetService('ReplicatedStorage')
			local shared = replicated:FindFirstChild('Shared')
			local game_folder = shared and shared:FindFirstChild('Game')
			local dribble = game_folder and game_folder:FindFirstChild('Dribble')
			local rules_module = dribble and dribble:FindFirstChild('Rules')
			if rules_module then
				return require(rules_module)
			end
		end)
		if ok and type(result) == 'table' and type(result.Pickup) == 'table' and type(result.ClosePass) == 'table' then
			rules = result
			return true
		end
		return false
	end

	-- The game flips Pickup.BodyReach between 1.9 (newer ball) and 1.7
	-- (ClassicBall attribute). Always restore with the live default.
	local function default_body_reach()
		if not rules then
			return 1.9
		end
		local classic = rules.classic and rules.classic()
		local source = classic and rules.CLASSIC or rules.NEWER
		local value = source and source.Pickup and source.Pickup.BodyReach
		if type(value) == 'number' then
			return value
		end
		return 1.9
	end

	local function restore()
		if rules and overridden then
			rules.Pickup.BodyReach = default_body_reach()
			if type(original_close) == 'number' then
				rules.ClosePass.BodyReach = original_close
			end
		end
		overridden = false
	end

	local function apply(reach)
		if not rules then
			return
		end
		if not overridden then
			original_close = rules.ClosePass.BodyReach
		end
		-- Mirror both values so Contacts.closePass() cannot shrink the reach
		-- back toward ClosePass.BodyReach (1.2) while a close pass is fading.
		rules.Pickup.BodyReach = reach
		rules.ClosePass.BodyReach = reach
		overridden = true
	end

	-- Returns the reach to write this frame, or nil to keep/restore defaults.
	local function wanted_reach()
		if not (LongReach and LongReach.Enabled) or not Range then
			return nil
		end
		if not resolve_rules() then
			return nil
		end
		local reach = tonumber(Range.Value) or 0
		local base = default_body_reach()
		if reach <= base + 0.05 then
			return nil
		end
		local local_player = players_service.LocalPlayer
		local character = local_player and local_player.Character
		local root = character and character:FindFirstChild('Root')
		if not root then
			return nil
		end
		local body_state = character:GetAttribute('BodyState')
		if body_state ~= nil and body_state ~= 'Animated' then
			return nil
		end
		local controller = character:FindFirstChildOfClass('ControllerManager')
		local active = controller and controller.ActiveController
		if not active or active.Name == 'BodyIdleController' then
			return nil
		end
		local ball = workspace:FindFirstChild('Ball')
		if not ball then
			return nil
		end
		local possessor = ball:GetAttribute('Possessor')
		if type(possessor) ~= 'number' or possessor ~= 0 then
			return nil
		end
		local offset = root.Position - ball.Position
		local distance = Vector3.new(offset.X, 0, offset.Z).Magnitude
		-- Below the native reach the game already claims the ball on its own.
		if distance <= base or distance > reach then
			return nil
		end
		if own_release_at then
			if distance > reach or (os.clock() - own_release_at) >= OWN_RELEASE_GUARD then
				own_release_at = nil
			else
				return nil
			end
		end
		return reach
	end

	local function step()
		local local_player = players_service.LocalPlayer
		local character = local_player and local_player.Character
		local ball = workspace:FindFirstChild('Ball')
		local possessor = ball and ball:GetAttribute('Possessor')
		if type(possessor) ~= 'number' then
			possessor = nil
		end
		local my_id = character and character:GetAttribute('DribbleId')
		if possessor ~= nil and type(my_id) == 'number' then
			if possessor == my_id then
				own_release_at = nil
			elseif last_possessor == my_id and possessor == 0 then
				own_release_at = os.clock()
			end
		end
		last_possessor = possessor
		local reach = wanted_reach()
		if reach then
			apply(reach)
		else
			restore()
		end
	end

	local function bind()
		if bound then
			return
		end
		bound = true
		-- Runs before DribbleClient's DribbleControl (Input + 2) and BallView
		-- (Input + 3), so the pickup attempt of this frame sees the reach.
		run_service:BindToRenderStep('VapeLongReach', Enum.RenderPriority.Input.Value, step)
	end

	local function unbind()
		if not bound then
			return
		end
		bound = false
		pcall(function()
			run_service:UnbindFromRenderStep('VapeLongReach')
		end)
	end

	LongReach = vape.Categories.Combat:CreateModule({
		Name = 'Long Reach',
		Function = function(callback)
			if callback then
				last_possessor = nil
				own_release_at = nil
				resolve_rules()
				bind()
				step()
			else
				unbind()
				restore()
				last_possessor = nil
				own_release_at = nil
			end
		end,
		ExtraText = function()
			return Range and (tostring(Range.Value) .. ' studs') or '6 studs'
		end,
		Tooltip = 'Ragdoll Soccer: claims a free ball from further away by extending the game pickup reach'
	})
	Range = LongReach:CreateSlider({
		Name = 'Alcance',
		Min = 2,
		Max = 12,
		Default = 6,
		Decimal = 10,
		Suffix = 'studs',
		Tooltip = 'Maximum distance (studs) to grab a free ball; the game pulls it toward you in up to two touches'
	})
end)
