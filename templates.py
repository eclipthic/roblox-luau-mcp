"""Luau cheat template catalog and option validation for the Roblox Luau MCP.

Every builder returns a standalone, client-side Luau script for an executor.
Template list / public API:
    template_catalog(feature=None) -> dict
    generate_script(feature, options) -> dict
"""

from __future__ import annotations

import json
import math
import re
from dataclasses import dataclass
from string import Template
from typing import Any, Callable


class TemplateError(ValueError):
    """Invalid feature name or invalid template option."""


@dataclass(frozen=True)
class Param:
    name: str
    kind: str  # number | integer | boolean | enum | color | key | string | vec3
    default: Any
    description: str
    minimum: float | None = None
    maximum: float | None = None
    choices: tuple[str, ...] = ()
    pattern: str | None = None


@dataclass(frozen=True)
class Feature:
    name: str
    summary: str
    params: tuple[Param, ...]
    notes: tuple[str, ...]
    builder: Callable[[dict[str, Any]], str]


_LUA_KEY_RE = re.compile(r"^[A-Za-z][A-Za-z0-9]{0,31}$")
_COLOR_RE = re.compile(r"^#[0-9A-Fa-f]{6}$")
_PLAYER_NAME_RE = re.compile(r"^[A-Za-z0-9_]{1,20}$")


def _lua_num(value: float | int) -> str:
    number = float(value)
    if number.is_integer():
        return str(int(number))
    return repr(number)


def _lua_str(value: str) -> str:
    return json.dumps(str(value), ensure_ascii=False)


def _rgb(color: str) -> tuple[int, int, int]:
    raw = color.lstrip("#")
    return int(raw[0:2], 16), int(raw[2:4], 16), int(raw[4:6], 16)


def _header(feature_name: str, detail: str = "") -> str:
    text = (
        f"-- Roblox Luau Helper MCP template: {feature_name}\n"
        "-- Client-side executor script. Server-side validation/game scripts may override client changes.\n"
    )
    if detail:
        text += f"-- {detail}\n"
    return text + "\n"


def _shared_prelude(cleanup_key: str) -> str:
    return (
        "local function sharedEnv()\n"
        "    if type(getgenv) == \"function\" then\n"
        "        return getgenv()\n"
        "    end\n"
        "    return _G\n"
        "end\n"
        "local shared = sharedEnv()\n"
        f"if type(shared.{cleanup_key}) == \"function\" then\n"
        f"    pcall(shared.{cleanup_key})\n"
        "end\n\n"
    )


_RESOLVE_KEY = '''local function resolveKey(name)
    local ok, key = pcall(function()
        return Enum.KeyCode[name]
    end)
    if ok and typeof(key) == "EnumItem" then
        return key
    end
    return nil
end

'''


# ---------------------------------------------------------------------------
# ESP
# ---------------------------------------------------------------------------

_ESP_TEMPLATE = Template(r'''local CONFIG = {
    renderer = "$renderer",
    maxDistance = $max_distance,
    teamCheck = $team_check,
    boxColor = Color3.fromRGB($box_r, $box_g, $box_b),
    showName = $show_name,
    showDistance = $show_distance,
    showHealth = $show_health,
    textSize = $text_size,
    toggleKey = "$toggle_key",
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
''')


def _build_esp(opts: dict[str, Any]) -> str:
    r, g, b = _rgb(opts["box_color"])
    body = _ESP_TEMPLATE.substitute(
        renderer=opts["renderer"],
        max_distance=_lua_num(opts["max_distance"]),
        team_check="true" if opts["team_check"] else "false",
        box_r=str(r),
        box_g=str(g),
        box_b=str(b),
        show_name="true" if opts["show_name"] else "false",
        show_distance="true" if opts["show_distance"] else "false",
        show_health="true" if opts["show_health"] else "false",
        text_size=_lua_num(opts["text_size"]),
        toggle_key=opts["toggle_key"],
    )
    return (
        _header("esp", f"renderer={opts['renderer']}; toggle key: {opts['toggle_key']}")
        + _shared_prelude("RBX_LUAU_MCP_ESP_Cleanup")
        + _RESOLVE_KEY
        + body
    )


# ---------------------------------------------------------------------------
# Aimbot (camera rotation only)
# ---------------------------------------------------------------------------

