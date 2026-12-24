-- Roblox Luau Helper MCP: Sniper Arena silent rage (v2, hands-free)
-- Silent aim: hooks the weapon Tool.Activated handlers. On each shot the
-- camera is snapped to the locked enemy head ONLY for the duration of the
-- game's own fire handler, then restored in the same call - no visible
-- camera movement. Target = nearest alive enemy by world distance (any
-- screen position, including behind the camera). Self-fire: while enabled,
-- a locked target with line-of-sight gets virtual mouse clicks (or
-- Tool:Activate bursts as fallback) until it dies or leaves range.
-- No WalkSpeed/fly/teleport/noclip. Toggle: T.
-- DBG line (top-left Drawing text) shows lock / hits mismatches immediately.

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
    "RBX_LUAU_MCP_SILENTRAGE_Cleanup",
    "RBX_LUAU_MCP_SNAPFIRE_Cleanup",
    "RBX_LUAU_MCP_SNIPERRAGE_Cleanup",
    "RBX_LUAU_MCP_SNIPERMENU_Cleanup",
    "RBX_LUAU_MCP_MENU_Cleanup",
}) do
    if type(shared[key]) == "function" then
        pcall(shared[key])
    end
end

if Drawing == nil or type(Drawing.new) ~= "function" then
    error("Drawing library unavailable in this executor; silent rage cannot start", 0)
end

local fireMethod = "activate"
if type(mouseclick1) == "function" then
    fireMethod = "click"
elseif type(mouse1press) == "function" and type(mouse1release) == "function" then
    fireMethod = "press"
end

local MAX_DISTANCE = 2500
local TEAM_CHECK = true

local enabled = true
local cleaned = false
local windowFocused = true
local conns = {}
local hooked = {}
local originals = {}
local lockedPlayer = nil
local nextFireAt = 0
local dbgTries = 0
local dbgHits = 0
local dbgErr = "-"
local dbgDist = -1
local dbgLos = "?"

local function isTeammate(player)
    return TEAM_CHECK and player.Team ~= nil and player.Team == localPlayer.Team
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
    local part = character:FindFirstChild("Head") or character:FindFirstChild("HumanoidRootPart") or character.PrimaryPart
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

local function findNearestEnemy()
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
                if distance <= MAX_DISTANCE and distance < bestDistance then
                    bestDistance = distance
                    bestPlayer = player
                    bestPart = part
                end
            end
        end
    end
    return bestPlayer, bestPart
end

local function lockedValid()
    if not lockedPlayer or isTeammate(lockedPlayer) then
        return nil, nil
    end
    local character, part = aliveCharacter(lockedPlayer)
    if not character or not part then
        return nil, nil
    end
    local cam = workspace.CurrentCamera
    if not cam then
        return nil, nil
    end
    if (cam.CFrame.Position - part.Position).Magnitude > MAX_DISTANCE then
        return nil, nil
    end
    return character, part
end

local function makeWrapper(originalFn)
    return function(...)
        if not enabled or not windowFocused then
            return originalFn(...)
        end
        if UserInputService:GetFocusedTextBox() then
            return originalFn(...)
        end
        local cam = workspace.CurrentCamera
        if not cam then
            return originalFn(...)
        end
        local character, part = lockedValid()
        if not character then
            local acquiredPlayer, acquiredPart = findNearestEnemy()
            if not acquiredPlayer then
                return originalFn(...)
            end
            lockedPlayer = acquiredPlayer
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
        dbgHits += 1
        local results = table.pack(pcall(originalFn, ...))
        cam.CFrame = savedCFrame
        if results[1] then
            return table.unpack(results, 2, results.n)
        end
        error(results[2])
    end
end

local function hookTool(tool)
    local okConnections, connections = pcall(function()
        return getconnections(tool.Activated)
    end)
    if not okConnections or type(connections) ~= "table" then
        return
    end
    for _, connection in ipairs(connections) do
        local fn = connection.Function
        if type(fn) == "function" and not hooked[fn] then
            local wrapper = makeWrapper(fn)
            local okHook, original = pcall(function()
                return hookfunction(fn, wrapper)
            end)
            if okHook then
                hooked[fn] = wrapper
                originals[wrapper] = original
            end
        end
    end
end

local function scanTools()
    local character = localPlayer.Character
    if character then
        for _, child in ipairs(character:GetChildren()) do
            if child:IsA("Tool") then
                hookTool(child)
            end
        end
    end
    local backpack = localPlayer:FindFirstChild("Backpack")
    if backpack then
        for _, child in ipairs(backpack:GetChildren()) do
            if child:IsA("Tool") then
                hookTool(child)
            end
        end
    end
