-- Splix Collector: Yule Log goat farm
-- goats:  workspace.Generated.Obstacles[*].Goat.Hitbox (flow along -X with the obstacles)
-- finish: workspace.Imporant.Finish -> Finish GUI -> PLAY AGAIN button

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")

local player = Players.LocalPlayer
local firetouchinterest = firetouchinterest
local getconnections = getconnections
local firesignal = firesignal
local getgenv = getgenv

local CONFIG = {
    FlySpeed = 63,
    FinishSpeed = 63,
    ReachDistance = 2.5,
    CollectDelay = 0.05,
    ScanInterval = 0.1,
    NoClip = true,
    RestartDelay = 0.1,
    FarmDuration = 60,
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

local mode = "idle" -- idle | collect | finish
local currentStatus = "farm stopped"
local flightGeneration = 0
local noClipStore = {}
local noClipOn = false
local farmActive = false
local farmInfinite = false
local farmGeneration = 0
local finishRequested = false
local sessionStart = os.clock()
local attempted = {}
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
    return imp:FindFirstChild("Finish") or imp:FindFirstChild("Start")
end

local function getGoatAmount()
    local pg = getPlayerGui()
    local y = pg and pg:FindFirstChild("YuleUI")
    local g = y and y:FindFirstChild("Goats")
    local a = g and g:FindFirstChild("Amount")
    return a and a.Text or "-"
end

local function enableNoClip()
    if not CONFIG.NoClip or noClipOn then return end
    noClipOn = true
    local ch = player.Character
    for _, d in ipairs(workspace:GetDescendants()) do
        if d:IsA("BasePart") and d.CanCollide and not (ch and d:IsDescendantOf(ch)) then
            noClipStore[d] = true
            d.CanCollide = false
        end
    end
end

local function disableNoClip()
    if not noClipOn then return end
    noClipOn = false
    for part in pairs(noClipStore) do
        if part and part.Parent then
            pcall(function() part.CanCollide = true end)
        end
    end
    table.clear(noClipStore)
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

local function nearestTarget(root)
    local now = os.clock()
    local best, bestDist
    for _, t in ipairs(scanTargets()) do
        local last = attempted[t.goat]
        if not last or now - last > 2 then
            local d = (t.hitbox.Position - root.Position).Magnitude
            if not best or d < bestDist then
                best, bestDist = t, d
            end
        end
    end
    return best, bestDist
end

local function hover(seconds)
    local generation = flightGeneration
    local root, hum = getRoot()
    if not root then
        task.wait(seconds)
        return
    end
    if hum then hum.AutoRotate = false end
    local hold = root.CFrame
    local tEnd = os.clock() + seconds
    local conn
    conn = RunService.Heartbeat:Connect(function()
        if generation ~= flightGeneration then return end
        local r = getRoot()
        if r ~= root then return end
        r.CFrame = hold
        r.AssemblyLinearVelocity = Vector3.zero
        r.AssemblyAngularVelocity = Vector3.zero
    end)
    while os.clock() < tEnd and generation == flightGeneration and getRoot() == root do
        task.wait(0.02)
    end
    conn:Disconnect()
end

local function flyToPart(part, speedKey, reachOverride)
    local speed = CONFIG[speedKey] or CONFIG.FlySpeed
    local reach = reachOverride or CONFIG.ReachDistance
    local generation = flightGeneration
    local root = getRoot()
    if not root then return "nochar" end
    enableNoClip()

    local done = false
    local result = "cancelled"
    local started = os.clock()
    local conn
    conn = RunService.Heartbeat:Connect(function(dt)
        if done then return end
        if generation ~= flightGeneration then
            result = "cancelled"
            done = true
            return
        end
        local r, hum = getRoot()
        if not r then
            result = "nochar"
            done = true
            return
        end
        if hum then hum.AutoRotate = false end
        if not part or not part.Parent then
            result = "gone"
            done = true
            return
        end
        local pos = r.Position
        local goal = part.Position
        local delta = goal - pos
        local dist = delta.Magnitude
        if dist <= reach then
            result = "reached"
            done = true
            return
        end
        local step = math.min(dist, speed * math.max(dt, 0.001))
        local nextPos = pos + (delta / dist) * step
        local flat = Vector3.new(goal.X - pos.X, 0, goal.Z - pos.Z)
        local cf
        if flat.Magnitude > 0.05 then
            cf = CFrame.lookAt(nextPos, nextPos + flat.Unit)
        else
            cf = CFrame.new(nextPos) * r.CFrame.Rotation
        end
        r.CFrame = cf
        r.AssemblyLinearVelocity = Vector3.zero
        r.AssemblyAngularVelocity = Vector3.zero
        if os.clock() - started > 30 then
            result = "timeout"
            done = true
        end
    end)
    while not done do
        task.wait()
    end
    conn:Disconnect()
    return result
end

local function touchCollect(target)
    local root = getRoot()
    local hb = target.hitbox
    if not root or not hb or not hb.Parent then return end

    if firetouchinterest then
        pcall(function()
            firetouchinterest(root, hb, 0)
        end)
        hover(CONFIG.CollectDelay)
        hb = target.hitbox
        if hb and hb.Parent then
            pcall(function()
                firetouchinterest(root, hb, 1)
            end)
        end
    end

    local started = os.clock()
    while os.clock() - started < 0.3 do
        if target.goat.Parent == nil then return end
        hover(0.03)
    end
    attempted[target.goat] = os.clock()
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
                    if pcall(function() c:Fire() end) then
                        fired = true
                    end
                end
            end
        end
    end
    if not fired and firesignal then
        fired = pcall(firesignal, btn.Activated)
    end
    return fired
end

local function flyToFinishAndRestart(shouldRestart)
    flightGeneration = flightGeneration + 1
    local generation = flightGeneration
    mode = "finish"
    task.wait() -- let the collect flight release the root
    local finish = getFinishPart()
    if not finish then
        mode = "idle"
        return false
    end
    setStatus("flying to finish")
    flyToPart(finish, "FinishSpeed", 1.5)
    if generation ~= flightGeneration then return false end

    local fg = getFinishGui()
    local started = os.clock()
    while os.clock() - started < 4 do
        if fg and fg.Enabled then break end
        if generation ~= flightGeneration then return false end
        hover(0.05)
    end
    if generation ~= flightGeneration then return false end
    if not (fg and fg.Enabled) then
        mode = "idle"
        setStatus("finish screen not reached")
        return false
    end

    if not shouldRestart() then
        mode = "idle"
        setStatus("at finish")
        return false
    end

    setStatus("restarting")
    task.wait(CONFIG.RestartDelay)
    if generation ~= flightGeneration or not shouldRestart() then
        mode = "idle"
        return false
    end

    disableNoClip() -- let the respawned character stand on the spawn
    local clicked = clickPlayAgain()
    if not clicked then
        task.wait(0.25)
        if generation == flightGeneration and shouldRestart() then
            clicked = clickPlayAgain()
        end
    end
    if not clicked then
        mode = "idle"
        setStatus("restart failed")
        return false
    end

    local deadline = os.clock() + 5
    while os.clock() < deadline do
        task.wait(0.1)
        if generation ~= flightGeneration then return false end
        if not (fg and fg.Enabled) and getRoot() then break end
    end
    task.wait(0.2)
    local r, hum = getRoot()
    if r then
        r.AssemblyLinearVelocity = Vector3.zero
        r.AssemblyAngularVelocity = Vector3.zero
    end
    if hum then hum.AutoRotate = false end
    mode = "collect"
    return true
end

local function collectStep()
    local root = getRoot()
    if not root then
        task.wait(0.1)
        return
    end
    local target, dist = nearestTarget(root)
    if not target then
        setStatus("scanning")
        hover(CONFIG.ScanInterval)
        return
    end
    setStatus(string.format("goat %s  (%.0f studs)", tostring(target.obstacle.Name), dist or 0))
    local result = flyToPart(target.hitbox, "FlySpeed")
    if result == "reached" then
        setStatus("collecting")
        touchCollect(target)
    end
end

local function farmLoop(generation)
    while farmActive and farmGeneration == generation do
        local fg = getFinishGui()
        if fg and fg.Enabled then
            disableNoClip()
            clickPlayAgain()
            task.wait(0.5)
        end
        local cycleStart = os.clock()
        mode = "collect"
        while farmActive and farmGeneration == generation and not finishRequested do
            if not farmInfinite and os.clock() - cycleStart >= CONFIG.FarmDuration then break end
            collectStep()
        end
        if not (farmActive and farmGeneration == generation) then break end
        finishRequested = false
        local restarted = flyToFinishAndRestart(function()
            return farmActive and farmGeneration == generation
        end)
        if restarted then
            sessionStart = os.clock()
        else
            if not (farmActive and farmGeneration == generation) then break end
            task.wait(0.25)
        end
    end
end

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
        flightGeneration = flightGeneration + 1
        mode = "idle"
        setStatus("farm stopped")
        local _, hum = getRoot()
        if hum then hum.AutoRotate = true end
    end
    refreshFarmToggles()
end

local function beginFarm(infinite)
    if farmActive and farmInfinite == infinite then return end
    if farmActive then stopFarm() end
    farmActive = true
    farmInfinite = infinite
    farmGeneration = farmGeneration + 1
    local generation = farmGeneration
    finishRequested = false
    sessionStart = os.clock()
    mode = "collect"
    setStatus(infinite and "infinity farm" or "auto farm")
    refreshFarmToggles()
    task.spawn(function()
        farmLoop(generation)
    end)
end

local function goToFinish()
    if farmActive then
        finishRequested = true
        flightGeneration = flightGeneration + 1 -- cut the current collect flight short
        setStatus("finish requested")
        return
    end
    if mode == "finish" then return end
    task.spawn(function()
        flyToFinishAndRestart(function()
            return false
        end)
    end)
end

player.CharacterAdded:Connect(function()
    disableNoClip()
end)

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
        if step < 1 then return string.format("%.1f", v) end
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
    disableNoClip()
    flightGeneration = flightGeneration + 1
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

    -- Settings page
    mkSection(settingsPage, 12, "MOVEMENT")
    createSlider(settingsPage, 30, "Speed", 5, 120, 1, CONFIG.FlySpeed, function(v)
        CONFIG.FlySpeed = v
        CONFIG.FinishSpeed = v
    end)
    mkSection(settingsPage, 82, "FARM")
    createSlider(settingsPage, 100, "Collect Time", 10, 300, 1, CONFIG.FarmDuration, function(v)
        CONFIG.FarmDuration = v
    end)
    mkSection(settingsPage, 152, "RESTART")
    createSlider(settingsPage, 170, "Restart Delay", 0, 15, 0.1, CONFIG.RestartDelay, function(v)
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
                gui.time.Text = "time: " .. math.floor(os.clock() - sessionStart) .. "s"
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
                    speed = CONFIG.FlySpeed,
                    duration = CONFIG.FarmDuration,
                    restartDelay = CONFIG.RestartDelay,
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

print("[splix] collector loaded  speed=" .. CONFIG.FlySpeed .. "  duration=" .. CONFIG.FarmDuration .. "s")
