-- RBX_LUAU_MCP bridge (luau side)
-- Runs inside an executor (e.g. Xeno) and answers Dex-style inspection
-- requests from the local MCP server over HTTP long-polling on loopback.
--
-- Load it in your executor with:
--   loadstring(game:HttpGet("http://127.0.0.1:8393/bridge.luau"))()
-- The MCP server serves this file and injects the current port/token into
-- the two constants below. If you paste this file directly, set
-- getgenv().RBX_BRIDGE_PORT / getgenv().RBX_BRIDGE_TOKEN first.
--
-- Read-mostly by design: get_root / get_children / get_properties /
-- get_by_path / search / get_source / status. Arbitrary code execution is
-- only performed when the MCP server explicitly sends a "run_luau" command
-- (server-side gate: RBX_MCP_ALLOW_RUN_LUAU).

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")

local PLACEHOLDER_PORT = "__BRIDGE_PORT__"
local PLACEHOLDER_TOKEN = "__BRIDGE_TOKEN__"

local function envOverride(name)
    local ok, env = pcall(getgenv)
    if ok and type(env) == "table" then
        return env[name]
    end
    return nil
end

local PORT = tonumber(envOverride("RBX_BRIDGE_PORT")) or tonumber(PLACEHOLDER_PORT) or 8393
local TOKEN = tostring(envOverride("RBX_BRIDGE_TOKEN") or "")
if TOKEN == "" and PLACEHOLDER_TOKEN ~= "__BRIDGE" .. "_TOKEN__" then
    TOKEN = PLACEHOLDER_TOKEN
end

local BASE_URL = "http://127.0.0.1:" .. tostring(PORT)

local requestFn = nil
do
    local candidates = { request, http_request }
    local okEnv, envTable = pcall(getgenv)
    local synTable = nil
    if okEnv and type(envTable) == "table" then
        local okRaw, rawSyn = pcall(rawget, envTable, "syn")
        if okRaw then
            synTable = rawSyn
        end
    end
    if type(synTable) == "table" then
        table.insert(candidates, synTable.request)
    end
    for _, candidate in ipairs(candidates) do
        if type(candidate) == "function" then
            requestFn = candidate
            break
        end
    end
end

if type(requestFn) ~= "function" then
    warn("[RBX_LUAU_MCP] no request() function available in this executor; bridge cannot start")
    return
end

local CLIENT_ID = HttpService:GenerateGUID(false)

-- Generation guard: re-running this script stops the previous polling loop.
local generation = (tonumber(envOverride("RBX_BRIDGE_GENERATION")) or 0) + 1
do
    local ok, env = pcall(getgenv)
    if ok and type(env) == "table" then
        env.RBX_BRIDGE_GENERATION = generation
        env.RBX_BRIDGE_CLIENT_ID = CLIENT_ID
    end
end

local function isCurrentGeneration()
    return tonumber(envOverride("RBX_BRIDGE_GENERATION")) == generation
end

local function httpRequest(method, path, bodyTable)
    local options = {
        Url = BASE_URL .. path,
        Method = method,
        Headers = {
            ["X-Bridge-Token"] = TOKEN,
            ["Content-Type"] = "application/json",
        },
    }
    if bodyTable ~= nil then
        local okEncode, encoded = pcall(function()
            return HttpService:JSONEncode(bodyTable)
        end)
        if not okEncode then
            return nil, "bridge: JSONEncode failed: " .. tostring(encoded)
        end
        options.Body = encoded
    end
    local okCall, response = pcall(requestFn, options)
    if not okCall or type(response) ~= "table" then
        return nil, "bridge: request failed: " .. tostring(response)
    end
    local body = response.Body or response.body or ""
    local statusCode = response.StatusCode or response.statusCode or response.Status
    if type(body) ~= "string" or body == "" then
        return nil, "bridge: empty response (status=" .. tostring(statusCode) .. ")"
    end
    local okDecode, decoded = pcall(function()
        return HttpService:JSONDecode(body)
    end)
    if not okDecode then
        return nil, "bridge: JSONDecode failed: " .. tostring(decoded)
    end
    return decoded, nil
end

-- ---------------------------------------------------------------------------
-- Value encoding (Roblox userdata cannot go through JSONEncode directly)
-- ---------------------------------------------------------------------------

local function instancePath(inst)
    local parts = {}
    local current = inst
    local guard = 0
    while current ~= nil and current ~= game and guard < 64 do
        table.insert(parts, 1, tostring(current.Name))
        local okParent, parent = pcall(function()
            return current.Parent
        end)
        if not okParent then
            break
        end
        current = parent
        guard = guard + 1
    end
    if #parts == 0 then
        return "game"
    end
    return "game." .. table.concat(parts, ".")
