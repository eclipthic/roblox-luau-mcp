-- Roblox Luau Helper MCP: unified menu (ESP + Aimbot + Fly + Godmode)
-- Client-side executor script. Server-side validation/game scripts may override client changes.
-- Controls: Insert = show/hide menu, RightShift = ESP, hold CapsLock = aim (if Aimbot on), F = fly toggle, G = godmode toggle.
-- HONEST LIMIT (godmode): server-authoritative damage is replicated down; local healing/ForceField
-- does not stop server-calculated bullet damage/death in most games.

local function sharedEnv()
    if type(getgenv) == "function" then
        return getgenv()
    end
    return _G
end
local shared = sharedEnv()
for _, key in ipairs({
    "RBX_LUAU_MCP_MENU_Cleanup",
    "RBX_LUAU_MCP_ESP_Cleanup",
    "RBX_LUAU_MCP_AIMBOT_Cleanup",
    "RBX_LUAU_MCP_FLY_Cleanup",
    "RBX_LUAU_MCP_GODMODE_Cleanup",
    "RBX_LUAU_MCP_WALLSHOOT_Cleanup",
    "RBX_LUAU_MCP_SNAPFIRE_Cleanup",
    "RBX_LUAU_MCP_AMMO_Cleanup",
}) do
    if type(shared[key]) == "function" then
        pcall(shared[key])
    end
end

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local localPlayer = Players.LocalPlayer

-- Shared state (menu toggles/sliders read and write this table).
local S = {
    esp = true,
    aim = true,
    fly = false,
    god = false,
    wall = true,
    silent = true,
    ammo = true,
    aimFov = 180,
    aimSmooth = 0.25,
    flySpeed = 60,
}

local cleaned = false
local conns = {}

local function track(conn)
    table.insert(conns, conn)
    return conn
end

local function disconnectAll()
    for _, conn in ipairs(conns) do
        conn:Disconnect()
    end
    table.clear(conns)
end

-- ---------------------------------------------------------------------------
-- ESP (GUI renderer, boxes anchored Head -> HumanoidRootPart feet)
-- ---------------------------------------------------------------------------

local ESP_CONFIG = {
    maxDistance = 1000,
    teamCheck = true,
    boxColor = Color3.fromRGB(255, 59, 48),
    showName = true,
    showDistance = true,
    showHealth = true,
    textSize = 14,
}

local espEntries = {}
local espGui = nil
do
    local playerGui = localPlayer:FindFirstChild("PlayerGui") or localPlayer:WaitForChild("PlayerGui", 5)
    if not playerGui then
        error("PlayerGui is unavailable", 0)
    end
    espGui = Instance.new("ScreenGui")
    espGui.Name = "RBX_LUAU_MCP_ESP"
    espGui.IgnoreGuiInset = true
    espGui.ResetOnSpawn = false
    espGui.DisplayOrder = 999
    espGui.Parent = playerGui
end

local function espNewLabel()
    local label = Instance.new("TextLabel")
    label.BackgroundTransparency = 1
    label.AnchorPoint = Vector2.new(0.5, 0)
    label.TextColor3 = Color3.fromRGB(255, 255, 255)
    label.TextStrokeTransparency = 0
    label.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
    label.Font = Enum.Font.Code
    label.TextSize = ESP_CONFIG.textSize
    label.TextXAlignment = Enum.TextXAlignment.Center
    label.Size = UDim2.fromOffset(260, ESP_CONFIG.textSize + 6)
    label.Visible = false
    label.Parent = espGui
    return label
end

local function espCreateEntry()
    local box = Instance.new("Frame")
    box.BackgroundTransparency = 1
    box.BorderSizePixel = 0
    box.Visible = false
    box.Parent = espGui
    local stroke = Instance.new("UIStroke")
    stroke.Color = ESP_CONFIG.boxColor
    stroke.Thickness = 1
    stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    stroke.Parent = box
    local nameLabel = espNewLabel()
    local infoLabel = espNewLabel()
    return {
        box = box,
        name = nameLabel,
        info = infoLabel,
        hide = function()
            box.Visible = false
            nameLabel.Visible = false
            infoLabel.Visible = false
        end,
        destroy = function()
            box:Destroy()
            nameLabel:Destroy()
            infoLabel:Destroy()
        end,
    }
end

local function espDestroyEntry(player)
    local entry = espEntries[player]
    if not entry then
        return
    end
    espEntries[player] = nil
    entry.destroy()
end

local function espHideAll()
    for _, entry in pairs(espEntries) do
        entry.hide()
    end
end

