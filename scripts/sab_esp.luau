-- Roblox Luau Helper MCP: Steal a Brainrot passive ESP (Drawing overlay)
-- READ-ONLY: reads positions/labels from the client DataModel and draws with
-- the executor Drawing library. Writes nothing to game instances: no speed,
-- flight, teleport, noclip, hooks, or attribute changes (sensitive anti-cheat
-- place - keep it passive). Toggle: RightShift.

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
if type(shared.RBX_LUAU_MCP_SABESP_Cleanup) == "function" then
    pcall(shared.RBX_LUAU_MCP_SABESP_Cleanup)
end

if Drawing == nil or type(Drawing.new) ~= "function" then
    error("Drawing library unavailable in this executor; ESP cannot start", 0)
end

local STEP_NAME = "RBX_LUAU_MCP_SABESP"
local MAX_DISTANCE = 900
local REFRESH_INTERVAL = 1

local PRICE_BY_NAME = {
    ["Bombardiro Crocodilo"] = 500000,
    ["Frigo Camelo"] = 350000,
    ["Orangutini Ananassini"] = 400000,
    ["Rhino Toasterino"] = 450000,
    ["Quivioli Ameleonni"] = 225000,
    ["Blueberrinni Octopusini"] = 250000,
    ["Pipi Potato"] = 265000,
    ["Strawberrelli Flamingelli"] = 275000,
    ["Pandaccini Bananini"] = 300000,
    ["Sigma Boy"] = 325000,
    ["Noobini Pizzanini"] = 25,
    ["Lirilì Larilà"] = 250,
}

local BASE_DENYLIST = {
    Cash = true,
    FriendPanel = true,
}

local enabled = true
local cleaned = false
local conns = {}
local targets = {} -- [model] = {kind, root, half, lines={l1,l2}, price, square, text1, text2}

local function parsePrice(text)
    local num, suffix = string.match(text, "%$(%d[%d%.]*)([KMB]?)")
    if not num then
        return 0
    end
    local value = tonumber(num) or 0
    if suffix == "K" then
        value *= 1000
    elseif suffix == "M" then
        value *= 1000000
    elseif suffix == "B" then
        value *= 1000000000
    end
    return value
end

local function colorForPrice(price)
    if price >= 10000000 then
        return Color3.fromRGB(255, 200, 0)
    elseif price >= 1000000 then
        return Color3.fromRGB(200, 80, 255)
    elseif price >= 100000 then
        return Color3.fromRGB(255, 140, 0)
    elseif price >= 10000 then
        return Color3.fromRGB(0, 200, 255)
    end
    return Color3.fromRGB(150, 150, 160)
end

local function readLabel(model)
    local texts = {}
    local checked = 0
    for _, descendant in ipairs(model:GetDescendants()) do
        checked += 1
        if checked > 80 then
            break
        end
        if descendant:IsA("TextLabel") or descendant:IsA("TextButton") then
            local text = descendant.Text
            if type(text) == "string" and text ~= "" then
                table.insert(texts, text)
            end
        end
        if #texts >= 3 then
            break
        end
    end
    if #texts > 0 then
        return table.concat(texts, " | ")
    end
    return model.Name
end

local function splitLines(text)
    local firstEnd = string.find(text, "\n", 1, true)
    if not firstEnd then
        return text, ""
    end
    local secondStart = firstEnd + 1
    local secondEnd = string.find(text, "\n", secondStart, true)
    local second = secondEnd and string.sub(text, secondStart, secondEnd - 1) or string.sub(text, secondStart)
    return string.sub(text, 1, firstEnd - 1), second
end

local function targetRoot(model)
    local primary = model.PrimaryPart
    if primary then
        return primary
    end
    return model:FindFirstChild("HumanoidRootPart")
        or model:FindFirstChild("RootPart")
        or model:FindFirstChild("Part")
        or model:FindFirstChildWhichIsA("BasePart", true)
end

local function halfHeightOf(model)
    local ok, _cf, size = pcall(function()
        return model:GetBoundingBox()
    end)
    if ok and size then
        return math.clamp(size.Y * 0.5 + 0.3, 0.8, 18)
    end
    return 2.5
end

local function makeDrawing()
    local square = Drawing.new("Square")
    square.Visible = false
    square.Thickness = 1
    square.Filled = false
    local text1 = Drawing.new("Text")
    text1.Visible = false
    text1.Center = true
    text1.Outline = true
    text1.Size = 14
    local text2 = Drawing.new("Text")
    text2.Visible = false
    text2.Center = true
    text2.Outline = true
    text2.Size = 13
    return square, text1, text2
end

local function destroyDrawing(entry)
    pcall(function()
        entry.square:Remove()
    end)
    pcall(function()
        entry.text1:Remove()
    end)
    pcall(function()
        entry.text2:Remove()
    end)
end

