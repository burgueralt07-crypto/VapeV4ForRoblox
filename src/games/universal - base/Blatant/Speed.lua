local Speed
local Mode
local Options
local AutoJump
local AutoJumpCustom
local AutoJumpValue
local CustomProperties
local w, s, a, d = 0, 0, 0, 0
local MIN_MULTIPLIER = 1
local MAX_MULTIPLIER = 5
local controller_state = {
	manager = nil,
	base = nil,
	applied = nil
}

local function resolve_character()
	local entity = entitylib and entitylib.character
	if entitylib and entitylib.isAlive and entity and entity.Humanoid and entity.RootPart then
		return entity.Character or lplr.Character, entity.Humanoid, entity.RootPart
	end
	local character = lplr.Character
	if not character then return nil end
	local humanoid = character:FindFirstChildOfClass('Humanoid')
	local root = character:FindFirstChild('HumanoidRootPart') or character:FindFirstChild('Root') or character.PrimaryPart
	return character, humanoid, root
end

local function multiplier()
	local value = tonumber(Options.Value.Value) or MIN_MULTIPLIER
	return math.clamp(value, MIN_MULTIPLIER, MAX_MULTIPLIER)
end

local function restore_controller_speed()
	local manager = controller_state.manager
	local applied = controller_state.applied
	if manager and applied then
		pcall(function()
			if math.abs(manager.BaseMoveSpeed - applied) < 0.0001 then
				manager.BaseMoveSpeed = controller_state.base
			end
		end)
	end
	controller_state.manager = nil
	controller_state.base = nil
	controller_state.applied = nil
end

local function scale_controller_speed()
	local character = lplr.Character
	local manager = character and character:FindFirstChild('ControllerManager')
	if not manager or (character and character:FindFirstChildOfClass('Humanoid')) then
		if controller_state.manager then restore_controller_speed() end
		return
	end

	local current = manager.BaseMoveSpeed
	if controller_state.manager ~= manager then
		controller_state.manager = manager
		controller_state.base = current
		controller_state.applied = nil
	elseif controller_state.applied == nil or math.abs(current - controller_state.applied) > 0.0001 then
		controller_state.base = current
	end

	local base = controller_state.base
	if type(base) ~= 'number' or base ~= base or base <= 0 then
		controller_state.applied = nil
		return
	end

	local target = base * multiplier()
	manager.BaseMoveSpeed = target
	controller_state.applied = target
end

