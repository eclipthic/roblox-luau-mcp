-- Roblox Luau Helper MCP template: aimbot
-- Client-side executor script. Server-side validation/game scripts may override client changes.
-- activation=hold; aim key: E

local function sharedEnv()
    if type(getgenv) == "function" then
        return getgenv()
    end
    return _G
end
local shared = sharedEnv()
if type(shared.RBX_LUAU_MCP_AIMBOT_Cleanup) == "function" then
    pcall(shared.RBX_LUAU_MCP_AIMBOT_Cleanup)
end

local function resolveKey(name)
    local ok, key = pcall(function()
        return Enum.KeyCode[name]
    end)
    if ok and typeof(key) == "EnumItem" then
        return key
    end
    return nil
end

local CONFIG = {
    fovRadius = 180,
    smoothing = 0.25,
    maxDistance = 1000,
    teamCheck = true,
    visibilityCheck = true,
    activation = "hold",
    aimKey = "E",
    targetPart = "head",
}

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local localPlayer = Players.LocalPlayer

local STEP_NAME = "RBX_LUAU_MCP_AIMBOT"
local cleaned = false
local windowFocused = true

local aimKey = resolveKey(CONFIG.aimKey)
if CONFIG.activation == "hold" and not aimKey then
    error("Invalid aimKey '" .. CONFIG.aimKey .. "'; use an Enum.KeyCode member name such as E", 0)
end

local function getTargetPosition(player)
    local character = player.Character
    if not character then
        return nil, nil
    end
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    if not humanoid or humanoid.Health <= 0 then
        return nil, nil
    end
    local part
    if CONFIG.targetPart == "torso" then
        part = character:FindFirstChild("UpperTorso") or character:FindFirstChild("Torso") or character:FindFirstChild("HumanoidRootPart")
    else
        part = character:FindFirstChild("Head") or character:FindFirstChild("HumanoidRootPart")
    end
    if not part then
        return nil, nil
    end
    return part.Position, character
end

local function hasLineOfSight(targetCharacter, targetPosition, cam)
    if not CONFIG.visibilityCheck then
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

local function findTarget(cam)
    local viewport = cam.ViewportSize
    local centerX = viewport.X * 0.5
    local centerY = viewport.Y * 0.5
    local bestPosition = nil
    local bestScore = math.huge
    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= localPlayer then
            local sameTeam = CONFIG.teamCheck and player.Team ~= nil and player.Team == localPlayer.Team
            if not sameTeam then
                local targetPosition, targetCharacter = getTargetPosition(player)
                if targetPosition and targetCharacter then
                    local distance = (cam.CFrame.Position - targetPosition).Magnitude
                    if distance <= CONFIG.maxDistance then
                        local screenPosition, onScreen = cam:WorldToViewportPoint(targetPosition)
                        if onScreen and screenPosition.Z > 0 and hasLineOfSight(targetCharacter, targetPosition, cam) then
                            local dx = screenPosition.X - centerX
                            local dy = screenPosition.Y - centerY
                            local score = math.sqrt(dx * dx + dy * dy)
                            if score <= CONFIG.fovRadius and score < bestScore then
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

local function onRenderStep(dt)
    if not windowFocused then
        return
    end
    if UserInputService:GetFocusedTextBox() then
        return
    end
    if CONFIG.activation == "hold" and not (UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2) or UserInputService:IsKeyDown(aimKey)) then
        return
    end
    local cam = workspace.CurrentCamera
    if not cam then
        return
    end
    local targetPosition = findTarget(cam)
    if not targetPosition then
        return
    end
    local camPosition = cam.CFrame.Position
    if (targetPosition - camPosition).Magnitude < 0.001 then
        return
    end
    local desired = CFrame.lookAt(camPosition, targetPosition)
    local alpha = 1 - (1 - CONFIG.smoothing) ^ (dt * 60)
    alpha = math.clamp(alpha, 0, 1)
    cam.CFrame = cam.CFrame:Lerp(desired, alpha)
end

local focusConn = UserInputService.WindowFocused:Connect(function()
    windowFocused = true
end)
local blurConn = UserInputService.WindowFocusReleased:Connect(function()
    windowFocused = false
end)

local function cleanup()
    if cleaned then
        return
    end
    cleaned = true
    windowFocused = false
    pcall(function()
        RunService:UnbindFromRenderStep(STEP_NAME)
    end)
    focusConn:Disconnect()
    blurConn:Disconnect()
    if shared.RBX_LUAU_MCP_AIMBOT_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_AIMBOT_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_AIMBOT_Cleanup = cleanup
pcall(function()
    RunService:UnbindFromRenderStep(STEP_NAME)
end)
RunService:BindToRenderStep(STEP_NAME, Enum.RenderPriority.Camera.Value + 1, onRenderStep)
