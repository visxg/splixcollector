-- Splix Collector: Yule Log goat farm (fast / anticheat-aware)
-- goats:  workspace.Generated.Obstacles[*].Goat.Hitbox (ride obstacles along -X)
-- finish: workspace.Imporant.Finish -> Finish GUI -> PLAY AGAIN
--
-- Server rules this build obeys (measured live on place 97516353747811):
--   * cumulative run speed above ~68 studs/s -> run reset (teleport to spawn, no reward)
--   * finishing before ~25s elapsed        -> run reset (no reward)
--   * a raw TweenService / CFrame jump to the finish is caught instantly
-- So the cycle flies the real track at <= 68, parks just in front of Finish,
-- waits out the 25s gate, then walks through it. That is the fastest legal run.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")

local player = Players.LocalPlayer
local getconnections = getconnections
local firesignal = firesignal
local getgenv = getgenv

local CONFIG = {
    MoveSpeed = 67,        -- studs/s. 68+ starts tripping the server speed check
    SpeedCap = 68,
    FinishGate = 25.9,     -- local elapsed at the moment we reach Finish
    ParkX = 884,           -- hover point just in front of Finish (front face 901.8)
    CrossX = 910,          -- touch point inside Finish
    StartX = -660,         -- point past Start (-686.6) that flips LogState -> Running
    TrackY = 161.4,
    TrackZ = 6.49,
    CollectTime = 25,      -- chase goats until this elapsed (capped by parkBy)
    RestartDelay = 0.1,
    GoatCooldown = 1.5,
    ParkMargin = 0.15,
}

local COL = {
    bg = Color3.fromRGB(15, 15, 20),
    sidebar = Color3.fromRGB(20, 20, 27),
    card = Color3.fromRGB(26, 26, 34),
    stroke = Color3.fromRGB(42, 42, 54),
    text = Color3.fromRGB(236, 236, 242),
    dim = Color3.fromRGB(138, 138, 156),
    accent = Color3.fromRGB(96, 232, 140),
    off = Color3.fromRGB(52, 52, 66),
    close = Color3.fromRGB(232, 98, 98),
}

local mode = "idle"
local currentStatus = "farm stopped"
local farmActive = false
local farmInfinite = false
local farmGeneration = 0
local finishRequested = false
local runStartedAt = nil
local gotoBusy = false
local moveGen = 0
local goatCooldown = {}
local gui = {}

local function setStatus(text)
    currentStatus = text
end

local function getRoot()
    local ch = player.Character
    if not ch then return nil end
    local root = ch:FindFirstChild("HumanoidRootPart")
    local hum = ch:FindFirstChildOfClass("Humanoid")
    return root, hum
end

local function getPlayerGui()
    return player:FindFirstChildOfClass("PlayerGui")
end

local function getFinishGui()
    local pg = getPlayerGui()
    return pg and pg:FindFirstChild("Finish")
end

local function getFinishPart()
    local imp = workspace:FindFirstChild("Imporant") or workspace:FindFirstChild("Important")
    if not imp then return nil end
    return imp:FindFirstChild("Finish")
end

local function getGoatAmount()
    local pg = getPlayerGui()
    local y = pg and pg:FindFirstChild("YuleUI")
    local g = y and y:FindFirstChild("Goats")
    local a = g and g:FindFirstChild("Amount")
    return a and a.Text or "-"
end

local function scanTargets()
    local list = {}
    local gen = workspace:FindFirstChild("Generated")
    local obs = gen and gen:FindFirstChild("Obstacles")
    if not obs then return list end
    for _, o in ipairs(obs:GetChildren()) do
        local g = o:FindFirstChild("Goat")
        if g then
            local hb = g:FindFirstChild("Hitbox")
            if hb and hb:IsA("BasePart") then
                table.insert(list, { goat = g, hitbox = hb, obstacle = o })
            end
        end
    end
    return list
end

---------------------------------------------------------------------------
-- movement driver: one Heartbeat owns the root CFrame
---------------------------------------------------------------------------
local drive = {
    goal = nil,
    holdCF = nil,
    speed = CONFIG.MoveSpeed,
    arrived = false,
    enabled = true,
}

