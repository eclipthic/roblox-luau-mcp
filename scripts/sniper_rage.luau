-- Roblox Luau Helper MCP: Sniper Arena rage-lite (ESP + snap aim + autofire)
-- Passive Drawing ESP (no DataModel writes). Aim rotates the client camera
-- only while CapsLock is held; autofire spams Tool:Activate() only when the
-- locked target is centered and line-of-sight passes. No movement mods:
-- no WalkSpeed, fly, teleport, or noclip (custom CFrame replication here).
-- Weapon attributes (ammo/fire-rate) are spoofed generically if present.
-- Toggles: RightShift = ESP on/off. Hold CapsLock = aim + autofire.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local localPlayer = Players.LocalPlayer

local function sharedEnv()
    if type(getgenv) == "function" then
        return getgenv()
    end
    return _G
end
local shared = sharedEnv()
if type(shared.RBX_LUAU_MCP_SNIPERRAGE_Cleanup) == "function" then
    pcall(shared.RBX_LUAU_MCP_SNIPERRAGE_Cleanup)
end

if Drawing == nil or type(Drawing.new) ~= "function" then
    error("Drawing library unavailable in this executor; rage script cannot start", 0)
end

local AIM_FOV = 350
local AIM_MAX_DISTANCE = 2500
local TEAM_CHECK = true
local ESP_MAX_DISTANCE = 2000
local AUTOFIRE_CENTER_PX = 30

local espEnabled = true
local cleaned = false
local windowFocused = true
local conns = {}

local espEntries = {}
local lockedPlayer = nil
local lockEngageAt = 0
local lockSmooth = 0.35
local nextFireAt = 0
local origAttrs = {}
local origValues = {}

local function destroyDrawing(drawing)
    pcall(function()
        drawing:Remove()
    end)
end

local function isTeammate(player)
    return TEAM_CHECK and player.Team ~= nil and player.Team == localPlayer.Team
end

local function targetPartOf(character)
    if not character then
        return nil
    end
    return character:FindFirstChild("Head") or character:FindFirstChild("HumanoidRootPart") or character.PrimaryPart
end

local function aliveCharacter(player)
    local character = player.Character
    if not character then
        return nil, nil
    end
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    if not humanoid or humanoid.Health <= 0 then
        return nil, nil
    end
    local part = targetPartOf(character)
    if not part then
        return nil, nil
    end
    return character, part
end

local function hasLineOfSight(targetCharacter, targetPosition, cam)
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

-- ESP -----------------------------------------------------------------------

local function espCreateEntry()
    local square = Drawing.new("Square")
    square.Visible = false
    square.Color = Color3.fromRGB(255, 70, 70)
    square.Thickness = 1
    square.Filled = false
    local nameText = Drawing.new("Text")
    nameText.Visible = false
    nameText.Center = true
    nameText.Outline = true
    nameText.Size = 14
    nameText.Color = Color3.fromRGB(255, 70, 70)
    local infoText = Drawing.new("Text")
    infoText.Visible = false
    infoText.Center = true
    infoText.Outline = true
    infoText.Size = 13
    infoText.Color = Color3.fromRGB(255, 255, 255)
    return { square = square, name = nameText, info = infoText }
end

local function espHide(entry)
    entry.square.Visible = false
    entry.name.Visible = false
    entry.info.Visible = false
end

local function espRefresh()
    local seen = {}
    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= localPlayer and not isTeammate(player) then
            local character = player.Character
            if character then
                if not espEntries[player] then
                    espEntries[player] = espCreateEntry()
                end
                seen[player] = true
            end
        end
    end
    local stale = {}
    for player in pairs(espEntries) do
        if not seen[player] then
            table.insert(stale, player)
        end
    end
    for _, player in ipairs(stale) do
        local entry = espEntries[player]
        destroyDrawing(entry.square)
        destroyDrawing(entry.name)
        destroyDrawing(entry.info)
        espEntries[player] = nil
    end
end

local function espRender(cam)
    if not espEnabled then
        return
    end
    for player, entry in pairs(espEntries) do
        local character, part = aliveCharacter(player)
        if not character or not part then
            espHide(entry)
            continue
        end
        local root = character:FindFirstChild("HumanoidRootPart") or part
        local distance = (cam.CFrame.Position - root.Position).Magnitude
        if distance > ESP_MAX_DISTANCE then
            espHide(entry)
            continue
        end
        local headPos = part.Position
        local topScreen = cam:WorldToViewportPoint(headPos + Vector3.new(0, 0.7, 0))
        local bottomScreen = cam:WorldToViewportPoint(root.Position - Vector3.new(0, 2.9, 0))
        if topScreen.Z <= 0 or bottomScreen.Z <= 0 then
            espHide(entry)
            continue
        end
        local height = math.abs(bottomScreen.Y - topScreen.Y)
        if height < 4 then
            espHide(entry)
            continue
        end
        local width = math.clamp(height * 0.55, 8, 2000)
        local left = topScreen.X - width * 0.5
        local topY = math.min(topScreen.Y, bottomScreen.Y)
        local centerX = left + width * 0.5
        local humanoid = character:FindFirstChildOfClass("Humanoid")
        entry.square.Position = Vector2.new(left, topY)
        entry.square.Size = Vector2.new(width, height)
        entry.square.Visible = true
        entry.name.Text = player.DisplayName
        entry.name.Position = Vector2.new(centerX, topY - 18)
        entry.name.Visible = true
        entry.info.Text = string.format("%dm | %d HP", math.floor(distance + 0.5), humanoid and math.floor(humanoid.Health + 0.5) or 0)
        entry.info.Position = Vector2.new(centerX, topY + height + 3)
        entry.info.Visible = true
    end
