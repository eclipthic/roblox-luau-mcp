-- Roblox Luau Helper MCP: Sniper Arena rage menu (ESP + aim + autofire + ammo)
-- Beautiful draggable menu (Insert toggles). ESP is a passive Drawing overlay.
-- Aimbot: hold CapsLock -> snap to nearest enemy head in FOV.
-- AutoFire: while CapsLock held and target locked/centered with LOS, the cheat
-- fires by itself (triple Tool:Activate() bursts, 10ms tick). No movement
-- mods: no WalkSpeed, fly, teleport, or noclip (custom CFrame replication).
-- Ammo spoof: generic attribute/value spoof on Tools, restored on cleanup.
-- Server validation (ByteNet/Replica) may cap fire rate/ammo regardless.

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
for _, key in ipairs({
    "RBX_LUAU_MCP_SNIPERMENU_Cleanup",
    "RBX_LUAU_MCP_SILENTRAGE_Cleanup",
    "RBX_LUAU_MCP_SNIPERRAGE_Cleanup",
    "RBX_LUAU_MCP_MENU_Cleanup",
    "RBX_LUAU_MCP_ESP_Cleanup",
    "RBX_LUAU_MCP_AIMBOT_Cleanup",
    "RBX_LUAU_MCP_FLY_Cleanup",
    "RBX_LUAU_MCP_GODMODE_Cleanup",
    "RBX_LUAU_MCP_AMMO_Cleanup",
}) do
    if type(shared[key]) == "function" then
        pcall(shared[key])
    end
end

if Drawing == nil or type(Drawing.new) ~= "function" then
    error("Drawing library unavailable in this executor; sniper menu cannot start", 0)
end

local fireMethod = "activate"
if type(mouseclick1) == "function" then
    fireMethod = "click"
elseif type(mouse1press) == "function" and type(mouse1release) == "function" then
    fireMethod = "press"
end

local S = {
    esp = true,
    aim = true,
    autofire = true,
    ammo = true,
    fullauto = true,
    silent = true,
    fov = 450,
    smooth = 0.85,
}

local ESP_MAX_DISTANCE = 2000
local AIM_MAX_DISTANCE = 2500
local TEAM_CHECK = true
local AUTOFIRE_CENTER_PX = 60

local cleaned = false
local conns = {}
local windowFocused = true
local espEntries = {}
local espBotEntries = {}
local lockedPlayer = nil
local aimToggleOn = false
local dbgLos = "?"
local dbgDist = -1
local dbgTries = 0
local dbgErr = "-"
local dbgTool = "-"
local dbgLocked = "-"
local dbgHeld = false
local nextFireAt = 0
local origAttrs = {}
local origValues = {}

local function track(conn)
    table.insert(conns, conn)
    return conn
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

-- ESP (Drawing, passive) ------------------------------------------------------

local function destroyDrawing(drawing)
    pcall(function()
        drawing:Remove()
    end)
end

local function boxOffsets(model, root)
    local ok, cf, size = pcall(function()
        return model:GetBoundingBox()
    end)
    if ok and cf and size then
        local topY = cf.Position.Y + size.Y * 0.5
        local bottomY = cf.Position.Y - size.Y * 0.5
        return math.clamp(topY - root.Position.Y, 0.5, 20), math.clamp(root.Position.Y - bottomY, 0.5, 20)
    end
    return 2.6, 2.9
end

local function espCreateEntry()
    local square = Drawing.new("Square")
    square.Visible = false
    square.Color = Color3.fromRGB(255, 70, 70)
    square.Thickness = 1
    square.Filled = false
    local nameText = Drawing.new("Text")
    nameText.Visible = false
    nameText.Center = false
    nameText.Outline = true
    nameText.Size = 14
    nameText.Color = Color3.fromRGB(255, 70, 70)
    local infoText = Drawing.new("Text")
    infoText.Visible = false
    infoText.Center = false
    infoText.Outline = true
    infoText.Size = 13
    infoText.Color = Color3.fromRGB(255, 255, 255)
    return { square = square, name = nameText, info = infoText, topOff = 2.6, botOff = 2.9 }
end

local function espHide(entry)
    entry.square.Visible = false
    entry.name.Visible = false
    entry.info.Visible = false
end