RunService.Heartbeat:Connect(function(dt)
    if not drive.enabled then return end
    local root = getRoot()
    if not root then return end
    if drive.goal then
        local cur = root.Position
        local d = drive.goal - cur
        local dist = d.Magnitude
        local step = drive.speed * dt
        if dist <= math.max(step, 0.01) then
            root.CFrame = CFrame.new(drive.goal)
            drive.holdCF = CFrame.new(drive.goal)
            drive.arrived = true
        else
            local np = cur + d.Unit * step
            -- gravity pulls the root down between frames; pin Y to the goal plane
            np = Vector3.new(np.X, drive.goal.Y, np.Z)
            root.CFrame = CFrame.new(np)
            drive.holdCF = CFrame.new(np)
            drive.arrived = false
        end
        root.AssemblyLinearVelocity = Vector3.zero
        root.AssemblyAngularVelocity = Vector3.zero
    elseif drive.holdCF then
        root.CFrame = drive.holdCF
        root.AssemblyLinearVelocity = Vector3.zero
        root.AssemblyAngularVelocity = Vector3.zero
    end
end)

local function holdAt(pos)
    drive.goal = nil
    if pos then
        drive.holdCF = CFrame.new(pos)
    else
        local root = getRoot()
        drive.holdCF = root and root.CFrame or nil
    end
end

local function stopDrive()
    drive.goal = nil
    drive.holdCF = nil
    drive.arrived = false
end

local function newMove()
    moveGen = moveGen + 1
    return moveGen
end

local function moveTo(pos, gen, timeout)
    drive.speed = CONFIG.MoveSpeed
    drive.holdCF = nil
    drive.arrived = false
    drive.goal = pos
    local t0 = os.clock()
    local limit = timeout or 60
    while true do
        if gen and gen ~= moveGen then
            drive.goal = nil
            return "cancelled"
        end
        if drive.arrived then
            drive.goal = nil
            drive.holdCF = CFrame.new(pos)
            return "reached"
        end
        if os.clock() - t0 > limit then
            drive.goal = nil
            return "timeout"
        end
        task.wait()
    end
end

local function syncRunState()
    local st = player:GetAttribute("LogState")
    if st == "Running" then
        if not runStartedAt then runStartedAt = os.clock() end
    else
        runStartedAt = nil
    end
    return st
end

player:GetAttributeChangedSignal("LogState"):Connect(function()
    syncRunState()
end)

local function getElapsed()
    if not runStartedAt then return nil end
    return os.clock() - runStartedAt
end

local function waitState(want, timeout)
    local t0 = os.clock()
    while os.clock() - t0 < (timeout or 5) do
        if syncRunState() == want then return true end
        task.wait()
    end
    return false
end

local function clickPlayAgain()
    local fg = getFinishGui()
    if not fg or not fg.Enabled then return false end
    local bg = fg:FindFirstChild("EndScreenBG")
    local container = bg and bg:FindFirstChild("Container")
    local playAgain = container and container:FindFirstChild("PlayAgain")
    local btn = playAgain and (playAgain:FindFirstChild("Button") or playAgain:FindFirstChildOfClass("ImageButton"))
    if not btn then return false end

    local fired = false
    if getconnections then
        local ok, conns = pcall(getconnections, btn.Activated)
        if ok and conns then
            for _, c in ipairs(conns) do
                if c.Enabled then
                    if pcall(function() c:Fire() end) then fired = true end
                end
            end
        end
    end
    if not fired and firesignal then
        fired = pcall(firesignal, btn.Activated)
    end
    return fired
end

-- wait until a fresh character is standing at spawn with LogState = Ready
local function ensureSpawned(timeout)
    local t0 = os.clock()
    while os.clock() - t0 < (timeout or 6) do
        local root = getRoot()
        if root and player:GetAttribute("LogState") == "Ready" and root.Position.X < -700 then
            return true
        end
        task.wait(0.05)
    end
    return false
end

