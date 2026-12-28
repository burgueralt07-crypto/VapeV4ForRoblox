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

	local SilentKick
	local AimMode
	local MaxPower
	local CurveOption
	local OnlyWithBall
	local ShowTarget
	local Tolerance

	local BALL_RADIUS = 0.84
	local MAX_ELEV = 1.2217304763960306
	local MIN_ELEV = -0.17453292519943295
	local GROUND_FALLBACK = 1.04
	-- Server clamps spin to Rules.Server.MaxSpin (75). 60 sits under the clamp
	-- and gives a clear banana without swinging the launch angle too far.
	local CURVE_SPIN = 60
	-- Target picker: a solved shot only counts when the simulated flight clears
	-- the goal frame capsules (posts/crossbar) and the ball crosses the goal
	-- line inside the mouth with margin. When the aimed corner has no angle
	-- (tight flank), the picker walks inward on the same side until it does.
	local FRAME_CLEARANCE = 0.15
	local CROSS_Z_MARGIN = 0.6
	local CROSS_TOP_MARGIN = 0.6
	local SHOT_SIM_TIME = 4
	-- Target the ball center one stud past the line: GoalLine scores when the
	-- trailing edge (center at line + radius) crosses, so aiming deeper keeps
	-- steep flank shots from drifting outside the mouth on the way in.
	local TARGET_X = 1.0
	-- Long-range shots barely change angle over a few studs of movement, and
	-- Flight.solve grows expensive with distance (Newton iterations simulate
	-- the whole flight). Throttle preview re-selection far from the goal so
	-- running near your own goal never re-solves every frame.
	local FAR_SELECT_DIST = 70
	local FAR_SELECT_INTERVAL = 0.15
	local FAR_SELECT_MOVE_MIN = 4
	local FAR_SELECT_MOVE_FRAC = 0.08
	local TARGET_CACHE_LIMIT = 512
	local target_cache = {}
	local target_cache_count = 0

	local cached = {}
	local pending
	local ground_top = GROUND_FALLBACK
	local hook_installed = false
	local hook_hits = 0
	local active_hook
	local old_namecall
	local render_conn
	local marker_circle
	local marker_text
	local collection

	-- The __namecall hook must stay pure: nested Instance method calls inside a
	-- hookmetamethod wrapper corrupt the pending namecall on Potassium. Everything
	-- the wrapper needs is refreshed here on the main thread instead.
	local runtime = {
		team = nil,
		has_ball = false,
		goal = nil,
		attack_side = nil,
		target = nil,
		curve_side = nil,
		preview_on_goal = false,
		preview_mid = false,
		preview_side = nil,
		preview_aim_y = nil,
		preview_absdz = 0,
		preview_at = 0,
		preview_hidden = false,
		gy = GROUND_FALLBACK + BALL_RADIUS,
		ground_top = GROUND_FALLBACK,
		params = nil,
		goals = nil,
		goals_at = 0,
		goal_key = nil,
		goal_segs = nil,
		ball_pos = nil,
		target_clearance = nil,
		select_at = -1,
		select_from = nil,
		select_sig = nil,
		server_offset = 0
	}

	local function server_now()
		return runtime.server_offset + os.clock()
	end

	local function resolve_user_input()
		if cached.user_input == nil then
			local ok, svc = pcall(function()
				return game:GetService('UserInputService')
			end)
			cached.user_input = (ok and svc) or false
		end
		return cached.user_input or nil
	end

	local function resolve_game()
		if cached.flight and cached.rules and cached.goal_line then
			return cached
		end
		local shared = replicatedStorage:FindFirstChild('Shared')
		local game_shared = shared and shared:FindFirstChild('Game')
		if not game_shared then
			return nil
		end
		local kick = game_shared:FindFirstChild('Kick')
		local flight_mod = kick and kick:FindFirstChild('Flight')
		local rules_mod = kick and kick:FindFirstChild('Rules')
		local goal_mod = game_shared:FindFirstChild('GoalLine')
		if not (flight_mod and rules_mod and goal_mod) then
			return nil
		end
		if not cached.flight then
			local ok, mod = pcall(require, flight_mod)
			if ok and type(mod) == 'table' then
				cached.flight = mod
			end
		end
		if not cached.rules then
			local ok, mod = pcall(require, rules_mod)
			if ok and type(mod) == 'table' then
				cached.rules = mod
			end
		end
		if not cached.goal_line then
			local ok, mod = pcall(require, goal_mod)
			if ok and type(mod) == 'table' then
				cached.goal_line = mod
			end
		end
		if cached.flight and cached.rules and cached.goal_line then
			return cached
		end
		return nil
	end

	local function resolve_net()
		local net = cached.net
		if not net then
			local shared = replicatedStorage:FindFirstChild('Shared')
			net = shared and shared:FindFirstChild('Net')
			if net then
				cached.net = net
			else
				return false
			end
		end
		if not cached.kick_plan then
			cached.kick_plan = net:FindFirstChild('RE/KickPlan')
		end
		if not cached.dribble_release then
			cached.dribble_release = net:FindFirstChild('RE/DribbleRelease')
		end
		if not cached.dribble_knock then
			cached.dribble_knock = net:FindFirstChild('RE/DribbleKnock')
		end
		if not cached.shotflash then
			cached.shotflash = net:FindFirstChild('RE/ShotFlashUpdate')
		end
		if not cached.kick_cancel then
			cached.kick_cancel = net:FindFirstChild('RE/KickCancel')
		end
		-- Raw C method references: calling remote.FireServer(remote, ...) sends
		-- without another __namecall, so the hook wrapper never re-enters itself
		-- after doing nested namecalls during the payload rewrite.
		if cached.kick_plan and not cached.raw_kick_plan then
			cached.raw_kick_plan = cached.kick_plan.FireServer
		end
		if cached.dribble_release and not cached.raw_dribble_release then
			cached.raw_dribble_release = cached.dribble_release.FireServer
		end
		if cached.dribble_knock and not cached.raw_dribble_knock then
			cached.raw_dribble_knock = cached.dribble_knock.FireServer
		end
		if cached.shotflash and not cached.raw_shotflash then
			cached.raw_shotflash = cached.shotflash.FireServer
		end
		if cached.kick_cancel and not cached.raw_kick_cancel then
			cached.raw_kick_cancel = cached.kick_cancel.FireServer
		end
		return true
	end

	local function resolve_ballview()
		if cached.ballview ~= nil then
			return cached.ballview or nil
		end
		local player = playersService.LocalPlayer
		local player_scripts = player and player:FindFirstChild('PlayerScripts')
		local client = player_scripts and player_scripts:FindFirstChild('Client')
		local game_folder = client and client:FindFirstChild('Game')
		local bv = game_folder and game_folder:FindFirstChild('BallView')
		if not bv then
			return nil
		end
		local ok, mod = pcall(require, bv)
		if ok and type(mod) == 'table' then
			cached.ballview = mod
			return mod
		end
		return nil
	end

	local function resolve_kickpreview()
		if cached.kickpreview ~= nil then
			return cached.kickpreview or nil
		end
		local player = playersService.LocalPlayer
		local player_scripts = player and player:FindFirstChild('PlayerScripts')
		local client = player_scripts and player_scripts:FindFirstChild('Client')
		local game_folder = client and client:FindFirstChild('Game')
		local kp = game_folder and game_folder:FindFirstChild('KickPreview')
		if not kp then
			return nil
		end
		local ok, mod = pcall(require, kp)
		if ok and type(mod) == 'table' then
			cached.kickpreview = mod
			return mod
		end
		return nil
	end

	-- Snapshot the goal frame capsules (posts/crossbar/corner pieces) that the
	-- game's ball physics (BallSim / FrameContact) uses. Read on the main
	-- thread; the picker only walks the copied plain tables afterwards.
	local function resolve_goal_frame_sets()
		if cached.goal_frame_sets ~= nil then
			return cached.goal_frame_sets or nil
		end
		local ok, sets = pcall(function()
			local shared = replicatedStorage:FindFirstChild('Shared')
			local game_shared = shared and shared:FindFirstChild('Game')
			local ballsim = game_shared and game_shared:FindFirstChild('BallSim')
			local world_mod = ballsim and ballsim:FindFirstChild('World')
			if not world_mod then
				return nil
			end
			local ok_req, world_lib = pcall(require, world_mod)
			if not (ok_req and type(world_lib) == 'table' and type(world_lib.get) == 'function') then
				return nil
			end
			local ok_get, world = pcall(world_lib.get)
			if not (ok_get and type(world) == 'table' and type(world.frames) == 'table') then
				return nil
			end
			local out = {}
			for _, frame in ipairs(world.frames) do
				local segs = frame.segs
				if type(segs) == 'table' and #segs > 0 and typeof(frame.lo) == 'Vector3' and typeof(frame.hi) == 'Vector3' then
					local copy = {}
					for _, seg in ipairs(segs) do
						if typeof(seg.a) == 'Vector3' and typeof(seg.ab) == 'Vector3' and type(seg.len2) == 'number' and type(seg.r) == 'number' then
							copy[#copy + 1] = { a = seg.a, ab = seg.ab, len2 = seg.len2, r = seg.r }
						end
					end
					if #copy > 0 then
						out[#out + 1] = { segs = copy, lo = frame.lo, hi = frame.hi }
					end
				end
			end
			return out
		end)
		if ok and type(sets) == 'table' and #sets > 0 then
			cached.goal_frame_sets = sets
			return sets
		end
		cached.goal_frame_sets = false
		return nil
	end

	local function goal_frame_segs(goal)
		local sets = resolve_goal_frame_sets()
		if not (sets and goal) then
			return nil
		end
		local merged
		for _, set in ipairs(sets) do
			if goal.lineX >= set.lo.X - 1.5 and goal.lineX <= set.hi.X + 1.5
				and goal.z >= set.lo.Z - 1 and goal.z <= set.hi.Z + 1 then
				merged = merged or {}
				for _, seg in ipairs(set.segs) do
					merged[#merged + 1] = seg
				end
			end
		end
		return merged
	end

	local function ground_y(pos)
		local bv = resolve_ballview()
		if bv and type(bv.groundBallY) == 'function' then
			local ok, y = pcall(bv.groundBallY, pos)
			if ok and type(y) == 'number' and y == y then
				return y
			end
		end
		local ok, y = pcall(function()
			local params = RaycastParams.new()
			params.FilterType = Enum.RaycastFilterType.Exclude
			local filter = {}
			local ball = workspace:FindFirstChild('Ball')
			local view = workspace:FindFirstChild('BallView')
			if ball then
				table.insert(filter, ball)
			end
			if view then
				table.insert(filter, view)
			end
			params.FilterDescendantsInstances = filter
			local hit = workspace:Raycast(pos + Vector3.new(0, 2, 0), Vector3.new(0, -50, 0), params)
			return hit and (hit.Position.Y + BALL_RADIUS) or nil
		end)
		if ok and type(y) == 'number' and y == y then
			return y
		end
		return ground_top + BALL_RADIUS
	end

	local function local_team()
		local player = playersService.LocalPlayer
		local char = player and player.Character
		local team = char and char:GetAttribute('Team')
		if team == 'Blue' or team == 'Red' then
			return team, char
		end
		return nil, char
	end

	local function has_ball(char)
		local ball = workspace:FindFirstChild('Ball')
		if not (ball and char) then
			return false
		end
		local possessor = ball:GetAttribute('Possessor')
		local dribble_id = char:GetAttribute('DribbleId')
		return type(possessor) == 'number' and possessor ~= 0 and possessor == dribble_id
	end

	local function enemy_goal()
		local game_deps = resolve_game()
		if not game_deps then
			return nil
		end
		local team = local_team()
		if not team then
			return nil
		end
		local blue_side = workspace:GetAttribute('BlueSide') == 1 and 1 or -1
		local own_side = team == 'Blue' and blue_side or -blue_side
		local attack_side = -own_side
		local goals = game_deps.goal_line.goals()
		for _, goal in goals do
			if goal.side == attack_side then
				return goal, attack_side, team
			end
		end
		return nil
	end

	local function enemy_keeper_z(goal, team)
		if not collection then
			collection = game:GetService('CollectionService')
		end
		local best_z
		local best_dist
		for _, model in collection:GetTagged('MannequinCharacter') do
			if model:GetAttribute('Role') == 'Goalkeeper' and model:GetAttribute('Team') ~= team then
				local root = model:FindFirstChild('Root') or model:FindFirstChild('HumanoidRootPart')
				if root then
					local pos = root.Position
					local dist = math.abs((pos.X - goal.lineX) * goal.side)
					if dist < 45 and (not best_dist or dist < best_dist) then
						best_dist = dist
						best_z = pos.Z
					end
				end
			end
		end
		return best_z
	end

	local function speed_cap(rules, family)
		local top = family.speed[2]
		if family.shotSpeed and family.shotSpeed[2] > top then
			top = family.shotSpeed[2]
		end
		return top * 1.08 * (family.header and 1 or 1.05)
	end

	local function shot_speed(family, use_max, orig_speed)
		local cap = speed_cap(cached.rules, family)
		local speed = cap - 0.1
		if not use_max then
			local wanted = type(orig_speed) == 'number' and orig_speed or cap
			local floor = family.speed[1]
			if wanted < floor then
				wanted = floor
			end
			if wanted < cap then
				speed = wanted
			end
		end
		return speed
	end

	local function spin_for(is_header, attack_side, side)
		if is_header then
			return 0
		end
		if CurveOption and not CurveOption.Enabled then
			return 0
		end
		if not side or side == 0 or not attack_side then
			return 0
		end
		return -side * attack_side * CURVE_SPIN
	end

	-- Pure (no Instance calls): safe inside the __namecall wrapper.
	-- spinY about +Y bends the ball toward the corner side cached in runtime.
	local function curve_spin(is_header, side_override)
		local side = side_override
		if side == nil then
			side = runtime.curve_side
		end
		return spin_for(is_header, runtime.attack_side, side)
	end

	local function make_target(goal, side, lateral, y)
		local z = goal.z
		if side and side ~= 0 and type(lateral) == 'number' and lateral > 0.01 then
			z = goal.z + side * lateral
		end
		return Vector3.new(goal.lineX + goal.side * TARGET_X, y, z)
	end

	local function target_pref(goal, attack_side, team)
		local half_width = goal.halfWidth or 19.7
		local height = goal.height or 13.15
		local gtop = runtime.ground_top or ground_top
		local mode = AimMode and AimMode.Value or 'Auto'
		-- Tight corner inset: ball center 1.2 studs inside the post (radius 0.84).
		local inset = math.min(1.2, half_width * 0.2)
		local offset_z = math.max(half_width - inset, 0.5)
		local low_y = gtop + 2.5
		local high_y = gtop + math.max(height - 1.8, 4.5)
		if high_y < low_y + 1 then
			high_y = low_y + 1
		end
		local low_cursor_y = gtop + 1.3
		local center_low_y = gtop + math.min(5.4, math.max(height * 0.4, 3))
		local preview_side = runtime.preview_side
		local preview_active = runtime.preview_on_goal and preview_side ~= nil and type(runtime.preview_aim_y) == 'number'
		local side
		local lateral
		local y
		if preview_active then
			-- Aimed through the preview line: lateral follows where the aim
			-- crosses the goal line (outside the central 35% corridor ->
			-- perfect tight corner at the post; inside -> half-corner), height
			-- follows the aimed crossing height (Auto).
			lateral = runtime.preview_mid and offset_z * 0.5 or offset_z
			side = preview_side >= 0 and 1 or -1
			if mode == 'Top Corner' then
				y = high_y
			elseif mode == 'Bottom Corner' then
				y = low_y
			else
				y = math.clamp(runtime.preview_aim_y, low_cursor_y, high_y)
			end
		elseif mode == 'Center' then
			side = 0
			lateral = 0
			y = center_low_y
		else
			local side_z
			if mode == 'Left' then
				side_z = -attack_side
			elseif mode == 'Right' then
				side_z = attack_side
			else
				local keeper_z = enemy_keeper_z(goal, team)
				if keeper_z then
					side_z = keeper_z >= goal.z and -1 or 1
				else
					side_z = attack_side
				end
			end
			side = side_z >= 0 and 1 or -1
			lateral = offset_z
			y = mode == 'Top Corner' and high_y or low_y
		end
		return {
			side = side,
			lateral = lateral,
			y = y,
			offset_z = offset_z,
			half_z = offset_z * 0.5,
			low_y = low_y,
			high_y = high_y,
			low_cursor_y = low_cursor_y,
			center_low_y = center_low_y,
			center_y = math.clamp(y, low_cursor_y, high_y)
		}
	end

	local function build_target(goal, attack_side, team)
		local pref = target_pref(goal, attack_side, team)
		return make_target(goal, pref.side, pref.lateral, pref.y)
	end

	local function build_candidates(goal, pref)
		local list = {}
		local seen = {}
		local function add(side, lateral, y)
			if type(y) ~= 'number' or y ~= y or type(lateral) ~= 'number' or lateral ~= lateral then
				return
			end
			if side == 0 or lateral <= 0.01 then
				side = 0
				lateral = 0
			else
				side = side >= 0 and 1 or -1
			end
			if y < pref.low_cursor_y then
				y = pref.low_cursor_y
			end
			if y > pref.high_y then
				y = pref.high_y
			end
			local key = string.format('%d|%.2f|%.2f', side, lateral, y)
			if seen[key] then
				return
			end
			seen[key] = true
			list[#list + 1] = { side = side, lateral = lateral, y = y }
		end
		local side = pref.side
		local lane = pref.lateral
		local y = pref.y
		if side == 0 then
			add(0, 0, y)
			add(0, 0, pref.center_low_y)
			return list
		end
		-- Stay on the side the player is aiming at. When the extreme corner
		-- has no angle (tight flank), walk inward along that same side toward
		-- the center until the shot clears the post and enters the mouth;
		-- never switch to the opposite side.
		local function add_lane(lane_y)
			local tight = pref.offset_z
			local half = math.max(pref.half_z, 0.5)
			local steps = {
				lane,
				math.max(lane - 0.8, 0.5),
				lane * 0.78,
				lane * 0.62,
				math.min(lane * 0.5, half),
				lane * 0.38,
				lane * 0.25,
				math.max(lane * 0.12, 0.5)
			}
			for i = 1, #steps do
				add(side, steps[i], lane_y)
			end
			if tight < lane then
				add(side, tight, lane_y)
			end
		end
		add_lane(y)
		if y > pref.low_y + 0.25 then
			add_lane(pref.low_y)
		end
		return list
	end

	local function frame_gap(segs, pos)
		local best = math.huge
		for i = 1, #segs do
			local seg = segs[i]
			local t = 0
			if seg.len2 > 0 then
				t = math.clamp((pos - seg.a):Dot(seg.ab) / seg.len2, 0, 1)
			end
			local d = (pos - (seg.a + seg.ab * t)).Magnitude - seg.r
			if d < best then
				best = d
			end
		end
		return best
	end

	-- Pure (no Instance calls): safe inside the __namecall wrapper.
	-- Solve one candidate and simulate its flight: valid only when it clears
	-- the goal frame capsules and crosses the goal line inside the mouth.
	local function evaluate_candidate(from, target, side, speed, family, goal, attack_side)
		local flight = cached.flight
		local params = runtime.params
		if not (flight and params and goal) then
			return false, nil
		end
		local is_header = family ~= nil and family.header == true
		local min_launch = (family and family.minLaunch) or MIN_ELEV
		local spin_y = spin_for(is_header, attack_side, side)
		local ok, vel, spin = pcall(flight.solve, from, target, speed, spin_y, 0, params, runtime.gy, MAX_ELEV, min_launch)
		if not ok or typeof(vel) ~= 'Vector3' or typeof(spin) ~= 'Vector3' then
			return false, nil
		end
		if vel.X ~= vel.X or vel.Y ~= vel.Y or vel.Z ~= vel.Z or vel.Magnitude < 1 or vel.Magnitude > 5000 then
			return false, nil
		end
		-- Bound the simulation to just past the target so each candidate costs
		-- a few dozen steps instead of the full SHOT_SIM_TIME trail.
		local flat_x = target.X - from.X
		local flat_z = target.Z - from.Z
		local flat_dist = math.sqrt(flat_x * flat_x + flat_z * flat_z)
		local bound
		if flat_dist > 0.001 then
			bound = {
				from = from,
				dir = Vector3.new(flat_x / flat_dist, 0, flat_z / flat_dist),
				dist = flat_dist + 0.8
			}
		end
		local oks, sim = pcall(flight.simulate, from, vel, spin, 0, params, runtime.gy, SHOT_SIM_TIME, bound)
		if not oks or type(sim) ~= 'table' or type(sim.pos) ~= 'table' then
			return false, nil
		end
		local count = sim.n or #sim.pos
		local line_x = goal.lineX
		local goal_side = goal.side
		local half_width = goal.halfWidth or 19.7
		local height = goal.height or 13.15
		local ground = runtime.ground_top or 0
		local required = BALL_RADIUS + FRAME_CLEARANCE
		local segs = runtime.goal_segs
		local prev = sim.pos[1]
		if typeof(prev) ~= 'Vector3' then
			return false, nil
		end
		local clearance = math.huge
		local function check_frame(pos)
			if not segs then
				return true
			end
			local rel_x = (pos.X - line_x) * goal_side
			if rel_x <= -2 or rel_x >= 2 then
				return true
			end
			local gap = frame_gap(segs, pos)
			if gap < clearance then
				clearance = gap
			end
			return gap >= required
		end
		for i = 2, count do
			local point = sim.pos[i]
			if typeof(point) == 'Vector3' then
				if not check_frame(point) then
					return false, nil
				end
				local mid = (prev + point) * 0.5
				if not check_frame(mid) then
					return false, nil
				end
				local d0 = (prev.X - line_x) * goal_side - BALL_RADIUS
				local d1 = (point.X - line_x) * goal_side - BALL_RADIUS
				if d0 <= 0 and d1 > 0 then
					local u = math.clamp(d0 / (d0 - d1), 0, 1)
					local cross = prev:Lerp(point, u)
					local rel_z = cross.Z - goal.z
					local rel_y = cross.Y - ground
					if math.abs(rel_z) > half_width - CROSS_Z_MARGIN then
						return false, nil
					end
					if rel_y > height - CROSS_TOP_MARGIN or rel_y < BALL_RADIUS * 0.5 then
						return false, nil
					end
					if not check_frame(cross) then
						return false, nil
					end
					return true, { clearance = clearance, rel_z = rel_z, rel_y = rel_y, vel = vel, spin = spin }
				end
				prev = point
			end
		end
		return false, nil
	end

	local function target_cache_key(from, speed, family, pref, goal, attack_side)
		local header = family ~= nil and family.header == true
		local min_launch = (family and family.minLaunch) or MIN_ELEV
		local curve_on = (CurveOption == nil or CurveOption.Enabled) and 1 or 0
		local gtop = runtime.ground_top or 0
		return table.concat({
			math.floor(from.X * 3 + 0.5),
			math.floor(from.Y * 3 + 0.5),
			math.floor(from.Z * 3 + 0.5),
			math.floor(speed * 0.15 + 0.5),
			pref.side,
			math.floor(pref.lateral * 10 + 0.5),
			math.floor(pref.y * 5 + 0.5),
			math.floor((goal.lineX or 0) * 2 + 0.5),
			math.floor((goal.z or 0) * 2 + 0.5),
			math.floor((goal.halfWidth or 0) * 2 + 0.5),
			math.floor((goal.height or 0) * 2 + 0.5),
			attack_side or 0,
			math.floor(gtop * 5 + 0.5),
			math.floor(runtime.gy * 5 + 0.5),
			header and 1 or 0,
			math.floor((tonumber(min_launch) or 0) * 100 + 0.5),
			curve_on,
			runtime.goal_segs and 1 or 0
		}, '|')
	end

	local function select_target(from, speed, family, goal, attack_side, team, use_cache)
		local pref = target_pref(goal, attack_side, team)
		local cache_key
		if use_cache then
			cache_key = target_cache_key(from, speed, family, pref, goal, attack_side)
			local hit = target_cache[cache_key]
			if hit then
				return hit
			end
		end
		local candidates = build_candidates(goal, pref)
		local chosen
		for i = 1, #candidates do
			local spec = candidates[i]
			local target = make_target(goal, spec.side, spec.lateral, spec.y)
			local ok, info = evaluate_candidate(from, target, spec.side, speed, family, goal, attack_side)
			if ok then
				chosen = { spec = spec, target = target, info = info }
				break
			end
		end
		if not chosen then
			local spec = candidates[1] or { side = pref.side, lateral = pref.lateral, y = pref.y }
			chosen = { spec = spec, target = make_target(goal, spec.side, spec.lateral, spec.y), info = nil }
		end
		if use_cache and cache_key then
			if target_cache_count >= TARGET_CACHE_LIMIT then
				table.clear(target_cache)
				target_cache_count = 0
			end
			target_cache[cache_key] = chosen
			target_cache_count = target_cache_count + 1
		end
		return chosen
	end

	-- Recompute runtime.target/curve_side from the current aim + preview gate.
	-- Called every frame and right after update_preview_gate so rewrite_preview
	-- sees the fresh target on the same preview tick. When the aimed corner has
	-- no angle through the goal frame the picker pulls the target inward on the
	-- same side (never crosses to the opposite side).
	local function apply_target(goal, attack_side, team, from, speed, family, use_cache)
		if not goal then
			runtime.target = nil
			runtime.curve_side = nil
			runtime.target_clearance = nil
			return
		end
		local pref = target_pref(goal, attack_side, team)
		local pref_target = make_target(goal, pref.side, pref.lateral, pref.y)
		local from_pos = from
		if typeof(from_pos) ~= 'Vector3' then
			from_pos = runtime.ball_pos
		end
		if typeof(from_pos) ~= 'Vector3' or not (cached.flight and runtime.params) then
			runtime.target = pref_target
			runtime.curve_side = pref.side ~= 0 and pref.side or nil
			runtime.target_clearance = nil
			return
		end
		local use_family = family
		local shot_speed_value = speed
		if type(shot_speed_value) ~= 'number' or shot_speed_value ~= shot_speed_value then
			local rules = cached.rules
			if not use_family and rules then
				use_family = rules.family('Finesse') or rules.family('SideFoot') or rules.family('Power')
			end
			if use_family and use_family.speed and rules then
				shot_speed_value = speed_cap(rules, use_family) - 0.1
			else
				shot_speed_value = 90
			end
		end
		if shot_speed_value < 6 then
			shot_speed_value = 6
		end
		local ok, selected = pcall(select_target, from_pos, shot_speed_value, use_family, goal, attack_side, team, use_cache)
		if ok and type(selected) == 'table' and typeof(selected.target) == 'Vector3' then
			runtime.target = selected.target
			local spec = selected.spec
			runtime.curve_side = (spec and spec.side and spec.side ~= 0) and spec.side or nil
			runtime.target_clearance = selected.info and selected.info.clearance or nil
		else
			runtime.target = pref_target
			runtime.curve_side = pref.side ~= 0 and pref.side or nil
			runtime.target_clearance = nil
		end
	end

	local function family_airborne(family)
		if family.header == true then
			return true
		end
		local heights = family.ballHeight
		return type(heights) == 'table' and type(heights[1]) == 'number' and heights[1] >= 0.9
	end

	local function build_shot(from, family_name, orig_speed, use_max, skip_ball_gate, skip_preview_gate, target_override, side_override)
		if not skip_preview_gate and not runtime.preview_on_goal then
			return nil
		end
		if not (cached.flight and cached.rules) then
			return nil
		end
		local family = cached.rules.family(family_name)
		if not family then
			return nil
		end
		-- OnlyWithBall filters dribbling ground kicks. Aerial families (headers,
		-- bicycle, diving header, scorpion, volleys) never have possession while
		-- the ball is in the air, so they bypass the gate.
		if not skip_ball_gate and OnlyWithBall and OnlyWithBall.Enabled and not runtime.has_ball and not family_airborne(family) then
			return nil
		end
		local goal = runtime.goal
		local target = target_override or runtime.target
		local params = runtime.params
		if not goal or typeof(target) ~= 'Vector3' or not params then
			return nil
		end
		local dx = target.X - from.X
		local dz = target.Z - from.Z
		if dx * dx + dz * dz < 4 then
			return nil
		end
		if (from.X - goal.lineX) * goal.side > -0.5 then
			return nil
		end
		local speed = shot_speed(family, use_max, orig_speed)
		local spin_y = curve_spin(family.header, side_override)
		local ok, vel, spin = pcall(cached.flight.solve, from, target, speed, spin_y, 0, params, runtime.gy, MAX_ELEV, family.minLaunch or MIN_ELEV)
		if not ok or typeof(vel) ~= 'Vector3' or typeof(spin) ~= 'Vector3' then
			return nil
		end
		if vel.X ~= vel.X or vel.Y ~= vel.Y or vel.Z ~= vel.Z or vel.Magnitude < 1 or vel.Magnitude > 5000 then
			return nil
		end
		return vel, spin, target, speed
	end

	local function try_rewrite(pos, family_name, orig_vel, t)
		local p = pending
		if not p then
			return nil
		end
		if p.family ~= family_name then
			return nil
		end
		if type(t) ~= 'number' or math.abs(t - p.t) > 0.8 then
			return nil
		end
		if server_now() > p.expires then
			pending = nil
			return nil
		end
		if typeof(pos) ~= 'Vector3' or typeof(orig_vel) ~= 'Vector3' then
			return nil
		end
		local ok, vel, spin = pcall(build_shot, pos, family_name, orig_vel.Magnitude, p.use_max, true, true, p.target, p.side)
		if ok and typeof(vel) == 'Vector3' and typeof(spin) == 'Vector3' then
			return vel, spin
		end
		return nil
	end

	local function handle_kick_plan(payload)
		if type(payload) ~= 'table' or payload.hold == true then
			return
		end
		pending = nil
		local family_name = payload.family
		local from = payload.ball
		local orig_vel = payload.vel
		local orig_spin = payload.spin
		local t = payload.t
		if type(family_name) ~= 'string' or typeof(from) ~= 'Vector3' or typeof(orig_vel) ~= 'Vector3' or typeof(orig_spin) ~= 'Vector3' or type(t) ~= 'number' then
			return
		end
		local use_max = MaxPower == nil or MaxPower.Enabled
		-- Re-pick the target for the exact release position and kick family:
		-- what had an angle while charging must still have one at the strike.
		if runtime.goal and runtime.attack_side and runtime.team and runtime.preview_on_goal
			and runtime.preview_side ~= nil and type(runtime.preview_aim_y) == 'number' then
			local ok_sel, selected = pcall(function()
				local family = cached.rules and cached.rules.family(family_name)
				if not family then
					return nil
				end
				local speed = shot_speed(family, use_max, orig_vel.Magnitude)
				return select_target(from, speed, family, runtime.goal, runtime.attack_side, runtime.team, false)
			end)
			if ok_sel and type(selected) == 'table' and typeof(selected.target) == 'Vector3' then
				runtime.target = selected.target
				runtime.curve_side = (selected.spec and selected.spec.side and selected.spec.side ~= 0) and selected.spec.side or nil
			end
		end
		local ok, vel, spin, used_target = pcall(build_shot, from, family_name, orig_vel.Magnitude, use_max)
		if not (ok and typeof(vel) == 'Vector3' and typeof(spin) == 'Vector3') then
			return
		end
		payload.vel = vel
		payload.spin = spin
		local flat_vel = Vector3.new(vel.X, 0, vel.Z)
		if flat_vel.Magnitude > 0.001 then
			payload.dir = flat_vel.Unit
		end
		local now = server_now()
		pending = {
			id = payload.id,
			family = family_name,
			t = t,
			use_max = use_max,
			-- Latch the exact aim and curve side used for this kick so the
			-- follow-up ShotFlash/BallView rewrites stay consistent even after
			-- the preview gate expires or the preview changes.
			target = used_target or runtime.target,
			side = runtime.curve_side or 0,
			expires = math.max(type(now) == 'number' and now or t, t) + 1.5
		}
	end

	local function handle_shotflash(payload)
		local p = pending
		if not p or type(payload) ~= 'table' or payload.id ~= p.id then
			return
		end
		if typeof(payload.ball) ~= 'Vector3' or typeof(payload.vel) ~= 'Vector3' or typeof(payload.spin) ~= 'Vector3' then
			return
		end
		local ok, vel, spin = pcall(try_rewrite, payload.ball, p.family, payload.vel, p.t)
		if ok and typeof(vel) == 'Vector3' and typeof(spin) == 'Vector3' then
			payload.vel = vel
			payload.spin = spin
		end
	end

	local function ensure_ballview_patch()
		local bv = resolve_ballview()
		if not bv or type(bv.localRelease) ~= 'function' or cached.ballview_patched then
			return
		end
		local original = bv.localRelease
		cached.ballview_patched = true
		cached.original_local_release = original
		bv.localRelease = function(pid, pos, vel, t, spin, shift, extra, pass)
			if pass == true and pending and typeof(pos) == 'Vector3' and typeof(vel) == 'Vector3' and type(t) == 'number'
				and math.abs(t - pending.t) <= 0.8 and server_now() <= pending.expires then
				local ok, new_vel, new_spin = pcall(try_rewrite, pos, pending.family, vel, t)
				if ok and typeof(new_vel) == 'Vector3' and typeof(new_spin) == 'Vector3' then
					vel, spin = new_vel, new_spin
				end
			end
			return original(pid, pos, vel, t, spin, shift, extra, pass)
		end
	end

	-- Gate: only active when the game's own preview trajectory (the aim line
	-- shown while charging) crosses inside the enemy goal mouth.
	local function update_preview_gate(strike)
		runtime.preview_hidden = false
		local from = strike and strike.from
		local vel = strike and strike.vel
		local spin = strike and strike.spin
		if typeof(from) ~= 'Vector3' or typeof(vel) ~= 'Vector3' or typeof(spin) ~= 'Vector3' then
			runtime.preview_on_goal = false
			runtime.preview_mid = false
			runtime.preview_side = nil
			runtime.preview_aim_y = nil
			runtime.preview_absdz = 0
			runtime.preview_at = os.clock()
			return
		end
		local goal = runtime.goal
		local goals = runtime.goals
		local params = runtime.params
		local flight = cached.flight
		if not (goal and goals and params and flight) then
			runtime.preview_on_goal = false
			runtime.preview_mid = false
			runtime.preview_side = nil
			runtime.preview_aim_y = nil
			runtime.preview_absdz = 0
			runtime.preview_at = os.clock()
			return
		end
		-- Tolerance expands the goal mouth on every edge (posts, crossbar and
		-- ground) so a preview that misses the frame by a hair still gets
		-- accepted and corrected into the net.
		local tolerance = 0
		if Tolerance and type(Tolerance.Value) == 'number' then
			tolerance = math.clamp(Tolerance.Value, 0, 8)
		end
		local ok, inside = pcall(function()
			local sim = flight.simulate(from, vel, spin, 0, params, runtime.gy, 3)
			if type(sim) ~= 'table' or type(sim.pos) ~= 'table' then
				return false
			end
			local count = sim.n or #sim.pos
			local prev = sim.pos[1]
			if typeof(prev) ~= 'Vector3' then
				return false
			end
			for i = 2, count do
				local point = sim.pos[i]
				if typeof(point) == 'Vector3' then
					for _, g in goals do
						local d0 = (prev.X - g.lineX) * g.side - BALL_RADIUS
						local d1 = (point.X - g.lineX) * g.side - BALL_RADIUS
						if d0 <= 0 and d1 > 0 then
							local u = d0 / (d0 - d1)
							local cross = prev:Lerp(point, u)
							local dz = cross.Z - g.z
							local abs_dz = math.abs(dz)
							local rel_y = cross.Y - runtime.ground_top
							local half_width = g.halfWidth or 19.7
							local height = g.height or 13.15
							if abs_dz <= half_width + tolerance and rel_y >= -tolerance and rel_y <= height + tolerance then
								if g.side ~= runtime.attack_side then
									return false
								end
								runtime.preview_side = dz >= 0 and 1 or -1
								runtime.preview_absdz = abs_dz
								runtime.preview_aim_y = cross.Y
								-- Central 35% corridor -> half-corner; aiming anywhere
								-- toward the corner (beyond 35%) -> perfect tight corner.
								runtime.preview_mid = abs_dz <= half_width * 0.35
								return true
							end
						end
					end
					prev = point
				end
			end
			return false
		end)
		runtime.preview_on_goal = ok and inside == true
		if not runtime.preview_on_goal then
			runtime.preview_mid = false
			runtime.preview_side = nil
			runtime.preview_aim_y = nil
			runtime.preview_absdz = 0
		end
		runtime.preview_at = os.clock()
	end

	local function rewrite_preview(strike)
		if AimMode and AimMode.Value == 'Preview' then
			return
		end
		if not runtime.preview_on_goal then
			return
		end
		if type(strike) ~= 'table' or not runtime.target then
			return
		end
		local from = strike.from
		if OnlyWithBall and OnlyWithBall.Enabled and not runtime.has_ball then
			local airborne = typeof(from) == 'Vector3' and typeof(runtime.gy) == 'number' and (from.Y - runtime.gy) > 0.7
			if not airborne then
				return
			end
		end
		local orig_vel = strike.vel
		local goal = runtime.goal
		local params = runtime.params
		if typeof(from) ~= 'Vector3' or typeof(orig_vel) ~= 'Vector3' or not goal or not params then
			return
		end
		if not (cached.flight and cached.rules) then
			return
		end
		local target = runtime.target
		local dx = target.X - from.X
		local dz = target.Z - from.Z
		if dx * dx + dz * dz < 4 then
			return
		end
		if (from.X - goal.lineX) * goal.side > -0.5 then
			return
		end
		local speed = orig_vel.Magnitude
		if type(speed) ~= 'number' or speed ~= speed or speed < 5 then
			return
		end
		if speed > 250 then
			speed = 250
		end
		local spin_y = curve_spin(false)
		local ok, vel, spin = pcall(cached.flight.solve, from, target, speed, spin_y, 0, params, runtime.gy, MAX_ELEV, MIN_ELEV)
		if ok and typeof(vel) == 'Vector3' and typeof(spin) == 'Vector3' then
			strike.vel = vel
			strike.spin = spin
		end
	end

	local function ensure_preview_patch()
		local kp = resolve_kickpreview()
		if not kp or type(kp.show) ~= 'function' or cached.preview_patched then
			return
		end
		local original = kp.show
		cached.preview_patched = true
		cached.original_preview_show = original
		kp.show = function(strike, ...)
			if SilentKick and SilentKick.Enabled then
				pcall(update_preview_gate, strike)
				if runtime.goal and runtime.attack_side then
					local from
					local preview_speed
					if type(strike) == 'table' then
						if typeof(strike.from) == 'Vector3' then
							from = strike.from
						end
						if typeof(strike.vel) == 'Vector3' then
							preview_speed = strike.vel.Magnitude
							if preview_speed < 5 then
								preview_speed = 5
							elseif preview_speed > 250 then
								preview_speed = 250
							end
						end
					end
					if runtime.preview_on_goal then
						local should_select = true
						local from_pos = from or runtime.ball_pos
						if typeof(from_pos) == 'Vector3' and cached.flight and runtime.params then
							local goal = runtime.goal
							local gx = from_pos.X - goal.lineX
							local gz = from_pos.Z - goal.z
							local dist = math.sqrt(gx * gx + gz * gz)
							if dist > FAR_SELECT_DIST then
								local now = os.clock()
								local pref = target_pref(goal, runtime.attack_side, runtime.team)
								local sig = string.format('%d|%.2f|%.2f|%.2f', pref.side, pref.lateral, pref.low_y, pref.high_y)
								local last_sig = runtime.select_sig
								local moved = typeof(runtime.select_from) == 'Vector3' and (from_pos - runtime.select_from).Magnitude or math.huge
								local elapsed = now - (runtime.select_at or 0)
								local move_need = math.max(FAR_SELECT_MOVE_MIN, dist * FAR_SELECT_MOVE_FRAC)
								local sig_changed = last_sig ~= nil and sig ~= last_sig
								if runtime.select_at and runtime.select_at >= 0 then
									if elapsed < FAR_SELECT_INTERVAL then
										should_select = false
									elseif not sig_changed and moved < move_need and elapsed < 1 then
										should_select = false
									end
								end
								if should_select then
									runtime.select_at = now
									runtime.select_from = from_pos
									runtime.select_sig = sig
								end
							else
								runtime.select_at = os.clock()
								runtime.select_from = from_pos
								runtime.select_sig = nil
							end
						end
						if should_select then
							pcall(apply_target, runtime.goal, runtime.attack_side, runtime.team, from, preview_speed, nil, true)
						end
					else
						runtime.select_at = -1
						runtime.select_from = nil
						runtime.select_sig = nil
					end
				end
				pcall(rewrite_preview, strike)
			end
			return original(strike, ...)
		end
		-- The game calls KickPreview.hide() on the release frame right before
		-- firing KickPlan, so hide must NOT wipe the gate/mid info - otherwise
		-- the kick goes out unrewritten (e.g. aimed at the middle). Keep it
		-- latched briefly (ArmedFor = 0.5s) so the release kick still sees it.
		if type(kp.hide) == 'function' then
			local original_hide = kp.hide
			kp.hide = function(...)
				runtime.preview_hidden = true
				return original_hide(...)
			end
		end
	end

	local function refresh_runtime()
		local game_deps = resolve_game()
		local preview_timeout = runtime.preview_hidden and 0.65 or 0.35
		if runtime.preview_on_goal and (os.clock() - runtime.preview_at) > preview_timeout then
			runtime.preview_on_goal = false
			runtime.preview_mid = false
			runtime.preview_side = nil
			runtime.preview_aim_y = nil
			runtime.preview_absdz = 0
			runtime.preview_hidden = false
		end
		local team, char = local_team()
		runtime.team = team
		runtime.has_ball = has_ball(char)
		runtime.server_offset = workspace:GetServerTimeNow() - os.clock()
		local ball = workspace:FindFirstChild('Ball')
		runtime.ball_pos = ball and ball.Position or nil
		if ball then
			local gy = ground_y(ball.Position)
			runtime.gy = gy
			runtime.ground_top = gy - BALL_RADIUS
			ground_top = runtime.ground_top
			if game_deps then
				local okp, params = pcall(game_deps.flight.params, ball)
				if okp and type(params) == 'table' then
					runtime.params = params
				end
			end
		end
		if not game_deps then
			runtime.goal = nil
			runtime.target = nil
			runtime.preview_on_goal = false
			runtime.preview_mid = false
			runtime.preview_side = nil
			runtime.preview_aim_y = nil
			runtime.preview_absdz = 0
			return
		end
		local now = os.clock()
		if not runtime.goals or (now - runtime.goals_at) > 2 then
			local okg, goals = pcall(game_deps.goal_line.goals)
			if okg and type(goals) == 'table' then
				runtime.goals = goals
				runtime.goals_at = now
			end
		end
		if not runtime.goals or not team then
			runtime.goal = nil
			runtime.target = nil
			runtime.preview_on_goal = false
			runtime.preview_mid = false
			runtime.preview_side = nil
			runtime.preview_aim_y = nil
			runtime.preview_absdz = 0
			return
		end
		local blue_side = workspace:GetAttribute('BlueSide') == 1 and 1 or -1
		local own_side = team == 'Blue' and blue_side or -blue_side
		local attack_side = -own_side
		local goal
		for _, g in runtime.goals do
			if g.side == attack_side then
				goal = g
				break
			end
		end
		runtime.goal = goal
		runtime.attack_side = attack_side
		if goal then
			local goal_key = string.format('%.2f|%.2f|%.2f|%.2f', goal.lineX or 0, goal.z or 0, goal.halfWidth or 0, goal.height or 0)
			if runtime.goal_key ~= goal_key then
				runtime.goal_key = goal_key
				runtime.target = nil
				runtime.curve_side = nil
				runtime.target_clearance = nil
				runtime.goal_segs = nil
			end
			if not runtime.goal_segs then
				runtime.goal_segs = goal_frame_segs(goal)
			end
			if runtime.preview_on_goal and runtime.preview_side ~= nil and type(runtime.preview_aim_y) == 'number' then
				-- While a preview is latched the preview hook owns target
				-- selection (it has the exact preview ball position/speed).
				if typeof(runtime.target) ~= 'Vector3' then
					local pref = target_pref(goal, attack_side, team)
					runtime.target = make_target(goal, pref.side, pref.lateral, pref.y)
					runtime.curve_side = pref.side ~= 0 and pref.side or nil
					runtime.target_clearance = nil
				end
			else
				-- No preview: only the marker needs a target. Use the cheap
				-- preferred corner, no flight solving/simulation every frame.
				local pref = target_pref(goal, attack_side, team)
				runtime.target = make_target(goal, pref.side, pref.lateral, pref.y)
				runtime.curve_side = pref.side ~= 0 and pref.side or nil
				runtime.target_clearance = nil
			end
		else
			runtime.goal_key = nil
			runtime.goal_segs = nil
			runtime.target = nil
			runtime.curve_side = nil
			runtime.target_clearance = nil
			runtime.preview_on_goal = false
			runtime.preview_mid = false
			runtime.preview_side = nil
			runtime.preview_aim_y = nil
			runtime.preview_absdz = 0
		end
	end

	local function create_wrapper()
		local prev
		local wrapper = function(self, ...)
			hook_hits = hook_hits + 1
			if getnamecallmethod() ~= 'FireServer' or not SilentKick or not SilentKick.Enabled then
				return prev(self, ...)
			end
			if self == cached.kick_plan then
				local payload = ...
				if type(payload) == 'table' then
					pcall(handle_kick_plan, payload)
				end
				local raw = cached.raw_kick_plan
				if raw then
					return raw(self, payload)
				end
				return prev(self, payload)
			elseif self == cached.dribble_release then
				local a1, kind, pos, vel, t, a6, spin, family_name = ...
				local raw = cached.raw_dribble_release
				if kind == 'pass' and type(family_name) == 'string' and typeof(pos) == 'Vector3' and typeof(vel) == 'Vector3' and typeof(spin) == 'Vector3' then
					local ok_r, new_vel, new_spin = pcall(try_rewrite, pos, family_name, vel, t)
					if ok_r and typeof(new_vel) == 'Vector3' and typeof(new_spin) == 'Vector3' then
						if raw then
							return raw(self, a1, kind, pos, new_vel, t, a6, new_spin, family_name)
						end
						return prev(self, a1, kind, pos, new_vel, t, a6, new_spin, family_name)
					end
				end
				if raw then
					return raw(self, ...)
				end
				return prev(self, ...)
			elseif self == cached.dribble_knock then
				local a1, pos, vel, t, spin, family_name = ...
				local raw = cached.raw_dribble_knock
				if type(family_name) == 'string' and typeof(pos) == 'Vector3' and typeof(vel) == 'Vector3' and typeof(spin) == 'Vector3' then
					local ok_r, new_vel, new_spin = pcall(try_rewrite, pos, family_name, vel, t)
					if ok_r and typeof(new_vel) == 'Vector3' and typeof(new_spin) == 'Vector3' then
						if raw then
							return raw(self, a1, pos, new_vel, t, new_spin, family_name)
						end
						return prev(self, a1, pos, new_vel, t, new_spin, family_name)
					end
				end
				if raw then
					return raw(self, ...)
				end
				return prev(self, ...)
			elseif self == cached.shotflash then
				local payload = ...
				if pending and type(payload) == 'table' then
					pcall(handle_shotflash, payload)
				end
				local raw = cached.raw_shotflash
				if raw then
					return raw(self, payload)
				end
				return prev(self, payload)
			elseif self == cached.kick_cancel then
				local id = ...
				if pending and id == pending.id then
					pending = nil
				end
				local raw = cached.raw_kick_cancel
				if raw then
					return raw(self, ...)
				end
				return prev(self, ...)
			end
			return prev(self, ...)
		end
		local old = hookmetamethod(game, '__namecall', wrapper)
		prev = old
		return wrapper, old
	end

	local function install_hook()
		local ok, wrapper, old = pcall(create_wrapper)
		if ok and type(wrapper) == 'function' then
			active_hook = wrapper
			old_namecall = old
			hook_installed = true
			return true
		end
		return false
	end

	-- SilentAim (and any other hookmetamethod user) restores the raw __namecall on
	-- disable, which wipes every stacked hook on the instance metatable. Probe with
	-- a harmless namecall and reinstall if our wrapper stopped seeing traffic.
	local function ensure_hook_alive()
		if not SilentKick or not SilentKick.Enabled then
			return
		end
		if not hook_installed or not active_hook then
			install_hook()
			return
		end
		local before = hook_hits
		pcall(function()
			return game:IsA('DataModel')
		end)
		if hook_hits == before then
			install_hook()
		end
	end

	local function current_target()
		if typeof(runtime.target) == 'Vector3' then
			return runtime.target
		end
		local goal, attack_side, team = enemy_goal()
		if not goal then
			return nil
		end
		return build_target(goal, attack_side, team)
	end

	local function update_marker()
		ensure_hook_alive()
		resolve_net()
		refresh_runtime()
		ensure_preview_patch()
		if not marker_circle or not SilentKick or not SilentKick.Enabled or not ShowTarget or not ShowTarget.Enabled then
			if marker_circle then
				marker_circle.Visible = false
			end
			if marker_text then
				marker_text.Visible = false
			end
			return
		end
		local _, char = local_team()
		if OnlyWithBall and OnlyWithBall.Enabled and not has_ball(char) then
			local ball = workspace:FindFirstChild('Ball')
			local airborne = ball and typeof(runtime.gy) == 'number' and (ball.Position.Y - runtime.gy) > 0.7
			if not airborne then
				marker_circle.Visible = false
				marker_text.Visible = false
				return
			end
		end
		local ok, target = pcall(current_target)
		local camera = workspace.CurrentCamera
		if not (ok and target and camera) then
			marker_circle.Visible = false
			marker_text.Visible = false
			return
		end
		local screen, on_screen = camera:WorldToViewportPoint(target)
		if on_screen and screen.Z > 0 then
			marker_circle.Position = Vector2.new(screen.X, screen.Y)
			marker_circle.Visible = true
			if marker_text then
				marker_text.Position = Vector2.new(screen.X, screen.Y - 22)
				marker_text.Visible = true
			end
		else
			marker_circle.Visible = false
			if marker_text then
				marker_text.Visible = false
			end
		end
	end

	local function create_marker()
		if marker_circle or not Drawing then
			return
		end
		pcall(function()
			marker_circle = Drawing.new('Circle')
			marker_circle.Radius = 8
			marker_circle.Thickness = 2
			marker_circle.Filled = false
			marker_circle.Color = Color3.fromRGB(255, 72, 92)
			marker_circle.Transparency = 0.9
			marker_circle.Visible = false
			marker_text = Drawing.new('Text')
			marker_text.Size = 14
			marker_text.Center = true
			marker_text.Outline = true
			marker_text.Color = Color3.fromRGB(255, 72, 92)
			marker_text.Text = 'GOAL'
			marker_text.Visible = false
		end)
	end

	SilentKick = vape.Categories.Combat:CreateModule({
		Name = 'Silent Kick',
		Function = function(callback)
			if callback then
				resolve_game()
				resolve_net()
				refresh_runtime()
				ensure_hook_alive()
				ensure_ballview_patch()
				ensure_preview_patch()
				create_marker()
				if not render_conn then
					render_conn = runService.RenderStepped:Connect(update_marker)
				end
			else
				pending = nil
				if render_conn then
					render_conn:Disconnect()
					render_conn = nil
				end
				if marker_circle then
					marker_circle.Visible = false
				end
				if marker_text then
					marker_text.Visible = false
				end
			end
		end,
		ExtraText = function()
			return AimMode and AimMode.Value or 'Auto'
		end,
		Tooltip = 'Ragdoll Soccer: rewrites your kick into the enemy goal corner that actually has an angle (if the extreme corner is blocked, pulls inward on the same side)'
	})
	AimMode = SilentKick:CreateDropdown({
		Name = 'Aim',
		List = {'Auto', 'Top Corner', 'Bottom Corner', 'Center', 'Preview'},
		Tooltip = 'All modes aim through the preview line crossing (central 35% -> half-corner, toward corner -> tight corner), then simulate the shot and pull inward on the same side if the aimed corner would hit the frame; Preview keeps the original preview line untouched'
	})
	MaxPower = SilentKick:CreateToggle({
		Name = 'Max Power',
		Default = true,
		Tooltip = 'Uses the maximum speed allowed for the kick family'
	})
	CurveOption = SilentKick:CreateToggle({
		Name = 'Curve',
		Default = true,
		Tooltip = 'Adds a banana curve into the aimed corner'
	})
	OnlyWithBall = SilentKick:CreateToggle({
		Name = 'Only With Ball',
		Default = true,
		Tooltip = 'Only redirects kicks while you are dribbling the ball'
	})
	ShowTarget = SilentKick:CreateToggle({
		Name = 'Show Target',
		Default = true,
		Tooltip = 'Draws a marker on the enemy goal corner'
	})
	Tolerance = SilentKick:CreateSlider({
		Name = 'Tolerancia',
		Min = 0,
		Max = 4,
		Default = 1.5,
		Decimal = 10,
		Suffix = 'studs',
		Tooltip = 'Expands the goal mouth on every edge; a preview that misses the frame by a little still gets corrected into the goal'
	})
end)