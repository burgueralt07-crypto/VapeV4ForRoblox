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

	local AutoDive
	local ShowDebug
	local UseJump
	local MinSpeed
	local LeadMs

	local run_service = game:GetService('RunService')
	local players_service = game:GetService('Players')

	-- Same fixed step as BallSim.STEP (120 Hz), so the prediction matches the
	-- game's own flight simulation while the ball is still inside the horizon.
	local STEP = 1 / 120
	local MAX_LOOKAHEAD = 2.0
	local MAX_STEPS = math.floor(MAX_LOOKAHEAD / STEP + 0.5)
	local REARM_DELAY = 0.45
	-- When the keeper stands on/behind the goal line the intercept plane stays
	-- this many studs in front of the line instead.
	local INTERCEPT_SLACK = 0.8
	local GOAL_WIDE_SLACK = 2.5
	local GOAL_HIGH_SLACK = 2.0
	local MIN_TOWARD_SPEED = 1.5

	-- Dive kind thresholds at the intercept point: height above the resting ball
	-- height, and lateral distance from the keeper along the goal mouth.
	-- Jump covers every on-target central ball above the smother height: the
	-- goal is ~13.2 studs tall, so capping Jump at 9 turned high central shots
	-- into sideways dives off the keeper's line.
	local JUMP_LATERAL = 2.4
	local JUMP_MAX_HEIGHT = 16.0
	local SMOTHER_LATERAL = 1.8
	local SMOTHER_MAX_HEIGHT = 1.6
	local LOW_MAX_HEIGHT = 2.4
	local HIGH_MIN_HEIGHT = 5.5

	-- Seconds between the dive input and the hands reaching full stretch
	-- (KeeperDives track `touch`). Fallback values match the current tracks:
	-- High 0.898, Mid 0.672, Low 0.433, Smother 0.43, Block 0.2.
	local FALLBACK_LEAD = {
		Jump = 0.2,
		High = 0.78,
		Mid = 0.58,
		Low = 0.43,
		Smother = 0.2
	}
	local FALLBACK_STICK_Y = {
		Jump = 3,
		High = 0.7,
		Mid = 0,
		Low = -0.7,
		Smother = -3
	}

	local deps = nil
	local lead_by_kind = nil
	local stick_y = nil
	local render_conn = nil
	local next_resolve_at = 0
	local last_attempt = -math.huge
	local last_kind = nil
	local last_debug_sig = nil
	local warned = false

	local function resolve_deps()
		local ok, result = pcall(function()
			local replicated = game:GetService('ReplicatedStorage')
			local shared = replicated:FindFirstChild('Shared')
			local game_shared = shared and shared:FindFirstChild('Game')
			local player = players_service.LocalPlayer
			local player_scripts = player and player:FindFirstChild('PlayerScripts')
			local client = player_scripts and player_scripts:FindFirstChild('Client')
			local game_client = client and client:FindFirstChild('Game')
			if not (game_shared and game_client) then
				return nil
			end
			local keeper_rules_mod = game_shared:FindFirstChild('KeeperRules')
			local goal_line_mod = game_shared:FindFirstChild('GoalLine')
			local keeper_dives_mod = game_shared:FindFirstChild('KeeperDives')
			local ball_sim_mod = game_shared:FindFirstChild('BallSim')
			local world_mod = ball_sim_mod and ball_sim_mod:FindFirstChild('World')
			local mannequin_mod = game_client:FindFirstChild('MannequinClient')
			local ball_view_mod = game_client:FindFirstChild('BallView')
			if not (keeper_rules_mod and goal_line_mod and keeper_dives_mod and ball_sim_mod and world_mod and mannequin_mod and ball_view_mod) then
				return nil
			end
			local keeper_rules = require(keeper_rules_mod)
			local goal_line = require(goal_line_mod)
			local keeper_dives = require(keeper_dives_mod)
			local ball_sim = require(ball_sim_mod)
			local world = require(world_mod)
			local mannequin = require(mannequin_mod)
			local ball_view = require(ball_view_mod)
			if type(keeper_rules) ~= 'table' or type(goal_line) ~= 'table' or type(ball_sim) ~= 'table' or type(world) ~= 'table' or type(mannequin) ~= 'table' or type(ball_view) ~= 'table' then
				return nil
			end
			return {
				keeper_rules = keeper_rules,
				goal_line = goal_line,
				keeper_dives = keeper_dives,
				ball_sim = ball_sim,
				world = world,
				mannequin = mannequin,
				ball_view = ball_view
			}
		end)
		if ok and type(result) == 'table' then
			deps = result
		end
		return deps
	end

	local function prepare_tables(kd)
		lead_by_kind = {}
		for kind, fallback in pairs(FALLBACK_LEAD) do
			lead_by_kind[kind] = fallback
		end
		stick_y = {}
		for kind, fallback in pairs(FALLBACK_STICK_Y) do
			stick_y[kind] = fallback
		end
		if type(kd) ~= 'table' then
			return
		end
		if type(kd.track) == 'function' then
			for kind, track_name in pairs({ High = 'High', Mid = 'Mid', Low = 'Low', Smother = 'Smother' }) do
				local ok, track = pcall(kd.track, track_name)
				if ok and type(track) == 'table' and type(track.touch) == 'number' then
					lead_by_kind[kind] = track.touch
				end
			end
			local ok, block = pcall(kd.track, 'Block')
			if ok and type(block) == 'table' and type(block.touch) == 'number' then
				-- Jump starts on the track's touch beat (Block apex is ~0.22s);
				-- any extra padded lead makes the jump visibly early on lobs.
				lead_by_kind.Jump = block.touch
			end
		end
		-- Stick angles are read from KeeperDives.fromStick thresholds: the stick
		-- vector is (side, Y) so the angle is atan2(Y, 1).
		local tuning = type(kd.Tuning) == 'table' and kd.Tuning or {}
		local jump_above = type(tuning.JumpAbove) == 'number' and tuning.JumpAbove or 62
		local high_above = type(tuning.HighAbove) == 'number' and tuning.HighAbove or 22
		local low_below = type(tuning.LowBelow) == 'number' and tuning.LowBelow or 22
		local smother_below = type(tuning.SmotherBelow) == 'number' and tuning.SmotherBelow or 62
		local function y_for(deg)
			return math.tan(math.rad(deg))
		end
		stick_y.Jump = y_for(math.clamp(jump_above + 6, 8, 84))
		stick_y.High = y_for((high_above + jump_above) * 0.5)
		stick_y.Mid = 0
		stick_y.Low = -y_for((low_below + smother_below) * 0.5)
		stick_y.Smother = -y_for(math.clamp(smother_below + 6, 8, 84))
	end

	-- Distance from the goal line toward the field (positive in the field, 0 on
	-- the line, negative inside the net), signed by which goal it is.
	local function front_of(x, goal)
		return (goal.lineX - x) * goal.side
	end

	local function predict_crossing(d, goal, keeper_pos, ball_pos, ball_vel, spin, rolling, params, world)
		local keeper_front = front_of(keeper_pos.X, goal)
		local plane = keeper_front > INTERCEPT_SLACK and keeper_front or INTERCEPT_SLACK
		local safe_world = {
			groundY = world.groundY,
			frames = {},
			bodies = {}
		}
		local state = {
			t = 0,
			pos = ball_pos,
			vel = ball_vel,
			spin = spin,
			rolling = rolling,
			n = 0
		}
		local prev_front = front_of(ball_pos.X, goal)
		if prev_front <= plane then
			return {
				t = 0,
				pos = ball_pos,
				vel = ball_vel
			}
		end
		local prev_pos = ball_pos
		local flight = d.world.FLIGHT
		local ball_sim = d.ball_sim
		for i = 1, MAX_STEPS do
			local next_state = ball_sim.step(flight, state, STEP, params, safe_world, false, STEP, nil)
			local next_front = front_of(next_state.pos.X, goal)
			if next_front <= plane then
				local denom = prev_front - next_front
				local alpha = 0
				if denom > 1e-6 then
					alpha = math.clamp((prev_front - plane) / denom, 0, 1)
				end
				return {
					t = (i - 1) * STEP + STEP * alpha,
					pos = prev_pos:Lerp(next_state.pos, alpha),
					vel = next_state.vel
				}
			end
			state = next_state
			prev_front = next_front
			prev_pos = state.pos
			if next_front <= 0 then
				break
			end
		end
		return nil
	end

	local function choose_kind(h, adz)
		if adz <= SMOTHER_LATERAL and h <= SMOTHER_MAX_HEIGHT then
			return 'Smother'
		end
		if (UseJump == nil or UseJump.Enabled) and adz <= JUMP_LATERAL and h > SMOTHER_MAX_HEIGHT and h <= JUMP_MAX_HEIGHT then
			return 'Jump'
		end
		if h < LOW_MAX_HEIGHT then
			return 'Low'
		end
		if h < HIGH_MIN_HEIGHT then
			return 'Mid'
		end
		return 'High'
	end

	-- Keeper key dives move along the camera's flat RightVector, so turn the
	-- desired world Z direction into the stick X sign for the current camera.
	local function stick_side_for_z(dz)
		if dz == 0 then
			return 1
		end
		local camera = workspace.CurrentCamera
		local right = camera and camera.CFrame.RightVector or Vector3.new(0, 0, -1)
		local dir_z = dz >= 0 and 1 or -1
		if right.Z * dir_z >= 0 then
			return 1
		end
		return -1
	end

	local function tick()
		if not AutoDive or not AutoDive.Enabled then
			return
		end
		local player = players_service.LocalPlayer
		local char = player and player.Character
		if not char or char:GetAttribute('Role') ~= 'Goalkeeper' then
			last_debug_sig = nil
			return
		end
		local d = deps
		if not d then
			local now = os.clock()
			if now < next_resolve_at then
				return
			end
			next_resolve_at = now + 1
			d = resolve_deps()
			if not d then
				return
			end
			prepare_tables(d.keeper_dives)
		end
		local mannequin = d.mannequin
		if type(mannequin.keeperReady) ~= 'function' or not mannequin.keeperReady() then
			return
		end
		local body_state = char:GetAttribute('BodyState')
		if body_state ~= nil and body_state ~= 'Animated' then
			last_debug_sig = nil
			return
		end
		local animator = mannequin.getAnimator and mannequin.getAnimator(char)
		local body = animator and animator.body
		if body and body.active then
			last_debug_sig = nil
			return
		end
		local now = os.clock()
		if now - last_attempt < REARM_DELAY then
			return
		end
		local keeper_rules = d.keeper_rules
		local own_side = type(keeper_rules.ownSide) == 'function' and keeper_rules.ownSide(char:GetAttribute('Team'))
		if not own_side then
			return
		end
		local root = char:FindFirstChild('Root')
		if not (root and root:IsA('BasePart')) then
			return
		end
		local ball_view = d.ball_view
		local source = type(ball_view.getSource) == 'function' and ball_view.getSource()
		if source == 'held' or source == 'local' or source == 'remote' or source == 'hold' then
			last_debug_sig = nil
			return
		end
		local ball_pos, ball_vel = ball_view.freeState()
		local sim_state = nil
		if type(ball_view.freeSim) == 'function' then
			local state = ball_view.freeSim()
			if type(state) == 'table' then
				sim_state = state
			end
		end
		-- Predict from the simulation sample rather than the rendered ball: the
		-- rendered position carries the visual blend offset, while sim_state is
		-- the exact snapshot BallSim.step continues from. Both are on BallView's
		-- shifted timeline, which is also the timeline the animation runs on;
		-- do NOT subtract the shift or the trigger fires early by the whole lag.
		if sim_state and typeof(sim_state.pos) == 'Vector3' and typeof(sim_state.vel) == 'Vector3' then
			ball_pos = sim_state.pos
			ball_vel = sim_state.vel
		end
		if typeof(ball_pos) ~= 'Vector3' or typeof(ball_vel) ~= 'Vector3' then
			return
		end
		local speed = ball_vel.Magnitude
		local min_speed = (MinSpeed and tonumber(MinSpeed.Value)) or 18
		if speed < min_speed or speed < 4 then
			last_debug_sig = nil
			return
		end
		if ball_vel.X * own_side < MIN_TOWARD_SPEED then
			return
		end
		local goal_line = d.goal_line
		local goals = type(goal_line.goals) == 'function' and goal_line.goals()
		if not goals then
			return
		end
		local goal = nil
		for _, g in goals do
			if g.side == own_side then
				goal = g
				break
			end
		end
		if not goal then
			return
		end
		local keeper_pos = root.Position
		local ball_front = front_of(ball_pos.X, goal)
		if ball_front <= 0.1 then
			last_debug_sig = nil
			return
		end
		local keeper_front = front_of(keeper_pos.X, goal)
		local plane = keeper_front > INTERCEPT_SLACK and keeper_front or INTERCEPT_SLACK
		if ball_front < plane - 0.6 then
			last_debug_sig = nil
			return
		end
		local world = d.world
		local world_state = world.get()
		local params = world.params()
		local spin
		if sim_state and typeof(sim_state.spin) == 'Vector3' then
			spin = sim_state.spin
		else
			spin = Vector3.new(0, 1, 0):Cross(Vector3.new(ball_vel.X, 0, ball_vel.Z)) / params.radius
		end
		local rolling
		if sim_state then
			rolling = sim_state.rolling == true
		else
			rolling = ball_pos.Y <= world_state.groundY + 0.15 and ball_vel.Y <= 1
		end
		local crossing = predict_crossing(d, goal, keeper_pos, ball_pos, ball_vel, spin, rolling, params, world_state)
		if not crossing then
			last_debug_sig = nil
			return
		end
		local p = crossing.pos
		local h = p.Y - world_state.groundY
		local dz = p.Z - keeper_pos.Z
		local adz = math.abs(dz)
		if math.abs(p.Z - goal.z) > goal.halfWidth + GOAL_WIDE_SLACK then
			last_debug_sig = nil
			return
		end
		if h > goal.height + GOAL_HIGH_SLACK then
			last_debug_sig = nil
			return
		end
		local kind = choose_kind(h, adz)
		local side = 1
		if kind ~= 'Jump' and kind ~= 'Smother' then
			side = stick_side_for_z(dz)
		end
		local offset = (LeadMs and tonumber(LeadMs.Value) or 0) / 1000
		local lead = (lead_by_kind and lead_by_kind[kind] or FALLBACK_LEAD[kind]) + offset
		local debug_on = ShowDebug ~= nil and ShowDebug.Enabled
		if crossing.t > lead then
			if debug_on then
				local sig = string.format('wait|%s|%d', kind, side)
				if sig ~= last_debug_sig then
					last_debug_sig = sig
					print(string.format('[AutoDive] wait %s side=%+d t=%.2f lead=%.2f h=%.1f dz=%.1f speed=%.0f', kind, side, crossing.t, lead, h, dz, speed))
				end
			end
			return
		end
		last_attempt = now
		local fired = false
		local fired_kind = kind
		if kind == 'Jump' then
			if type(mannequin.keeperJump) == 'function' then
				fired = mannequin.keeperJump() == true
			end
		elseif type(mannequin.keeperDiveTo) == 'function' then
			local stick = Vector2.new(side, stick_y ~= nil and stick_y[kind] or FALLBACK_STICK_Y[kind])
			local result = mannequin.keeperDiveTo(stick, false)
			if result ~= nil then
				fired = true
				fired_kind = result
			end
		end
		if fired then
			last_kind = fired_kind
		end
		if debug_on then
			last_debug_sig = nil
			print(string.format('[AutoDive] %s %s side=%+d t=%.2f lead=%.2f h=%.1f dz=%.1f speed=%.0f', fired and 'FIRE' or 'MISS', kind, side, crossing.t, lead, h, dz, speed))
		end
	end

	AutoDive = vape.Categories.Combat:CreateModule({
		Name = 'Auto Dive',
		Function = function(callback)
			if callback then
				next_resolve_at = 0
				if not deps then
					local d = resolve_deps()
					if d then
						prepare_tables(d.keeper_dives)
					end
				end
				if not render_conn then
					render_conn = run_service.RenderStepped:Connect(function()
						local ok, err = pcall(tick)
						if not ok and not warned then
							warned = true
							warn('[AutoDive] ' .. tostring(err))
						end
					end)
				end
			else
				if render_conn then
					render_conn:Disconnect()
					render_conn = nil
				end
				last_debug_sig = nil
				last_attempt = -math.huge
			end
		end,
		ExtraText = function()
			return last_kind or ''
		end,
		Tooltip = 'Ragdoll Soccer: predicts the ball flight with the game simulation and presses the goalkeeper dive/jump when a shot is about to reach you'
	})
	ShowDebug = AutoDive:CreateToggle({
		Name = 'Debug',
		Default = false,
		Tooltip = 'Prints predicted dive decisions (wait/fire/miss) to the console'
	})
	UseJump = AutoDive:CreateToggle({
		Name = 'Jump high balls',
		Default = true,
		Tooltip = 'Uses the keeper jump (block) when a high ball comes close to the body instead of a side dive'
	})
	MinSpeed = AutoDive:CreateSlider({
		Name = 'Min Speed',
		Min = 0,
		Max = 100,
		Default = 18,
		Decimal = 1,
		Suffix = 'studs/s',
		Tooltip = 'Ignores balls slower than this'
	})
	LeadMs = AutoDive:CreateSlider({
		Name = 'Lead',
		Min = -200,
		Max = 300,
		Default = 0,
		Decimal = 1,
		Suffix = 'ms',
		Tooltip = 'Offset added to the dive timing: positive dives earlier, negative dives later'
	})
end)