local function espRefresh()
    local seen = {}
    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= localPlayer and not isTeammate(player) and player.Character then
            if not espEntries[player] then
                espEntries[player] = espCreateEntry()
            end
            local rootPart = player.Character:FindFirstChild("HumanoidRootPart") or targetPartOf(player.Character)
            if rootPart then
                local topOff, botOff = boxOffsets(player.Character, rootPart)
                espEntries[player].topOff = topOff
                espEntries[player].botOff = botOff
            end
            seen[player] = true
        end
    end
    local seenBots = {}
    local function considerBot(model)
        if not model:IsA("Model") or model == localPlayer.Character then
            return
        end
        local humanoid = model:FindFirstChildOfClass("Humanoid")
        if not humanoid or humanoid.Health <= 0 then
            return
        end
        for _, player in ipairs(Players:GetPlayers()) do
            if player.Character == model then
                return
            end
        end
        if not espBotEntries[model] then
            espBotEntries[model] = espCreateEntry()
        end
        local rootPart = model:FindFirstChild("HumanoidRootPart") or targetPartOf(model)
        if rootPart then
            local topOff, botOff = boxOffsets(model, rootPart)
            espBotEntries[model].topOff = topOff
            espBotEntries[model].botOff = botOff
        end
        seenBots[model] = true
    end
    local budget = { n = 0 }
    local function scanContainer(container, depth)
        if not container or depth > 3 or budget.n > 2000 then
            return
        end
        for _, child in ipairs(container:GetChildren()) do
            budget.n += 1
            if budget.n > 2000 then
                return
            end
            considerBot(child)
            if depth < 3 and (child:IsA("Folder") or child:IsA("Model")) then
                scanContainer(child, depth + 1)
            end
        end
    end
    for _, model in ipairs(workspace:GetChildren()) do
        considerBot(model)
    end
    local worldFolder = workspace:FindFirstChild("World")
    if worldFolder then
        scanContainer(worldFolder, 0)
    end
    local highlightFolder = workspace:FindFirstChild("Highlight")
    if highlightFolder then
        scanContainer(highlightFolder, 0)
    end
    local staleBots = {}
    for model in pairs(espBotEntries) do
        if not seenBots[model] or model.Parent == nil then
            table.insert(staleBots, model)
        end
    end
    for _, model in ipairs(staleBots) do
        local entry = espBotEntries[model]
        destroyDrawing(entry.square)
        destroyDrawing(entry.name)
        destroyDrawing(entry.info)
        espBotEntries[model] = nil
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
    if not S.esp then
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
        local topScreen = cam:WorldToViewportPoint(root.Position + Vector3.new(0, entry.topOff or 2.6, 0))
        local bottomScreen = cam:WorldToViewportPoint(root.Position - Vector3.new(0, entry.botOff or 2.9, 0))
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
        entry.name.Position = Vector2.new(left, topY - 18)
        entry.name.Visible = true
        entry.info.Text = string.format("%dm | %d HP", math.floor(distance + 0.5), humanoid and math.floor(humanoid.Health + 0.5) or 0)
        entry.info.Position = Vector2.new(left, topY + height + 3)
        entry.info.Visible = true
    end
    for model, entry in pairs(espBotEntries) do
        local humanoid = model:FindFirstChildOfClass("Humanoid")
        local part = targetPartOf(model)
        if not humanoid or humanoid.Health <= 0 or not part or model.Parent == nil then
            espHide(entry)
            continue
        end
        local root = model:FindFirstChild("HumanoidRootPart") or part
        local distance = (cam.CFrame.Position - root.Position).Magnitude
        if distance > ESP_MAX_DISTANCE then
            espHide(entry)
            continue
        end
        local topScreen = cam:WorldToViewportPoint(root.Position + Vector3.new(0, entry.topOff or 2.6, 0))
        local bottomScreen = cam:WorldToViewportPoint(root.Position - Vector3.new(0, entry.botOff or 2.9, 0))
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
        entry.square.Position = Vector2.new(left, topY)
        entry.square.Size = Vector2.new(width, height)
        entry.square.Visible = true
        entry.name.Text = model.Name
        entry.name.Position = Vector2.new(left, topY - 18)
        entry.name.Visible = true
        entry.info.Text = string.format("%dm | %d HP", math.floor(distance + 0.5), math.floor(humanoid.Health + 0.5))
        entry.info.Position = Vector2.new(left, topY + height + 3)
        entry.info.Visible = true
    end