_AIMBOT_TEMPLATE = Template(r'''local CONFIG = {
    fovRadius = $fov_radius,
    smoothing = $smoothing,
    maxDistance = $max_distance,
    teamCheck = $team_check,
    visibilityCheck = $visibility_check,
    activation = "$activation",
    aimKey = "$aim_key",
    targetPart = "$target_part",
}

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local localPlayer = Players.LocalPlayer

local STEP_NAME = "RBX_LUAU_MCP_AIMBOT"
local cleaned = false
local windowFocused = true

local aimKey = resolveKey(CONFIG.aimKey)
if CONFIG.activation == "hold" and not aimKey then
    error("Invalid aimKey '" .. CONFIG.aimKey .. "'; use an Enum.KeyCode member name such as E", 0)
end

local function getTargetPosition(player)
    local character = player.Character
    if not character then
        return nil, nil
    end
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    if not humanoid or humanoid.Health <= 0 then
        return nil, nil
    end
    local part
    if CONFIG.targetPart == "torso" then
        part = character:FindFirstChild("UpperTorso") or character:FindFirstChild("Torso") or character:FindFirstChild("HumanoidRootPart")
    else
        part = character:FindFirstChild("Head") or character:FindFirstChild("HumanoidRootPart")
    end
    if not part then
        return nil, nil
    end
    return part.Position, character
end

local function hasLineOfSight(targetCharacter, targetPosition, cam)
    if not CONFIG.visibilityCheck then
        return true
    end
    local origin = cam.CFrame.Position
    local delta = targetPosition - origin
    if delta.Magnitude < 0.001 then
        return true
    end
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.IgnoreWater = true
    local localCharacter = localPlayer.Character
    if localCharacter then
        params.FilterDescendantsInstances = { localCharacter }
    else
        params.FilterDescendantsInstances = {}
    end
    local result = workspace:Raycast(origin, delta, params)
    if not result or not result.Instance then
        return true
    end
    return result.Instance:IsDescendantOf(targetCharacter)
end

local function findTarget(cam)
    local viewport = cam.ViewportSize
    local centerX = viewport.X * 0.5
    local centerY = viewport.Y * 0.5
    local bestPosition = nil
    local bestScore = math.huge
    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= localPlayer then
            local sameTeam = CONFIG.teamCheck and player.Team ~= nil and player.Team == localPlayer.Team
            if not sameTeam then
                local targetPosition, targetCharacter = getTargetPosition(player)
                if targetPosition and targetCharacter then
                    local distance = (cam.CFrame.Position - targetPosition).Magnitude
                    if distance <= CONFIG.maxDistance then
                        local screenPosition, onScreen = cam:WorldToViewportPoint(targetPosition)
                        if onScreen and screenPosition.Z > 0 and hasLineOfSight(targetCharacter, targetPosition, cam) then
                            local dx = screenPosition.X - centerX
                            local dy = screenPosition.Y - centerY
                            local score = math.sqrt(dx * dx + dy * dy)
                            if score <= CONFIG.fovRadius and score < bestScore then
                                bestScore = score
                                bestPosition = targetPosition
                            end
                        end
                    end
                end
            end
        end
    end
    return bestPosition
end

local function onRenderStep(dt)
    if not windowFocused then
        return
    end
    if UserInputService:GetFocusedTextBox() then
        return
    end
    if CONFIG.activation == "hold" and not UserInputService:IsKeyDown(aimKey) then
        return
    end
    local cam = workspace.CurrentCamera
    if not cam then
        return
    end
    local targetPosition = findTarget(cam)
    if not targetPosition then
        return
    end
    local camPosition = cam.CFrame.Position
    if (targetPosition - camPosition).Magnitude < 0.001 then
        return
    end
    local desired = CFrame.lookAt(camPosition, targetPosition)
    local alpha = 1 - (1 - CONFIG.smoothing) ^ (dt * 60)
    alpha = math.clamp(alpha, 0, 1)
    cam.CFrame = cam.CFrame:Lerp(desired, alpha)
end

local focusConn = UserInputService.WindowFocused:Connect(function()
    windowFocused = true
end)
local blurConn = UserInputService.WindowFocusReleased:Connect(function()
    windowFocused = false
end)

local function cleanup()
    if cleaned then
        return
    end
    cleaned = true
    windowFocused = false
    pcall(function()
        RunService:UnbindFromRenderStep(STEP_NAME)
    end)
    focusConn:Disconnect()
    blurConn:Disconnect()
    if shared.RBX_LUAU_MCP_AIMBOT_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_AIMBOT_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_AIMBOT_Cleanup = cleanup
pcall(function()
    RunService:UnbindFromRenderStep(STEP_NAME)
end)
RunService:BindToRenderStep(STEP_NAME, Enum.RenderPriority.Camera.Value + 1, onRenderStep)
''')


def _build_aimbot(opts: dict[str, Any]) -> str:
    body = _AIMBOT_TEMPLATE.substitute(
        fov_radius=_lua_num(opts["fov_radius"]),
        smoothing=_lua_num(opts["smoothing"]),
        max_distance=_lua_num(opts["max_distance"]),
        team_check="true" if opts["team_check"] else "false",
        visibility_check="true" if opts["visibility_check"] else "false",
        activation=opts["activation"],
        aim_key=opts["aim_key"],
        target_part=opts["target_part"],
    )
    return _header("aimbot", f"activation={opts['activation']}; aim key: {opts['aim_key']}") + _shared_prelude("RBX_LUAU_MCP_AIMBOT_Cleanup") + _RESOLVE_KEY + body


# ---------------------------------------------------------------------------
# WalkSpeed / Jump
# ---------------------------------------------------------------------------

_WALKSPEED_TEMPLATE = Template(r'''local CONFIG = {
    value = $value,
    reapplyInterval = $reapply_interval,
}

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local localPlayer = Players.LocalPlayer

local cleaned = false
local conns = {}

local function getHumanoid()
    local character = localPlayer.Character
    if not character then
        return nil
    end
    return character:FindFirstChildOfClass("Humanoid")
end

local function apply()
    local humanoid = getHumanoid()
    if humanoid then
        humanoid.WalkSpeed = CONFIG.value
    end
end

local function cleanup()
    if cleaned then
        return
    end
    cleaned = true
    for _, conn in ipairs(conns) do
        conn:Disconnect()
    end
    table.clear(conns)
    if shared.RBX_LUAU_MCP_WALKSPEED_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_WALKSPEED_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_WALKSPEED_Cleanup = cleanup

apply()
table.insert(conns, localPlayer.CharacterAdded:Connect(function(character)
    local humanoid = character:WaitForChild("Humanoid", 5)
    if humanoid then
        humanoid.WalkSpeed = CONFIG.value
    end
end))

if CONFIG.reapplyInterval > 0 then
    local elapsed = 0
    table.insert(conns, RunService.Heartbeat:Connect(function(dt)
        elapsed += dt
        if elapsed >= CONFIG.reapplyInterval then
            elapsed = 0
            apply()
        end
    end))
end
''')


def _build_walkspeed(opts: dict[str, Any]) -> str:
    body = _WALKSPEED_TEMPLATE.substitute(
        value=_lua_num(opts["value"]),
        reapply_interval=_lua_num(opts["reapply_interval"]),
    )
    return _header("walkspeed") + _shared_prelude("RBX_LUAU_MCP_WALKSPEED_Cleanup") + body