local function espRefreshEntry(player, entry, cam)
    if player == localPlayer then
        entry.hide()
        return
    end
    if ESP_CONFIG.teamCheck and player.Team ~= nil and player.Team == localPlayer.Team then
        entry.hide()
        return
    end
    local character = player.Character
    local humanoid = character and character:FindFirstChildOfClass("Humanoid")
    local root = character and (character:FindFirstChild("HumanoidRootPart") or character.PrimaryPart)
    if not character or not humanoid or not root or humanoid.Health <= 0 then
        entry.hide()
        return
    end
    local distance = (cam.CFrame.Position - root.Position).Magnitude
    if distance > ESP_CONFIG.maxDistance then
        entry.hide()
        return
    end
    local head = character:FindFirstChild("Head")
    local topPos = head and (head.Position + Vector3.new(0, 0.6, 0)) or (root.Position + Vector3.new(0, 2.9, 0))
    local bottomPos = root.Position - Vector3.new(0, 2.9, 0)
    local topScreen = cam:WorldToViewportPoint(topPos)
    local bottomScreen = cam:WorldToViewportPoint(bottomPos)
    if topScreen.Z <= 0 or bottomScreen.Z <= 0 then
        entry.hide()
        return
    end
    local height = math.abs(bottomScreen.Y - topScreen.Y)
    if height < 4 then
        entry.hide()
        return
    end
    local width = math.clamp(height * 0.55, 8, 2000)
    local left = topScreen.X - width * 0.5
    local topY = math.min(topScreen.Y, bottomScreen.Y)
    local centerX = left + width * 0.5
    local infoParts = {}
    if ESP_CONFIG.showDistance then
        table.insert(infoParts, string.format("%dm", math.floor(distance + 0.5)))
    end
    if ESP_CONFIG.showHealth then
        table.insert(infoParts, string.format("%d HP", math.floor(humanoid.Health + 0.5)))
    end
    local infoText = table.concat(infoParts, " | ")
    entry.box.Position = UDim2.fromOffset(math.floor(left), math.floor(topY))
    entry.box.Size = UDim2.fromOffset(math.floor(width), math.floor(height))
    entry.box.Visible = true
    entry.name.Text = player.DisplayName
    entry.name.Position = UDim2.fromOffset(math.floor(centerX), math.floor(topY - ESP_CONFIG.textSize - 6))
    entry.name.Visible = ESP_CONFIG.showName
    entry.info.Text = infoText
    entry.info.Position = UDim2.fromOffset(math.floor(centerX), math.floor(topY + height + 4))
    entry.info.Visible = #infoText > 0
end

local function espRender()
    if not S.esp then
        return
    end
    local cam = workspace.CurrentCamera
    if not cam then
        espHideAll()
        return
    end
    for _, player in ipairs(Players:GetPlayers()) do
        local entry = espEntries[player]
        if not entry then
            entry = espCreateEntry()
            espEntries[player] = entry
        end
        espRefreshEntry(player, entry, cam)
    end
end

track(Players.PlayerRemoving:Connect(function(player)
    espDestroyEntry(player)
end))

-- ---------------------------------------------------------------------------
-- Aimbot (camera only; hold CapsLock while Aimbot toggle is on)
-- ---------------------------------------------------------------------------

local AIM_CONFIG = {
    maxDistance = 1000,
    teamCheck = true,
    visibilityCheck = true,
}

local windowFocused = true

track(UserInputService.WindowFocused:Connect(function()
    windowFocused = true
end))
track(UserInputService.WindowFocusReleased:Connect(function()
    windowFocused = false
end))

local function aimGetTargetPosition(player)
    local character = player.Character
    if not character then
        return nil, nil
    end
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    if not humanoid or humanoid.Health <= 0 then
        return nil, nil
    end
    local part = character:FindFirstChild("Head") or character:FindFirstChild("HumanoidRootPart")
    if not part then
        return nil, nil
    end
    return part.Position, character
end

local function aimHasLineOfSight(targetCharacter, targetPosition, cam)
    if not AIM_CONFIG.visibilityCheck then
        return true
    end
    local origin = cam.CFrame.Position
    local delta = targetPosition - origin
    if delta.Magnitude < 0.001 then
        return true
    end
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.IgnoreWater = true
    local localCharacter = localPlayer.Character
    if localCharacter then
        params.FilterDescendantsInstances = { localCharacter }
    else
        params.FilterDescendantsInstances = {}
    end
    local result = workspace:Raycast(origin, delta, params)
    if not result or not result.Instance then
        return true
    end
    return result.Instance:IsDescendantOf(targetCharacter)
end

local function aimFindTarget(cam)
    local viewport = cam.ViewportSize
    local centerX = viewport.X * 0.5
    local centerY = viewport.Y * 0.5
    local bestPosition = nil
    local bestScore = math.huge
    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= localPlayer then
            local sameTeam = AIM_CONFIG.teamCheck and player.Team ~= nil and player.Team == localPlayer.Team
            if not sameTeam then
                local targetPosition, targetCharacter = aimGetTargetPosition(player)
                if targetPosition and targetCharacter then
                    local distance = (cam.CFrame.Position - targetPosition).Magnitude
                    if distance <= AIM_CONFIG.maxDistance then
                        local screenPosition, onScreen = cam:WorldToViewportPoint(targetPosition)
                        if onScreen and screenPosition.Z > 0 and aimHasLineOfSight(targetCharacter, targetPosition, cam) then
                            local dx = screenPosition.X - centerX
                            local dy = screenPosition.Y - centerY
                            local score = math.sqrt(dx * dx + dy * dy)
                            if score <= S.aimFov and score < bestScore then
                                bestScore = score
                                bestPosition = targetPosition
                            end
                        end
                    end
                end
            end
        end
    end
    return bestPosition
end

