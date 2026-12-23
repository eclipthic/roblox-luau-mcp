-- Roblox Luau Helper MCP template: esp
-- Client-side executor script. Server-side validation/game scripts may override client changes.
-- renderer=gui; toggle key: RightShift

local function sharedEnv()
    if type(getgenv) == "function" then
        return getgenv()
    end
    return _G
end
local shared = sharedEnv()
if type(shared.RBX_LUAU_MCP_ESP_Cleanup) == "function" then
    pcall(shared.RBX_LUAU_MCP_ESP_Cleanup)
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
    renderer = "gui",
    maxDistance = 1000,
    teamCheck = true,
    boxColor = Color3.fromRGB(255, 59, 48),
    showName = true,
    showDistance = true,
    showHealth = true,
    textSize = 14,
    toggleKey = "RightShift",
}

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local localPlayer = Players.LocalPlayer

local STEP_NAME = "RBX_LUAU_MCP_ESP"
local enabled = true
local cleaned = false
local entries = {}
local gui = nil

if CONFIG.renderer == "drawing" then
    if Drawing == nil then
        error("renderer='drawing' requires an executor with the Drawing library; use renderer='gui' instead", 0)
    end
elseif CONFIG.renderer ~= "gui" then
    error("Unknown renderer: " .. tostring(CONFIG.renderer), 0)
end

if CONFIG.renderer == "gui" then
    local playerGui = localPlayer:FindFirstChild("PlayerGui") or localPlayer:WaitForChild("PlayerGui", 5)
    if not playerGui then
        error("PlayerGui is unavailable", 0)
    end
    gui = Instance.new("ScreenGui")
    gui.Name = "RBX_LUAU_MCP_ESP"
    gui.IgnoreGuiInset = true
    gui.ResetOnSpawn = false
    gui.DisplayOrder = 999
    gui.Parent = playerGui
end

local function newLabel()
    local label = Instance.new("TextLabel")
    label.BackgroundTransparency = 1
    label.AnchorPoint = Vector2.new(0.5, 0)
    label.TextColor3 = Color3.fromRGB(255, 255, 255)
    label.TextStrokeTransparency = 0
    label.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
    label.Font = Enum.Font.Code
    label.TextSize = CONFIG.textSize
    label.TextXAlignment = Enum.TextXAlignment.Center
    label.Size = UDim2.fromOffset(260, CONFIG.textSize + 6)
    label.Visible = false
    label.Parent = gui
    return label
end

local function newGuiBox()
    local box = Instance.new("Frame")
    box.BackgroundTransparency = 1
    box.BorderSizePixel = 0
    box.Visible = false
    box.Parent = gui
    local stroke = Instance.new("UIStroke")
    stroke.Color = CONFIG.boxColor
    stroke.Thickness = 1
    stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    stroke.Parent = box
    return box
end

local function createEntry()
    if CONFIG.renderer == "drawing" then
        local box = Drawing.new("Square")
        box.Visible = false
        box.Color = CONFIG.boxColor
        box.Thickness = 1
        box.Filled = false
        local nameText = Drawing.new("Text")
        nameText.Visible = false
        nameText.Color = Color3.fromRGB(255, 255, 255)
        nameText.Size = CONFIG.textSize
        nameText.Center = true
        nameText.Outline = true
        nameText.Text = ""
        local infoText = Drawing.new("Text")
        infoText.Visible = false
        infoText.Color = Color3.fromRGB(255, 255, 255)
        infoText.Size = math.max(10, CONFIG.textSize - 2)
        infoText.Center = true
        infoText.Outline = true
        infoText.Text = ""
        return {
            kind = "drawing",
            box = box,
            name = nameText,
            info = infoText,
            hide = function()
                box.Visible = false
                nameText.Visible = false
                infoText.Visible = false
            end,
            destroy = function()
                pcall(function()
                    box:Remove()
                end)
                pcall(function()
                    nameText:Remove()
                end)
                pcall(function()
                    infoText:Remove()
                end)
            end,
        }
    end
    local box = newGuiBox()
    local nameLabel = newLabel()
    local infoLabel = newLabel()
    return {
        kind = "gui",
        box = box,
        name = nameLabel,
        info = infoLabel,
        hide = function()
            box.Visible = false
            nameLabel.Visible = false
            infoLabel.Visible = false
        end,
        destroy = function()
            box:Destroy()
            nameLabel:Destroy()
            infoLabel:Destroy()
        end,
    }
end

local function destroyEntry(player)
    local entry = entries[player]
    if not entry then
        return
    end
    entries[player] = nil
    entry.destroy()
end

local function hideAll()
    for _, entry in pairs(entries) do
        entry.hide()
    end
end