---------------------------------------------------------------------------
-- goat chase + run finish
---------------------------------------------------------------------------
local function pickGoat(cur, elapsed, parkBy, speed, parkPos)
    local now = os.clock()
    local best, bestCost
    for _, t in ipairs(scanTargets()) do
        local hb = t.hitbox
        local last = goatCooldown[hb]
        if not last or now - last > CONFIG.GoatCooldown then
            local p = hb.Position
            local cost = ((p - cur).Magnitude + (parkPos - p).Magnitude) / speed
            if elapsed + cost <= parkBy then
                if not bestCost or cost < bestCost then
                    best, bestCost = t, cost
                end
            end
        end
    end
    return best, bestCost
end

local function chaseGoat(target, gen, speed, limit)
    local hb = target.hitbox
    drive.speed = speed
    local t0 = os.clock()
    while hb.Parent and os.clock() - t0 < limit do
        if gen ~= moveGen then break end
        if player:GetAttribute("LogState") ~= "Running" then break end
        drive.goal = hb.Position
        task.wait()
    end
    drive.goal = nil
    local root = getRoot()
    if root then drive.holdCF = root.CFrame end
    if hb.Parent then
        goatCooldown[hb] = os.clock()
        return "missed"
    end
    return "collected"
end

-- Must be called while LogState == Running.
local function finishRun(gen, opts)
    opts = opts or {}
    local gate = CONFIG.FinishGate
    local speed = CONFIG.MoveSpeed
    local parkPos = Vector3.new(CONFIG.ParkX, CONFIG.TrackY, CONFIG.TrackZ)
    local crossPos = Vector3.new(CONFIG.CrossX, CONFIG.TrackY, CONFIG.TrackZ)
    local crossLead = (crossPos - parkPos).Magnitude / speed
    local beginCross = gate - crossLead
    local parkBy = beginCross - CONFIG.ParkMargin
    local collectUntil = math.min(opts.collectUntil or CONFIG.CollectTime, parkBy)

    -- collect phase: fly toward the park spot, detour only for goats that fit the budget
    while true do
        if gen ~= moveGen then stopDrive(); return "cancelled" end
        if finishRequested then break end
        if player:GetAttribute("LogState") ~= "Running" then stopDrive(); return "reset" end
        local root = getRoot()
        if not root then stopDrive(); return "nochar" end
        local elapsed = getElapsed() or 0
        if elapsed >= collectUntil then break end

        local target, cost = pickGoat(root.Position, elapsed, parkBy, speed, parkPos)
        if target then
            setStatus(string.format("goat %s  %.1fs", tostring(target.obstacle.Name), elapsed))
            chaseGoat(target, gen, speed, (cost or 2) + 1.5)
        else
            local d = parkPos - root.Position
            if d.Magnitude < 6 then
                holdAt(root.Position)
                if elapsed >= parkBy then break end
                setStatus(string.format("holding %.1fs / %.1fs", elapsed, parkBy))
                task.wait(0.05)
            else
                drive.speed = speed
                drive.goal = parkPos
                setStatus(string.format("heading to finish %.1fs", elapsed))
                task.wait(0.03)
            end
        end
    end

    -- head to the park spot
    if gen ~= moveGen then stopDrive(); return "cancelled" end
    if player:GetAttribute("LogState") ~= "Running" then stopDrive(); return "reset" end
    setStatus("heading to finish")
    local r = moveTo(parkPos, gen, 20)
    if r ~= "reached" then
        if r == "cancelled" then return "cancelled" end
        return r
    end

    -- wait out the 25s gate
    while true do
        if gen ~= moveGen then stopDrive(); return "cancelled" end
        if player:GetAttribute("LogState") ~= "Running" then stopDrive(); return "reset" end
        local elapsed = getElapsed() or 0
        if elapsed >= beginCross then break end
        setStatus(string.format("waiting gate %.1fs / %.1fs", elapsed, gate))
        task.wait(0.02)
    end

    -- cross Finish
    setStatus("crossing finish")
    r = moveTo(crossPos, gen, 8)
    if r == "cancelled" then return "cancelled" end

    local t0 = os.clock()
    local fg
    while os.clock() - t0 < 2.5 do
        fg = getFinishGui()
        if fg and fg.Enabled then break end
        if player:GetAttribute("LogState") == "Ready" then return "reset" end
        task.wait(0.05)
    end
    if not (fg and fg.Enabled) then
        if player:GetAttribute("LogState") == "Ready" then return "reset" end
        return "nofinish"
    end
    return "finished"