local function aimRenderStep(dt)
    if not S.aim or not windowFocused then
        return
    end
    if UserInputService:GetFocusedTextBox() then
        return
    end
    if not UserInputService:IsKeyDown(Enum.KeyCode.CapsLock) then
        return
    end
    local cam = workspace.CurrentCamera
    if not cam then
        return
    end
    local targetPosition = aimFindTarget(cam)
    if not targetPosition then
        return
    end
    local camPosition = cam.CFrame.Position
    if (targetPosition - camPosition).Magnitude < 0.001 then
        return
    end
    local desired = CFrame.lookAt(camPosition, targetPosition)
    local alpha = 1 - (1 - S.aimSmooth) ^ (dt * 60)
    alpha = math.clamp(alpha, 0, 1)
    cam.CFrame = cam.CFrame:Lerp(desired, alpha)
end

-- ---------------------------------------------------------------------------
-- Fly (Attachment + LinearVelocity + AlignOrientation; F toggles via state)
-- ---------------------------------------------------------------------------

local flyCurrentCharacter = nil
local flyAttachment = nil
local flyLinearVelocity = nil
local flyAlignOrientation = nil

local function flySetPlatformStand(character, value)
    if not character or not character.Parent then
        return
    end
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    if humanoid then
        humanoid.PlatformStand = value
    end
end

local function flyReleaseCurrent()
    if flyCurrentCharacter then
        flySetPlatformStand(flyCurrentCharacter, false)
    end
    if flyAlignOrientation then
        flyAlignOrientation:Destroy()
        flyAlignOrientation = nil
    end
    if flyLinearVelocity then
        flyLinearVelocity:Destroy()
        flyLinearVelocity = nil
    end
    if flyAttachment then
        flyAttachment:Destroy()
        flyAttachment = nil
    end
    flyCurrentCharacter = nil
end

local function flyBuildFor(character)
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    local root = character:FindFirstChild("HumanoidRootPart")
    if not humanoid or not root or humanoid.Health <= 0 then
        return false
    end
    humanoid.PlatformStand = true

    flyAttachment = Instance.new("Attachment")
    flyAttachment.Name = "RBX_LUAU_MCP_FlyAttachment"
    flyAttachment.Parent = root

    flyLinearVelocity = Instance.new("LinearVelocity")
    flyLinearVelocity.Attachment0 = flyAttachment
    flyLinearVelocity.RelativeTo = Enum.ActuatorRelativeTo.World
    flyLinearVelocity.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
    flyLinearVelocity.VectorVelocity = Vector3.new(0, 0, 0)
    flyLinearVelocity.MaxForce = 1000000
    flyLinearVelocity.Parent = root

    flyAlignOrientation = Instance.new("AlignOrientation")
    flyAlignOrientation.Mode = Enum.OrientationAlignmentMode.OneAttachment
    flyAlignOrientation.Attachment0 = flyAttachment
    flyAlignOrientation.CFrame = root.CFrame
    flyAlignOrientation.MaxTorque = 1000000
    flyAlignOrientation.Responsiveness = 100
    flyAlignOrientation.Parent = root

    flyCurrentCharacter = character
    return true
end

local function flyRenderStep()
    if not S.fly then
        if flyCurrentCharacter ~= nil then
            flyReleaseCurrent()
        end
        return
    end
    local character = localPlayer.Character
    if not character then
        flyReleaseCurrent()
        return
    end
    if character ~= flyCurrentCharacter or not flyAttachment or not flyAttachment.Parent or not flyLinearVelocity or not flyAlignOrientation then
        flyReleaseCurrent()
        if not flyBuildFor(character) then
            return
        end
    end
    local cam = workspace.CurrentCamera
    if not cam then
        return
    end
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    local root = character:FindFirstChild("HumanoidRootPart")
    if not humanoid or not root or humanoid.Health <= 0 then
        flyReleaseCurrent()
        return
    end
    if not humanoid.PlatformStand then
        humanoid.PlatformStand = true
    end

    local direction = Vector3.new(0, 0, 0)
    if not UserInputService:GetFocusedTextBox() then
        local look = cam.CFrame.LookVector
        local right = cam.CFrame.RightVector
        if UserInputService:IsKeyDown(Enum.KeyCode.W) then
            direction += look
        end
        if UserInputService:IsKeyDown(Enum.KeyCode.S) then
            direction -= look
        end
        if UserInputService:IsKeyDown(Enum.KeyCode.D) then
            direction += right
        end
        if UserInputService:IsKeyDown(Enum.KeyCode.A) then
            direction -= right
        end
        if UserInputService:IsKeyDown(Enum.KeyCode.Space) then
            direction += Vector3.new(0, 1, 0)
        end
        if UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) then
            direction -= Vector3.new(0, 1, 0)
        end
    end
    if direction.Magnitude > 0 then
        direction = direction.Unit
    end

    flyLinearVelocity.VectorVelocity = direction * S.flySpeed
    flyAlignOrientation.CFrame = CFrame.lookAt(root.Position, root.Position + cam.CFrame.LookVector)
end

-- ---------------------------------------------------------------------------
-- Godmode (best-effort client heal loop + client ForceField; see header note)
-- ---------------------------------------------------------------------------

local godCreatedForceField = nil