end

local function espHideAll()
    for _, entry in pairs(espEntries) do
        espHide(entry)
    end
    for _, entry in pairs(espBotEntries) do
        espHide(entry)
    end
end

-- Ammo / fire-rate attribute spoof --------------------------------------------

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
    local backpack = localPlayer:FindFirstChild("Backpack")
    if backpack then
        for _, child in ipairs(backpack:GetChildren()) do
            if child:IsA("Tool") and AMMO_GUN_NAMES[child.Name] then
                local humanoid = character:FindFirstChildOfClass("Humanoid")
                if humanoid then
                    pcall(function()
                        humanoid:EquipTool(child)
                    end)
                end
                return child
            end
        end
    end
    return nil
end

-- Aim + autofire ---------------------------------------------------------------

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
                        if score <= S.fov and score < bestScore then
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
    if math.sqrt(dx * dx + dy * dy) > S.fov * 1.5 then
        return nil, nil, nil
    end
    return character, part, screenPosition
end

local function espStep()
    local cam = workspace.CurrentCamera
    if S.esp and cam then
        espRender(cam)
    end
end

local function rageRenderStep(dt)
    local cam = workspace.CurrentCamera
    if S.silent then
        lockedPlayer = nil
        return
    end
    if not S.aim or not cam or not windowFocused then
        lockedPlayer = nil
        return
    end
    if UserInputService:GetFocusedTextBox() then
        lockedPlayer = nil
        return
    end
    local aimHeld = S.fullauto or aimToggleOn or UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2)
    dbgHeld = aimHeld
    dbgLocked = lockedPlayer and lockedPlayer.Name or "-"
    if not aimHeld then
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
        dbgLocked = acquiredPlayer.Name
        part = acquiredPart
        screenPosition = acquiredScreen
        character = acquiredPlayer.Character
    end

    local camPosition = cam.CFrame.Position
    local targetPosition = part.Position
    if (targetPosition - camPosition).Magnitude < 0.001 then
        return
    end
    local desired = CFrame.lookAt(camPosition, targetPosition)
    local smooth = math.clamp(S.smooth, 0, 1)
    if smooth >= 0.8 then
        cam.CFrame = desired
    else
        local alpha = 1 - (1 - smooth) ^ (dt * 60)
        alpha = math.clamp(alpha, 0, 1)
        cam.CFrame = cam.CFrame:Lerp(desired, alpha)
    end

    -- The cheat shoots by itself: triple Activate bursts, 10ms tick,
    -- only when the locked target is centered and line-of-sight is clear.
    if S.autofire then
        local viewport = cam.ViewportSize
        local dx = screenPosition.X - viewport.X * 0.5
        local dy = screenPosition.Y - viewport.Y * 0.5
        dbgDist = math.sqrt(dx * dx + dy * dy)
        if dbgDist <= AUTOFIRE_CENTER_PX then
            local los = hasLineOfSight(character, targetPosition, cam)
            dbgLos = tostring(los)
            local now = os.clock()
            if now >= nextFireAt and los then
                local tool = equippedTool()
                dbgTool = tool and tool.Name or "-"
                if tool or fireMethod ~= "activate" then
                    nextFireAt = now + 0.01
                    dbgTries += 1
                    if fireMethod == "click" then
                        local cx = viewport.X * 0.5
                        local cy = viewport.Y * 0.5
                        for _ = 1, 3 do
                            local okClick, errClick = pcall(function()
                                mouseclick1(cx, cy)
                            end)
                            if not okClick then
                                dbgErr = tostring(errClick)
                            end
                        end
                    elseif fireMethod == "press" then
                        for _ = 1, 3 do
                            local okPress, errPress = pcall(function()
                                mouse1press()
                            end)
                            if not okPress then
                                dbgErr = tostring(errPress)
                            end
                            pcall(function()
                                mouse1release()
                            end)
                        end
                    elseif tool then
                        for _ = 1, 3 do
                            local okAct, errAct = pcall(function()
                                tool:Activate()
                            end)
                            if not okAct then
                                dbgErr = tostring(errAct)
                            end
                        end
                    end
                end
            end
        end
    end