end

-- Assumes we are at spawn/Ready or already Running. Crosses Start to flip Running.
local function startRun(gen)
    local st = syncRunState()
    if st == "Running" then return true end
    if st == "Finished" then
        stopDrive()
        clickPlayAgain()
        ensureSpawned(6)
    end
    local r = moveTo(Vector3.new(CONFIG.StartX, CONFIG.TrackY, CONFIG.TrackZ), gen, 15)
    if r ~= "reached" then return false end
    return waitState("Running", 3)
end

local function runOneCycle(gen, opts)
    opts = opts or {}
    local fg = getFinishGui()
    if fg and fg.Enabled then
        stopDrive()
        clickPlayAgain()
        ensureSpawned(6)
    end
    if gen ~= moveGen then return "cancelled" end

    local started = startRun(gen)
    if gen ~= moveGen then return "cancelled" end
    if not started then
        setStatus("run did not start")
        return "nostart"
    end

    local res = finishRun(gen, opts)
    if res ~= "finished" then
        return res
    end

    if opts.restart then
        stopDrive()
        task.wait(CONFIG.RestartDelay)
        local clicked = clickPlayAgain()
        if not clicked then
            task.wait(0.2)
            clicked = clickPlayAgain()
        end
        if not clicked then return "restartfailed" end
        ensureSpawned(6)
    end
    return "finished"
end

---------------------------------------------------------------------------
-- farm control
---------------------------------------------------------------------------
local function refreshFarmToggles()
    if gui.setAutoFarm then gui.setAutoFarm(farmActive and not farmInfinite) end
    if gui.setInfinity then gui.setInfinity(farmActive and farmInfinite) end
end

local function stopFarm()
    local wasActive = farmActive
    farmActive = false
    farmInfinite = false
    finishRequested = false
    farmGeneration = farmGeneration + 1
    if wasActive then
        newMove()
        stopDrive()
        mode = "idle"
        setStatus("farm stopped")
        local _, hum = getRoot()
        if hum then hum.AutoRotate = true end
    end
    refreshFarmToggles()
end

local function farmLoop(gen)
    while farmActive and farmGeneration == gen do
        mode = "collect"
        local res = runOneCycle(gen, {
            collectUntil = CONFIG.CollectTime,
            restart = true,
        })
        finishRequested = false
        if not (farmActive and farmGeneration == gen) then break end
        if res == "cancelled" then break end
        if res ~= "finished" then
            setStatus("retry: " .. tostring(res))
            task.wait(0.3)
        end
    end
end

local function beginFarm(infinite)
    if farmActive and farmInfinite == infinite then return end
    if farmActive then stopFarm() end
    farmActive = true
    farmInfinite = infinite
    farmGeneration = farmGeneration + 1
    local gen = newMove()
    local fgen = farmGeneration
    finishRequested = false
    mode = "collect"
    setStatus(infinite and "infinity farm" or "auto farm")
    refreshFarmToggles()
    task.spawn(function()
        farmLoop(fgen)
    end)
end

local function goToFinish()
    if farmActive then
        finishRequested = true
        setStatus("finish requested")
        return
    end
    if gotoBusy then return end
    gotoBusy = true
    task.spawn(function()
        local gen = newMove()
        local st = syncRunState()
        local ok = (st == "Running")
        if not ok and st == "Ready" then ok = startRun(gen) end
        if ok then
            mode = "finish"
            setStatus("flying to finish")
            local res = finishRun(gen, { collectUntil = 0 })
            stopDrive()
            local root = getRoot()
            if root then holdAt(root.Position) end
            mode = "idle"
            setStatus(res == "finished" and "at finish" or ("finish: " .. tostring(res)))
        else
            setStatus("start a run first")
        end
        gotoBusy = false
    end)
end

player.CharacterAdded:Connect(function()
    stopDrive()
end)