local function godApply()
    local character = localPlayer.Character
    if not character or not character.Parent then
        godCreatedForceField = nil
        return
    end
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    if humanoid and humanoid.Health > 0 then
        humanoid.Health = humanoid.MaxHealth
    end
    if godCreatedForceField ~= nil and godCreatedForceField.Parent ~= character then
        godCreatedForceField = nil
    end
    if godCreatedForceField == nil and not character:FindFirstChildOfClass("ForceField") then
        local forceField = Instance.new("ForceField")
        forceField.Parent = character
        godCreatedForceField = forceField
    end
end

local function godRemoveForceField()
    if godCreatedForceField ~= nil then
        godCreatedForceField:Destroy()
        godCreatedForceField = nil
    end
end

-- ---------------------------------------------------------------------------
-- Wall Shoot (CanQuery=false on map parts so client raycasts pass through;
-- character parts stay queryable). Server-validated shots are unaffected.
-- ---------------------------------------------------------------------------

local wallChangedParts = {}

local function wallCharacterSet()
    local set = {}
    for _, player in ipairs(Players:GetPlayers()) do
        local character = player.Character
        if character then
            set[character] = true
        end
    end
    return set
end

local function wallIsCharacterPart(part, charSet)
    local current = part
    local guard = 0
    while current ~= nil and current ~= workspace and guard < 16 do
        if charSet[current] then
            return true
        end
        current = current.Parent
        guard = guard + 1
    end
    return false
end

local function wallScan()
    local charSet = wallCharacterSet()
    for part in pairs(wallChangedParts) do
        if part.Parent == nil then
            wallChangedParts[part] = nil
        end
    end
    for _, descendant in ipairs(workspace:GetDescendants()) do
        if descendant:IsA("BasePart") and descendant.CanQuery then
            if not wallIsCharacterPart(descendant, charSet) then
                descendant.CanQuery = false
                wallChangedParts[descendant] = true
            end
        end
    end
end

local function wallRestoreAll()
    for part in pairs(wallChangedParts) do
        if part.Parent ~= nil then
            part.CanQuery = true
        end
    end
    table.clear(wallChangedParts)
end

-- ---------------------------------------------------------------------------
-- Silent Aim (snap camera to target only inside weapon Activated handlers,
-- restore right after). Works only if the gun reads camera synchronously.
-- ---------------------------------------------------------------------------

local SNAP_FOV = 300
local SNAP_MAX_DISTANCE = 1000
local snapHooked = {}
local snapOriginals = {}

local function snapFindTarget()
    local cam = workspace.CurrentCamera
    if not cam then
        return nil, nil
    end
    local viewport = cam.ViewportSize
    local centerX = viewport.X * 0.5
    local centerY = viewport.Y * 0.5
    local bestPosition = nil
    local bestScore = math.huge
    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= localPlayer then
            local sameTeam = player.Team ~= nil and player.Team == localPlayer.Team
            if not sameTeam then
                local character = player.Character
                local humanoid = character and character:FindFirstChildOfClass("Humanoid")
                local part = character and (character:FindFirstChild("Head") or character:FindFirstChild("HumanoidRootPart"))
                if humanoid and humanoid.Health > 0 and part then
                    local targetPosition = part.Position
                    local distance = (cam.CFrame.Position - targetPosition).Magnitude
                    if distance <= SNAP_MAX_DISTANCE then
                        local screenPosition, onScreen = cam:WorldToViewportPoint(targetPosition)
                        if onScreen and screenPosition.Z > 0 then
                            local dx = screenPosition.X - centerX
                            local dy = screenPosition.Y - centerY
                            local score = math.sqrt(dx * dx + dy * dy)
                            if score <= SNAP_FOV and score < bestScore then
                                bestScore = score
                                bestPosition = targetPosition
                            end
                        end
                    end
                end
            end
        end
    end
    return bestPosition, cam
end

local function snapMakeWrapper(originalFn)
    return function(...)
        if not S.silent or not windowFocused then
            return originalFn(...)
        end
        if UserInputService:GetFocusedTextBox() then
            return originalFn(...)
        end
        local targetPosition, cam = snapFindTarget()
        if not targetPosition or not cam then
            return originalFn(...)
        end
        local camPosition = cam.CFrame.Position
        if (targetPosition - camPosition).Magnitude < 0.001 then
            return originalFn(...)
        end
        local savedCFrame = cam.CFrame
        cam.CFrame = CFrame.lookAt(camPosition, targetPosition)
        local results = table.pack(pcall(originalFn, ...))
        cam.CFrame = savedCFrame
        if results[1] then
            return table.unpack(results, 2, results.n)
        end
        error(results[2])
    end
end

local function snapHookTool(tool)
    local okConnections, connections = pcall(function()
        return getconnections(tool.Activated)
    end)
    if not okConnections or type(connections) ~= "table" then
        return
    end
    for _, connection in ipairs(connections) do
        local fn = connection.Function
        if type(fn) == "function" and not snapHooked[fn] then
            local wrapper = snapMakeWrapper(fn)
            local okHook, original = pcall(function()
                return hookfunction(fn, wrapper)
            end)
            if okHook then
                snapHooked[fn] = wrapper
                snapOriginals[wrapper] = original
            end
        end
    end
end