end

-- Silent Rage (hooks Tool.Activated; camera snapped only inside the fire
-- handler, then restored - no visible camera movement. Self-firing via
-- virtual mouse / Activate fallback while a target is locked with LOS.)
-- ---------------------------------------------------------------------------

local silHooked = {}
local silOriginals = {}
local silLockedPlayer = nil
local silNextFireAt = 0
local silTries = 0
local silHits = 0
local silLos = "?"
local silDist = -1

local function silFindNearest()
    local cam = workspace.CurrentCamera
    if not cam then
        return nil, nil
    end
    local bestPlayer = nil
    local bestPart = nil
    local bestDistance = math.huge
    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= localPlayer and not isTeammate(player) then
            local character, part = aliveCharacter(player)
            if character and part then
                local distance = (cam.CFrame.Position - part.Position).Magnitude
                if distance <= 2500 and distance < bestDistance then
                    bestDistance = distance
                    bestPlayer = player
                    bestPart = part
                end
            end
        end
    end
    return bestPlayer, bestPart
end

local function silLockedValid()
    if not silLockedPlayer or isTeammate(silLockedPlayer) then
        return nil, nil
    end
    local character, part = aliveCharacter(silLockedPlayer)
    if not character or not part then
        return nil, nil
    end
    local cam = workspace.CurrentCamera
    if not cam then
        return nil, nil
    end
    if (cam.CFrame.Position - part.Position).Magnitude > 2500 then
        return nil, nil
    end
    return character, part
end

local function silMakeWrapper(originalFn)
    return function(...)
        if not S.silent or not S.aim or not windowFocused then
            return originalFn(...)
        end
        if UserInputService:GetFocusedTextBox() then
            return originalFn(...)
        end
        local cam = workspace.CurrentCamera
        if not cam then
            return originalFn(...)
        end
        local character, part = silLockedValid()
        if not character then
            local acquiredPlayer, acquiredPart = silFindNearest()
            if not acquiredPlayer then
                return originalFn(...)
            end
            silLockedPlayer = acquiredPlayer
            character = acquiredPlayer.Character
            part = acquiredPart
        end
        if not hasLineOfSight(character, part.Position, cam) then
            return originalFn(...)
        end
        local camPosition = cam.CFrame.Position
        if (part.Position - camPosition).Magnitude < 0.001 then
            return originalFn(...)
        end
        local savedCFrame = cam.CFrame
        cam.CFrame = CFrame.lookAt(camPosition, part.Position)
        silHits += 1
        local results = table.pack(pcall(originalFn, ...))
        cam.CFrame = savedCFrame
        if results[1] then
            return table.unpack(results, 2, results.n)
        end
        error(results[2])
    end
end

local function silHookTool(tool)
    local okConnections, connections = pcall(function()
        return getconnections(tool.Activated)
    end)
    if not okConnections or type(connections) ~= "table" then
        return
    end
    for _, connection in ipairs(connections) do
        local fn = connection.Function
        if type(fn) == "function" and not silHooked[fn] then
            local wrapper = silMakeWrapper(fn)
            local okHook, original = pcall(function()
                return hookfunction(fn, wrapper)
            end)
            if okHook then
                silHooked[fn] = wrapper
                silOriginals[wrapper] = original
            end
        end
    end
end

local function silScanTools()
    local character = localPlayer.Character
    if character then
        for _, child in ipairs(character:GetChildren()) do
            if child:IsA("Tool") then
                silHookTool(child)
            end
        end
    end
    local backpack = localPlayer:FindFirstChild("Backpack")
    if backpack then
        for _, child in ipairs(backpack:GetChildren()) do
            if child:IsA("Tool") then
                silHookTool(child)
            end
        end
    end
end

