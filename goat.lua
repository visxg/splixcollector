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
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Knit = require(ReplicatedStorage:WaitForChild("Packages"):WaitForChild("Knit"))
local ObstacleService = Knit.GetService("ObstacleService")

local player = Players.LocalPlayer
local getconnections = getconnections
local firesignal = firesignal
local getgenv = getgenv

-- One live instance only: retire any previous SplixCollector before building.
pcall(function()
    local env = getgenv and getgenv()
    local prev = env and env.SplixCollector
    if type(prev) == "table" and type(prev.unload) == "function" then
        prev.unload()
    end
end)

local CONFIG = {
    MoveSpeed = 67,        -- studs/s. 68+ starts tripping the server speed check
    SpeedCap = 68,
    FinishGate = 25.6,     -- server elapsed at the moment we reach Finish
    ParkX = 884,           -- hover point just in front of Finish (front face 901.8)
    CrossX = 910,          -- touch point inside Finish
    StartX = -660,         -- point past Start (-686.6) that flips LogState -> Running
    TrackY = 161.4,
    TrackZ = 14.49,        -- midpoint of hitbox lanes z=2 and z=27 (two lanes in reach)
    CollectTime = 25,      -- route through goats until this elapsed (capped by parkBy)
    RestartDelay = 0.1,
    GoatReachX = 42,       -- safe client X window for ObstacleService:CollectGoat
    GoatReachZ = 20.0,     -- server lateral lane window (tested 20.5 ok, 21.1 false)
    GoatRetry = 0.08,      -- minimum seconds between failed remote calls per goat
    ParkMargin = 0.15,
}

-- Event Reward Atlas (Yule Log):
--   finish < 0:40 -> 200 (Mythic) | < 1:00 -> 120 (Gold)
--   finish < 1:30 -> 80 (Silver)  | slower -> 50 (Bronze)
--   each goat pickup adds +10 (cap 10 pickups), so sub-40s finish is the target.
local REWARD_TIERS = {
    { name = "Mythic", time = 40, reward = 200 },
    { name = "Gold", time = 60, reward = 120 },
    { name = "Silver", time = 90, reward = 80 },
    { name = "Bronze", time = math.huge, reward = 50 },
}
local GOAT_PICKUP_REWARD = 10
local GOAT_PICKUP_CAP = 10