local function snapScanTools()
    local character = localPlayer.Character
    if character then
        for _, child in ipairs(character:GetChildren()) do
            if child:IsA("Tool") then
                snapHookTool(child)
            end
        end
    end
    local backpack = localPlayer:FindFirstChild("Backpack")
    if backpack then
        for _, child in ipairs(backpack:GetChildren()) do
            if child:IsA("Tool") then
                snapHookTool(child)
            end
        end
    end
end

-- ---------------------------------------------------------------------------
-- Ammo + Rapid Fire (attribute/value spoof per Tool + Activate macro on guns)
-- Server-validated ammo/fire-rate overrides this; best-effort client-side.
-- ---------------------------------------------------------------------------

local AMMO_GUN_NAMES = {
    Revolver = true,
    Sniper = true,
    Minigun = true,
    Handgun = true,
    ["Assault Rifle"] = true,
    ["Burst Rifle"] = true,
    Uzi = true,
    Shotgun = true,
    Shorty = true,
    ["Energy Pistols"] = true,
    ["Energy Rifle"] = true,
    ["Paintball Gun"] = true,
    Flamethrower = true,
    Spray = true,
    Wildcat = true,
    Exogun = true,
    ["Freeze Ray"] = true,
    ["Glass Cannon"] = true,
    ["Grenade Launcher"] = true,
}

local ammoOrigAttrs = {}
local ammoOrigValues = {}
local ammoLastMacroAt = 0

local function ammoIsAmmoKey(lowerName)
    return string.find(lowerName, "ammo", 1, true)
        or string.find(lowerName, "magazine", 1, true)
        or string.find(lowerName, "reserve", 1, true)
        or string.find(lowerName, "clip", 1, true)
        or string.find(lowerName, "bullets", 1, true)
end

local function ammoSpoofTool(tool)
    local okAttrs, attrs = pcall(function()
        return tool:GetAttributes()
    end)
    if okAttrs and type(attrs) == "table" then
        ammoOrigAttrs[tool] = ammoOrigAttrs[tool] or {}
        for key, value in pairs(attrs) do
            if type(value) == "number" then
                local lk = string.lower(tostring(key))
                local newValue = nil
                if ammoIsAmmoKey(lk) then
                    newValue = 9999
                elseif string.find(lk, "firerate", 1, true) or string.find(lk, "rpm", 1, true) then
                    newValue = value < 2 and 0.01 or 9999
                elseif string.find(lk, "cooldown", 1, true) or string.find(lk, "firedelay", 1, true) or lk == "delay" then
                    newValue = 0.01
                elseif string.find(lk, "reload", 1, true) and string.find(lk, "time", 1, true) then
                    newValue = 0.01
                end
                if newValue ~= nil and value ~= newValue then
                    if ammoOrigAttrs[tool][key] == nil then
                        ammoOrigAttrs[tool][key] = value
                    end
                    tool:SetAttribute(key, newValue)
                end
            end
        end
    end
    for _, descendant in ipairs(tool:GetDescendants()) do
        if descendant:IsA("IntValue") or descendant:IsA("NumberValue") then
            local ln = string.lower(descendant.Name)
            local newValue = nil
            if ammoIsAmmoKey(ln) then
                newValue = 9999
            elseif string.find(ln, "cooldown", 1, true) then
                newValue = 0
            end
            if newValue ~= nil and descendant.Value ~= newValue then
                if ammoOrigValues[descendant] == nil then
                    ammoOrigValues[descendant] = descendant.Value
                end
                descendant.Value = newValue
            end
        end
    end
end

local function ammoRestoreAll()
    for tool, keys in pairs(ammoOrigAttrs) do
        if tool.Parent ~= nil then
            for key, value in pairs(keys) do
                pcall(function()
                    tool:SetAttribute(key, value)
                end)
            end
        end
    end
    table.clear(ammoOrigAttrs)
    for valueObject, value in pairs(ammoOrigValues) do
        if valueObject.Parent ~= nil then
            pcall(function()
                valueObject.Value = value
            end)
        end
    end
    table.clear(ammoOrigValues)
end

local function ammoCollectTools()
    local tools = {}
    local character = localPlayer.Character
    if character then
        for _, child in ipairs(character:GetChildren()) do
            if child:IsA("Tool") then
                table.insert(tools, child)
            end
        end
    end
    local backpack = localPlayer:FindFirstChild("Backpack")
    if backpack then
        for _, child in ipairs(backpack:GetChildren()) do
            if child:IsA("Tool") then
                table.insert(tools, child)
            end
        end
    end
    return tools
end

local function ammoEquippedGun()
    local character = localPlayer.Character
    if not character then
        return nil
    end
    for _, child in ipairs(character:GetChildren()) do
        if child:IsA("Tool") and AMMO_GUN_NAMES[child.Name] then
            return child
        end
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- Menu GUI
-- ---------------------------------------------------------------------------

local menuGui = Instance.new("ScreenGui")
menuGui.Name = "RBX_LUAU_MCP_Menu"
menuGui.ResetOnSpawn = false
menuGui.DisplayOrder = 2000
menuGui.Parent = localPlayer:WaitForChild("PlayerGui", 5) or localPlayer.PlayerGui