end

local function encodeNumber(value)
    if value ~= value then
        return "NaN"
    end
    if value == math.huge then
        return "Infinity"
    end
    if value == -math.huge then
        return "-Infinity"
    end
    return value
end

local encodeValue
function encodeValue(value, depth, seen)
    depth = depth or 0
    if value == nil then
        return { __null = true }
    end
    local valueType = type(value)
    if valueType == "string" or valueType == "boolean" then
        return value
    end
    if valueType == "number" then
        return encodeNumber(value)
    end
    if valueType == "table" then
        if depth >= 4 then
            return { type = "table", truncated = true }
        end
        seen = seen or {}
        if seen[value] then
            return { type = "table", circular = true }
        end
        seen[value] = true
        local out = {}
        local count = 0
        for key, item in pairs(value) do
            count = count + 1
            if count > 50 then
                out["__truncated__"] = true
                break
            end
            out[tostring(key)] = encodeValue(item, depth + 1, seen)
        end
        seen[value] = nil
        return out
    end

    local robloxType = typeof(value)
    if robloxType == "Vector3" then
        return { type = "Vector3", x = encodeNumber(value.X), y = encodeNumber(value.Y), z = encodeNumber(value.Z) }
    end
    if robloxType == "Vector2" then
        return { type = "Vector2", x = encodeNumber(value.X), y = encodeNumber(value.Y) }
    end
    if robloxType == "CFrame" then
        local components = { value:GetComponents() }
        local encodedComponents = {}
        for i, component in ipairs(components) do
            encodedComponents[i] = encodeNumber(component)
        end
        return { type = "CFrame", components = encodedComponents }
    end
    if robloxType == "Color3" then
        return { type = "Color3", r = encodeNumber(value.R), g = encodeNumber(value.G), b = encodeNumber(value.B) }
    end
    if robloxType == "UDim2" then
        local okX, xScale = pcall(function() return value.X.Scale end)
        local okXO, xOffset = pcall(function() return value.X.Offset end)
        local okY, yScale = pcall(function() return value.Y.Scale end)
        local okYO, yOffset = pcall(function() return value.Y.Offset end)
        return {
            type = "UDim2",
            xScale = okX and encodeNumber(xScale) or nil,
            xOffset = okXO and encodeNumber(xOffset) or nil,
            yScale = okY and encodeNumber(yScale) or nil,
            yOffset = okYO and encodeNumber(yOffset) or nil,
        }
    end
    if robloxType == "UDim" then
        return { type = "UDim", scale = encodeNumber(value.Scale), offset = encodeNumber(value.Offset) }
    end
    if robloxType == "EnumItem" then
        return { type = "EnumItem", value = tostring(value) }
    end
    if robloxType == "Instance" then
        local okName, instName = pcall(function() return value.Name end)
        local okClass, className = pcall(function() return value.ClassName end)
        return {
            type = "InstanceRef",
            name = okName and tostring(instName) or "?",
            className = okClass and tostring(className) or "?",
            path = instancePath(value),
        }
    end
    if robloxType == "BrickColor" then
        local okName, brickName = pcall(function() return value.Name end)
        return { type = "BrickColor", value = okName and tostring(brickName) or tostring(value) }
    end
    return { type = robloxType, value = string.sub(tostring(value), 1, 200) }
end

-- ---------------------------------------------------------------------------
-- Instance resolution
-- ---------------------------------------------------------------------------

local function normalizeName(value)
    local text = tostring(value)
    text = string.gsub(text, "^%s+", "")
    text = string.gsub(text, "%s+$", "")
    return text
end

local function resolvePath(path)
    if type(path) ~= "string" or path == "" then
        return game, { "game" }
    end
    local segments = {}
    for segment in string.gmatch(path, "[^%.]+") do
        table.insert(segments, segment)
    end
    if #segments == 0 then
        return game, { "game" }
    end
    local startIndex = 1
    if segments[1] == "game" then
        startIndex = 2
    end
    local current = game
    local walked = { "game" }
    for i = startIndex, #segments do
        local wanted = segments[i]
        local found = nil
        local okChildren, children = pcall(function()
            return current:GetChildren()
        end)
        if okChildren and type(children) == "table" then
            for _, child in ipairs(children) do
                if child.Name == wanted or normalizeName(child.Name) == normalizeName(wanted) then
                    found = child
                    break
                end
            end
        end
        if not found then
            return nil, walked, wanted
        end
        current = found
        table.insert(walked, wanted)
    end
    return current, walked
end