---------------------------------------------------------------------------
-- UI
---------------------------------------------------------------------------
local function mkCorner(parent, radius)
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, radius or 8)
    c.Parent = parent
    return c
end

local function mkStroke(parent, color, thickness)
    local s = Instance.new("UIStroke")
    s.Color = color or COL.stroke
    s.Thickness = thickness or 1
    s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    s.Parent = parent
    return s
end

local function mkLabel(parent, text, pos, size, color, bold, xAlign)
    local l = Instance.new("TextLabel")
    l.BackgroundTransparency = 1
    l.Position = pos
    l.Size = size
    l.Font = bold and Enum.Font.GothamBold or Enum.Font.Gotham
    l.Text = text
    l.TextColor3 = color or COL.text
    l.TextSize = 14
    l.TextXAlignment = xAlign or Enum.TextXAlignment.Left
    l.TextYAlignment = Enum.TextYAlignment.Center
    l.Parent = parent
    return l
end

local function mkSection(parent, y, text)
    local l = mkLabel(parent, text, UDim2.new(0, 18, 0, y), UDim2.new(1, -36, 0, 14), COL.dim, true)
    l.TextSize = 11
    return l
end

local function createToggle(parent, y, text, initial, onChanged)
    local row = Instance.new("Frame")
    row.BackgroundTransparency = 1
    row.Position = UDim2.new(0, 18, 0, y)
    row.Size = UDim2.new(1, -36, 0, 30)
    row.Parent = parent
    mkLabel(row, text, UDim2.new(0, 0, 0, 0), UDim2.new(1, -52, 1, 0), COL.text, false)

    local track = Instance.new("Frame")
    track.BackgroundColor3 = initial and COL.accent or COL.off
    track.Position = UDim2.new(1, -42, 0.5, -10)
    track.Size = UDim2.new(0, 42, 0, 20)
    track.Parent = row
    mkCorner(track, 10)

    local knob = Instance.new("Frame")
    knob.BackgroundColor3 = Color3.fromRGB(250, 250, 252)
    knob.Size = UDim2.new(0, 16, 0, 16)
    knob.Position = initial and UDim2.new(1, -18, 0.5, -8) or UDim2.new(0, 2, 0.5, -8)
    knob.Parent = track
    mkCorner(knob, 8)

    local state = initial
    local function render()
        TweenService:Create(track, TweenInfo.new(0.15), { BackgroundColor3 = state and COL.accent or COL.off }):Play()
        TweenService:Create(knob, TweenInfo.new(0.15), { Position = state and UDim2.new(1, -18, 0.5, -8) or UDim2.new(0, 2, 0.5, -8) }):Play()
    end

    local btn = Instance.new("TextButton")
    btn.BackgroundTransparency = 1
    btn.Text = ""
    btn.Position = UDim2.new(1, -50, 0, 0)
    btn.Size = UDim2.new(0, 50, 1, 0)
    btn.Parent = row
    btn.MouseButton1Click:Connect(function()
        state = not state
        render()
        if onChanged then onChanged(state) end
    end)

    return function(v)
        state = v
        render()
    end
end

local function createButton(parent, y, text, onClick)
    local b = Instance.new("TextButton")
    b.BackgroundColor3 = COL.card
    b.Position = UDim2.new(0, 18, 0, y)
    b.Size = UDim2.new(1, -36, 0, 34)
    b.Font = Enum.Font.GothamBold
    b.Text = text
    b.TextColor3 = COL.text
    b.TextSize = 13
    b.AutoButtonColor = false
    b.Parent = parent
    mkCorner(b, 8)
    mkStroke(b, COL.stroke, 1)
    b.MouseEnter:Connect(function() b.BackgroundColor3 = Color3.fromRGB(34, 34, 45) end)
    b.MouseLeave:Connect(function() b.BackgroundColor3 = COL.card end)
    b.MouseButton1Click:Connect(onClick)
    return b
end