_JUMP_TEMPLATE = Template(r'''local CONFIG = {
    mode = "$mode",
    value = $value,
    reapplyInterval = $reapply_interval,
}

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local localPlayer = Players.LocalPlayer

local cleaned = false
local conns = {}

local function getHumanoid()
    local character = localPlayer.Character
    if not character then
        return nil
    end
    return character:FindFirstChildOfClass("Humanoid")
end

local function applyToHumanoid(humanoid)
    if not humanoid then
        return
    end
    if CONFIG.mode == "power" then
        humanoid.UseJumpPower = true
        humanoid.JumpPower = CONFIG.value
    else
        humanoid.UseJumpPower = false
        humanoid.JumpHeight = CONFIG.value
    end
end

local function apply()
    applyToHumanoid(getHumanoid())
end

local function cleanup()
    if cleaned then
        return
    end
    cleaned = true
    for _, conn in ipairs(conns) do
        conn:Disconnect()
    end
    table.clear(conns)
    if shared.RBX_LUAU_MCP_JUMP_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_JUMP_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_JUMP_Cleanup = cleanup

apply()
table.insert(conns, localPlayer.CharacterAdded:Connect(function(character)
    local humanoid = character:WaitForChild("Humanoid", 5)
    applyToHumanoid(humanoid)
end))

if CONFIG.reapplyInterval > 0 then
    local elapsed = 0
    table.insert(conns, RunService.Heartbeat:Connect(function(dt)
        elapsed += dt
        if elapsed >= CONFIG.reapplyInterval then
            elapsed = 0
            apply()
        end
    end))
end
''')


def _build_jump(opts: dict[str, Any]) -> str:
    body = _JUMP_TEMPLATE.substitute(
        mode=opts["mode"],
        value=_lua_num(opts["value"]),
        reapply_interval=_lua_num(opts["reapply_interval"]),
    )
    return _header("jump", f"mode={opts['mode']}") + _shared_prelude("RBX_LUAU_MCP_JUMP_Cleanup") + body


# ---------------------------------------------------------------------------
# Noclip
# ---------------------------------------------------------------------------

_NOCLIP_TEMPLATE = Template(r'''local CONFIG = {
    toggleKey = "$toggle_key",
    refreshInterval = $refresh_interval,
}

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local localPlayer = Players.LocalPlayer

local toggleKey = resolveKey(CONFIG.toggleKey)
if not toggleKey then
    error("Invalid toggleKey '" .. CONFIG.toggleKey .. "'; use an Enum.KeyCode member name such as N", 0)
end

local enabled = true
local cleaned = false
local currentCharacter = nil
local original = setmetatable({}, { __mode = "k" })

local function restoreAll()
    for part, canCollide in pairs(original) do
        if part.Parent ~= nil then
            part.CanCollide = canCollide
        end
    end
    table.clear(original)
end

local function apply()
    local character = localPlayer.Character
    if not character then
        if currentCharacter ~= nil then
            restoreAll()
            currentCharacter = nil
        end
        return
    end
    if character ~= currentCharacter then
        restoreAll()
        currentCharacter = character
    end
    for _, descendant in ipairs(character:GetDescendants()) do
        if descendant:IsA("BasePart") then
            if original[descendant] == nil then
                original[descendant] = descendant.CanCollide
            end
            if descendant.CanCollide then
                descendant.CanCollide = false
            end
        end
    end
end

local function setEnabled(value)
    enabled = value
    if enabled then
        apply()
    else
        restoreAll()
    end
end

local elapsed = 0
local heartbeatConn = RunService.Heartbeat:Connect(function(dt)
    if not enabled then
        return
    end
    elapsed += dt
    if elapsed >= CONFIG.refreshInterval then
        elapsed = 0
        apply()
    end
end)

local inputConn = UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if gameProcessed then
        return
    end
    if input.KeyCode == toggleKey then
        setEnabled(not enabled)
    end
end)

local function cleanup()
    if cleaned then
        return
    end
    cleaned = true
    enabled = false
    heartbeatConn:Disconnect()
    inputConn:Disconnect()
    restoreAll()
    currentCharacter = nil
    if shared.RBX_LUAU_MCP_NOCLIP_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_NOCLIP_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_NOCLIP_Cleanup = cleanup
apply()
''')


def _build_noclip(opts: dict[str, Any]) -> str:
    body = _NOCLIP_TEMPLATE.substitute(
        toggle_key=opts["toggle_key"],
        refresh_interval=_lua_num(opts["refresh_interval"]),
    )
    return _header("noclip", f"toggle key: {opts['toggle_key']}") + _shared_prelude("RBX_LUAU_MCP_NOCLIP_Cleanup") + _RESOLVE_KEY + body


# ---------------------------------------------------------------------------
# Fly (starts disabled; toggle key enables)
# ---------------------------------------------------------------------------