local function nodeInfo(inst, walkedSegments)
    local okName, instName = pcall(function() return inst.Name end)
    local okClass, className = pcall(function() return inst.ClassName end)
    local segments = walkedSegments
    if segments == nil then
        segments = {}
        local pathString = instancePath(inst)
        for segment in string.gmatch(pathString, "[^%.]+") do
            table.insert(segments, segment)
        end
    end
    local pathString = "game"
    if #segments > 0 and segments[1] == "game" then
        pathString = table.concat(segments, ".")
    elseif #segments > 0 then
        pathString = "game." .. table.concat(segments, ".")
    end
    return {
        name = okName and tostring(instName) or "?",
        className = okClass and tostring(className) or "?",
        path = pathString,
        pathSegments = segments,
    }
end

local function clampInt(value, default, minimum, maximum)
    local number = tonumber(value)
    if number == nil then
        number = default
    end
    number = math.floor(number)
    if number < minimum then
        number = minimum
    end
    if number > maximum then
        number = maximum
    end
    return number
end

-- ---------------------------------------------------------------------------
-- Command handlers
-- ---------------------------------------------------------------------------

local DEFAULT_PROPERTY_CANDIDATES = {
    "Position", "Size", "CFrame", "Rotation", "Velocity", "RotVelocity",
    "Transparency", "Opacity", "CanCollide", "CanQuery", "CanTouch", "Anchored",
    "Locked", "Material", "Color", "BrickColor", "Reflectance", "Mass",
    "WalkSpeed", "JumpPower", "JumpHeight", "UseJumpPower", "PlatformStand",
    "Health", "MaxHealth", "DisplayName", "UserId", "RigType", "TeamColor",
    "Text", "Visible", "BackgroundTransparency", "BorderSizePixel", "TextSize",
    "Font", "TextColor3", "BackgroundColor3", "Image", "Value", "PrimaryPart",
    "FieldOfView", "CameraSubject", "ViewportSize", "Brightness", "ClockTime",
    "FogEnd", "Ambient", "OutdoorAmbient", "GlobalShadows",
    "Source", "Disabled", "Archivable",
}

local handlers = {}

handlers.status = function(_args)
    local localPlayer = nil
    local okPlayer, playerValue = pcall(function()
        return Players.LocalPlayer
    end)
    if okPlayer then
        localPlayer = playerValue
    end
    local executorName = nil
    if type(identifyexecutor) == "function" then
        local okName, nameValue = pcall(identifyexecutor)
        if okName then
            executorName = tostring(nameValue)
        end
    end
    return {
        placeId = game.PlaceId,
        gameName = game.Name,
        jobId = game.JobId,
        clientId = CLIENT_ID,
        baseUrl = BASE_URL,
        localPlayer = localPlayer and {
            name = localPlayer.Name,
            userId = localPlayer.UserId,
        } or nil,
        executor = executorName,
        capabilities = {
            request = type(requestFn) == "function",
            loadstring = type(loadstring) == "function",
            decompile = type(decompile) == "function",
            getscriptbytecode = type(getscriptbytecode) == "function",
            websocket = type(WebSocket) == "table" and type(WebSocket.connect) == "function",
        },
    }
end