local function silAutofireTick()
    if not S.silent or not S.autofire or not windowFocused then
        return
    end
    if UserInputService:GetFocusedTextBox() then
        return
    end
    local cam = workspace.CurrentCamera
    if not cam then
        return
    end
    local character, part = silLockedValid()
    if not character then
        local acquiredPlayer, acquiredPart = silFindNearest()
        if not acquiredPlayer then
            silLockedPlayer = nil
            silDist = -1
            silLos = "?"
            return
        end
        silLockedPlayer = acquiredPlayer
        character = acquiredPlayer.Character
        part = acquiredPart
    end
    silDist = math.floor((cam.CFrame.Position - part.Position).Magnitude)
    silLos = tostring(hasLineOfSight(character, part.Position, cam))
    if silLos == "false" then
        return
    end
    local now = os.clock()
    if now < silNextFireAt then
        return
    end
    silNextFireAt = now + 0.09
    silTries += 1
    if fireMethod == "click" then
        local okClick, errClick = pcall(function()
            mouseclick1(cam.ViewportSize.X * 0.5, cam.ViewportSize.Y * 0.5)
        end)
        if not okClick then
            dbgErr = tostring(errClick)
        end
    elseif fireMethod == "press" then
        local okPress, errPress = pcall(function()
            mouse1press()
        end)
        if not okPress then
            dbgErr = tostring(errPress)
        end
        pcall(function()
            mouse1release()
        end)
    else
        local tool = equippedTool()
        if tool then
            local okAct, errAct = pcall(function()
                tool:Activate()
            end)
            if not okAct then
                dbgErr = tostring(errAct)
            end
        end
    end
end

-- Menu GUI ---------------------------------------------------------------------

local menuGui = Instance.new("ScreenGui")
menuGui.Name = "RBX_LUAU_MCP_SniperMenu"
menuGui.ResetOnSpawn = false
menuGui.DisplayOrder = 3000
menuGui.Parent = localPlayer:WaitForChild("PlayerGui", 5) or localPlayer.PlayerGui

local ACCENT = Color3.fromRGB(124, 77, 255)
local mainFrame = Instance.new("Frame")
mainFrame.Name = "Main"
mainFrame.Size = UDim2.fromOffset(280, 420)
mainFrame.Position = UDim2.fromOffset(24, 120)
mainFrame.BackgroundColor3 = Color3.fromRGB(18, 18, 24)
mainFrame.BackgroundTransparency = 0.05
mainFrame.BorderSizePixel = 0
mainFrame.Active = true
mainFrame.ClipsDescendants = true
mainFrame.Parent = menuGui
local mainCorner = Instance.new("UICorner")
mainCorner.CornerRadius = UDim.new(0, 10)
mainCorner.Parent = mainFrame
local mainStroke = Instance.new("UIStroke")
mainStroke.Color = ACCENT
mainStroke.Thickness = 2
mainStroke.Parent = mainFrame

local titleBar = Instance.new("Frame")
titleBar.Name = "TitleBar"
titleBar.Size = UDim2.new(1, 0, 0, 36)
titleBar.BackgroundColor3 = Color3.fromRGB(30, 24, 48)
titleBar.BorderSizePixel = 0
titleBar.Active = true
titleBar.Parent = mainFrame

local titleLabel = Instance.new("TextLabel")
titleLabel.BackgroundTransparency = 1
titleLabel.Size = UDim2.new(1, -44, 1, 0)
titleLabel.Position = UDim2.fromOffset(12, 0)
titleLabel.Font = Enum.Font.GothamBold
titleLabel.TextSize = 15
titleLabel.TextColor3 = Color3.fromRGB(255, 255, 255)
titleLabel.TextXAlignment = Enum.TextXAlignment.Left
titleLabel.Text = "SNIPER RAGE"
titleLabel.Parent = titleBar

local minimizeButton = Instance.new("TextButton")
minimizeButton.Name = "Minimize"
minimizeButton.Size = UDim2.fromOffset(34, 36)
minimizeButton.Position = UDim2.new(1, -34, 0, 0)
minimizeButton.BackgroundTransparency = 1
minimizeButton.Font = Enum.Font.GothamBold
minimizeButton.TextSize = 18
minimizeButton.TextColor3 = Color3.fromRGB(200, 190, 255)
minimizeButton.Text = "-"
minimizeButton.AutoButtonColor = false
minimizeButton.Parent = titleBar

local bodyFrame = Instance.new("Frame")
bodyFrame.Name = "Body"
bodyFrame.Size = UDim2.new(1, 0, 1, -36)
bodyFrame.Position = UDim2.fromOffset(0, 36)
bodyFrame.BackgroundTransparency = 1
bodyFrame.BorderSizePixel = 0
bodyFrame.Parent = mainFrame

