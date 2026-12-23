-- Roblox Luau Helper MCP: silent aim (fires with camera snapped to target only
-- during the weapon's own Activated handler, then camera is restored).
-- Client-side executor script. Works only if the gun reads the camera/mouse
-- synchronously inside its Activated handler and registers hits client-side
-- (custom replication games that validate on the server may ignore this).
-- Toggle: T. Hold nothing - just shoot normally while enabled.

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
if type(shared.RBX_LUAU_MCP_SNAPFIRE_Cleanup) == "function" then
    pcall(shared.RBX_LUAU_MCP_SNAPFIRE_Cleanup)
end

local FOV_RADIUS = 300
local MAX_DISTANCE = 1000
local TEAM_CHECK = true

local enabled = true
local cleaned = false
local windowFocused = true
local hooked = {}
local originals = {}
local conns = {}

local function findTarget()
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
            local sameTeam = TEAM_CHECK and player.Team ~= nil and player.Team == localPlayer.Team
            if not sameTeam then
                local character = player.Character
                local humanoid = character and character:FindFirstChildOfClass("Humanoid")
                local part = character and (character:FindFirstChild("Head") or character:FindFirstChild("HumanoidRootPart"))
                if humanoid and humanoid.Health > 0 and part then
                    local targetPosition = part.Position
                    local distance = (cam.CFrame.Position - targetPosition).Magnitude
                    if distance <= MAX_DISTANCE then
                        local screenPosition, onScreen = cam:WorldToViewportPoint(targetPosition)
                        if onScreen and screenPosition.Z > 0 then
                            local dx = screenPosition.X - centerX
                            local dy = screenPosition.Y - centerY
                            local score = math.sqrt(dx * dx + dy * dy)
                            if score <= FOV_RADIUS and score < bestScore then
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

local function makeWrapper(originalFn)
    return function(...)
        if not enabled or not windowFocused then
            return originalFn(...)
        end
        if UserInputService:GetFocusedTextBox() then
            return originalFn(...)
        end
        local targetPosition, cam = findTarget()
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
    end
end))

local elapsed = 0
table.insert(conns, RunService.Heartbeat:Connect(function(dt)
    elapsed += dt
    if elapsed >= 0.75 then
        elapsed = 0
        scanTools()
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
    if shared.RBX_LUAU_MCP_SNAPFIRE_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_SNAPFIRE_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_SNAPFIRE_Cleanup = cleanup
scanTools()