_FLY_TEMPLATE = Template(r'''local CONFIG = {
    speed = $speed,
    toggleKey = "$toggle_key",
}

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local localPlayer = Players.LocalPlayer

local STEP_NAME = "RBX_LUAU_MCP_FLY"
local toggleKey = resolveKey(CONFIG.toggleKey)
if not toggleKey then
    error("Invalid toggleKey '" .. CONFIG.toggleKey .. "'; use an Enum.KeyCode member name such as F", 0)
end

local enabled = false
local cleaned = false
local currentCharacter = nil
local attachment = nil
local linearVelocity = nil
local alignOrientation = nil

local function setPlatformStand(character, value)
    if not character or not character.Parent then
        return
    end
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    if humanoid then
        humanoid.PlatformStand = value
    end
end

local function releaseCurrent()
    if currentCharacter then
        setPlatformStand(currentCharacter, false)
    end
    if alignOrientation then
        alignOrientation:Destroy()
        alignOrientation = nil
    end
    if linearVelocity then
        linearVelocity:Destroy()
        linearVelocity = nil
    end
    if attachment then
        attachment:Destroy()
        attachment = nil
    end
    currentCharacter = nil
end

local function buildFor(character)
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    local root = character:FindFirstChild("HumanoidRootPart")
    if not humanoid or not root or humanoid.Health <= 0 then
        return false
    end
    humanoid.PlatformStand = true

    attachment = Instance.new("Attachment")
    attachment.Name = "RBX_LUAU_MCP_FlyAttachment"
    attachment.Parent = root

    linearVelocity = Instance.new("LinearVelocity")
    linearVelocity.Attachment0 = attachment
    linearVelocity.RelativeTo = Enum.ActuatorRelativeTo.World
    linearVelocity.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
    linearVelocity.VectorVelocity = Vector3.new(0, 0, 0)
    linearVelocity.MaxForce = 1000000
    linearVelocity.Parent = root

    alignOrientation = Instance.new("AlignOrientation")
    alignOrientation.Mode = Enum.OrientationAlignmentMode.OneAttachment
    alignOrientation.Attachment0 = attachment
    alignOrientation.CFrame = root.CFrame
    alignOrientation.MaxTorque = 1000000
    alignOrientation.Responsiveness = 100
    alignOrientation.Parent = root

    currentCharacter = character
    return true
end

local function onRenderStep()
    if not enabled then
        return
    end
    local character = localPlayer.Character
    if not character then
        releaseCurrent()
        return
    end
    if character ~= currentCharacter or not attachment or not attachment.Parent or not linearVelocity or not alignOrientation then
        releaseCurrent()
        if not buildFor(character) then
            return
        end
    end
    local cam = workspace.CurrentCamera
    if not cam then
        return
    end
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    local root = character:FindFirstChild("HumanoidRootPart")
    if not humanoid or not root or humanoid.Health <= 0 then
        releaseCurrent()
        return
    end
    if not humanoid.PlatformStand then
        humanoid.PlatformStand = true
    end

    local direction = Vector3.new(0, 0, 0)
    if not UserInputService:GetFocusedTextBox() then
        local look = cam.CFrame.LookVector
        local right = cam.CFrame.RightVector
        if UserInputService:IsKeyDown(Enum.KeyCode.W) then
            direction += look
        end
        if UserInputService:IsKeyDown(Enum.KeyCode.S) then
            direction -= look
        end
        if UserInputService:IsKeyDown(Enum.KeyCode.D) then
            direction += right
        end
        if UserInputService:IsKeyDown(Enum.KeyCode.A) then
            direction -= right
        end
        if UserInputService:IsKeyDown(Enum.KeyCode.Space) then
            direction += Vector3.new(0, 1, 0)
        end
        if UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) then
            direction -= Vector3.new(0, 1, 0)
        end
    end
    if direction.Magnitude > 0 then
        direction = direction.Unit
    end

    linearVelocity.VectorVelocity = direction * CONFIG.speed
    alignOrientation.CFrame = CFrame.lookAt(root.Position, root.Position + cam.CFrame.LookVector)
end

local function setEnabled(value)
    if enabled == value then
        return
    end
    enabled = value
    if not enabled then
        releaseCurrent()
    end
end

local inputConn = UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if gameProcessed then
        return
    end
    if input.KeyCode == toggleKey then
        setEnabled(not enabled)
    end
end)

local function cleanup()
    if cleaned then
        return
    end
    cleaned = true
    enabled = false
    pcall(function()
        RunService:UnbindFromRenderStep(STEP_NAME)
    end)
    inputConn:Disconnect()
    releaseCurrent()
    if shared.RBX_LUAU_MCP_FLY_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_FLY_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_FLY_Cleanup = cleanup
pcall(function()
    RunService:UnbindFromRenderStep(STEP_NAME)
end)
RunService:BindToRenderStep(STEP_NAME, Enum.RenderPriority.Camera.Value + 1, onRenderStep)
''')


def _build_fly(opts: dict[str, Any]) -> str:
    body = _FLY_TEMPLATE.substitute(
        speed=_lua_num(opts["speed"]),
        toggle_key=opts["toggle_key"],
    )
    return _header("fly", f"press {opts['toggle_key']} to toggle flight; starts disabled") + _shared_prelude("RBX_LUAU_MCP_FLY_Cleanup") + _RESOLVE_KEY + body


# ---------------------------------------------------------------------------
# Teleport (one-shot)
# ---------------------------------------------------------------------------


def _build_teleport(opts: dict[str, Any]) -> str:
    mode = opts["mode"]
    common = '''local Players = game:GetService("Players")
local localPlayer = Players.LocalPlayer

local function getRoot(character)
    if not character then
        return nil
    end
    return character:FindFirstChild("HumanoidRootPart") or character.PrimaryPart
end

local root = getRoot(localPlayer.Character)
if not root then
    error("Local HumanoidRootPart is not available; run after the character spawns", 0)
end
'''
    if mode == "coords":
        x, y, z = opts["position"]
        action = (
            f"local destination = Vector3.new({_lua_num(x)}, {_lua_num(y)}, {_lua_num(z)})\n"
            "root.CFrame = CFrame.new(destination)\n"
        )
    else:
        name = opts["target_player"]
        wait = _lua_num(opts["max_wait"])
        action = (
            f"local targetName = {_lua_str(name)}\n"
            "local target = Players:FindFirstChild(targetName)\n"
            "if not target then\n"
            "    error(\"Player not found: \" .. targetName, 0)\n"
            "end\n"
            "local waited = 0\n"
            "local targetRoot = getRoot(target.Character)\n"
            "while not targetRoot and waited < " + wait + " do\n"
            "    task.wait(0.1)\n"
            "    waited += 0.1\n"
            "    targetRoot = getRoot(target.Character)\n"
            "end\n"
            "if not targetRoot or not targetRoot.Parent then\n"
            "    error(\"Target character/HumanoidRootPart is not available: \" .. targetName, 0)\n"
            "end\n"
            "root.CFrame = CFrame.new(targetRoot.Position + Vector3.new(0, 3, 0))\n"
        )
    return _header("teleport", f"mode={mode}; one-shot CFrame move") + common + "\n" + action


# ---------------------------------------------------------------------------
# Fullbright
# ---------------------------------------------------------------------------