local function refreshEntry(player, entry, cam)
    if player == localPlayer then
        entry.hide()
        return
    end
    if CONFIG.teamCheck and player.Team ~= nil and player.Team == localPlayer.Team then
        entry.hide()
        return
    end
    local character = player.Character
    local humanoid = character and character:FindFirstChildOfClass("Humanoid")
    local root = character and (character:FindFirstChild("HumanoidRootPart") or character.PrimaryPart)
    if not character or not humanoid or not root or humanoid.Health <= 0 then
        entry.hide()
        return
    end
    local distance = (cam.CFrame.Position - root.Position).Magnitude
    if distance > CONFIG.maxDistance then
        entry.hide()
        return
    end
    local boxCF, boxSize = character:GetBoundingBox()
    local halfHeight = boxSize.Y * 0.5
    local topPos = boxCF.Position + Vector3.new(0, halfHeight, 0)
    local bottomPos = boxCF.Position - Vector3.new(0, halfHeight, 0)
    local topScreen, topVisible = cam:WorldToViewportPoint(topPos)
    local bottomScreen, bottomVisible = cam:WorldToViewportPoint(bottomPos)
    if not topVisible or not bottomVisible then
        entry.hide()
        return
    end
    if topScreen.Z <= 0 or bottomScreen.Z <= 0 then
        entry.hide()
        return
    end
    local height = math.abs(bottomScreen.Y - topScreen.Y)
    if height < 4 then
        entry.hide()
        return
    end
    local width = math.clamp(height * 0.55, 8, 2000)
    local left = topScreen.X - width * 0.5
    local topY = math.min(topScreen.Y, bottomScreen.Y)
    local centerX = left + width * 0.5
    local infoParts = {}
    if CONFIG.showDistance then
        table.insert(infoParts, string.format("%dm", math.floor(distance + 0.5)))
    end
    if CONFIG.showHealth then
        table.insert(infoParts, string.format("%d HP", math.floor(humanoid.Health + 0.5)))
    end
    local infoText = table.concat(infoParts, " | ")
    if entry.kind == "drawing" then
        entry.box.Position = Vector2.new(left, topY)
        entry.box.Size = Vector2.new(width, height)
        entry.box.Visible = true
        entry.name.Text = player.DisplayName
        entry.name.Position = Vector2.new(centerX, topY - CONFIG.textSize - 6)
        entry.name.Visible = CONFIG.showName
        entry.info.Text = infoText
        entry.info.Position = Vector2.new(centerX, topY + height + 4)
        entry.info.Visible = #infoText > 0
    else
        entry.box.Position = UDim2.fromOffset(math.floor(left), math.floor(topY))
        entry.box.Size = UDim2.fromOffset(math.floor(width), math.floor(height))
        entry.box.Visible = true
        entry.name.Text = player.DisplayName
        entry.name.Position = UDim2.fromOffset(math.floor(centerX), math.floor(topY - CONFIG.textSize - 6))
        entry.name.Visible = CONFIG.showName
        entry.info.Text = infoText
        entry.info.Position = UDim2.fromOffset(math.floor(centerX), math.floor(topY + height + 4))
        entry.info.Visible = #infoText > 0
    end
end

local function render()
    if not enabled then
        return
    end
    local cam = workspace.CurrentCamera
    if not cam then
        hideAll()
        return
    end
    for _, player in ipairs(Players:GetPlayers()) do
        local entry = entries[player]
        if not entry then
            entry = createEntry()
            entries[player] = entry
        end
        refreshEntry(player, entry, cam)
    end
end

local function setEnabled(value)
    enabled = value
    if not enabled then
        hideAll()
    end
end

local toggleKey = resolveKey(CONFIG.toggleKey)
local conns = {}
table.insert(conns, Players.PlayerRemoving:Connect(function(player)
    destroyEntry(player)
end))
if toggleKey then
    table.insert(conns, UserInputService.InputBegan:Connect(function(input, gameProcessed)
        if not gameProcessed and input.KeyCode == toggleKey then
            setEnabled(not enabled)
        end
    end))
end

local function cleanup()
    if cleaned then
        return
    end
    cleaned = true
    enabled = false
    pcall(function()
        RunService:UnbindFromRenderStep(STEP_NAME)
    end)
    for _, conn in ipairs(conns) do
        conn:Disconnect()
    end
    table.clear(conns)
    local toDestroy = {}
    for player in pairs(entries) do
        table.insert(toDestroy, player)
    end
    for _, player in ipairs(toDestroy) do
        destroyEntry(player)
    end
    if gui then
        gui:Destroy()
        gui = nil
    end
    if shared.RBX_LUAU_MCP_ESP_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_ESP_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_ESP_Cleanup = cleanup
pcall(function()
    RunService:UnbindFromRenderStep(STEP_NAME)
end)
RunService:BindToRenderStep(STEP_NAME, Enum.RenderPriority.Camera.Value + 1, render)