local EXPANDED_HEIGHT = 420
local minimized = false
track(minimizeButton.MouseButton1Click:Connect(function()
    minimized = not minimized
    bodyFrame.Visible = not minimized
    mainFrame.Size = UDim2.fromOffset(280, minimized and 36 or EXPANDED_HEIGHT)
    minimizeButton.Text = minimized and "+" or "-"
end))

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
    button.Font = Enum.Font.GothamBold
    button.TextSize = 13
    button.TextColor3 = Color3.fromRGB(255, 255, 255)
    button.AutoButtonColor = false
    button.Text = labelText
    button.Parent = bodyFrame
    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 8)
    corner.Parent = button
    local function update()
        local on = getState() == true
        button.BackgroundColor3 = on and ACCENT or Color3.fromRGB(52, 52, 62)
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
    label.Font = Enum.Font.Gotham
    label.TextSize = 12
    label.TextColor3 = Color3.fromRGB(195, 195, 210)
    label.TextXAlignment = Enum.TextXAlignment.Left
    label.Text = labelText
    label.Parent = bodyFrame

    local trackFrame = Instance.new("Frame")
    trackFrame.Name = labelText .. "Track"
    trackFrame.Size = UDim2.fromOffset(248, 14)
    trackFrame.Position = UDim2.fromOffset(16, yOffset + 18)
    trackFrame.BackgroundColor3 = Color3.fromRGB(50, 50, 62)
    trackFrame.BorderSizePixel = 0
    trackFrame.Active = true
    trackFrame.Parent = bodyFrame
    local trackCorner = Instance.new("UICorner")
    trackCorner.CornerRadius = UDim.new(0, 7)
    trackCorner.Parent = trackFrame

    local knob = Instance.new("Frame")
    knob.Name = "Knob"
    knob.Size = UDim2.fromOffset(16, 14)
    knob.BackgroundColor3 = ACCENT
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
makeToggle(48, "Aimbot", function()
    return S.aim
end, function(value)
    S.aim = value
end)
makeToggle(84, "AutoFire (self-shoot)", function()
    return S.autofire
end, function(value)
    S.autofire = value
end)
makeToggle(120, "Ammo Spoof", function()
    return S.ammo
end, function(value)
    S.ammo = value
    if not value then
        restoreSpoof()
    end
end)
makeToggle(156, "Full Auto (no keys)", function()
    return S.fullauto
end, function(value)
    S.fullauto = value
    if not value then
        lockedPlayer = nil
    end
end)
makeToggle(192, "Silent Rage (no cam)", function()
    return S.silent
end, function(value)
    S.silent = value
    if not value then
        silLockedPlayer = nil
    end
end)

makeSlider(232, "Aim FOV", 100, 1200, function()
    return S.fov
end, function(value)
    S.fov = math.floor(value + 0.5)
end, function(value)
    return tostring(math.floor(value))
end)
makeSlider(272, "Snap smooth", 0.05, 1, function()
    return S.smooth
end, function(value)
    S.smooth = value
end, function(value)
    return string.format("%.2f", value)
end)

local hintsLabel = Instance.new("TextLabel")
hintsLabel.BackgroundTransparency = 1
hintsLabel.Size = UDim2.fromOffset(248, 16)
hintsLabel.Position = UDim2.fromOffset(16, 316)
hintsLabel.Font = Enum.Font.Gotham
hintsLabel.TextSize = 11
hintsLabel.TextColor3 = Color3.fromRGB(140, 140, 155)
hintsLabel.TextXAlignment = Enum.TextXAlignment.Left
hintsLabel.Text = "Insert=menu  RShift=ESP"
hintsLabel.Parent = bodyFrame

local hintsLabel2 = Instance.new("TextLabel")
hintsLabel2.BackgroundTransparency = 1
hintsLabel2.Size = UDim2.fromOffset(248, 16)
hintsLabel2.Position = UDim2.fromOffset(16, 332)
hintsLabel2.Font = Enum.Font.Gotham
hintsLabel2.TextSize = 11
hintsLabel2.TextColor3 = Color3.fromRGB(140, 140, 155)
hintsLabel2.TextXAlignment = Enum.TextXAlignment.Left
hintsLabel2.Text = "Silent: aim+fire, no camera move"
hintsLabel2.Parent = bodyFrame

