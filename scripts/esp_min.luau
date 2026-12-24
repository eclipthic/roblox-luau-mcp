-- Roblox Luau Helper MCP: Sniper Arena minimal passive ESP (from scratch)
-- READ-ONLY: reads character positions/health and draws with the executor
-- Drawing library. Writes nothing to game instances. Toggle: RightShift.
-- Targets: Players' Characters + Workspace/World-combat Humanoid models.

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
    "RBX_LUAU_MCP_ESPMIN_Cleanup",
    "RBX_LUAU_MCP_SNIPERMENU_Cleanup",
    "RBX_LUAU_MCP_SNIPERRAGE_Cleanup",
    "RBX_LUAU_MCP_MENU_Cleanup",
    "RBX_LUAU_MCP_ESP_Cleanup",
    "RBX_LUAU_MCP_AIMBOT_Cleanup",
    "RBX_LUAU_MCP_FLY_Cleanup",
    "RBX_LUAU_MCP_GODMODE_Cleanup",
    "RBX_LUAU_MCP_AMMO_Cleanup",
    "RBX_LUAU_MCP_SABESP_Cleanup",
    "RBX_LUAU_MCP_WORDSOLVER_Cleanup",
}) do
    if type(shared[key]) == "function" then
        pcall(shared[key])
    end
end

if Drawing == nil or type(Drawing.new) ~= "function" then
    error("Drawing library unavailable in this executor; minimal ESP cannot start", 0)
end

local MAX_DISTANCE = 2500
local enabled = true
local cleaned = false
local conns = {}
local targets = {} -- [model] = {square, name, info, root, humanoid, topOff, botOff}

local function destroyDrawing(drawing)
    pcall(function()
        drawing:Remove()
    end)
end

local function targetPartOf(character)
    if not character then
        return nil
    end
    return character:FindFirstChild("Head") or character:FindFirstChild("HumanoidRootPart") or character.PrimaryPart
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

local function createEntry(displayName)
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
    nameText.Text = displayName
    local infoText = Drawing.new("Text")
    infoText.Visible = false
    infoText.Center = false
    infoText.Outline = true
    infoText.Size = 13
    infoText.Color = Color3.fromRGB(255, 255, 255)
    return { square = square, name = nameText, info = infoText, topOff = 2.6, botOff = 2.9, root = nil, humanoid = nil }
end

local function consider(model, displayName, seen)
    if not model or model.Parent == nil or model == localPlayer.Character then
        return
    end
    local humanoid = model:FindFirstChildOfClass("Humanoid")
    if not humanoid or humanoid.Health <= 0 then
        return
    end
    local root = model:FindFirstChild("HumanoidRootPart") or targetPartOf(model)
    if not root then
        return
    end
    if not targets[model] then
        targets[model] = createEntry(displayName or model.Name)
    end
    local topOff, botOff = boxOffsets(model, root)
    targets[model].topOff = topOff
    targets[model].botOff = botOff
    targets[model].root = root
    targets[model].humanoid = humanoid
    seen[model] = true
end

local function refreshTargets()
    local seen = {}
    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= localPlayer and player.Character then
            consider(player.Character, player.DisplayName, seen)
        end
    end
    for _, model in ipairs(workspace:GetChildren()) do
        if model:IsA("Model") then
            consider(model, model.Name, seen)
        end
    end
    local worldFolder = workspace:FindFirstChild("World")
    local combatFolder = worldFolder and worldFolder:FindFirstChild("combat")
    if combatFolder then
        for _, model in ipairs(combatFolder:GetChildren()) do
            consider(model, model.Name, seen)
            if model:IsA("Folder") then
                for _, nested in ipairs(model:GetChildren()) do
                    consider(nested, nested.Name, seen)
                end
            end
        end
    end
    local highlightFolder = workspace:FindFirstChild("Highlight")
    local xrayFolder = highlightFolder and highlightFolder:FindFirstChild("EnemyXRay")
    local holderFolder = xrayFolder and xrayFolder:FindFirstChild("HighlightHolder")
    if holderFolder then
        for _, model in ipairs(holderFolder:GetChildren()) do
            consider(model, model.Name, seen)
        end
    end
    if combatFolder then
        for _, subName in ipairs({ "Entities", "Instances" }) do
            local subFolder = combatFolder:FindFirstChild(subName)
            if subFolder then
                for _, model in ipairs(subFolder:GetChildren()) do
                    consider(model, model.Name, seen)
                    if model:IsA("Folder") then
                        for _, nested in ipairs(model:GetChildren()) do
                            consider(nested, nested.Name, seen)
                        end
                    end
                end
            end
        end
    end
    local stale = {}
    for model in pairs(targets) do
        if not seen[model] or model.Parent == nil then
            table.insert(stale, model)
        end
    end
    for _, model in ipairs(stale) do
        local entry = targets[model]
        destroyDrawing(entry.square)
        destroyDrawing(entry.name)
        destroyDrawing(entry.info)
        targets[model] = nil
    end