local function rewardTierFor(elapsed)
    if type(elapsed) ~= "number" then return REWARD_TIERS[1] end
    for _, tier in ipairs(REWARD_TIERS) do
        if elapsed < tier.time then return tier end
    end
    return REWARD_TIERS[#REWARD_TIERS]
end

local function trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- 10 issued keys. Add, remove, or replace entries to revoke/issue keys.
local VALID_KEYS = {
    "splix-key-01-9f3a-256",
    "splix-key-02-4b7c-256",
    "splix-key-03-8d1e-256",
    "splix-key-04-2a6f-256",
    "splix-key-05-c59b-256",
    "splix-key-06-7e0d-256",
    "splix-key-07-1f8a-256",
    "splix-key-08-d34c-256",
    "splix-key-09-5a9e-256",
    "splix-key-10-b62f-256",
}
local KEY_FILE = "splix_collector_key.txt"

local function findKey(input)
    local k = trim(input)
    if k == "" then return nil end
    for _, valid in ipairs(VALID_KEYS) do
        if k == valid then return valid end
    end
    return nil
end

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
local currentStatus = "status idle"
local farmActive = false
local farmInfinite = false
local farmGeneration = 0
local finishRequested = false
local runStartedAt = nil
local gotoBusy = false
local moveGen = 0
local unlocked = false
local unlockedKey = nil
local activePage = "Main"
local gui = {}

local function setStatus(text)
    currentStatus = text
end

local function loadSavedKey()
    if getgenv then
        local ok, env = pcall(getgenv)
        if ok and type(env) == "table" then
            local k = findKey(env.SplixKey)
            if k then return k end
        end
    end
    if type(readfile) == "function" and type(isfile) == "function" then
        local ok, data = pcall(function()
            if isfile(KEY_FILE) then return readfile(KEY_FILE) end
        end)
        if ok and type(data) == "string" then
            local k = findKey(data)
            if k then return k end
        end
    end
    return nil
end

local function persistKey(key)
    if getgenv then
        pcall(function() getgenv().SplixKey = key end)
    end
    if type(writefile) == "function" then
        pcall(function() writefile(KEY_FILE, key) end)
    end
end

local function requireKey()
    if unlocked then return true end
    setStatus("status idle")
    if gui.applyLockState then gui.applyLockState(false) end
    return false
end

local function tryUnlock(input)
    local k = findKey(input)
    if k then
        unlocked = true
        unlockedKey = k
        persistKey(k)
        if gui.setKeyError then gui.setKeyError("") end
        if gui.applyLockState then gui.applyLockState(true) end
        if gui.setKeyStatus then gui.setKeyStatus("key valid") end
        setStatus("status idle")
        return true
    end
    if gui.setKeyError then gui.setKeyError("invalid key") end
    setStatus("status idle")
    return false
end

local function validateKey(input)
    return findKey(input) ~= nil
end

unlockedKey = loadSavedKey()
unlocked = unlockedKey ~= nil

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

local driveConn
driveConn = RunService.Heartbeat:Connect(function(dt)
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

local function dropGoal()
    drive.goal = nil
end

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
    local started = player:GetAttribute("LogStartedAt")
    if type(started) == "number" then
        return math.max(0, workspace:GetServerTimeNow() - started)
    end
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
-- Remote goat collection: ObstacleService:CollectGoat validates server-side
-- against the active goat, so the client never needs to touch the hitbox.
local function tryRemoteCollect(id, hitbox, root, collected, lastAttempt)
    if collected[id] then return false end
    local now = os.clock()
    local last = lastAttempt[id]
    if last and now - last < CONFIG.GoatRetry then return false end
    local p = hitbox.Position
    local r = root.Position
    if math.abs(p.X - r.X) > CONFIG.GoatReachX then return false end
    if math.abs(p.Z - r.Z) > CONFIG.GoatReachZ then return false end
    lastAttempt[id] = now
    local ok, res = pcall(function()
        return ObstacleService:CollectGoat(id)
    end)
    if ok and res == true then
        collected[id] = true
        return true
    end
    return false
end

-- Pick the Z lane to fly on. One position can reach two adjacent lanes
-- (hitbox Z spacing 25, lateral window 20), so cluster nearby goats and aim
-- at the midpoint when a pair lines up.
local function chooseRouteZ(root, collected, speedMap)
    local rx = CONFIG.GoatReachX
    local rz = CONFIG.GoatReachZ
    local cands = {}
    local rpos = root.Position
    for _, t in ipairs(scanTargets()) do
        local id = tonumber(t.obstacle.Name)
        if id and not collected[id] then
            local p = t.hitbox.Position
            local dx = p.X - rpos.X
            local dz = p.Z - rpos.Z
            if dx >= -rx then
                local v = speedMap[id] or 25
                local tPass = (dx + rx) / (CONFIG.MoveSpeed + v)
                local need = math.max(0, math.abs(dz) - rz)
                local tLat = need / CONFIG.MoveSpeed
                table.insert(cands, {
                    z = p.Z,
                    dx = dx,
                    id = id,
                    tPass = tPass,
                    slack = tPass - tLat,
                })
            end
        end
    end
    if #cands == 0 then return CONFIG.TrackZ end
    -- most urgent feasible goat: smallest time-to-pass minus lateral alignment time
    local urg, fallback
    for _, c in ipairs(cands) do
        if c.slack >= -0.15 then
            if not urg or c.slack < urg.slack or (c.slack == urg.slack and c.tPass < urg.tPass) then
                urg = c
            end
        end
        if not fallback or c.tPass < fallback.tPass then
            fallback = c
        end
    end
    urg = urg or fallback
    local cluster = {}
    for _, c in ipairs(cands) do
        if math.abs(c.tPass - urg.tPass) <= 0.5 then
            table.insert(cluster, c)
        end
    end
    local options = { urg.z }
    for _, c in ipairs(cluster) do
        if c.z ~= urg.z and math.abs(c.z - urg.z) <= rz * 2 then
            table.insert(options, (c.z + urg.z) * 0.5)
        end
    end
    local bestZ, bestScore, bestDist = urg.z, -1, math.huge
    for _, zc in ipairs(options) do
        if math.abs(zc - urg.z) <= rz then
            local score = 0
            for _, c in ipairs(cluster) do
                if math.abs(c.z - zc) <= rz then
                    score = score + 1
                end
            end
            local d = math.abs(zc - urg.z)
            if score > bestScore or (score == bestScore and d < bestDist) then
                bestZ, bestScore, bestDist = zc, score, d
            end
        end
    end
    return bestZ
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

    local collected = {}
    local lastAttempt = {}
    local speedMap = {}
    local nextSpeedRefresh = 0
    local collectedCount = 0

    -- collect phase: fly forward while steering across goat lanes; every remote
    -- CollectGoat call is made from inside the verified X/Z envelope
    while true do
        if gen ~= moveGen then stopDrive(); return "cancelled" end
        if finishRequested then break end
        if player:GetAttribute("LogState") ~= "Running" then stopDrive(); return "reset" end
        local root = getRoot()
        if not root then stopDrive(); return "nochar" end
        local elapsed = getElapsed() or 0
        if elapsed >= collectUntil then break end

        if os.clock() >= nextSpeedRefresh then
            nextSpeedRefresh = os.clock() + 0.5
            local ok, entries = pcall(function() return ObstacleService:GetObstacles() end)
            if ok and type(entries) == "table" then
                for _, e in ipairs(entries) do
                    if e.Id and e.Speed then speedMap[e.Id] = e.Speed end
                end
            end
        end

        for _, t in ipairs(scanTargets()) do
            local id = tonumber(t.obstacle.Name)
            if id and not collected[id] then
                if tryRemoteCollect(id, t.hitbox, root, collected, lastAttempt) then
                    collectedCount = collectedCount + 1
                    print(string.format("[splix] goat %s +%d  t=%.2f", tostring(id), collectedCount, elapsed))
                end
            end
        end

        local routeZ = chooseRouteZ(root, collected, speedMap)
        drive.speed = speed
        -- near lookahead keeps lateral authority high when switching lanes;
        -- aiming at the distant park point makes Z correction crawl
        local gx = math.min(CONFIG.ParkX, root.Position.X + 30)
        drive.goal = Vector3.new(gx, CONFIG.TrackY, routeZ)
        task.wait(0.02)
    end

    -- head to the park spot
    if gen ~= moveGen then stopDrive(); return "cancelled" end
    if player:GetAttribute("LogState") ~= "Running" then stopDrive(); return "reset" end
    setStatus("farm starts")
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
        task.wait(0.02)
    end

    -- cross Finish
    setStatus("farm starts")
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
        setStatus("farm idle")
        return "nostart"
    end

    local res = finishRun(gen, opts)
    if res ~= "finished" then
        return res
    end

    if opts.restart then
        setStatus("farm idle")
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
end

local function stopFarm()
    local wasActive = farmActive
    farmActive = false
    farmInfinite = false
    finishRequested = false
    farmGeneration = farmGeneration + 1
    newMove()
    if wasActive then
        stopDrive()
        mode = "idle"
        setStatus("farm off")
        local _, hum = getRoot()
        if hum then hum.AutoRotate = true end
    end
    refreshFarmToggles()
end

local function farmLoop(gen)
    while farmActive and farmGeneration == gen do
        mode = "collect"
        setStatus("farm starts")
        local res = runOneCycle(gen, {
            collectUntil = CONFIG.CollectTime,
            restart = true,
        })
        finishRequested = false
        if not (farmActive and farmGeneration == gen) then break end
        if res == "cancelled" then break end
        if res ~= "finished" then
            setStatus("farm idle")
            task.wait(0.3)
        end
    end
end

local function beginFarm(infinite)
    if not requireKey() then return false end
    if farmActive and farmInfinite == infinite then return true end
    if farmActive then stopFarm() end
    farmActive = true
    farmInfinite = infinite
    farmGeneration = farmGeneration + 1
    local gen = newMove()
    local fgen = farmGeneration
    finishRequested = false
    mode = "collect"
    setStatus("farm starts")
    refreshFarmToggles()
    task.spawn(function()
        farmLoop(fgen)
    end)
    return true
end

local function goToFinish()
    if not requireKey() then return false end
    if farmActive then
        finishRequested = true
        setStatus("farm idle")
        return true
    end
    if gotoBusy then return false end
    gotoBusy = true
    task.spawn(function()
        local gen = newMove()
        local st = syncRunState()
        local ok = (st == "Running")
        if not ok and st == "Ready" then ok = startRun(gen) end
        if ok then
            mode = "finish"
            setStatus("farm starts")
            local res = finishRun(gen, { collectUntil = 0 })
            stopDrive()
            local root = getRoot()
            if root then holdAt(root.Position) end
            mode = "idle"
            setStatus("farm idle")
        else
            setStatus("status idle")
        end
        gotoBusy = false
    end)
    return true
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
    if driveConn then
        pcall(function() driveConn:Disconnect() end)
        driveConn = nil
    end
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

    -- Key validation page: hides the farm until a valid key is accepted.
    local lockPage = Instance.new("Frame")
    lockPage.Position = UDim2.new(0, 0, 0, 36)
    lockPage.Size = UDim2.new(1, 0, 1, -36)
    lockPage.BackgroundColor3 = COL.bg
    lockPage.BorderSizePixel = 0
    lockPage.Active = true
    lockPage.ZIndex = 10
    lockPage.Parent = window

    local lockTitle = mkLabel(lockPage, "Key Validation", UDim2.new(0, 0, 0, 46), UDim2.new(1, 0, 0, 26), COL.text, true, Enum.TextXAlignment.Center)
    lockTitle.TextSize = 20
    local lockSub = mkLabel(lockPage, "Enter a valid Splix key to unlock", UDim2.new(0, 0, 0, 74), UDim2.new(1, 0, 0, 20), COL.dim, false, Enum.TextXAlignment.Center)
    lockSub.TextSize = 13

    local keyBox = Instance.new("TextBox")
    keyBox.AnchorPoint = Vector2.new(0.5, 0)
    keyBox.Position = UDim2.new(0.5, 0, 0, 106)
    keyBox.Size = UDim2.new(0, 320, 0, 38)
    keyBox.BackgroundColor3 = COL.card
    keyBox.BorderSizePixel = 0
    keyBox.Font = Enum.Font.Gotham
    keyBox.PlaceholderText = "paste key"
    keyBox.PlaceholderColor3 = COL.dim
    keyBox.Text = ""
    keyBox.TextColor3 = COL.text
    keyBox.TextSize = 14
    keyBox.ClearTextOnFocus = false
    keyBox.Parent = lockPage
    mkCorner(keyBox, 8)
    mkStroke(keyBox, COL.stroke, 1)

    local unlockBtn = Instance.new("TextButton")
    unlockBtn.AnchorPoint = Vector2.new(0.5, 0)
    unlockBtn.Position = UDim2.new(0.5, 0, 0, 156)
    unlockBtn.Size = UDim2.new(0, 160, 0, 36)
    unlockBtn.BackgroundColor3 = COL.accent
    unlockBtn.BorderSizePixel = 0
    unlockBtn.Font = Enum.Font.GothamBold
    unlockBtn.Text = "Validate"
    unlockBtn.TextColor3 = Color3.fromRGB(12, 28, 18)
    unlockBtn.TextSize = 14
    unlockBtn.AutoButtonColor = false
    unlockBtn.Parent = lockPage
    mkCorner(unlockBtn, 8)

    local keyError = mkLabel(lockPage, "", UDim2.new(0, 0, 0, 200), UDim2.new(1, 0, 0, 20), COL.close, true, Enum.TextXAlignment.Center)
    keyError.TextSize = 13

    local function attemptUnlock()
        tryUnlock(keyBox.Text)
        if unlocked then keyBox.Text = "" end
    end
    unlockBtn.MouseButton1Click:Connect(attemptUnlock)
    keyBox.FocusLost:Connect(function(enterPressed)
        if enterPressed then attemptUnlock() end
    end)
    keyBox:GetPropertyChangedSignal("Text"):Connect(function()
        if keyError.Text ~= "" then keyError.Text = "" end
    end)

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
        activePage = name
        for key, page in pairs(pages) do
            page.Visible = unlocked and (key == name)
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

    gui.applyLockState = function(isUnlocked)
        lockPage.Visible = not isUnlocked
        sidebar.Visible = isUnlocked
        sep.Visible = isUnlocked
        if isUnlocked then
            showPage(activePage)
        else
            mainPage.Visible = false
            settingsPage.Visible = false
        end
    end
    gui.setKeyError = function(text)
        keyError.Text = text or ""
    end
    gui.setKeyStatus = function(text)
        if gui.keyStatus then gui.keyStatus.Text = text or "" end
    end

    -- Main page
    mkSection(mainPage, 12, "FARM")
    gui.setAutoFarm = createToggle(mainPage, 30, "Auto Farm", false, function(on)
        if not unlocked then
            if gui.setAutoFarm then gui.setAutoFarm(false) end
            requireKey()
            refreshFarmToggles()
            return
        end
        if on then
            if farmActive then stopFarm() end
            beginFarm(false)
        else
            if farmActive and not farmInfinite then stopFarm() end
        end
        refreshFarmToggles()
    end)
    createButton(mainPage, 64, "Go Finish", goToFinish)

    mkSection(mainPage, 116, "STATUS")
    gui.status = mkLabel(mainPage, currentStatus, UDim2.new(0, 18, 0, 134), UDim2.new(1, -36, 0, 40), COL.dim, false)
    gui.status.TextYAlignment = Enum.TextYAlignment.Top

    -- Settings page
    mkSection(settingsPage, 12, "MOVEMENT")
    createSlider(settingsPage, 30, "Speed (max 68)", 5, CONFIG.SpeedCap, 1, CONFIG.MoveSpeed, function(v)
        CONFIG.MoveSpeed = v
    end)
    mkSection(settingsPage, 82, "RESTART")
    createSlider(settingsPage, 100, "Restart Delay", 0, 5, 0.1, CONFIG.RestartDelay, function(v)
        CONFIG.RestartDelay = v
    end)
    mkSection(settingsPage, 152, "KEY")
    gui.keyStatus = mkLabel(settingsPage, unlocked and "key valid" or "locked", UDim2.new(0, 18, 0, 170), UDim2.new(1, -36, 0, 20), unlocked and COL.accent or COL.dim, false)
    mkSection(settingsPage, 200, "SESSION")
    createButton(settingsPage, 218, "Unload", shutdown)

    showPage("Main")
    gui.applyLockState(unlocked)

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
            unlock = tryUnlock,
            validateKey = validateKey,
            isUnlocked = function() return unlocked end,
            startAuto = function()
                if not requireKey() then return false end
                return beginFarm(false)
            end,
            startInfinity = function()
                if not requireKey() then return false end
                return beginFarm(true)
            end,
            stop = stopFarm,
            goFinish = goToFinish,
            unload = shutdown,
            state = function()
                local r = getRoot()
                local el = getElapsed()
                local tier = rewardTierFor(el)
                return {
                    unlocked = unlocked,
                    keyRequired = not unlocked,
                    keyPool = #VALID_KEYS,
                    mode = mode,
                    status = currentStatus,
                    farmActive = farmActive,
                    farmInfinite = farmInfinite,
                    speed = CONFIG.MoveSpeed,
                    collectTime = CONFIG.CollectTime,
                    gate = CONFIG.FinishGate,
                    runElapsed = el,
                    logState = player:GetAttribute("LogState"),
                    logReward = player:GetAttribute("LogReward"),
                    logTier = player:GetAttribute("LogTier"),
                    rewardTier = tier.name,
                    rewardBase = tier.reward,
                    goatPickupReward = GOAT_PICKUP_REWARD,
                    goatPickupCap = GOAT_PICKUP_CAP,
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

print("[splix] collector loaded  speed=" .. CONFIG.MoveSpeed .. "  gate=" .. CONFIG.FinishGate .. "s  collect=" .. CONFIG.CollectTime .. "s  keys=" .. #VALID_KEYS .. "  state=" .. (unlocked and "unlocked" or "locked"))
