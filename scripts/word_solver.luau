-- Roblox Luau Helper MCP: Word Hunt solver overlay (passive, Drawing only) v2
-- Reads the letter grid (PuzzleGrid Cell_r_c TextButtons) and the word list
-- (WordPanel ScrollingFrame Word_* frames), solves all 8 directions, and draws
-- lines over found words. Line endpoints are recomputed from the live cell
-- GuiObjects every refresh, so zoom/scroll never leaves stale offsets.
-- Writes nothing in the DataModel and fires no remotes/prompts. Toggle: RightShift.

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
local solutions = {} -- {{word=string, cells={GuiObject,...}, lines={...}, label=Drawing}}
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

local function cellCenter(cell)
    return Vector2.new(
        cell.AbsolutePosition.X + cell.AbsoluteSize.X * 0.5,
        cell.AbsolutePosition.Y + cell.AbsoluteSize.Y * 0.5
    )
end

local function clearDrawings()
    for _, drawing in ipairs(drawings) do
        pcall(function()
            drawing:Remove()
        end)
    end
    table.clear(drawings)
    table.clear(solutions)
end

local function scanBoard()
    local grid = findGrid()
    if not grid then
        return nil, nil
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
                            cells[row .. "," .. col] = { ch = string.upper(ch), obj = child }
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
        return nil, nil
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
        return nil, nil
    end

    local signatureParts = {}
    for r = 1, maxRow do
        for c = 1, maxCol do
            local cell = cells[r .. "," .. c]
            table.insert(signatureParts, cell and cell.ch or "?")
        end
    end
    local signature = table.concat(signatureParts, "") .. "|" .. table.concat(words, ",")

    local dirs = {
        { 0, 1 }, { 1, 0 }, { 1, 1 }, { 1, -1 },
        { 0, -1 }, { -1, 0 }, { -1, -1 }, { -1, 1 },
    }
    local solved = {}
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
                        local path = { startCell.obj }
                        local ok = true
                        for i = 2, #word do
                            local nr = r + dr * (i - 1)
                            local nc = c + dc * (i - 1)
                            local nextCell = cells[nr .. "," .. nc]
                            if not nextCell or nextCell.ch ~= string.sub(word, i, i) then
                                ok = false
                                break
                            end
                            table.insert(path, nextCell.obj)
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
            table.insert(solved, { word = word, cells = foundPath })
        end
    end

    return signature, solved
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
    if signature ~= lastSignature then
        lastSignature = signature
        clearDrawings()
        local total = math.max(1, #solved)
        for index, solution in ipairs(solved) do
            local color = Color3.fromHSV((index - 1) / total, 0.85, 1)
            solution.lines = {}
            for i = 1, #solution.cells - 1 do
                local line = Drawing.new("Line")
                line.Color = color
                line.Thickness = 3
                line.Visible = enabled
                table.insert(solution.lines, line)
                table.insert(drawings, line)
            end
            local label = Drawing.new("Text")
            label.Text = solution.word
            label.Size = 16
            label.Center = true
            label.Outline = true
            label.Color = color
            label.Visible = enabled
            solution.label = label
            table.insert(drawings, label)
            table.insert(solutions, solution)
        end
    end
    -- Always refresh endpoints from live cell positions (zoom/scroll safe):
    for _, solution in ipairs(solutions) do
        local path = solution.cells
        for i = 1, #path - 1 do
            local line = solution.lines[i]
            if line then
                local from = cellCenter(path[i])
                local to = cellCenter(path[i + 1])
                line.From = from
                line.To = to
            end
        end
        if solution.label and path[1] then
            local start = cellCenter(path[1])
            solution.label.Position = Vector2.new(start.X, start.Y - 24)
        end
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