end

local function equippedTool()
    local char = localPlayer.Character
    if not char then
        return nil
    end
    for _, child in ipairs(char:GetChildren()) do
        if child:IsA("Tool") then
            return child
        end
    end
    local backpack = localPlayer:FindFirstChild("Backpack")
    if backpack then
        for _, child in ipairs(backpack:GetChildren()) do
            if child:IsA("Tool") then
                local humanoid = char:FindFirstChildOfClass("Humanoid")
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

local debugText = Drawing.new("Text")
debugText.Visible = true
debugText.Center = false
debugText.Outline = true
debugText.Size = 15
debugText.Color = Color3.fromRGB(255, 200, 80)
debugText.Position = Vector2.new(12, 420)
debugText.Text = "SILENT loading..."

local function fireOnce()
    if fireMethod == "click" then
        local cam = workspace.CurrentCamera
        local ok, err = pcall(function()
            mouseclick1(cam.ViewportSize.X * 0.5, cam.ViewportSize.Y * 0.5)
        end)
        if not ok then
            dbgErr = tostring(err)
        end
    elseif fireMethod == "press" then
        local ok, err = pcall(function()
            mouse1press()
        end)
        if not ok then
            dbgErr = tostring(err)
        end
        pcall(function()
            mouse1release()
        end)
    else
        local tool = equippedTool()
        if tool then
            local ok, err = pcall(function()
                tool:Activate()
            end)
            if not ok then
                dbgErr = tostring(err)
            end
        else
            dbgErr = "no tool"
        end
    end
end

local function autofireTick()
    if not enabled or not windowFocused then
        return
    end
    if UserInputService:GetFocusedTextBox() then
        return
    end
    local cam = workspace.CurrentCamera
    if not cam then
        return
    end
    local character, part = lockedValid()
    if not character then
        local acquiredPlayer, acquiredPart = findNearestEnemy()
        if not acquiredPlayer then
            lockedPlayer = nil
            dbgDist = -1
            dbgLos = "?"
            return
        end
        lockedPlayer = acquiredPlayer
        character = acquiredPlayer.Character
        part = acquiredPart
    end
    dbgDist = math.floor((cam.CFrame.Position - part.Position).Magnitude)
    dbgLos = tostring(hasLineOfSight(character, part.Position, cam))
    if dbgLos == "false" then
        return
    end
    local now = os.clock()
    if now < nextFireAt then
        return
    end
    nextFireAt = now + 0.09
    dbgTries += 1
    fireOnce()
end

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
    if input.KeyCode == Enum.KeyCode.T then
        enabled = not enabled
        if not enabled then
            lockedPlayer = nil
            debugText.Visible = false
        else
            debugText.Visible = true
        end
    end
end))

local scanElapsed = 0
local fireElapsed = 0
local debugElapsed = 0
table.insert(conns, RunService.Heartbeat:Connect(function(dt)
    scanElapsed += dt
    fireElapsed += dt
    debugElapsed += dt
    if scanElapsed >= 0.75 then
        scanElapsed = 0
        scanTools()
    end
    if fireElapsed >= 0.09 then
        fireElapsed = 0
        autofireTick()
    end
    if debugElapsed >= 0.5 then
        debugElapsed = 0
        local hookCount = 0
        for _ in pairs(originals) do
            hookCount += 1
        end
        debugText.Text = string.format(
            "SILENT %s lock=%s d=%s LOS=%s hits=%d tries=%d hooks=%d err=%s",
            fireMethod,
            lockedPlayer and lockedPlayer.Name or "-",
            dbgDist >= 0 and tostring(dbgDist) or "-",
            dbgLos,
            dbgHits,
            dbgTries,
            hookCount,
            dbgErr
        )
    end
end))

local function cleanup()
    if cleaned then
        return
    end
    cleaned = true
    enabled = false
    for _, conn in ipairs(conns) do
        conn:Disconnect()
    end
    table.clear(conns)
    for wrapper, original in pairs(originals) do
        if type(original) == "function" then
            pcall(function()
                hookfunction(wrapper, original)
            end)
        end
    end
    table.clear(originals)
    table.clear(hooked)
    pcall(function()
        debugText:Remove()
    end)
    if shared.RBX_LUAU_MCP_SILENTRAGE_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_SILENTRAGE_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_SILENTRAGE_Cleanup = cleanup
scanTools()
