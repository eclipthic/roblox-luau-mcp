-- Roblox Luau Helper MCP template: godmode (best-effort client-side)
-- Client-side executor script. Server-side damage validation overrides client changes.
-- HONEST LIMIT: in most games bullet damage is applied by the server and replicated
-- down; setting Humanoid.Health locally does not stop server-authoritative death.
-- This only helps against damage the game applies on the client itself.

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
if type(shared.RBX_LUAU_MCP_GODMODE_Cleanup) == "function" then
    pcall(shared.RBX_LUAU_MCP_GODMODE_Cleanup)
end

local TOGGLE_KEY = Enum.KeyCode.G
local REFRESH_INTERVAL = 0.15

local enabled = true
local cleaned = false
local createdForceField = nil
local conns = {}

local function apply()
    local character = localPlayer.Character
    if not character or not character.Parent then
        createdForceField = nil
        return
    end
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    if humanoid and humanoid.Health > 0 then
        humanoid.Health = humanoid.MaxHealth
    end
    if createdForceField ~= nil and createdForceField.Parent ~= character then
        createdForceField = nil
    end
    if createdForceField == nil and not character:FindFirstChildOfClass("ForceField") then
        local forceField = Instance.new("ForceField")
        forceField.Parent = character
        createdForceField = forceField
    end
end

local function removeForceField()
    if createdForceField ~= nil then
        createdForceField:Destroy()
        createdForceField = nil
    end
end

local function setEnabled(value)
    enabled = value
    if enabled then
        apply()
    else
        removeForceField()
    end
end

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
    removeForceField()
    if shared.RBX_LUAU_MCP_GODMODE_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_GODMODE_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_GODMODE_Cleanup = cleanup

table.insert(conns, UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if gameProcessed then
        return
    end
    if input.KeyCode == TOGGLE_KEY then
        setEnabled(not enabled)
    end
end))

local elapsed = 0
table.insert(conns, RunService.Heartbeat:Connect(function(dt)
    if not enabled then
        return
    end
    elapsed += dt
    if elapsed >= REFRESH_INTERVAL then
        elapsed = 0
        apply()
    end
end))

apply()