local function createSlider(parent, y, text, minV, maxV, step, value, onChanged)
    local row = Instance.new("Frame")
    row.BackgroundTransparency = 1
    row.Position = UDim2.new(0, 18, 0, y)
    row.Size = UDim2.new(1, -36, 0, 44)
    row.Parent = parent

    local function fmt(v)
        if step < 1 then return string.format("%.2f", v) end
        return tostring(math.floor(v + 0.5))
    end

    mkLabel(row, text, UDim2.new(0, 0, 0, 0), UDim2.new(1, -60, 0, 18), COL.text, false)
    local valueLabel = mkLabel(row, fmt(value), UDim2.new(1, -56, 0, 0), UDim2.new(0, 56, 0, 18), COL.accent, true, Enum.TextXAlignment.Right)

    local track = Instance.new("Frame")
    track.BackgroundColor3 = COL.off
    track.Position = UDim2.new(0, 0, 0, 28)
    track.Size = UDim2.new(1, 0, 0, 4)
    track.Parent = row
    mkCorner(track, 2)

    local fill = Instance.new("Frame")
    fill.BackgroundColor3 = COL.accent
    fill.Size = UDim2.new((value - minV) / (maxV - minV), 0, 1, 0)
    fill.Parent = track
    mkCorner(fill, 2)

    local knob = Instance.new("Frame")
    knob.BackgroundColor3 = Color3.fromRGB(250, 250, 252)
    knob.AnchorPoint = Vector2.new(0.5, 0.5)
    knob.Position = UDim2.new((value - minV) / (maxV - minV), 0, 0.5, 0)
    knob.Size = UDim2.new(0, 12, 0, 12)
    knob.Parent = track
    mkCorner(knob, 6)

    local function apply(v)
        v = math.clamp(v, minV, maxV)
        if step and step > 0 then
            v = math.floor((v - minV) / step + 0.5) * step + minV
            v = math.clamp(v, minV, maxV)
        end
        local rel = (v - minV) / (maxV - minV)
        fill.Size = UDim2.new(rel, 0, 1, 0)
        knob.Position = UDim2.new(rel, 0, 0.5, 0)
        valueLabel.Text = fmt(v)
        if onChanged then onChanged(v) end
        return v
    end

    local dragging = false
    local hit = Instance.new("TextButton")
    hit.BackgroundTransparency = 1
    hit.Text = ""
    hit.Position = UDim2.new(0, -8, 0, 16)
    hit.Size = UDim2.new(1, 16, 0, 28)
    hit.Parent = row

    local function fromInput(input)
        local rel = (input.Position.X - track.AbsolutePosition.X) / math.max(track.AbsoluteSize.X, 1)
        apply(minV + math.clamp(rel, 0, 1) * (maxV - minV))
    end

    hit.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            fromInput(input)
        end
    end)
    UserInputService.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            fromInput(input)
        end
    end)
    UserInputService.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = false
        end
    end)

    return apply
end

local function shutdown()
    stopFarm()
    newMove()
    drive.enabled = false
    stopDrive()
    local pg = getPlayerGui()
    local s = pg and pg:FindFirstChild("SplixCollector")
    if s then s:Destroy() end
    if getgenv then
        pcall(function()
            local env = getgenv()
            if env then env.SplixCollector = nil end
        end)
    end
end