_FULLBRIGHT_TEMPLATE = Template(r'''local CONFIG = {
    brightness = $brightness,
    clockTime = $clock_time,
    fogEnd = $fog_end,
    ambient = Color3.fromRGB($ambient_r, $ambient_g, $ambient_b),
    outdoorAmbient = Color3.fromRGB($outdoor_r, $outdoor_g, $outdoor_b),
    globalShadows = $global_shadows,
    toggleKey = "$toggle_key",
}

local Lighting = game:GetService("Lighting")
local UserInputService = game:GetService("UserInputService")

local toggleKey = resolveKey(CONFIG.toggleKey)
if not toggleKey then
    error("Invalid toggleKey '" .. CONFIG.toggleKey .. "'; use an Enum.KeyCode member name such as F6", 0)
end

local enabled = false
local cleaned = false
local originals = {
    Brightness = Lighting.Brightness,
    ClockTime = Lighting.ClockTime,
    FogEnd = Lighting.FogEnd,
    Ambient = Lighting.Ambient,
    OutdoorAmbient = Lighting.OutdoorAmbient,
    GlobalShadows = Lighting.GlobalShadows,
}

local function apply()
    Lighting.Brightness = CONFIG.brightness
    Lighting.ClockTime = CONFIG.clockTime
    Lighting.FogEnd = CONFIG.fogEnd
    Lighting.Ambient = CONFIG.ambient
    Lighting.OutdoorAmbient = CONFIG.outdoorAmbient
    Lighting.GlobalShadows = CONFIG.globalShadows
end

local function restore()
    Lighting.Brightness = originals.Brightness
    Lighting.ClockTime = originals.ClockTime
    Lighting.FogEnd = originals.FogEnd
    Lighting.Ambient = originals.Ambient
    Lighting.OutdoorAmbient = originals.OutdoorAmbient
    Lighting.GlobalShadows = originals.GlobalShadows
end

local function setEnabled(value)
    enabled = value
    if enabled then
        apply()
    else
        restore()
    end
end

local inputConn = UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if gameProcessed then
        return
    end
    if input.KeyCode == toggleKey then
        setEnabled(not enabled)
    end
end)

local function cleanup()
    if cleaned then
        return
    end
    cleaned = true
    inputConn:Disconnect()
    if enabled then
        restore()
    end
    enabled = false
    if shared.RBX_LUAU_MCP_FULLBRIGHT_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_FULLBRIGHT_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_FULLBRIGHT_Cleanup = cleanup
setEnabled(true)
''')


def _build_fullbright(opts: dict[str, Any]) -> str:
    ar, ag, ab = _rgb(opts["ambient"])
    or_, og, ob = _rgb(opts["outdoor_ambient"])
    body = _FULLBRIGHT_TEMPLATE.substitute(
        brightness=_lua_num(opts["brightness"]),
        clock_time=_lua_num(opts["clock_time"]),
        fog_end=_lua_num(opts["fog_end"]),
        ambient_r=str(ar), ambient_g=str(ag), ambient_b=str(ab),
        outdoor_r=str(or_), outdoor_g=str(og), outdoor_b=str(ob),
        global_shadows="true" if opts["global_shadows"] else "false",
        toggle_key=opts["toggle_key"],
    )
    return _header("fullbright", f"toggle key: {opts['toggle_key']}") + _shared_prelude("RBX_LUAU_MCP_FULLBRIGHT_Cleanup") + _RESOLVE_KEY + body


# ---------------------------------------------------------------------------
# Infinite jump
# ---------------------------------------------------------------------------

_INFINITE_JUMP_TEMPLATE = Template(r'''local CONFIG = {
    toggleKey = "$toggle_key",
}

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local localPlayer = Players.LocalPlayer

local toggleKey = resolveKey(CONFIG.toggleKey)
if not toggleKey then
    error("Invalid toggleKey '" .. CONFIG.toggleKey .. "'; use an Enum.KeyCode member name such as J", 0)
end

local enabled = true
local cleaned = false

local jumpConn = UserInputService.JumpRequest:Connect(function()
    if not enabled then
        return
    end
    if UserInputService:GetFocusedTextBox() then
        return
    end
    local character = localPlayer.Character
    if not character then
        return
    end
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    if humanoid and humanoid.Health > 0 then
        humanoid:ChangeState(Enum.HumanoidStateType.Jumping)
    end
end)

local inputConn = UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if gameProcessed then
        return
    end
    if input.KeyCode == toggleKey then
        enabled = not enabled
    end
end)

local function cleanup()
    if cleaned then
        return
    end
    cleaned = true
    enabled = false
    jumpConn:Disconnect()
    inputConn:Disconnect()
    if shared.RBX_LUAU_MCP_INFINITE_JUMP_Cleanup == cleanup then
        shared.RBX_LUAU_MCP_INFINITE_JUMP_Cleanup = nil
    end
end

shared.RBX_LUAU_MCP_INFINITE_JUMP_Cleanup = cleanup
''')


def _build_infinite_jump(opts: dict[str, Any]) -> str:
    body = _INFINITE_JUMP_TEMPLATE.substitute(toggle_key=opts["toggle_key"])
    return _header("infinite_jump", f"toggle key: {opts['toggle_key']}") + _shared_prelude("RBX_LUAU_MCP_INFINITE_JUMP_Cleanup") + _RESOLVE_KEY + body


# ---------------------------------------------------------------------------
# Feature catalog
# ---------------------------------------------------------------------------