local mainFrame = Instance.new("Frame")
mainFrame.Name = "Main"
mainFrame.Size = UDim2.fromOffset(280, 455)
mainFrame.Position = UDim2.fromOffset(24, 120)
mainFrame.BackgroundColor3 = Color3.fromRGB(22, 22, 26)
mainFrame.BackgroundTransparency = 0.05
mainFrame.BorderSizePixel = 0
mainFrame.Active = true
mainFrame.ClipsDescendants = true
mainFrame.Parent = menuGui
local mainCorner = Instance.new("UICorner")
mainCorner.CornerRadius = UDim.new(0, 8)
mainCorner.Parent = mainFrame
local mainStroke = Instance.new("UIStroke")
mainStroke.Color = Color3.fromRGB(70, 70, 82)
mainStroke.Thickness = 1
mainStroke.Parent = mainFrame

local titleBar = Instance.new("Frame")
titleBar.Name = "TitleBar"
titleBar.Size = UDim2.new(1, 0, 0, 34)
titleBar.BackgroundColor3 = Color3.fromRGB(34, 34, 42)
titleBar.BorderSizePixel = 0
titleBar.Active = true
titleBar.Parent = mainFrame

local titleLabel = Instance.new("TextLabel")
titleLabel.BackgroundTransparency = 1
titleLabel.Size = UDim2.new(1, -44, 1, 0)
titleLabel.Position = UDim2.fromOffset(10, 0)
titleLabel.Font = Enum.Font.Code
titleLabel.TextSize = 15
titleLabel.TextColor3 = Color3.fromRGB(255, 255, 255)
titleLabel.TextXAlignment = Enum.TextXAlignment.Left
titleLabel.Text = "RBX_LUAU_MCP  -  MENU"
titleLabel.Parent = titleBar

local minimizeButton = Instance.new("TextButton")
minimizeButton.Name = "Minimize"
minimizeButton.Size = UDim2.fromOffset(34, 34)
minimizeButton.Position = UDim2.new(1, -34, 0, 0)
minimizeButton.BackgroundTransparency = 1
minimizeButton.Font = Enum.Font.Code
minimizeButton.TextSize = 18
minimizeButton.TextColor3 = Color3.fromRGB(200, 200, 210)
minimizeButton.Text = "-"
minimizeButton.AutoButtonColor = false
minimizeButton.Parent = titleBar

local bodyFrame = Instance.new("Frame")
bodyFrame.Name = "Body"
bodyFrame.Size = UDim2.new(1, 0, 1, -34)
bodyFrame.Position = UDim2.fromOffset(0, 34)
bodyFrame.BackgroundTransparency = 1
bodyFrame.BorderSizePixel = 0
bodyFrame.Parent = mainFrame

local EXPANDED_HEIGHT = 455
local minimized = false
track(minimizeButton.MouseButton1Click:Connect(function()
    minimized = not minimized
    bodyFrame.Visible = not minimized
    mainFrame.Size = UDim2.fromOffset(280, minimized and 34 or EXPANDED_HEIGHT)
    minimizeButton.Text = minimized and "+" or "-"
end))

-- Window dragging via the title bar.
local draggingWindow = false
local dragStartPos = nil
local frameStartPos = nil
track(titleBar.InputBegan:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 then
        draggingWindow = true
        dragStartPos = input.Position
        frameStartPos = mainFrame.Position
    end
end))
track(UserInputService.InputEnded:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 then
        draggingWindow = false
    end
end))
track(UserInputService.InputChanged:Connect(function(input)
    if draggingWindow and input.UserInputType == Enum.UserInputType.MouseMovement and dragStartPos and frameStartPos then
        local deltaX = input.Position.X - dragStartPos.X
        local deltaY = input.Position.Y - dragStartPos.Y
        mainFrame.Position = UDim2.new(
            frameStartPos.X.Scale,
            frameStartPos.X.Offset + deltaX,
            frameStartPos.Y.Scale,
            frameStartPos.Y.Offset + deltaY
        )
    end
end))

local menuUpdaters = {}

local function refreshMenu()
    for _, updater in ipairs(menuUpdaters) do
        updater()
    end
end

local function makeToggle(yOffset, labelText, getState, setState)
    local button = Instance.new("TextButton")
    button.Name = labelText
    button.Size = UDim2.fromOffset(248, 30)
    button.Position = UDim2.fromOffset(16, yOffset)
    button.Font = Enum.Font.Code
    button.TextSize = 14
    button.TextColor3 = Color3.fromRGB(255, 255, 255)
    button.AutoButtonColor = false
    button.Text = labelText
    button.Parent = bodyFrame
    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 6)
    corner.Parent = button
    local function update()
        local on = getState() == true
        button.BackgroundColor3 = on and Color3.fromRGB(0, 140, 70) or Color3.fromRGB(55, 55, 62)
        button.Text = labelText .. (on and "  [ON]" or "  [OFF]")
    end
    track(button.MouseButton1Click:Connect(function()
        setState(not getState())
        update()
    end))
    table.insert(menuUpdaters, update)
    update()
    return button
end