local function addTarget(model, kind)
    if targets[model] then
        return
    end
    local root = targetRoot(model)
    if not root then
        return
    end
    local label = kind == "player" and model.Name or readLabel(model)
    local line1, line2 = splitLines(label)
    local price = parsePrice(label)
    if price <= 0 then
        price = PRICE_BY_NAME[model.Name] or 0
    end
    local color
    if kind == "player" then
        color = Color3.fromRGB(255, 60, 60)
    elseif kind == "moving" then
        color = Color3.fromRGB(255, 235, 120)
    else
        color = colorForPrice(price)
    end
    local square, text1, text2 = makeDrawing()
    square.Color = color
    text1.Color = color
    text2.Color = color
    text1.Text = kind == "player" and model.Name or line1
    text2.Text = line2
    targets[model] = {
        kind = kind,
        half = halfHeightOf(model),
        square = square,
        text1 = text1,
        text2 = text2,
        hasSecondLine = line2 ~= "",
    }
end

local function isCarpetModel(model)
    if not model:IsA("Model") then
        return false
    end
    if not string.find(model.Name, "-", 1, true) then
        return false
    end
    local part = model:FindFirstChild("Part")
    return part ~= nil and part:FindFirstChild("PromptAttachment") ~= nil
end

local function refreshTargets()
    local seen = {}
    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= localPlayer and player.Character then
            addTarget(player.Character, "player")
            seen[player.Character] = true
        end
    end
    local movingFolder = workspace:FindFirstChild("RenderedMovingAnimals")
    if movingFolder then
        for _, model in ipairs(movingFolder:GetChildren()) do
            if model:IsA("Model") then
                addTarget(model, "moving")
                seen[model] = true
            end
        end
    end
    for _, child in ipairs(workspace:GetChildren()) do
        if isCarpetModel(child) then
            addTarget(child, "carpet")
            seen[child] = true
        end
    end
    local plotsFolder = workspace:FindFirstChild("Plots")
    if plotsFolder then
        for _, plot in ipairs(plotsFolder:GetChildren()) do
            for _, child in ipairs(plot:GetChildren()) do
                if child:IsA("Model") and not BASE_DENYLIST[child.Name] then
                    addTarget(child, "base")
                    seen[child] = true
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
        destroyDrawing(targets[model])
        targets[model] = nil
    end
end

local function hideEntry(entry)
    entry.square.Visible = false
    entry.text1.Visible = false
    entry.text2.Visible = false
end

local function render()
    if not enabled then
        return
    end
    local cam = workspace.CurrentCamera
    if not cam then
        return
    end
    for model, entry in pairs(targets) do
        local root = targetRoot(model)
        if not root or not root.Parent then
            hideEntry(entry)
            continue
        end
        local rootPos = root.Position
        local distance = (cam.CFrame.Position - rootPos).Magnitude
        if distance > MAX_DISTANCE then
            hideEntry(entry)
            continue
        end
        local topScreen = cam:WorldToViewportPoint(rootPos + Vector3.new(0, entry.half, 0))
        local bottomScreen = cam:WorldToViewportPoint(rootPos - Vector3.new(0, entry.half, 0))
        if topScreen.Z <= 0 or bottomScreen.Z <= 0 then
            hideEntry(entry)
            continue
        end
        local height = math.abs(bottomScreen.Y - topScreen.Y)
        if height < 4 then
            hideEntry(entry)
            continue
        end
        local width = math.clamp(height * 0.55, 8, 2000)
        local left = topScreen.X - width * 0.5
        local topY = math.min(topScreen.Y, bottomScreen.Y)
        local centerX = left + width * 0.5
        entry.square.Position = Vector2.new(left, topY)
        entry.square.Size = Vector2.new(width, height)
        entry.square.Visible = true
        entry.text1.Position = Vector2.new(centerX, topY - 18)
        entry.text1.Visible = true
        entry.text2.Position = Vector2.new(centerX, topY + height + 3)
        entry.text2.Visible = entry.hasSecondLine
    end
end

local function hideAll()
    for _, entry in pairs(targets) do
        hideEntry(entry)
    end
end

local function setEnabled(value)
    enabled = value
    if not enabled then
        hideAll()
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
    if refreshElapsed >= REFRESH_INTERVAL then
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
        RunService:UnbindFromRenderStep(STEP_NAME)
    end)
    for _, conn in ipairs(conns) do
        conn:Disconnect()
    end
    table.clear(conns)
    for model, entry in pairs(targets) do
        destroyDrawing(entry)
        targets[model] = nil
    end
    if shared.RBX_LUAU_MCP_SABESP_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_SABESP_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_SABESP_Cleanup = cleanup
pcall(function()
    RunService:UnbindFromRenderStep(STEP_NAME)
end)
refreshTargets()
RunService:BindToRenderStep(STEP_NAME, Enum.RenderPriority.Camera.Value + 1, render)