end

-- Weapon attribute spoof (ammo / fire-rate), generic + restored on cleanup --

local function isAmmoKey(lowerName)
    return string.find(lowerName, "ammo", 1, true)
        or string.find(lowerName, "magazine", 1, true)
        or string.find(lowerName, "reserve", 1, true)
        or string.find(lowerName, "clip", 1, true)
        or string.find(lowerName, "bullets", 1, true)
end

local function spoofTool(tool)
    local okAttrs, attrs = pcall(function()
        return tool:GetAttributes()
    end)
    if okAttrs and type(attrs) == "table" then
        origAttrs[tool] = origAttrs[tool] or {}
        for key, value in pairs(attrs) do
            if type(value) == "number" then
                local lk = string.lower(tostring(key))
                local newValue = nil
                if isAmmoKey(lk) then
                    newValue = 9999
                elseif string.find(lk, "firerate", 1, true) or string.find(lk, "rpm", 1, true) then
                    newValue = value < 2 and 0.01 or 9999
                elseif string.find(lk, "cooldown", 1, true) or string.find(lk, "firedelay", 1, true) or lk == "delay" then
                    newValue = 0.01
                elseif string.find(lk, "reload", 1, true) and string.find(lk, "time", 1, true) then
                    newValue = 0.01
                end
                if newValue ~= nil and value ~= newValue then
                    if origAttrs[tool][key] == nil then
                        origAttrs[tool][key] = value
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
            if isAmmoKey(ln) then
                newValue = 9999
            elseif string.find(ln, "cooldown", 1, true) then
                newValue = 0
            end
            if newValue ~= nil and descendant.Value ~= newValue then
                if origValues[descendant] == nil then
                    origValues[descendant] = descendant.Value
                end
                descendant.Value = newValue
            end
        end
    end
end

local function restoreSpoof()
    for tool, keys in pairs(origAttrs) do
        if tool.Parent ~= nil then
            for key, value in pairs(keys) do
                pcall(function()
                    tool:SetAttribute(key, value)
                end)
            end
        end
    end
    table.clear(origAttrs)
    for valueObject, value in pairs(origValues) do
        if valueObject.Parent ~= nil then
            pcall(function()
                valueObject.Value = value
            end)
        end
    end
    table.clear(origValues)
end

local function collectTools()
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

local function equippedTool()
    local character = localPlayer.Character
    if not character then
        return nil
    end
    for _, child in ipairs(character:GetChildren()) do
        if child:IsA("Tool") then
            return child
        end
    end
    return nil
end

-- Aim + autofire --------------------------------------------------------------

local function acquireLock()
    local cam = workspace.CurrentCamera
    if not cam then
        return nil, nil, nil, nil
    end
    local viewport = cam.ViewportSize
    local centerX = viewport.X * 0.5
    local centerY = viewport.Y * 0.5
    local bestPlayer = nil
    local bestPart = nil
    local bestScreen = nil
    local bestScore = math.huge
    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= localPlayer and not isTeammate(player) then
            local character, part = aliveCharacter(player)
            if character and part then
                local distance = (cam.CFrame.Position - part.Position).Magnitude
                if distance <= AIM_MAX_DISTANCE then
                    local screenPosition, onScreen = cam:WorldToViewportPoint(part.Position)
                    if onScreen and screenPosition.Z > 0 then
                        local dx = screenPosition.X - centerX
                        local dy = screenPosition.Y - centerY
                        local score = math.sqrt(dx * dx + dy * dy)
                        if score <= AIM_FOV and score < bestScore then
                            bestScore = score
                            bestPlayer = player
                            bestPart = part
                            bestScreen = screenPosition
                        end
                    end
                end
            end
        end
    end
    return bestPlayer, bestPart, bestScreen, cam
end