local function makeSlider(yOffset, labelText, minimum, maximum, getValue, setValue, formatValue)
    local label = Instance.new("TextLabel")
    label.BackgroundTransparency = 1
    label.Size = UDim2.fromOffset(248, 16)
    label.Position = UDim2.fromOffset(16, yOffset)
    label.Font = Enum.Font.Code
    label.TextSize = 12
    label.TextColor3 = Color3.fromRGB(190, 190, 200)
    label.TextXAlignment = Enum.TextXAlignment.Left
    label.Text = labelText
    label.Parent = bodyFrame

    local trackFrame = Instance.new("Frame")
    trackFrame.Name = labelText .. "Track"
    trackFrame.Size = UDim2.fromOffset(248, 14)
    trackFrame.Position = UDim2.fromOffset(16, yOffset + 18)
    trackFrame.BackgroundColor3 = Color3.fromRGB(50, 50, 58)
    trackFrame.BorderSizePixel = 0
    trackFrame.Active = true
    trackFrame.Parent = bodyFrame
    local trackCorner = Instance.new("UICorner")
    trackCorner.CornerRadius = UDim.new(0, 7)
    trackCorner.Parent = trackFrame

    local knob = Instance.new("Frame")
    knob.Name = "Knob"
    knob.Size = UDim2.fromOffset(16, 14)
    knob.BackgroundColor3 = Color3.fromRGB(255, 59, 48)
    knob.BorderSizePixel = 0
    knob.Parent = trackFrame
    local knobCorner = Instance.new("UICorner")
    knobCorner.CornerRadius = UDim.new(0, 7)
    knobCorner.Parent = knob

    local function alphaFromValue(value)
        return math.clamp((value - minimum) / math.max(0.0001, maximum - minimum), 0, 1)
    end

    local function update()
        local value = getValue()
        label.Text = labelText .. ": " .. formatValue(value)
        local trackWidth = trackFrame.AbsoluteSize.X
        if trackWidth > 16 then
            knob.Position = UDim2.fromOffset(math.floor(alphaFromValue(value) * (trackWidth - 16)), 0)
        end
    end

    local draggingSlider = false
    local function applyInput(input)
        local trackWidth = trackFrame.AbsoluteSize.X
        if trackWidth <= 0 then
            return
        end
        local alpha = math.clamp((input.Position.X - trackFrame.AbsolutePosition.X) / trackWidth, 0, 1)
        setValue(minimum + alpha * (maximum - minimum))
        update()
    end
    track(trackFrame.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 then
            draggingSlider = true
            applyInput(input)
        end
    end))
    track(UserInputService.InputChanged:Connect(function(input)
        if draggingSlider and input.UserInputType == Enum.UserInputType.MouseMovement then
            applyInput(input)
        end
    end))
    track(UserInputService.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 then
            draggingSlider = false
        end
    end))

    table.insert(menuUpdaters, update)
    task.defer(update)
    return trackFrame
end

makeToggle(12, "ESP", function()
    return S.esp
end, function(value)
    S.esp = value
    if not value then
        espHideAll()
    end
end)
makeToggle(48, "Aimbot (hold CapsLock)", function()
    return S.aim
end, function(value)
    S.aim = value
end)
makeToggle(84, "Fly (F)", function()
    return S.fly
end, function(value)
    S.fly = value
end)
makeToggle(120, "Godmode (G)", function()
    return S.god
end, function(value)
    S.god = value
    if not value then
        godRemoveForceField()
    end
end)
makeToggle(156, "Wall Shoot (V)", function()
    return S.wall
end, function(value)
    S.wall = value
    if not value then
        wallRestoreAll()
    else
        wallScan()
    end
end)
makeToggle(192, "Silent Aim (T)", function()
    return S.silent
end, function(value)
    S.silent = value
end)
makeToggle(228, "Ammo+Rapid (H)", function()
    return S.ammo
end, function(value)
    S.ammo = value
    if not value then
        ammoRestoreAll()
    end
end)

makeSlider(264, "Aim FOV", 50, 400, function()
    return S.aimFov
end, function(value)
    S.aimFov = math.floor(value + 0.5)
end, function(value)
    return tostring(math.floor(value))
end)
makeSlider(304, "Aim smoothing", 0.05, 1, function()
    return S.aimSmooth
end, function(value)
    S.aimSmooth = value
end, function(value)
    return string.format("%.2f", value)
end)
makeSlider(344, "Fly speed", 10, 300, function()
    return S.flySpeed
end, function(value)
    S.flySpeed = math.floor(value + 0.5)
end, function(value)
    return tostring(math.floor(value))
end)

local hintsLabel = Instance.new("TextLabel")
hintsLabel.BackgroundTransparency = 1
hintsLabel.Size = UDim2.fromOffset(248, 16)
hintsLabel.Position = UDim2.fromOffset(16, 386)
hintsLabel.Font = Enum.Font.Code
hintsLabel.TextSize = 11
hintsLabel.TextColor3 = Color3.fromRGB(130, 130, 140)
hintsLabel.TextXAlignment = Enum.TextXAlignment.Left
hintsLabel.Text = "Insert=menu  RShift=ESP  F=fly  G=godmode"
hintsLabel.Parent = bodyFrame

local hintsLabel2 = Instance.new("TextLabel")
hintsLabel2.BackgroundTransparency = 1
hintsLabel2.Size = UDim2.fromOffset(248, 16)
hintsLabel2.Position = UDim2.fromOffset(16, 402)
hintsLabel2.Font = Enum.Font.Code
hintsLabel2.TextSize = 11
hintsLabel2.TextColor3 = Color3.fromRGB(130, 130, 140)
hintsLabel2.TextXAlignment = Enum.TextXAlignment.Left
hintsLabel2.Text = "CapsLock=aim(hold)  V=wallshoot  T=silent  H=ammo"
hintsLabel2.Parent = bodyFrame