Speed = vape.Categories.Blatant:CreateModule({
	Name = 'Speed',
	Function = function(callback)
		frictionTable.Speed = callback and CustomProperties.Enabled or nil
		updateVelocity()
		if callback then
			pcall(function()
				runService:UnbindFromRenderStep('VapeSpeedController')
			end)
			runService:BindToRenderStep('VapeSpeedController', Enum.RenderPriority.Input.Value + 2, function()
				if (Fly and Fly.Enabled) or (LongJump and LongJump.Enabled) then return end
				scale_controller_speed()
			end)
			Speed:Clean(function()
				pcall(function()
					runService:UnbindFromRenderStep('VapeSpeedController')
				end)
				restore_controller_speed()
			end)

			Speed:Clean(runService.PreSimulation:Connect(function(dt)
				if (Fly and Fly.Enabled) or (LongJump and LongJump.Enabled) then return end
				local character, humanoid, root = resolve_character()
				if not (character and humanoid and root) then return end

				local state = humanoid:GetState()
				if state == Enum.HumanoidStateType.Climbing then return end

				local base_speed = Mode.Value == 'WalkSpeed' and (Options.WalkSpeed or humanoid.WalkSpeed) or humanoid.WalkSpeed
				Options.SpeedValue = Options.SpeedValue or {Value = 0}
				Options.SpeedValue.Value = (tonumber(base_speed) or 0) * multiplier()

				local movevec = TargetStrafeVector or (Options.MoveMethod.Value == 'Direct' and calculateMoveVector(Vector3.new(a + d, 0, w + s)) or humanoid.MoveDirection)
				SpeedMethods[Mode.Value](Options, movevec, dt)
				if AutoJump.Enabled and humanoid.FloorMaterial ~= Enum.Material.Air and movevec ~= Vector3.zero then
					if AutoJumpCustom.Enabled then
						local velocity = root.AssemblyLinearVelocity * Vector3.new(1, 0, 1)
						root.AssemblyLinearVelocity = Vector3.new(velocity.X, AutoJumpValue.Value, velocity.Z)
					else
						humanoid:ChangeState(Enum.HumanoidStateType.Jumping)
					end
				end
			end))

			w, s, a, d = inputService:IsKeyDown(Enum.KeyCode.W) and -1 or 0, inputService:IsKeyDown(Enum.KeyCode.S) and 1 or 0, inputService:IsKeyDown(Enum.KeyCode.A) and -1 or 0, inputService:IsKeyDown(Enum.KeyCode.D) and 1 or 0
			for _, v in {'InputBegan', 'InputEnded'} do
				Speed:Clean(inputService[v]:Connect(function(input)
					if not inputService:GetFocusedTextBox() then
						if input.KeyCode == Enum.KeyCode.W then
							w = v == 'InputBegan' and -1 or 0
						elseif input.KeyCode == Enum.KeyCode.S then
							s = v == 'InputBegan' and 1 or 0
						elseif input.KeyCode == Enum.KeyCode.A then
							a = v == 'InputBegan' and -1 or 0
						elseif input.KeyCode == Enum.KeyCode.D then
							d = v == 'InputBegan' and 1 or 0
						end
					end
				end))
			end
		else
			pcall(function()
				runService:UnbindFromRenderStep('VapeSpeedController')
			end)
			restore_controller_speed()
			if Options.WalkSpeed then
				local _, humanoid = resolve_character()
				if humanoid then
					humanoid.WalkSpeed = Options.WalkSpeed
				end
			end
			Options.WalkSpeed = nil
			Options.SpeedValue = nil
		end
	end,
	ExtraText = function()
		return Mode.Value
	end,
	Tooltip = 'Increases your movement with various methods.'
})
Mode = Speed:CreateDropdown({
	Name = 'Mode',
	List = SpeedMethodList,
	Function = function(val)
		Options.WallCheck.Object.Visible = val == 'CFrame' or val == 'TP'
		Options.TPFrequency.Object.Visible = val == 'TP'
		Options.PulseLength.Object.Visible = val == 'Pulse'
		Options.PulseDelay.Object.Visible = val == 'Pulse'
		if Speed.Enabled then
			Speed:Toggle()
			Speed:Toggle()
		end
	end,
	Tooltip = 'Velocity - Uses smooth physics based movement\nImpulse - Same as velocity while using forces instead\nCFrame - Directly adjusts the position of the root\nTP - Large teleports within intervals\nPulse - Controllable bursts of speed\nWalkSpeed - The classic mode of speed, usually detected on most games.'
})
Options = {
	MoveMethod = Speed:CreateDropdown({
		Name = 'Move Mode',
		List = {'MoveDirection', 'Direct'},
		Tooltip = 'MoveDirection - Uses the games input vector for movement\nDirect - Directly calculate our own input vector'
	}),
	Value = Speed:CreateSlider({
		Name = 'Speed',
		Min = MIN_MULTIPLIER,
		Max = MAX_MULTIPLIER,
		Default = 1,
		Decimal = 10,
		Function = function(val)
			if val < MIN_MULTIPLIER or val > MAX_MULTIPLIER then
				Options.Value:SetValue(MIN_MULTIPLIER)
			end
		end,
		Suffix = 'x'
	}),
	TPFrequency = Speed:CreateSlider({
		Name = 'TP Frequency',
		Min = 0,
		Max = 1,
		Decimal = 100,
		Darker = true,
		Visible = false,
		Suffix = function(val)
			return val == 1 and 'second' or 'seconds'
		end
	}),
	PulseLength = Speed:CreateSlider({
		Name = 'Pulse Length',
		Min = 0,
		Max = 1,
		Decimal = 100,
		Darker = true,
		Visible = false,
		Suffix = function(val)
			return val == 1 and 'second' or 'seconds'
		end
	}),
	PulseDelay = Speed:CreateSlider({
		Name = 'Pulse Delay',
		Min = 0,
		Max = 1,
		Decimal = 100,
		Darker = true,
		Visible = false,
		Suffix = function(val)
			return val == 1 and 'second' or 'seconds'
		end
	}),
	WallCheck = Speed:CreateToggle({
		Name = 'Wall Check',
		Default = true,
		Darker = true,
		Visible = false
	}),
	TPTiming = os.clock(),
	rayCheck = RaycastParams.new()
}
Options.rayCheck.RespectCanCollide = true
CustomProperties = Speed:CreateToggle({
	Name = 'Custom Properties',
	Function = function()
		if Speed.Enabled then
			Speed:Toggle()
			Speed:Toggle()
		end
	end,
	Default = true
})
AutoJump = Speed:CreateToggle({
	Name = 'AutoJump',
	Function = function(callback)
		AutoJumpCustom.Object.Visible = callback
	end
})
AutoJumpCustom = Speed:CreateToggle({
	Name = 'Custom Jump',
	Function = function(callback)
		AutoJumpValue.Object.Visible = callback
	end,
	Tooltip = 'Allows you to adjust the jump power',
	Darker = true,
	Visible = false
})
AutoJumpValue = Speed:CreateSlider({
	Name = 'Jump Power',
	Min = 1,
	Max = 50,
	Default = 30,
	Darker = true,
	Visible = false
})