local function lockedValid(cam)
    if not lockedPlayer then
        return nil, nil, nil
    end
    if isTeammate(lockedPlayer) then
        return nil, nil, nil
    end
    local character, part = aliveCharacter(lockedPlayer)
    if not character or not part then
        return nil, nil, nil
    end
    if (cam.CFrame.Position - part.Position).Magnitude > AIM_MAX_DISTANCE then
        return nil, nil, nil
    end
    local screenPosition, onScreen = cam:WorldToViewportPoint(part.Position)
    if not onScreen or screenPosition.Z <= 0 then
        return nil, nil, nil
    end
    local viewport = cam.ViewportSize
    local dx = screenPosition.X - viewport.X * 0.5
    local dy = screenPosition.Y - viewport.Y * 0.5
    if math.sqrt(dx * dx + dy * dy) > AIM_FOV * 1.5 then
        return nil, nil, nil
    end
    return character, part, screenPosition
end

local function rageRenderStep(dt)
    local cam = workspace.CurrentCamera
    if espEnabled and cam then
        espRender(cam)
    end
    if not cam or not windowFocused then
        lockedPlayer = nil
        return
    end
    if UserInputService:GetFocusedTextBox() then
        lockedPlayer = nil
        return
    end
    if not UserInputService:IsKeyDown(Enum.KeyCode.CapsLock) then
        lockedPlayer = nil
        return
    end

    local character, part, screenPosition = lockedValid(cam)
    if not character then
        local acquiredPlayer, acquiredPart, acquiredScreen = acquireLock()
        if not acquiredPlayer then
            lockedPlayer = nil
            return
        end
        lockedPlayer = acquiredPlayer
        part = acquiredPart
        screenPosition = acquiredScreen
        character = acquiredPlayer.Character
        lockEngageAt = os.clock() + math.random() * 0.04
        lockSmooth = 0.3 + math.random() * 0.15
    end
    if os.clock() < lockEngageAt then
        return
    end

    local camPosition = cam.CFrame.Position
    local targetPosition = part.Position
    if (targetPosition - camPosition).Magnitude < 0.001 then
        return
    end
    local desired = CFrame.lookAt(camPosition, targetPosition)
    local alpha = 1 - (1 - lockSmooth) ^ (dt * 60)
    alpha = math.clamp(alpha, 0, 1)
    cam.CFrame = cam.CFrame:Lerp(desired, alpha)

    -- Autofire: only when centered, with line of sight, jittered interval.
    local viewport = cam.ViewportSize
    local dx = screenPosition.X - viewport.X * 0.5
    local dy = screenPosition.Y - viewport.Y * 0.5
    if math.sqrt(dx * dx + dy * dy) <= AUTOFIRE_CENTER_PX then
        local now = os.clock()
        if now >= nextFireAt and hasLineOfSight(character, targetPosition, cam) then
            local tool = equippedTool()
            if tool then
                pcall(function()
                    tool:Activate()
                end)
                nextFireAt = now + 0.05 + math.random() * 0.03
            end
        end
    end
end

-- Wiring ----------------------------------------------------------------------

table.insert(conns, UserInputService.WindowFocused:Connect(function()
    windowFocused = true
end))
table.insert(conns, UserInputService.WindowFocusReleased:Connect(function()
    windowFocused = false
end))

table.insert(conns, UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if gameProcessed then
        return
    end
    if UserInputService:GetFocusedTextBox() then
        return
    end
    if input.KeyCode == Enum.KeyCode.RightShift then
        espEnabled = not espEnabled
        if not espEnabled then
            for _, entry in pairs(espEntries) do
                espHide(entry)
            end
        end
    end
end))

local refreshElapsed = 0
local spoofElapsed = 0
table.insert(conns, RunService.Heartbeat:Connect(function(dt)
    refreshElapsed += dt
    spoofElapsed += dt
    if refreshElapsed >= 1 then
        refreshElapsed = 0
        espRefresh()
    end
    if spoofElapsed >= 0.5 then
        spoofElapsed = 0
        for _, tool in ipairs(collectTools()) do
            spoofTool(tool)
        end
    end
end))

local function cleanup()
    if cleaned then
        return
    end
    cleaned = true
    espEnabled = false
    lockedPlayer = nil
    pcall(function()
        RunService:UnbindFromRenderStep("RBX_LUAU_MCP_SNIPERRAGE")
    end)
    for _, conn in ipairs(conns) do
        conn:Disconnect()
    end
    table.clear(conns)
    for _, entry in pairs(espEntries) do
        destroyDrawing(entry.square)
        destroyDrawing(entry.name)
        destroyDrawing(entry.info)
    end
    table.clear(espEntries)
    restoreSpoof()
    if shared.RBX_LUAU_MCP_SNIPERRAGE_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_SNIPERRAGE_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_SNIPERRAGE_Cleanup = cleanup
pcall(function()
    RunService:UnbindFromRenderStep("RBX_LUAU_MCP_SNIPERRAGE")
end)
espRefresh()
RunService:BindToRenderStep("RBX_LUAU_MCP_SNIPERRAGE", Enum.RenderPriority.Camera.Value + 1, rageRenderStep)