-- ---------------------------------------------------------------------------
-- Key toggles + heartbeat (godmode apply + periodic menu refresh)
-- ---------------------------------------------------------------------------

track(UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if input.KeyCode == Enum.KeyCode.Insert then
        if not UserInputService:GetFocusedTextBox() then
            menuGui.Enabled = not menuGui.Enabled
        end
        return
    end
    if gameProcessed then
        return
    end
    if UserInputService:GetFocusedTextBox() then
        return
    end
    if input.KeyCode == Enum.KeyCode.RightShift then
        S.esp = not S.esp
        if not S.esp then
            espHideAll()
        end
    elseif input.KeyCode == Enum.KeyCode.F then
        S.fly = not S.fly
    elseif input.KeyCode == Enum.KeyCode.G then
        S.god = not S.god
        if not S.god then
            godRemoveForceField()
        end
    elseif input.KeyCode == Enum.KeyCode.V then
        S.wall = not S.wall
        if not S.wall then
            wallRestoreAll()
        else
            wallScan()
        end
    elseif input.KeyCode == Enum.KeyCode.T then
        S.silent = not S.silent
    elseif input.KeyCode == Enum.KeyCode.H then
        S.ammo = not S.ammo
        if not S.ammo then
            ammoRestoreAll()
        end
    end
end))

local heartbeatElapsed = 0
local wallElapsed = 0
local snapElapsed = 0
local ammoElapsed = 0
track(RunService.Heartbeat:Connect(function(dt)
    heartbeatElapsed += dt
    wallElapsed += dt
    snapElapsed += dt
    ammoElapsed += dt
    if wallElapsed >= 1 then
        wallElapsed = 0
        if S.wall then
            wallScan()
        end
    end
    if snapElapsed >= 0.75 then
        snapElapsed = 0
        snapScanTools()
    end
    if ammoElapsed >= 0.25 then
        ammoElapsed = 0
        if S.ammo then
            for _, tool in ipairs(ammoCollectTools()) do
                ammoSpoofTool(tool)
            end
        end
    end
    if S.ammo and not UserInputService:GetFocusedTextBox() then
        if UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1) then
            local gun = ammoEquippedGun()
            if gun then
                local now = os.clock()
                if now - ammoLastMacroAt >= 0.045 then
                    ammoLastMacroAt = now
                    pcall(function()
                        gun:Activate()
                    end)
                end
            end
        end
    end
    if heartbeatElapsed >= 0.15 then
        heartbeatElapsed = 0
        if S.god then
            godApply()
        end
        refreshMenu()
    end
end))

-- ---------------------------------------------------------------------------
-- Cleanup and binding
-- ---------------------------------------------------------------------------

local function cleanup()
    if cleaned then
        return
    end
    cleaned = true
    S.esp = false
    S.aim = false
    S.fly = false
    S.god = false
    windowFocused = false
    pcall(function()
        RunService:UnbindFromRenderStep("RBX_LUAU_MCP_MENU_ESP")
    end)
    pcall(function()
        RunService:UnbindFromRenderStep("RBX_LUAU_MCP_MENU_AIM")
    end)
    pcall(function()
        RunService:UnbindFromRenderStep("RBX_LUAU_MCP_MENU_FLY")
    end)
    disconnectAll()
    flyReleaseCurrent()
    godRemoveForceField()
    wallRestoreAll()
    ammoRestoreAll()
    for wrapper, original in pairs(snapOriginals) do
        if type(original) == "function" then
            pcall(function()
                hookfunction(wrapper, original)
            end)
        end
    end
    table.clear(snapOriginals)
    table.clear(snapHooked)
    local toDestroy = {}
    for player in pairs(espEntries) do
        table.insert(toDestroy, player)
    end
    for _, player in ipairs(toDestroy) do
        espDestroyEntry(player)
    end
    if espGui then
        espGui:Destroy()
        espGui = nil
    end
    menuGui:Destroy()
    if shared.RBX_LUAU_MCP_MENU_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_MENU_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_MENU_Cleanup = cleanup
pcall(function()
    RunService:UnbindFromRenderStep("RBX_LUAU_MCP_MENU_ESP")
end)
pcall(function()
    RunService:UnbindFromRenderStep("RBX_LUAU_MCP_MENU_AIM")
end)
pcall(function()
    RunService:UnbindFromRenderStep("RBX_LUAU_MCP_MENU_FLY")
end)
RunService:BindToRenderStep("RBX_LUAU_MCP_MENU_ESP", Enum.RenderPriority.Camera.Value + 1, espRender)
RunService:BindToRenderStep("RBX_LUAU_MCP_MENU_AIM", Enum.RenderPriority.Camera.Value + 1, aimRenderStep)
RunService:BindToRenderStep("RBX_LUAU_MCP_MENU_FLY", Enum.RenderPriority.Camera.Value + 1, flyRenderStep)
if S.wall then
    wallScan()
end
snapScanTools()
refreshMenu()