local debugLabel = Instance.new("TextLabel")
debugLabel.BackgroundTransparency = 1
debugLabel.Size = UDim2.fromOffset(248, 28)
debugLabel.Position = UDim2.fromOffset(16, 348)
debugLabel.Font = Enum.Font.Code
debugLabel.TextSize = 11
debugLabel.TextColor3 = Color3.fromRGB(255, 200, 80)
debugLabel.TextXAlignment = Enum.TextXAlignment.Left
debugLabel.TextWrapped = true
debugLabel.Text = "DBG: -"
debugLabel.Parent = bodyFrame
table.insert(menuUpdaters, function()
    debugLabel.Text = string.format(
        "DBG %s w=%s lock=%s d=%s LOS=%s\ntool=%s tries=%d sil=%d err=%s",
        fireMethod,
        windowFocused and "1" or "0",
        dbgLocked,
        dbgDist >= 0 and tostring(math.floor(dbgDist)) or "-",
        dbgLos,
        dbgTool,
        dbgTries,
        silHits,
        dbgErr
    )
end)

-- Wiring -----------------------------------------------------------------------

track(UserInputService.WindowFocused:Connect(function()
    windowFocused = true
end))
track(UserInputService.WindowFocusReleased:Connect(function()
    windowFocused = false
end))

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
    elseif input.KeyCode == Enum.KeyCode.CapsLock then
        aimToggleOn = not aimToggleOn
        if not aimToggleOn then
            lockedPlayer = nil
        end
    end
end))

local refreshElapsed = 0
local spoofElapsed = 0
local menuElapsed = 0
local silScanElapsed = 0
local silFireElapsed = 0
track(RunService.Heartbeat:Connect(function(dt)
    refreshElapsed += dt
    spoofElapsed += dt
    menuElapsed += dt
    silScanElapsed += dt
    silFireElapsed += dt
    if refreshElapsed >= 0.4 then
        refreshElapsed = 0
        espRefresh()
    end
    if spoofElapsed >= 0.5 then
        spoofElapsed = 0
        if S.ammo then
            for _, tool in ipairs(collectTools()) do
                spoofTool(tool)
            end
        end
    end
    if silScanElapsed >= 0.75 then
        silScanElapsed = 0
        silScanTools()
    end
    if silFireElapsed >= 0.09 then
        silFireElapsed = 0
        silAutofireTick()
    end
    if menuElapsed >= 0.15 then
        menuElapsed = 0
        refreshMenu()
    end
end))

local function cleanup()
    if cleaned then
        return
    end
    cleaned = true
    S.esp = false
    S.aim = false
    S.autofire = false
    S.ammo = false
    S.silent = false
    silLockedPlayer = nil
    lockedPlayer = nil
    windowFocused = false
    pcall(function()
        RunService:UnbindFromRenderStep("RBX_LUAU_MCP_SNIPERMENU")
    end)
    pcall(function()
        RunService:UnbindFromRenderStep("RBX_LUAU_MCP_SNIPERMENU_AIM")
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
    for _, entry in pairs(espBotEntries) do
        destroyDrawing(entry.square)
        destroyDrawing(entry.name)
        destroyDrawing(entry.info)
    end
    table.clear(espBotEntries)
    for wrapper, original in pairs(silOriginals) do
        if type(original) == "function" then
            pcall(function()
                hookfunction(wrapper, original)
            end)
        end
    end
    table.clear(silOriginals)
    table.clear(silHooked)
    restoreSpoof()
    menuGui:Destroy()
    if shared.RBX_LUAU_MCP_SNIPERMENU_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_SNIPERMENU_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_SNIPERMENU_Cleanup = cleanup
pcall(function()
    RunService:UnbindFromRenderStep("RBX_LUAU_MCP_SNIPERMENU")
end)
pcall(function()
    RunService:UnbindFromRenderStep("RBX_LUAU_MCP_SNIPERMENU_AIM")
end)
espRefresh()
silScanTools()
RunService:BindToRenderStep("RBX_LUAU_MCP_SNIPERMENU", Enum.RenderPriority.Camera.Value + 1, espStep)
RunService:BindToRenderStep("RBX_LUAU_MCP_SNIPERMENU_AIM", Enum.RenderPriority.Last.Value, rageRenderStep)
refreshMenu()
