-- Roblox Luau Helper MCP: wallshoot (client raycast passes through map geometry)
-- Client-side executor script. Server-validated shots are NOT affected:
-- if the server raycasts/validates hits itself, walls still block there.
-- Mechanism: sets CanQuery=false on non-character BaseParts so client-side
-- Workspace:Raycast queries ignore walls. Characters stay queryable.
-- Toggle: V.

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
if type(shared.RBX_LUAU_MCP_WALLSHOOT_Cleanup) == "function" then
    pcall(shared.RBX_LUAU_MCP_WALLSHOOT_Cleanup)
end

local enabled = true
local cleaned = false
local changedParts = {}
local conns = {}

local function characterSet()
    local set = {}
    for _, player in ipairs(Players:GetPlayers()) do
        local character = player.Character
        if character then
            set[character] = true
        end
    end
    return set
end

local function isCharacterPart(part, charSet)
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

local function scan()
    local charSet = characterSet()
    for part in pairs(changedParts) do
        if part.Parent == nil then
            changedParts[part] = nil
        end
    end
    for _, descendant in ipairs(workspace:GetDescendants()) do
        if descendant:IsA("BasePart") and descendant.CanQuery then
            if not isCharacterPart(descendant, charSet) then
                descendant.CanQuery = false
                changedParts[descendant] = true
            end
        end
    end
end

local function restoreAll()
    for part in pairs(changedParts) do
        if part.Parent ~= nil then
            part.CanQuery = true
        end
    end
    table.clear(changedParts)
end

local function setEnabled(value)
    enabled = value
    if enabled then
        scan()
    else
        restoreAll()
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
    restoreAll()
    if shared.RBX_LUAU_MCP_WALLSHOOT_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_WALLSHOOT_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_WALLSHOOT_Cleanup = cleanup

table.insert(conns, UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if gameProcessed then
        return
    end
    if UserInputService:GetFocusedTextBox() then
        return
    end
    if input.KeyCode == Enum.KeyCode.V then
        setEnabled(not enabled)
    end
end))

local elapsed = 0
table.insert(conns, RunService.Heartbeat:Connect(function(dt)
    if not enabled then
        return
    end
    elapsed += dt
    if elapsed >= 1 then
        elapsed = 0
        scan()
    end
end))

scan()