_FEATURES: dict[str, Feature] = {
    "esp": Feature(
        name="esp",
        summary="Draws boxes and optional name/distance/health labels over other players using Camera:WorldToViewportPoint. Supports a pure-GUI renderer or an executor Drawing renderer.",
        params=(
            Param("renderer", "enum", "gui", "Overlay backend: 'gui' uses ScreenGui/Frame/UIStroke (no Drawing library); 'drawing' uses executor Drawing.new objects.", choices=("gui", "drawing")),
            Param("max_distance", "number", 1000.0, "Maximum distance in studs from the camera to the target's root part.", minimum=10.0, maximum=50000.0),
            Param("team_check", "boolean", True, "Skip players whose Team is non-nil and equal to the local player's Team."),
            Param("box_color", "color", "#00FF7F", "Hex RGB color for the ESP box (format #RRGGBB)."),
            Param("show_name", "boolean", True, "Show player.DisplayName above the box."),
            Param("show_distance", "boolean", True, "Append distance in studs to the info label."),
            Param("show_health", "boolean", True, "Append rounded Humanoid.Health to the info label."),
            Param("text_size", "integer", 14, "Font size in pixels for ESP labels.", minimum=8, maximum=36),
            Param("toggle_key", "key", "RightShift", "Enum.KeyCode member name used to toggle rendering (e.g. RightShift, E, F6). Case-sensitive in Roblox."),
        ),
        notes=(
            "Requires an executor to run client-side Luau. renderer='drawing' additionally requires an executor Drawing library; verify its property names on your executor.",
            "GUI mode creates a ScreenGui under PlayerGui with IgnoreGuiInset = true and DisplayOrder = 999. Game UIs with higher DisplayOrder can cover it.",
            "Uses Character:GetBoundingBox(); accessories or tools can enlarge the box. Boxes are only drawn when both top and bottom project with onScreen=true via WorldToViewportPoint.",
            "Starts enabled. Toggle with toggle_key; an invalid key name leaves rendering enabled with no toggle (the script does not error for ESP).",
            "Client-side visuals only; anti-cheat or screenshot/PoT checks can still observe overlays or injected execution.",
        ),
        builder=_build_esp,
    ),
    "aimbot": Feature(
        name="aimbot",
        summary="Camera-only aim assist: picks the closest on-screen player inside a pixel FOV radius around viewport center and lerps Camera.CFrame toward the target while active.",
        params=(
            Param("fov_radius", "number", 200.0, "Pixel radius around viewport center in which targets are considered.", minimum=1.0, maximum=4000.0),
            Param("smoothing", "number", 0.2, "Camera lerp strength per 1/60 s step (0.01 = slow, 1 = snaps directly to target).", minimum=0.01, maximum=1.0),
            Param("max_distance", "number", 1000.0, "Maximum distance in studs from camera to target part.", minimum=10.0, maximum=50000.0),
            Param("team_check", "boolean", True, "Skip players whose Team is non-nil and equal to the local player's Team."),
            Param("visibility_check", "boolean", False, "When true, raycast from camera to target and require the first hit to belong to the target character."),
            Param("activation", "enum", "hold", "'hold' aims only while aim_key is held; 'always' aims whenever the window is focused.", choices=("hold", "always")),
            Param("aim_key", "key", "E", "Enum.KeyCode member name for hold activation (e.g. E, Q, RightShift). Case-sensitive."),
            Param("target_part", "enum", "head", "Aim point: Head (fallback HumanoidRootPart) or torso (UpperTorso/Torso fallback HumanoidRootPart).", choices=("head", "torso")),
        ),
        notes=(
            "Requires an executor. Rotates workspace.CurrentCamera on the client only; it never moves the mouse or clicks. Client camera rotation may be ignored or corrected by some games.",
            "Runs via BindToRenderStep at Enum.RenderPriority.Camera.Value + 1 so it applies after the default camera scripts each frame.",
            "Only targets where Camera:WorldToViewportPoint returns onScreen=true and Z > 0; FOV is measured from viewport center, not the OS cursor.",
            "visibility_check uses Workspace:Raycast excluding only the local character. Transparent parts with CanQuery/CanCollide enabled can block the ray; CanQuery=false parts are ignored.",
            "Tracks WindowFocused/WindowFocusReleased events (WindowFocused is an event, not a bool property) and skips while GetFocusedTextBox() returns a TextBox.",
            "Does not bypass server anti-cheat or add aim prediction/recoil compensation; tune fov_radius/smoothing for your use case.",
        ),
        builder=_build_aimbot,
    ),
    "walkspeed": Feature(
        name="walkspeed",
        summary="Sets Humanoid.WalkSpeed on the local character and optionally reapplies it periodically and after respawns.",
        params=(
            Param("value", "number", 32.0, "Desired Humanoid.WalkSpeed value (studs/second).", minimum=1.0, maximum=10000.0),
            Param("reapply_interval", "number", 0.25, "Seconds between periodic reapplications via Heartbeat. Use 0 to disable periodic reapply (only initial set and CharacterAdded).", minimum=0.0, maximum=60.0),
        ),
        notes=(
            "Requires an executor. WalkSpeed is replicated/client-predicted but game scripts or server checks can reset, clamp, or flag it.",
            "Applies immediately, again on localPlayer.CharacterAdded, and every reapply_interval seconds when > 0.",
            "Does not restore the previous value on cleanup; rerunning the template replaces the previous connections and applies new options.",
        ),
        builder=_build_walkspeed,
    ),
    "jump": Feature(
        name="jump",
        summary="Changes local jump power (UseJumpPower=true + JumpPower) or jump height (UseJumpPower=false + JumpHeight), with optional periodic reapply and respawn hook.",
        params=(
            Param("mode", "enum", "power", "'power' sets UseJumpPower=true and JumpPower; 'height' sets UseJumpPower=false and JumpHeight.", choices=("power", "height")),
            Param("value", "number", 100.0, "Desired JumpPower or JumpHeight value, depending on mode.", minimum=1.0, maximum=10000.0),
            Param("reapply_interval", "number", 0.25, "Seconds between periodic reapplications via Heartbeat. Use 0 to disable periodic reapply.", minimum=0.0, maximum=60.0),
        ),
        notes=(
            "Requires an executor. Humanoid:UseJumpPower selects which property Roblox uses; both values are not applied at once.",
            "Applies immediately and on localPlayer.CharacterAdded; periodic reapply is driven by RunService.Heartbeat.",
            "Games may overwrite jump properties or enforce movement checks server-side. Does not restore previous values on cleanup.",
        ),
        builder=_build_jump,
    ),
    "noclip": Feature(
        name="noclip",
        summary="Temporarily sets CanCollide=false on BaseParts under the local character while enabled, restoring original values on toggle-off or cleanup.",
        params=(
            Param("toggle_key", "key", "N", "Enum.KeyCode member name to toggle noclip (e.g. N, RightShift). Case-sensitive."),
            Param("refresh_interval", "number", 0.1, "Seconds between scans of the character for new BaseParts while enabled.", minimum=0.01, maximum=2.0),
        ),
        notes=(
            "Requires an executor. Starts enabled. Press toggle_key to disable noclip and restore saved CanCollide values.",
            "Tracks original CanCollide per part in a weak-key table. Parts destroyed before restore are skipped.",
            "Client-side collision change only; server physics/anti-cheat may correct or detect it.",
        ),
        builder=_build_noclip,
    ),
    "fly": Feature(
        name="fly",
        summary="Toggles flight on the local character with Attachment + LinearVelocity + AlignOrientation; WASD moves relative to camera, Space rises, LeftControl descends.",
        params=(
            Param("speed", "number", 50.0, "Flight speed in studs/second (direction is normalized before multiplying).", minimum=1.0, maximum=2000.0),
            Param("toggle_key", "key", "F", "Enum.KeyCode member name to toggle flight on/off (e.g. F, G). Case-sensitive."),
        ),
        notes=(
            "Requires an executor. Starts DISABLED; press toggle_key to enable flight and press again to disable and destroy constraints.",
            "While flying, sets Humanoid.PlatformStand=true so humanoid movement does not fight the constraints; restores false when released.",
            "LinearVelocity is configured explicitly with RelativeTo=World, VelocityConstraintMode=Vector, VectorVelocity, and MaxForce=1e6. If behavior differs in your client, inspect ForceLimitsEnabled/ForceLimitMode at runtime in Studio.",
            "W/S/A/D use camera LookVector/RightVector, Space adds world up, LeftControl adds world down; movement input is ignored while a TextBox is focused.",
            "Rebuilds constraints if the character respawns or the attachments/constraints disappear. Other scripts or game movement controllers may conflict.",
        ),
        builder=_build_fly,
    ),
    "teleport": Feature(
        name="teleport",
        summary="One-shot CFrame teleport of the local HumanoidRootPart to fixed coordinates or to 3 studs above another player's HumanoidRootPart.",
        params=(
            Param("mode", "enum", "coords", "'coords' teleports to position [x,y,z]; 'player' teleports above target_player.", choices=("coords", "player")),
            Param("position", "vec3", (0.0, 10.0, 0.0), "Destination [x, y, z] in studs used when mode='coords'."),
            Param("target_player", "string", "", "Exact Roblox username (Players child name) used when mode='player'. Must match [A-Za-z0-9_]{1,20}.", pattern=r"^[A-Za-z0-9_]{0,20}$"),
            Param("max_wait", "number", 5.0, "Maximum seconds to wait for the target's HumanoidRootPart when mode='player'.", minimum=0.0, maximum=60.0),
        ),
        notes=(
            "Requires an executor. One-shot script: it does not loop or restore position.",
            "For mode='player', Players:FindFirstChild uses the exact username (case-sensitive); the target must be in the same server. Destination is target root position + 3 studs on Y.",
            "Only moves the local client CFrame. Server anti-cheat, unanchored physics, streaming, or game teleport handlers can snap the character back or reject the move.",
            "Run after the local character exists with a HumanoidRootPart/PrimaryPart; the script errors clearly otherwise.",
        ),
        builder=_build_teleport,
    ),
    "fullbright": Feature(
        name="fullbright",
        summary="Overrides client Lighting properties (Brightness, ClockTime, FogEnd, Ambient, OutdoorAmbient, GlobalShadows) and restores saved originals on toggle-off or cleanup.",
        params=(
            Param("brightness", "number", 2.0, "Lighting.Brightness override.", minimum=0.0, maximum=10.0),
            Param("clock_time", "number", 14.0, "Lighting.ClockTime override in hours (0-24).", minimum=0.0, maximum=24.0),
            Param("fog_end", "number", 1000000.0, "Lighting.FogEnd override in studs.", minimum=100.0, maximum=1000000000.0),
            Param("ambient", "color", "#FFFFFF", "Lighting.Ambient color as hex #RRGGBB."),
            Param("outdoor_ambient", "color", "#FFFFFF", "Lighting.OutdoorAmbient color as hex #RRGGBB."),
            Param("global_shadows", "boolean", False, "Lighting.GlobalShadows override; false removes global shadows."),
            Param("toggle_key", "key", "F6", "Enum.KeyCode member name to toggle fullbright (e.g. F6). Case-sensitive."),
        ),
        notes=(
            "Requires an executor. Starts enabled; toggle_key switches between applied values and the saved originals.",
            "Client-side Lighting changes only; post-processing effects, Atmosphere, Sky, or ColorCorrection objects can still keep the scene dark.",
            "Original property values are captured at script start; if another script changes Lighting while this template is disabled, restoring overwrites those changes with the captured values.",
        ),
        builder=_build_fullbright,
    ),
    "infinite_jump": Feature(
        name="infinite_jump",
        summary="Listens to UserInputService.JumpRequest and calls Humanoid:ChangeState(Enum.HumanoidStateType.Jumping) while enabled.",
        params=(
            Param("toggle_key", "key", "J", "Enum.KeyCode member name to toggle infinite jump (e.g. J, RightShift). Case-sensitive."),
        ),
        notes=(
            "Requires an executor. Starts enabled. Press toggle_key to disable; jump events are ignored while GetFocusedTextBox() returns a TextBox.",
            "Client-state technique; some games lock humanoid state, apply jump cooldowns, or validate jumps server-side, which can neutralize it.",
        ),
        builder=_build_infinite_jump,
    ),
}