local function buildGui()
    local pg = getPlayerGui()
    if not pg then return end
    local old = pg:FindFirstChild("SplixCollector")
    if old then old:Destroy() end

    local screen = Instance.new("ScreenGui")
    screen.Name = "SplixCollector"
    screen.ResetOnSpawn = false
    screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    screen.Parent = pg

    local root = Instance.new("Frame")
    root.AnchorPoint = Vector2.new(0.5, 0.5)
    root.Position = UDim2.new(0.5, 0, 0.5, 0)
    root.Size = UDim2.new(0, 500, 0, 380)
    root.BackgroundTransparency = 1
    root.Parent = screen

    local shadow = Instance.new("Frame")
    shadow.Position = UDim2.new(0, 0, 0, 6)
    shadow.Size = UDim2.new(1, 0, 1, 0)
    shadow.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
    shadow.BackgroundTransparency = 0.55
    shadow.BorderSizePixel = 0
    shadow.ZIndex = 0
    shadow.Parent = root
    mkCorner(shadow, 12)

    local window = Instance.new("Frame")
    window.Size = UDim2.new(1, 0, 1, 0)
    window.BackgroundColor3 = COL.bg
    window.BorderSizePixel = 0
    window.ClipsDescendants = true
    window.ZIndex = 1
    window.Parent = root
    mkCorner(window, 10)
    mkStroke(window, COL.stroke, 1)

    local header = Instance.new("Frame")
    header.Size = UDim2.new(1, 0, 0, 36)
    header.BackgroundColor3 = COL.bg
    header.BorderSizePixel = 0
    header.Parent = window
    mkLabel(header, "Splix Collector", UDim2.new(0, 16, 0, 0), UDim2.new(0, 200, 1, 0), COL.text, true)

    local closeBtn = Instance.new("TextButton")
    closeBtn.BackgroundTransparency = 1
    closeBtn.Position = UDim2.new(1, -34, 0, 8)
    closeBtn.Size = UDim2.new(0, 20, 0, 20)
    closeBtn.Text = "×"
    closeBtn.Font = Enum.Font.GothamBold
    closeBtn.TextSize = 18
    closeBtn.TextColor3 = COL.dim
    closeBtn.Parent = header
    closeBtn.MouseEnter:Connect(function() closeBtn.TextColor3 = COL.close end)
    closeBtn.MouseLeave:Connect(function() closeBtn.TextColor3 = COL.dim end)
    closeBtn.MouseButton1Click:Connect(shutdown)

    local sidebar = Instance.new("Frame")
    sidebar.Position = UDim2.new(0, 0, 0, 36)
    sidebar.Size = UDim2.new(0, 130, 1, -36)
    sidebar.BackgroundColor3 = COL.sidebar
    sidebar.BorderSizePixel = 0
    sidebar.Parent = window

    local sep = Instance.new("Frame")
    sep.Position = UDim2.new(0, 130, 0, 36)
    sep.Size = UDim2.new(0, 1, 1, -36)
    sep.BackgroundColor3 = COL.stroke
    sep.BorderSizePixel = 0
    sep.Parent = window

    local mainPage = Instance.new("Frame")
    mainPage.Position = UDim2.new(0, 131, 0, 36)
    mainPage.Size = UDim2.new(1, -131, 1, -36)
    mainPage.BackgroundTransparency = 1
    mainPage.Parent = window

    local settingsPage = Instance.new("Frame")
    settingsPage.Position = UDim2.new(0, 131, 0, 36)
    settingsPage.Size = UDim2.new(1, -131, 1, -36)
    settingsPage.BackgroundTransparency = 1
    settingsPage.Visible = false
    settingsPage.Parent = window

    local pages = { Main = mainPage, Settings = settingsPage }
    local pageBtns = {}

    local function showPage(name)
        for key, page in pairs(pages) do
            page.Visible = (key == name)
            local b = pageBtns[key]
            if b then
                b.BackgroundTransparency = (key == name) and 0 or 1
                b.TextColor3 = (key == name) and COL.accent or COL.dim
            end
        end
    end

    local function addPageButton(name, y)
        local b = Instance.new("TextButton")
        b.BackgroundColor3 = COL.card
        b.BackgroundTransparency = 1
        b.Position = UDim2.new(0, 10, 0, y)
        b.Size = UDim2.new(0, 110, 0, 32)
        b.Font = Enum.Font.GothamBold
        b.Text = name
        b.TextColor3 = COL.dim
        b.TextSize = 13
        b.AutoButtonColor = false
        b.Parent = sidebar
        mkCorner(b, 6)
        pageBtns[name] = b
        b.MouseButton1Click:Connect(function() showPage(name) end)
    end
    addPageButton("Main", 12)
    addPageButton("Settings", 50)

    -- Main page
    mkSection(mainPage, 12, "FARM")
    gui.setAutoFarm = createToggle(mainPage, 30, "Auto Farm", false, function(on)
        if on then
            if farmActive then stopFarm() end
            beginFarm(false)
        else
            if farmActive and not farmInfinite then stopFarm() end
        end
        refreshFarmToggles()
    end)
    gui.setInfinity = createToggle(mainPage, 64, "Infinity Farm", false, function(on)
        if on then
            if farmActive then stopFarm() end
            beginFarm(true)
        else
            if farmActive and farmInfinite then stopFarm() end
        end
        refreshFarmToggles()
    end)
    createButton(mainPage, 102, "Go Finish", goToFinish)

    mkSection(mainPage, 150, "SESSION")
    gui.time = mkLabel(mainPage, "time: 0s", UDim2.new(0, 18, 0, 168), UDim2.new(0, 150, 0, 20), COL.text, false)
    gui.goats = mkLabel(mainPage, "goats: -", UDim2.new(0, 170, 0, 168), UDim2.new(0, 150, 0, 20), COL.text, false)

    mkSection(mainPage, 198, "STATUS")
    gui.status = mkLabel(mainPage, currentStatus, UDim2.new(0, 18, 0, 216), UDim2.new(1, -36, 0, 70), COL.dim, false)
    gui.status.TextYAlignment = Enum.TextYAlignment.Top

    mkLabel(mainPage, string.format("gate %.1fs  |  speed cap %d", CONFIG.FinishGate, CONFIG.SpeedCap),
        UDim2.new(0, 18, 1, -34), UDim2.new(1, -36, 0, 20), COL.dim, false)

    -- Settings page
    mkSection(settingsPage, 12, "MOVEMENT")
    createSlider(settingsPage, 30, "Speed (max 68)", 5, CONFIG.SpeedCap, 1, CONFIG.MoveSpeed, function(v)
        CONFIG.MoveSpeed = v
    end)
    mkSection(settingsPage, 82, "FARM")
    createSlider(settingsPage, 100, "Collect Time", 0, 25, 1, CONFIG.CollectTime, function(v)
        CONFIG.CollectTime = v
    end)
    mkSection(settingsPage, 152, "RESTART")
    createSlider(settingsPage, 170, "Restart Delay", 0, 5, 0.1, CONFIG.RestartDelay, function(v)
        CONFIG.RestartDelay = v
    end)
    mkSection(settingsPage, 222, "SESSION")
    createButton(settingsPage, 240, "Unload", shutdown)

    showPage("Main")

    -- drag
    local dragging = false
    local dragStart, startPos
    header.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            dragStart = input.Position
            startPos = root.Position
            input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then
                    dragging = false
                end
            end)
        end
    end)
    UserInputService.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            local delta = input.Position - dragStart
            root.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
        end
    end)

    -- live labels
    task.spawn(function()
        while screen.Parent do
            task.wait(0.2)
            if gui.time then
                local st = player:GetAttribute("LogState")
                local el = getElapsed()
                gui.time.Text = string.format("state: %s  t: %.1fs", tostring(st), el or 0)
            end
            if gui.goats then
                gui.goats.Text = "goats: " .. getGoatAmount()
            end
            if gui.status and gui.status.Text ~= currentStatus then
                gui.status.Text = currentStatus
            end
        end
    end)
end

buildGui()

if getgenv then
    pcall(function()
        getgenv().SplixCollector = {
            startAuto = function() beginFarm(false) end,
            startInfinity = function() beginFarm(true) end,
            stop = stopFarm,
            goFinish = goToFinish,
            unload = shutdown,
            state = function()
                local r = getRoot()
                return {
                    mode = mode,
                    status = currentStatus,
                    farmActive = farmActive,
                    farmInfinite = farmInfinite,
                    speed = CONFIG.MoveSpeed,
                    collectTime = CONFIG.CollectTime,
                    gate = CONFIG.FinishGate,
                    runElapsed = getElapsed(),
                    logState = player:GetAttribute("LogState"),
                    goats = getGoatAmount(),
                    finishOpen = (function()
                        local fg = getFinishGui()
                        return fg and fg.Enabled or false
                    end)(),
                    pos = r and string.format("%.0f,%.0f,%.0f", r.Position.X, r.Position.Y, r.Position.Z) or "?",
                }
            end,
        }
    end)
end

print("[splix] collector loaded  speed=" .. CONFIG.MoveSpeed .. "  gate=" .. CONFIG.FinishGate .. "s  collect=" .. CONFIG.CollectTime .. "s")