end

local function hideEntry(entry)
    entry.square.Visible = false
    entry.name.Visible = false
    entry.info.Visible = false
end

local function renderStep()
    if not enabled then
        return
    end
    local cam = workspace.CurrentCamera
    if not cam then
        return
    end
    for model, entry in pairs(targets) do
        local root = entry.root
        local humanoid = entry.humanoid
        if not root or not root.Parent or not humanoid or humanoid.Health <= 0 or model.Parent == nil then
            hideEntry(entry)
            continue
        end
        local distance = (cam.CFrame.Position - root.Position).Magnitude
        if distance > MAX_DISTANCE then
            hideEntry(entry)
            continue
        end
        local rootScreen = cam:WorldToViewportPoint(root.Position)
        if rootScreen.Z <= 0 then
            hideEntry(entry)
            continue
        end
        local focal = (cam.ViewportSize.Y * 0.5) / math.tan(math.rad(cam.FieldOfView * 0.5))
        local height = ((entry.topOff or 2.6) + (entry.botOff or 2.9)) * focal / math.max(1, distance)
        if height < 4 then
            hideEntry(entry)
            continue
        end
        local width = math.clamp(height * 0.55, 8, 2000)
        local left = topScreen.X - width * 0.5
        local topY = rootScreen.Y - (entry.topOff or 2.6) * focal / math.max(1, distance)
        entry.square.Position = Vector2.new(left, topY)
        entry.square.Size = Vector2.new(width, height)
        entry.square.Visible = true
        entry.name.Position = Vector2.new(left, topY - 18)
        entry.name.Visible = true
        entry.info.Text = string.format("%dm | %d HP", math.floor(distance + 0.5), math.floor(humanoid.Health + 0.5))
        entry.info.Position = Vector2.new(left, topY + height + 3)
        entry.info.Visible = true
    end
end

local function setEnabled(value)
    enabled = value
    if not enabled then
        for _, entry in pairs(targets) do
            hideEntry(entry)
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
    if input.KeyCode == Enum.KeyCode.RightShift then
        setEnabled(not enabled)
    end
end))

local refreshElapsed = 0
table.insert(conns, RunService.Heartbeat:Connect(function(dt)
    refreshElapsed += dt
    if refreshElapsed >= 0.4 then
        refreshElapsed = 0
        refreshTargets()
    end
end))

local function cleanup()
    if cleaned then
        return
    end
    cleaned = true
    enabled = false
    pcall(function()
        RunService:UnbindFromRenderStep("RBX_LUAU_MCP_ESPMIN")
    end)
    for _, conn in ipairs(conns) do
        conn:Disconnect()
    end
    table.clear(conns)
    for _, entry in pairs(targets) do
        destroyDrawing(entry.square)
        destroyDrawing(entry.name)
        destroyDrawing(entry.info)
    end
    table.clear(targets)
    if shared.RBX_LUAU_MCP_ESPMIN_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_ESPMIN_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_ESPMIN_Cleanup = cleanup
pcall(function()
    RunService:UnbindFromRenderStep("RBX_LUAU_MCP_ESPMIN")
end)
refreshTargets()
RunService:BindToRenderStep("RBX_LUAU_MCP_ESPMIN", Enum.RenderPriority.Camera.Value + 1, renderStep)