# ---------------------------------------------------------------------------
# Validation / public API
# ---------------------------------------------------------------------------


def _validate_value(feature: Feature, param: Param, value: Any) -> Any:
    where = f"option '{param.name}' for feature '{feature.name}'"

    if param.kind == "number":
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            raise TemplateError(f"{where} must be a number")
        number = float(value)
        if not math.isfinite(number):
            raise TemplateError(f"{where} must be finite")
        if param.minimum is not None and number < param.minimum:
            raise TemplateError(f"{where} must be >= {param.minimum}")
        if param.maximum is not None and number > param.maximum:
            raise TemplateError(f"{where} must be <= {param.maximum}")
        return number

    if param.kind == "integer":
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            raise TemplateError(f"{where} must be an integer")
        number = float(value)
        if not math.isfinite(number) or not number.is_integer():
            raise TemplateError(f"{where} must be an integer")
        integer = int(number)
        if param.minimum is not None and integer < param.minimum:
            raise TemplateError(f"{where} must be >= {int(param.minimum)}")
        if param.maximum is not None and integer > param.maximum:
            raise TemplateError(f"{where} must be <= {int(param.maximum)}")
        return integer

    if param.kind == "boolean":
        if not isinstance(value, bool):
            raise TemplateError(f"{where} must be a boolean")
        return value

    if param.kind == "enum":
        if not isinstance(value, str) or value not in param.choices:
            raise TemplateError(f"{where} must be one of: {', '.join(param.choices)}")
        return value

    if param.kind == "color":
        if not isinstance(value, str) or not _COLOR_RE.match(value):
            raise TemplateError(f"{where} must be a hex RGB string like #00FF7F")
        return value.upper()

    if param.kind == "key":
        if not isinstance(value, str) or not _LUA_KEY_RE.match(value):
            raise TemplateError(f"{where} must be an Enum.KeyCode member name using letters/digits (e.g. E, RightShift, F6)")
        return value

    if param.kind == "string":
        if not isinstance(value, str):
            raise TemplateError(f"{where} must be a string")
        if param.pattern and not re.match(param.pattern, value):
            raise TemplateError(f"{where} does not match required pattern {param.pattern}")
        if len(value) > 200:
            raise TemplateError(f"{where} is too long (max 200 characters)")
        return value

    if param.kind == "vec3":
        if isinstance(value, (str, bytes)) or not isinstance(value, (list, tuple)) or len(value) != 3:
            raise TemplateError(f"{where} must be an array of three finite numbers [x, y, z]")
        result: list[float] = []
        for component in value:
            if isinstance(component, bool) or not isinstance(component, (int, float)):
                raise TemplateError(f"{where} components must be numbers")
            number = float(component)
            if not math.isfinite(number):
                raise TemplateError(f"{where} components must be finite")
            result.append(number)
        return tuple(result)

    raise TemplateError(f"Unsupported parameter kind '{param.kind}' on {feature.name}.{param.name}")


