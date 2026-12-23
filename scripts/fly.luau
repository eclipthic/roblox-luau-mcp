-- Roblox Luau Helper MCP template: fly
-- Client-side executor script. Server-side validation/game scripts may override client changes.
-- press F to toggle flight; starts disabled

local function sharedEnv()
    if type(getgenv) == "function" then
        return getgenv()
    end
    return _G
end
local shared = sharedEnv()
if type(shared.RBX_LUAU_MCP_FLY_Cleanup) == "function" then
    pcall(shared.RBX_LUAU_MCP_FLY_Cleanup)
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
    speed = 60,
    toggleKey = "F",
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
