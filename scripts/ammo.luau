-- Roblox Luau Helper MCP: infinite ammo + rapid fire (best-effort, client-side)
-- Client-side executor script. If the server validates ammo/fire-rate itself,
-- spoofed values are overridden there and this has no effect on the server.
-- Mechanism (generic, per equipped/backpack Tool):
--   * ammo-like Attributes / IntValues (ammo, magazine, reserve, clip) -> 9999
--   * fire-rate/delay/reload Attributes -> near-zero delay (or huge RPM)
--   * optional macro: while LMB held on a gun-class Tool, spam Tool:Activate()
-- Toggle: H (master on/off, restored originals on disable).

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
if type(shared.RBX_LUAU_MCP_AMMO_Cleanup) == "function" then
    pcall(shared.RBX_LUAU_MCP_AMMO_Cleanup)
end

local GUN_NAMES = {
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

local enabled = true
local cleaned = false
local conns = {}
local origAttrs = {} -- [tool][key] = original value
local origValues = {} -- [valueObject] = original number
local lastMacroAt = 0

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

local function restoreAll()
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

local function equippedGun()
    local character = localPlayer.Character
    if not character then
        return nil
    end
    for _, child in ipairs(character:GetChildren()) do
        if child:IsA("Tool") and GUN_NAMES[child.Name] then
            return child
        end
    end
    return nil
end

local function setEnabled(value)
    enabled = value
    if not enabled then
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
    if shared.RBX_LUAU_MCP_AMMO_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_AMMO_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_AMMO_Cleanup = cleanup

table.insert(conns, UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if gameProcessed then
        return
    end
    if UserInputService:GetFocusedTextBox() then
        return
    end
    if input.KeyCode == Enum.KeyCode.H then
        setEnabled(not enabled)
    end
end))

local spoofElapsed = 0
table.insert(conns, RunService.Heartbeat:Connect(function(dt)
    spoofElapsed += dt
    if spoofElapsed >= 0.25 then
        spoofElapsed = 0
        if enabled then
            for _, tool in ipairs(collectTools()) do
                spoofTool(tool)
            end
        end
    end
    if enabled and not UserInputService:GetFocusedTextBox() then
        if UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1) then
            local gun = equippedGun()
            if gun then
                local now = os.clock()
                if now - lastMacroAt >= 0.045 then
                    lastMacroAt = now
                    pcall(function()
                        gun:Activate()
                    end)
                end
            end
        end
    end
end))