handlers.get_root = function(_args)
    local children = game:GetChildren()
    local out = {}
    for _, child in ipairs(children) do
        local info = nodeInfo(child, { "game", child.Name })
        table.insert(out, { name = info.name, className = info.className, path = info.path })
    end
    table.sort(out, function(a, b)
        return a.name < b.name
    end)
    return { path = "game", className = game.ClassName, total = #out, children = out }
end

handlers.get_children = function(args)
    local limit = clampInt(args.limit, 200, 1, 1000)
    local classFilter = args.classFilter
    local inst, walked, missing = resolvePath(args.path or "game")
    if not inst then
        error("path not found at segment '" .. tostring(missing) .. "' (resolved so far: " .. table.concat(walked, ".") .. ")", 0)
    end
    local children = inst:GetChildren()
    local out = {}
    local totalMatching = 0
    local scanned = 0
    for _, child in ipairs(children) do
        scanned = scanned + 1
        if scanned % 5000 == 0 then
            task.wait()
        end
        -- Cheap class check first; nodeInfo (path building) only for collected rows.
        local matches = classFilter == nil or classFilter == "" or child.ClassName == classFilter
        if matches then
            totalMatching = totalMatching + 1
            if #out < limit then
                table.insert(out, nodeInfo(child, nil))
            end
        end
    end
    return {
        path = instancePath(inst),
        name = inst.Name,
        className = inst.ClassName,
        totalChildren = #children,
        totalMatching = totalMatching,
        returned = #out,
        truncated = totalMatching > #out,
        children = out,
    }
end

handlers.get_by_path = function(args)
    local inst, walked, missing = resolvePath(args.path or "game")
    if not inst then
        error("path not found at segment '" .. tostring(missing) .. "' (resolved so far: " .. table.concat(walked, ".") .. ")", 0)
    end
    return { node = nodeInfo(inst, walked) }
end

handlers.get_properties = function(args)
    local inst, walked, missing = resolvePath(args.path or "game")
    if not inst then
        error("path not found at segment '" .. tostring(missing) .. "' (resolved so far: " .. table.concat(walked, ".") .. ")", 0)
    end
    local requested = args.properties
    local properties = {}
    local errors = {}
    if type(requested) == "table" and #requested > 0 then
        for _, propName in ipairs(requested) do
            local propString = tostring(propName)
            local okRead, value = pcall(function()
                return inst[propString]
            end)
            if okRead then
                properties[propString] = encodeValue(value, 0, {})
            else
                errors[propString] = string.sub(tostring(value), 1, 200)
            end
        end
    else
        for _, propName in ipairs(DEFAULT_PROPERTY_CANDIDATES) do
            local okRead, value = pcall(function()
                return inst[propName]
            end)
            if okRead then
                properties[propName] = encodeValue(value, 0, {})
            end
        end
    end
    local attributes = {}
    local okAttributes, attributeTable = pcall(function()
        return inst:GetAttributes()
    end)
    if okAttributes and type(attributeTable) == "table" then
        attributes = encodeValue(attributeTable, 0, {}) or {}
    end
    local info = nodeInfo(inst, walked)
    return {
        name = info.name,
        className = info.className,
        path = info.path,
        properties = properties,
        propertyErrors = errors,
        attributes = attributes,
        note = "Only readable properties are returned. Luau cannot enumerate every property; pass an explicit properties list for exact fields.",
    }
end

handlers.search = function(args)
    local query = string.lower(tostring(args.query or ""))
    local classFilter = args.classFilter
    local limit = clampInt(args.limit, 100, 1, 500)
    local maxDepth = clampInt(args.maxDepth, 16, 0, 64)
    local rootInst, _walked, missing = resolvePath(args.rootPath or "game")
    if not rootInst then
        error("rootPath not found at segment '" .. tostring(missing) .. "'", 0)
    end
    local matches = {}
    local visited = 0
    local truncated = false
    local stack = { { inst = rootInst, depth = 0 } }
    while #stack > 0 do
        if visited >= 50000 then
            truncated = true
            break
        end
        local node = table.remove(stack)
        local inst = node.inst
        visited = visited + 1
        if visited % 5000 == 0 then
            task.wait()
        end
        if inst ~= rootInst then
            local okName, instName = pcall(function() return inst.Name end)
            local okClass, className = pcall(function() return inst.ClassName end)
            local nameMatches = query == "" or string.find(string.lower(tostring(instName)), query, 1, true) ~= nil
            local classMatches = classFilter == nil or classFilter == "" or (okClass and tostring(className) == classFilter)
            if okName and nameMatches and classMatches then
                if #matches >= limit then
                    truncated = true
                    break
                end
                table.insert(matches, nodeInfo(inst, nil))
            end
        end
        if node.depth < maxDepth then
            local okChildren, children = pcall(function()
                return inst:GetChildren()
            end)
            if okChildren and type(children) == "table" then
                for i = #children, 1, -1 do
                    table.insert(stack, { inst = children[i], depth = node.depth + 1 })
                end
            end
        end
    end
    return {
        query = args.query or "",
        classFilter = classFilter,
        rootPath = instancePath(rootInst),
        visited = visited,
        returned = #matches,
        truncated = truncated,
        matches = matches,
        note = truncated and "Result truncated by limit or the 50000-instance visit cap." or "Search complete within depth/visit caps.",
    }
end

handlers.get_source = function(args)
    local inst, _walked, missing = resolvePath(args.path or "game")
    if not inst then
        error("path not found at segment '" .. tostring(missing) .. "'", 0)
    end
    local info = nodeInfo(inst, nil)
    local isScript = false
    local okCheck, checkResult = pcall(function()
        return inst:IsA("LuaSourceContainer")
    end)
    if okCheck then
        isScript = checkResult == true
    end
    if not isScript then
        local okClass, className = pcall(function() return inst.ClassName end)
        isScript = okClass and (className == "Script" or className == "LocalScript" or className == "ModuleScript")
    end
    if not isScript then
        error("instance is not a script (className=" .. tostring(info.className) .. ")", 0)
    end
    local maxChars = clampInt(args.maxChars, 100000, 1000, 500000)
    local okSource, sourceValue = pcall(function()
        return inst.Source
    end)
    if okSource and type(sourceValue) == "string" and sourceValue ~= "" then
        local truncated = #sourceValue > maxChars
        return {
            name = info.name,
            className = info.className,
            path = info.path,
            readable = true,
            method = "Source",
            truncated = truncated,
            source = truncated and string.sub(sourceValue, 1, maxChars) or sourceValue,
        }
    end
    if type(decompile) == "function" then
        local okDecompile, decompiled = pcall(decompile, inst)
        if okDecompile and type(decompiled) == "string" and decompiled ~= "" then
            local truncated = #decompiled > maxChars
            return {
                name = info.name,
                className = info.className,
                path = info.path,
                readable = true,
                method = "decompile",
                truncated = truncated,
                source = truncated and string.sub(decompiled, 1, maxChars) or decompiled,
            }
        end
        return {
            name = info.name,
            className = info.className,
            path = info.path,
            readable = false,
            method = nil,
            reason = "Source empty/unreadable on the client and decompile() failed: " .. string.sub(tostring(decompiled), 1, 300),
            note = "Server scripts are not replicated to the client; only client-visible scripts can be read.",
        }
    end
    return {
        name = info.name,
        className = info.className,
        path = info.path,
        readable = false,
        reason = "Source empty/unreadable on the client and this executor provides no decompile().",
        note = "Server scripts are not replicated to the client; only client-visible scripts can be read.",
    }
end

handlers.run_luau = function(args)
    if type(loadstring) ~= "function" then
        error("loadstring is not available in this executor", 0)
    end
    local code = tostring(args.code or "")
    if code == "" then
        error("code must not be empty", 0)
    end
    local chunk, compileError = loadstring(code)
    if chunk == nil then
        error("compile error: " .. tostring(compileError), 0)
    end
    local rawResults = { pcall(chunk) }
    local succeeded = rawResults[1] == true
    local returns = {}
    if succeeded then
        for i = 2, #rawResults do
            table.insert(returns, encodeValue(rawResults[i], 0, {}))
        end
        return { ok = true, returns = returns, returnCount = #returns }
    end
    error(tostring(rawResults[2]), 0)
end

local function executeCommand(command)
    local kind = tostring(command.kind or "")
    local handler = handlers[kind]
    if handler == nil then
        return nil, "unknown bridge command kind: " .. kind
    end
    local okCall, result = pcall(handler, command.args or {})
    if not okCall then
        return nil, tostring(result)
    end
    local okEncode, _encoded = pcall(function()
        return HttpService:JSONEncode(result)
    end)
    if not okEncode then
        return nil, "bridge: result is not JSON-encodable: " .. tostring(_encoded)
    end
    return result, nil
end

-- ---------------------------------------------------------------------------
-- Hello + polling loop
-- ---------------------------------------------------------------------------

local function sendHello()
    local okStatus, statusInfo = pcall(handlers.status, {})
    local body = {
        clientId = CLIENT_ID,
        info = okStatus and statusInfo or { placeId = game.PlaceId, gameName = game.Name },
    }
    local _result, err = httpRequest("POST", "/hello", body)
    if err ~= nil then
        warn("[RBX_LUAU_MCP] hello failed: " .. tostring(err))
    end
end

print("[RBX_LUAU_MCP] bridge polling " .. BASE_URL .. " client=" .. CLIENT_ID)

task.spawn(function()
    sendHello()
    while isCurrentGeneration() do
        local okIteration, iterationError = pcall(function()
            local pollResult, pollError = httpRequest("GET", "/poll?client=" .. CLIENT_ID .. "&timeout=6", nil)
            if pollError ~= nil then
                if isCurrentGeneration() then
                    task.wait(2)
                end
            elseif type(pollResult) == "table" and pollResult.type == "command" then
                local result, execError = executeCommand(pollResult)
                local payload = {
                    id = pollResult.id,
                    clientId = CLIENT_ID,
                    ok = execError == nil,
                    result = result,
                    error = execError,
                }
                local _ignored, postError = httpRequest("POST", "/result", payload)
                if postError ~= nil and isCurrentGeneration() then
                    warn("[RBX_LUAU_MCP] result post failed: " .. tostring(postError))
                end
            elseif isCurrentGeneration() then
                task.wait(0.3)
            end
        end)
        if not okIteration then
            warn("[RBX_LUAU_MCP] bridge loop iteration failed (continuing): " .. tostring(iterationError))
            task.wait(0.5)
        end
    end
    print("[RBX_LUAU_MCP] bridge loop stopped (superseded by a newer bridge run)")
end)