def _coerce_options(feature: Feature, raw_options: Any) -> dict[str, Any]:
    if raw_options is None:
        raw_options = {}
    if not isinstance(raw_options, dict):
        raise TemplateError("options must be an object (JSON object)")

    allowed = {param.name for param in feature.params}
    unknown = sorted(set(raw_options) - allowed)
    if unknown:
        raise TemplateError(
            f"Unknown option(s) for feature '{feature.name}': {', '.join(unknown)}. "
            f"Allowed options: {', '.join(sorted(allowed))}"
        )

    result: dict[str, Any] = {}
    for param in feature.params:
        if param.name in raw_options:
            raw_value = raw_options[param.name]
        else:
            raw_value = list(param.default) if isinstance(param.default, tuple) else param.default
        result[param.name] = _validate_value(feature, param, raw_value)

    if feature.name == "teleport":
        if result["mode"] == "player":
            if not _PLAYER_NAME_RE.match(result["target_player"]):
                raise TemplateError(
                    "option 'target_player' must be a Roblox username matching [A-Za-z0-9_]{1,20} when mode='player'"
                )
    return result


def _describe_feature(feature: Feature) -> dict[str, Any]:
    params: list[dict[str, Any]] = []
    for param in feature.params:
        default: Any = list(param.default) if isinstance(param.default, tuple) else param.default
        params.append({
            "name": param.name,
            "type": param.kind,
            "default": default,
            "description": param.description,
            "minimum": param.minimum,
            "maximum": param.maximum,
            "choices": list(param.choices) if param.choices else None,
            "pattern": param.pattern,
        })
    return {
        "name": feature.name,
        "summary": feature.summary,
        "executor_required": True,
        "params": params,
        "notes": list(feature.notes),
    }


def template_catalog(feature: str | None = None) -> dict[str, Any]:
    if feature is not None:
        if not isinstance(feature, str):
            raise TemplateError("feature must be a string")
        key = feature.strip().lower()
        spec = _FEATURES.get(key)
        if spec is None:
            raise TemplateError(f"Unknown feature '{feature}'. Available: {', '.join(_FEATURES)}")
        return {"feature": _describe_feature(spec)}

    return {
        "total": len(_FEATURES),
        "executor_required": True,
        "features": [_describe_feature(feature) for feature in _FEATURES.values()],
        "usage": "Call generate_script with {feature, options}; omitted options use defaults. Use validate_luau to check generated or custom Luau.",
        "global_notes": [
            "All templates are client-side Luau intended to be executed by a Roblox executor; they are not standalone desktop apps or vanilla LocalScripts.",
            "API names were checked against the cached API-Dump snapshot; live behavior depends on the game and executor.",
            "Generated code only changes client-side visuals/state. Server-side movement validation and anti-cheat can override or detect it.",
        ],
    }


def generate_script(feature: str, options: dict[str, Any] | None = None) -> dict[str, Any]:
    if not isinstance(feature, str):
        raise TemplateError("feature must be a string")
    key = feature.strip().lower()
    spec = _FEATURES.get(key)
    if spec is None:
        raise TemplateError(f"Unknown feature '{feature}'. Available: {', '.join(_FEATURES)}")
    opts = _coerce_options(spec, options if options is not None else {})
    script = spec.builder(opts)

    serializable_opts: dict[str, Any] = {}
    for param in spec.params:
        value = opts[param.name]
        serializable_opts[param.name] = list(value) if isinstance(value, tuple) else value

    notes = list(spec.notes)
    if key == "esp" and opts["renderer"] == "drawing":
        notes.insert(0, "Selected renderer='drawing': needs an executor with a Drawing library; Drawing property names can vary.")
    if key == "aimbot" and opts["activation"] == "hold":
        notes.append(f"Hold {opts['aim_key']} to aim. Target selection uses screen-space distance from viewport center.")
    if key == "fly":
        notes.append(f"Press {opts['toggle_key']} to enable flight (script starts disabled).")

    return {
        "feature": spec.name,
        "executor_required": True,
        "script": script,
        "options_used": serializable_opts,
        "notes": notes,
    }
