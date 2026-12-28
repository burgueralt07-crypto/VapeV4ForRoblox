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

	local AutoSteal
	local Range

	local run_service = game:GetService('RunService')
	local players_service = game:GetService('Players')
	local collection_service = game:GetService('CollectionService')

	-- Tuning verified live on the practice server (Ragdoll Soccer main place).
	local POKE_COOLDOWN = 2      -- native PokeReadyAt cooldown (seconds)
	local BOOST_WINDOW = 0.35    -- how long HitScale stays expanded after firing
	local SPEED_CAP_WINDOW = 0.75 -- keeps knock speed clamped through local retries/contact
	local BOOST_LEAD = 4.0       -- HitScale = gap - BOOST_LEAD (studs) for the live reach
	local MAX_RANGE = 16         -- server refuses knocks past ~17 studs ("Refused: body too far")
	local BASE_HIT_SCALE = 0.9   -- fallback when Rules.Body.HitScale is not readable
	local KNOCK_SPEED_CAP = 26   -- fallback for Rules.Poke.MaxSpeed; stops sprint-carried balls launching at 90
	local BASE_REPORT_MAX = 90   -- fallback when Rules.Report.MaxSpeed is not readable
	local STEP_NAME = 'VapeAutoSteal'

	local deps = nil
	local saved_hit_scale = nil
	local saved_knock_max = nil
	local hit_scale_active = false
	local speed_cap_active = false
	local boost_until = 0
	local speed_cap_until = 0
	local next_ready_at = 0
	local poke_seq = 990000
	local bound = false

	local function flat(v)
		return Vector3.new(v.X, 0, v.Z)
	end

	local function resolve_deps()
		if deps then
			return deps
		end
		local ok, result = pcall(function()
			local lp = players_service.LocalPlayer
			if not lp then
				return nil
			end
			local replicated = game:GetService('ReplicatedStorage')
			local shared = replicated:FindFirstChild('Shared')
			local game_folder = shared and shared:FindFirstChild('Game')
			local dribble = game_folder and game_folder:FindFirstChild('Dribble')
			local rules_module = dribble and dribble:FindFirstChild('Rules')
			local animation = game_folder and game_folder:FindFirstChild('MannequinAnimation')
			local poke_legs_module = animation and animation:FindFirstChild('PokeLegs')
			local player_scripts = lp:FindFirstChild('PlayerScripts')
			local client = player_scripts and player_scripts:FindFirstChild('Client')
			local game_client = client and client:FindFirstChild('Game')
			local ball_view_module = game_client and game_client:FindFirstChild('BallView')
			local mannequin_module = game_client and game_client:FindFirstChild('MannequinClient')
			local net = shared and shared:FindFirstChild('Net')
			local poke_remote = net and net:FindFirstChild('RE/MannequinPoke')
			if not (rules_module and poke_legs_module and ball_view_module and mannequin_module and poke_remote) then
				return nil
			end
			local rules = require(rules_module)
			if type(rules) ~= 'table' or type(rules.Body) ~= 'table' or type(rules.Poke) ~= 'table' then
				return nil
			end
			return {
				rules = rules,
				poke_legs = require(poke_legs_module),
				ball_view = require(ball_view_module),
				mannequin = require(mannequin_module),
				poke_remote = poke_remote
			}
		end)
		if ok and type(result) == 'table' then
			deps = result
		end
		return deps
	end

	local function restore_hit_scale()
		if hit_scale_active and deps and type(saved_hit_scale) == 'number' then
			local body = deps.rules.Body
			if type(body) == 'table' then
				body.HitScale = saved_hit_scale
			end
		end
		hit_scale_active = false
	end

	local function restore_speed_cap()
		if speed_cap_active and deps and type(saved_knock_max) == 'number' then
			local report = deps.rules.Report
			if type(report) == 'table' then
				report.MaxSpeed = saved_knock_max
			end
		end
		speed_cap_active = false
	end

	local function restore_boost()
		restore_hit_scale()
		restore_speed_cap()
	end

	local function apply_boost(scale)
		if not deps or type(scale) ~= 'number' then
			return
		end
		local rules = deps.rules
		local body = rules.Body
		if type(body) ~= 'table' then
			return
		end
		restore_boost()
		saved_hit_scale = type(body.HitScale) == 'number' and body.HitScale or BASE_HIT_SCALE
		local report = rules.Report
		saved_knock_max = nil
		if type(report) == 'table' then
			saved_knock_max = type(report.MaxSpeed) == 'number' and report.MaxSpeed or BASE_REPORT_MAX
		end
		body.HitScale = math.max(saved_hit_scale, scale)
		local now = os.clock()
		hit_scale_active = true
		boost_until = now + BOOST_WINDOW
		if type(report) == 'table' and type(saved_knock_max) == 'number' then
			-- tryKnock clamps the outgoing DribbleKnock speed to Rules.Report.MaxSpeed.
			-- Without this a sprint-carried ball keeps its own 35-40+ velocity and can
			-- leave at the 90 studs/s server cap; cap it to the native Poke.MaxSpeed.
			local native_cap = type(rules.Poke) == 'table' and type(rules.Poke.MaxSpeed) == 'number'
				and rules.Poke.MaxSpeed or KNOCK_SPEED_CAP
			report.MaxSpeed = math.min(saved_knock_max, math.max(native_cap, 6))
			speed_cap_active = true
			speed_cap_until = now + SPEED_CAP_WINDOW
		end
	end

	local function character_by_id(id)
		for _, model in collection_service:GetTagged('MannequinCharacter') do
			if model:IsA('Model') and model:GetAttribute('DribbleId') == id then
				return model
			end
		end
		return nil
	end

	local function aim_point(ball)
		local d = deps
		local at = ball.Position
		local p0, v0 = d.ball_view.freeState()
		if p0 then
			at = p0 + flat(v0) * d.poke_legs.CONTACT
		end
		return at
	end

	local function fire_poke(root, anim, ball, holder_id)
		local d = deps
		local rules = d.rules
		local poke_legs = d.poke_legs
		local ball_view = d.ball_view
		if type(anim.legs) ~= 'table' then
			return false
		end
		local at = aim_point(ball)
		local pos = root.Position
		local to_ball = flat(at - pos)
		if to_ball.Magnitude < 0.01 then
			return false
		end
		-- Aim relative to the character's current facing; never rotate or move the root.
		local look = flat(root.CFrame.LookVector)
		if look.Magnitude <= 0.001 then
			look = Vector3.new(0, 0, -1)
		else
			look = look.Unit
		end
		local look_cf = CFrame.lookAt(pos, pos + look)
		local offset = look_cf:PointToObjectSpace(at)
		offset = Vector3.new(offset.X, at.Y - (ball_view.groundBallY(at) - rules.BALL_RADIUS), offset.Z)
		local leg = poke_legs.pickLeg(anim, at, look_cf)
		poke_seq = poke_seq + 1
		if poke_seq > 9999999 then
			poke_seq = 1000000
		end
		local source = nil
		if type(ball_view.getSource) == 'function' then
			source = ball_view.getSource()
		end
		local locked_at = at
		anim.poke = {
			own = true,
			id = poke_seq,
			leg = leg,
			target = function(t)
				local p, v = ball_view.freeState()
				if p then
					local same_source = source == nil or (type(ball_view.getSource) == 'function' and ball_view.getSource() == source)
					if same_source and ball:GetAttribute('Possessor') == holder_id then
						locked_at = p + flat(v) * t
					end
				end
				return locked_at
			end
		}
		local base_scale = type(rules.Body.HitScale) == 'number' and rules.Body.HitScale or BASE_HIT_SCALE
		apply_boost(math.max(base_scale, to_ball.Magnitude - BOOST_LEAD))
		local ok = pcall(function()
			d.poke_remote:FireServer(leg, offset, at)
		end)
		if not ok then
			anim.poke = nil
			restore_boost()
			return false
		end
		local now = workspace:GetServerTimeNow()
		players_service.LocalPlayer:SetAttribute('PokeReadyAt', now + POKE_COOLDOWN)
		next_ready_at = now + POKE_COOLDOWN
		return true
	end

	local function step()
		if not (AutoSteal and AutoSteal.Enabled) then
			return
		end
		local clock_now = os.clock()
		if hit_scale_active and clock_now >= boost_until then
			restore_hit_scale()
		end
		if speed_cap_active and clock_now >= speed_cap_until then
			restore_speed_cap()
		end
		local d = resolve_deps()
		if not d then
			return
		end
		local local_player = players_service.LocalPlayer
		local character = local_player and local_player.Character
		local root = character and character:FindFirstChild('Root')
		local ball = workspace:FindFirstChild('Ball')
		if not (character and root and ball) then
			return
		end
		local body_state = character:GetAttribute('BodyState')
		if body_state ~= nil and body_state ~= 'Animated' then
			return
		end
		local controller = character:FindFirstChildOfClass('ControllerManager')
		local ground = controller and controller:FindFirstChild('GroundController')
		if not (controller and ground and controller.ActiveController == ground) then
			return
		end
		local my_id = character:GetAttribute('DribbleId')
		local possessor = ball:GetAttribute('Possessor')
		local holder = nil
		if type(my_id) == 'number' and type(possessor) == 'number' and possessor ~= 0 and possessor ~= my_id then
			local candidate = character_by_id(possessor)
			if candidate then
				local my_team = character:GetAttribute('Team')
				local holder_team = candidate:GetAttribute('Team')
				if my_team == nil or holder_team ~= my_team then
					local holder_root = candidate:FindFirstChild('Root')
					if holder_root and holder_root:IsA('BasePart') then
						-- Same early-out as the game's tryKnock: ball far from its possessor is ignored.
						if flat(ball.Position - holder_root.Position).Magnitude <= 7 then
							holder = candidate
						end
					end
				end
			end
		end
		if not holder then
			return
		end
		local anim = d.mannequin.getAnimator(character)
		if not anim then
			return
		end
		local poke_legs = d.poke_legs
		local now = workspace:GetServerTimeNow()
		local ready_attr = local_player:GetAttribute('PokeReadyAt')
		local on_cooldown = now < next_ready_at or (type(ready_attr) == 'number' and now < ready_attr)
		local anim_busy = anim.kick ~= nil or (anim.kickS ~= nil and not anim.kickS.done) or poke_legs.reaching(anim)
		if on_cooldown or anim_busy then
			return
		end
		local reach_limit = math.min(Range and (tonumber(Range.Value) or 0) or MAX_RANGE, MAX_RANGE)
		local at = aim_point(ball)
		local to_ball = flat(at - root.Position)
		local gap = to_ball.Magnitude
		if gap > reach_limit then
			return
		end
		-- Mirror the native poke's facing/height gates so a shot behind the back
		-- does not burn the cooldown on a miss.
		if gap > 0.5 then
			local look = flat(root.CFrame.LookVector)
			if look.Magnitude > 0.001 then
				local max_turn = type(poke_legs.MAX_TURN) == 'number' and poke_legs.MAX_TURN or 1.7453292519943295
				if look.Unit:Dot(to_ball.Unit) < math.cos(max_turn) then
					return
				end
			end
		end
		local max_height = type(poke_legs.MAX_HEIGHT) == 'number' and poke_legs.MAX_HEIGHT or 2.4
		if at.Y - (d.ball_view.groundBallY(at) - d.rules.BALL_RADIUS) > max_height then
			return
		end
		fire_poke(root, anim, ball, possessor)
	end

	local function bind()
		if bound then
			return
		end
		bound = true
		run_service:BindToRenderStep(STEP_NAME, Enum.RenderPriority.Input.Value, step)
	end

	local function unbind()
		if not bound then
			return
		end
		bound = false
		pcall(function()
			run_service:UnbindFromRenderStep(STEP_NAME)
		end)
	end

	AutoSteal = vape.Categories.Combat:CreateModule({
		Name = 'Auto Steal',
		Function = function(callback)
			if callback then
				resolve_deps()
				next_ready_at = 0
				bind()
			else
				unbind()
				restore_boost()
			end
		end,
		ExtraText = function()
			return Range and (tostring(Range.Value) .. ' studs') or '16 studs'
		end,
		Tooltip = 'Ragdoll Soccer: auto-fires the poke when an opponent-held ball enters range, expanding the limb hitbox for the reach and keeping the knock speed at the native cap (no movement, no tackle)'
	})
	Range = AutoSteal:CreateSlider({
		Name = 'Alcance',
		Min = 8,
		Max = MAX_RANGE,
		Default = 16,
		Suffix = 'studs',
		Tooltip = 'Maximum distance (studs) from your character at which Auto Steal fires the poke; walk into range yourself (server refuses knocks past ~17)'
	})
end)
