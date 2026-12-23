-- Roblox Luau Helper MCP: Steal a Brainrot legit-range prompt assist
-- READ-ONLY movement: this script never moves the character, changes speed,
-- or fires prompts from beyond their MaxActivationDistance. It only calls
-- fireproximityprompt on prompts that are already Enabled (in range) and
-- within 10.5 studs, once per prompt, with a 1s global cooldown.
-- Server still validates purchases/steals (lock state, funds, slots).
-- Toggle: B.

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
if type(shared.RBX_LUAU_MCP_SAASSIST_Cleanup) == "function" then
    pcall(shared.RBX_LUAU_MCP_SAASSIST_Cleanup)
end

if type(fireproximityprompt) ~= "function" then
    error("fireproximityprompt unavailable in this executor", 0)
end

local MAX_FIRE_DISTANCE = 10.5
local GLOBAL_COOLDOWN = 1.0
local DENYLIST = { Cash = true, FriendPanel = true }

local enabled = true
local cleaned = false
local conns = {}
local firedPrompts = {}
local lastFireAt = 0
local cachedStealPrompts = {} -- {prompt, attachment, objectText}
local cacheElapsed = 0
local scanElapsed = 0

local function fireOnce(prompt)
    local now = os.clock()
    if now - lastFireAt < GLOBAL_COOLDOWN then
        return false
    end
    if firedPrompts[prompt] then
        return false
    end
    firedPrompts[prompt] = true
    lastFireAt = now
    local ok = pcall(function()
        fireproximityprompt(prompt)
    end)
    return ok
end

local function promptWorldPosition(prompt)
    local parent = prompt.Parent
    if parent and parent:IsA("Attachment") then
        return parent.WorldPosition
    end
    if parent and parent:IsA("BasePart") then
        return parent.Position
    end
    return nil
end

local function refreshStealCache()
    cachedStealPrompts = {}
    local plots = workspace:FindFirstChild("Plots")
    if not plots then
        return
    end
    for _, plot in ipairs(plots:GetChildren()) do
        local podiums = plot:FindFirstChild("AnimalPodiums")
        if podiums then
            for _, podium in ipairs(podiums:GetChildren()) do
                for _, descendant in ipairs(podium:GetDescendants()) do
                    if descendant:IsA("ProximityPrompt") and descendant.ActionText == "Steal" then
                        table.insert(cachedStealPrompts, {
                            prompt = descendant,
                            objectText = tostring(descendant.ObjectText),
                        })
                        break
                    end
                end
            end
        end
    end
end

local function ownSlotCount(hrp)
    local plots = workspace:FindFirstChild("Plots")
    if not plots then
        return 0
    end
    local best = nil
    local bestD = math.huge
    for _, plot in ipairs(plots:GetChildren()) do
        local root = plot:FindFirstChild("MainRoot")
        if root then
            local d = (root.Position - hrp.Position).Magnitude
            if d < bestD then
                bestD = d
                best = plot
            end
        end
    end
    if not best then
        return 0
    end
    local used = 0
    for _, child in ipairs(best:GetChildren()) do
        if child:IsA("Model") and not DENYLIST[child.Name] then
            used += 1
        end
    end
    return used
end

local function assistTick()
    if not enabled then
        return
    end
    local character = localPlayer.Character
    local hrp = character and character:FindFirstChild("HumanoidRootPart")
    if not hrp then
        return
    end
    if UserInputService:GetFocusedTextBox() then
        return
    end

    -- Carpet purchase: prompt already Enabled means genuinely in range.
    for _, model in ipairs(workspace:GetChildren()) do
        if model:IsA("Model") then
            local part = model:FindFirstChild("Part")
            local attachment = part and part:FindFirstChild("PromptAttachment")
            if attachment then
                for _, child in ipairs(attachment:GetChildren()) do
                    if child:IsA("ProximityPrompt") and child.ActionText == "Purchase" and child.Enabled then
                        local pos = promptWorldPosition(child)
                        if pos and (hrp.Position - pos).Magnitude <= MAX_FIRE_DISTANCE then
                            if fireOnce(child) then
                                return
                            end
                        end
                    end
                end
            end
        end
    end

    -- Base steal: only when in range, only if own slots not at absolute cap.
    if ownSlotCount(hrp) >= 27 then
        return
    end
    for _, entry in ipairs(cachedStealPrompts) do
        local prompt = entry.prompt
        if prompt.Parent ~= nil and prompt.Enabled then
            local pos = promptWorldPosition(prompt)
            if pos and (hrp.Position - pos).Magnitude <= MAX_FIRE_DISTANCE then
                if fireOnce(prompt) then
                    return
                end
            end
        end
    end
end

table.insert(conns, UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if gameProcessed then
        return
    end
    if UserInputService:GetFocusedTextBox() then
        return
    end
    if input.KeyCode == Enum.KeyCode.B then
        enabled = not enabled
    end
end))

table.insert(conns, RunService.Heartbeat:Connect(function(dt)
    cacheElapsed += dt
    scanElapsed += dt
    if cacheElapsed >= 2 then
        cacheElapsed = 0
        refreshStealCache()
    end
    if scanElapsed >= 0.5 then
        scanElapsed = 0
        assistTick()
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
    if shared.RBX_LUAU_MCP_SAASSIST_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_SAASSIST_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_SAASSIST_Cleanup = cleanup
refreshStealCache()
