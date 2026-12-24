-- Roblox Luau Helper MCP: Word Hunt solver overlay (passive, Drawing only)
-- Reads the letter grid (PuzzleGrid Cell_r_c TextButtons) and the word list
-- (WordPanel ScrollingFrame Word_* frames), solves all 8 directions, and draws
-- lines over found words. Writes nothing in the DataModel and fires no
-- remotes/prompts: the player still swipes manually. Toggle: RightShift.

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
if type(shared.RBX_LUAU_MCP_WORDSOLVER_Cleanup) == "function" then
    pcall(shared.RBX_LUAU_MCP_WORDSOLVER_Cleanup)
end

if Drawing == nil or type(Drawing.new) ~= "function" then
    error("Drawing library unavailable in this executor; word solver cannot start", 0)
end

local enabled = true
local cleaned = false
local conns = {}
local drawings = {}
local lastSignature = nil

local function findGrid()
    local pg = localPlayer:FindFirstChild("PlayerGui")
    local main = pg and pg:FindFirstChild("Main")
    local gameFrame = main and main:FindFirstChild("Game")
    local boardPanel = gameFrame and gameFrame:FindFirstChild("BoardPanel")
    local viewport = boardPanel and boardPanel:FindFirstChild("PuzzleViewport")
    return viewport and viewport:FindFirstChild("PuzzleGrid")
end

local function findWordList()
    local pg = localPlayer:FindFirstChild("PlayerGui")
    local main = pg and pg:FindFirstChild("Main")
    local gameFrame = main and main:FindFirstChild("Game")
    local wordPanel = gameFrame and gameFrame:FindFirstChild("WordPanel")
    local container = wordPanel and wordPanel:FindFirstChild("Container")
    return container and container:FindFirstChild("ScrollingFrame")
end

local function trim(text)
    return string.match(text, "^%s*(.-)%s*$") or text
end

local function clearDrawings()
    for _, drawing in ipairs(drawings) do
        pcall(function()
            drawing:Remove()
        end)
    end
    table.clear(drawings)
end

local function scanBoard()
    local grid = findGrid()
    if not grid then
        return nil, nil, nil
    end
    local cells = {}
    local maxRow = 0
    local maxCol = 0
    for _, child in ipairs(grid:GetChildren()) do
        if child:IsA("TextButton") then
            local rowText, colText = string.match(child.Name, "^Cell_(%d+)_(%d+)$")
            if rowText and colText then
                local raw = child.Text
                if type(raw) == "string" then
                    local ch = string.sub(trim(raw), 1, 1)
                    if string.match(ch, "[A-Za-z]") then
                        local row = tonumber(rowText)
                        local col = tonumber(colText)
                        if row and col then
                            local centerX = child.AbsolutePosition.X + child.AbsoluteSize.X * 0.5
                            local centerY = child.AbsolutePosition.Y + child.AbsoluteSize.Y * 0.5
                            cells[row .. "," .. col] = {
                                ch = string.upper(ch),
                                x = centerX,
                                y = centerY,
                            }
                            if row > maxRow then
                                maxRow = row
                            end
                            if col > maxCol then
                                maxCol = col
                            end
                        end
                    end
                end
            end
        end
    end
    if maxRow == 0 or maxCol == 0 then
        return nil, nil, nil
    end

    local words = {}
    local scroll = findWordList()
    if scroll then
        for _, child in ipairs(scroll:GetChildren()) do
            local word = string.match(child.Name, "^Word_(.+)$")
            if word and word ~= "" then
                table.insert(words, string.upper(word))
            end
        end
    end
    if #words == 0 then
        return nil, nil, nil
    end

    local signatureParts = {}
    for r = 1, maxRow do
        for c = 1, maxCol do
            local cell = cells[r .. "," .. c]
            table.insert(signatureParts, cell and cell.ch or "?")
        end
    end
    local signature = table.concat(signatureParts, "") .. "|" .. table.concat(words, ",")

    local solved = {}
    local dirs = {
        { 0, 1 }, { 1, 0 }, { 1, 1 }, { 1, -1 },
        { 0, -1 }, { -1, 0 }, { -1, -1 }, { -1, 1 },
    }
    for _, word in ipairs(words) do
        local foundPath = nil
        for r = 1, maxRow do
            if foundPath then
                break
            end
            for c = 1, maxCol do
                if foundPath then
                    break
                end
                local startCell = cells[r .. "," .. c]
                if startCell and startCell.ch == string.sub(word, 1, 1) then
                    for _, dir in ipairs(dirs) do
                        local dr = dir[1]
                        local dc = dir[2]
                        local path = { startCell }
                        local ok = true
                        for i = 2, #word do
                            local nr = r + dr * (i - 1)
                            local nc = c + dc * (i - 1)
                            local nextCell = cells[nr .. "," .. nc]
                            if not nextCell or nextCell.ch ~= string.sub(word, i, i) then
                                ok = false
                                break
                            end
                            table.insert(path, nextCell)
                        end
                        if ok then
                            foundPath = path
                            break
                        end
                    end
                end
            end
        end
        if foundPath then
            table.insert(solved, { word = word, path = foundPath })
        end
    end

    return signature, solved, cells
end

local function rebuild()
    local signature, solved = scanBoard()
    if not signature then
        if lastSignature ~= nil then
            clearDrawings()
            lastSignature = nil
        end
        return
    end
    if signature == lastSignature then
        return
    end
    lastSignature = signature
    clearDrawings()
    local total = math.max(1, #solved)
    for index, solution in ipairs(solved) do
        local color = Color3.fromHSV((index - 1) / total, 0.85, 1)
        local path = solution.path
        for i = 1, #path - 1 do
            local line = Drawing.new("Line")
            line.From = Vector2.new(path[i].x, path[i].y)
            line.To = Vector2.new(path[i + 1].x, path[i + 1].y)
            line.Color = color
            line.Thickness = 3
            line.Visible = enabled
            table.insert(drawings, line)
        end
        local label = Drawing.new("Text")
        label.Text = solution.word
        label.Size = 16
        label.Center = true
        label.Outline = true
        label.Color = color
        label.Position = Vector2.new(path[1].x, path[1].y - 24)
        label.Visible = enabled
        table.insert(drawings, label)
    end
end

local function setEnabled(value)
    enabled = value
    for _, drawing in ipairs(drawings) do
        pcall(function()
            drawing.Visible = enabled
        end)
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

local elapsed = 0
table.insert(conns, RunService.Heartbeat:Connect(function(dt)
    elapsed += dt
    if elapsed >= 1 then
        elapsed = 0
        rebuild()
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
    clearDrawings()
    if shared.RBX_LUAU_MCP_WORDSOLVER_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_WORDSOLVER_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_WORDSOLVER_Cleanup = cleanup
rebuild()
