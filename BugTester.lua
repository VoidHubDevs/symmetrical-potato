-- Map Intelligence QA Scanner (A2 High-Precision, B3 Mixed Modern Dev Style)
-- LocalScript: Place in StarterPlayerScripts
-- WARNING: Client-only. Designed for testers. Heavy scans may be slower on very old devices.

-- ========== SERVICES ==========
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = workspace

local player = Players.LocalPlayer

-- ========== CONFIG (A2 High Precision tuned) ==========
local BATCH_YIELD_TIME = 0.01         -- small yield between batches
local PART_BATCH_SIZE = 120          -- smaller batch for precision
local SAMPLE_GRID_SPACING = 4        -- smaller spacing = more samples for holes
local SAMPLE_HEIGHT = 60             -- higher raycast sample height
local FLOAT_THRESHOLD = 0.8
local OVERLAP_THRESHOLD = 0.6
local MIN_PROP_SIZE = 0.0005
local DUPLICATE_COOLDOWN = 12
local MAX_MARKERS = 300
local TELEPORT_BACK_TIME = 4

-- Known moving keywords (same as before)
local KNOWN_MOVING_KEYWORDS = {
	"vehicle","car","boat","cart","platform","moving","conveyor","elevator","lift","door","hinge","wheel","seat","sled"
}

-- ========== STATE ==========
local Scanner = {
	isScanning = false,
	mapKey = nil,
	resultsByMap = {},
	recentKeys = {},
	markerCount = 0,
	espOn = true
}

-- ========== UTILITIES ==========
local function now() return tick() end

local function lower(s) return (type(s)=="string") and s:lower() or "" end

local function isLikelyMovingModel(model)
	if not model then return false end
	local name = lower(model.Name or "")
	for _, kw in ipairs(KNOWN_MOVING_KEYWORDS) do
		if string.find(name, kw, 1, true) then return true end
	end
	for _,desc in ipairs(model:GetDescendants()) do
		local cn = desc.ClassName
		if cn == "HingeConstraint" or cn == "Motor6D" or cn == "BodyVelocity" or cn == "VehicleSeat" or cn:match("Motor") then
			return true
		end
	end
	return false
end

local function partVolumeSize(part)
	local s = part.Size
	return math.abs(s.X * s.Y * s.Z)
end

local function makeBugKey(btype, pos)
	local p = pos or Vector3.new(0,0,0)
	local rx = math.floor(p.X*10 + 0.5)
	local ry = math.floor(p.Y*10 + 0.5)
	local rz = math.floor(p.Z*10 + 0.5)
	return btype .. "|" .. rx .. "|" .. ry .. "|" .. rz
end

-- safe raycast util
local RayParams = RaycastParams.new()
RayParams.FilterType = Enum.RaycastFilterType.Blacklist
RayParams.IgnoreWater = true

local function raycastDown(origin, maxDistance, blacklist)
	RayParams.FilterDescendantsInstances = blacklist or {}
	local res = Workspace:Raycast(origin, Vector3.new(0, -1, 0) * maxDistance, RayParams)
	return res
end

-- AABB helper (approx)
local function bboxForPart(part)
	local cf = part.CFrame
	local s = part.Size * 0.5
	local axes = {cf.RightVector * s.X, cf.UpVector * s.Y, cf.LookVector * s.Z}
	local extents = Vector3.new(math.abs(axes[1].X) + math.abs(axes[2].X) + math.abs(axes[3].X),
								math.abs(axes[1].Y) + math.abs(axes[2].Y) + math.abs(axes[3].Y),
								math.abs(axes[1].Z) + math.abs(axes[2].Z) + math.abs(axes[3].Z))
	return cf.Position, extents
end

local function aabbOverlap(centerA, extA, centerB, extB)
	return math.abs(centerA.X - centerB.X) <= (extA.X + extB.X) * OVERLAP_THRESHOLD and
		   math.abs(centerA.Y - centerB.Y) <= (extA.Y + extB.Y) * OVERLAP_THRESHOLD and
		   math.abs(centerA.Z - centerB.Z) <= (extA.Z + extB.Z) * OVERLAP_THRESHOLD
end

-- ========== GUI BUILD (B3 Mixed Modern Dev Style) ==========
local playerGui = player:WaitForChild("PlayerGui")

local gui = Instance.new("ScreenGui")
gui.Name = "MapIQ_GUI_Final"
gui.ResetOnSpawn = false
gui.Parent = playerGui
gui.IgnoreGuiInset = true

-- Toggle floating button
local toggleBtn = Instance.new("TextButton")
toggleBtn.Name = "ToggleBtn"
toggleBtn.Size = UDim2.new(0, 76, 0, 76)
toggleBtn.Position = UDim2.new(1, -92, 0, 18)
toggleBtn.AnchorPoint = Vector2.new(0,0)
toggleBtn.BackgroundColor3 = Color3.fromRGB(28,28,28)
toggleBtn.Text = "MAP\nQA"
toggleBtn.Font = Enum.Font.GothamBold
toggleBtn.TextSize = 18
toggleBtn.TextColor3 = Color3.new(1,1,1)
toggleBtn.Parent = gui
Instance.new("UICorner", toggleBtn).CornerRadius = UDim.new(1,0)

-- Small ESP toggle (inside panel)
-- Loading console modal (console-style)
local Loading = Instance.new("Frame")
Loading.Name = "LoadingModal"
Loading.Size = UDim2.new(0.88, 0, 0.58, 0)
Loading.Position = UDim2.new(0.06, 0, 0.18, 0)
Loading.AnchorPoint = Vector2.new(0,0)
Loading.BackgroundColor3 = Color3.fromRGB(12,12,12)
Loading.BorderSizePixel = 0
Loading.Visible = false
Loading.Parent = gui
Instance.new("UICorner", Loading).CornerRadius = UDim.new(0,12)

local loadTitle = Instance.new("TextLabel", Loading)
loadTitle.Size = UDim2.new(1, -24, 0, 40)
loadTitle.Position = UDim2.new(0, 12, 0, 8)
loadTitle.BackgroundTransparency = 1
loadTitle.Text = "Map Intelligence Scanner - Console"
loadTitle.Font = Enum.Font.GothamBold
loadTitle.TextSize = 18
loadTitle.TextColor3 = Color3.new(1,1,1)
loadTitle.TextXAlignment = Enum.TextXAlignment.Left

local console = Instance.new("TextLabel", Loading)
console.Size = UDim2.new(1, -24, 0.7, -70)
console.Position = UDim2.new(0, 12, 0, 56)
console.BackgroundTransparency = 1
console.TextWrapped = true
console.TextYAlignment = Enum.TextYAlignment.Top
console.Font = Enum.Font.Gotham
console.TextSize = 14
console.TextColor3 = Color3.fromRGB(190,190,190)
console.Text = ""
console.TextXAlignment = Enum.TextXAlignment.Left

local progressBack = Instance.new("Frame", Loading)
progressBack.Size = UDim2.new(1, -24, 0, 18)
progressBack.Position = UDim2.new(0, 12, 1, -48)
progressBack.BackgroundColor3 = Color3.fromRGB(36,36,36)
progressBack.BorderSizePixel = 0
Instance.new("UICorner", progressBack).CornerRadius = UDim.new(0,8)
local progressFront = Instance.new("Frame", progressBack)
progressFront.Size = UDim2.new(0, 0, 1, 0)
progressFront.Position = UDim2.new(0,0,0,0)
progressFront.BackgroundColor3 = Color3.fromRGB(58,140,255)
Instance.new("UICorner", progressFront).CornerRadius = UDim.new(0,8)

local progressLabel = Instance.new("TextLabel", Loading)
progressLabel.Position = UDim2.new(0, 12, 1, -72)
progressLabel.Size = UDim2.new(1, -24, 0, 20)
progressLabel.BackgroundTransparency = 1
progressLabel.TextColor3 = Color3.fromRGB(180,180,180)
progressLabel.Font = Enum.Font.Gotham
progressLabel.TextSize = 14
progressLabel.TextXAlignment = Enum.TextXAlignment.Left
progressLabel.Text = "Progress: 0%"

local closeLoadBtn = Instance.new("TextButton", Loading)
closeLoadBtn.Size = UDim2.new(0, 88, 0, 36)
closeLoadBtn.Position = UDim2.new(1, -100, 0, 8)
closeLoadBtn.Text = "Cancel"
closeLoadBtn.Font = Enum.Font.Gotham
closeLoadBtn.TextSize = 14
closeLoadBtn.BackgroundColor3 = Color3.fromRGB(40,40,40)
closeLoadBtn.TextColor3 = Color3.new(1,1,1)
Instance.new("UICorner", closeLoadBtn).CornerRadius = UDim.new(0,8)

-- Main Panel (mixed modern dev style)
local Panel = Instance.new("Frame")
Panel.Name = "Panel"
Panel.Size = UDim2.new(0.88, 0, 0.64, 0)
Panel.Position = UDim2.new(0.06, 0, 0.16, 0)
Panel.BackgroundColor3 = Color3.fromRGB(18,18,18)
Panel.BorderSizePixel = 0
Panel.Visible = false
Panel.Parent = gui
Instance.new("UICorner", Panel).CornerRadius = UDim.new(0,12)

local header = Instance.new("TextLabel", Panel)
header.Size = UDim2.new(1, -24, 0, 44)
header.Position = UDim2.new(0, 12, 0, 8)
header.BackgroundTransparency = 1
header.Text = "Map QA - Mixed Dev Style"
header.Font = Enum.Font.GothamBold
header.TextSize = 18
header.TextColor3 = Color3.new(1,1,1)
header.TextXAlignment = Enum.TextXAlignment.Left

local subheader = Instance.new("TextLabel", Panel)
subheader.Size = UDim2.new(1, -24, 0, 16)
subheader.Position = UDim2.new(0, 12, 0, 54)
subheader.BackgroundTransparency = 1
subheader.Text = "Map: -    Scanned: -"
subheader.Font = Enum.Font.Gotham
subheader.TextSize = 12
subheader.TextColor3 = Color3.fromRGB(170,170,170)
subheader.TextXAlignment = Enum.TextXAlignment.Left

local resCountLabel = Instance.new("TextLabel", Panel)
resCountLabel.Size = UDim2.new(1, -24, 0, 16)
resCountLabel.Position = UDim2.new(0, 12, 0, 72)
resCountLabel.BackgroundTransparency = 1
resCountLabel.Text = "Bugs: 0"
resCountLabel.Font = Enum.Font.Gotham
resCountLabel.TextSize = 12
resCountLabel.TextColor3 = Color3.fromRGB(170,170,170)
resCountLabel.TextXAlignment = Enum.TextXAlignment.Left

-- detail area
local detailBox = Instance.new("Frame", Panel)
detailBox.Size = UDim2.new(1, -24, 0.6, -60)
detailBox.Position = UDim2.new(0, 12, 0, 92)
detailBox.BackgroundTransparency = 1

local bugTitle = Instance.new("TextLabel", detailBox)
bugTitle.Size = UDim2.new(1, 0, 0, 44)
bugTitle.Position = UDim2.new(0,0,0,0)
bugTitle.BackgroundTransparency = 1
bugTitle.Font = Enum.Font.GothamBold
bugTitle.TextSize = 16
bugTitle.TextColor3 = Color3.new(1,1,1)
bugTitle.Text = "No bugs recorded yet"

local bugTime = Instance.new("TextLabel", detailBox)
bugTime.Size = UDim2.new(1, 0, 0, 18)
bugTime.Position = UDim2.new(0, 0, 0, 46)
bugTime.BackgroundTransparency = 1
bugTime.Font = Enum.Font.Gotham
bugTime.TextSize = 12
bugTime.TextColor3 = Color3.fromRGB(180,180,180)
bugTime.Text = ""

local bugPos = Instance.new("TextLabel", detailBox)
bugPos.Size = UDim2.new(1, 0, 0, 18)
bugPos.Position = UDim2.new(0,0,0,66)
bugPos.BackgroundTransparency = 1
bugPos.Font = Enum.Font.Gotham
bugPos.TextSize = 12
bugPos.TextColor3 = Color3.fromRGB(180,180,180)
bugPos.Text = ""

local bugDesc = Instance.new("TextLabel", detailBox)
bugDesc.Size = UDim2.new(1, 0, 1, -110)
bugDesc.Position = UDim2.new(0,0,0,90)
bugDesc.BackgroundTransparency = 1
bugDesc.Font = Enum.Font.Gotham
bugDesc.TextSize = 14
bugDesc.TextColor3 = Color3.fromRGB(220,220,220)
bugDesc.TextWrapped = true
bugDesc.Text = ""

-- Buttons
local btnRow = Instance.new("Frame", Panel)
btnRow.Size = UDim2.new(1, -24, 0, 64)
btnRow.Position = UDim2.new(0, 12, 1, -88)
btnRow.BackgroundTransparency = 1

local function mkbtn(txt)
	local b = Instance.new("TextButton")
	b.Size = UDim2.new(0.22, 0, 1, 0)
	b.BackgroundColor3 = Color3.fromRGB(44,44,44)
	b.Font = Enum.Font.GothamSemibold
	b.TextSize = 14
	b.TextColor3 = Color3.new(1,1,1)
	b.Text = txt
	Instance.new("UICorner", b).CornerRadius = UDim.new(0,8)
	return b
end

local teleportBtn = mkbtn("Teleport")
teleportBtn.Parent = btnRow
teleportBtn.Position = UDim2.new(0, 0, 0, 0)

local screenshotBtn = mkbtn("Screenshot")
screenshotBtn.Parent = btnRow
screenshotBtn.Position = UDim2.new(0.24, 0, 0, 0)

local reportBtn = mkbtn("Report ✓")
reportBtn.Parent = btnRow
reportBtn.Position = UDim2.new(0.48, 0, 0, 0)

local prevBtn = mkbtn("◀ Prev")
prevBtn.Parent = btnRow
prevBtn.Position = UDim2.new(0.72, 0, 0, 0)

local nextBtn = mkbtn("Next ▶")
nextBtn.Parent = btnRow
nextBtn.Position = UDim2.new(0.96, -btnRow.AbsoluteSize.X*0.22, 0, 0) -- fallback, reposition below

-- small controls: esp toggle, rescan
local espToggle = Instance.new("TextButton", Panel)
espToggle.Size = UDim2.new(0, 120, 0, 36)
espToggle.Position = UDim2.new(0.02, 0, 1, -44)
espToggle.BackgroundColor3 = Color3.fromRGB(44,44,44)
espToggle.Font = Enum.Font.Gotham
espToggle.TextSize = 14
espToggle.TextColor3 = Color3.new(1,1,1)
espToggle.Text = "ESP: ON"
Instance.new("UICorner", espToggle).CornerRadius = UDim.new(0,8)

local rescanBtn = Instance.new("TextButton", Panel)
rescanBtn.Size = UDim2.new(0, 120, 0, 36)
rescanBtn.Position = UDim2.new(0.2, 0, 1, -44)
rescanBtn.BackgroundColor3 = Color3.fromRGB(44,44,44)
rescanBtn.Font = Enum.Font.Gotham
rescanBtn.TextSize = 14
rescanBtn.TextColor3 = Color3.new(1,1,1)
rescanBtn.Text = "Rescan"
Instance.new("UICorner", rescanBtn).CornerRadius = UDim.new(0,8)

-- ========== MARKER & ESP MANAGEMENT ==========
local function createWorldMarker(position, title, reported)
	if Scanner.markerCount >= MAX_MARKERS then return nil end
	Scanner.markerCount = Scanner.markerCount + 1

	local p = Instance.new("Part")
	p.Size = Vector3.new(2,2,2)
	p.CFrame = CFrame.new(position)
	p.Anchored = true
	p.CanCollide = false
	p.Transparency = 1
	p.Name = "IQ_Marker"
	p.Parent = Workspace

	local bb = Instance.new("BillboardGui", p)
	bb.Size = UDim2.new(0,220,0,48)
	bb.AlwaysOnTop = true
	bb.StudsOffset = Vector3.new(0,2.3,0)

	local lbl = Instance.new("TextLabel", bb)
	lbl.Size = UDim2.new(1,0,1,0)
	lbl.BackgroundTransparency = 0.12
	lbl.BackgroundColor3 = reported and Color3.fromRGB(30,80,30) or Color3.fromRGB(40,40,40)
	lbl.TextColor3 = Color3.new(1,1,1)
	lbl.Font = Enum.Font.GothamBold
	lbl.TextSize = 14
	lbl.TextWrapped = true
	lbl.Text = title
	Instance.new("UICorner", lbl).CornerRadius = UDim.new(0,8)

	return p
end

-- ESP highlight using SelectionBox (safe & client)
local function createSelectionBox(part)
	if not part or not part.Parent then return nil end
	local sel = Instance.new("SelectionBox")
	sel.Adornee = part
	sel.LineThickness = 0.02
	sel.SurfaceTransparency = 0.8
	sel.Color3 = Color3.fromRGB(58,140,255)
	sel.Name = "IQSelection"
	sel.Parent = playerGui
	return sel
end

local function removeSelectionBox(sel)
	if sel and sel.Parent then
		pcall(function() sel:Destroy() end)
	end
end

-- ========== SCAN PIPELINE (High precision) ==========
local function gatherParts(root)
	local parts = {}
	for _,obj in ipairs(root:GetDescendants()) do
		if obj:IsA("BasePart") and not obj:IsA("Terrain") and obj.Parent ~= nil then
			table.insert(parts, obj)
		end
	end
	return parts
end

local function detectMapRoot()
	-- prefer "Map" or largest model by descendant count
	local found = Workspace:FindFirstChild("Map") or Workspace:FindFirstChild("map")
	if found then return found end
	local best, bestCount = nil, 0
	for _,child in ipairs(Workspace:GetChildren()) do
		if child:IsA("Model") and #child:GetDescendants() > bestCount then
			best = child; bestCount = #child:GetDescendants()
		end
	end
	return best or Workspace
end

local function step_scanCategorize(root, progressCallback)
	local parts = gatherParts(root)
	local total = #parts
	progressCallback("Scanning parts and building categories...", 0)
	local categorized = { props = {}, structures = {}, moving = {}, unknown = {} }
	for i=1, total, PART_BATCH_SIZE do
		local upper = math.min(i+PART_BATCH_SIZE-1, total)
		for j=i,upper do
			local p = parts[j]
			if not p then break end
			if partVolumeSize(p) < MIN_PROP_SIZE then
				table.insert(categorized.unknown, p)
			else
				local parentModel = p:FindFirstAncestorOfClass("Model")
				if parentModel and #parentModel:GetDescendants() > 12 and not isLikelyMovingModel(parentModel) then
					table.insert(categorized.structures, p)
				elseif parentModel and isLikelyMovingModel(parentModel) then
					table.insert(categorized.moving, p)
				else
					table.insert(categorized.props, p)
				end
			end
		end
		progressCallback(("Categorized %d/%d parts..."):format(upper, total), 8 + math.floor(12*(upper/total)))
		task.wait(BATCH_YIELD_TIME)
	end
	progressCallback("Categorization complete.", 20)
	return categorized
end

local function step_checkFloating(partsList, progressCallback)
	local results = {}
	local total = #partsList
	progressCallback("Checking floating objects (precision raycasts)...", 20)
	for i=1, total, PART_BATCH_SIZE do
		local upper = math.min(i+PART_BATCH_SIZE-1, total)
		for j=i,upper do
			local p = partsList[j]
			if not p.Parent then continue end
			local parentModel = p:FindFirstAncestorOfClass("Model")
			local likelyMoving = parentModel and isLikelyMovingModel(parentModel)
			if p.Anchored == false and likelyMoving then
				-- allowed
			else
				-- origin above part, raycast down
				local origin = p.Position + Vector3.new(0, SAMPLE_HEIGHT/2 + math.max(p.Size.Y,1), 0)
				local hit = raycastDown(origin, SAMPLE_HEIGHT + p.Size.Y, {p})
				if not hit then
					table.insert(results, {type="Floating Part", part=p, position=p.Position, severity=2, note = "No ground within "..tostring(SAMPLE_HEIGHT).." studs below"})
				else
					local dist = origin.Y - hit.Position.Y
					if dist > (p.Size.Y/2 + FLOAT_THRESHOLD + 1) then
						table.insert(results, {type="Suspiciously High Part", part=p, position=p.Position, severity=1, note = ("Ground %.1f studs below"):format(dist)})
					end
				end
			end
		end
		progressCallback(("Floating check: %d/%d..."):format(upper, total), 30 + math.floor(18*(upper/total)))
		task.wait(BATCH_YIELD_TIME)
	end
	progressCallback("Floating check complete.", 38)
	return results
end

local function step_checkOverlaps(partsList, progressCallback)
	local results = {}
	progressCallback("Checking overlaps/clipping (AABB)...", 38)
	local bboxes = {}
	for idx, p in ipairs(partsList) do
		if not p.Parent then continue end
		local center, extents = bboxForPart(p)
		bboxes[#bboxes+1] = {part = p, center = center, extents = extents}
	end
	local total = #bboxes
	for i = 1, total do
		local a = bboxes[i]
		-- neighbor window to limit O(n^2)
		for j = i+1, math.min(total, i+300) do
			local b = bboxes[j]
			if a.part == b.part then continue end
			if not a.part.Parent or not b.part.Parent then continue end
			if a.part.Anchored == false and b.part.Anchored == false then continue end
			if aabbOverlap(a.center, a.extents, b.center, b.extents) then
				table.insert(results, {type="Clipping/Overlap", parts={a.part, b.part}, position=(a.center+b.center)/2, severity=2, note = ("Overlap: %s <> %s"):format(a.part.Name, b.part.Name)})
			end
		end
		if i % PART_BATCH_SIZE == 0 then
			progressCallback(("Overlap check: %d/%d..."):format(i, total), 56 + math.floor(10*(i/total)))
			task.wait(BATCH_YIELD_TIME)
		end
	end
	progressCallback("Overlap check complete.", 66)
	return results
end

local function step_checkAnchored(partsList, progressCallback)
	local results = {}
	progressCallback("Checking anchored/unanchored consistency...", 66)
	for i=1, #partsList, PART_BATCH_SIZE do
		local upper = math.min(i+PART_BATCH_SIZE-1, #partsList)
		for j=i,upper do
			local p = partsList[j]
			if not p.Parent then continue end
			if partVolumeSize(p) < MIN_PROP_SIZE then continue end
			local parentModel = p:FindFirstAncestorOfClass("Model")
			local likelyMoving = parentModel and isLikelyMovingModel(parentModel)
			if (not p.Anchored) and (not likelyMoving) then
				table.insert(results, {type="Unanchored Static Prop", part=p, position=p.Position, severity=2, note="Unanchored but looks static"})
			elseif p.Anchored and likelyMoving then
				table.insert(results, {type="Anchored Moving Part", part=p, position=p.Position, severity=1, note="Anchored part inside moving model"})
			end
		end
		progressCallback(("Anchored check: %d/%d..."):format(upper, #partsList), 68 + math.floor(8*(upper/#partsList)))
		task.wait(BATCH_YIELD_TIME)
	end
	progressCallback("Anchored consistency check complete.", 76)
	return results
end

local function step_checkHoles(root, progressCallback)
	local results = {}
	progressCallback("Grid sampling for large floor holes...", 76)

	local minX, maxX, minZ, maxZ = 1e9, -1e9, 1e9, -1e9
	for _,p in ipairs(root:GetDescendants()) do
		if p:IsA("BasePart") and p.Parent then
			local pos = p.Position
			minX = math.min(minX, pos.X); maxX = math.max(maxX, pos.X)
			minZ = math.min(minZ, pos.Z); maxZ = math.max(maxZ, pos.Z)
		end
	end
	if minX > maxX then
		progressCallback("No geometry for hole detection.", 80)
		return results
	end
	local xRange = maxX - minX; local zRange = maxZ - minZ
	local sampleX = math.max(1, math.floor(xRange / SAMPLE_GRID_SPACING))
	local sampleZ = math.max(1, math.floor(zRange / SAMPLE_GRID_SPACING))
	local total = (sampleX+1) * (sampleZ+1)
	local scanned = 0
	for ix = 0, sampleX do
		for iz = 0, sampleZ do
			local x = minX + (ix / math.max(1,sampleX)) * xRange
			local z = minZ + (iz / math.max(1,sampleZ)) * zRange
			local origin = Vector3.new(x, SAMPLE_HEIGHT, z)
			local hit = raycastDown(origin, SAMPLE_HEIGHT*2)
			if not hit then
				table.insert(results, {type="Large Floor Hole", position = Vector3.new(x, 0, z), severity=3, note="No ground at sample point"})
			end
			scanned = scanned + 1
			if scanned % 64 == 0 then
				progressCallback(("Hole sampling: %d/%d..."):format(scanned, total), 78 + math.floor(14*(scanned/total)))
				task.wait(BATCH_YIELD_TIME)
			end
		end
	end
	progressCallback("Hole detection complete.", 90)
	return results
end

local function step_checkCollision(partsList, progressCallback)
	local results = {}
	progressCallback("Checking CanCollide / invisible colliders...", 90)
	for i=1, #partsList, PART_BATCH_SIZE do
		local upper = math.min(i+PART_BATCH_SIZE-1, #partsList)
		for j=i,upper do
			local p = partsList[j]
			if not p.Parent then continue end
			if partVolumeSize(p) < MIN_PROP_SIZE then continue end
			if (p.Size.Magnitude > 4) and (not p.CanCollide) then
				table.insert(results, {type="Non-collidable large part", part=p, position=p.Position, severity=2, note="Large object with CanCollide=false"})
			end
			if p.Transparency >= 0.95 and p.CanCollide then
				table.insert(results, {type="Invisible Collider", part=p, position=p.Position, severity=3, note="Highly transparent but collidable"})
			end
		end
		progressCallback(("Collision check: %d/%d..."):format(upper, #partsList), 92 + math.floor(6*(upper/#partsList)))
		task.wait(BATCH_YIELD_TIME)
	end
	progressCallback("Collision check complete.", 96)
	return results
end

local function finalizeResults(rawResults)
	local final = {}
	for _,r in ipairs(rawResults) do
		local pos = r.position or (r.part and r.part.Position) or Vector3.new(0,0,0)
		local key = makeBugKey(r.type, pos)
		local recent = Scanner.recentKeys[key]
		if recent and now() - recent < DUPLICATE_COOLDOWN then
			-- skip
		else
			Scanner.recentKeys[key] = now()
			local item = {
				type = r.type,
				position = pos,
				severity = r.severity or 1,
				note = r.note or (r.part and r.part:GetFullName()) or "",
				time = now(),
				reported = false,
				marker = nil,
				partRef = r.part
			}
			table.insert(final, item)
		end
	end
	table.sort(final, function(a,b)
		if a.severity == b.severity then return a.time < b.time end
		return a.severity > b.severity
	end)
	return final
end

-- ========== ORCHESTRATOR ==========
local function runFullScan(root)
	if Scanner.isScanning then return nil end
	Scanner.isScanning = true

	local mapKey = tostring(root:GetFullName()) .. ":" .. tostring(#root:GetDescendants())
	Scanner.mapKey = mapKey
	Loading.Visible = true
	Panel.Visible = false
	console.Text = ""
	progressFront.Size = UDim2.new(0,0,1,0)
	progressLabel.Text = "Progress: 0%"

	local function updateConsole(msg, pct)
		console.Text = console.Text .. "\n" .. msg
		progressFront.Size = UDim2.new(math.clamp((pct or 0)/100, 0, 1), 0, 1, 0)
		progressLabel.Text = ("Progress: %d%%"):format(math.clamp(math.floor(pct or 0), 0, 100))
	end

	updateConsole("STEP 0: Gathering parts...", 1)
	local allParts = gatherParts(root)
	updateConsole(("Found %d parts to analyze."):format(#allParts), 4)
	task.wait(0.04)

	updateConsole("STEP 1: Categorizing...", 6)
	local categorized = step_scanCategorize(root, updateConsole)
	task.wait(0.02)

	-- merge relevant lists
	local combined = {}
	for _,v in ipairs(categorized.props) do table.insert(combined, v) end
	for _,v in ipairs(categorized.structures) do table.insert(combined, v) end
	for _,v in ipairs(categorized.moving) do table.insert(combined, v) end

	local floatingRes = step_checkFloating(combined, updateConsole)
	task.wait(0.02)
	local overlapRes = step_checkOverlaps(combined, updateConsole)
	task.wait(0.02)
	local anchoredRes = step_checkAnchored(combined, updateConsole)
	task.wait(0.02)
	local holesRes = step_checkHoles(root, updateConsole)
	task.wait(0.02)
	local collisionRes = step_checkCollision(combined, updateConsole)
	task.wait(0.02)

	local raw = {}
	for _,x in ipairs(floatingRes) do table.insert(raw,x) end
	for _,x in ipairs(overlapRes) do table.insert(raw,x) end
	for _,x in ipairs(anchoredRes) do table.insert(raw,x) end
	for _,x in ipairs(holesRes) do table.insert(raw,x) end
	for _,x in ipairs(collisionRes) do table.insert(raw,x) end

	updateConsole("Finalizing results and deduplicating...", 96)
	task.wait(0.06)
	local final = finalizeResults(raw)
	updateConsole(("Scan complete. %d unique issues found."):format(#final), 100)
	task.wait(0.12)

	-- store and create markers
	if not Scanner.resultsByMap[mapKey] then
		Scanner.resultsByMap[mapKey] = { bugs = {}, scannedAt = now(), mapName = root.Name }
	end
	local resultsObj = Scanner.resultsByMap[mapKey]
	-- clear old markers
	for _,b in ipairs(resultsObj.bugs) do
		if b.marker and b.marker.Parent then pcall(function() b.marker:Destroy() end) end
		if b.sel and b.sel.Parent then pcall(function() b.sel:Destroy() end) end
	end
	resultsObj.bugs = {}
	for i,entry in ipairs(final) do
		if Scanner.markerCount < MAX_MARKERS then
			entry.marker = createWorldMarker(entry.position, entry.type, entry.reported)
		end
		entry.sel = nil -- selectionbox created only when viewing or espOn true
		table.insert(resultsObj.bugs, entry)
		task.wait(0.005)
	end
	resultsObj.scannedAt = now()
	Scanner.isScanning = false

	Loading.Visible = false
	Panel.Visible = true
	return resultsObj
end

-- ========== UI INTERACTIONS & QUEUE DISPLAY ==========
local currentIndex = 1
local function updatePanelDisplay()
	local results = Scanner.resultsByMap[Scanner.mapKey] and Scanner.resultsByMap[Scanner.mapKey].bugs or {}
	local count = #results
	resCountLabel.Text = "Bugs: " .. tostring(count)
	if count == 0 then
		bugTitle.Text = "No bugs recorded for this map."
		bugTime.Text = ""; bugPos.Text = ""; bugDesc.Text = ""
		return
	end
	if currentIndex < 1 then currentIndex = 1 end
	if currentIndex > count then currentIndex = count end
	local entry = results[currentIndex]
	bugTitle.Text = ("[%d/%d] %s (Severity %d)"):format(currentIndex, count, entry.type, entry.severity or 1)
	bugTime.Text = "Detected: " .. os.date("!%Y-%m-%d %H:%M:%S (UTC)", entry.time)
	local p = entry.position
	bugPos.Text = ("Pos: x=%.1f y=%.1f z=%.1f"):format(p.X, p.Y, p.Z)
	bugDesc.Text = entry.note or ""

	-- handle ESP highlight for current bug
	-- remove previous selection boxes
	for _,b in ipairs(results) do
		if b.sel and b.sel.Parent then
			pcall(function() b.sel:Destroy() end)
			b.sel = nil
		end
	end
	if Scanner.espOn and entry.partRef and entry.partRef.Parent then
		entry.sel = createSelectionBox(entry.partRef)
	elseif Scanner.espOn and entry.marker and entry.marker.Parent then
		-- highlight marker if no part
		entry.sel = createSelectionBox(entry.marker)
	end
end

-- teleport
teleportBtn.MouseButton1Click:Connect(function()
	local list = Scanner.resultsByMap[Scanner.mapKey] and Scanner.resultsByMap[Scanner.mapKey].bugs or {}
	if #list == 0 then return end
	local entry = list[currentIndex]
	if not entry then return end
	local char = player.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	if not root then return end
	local safe
	pcall(function() safe = root.CFrame end)
	pcall(function() root.CFrame = CFrame.new(entry.position + Vector3.new(0,3,0)) end)
	task.spawn(function()
		task.wait(TELEPORT_BACK_TIME)
		if safe and root and root.Parent then pcall(function() root.CFrame = safe end) end
	end)
end)

-- report
reportBtn.MouseButton1Click:Connect(function()
	local list = Scanner.resultsByMap[Scanner.mapKey] and Scanner.resultsByMap[Scanner.mapKey].bugs or {}
	if #list == 0 then return end
	local entry = list[currentIndex]
	if not entry then return end
	if entry.reported then
		currentIndex = currentIndex + 1
		if currentIndex > #list then currentIndex = 1 end
		updatePanelDisplay()
		return
	end
	entry.reported = true
	-- tint marker
	if entry.marker and entry.marker.Parent then
		local bb = entry.marker:FindFirstChildOfClass("BillboardGui")
		if bb then
			local lbl = bb:FindFirstChildOfClass("TextLabel")
			if lbl then lbl.BackgroundColor3 = Color3.fromRGB(30,80,30) end
		end
	end
	updatePanelDisplay()
	task.spawn(function()
		task.wait(0.12)
		currentIndex = currentIndex + 1
		if currentIndex > #list then currentIndex = 1 end
		updatePanelDisplay()
	end)
end)

prevBtn.MouseButton1Click:Connect(function()
	local list = Scanner.resultsByMap[Scanner.mapKey] and Scanner.resultsByMap[Scanner.mapKey].bugs or {}
	if #list == 0 then return end
	currentIndex = currentIndex - 1
	if currentIndex < 1 then currentIndex = #list end
	updatePanelDisplay()
end)

nextBtn.MouseButton1Click:Connect(function()
	local list = Scanner.resultsByMap[Scanner.mapKey] and Scanner.resultsByMap[Scanner.mapKey].bugs or {}
	if #list == 0 then return end
	currentIndex = currentIndex + 1
	if currentIndex > #list then currentIndex = 1 end
	updatePanelDisplay()
end)

-- rescan
rescanBtn.MouseButton1Click:Connect(function()
	local root = detectMapRoot()
	if root then
		runFullScan(root)
		currentIndex = 1
		updatePanelDisplay()
	end
end)

-- esp toggle
espToggle.MouseButton1Click:Connect(function()
	Scanner.espOn = not Scanner.espOn
	espToggle.Text = Scanner.espOn and "ESP: ON" or "ESP: OFF"
	-- remove all selection boxes if turned off
	if not Scanner.espOn then
		for _,mapv in pairs(Scanner.resultsByMap) do
			for _,b in ipairs(mapv.bugs) do
				if b.sel and b.sel.Parent then pcall(function() b.sel:Destroy() end) end
				b.sel = nil
			end
		end
	else
		updatePanelDisplay()
	end
end)

-- toggle UI
toggleBtn.MouseButton1Click:Connect(function()
	Panel.Visible = not Panel.Visible
	Loading.Visible = false
end)
closeLoadBtn.MouseButton1Click:Connect(function()
	Scanner.isScanning = false
	Loading.Visible = false
end)

-- keyboard shortcuts (desktop)
UserInputService.InputBegan:Connect(function(input, processed)
	if processed then return end
	if input.KeyCode == Enum.KeyCode.M then
		Panel.Visible = not Panel.Visible
	elseif input.KeyCode == Enum.KeyCode.R then
		local root = detectMapRoot()
		if root then runFullScan(root) end
	elseif input.KeyCode == Enum.KeyCode.Right then
		nextBtn:CaptureMouse(); nextBtn.MouseButton1Click:Fire()
	elseif input.KeyCode == Enum.KeyCode.Left then
		prevBtn:CaptureMouse(); prevBtn.MouseButton1Click:Fire()
	end
end)

-- ========== Annotated Screenshot (Option 2) ==========
-- The approach: create a temporary ScreenshotOverlay UI (shows bug text), hide ESP/UI, call CaptureScreenshot().
local function createScreenshotOverlay(entry)
	local overlay = Instance.new("ScreenGui")
	overlay.Name = "IQ_ScreenshotOverlay"
	overlay.ResetOnSpawn = false
	overlay.Parent = playerGui
	overlay.IgnoreGuiInset = true

	local bg = Instance.new("Frame", overlay)
	bg.Size = UDim2.new(1,0,1,0)
	bg.Position = UDim2.new(0,0,0,0)
	bg.BackgroundTransparency = 1
	bg.ZIndex = 1000

	local panel = Instance.new("Frame", bg)
	panel.AnchorPoint = Vector2.new(0.5,0)
	panel.Position = UDim2.new(0.5, 0, 0.06, 0)
	panel.Size = UDim2.new(0.92, 0, 0.18, 0)
	panel.BackgroundColor3 = Color3.fromRGB(18,18,18)
	panel.BackgroundTransparency = 0
	panel.BorderSizePixel = 0
	Instance.new("UICorner", panel).CornerRadius = UDim.new(0, 8)
	panel.ZIndex = 1001

	local title = Instance.new("TextLabel", panel)
	title.Size = UDim2.new(1, -16, 0, 28)
	title.Position = UDim2.new(0, 8, 0, 6)
	title.BackgroundTransparency = 1
	title.Font = Enum.Font.GothamBold
	title.TextSize = 18
	title.TextColor3 = Color3.new(1,1,1)
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Text = entry.type

	local sub = Instance.new("TextLabel", panel)
	sub.Size = UDim2.new(1, -16, 0, 18)
	sub.Position = UDim2.new(0, 8, 0, 36)
	sub.BackgroundTransparency = 1
	sub.Font = Enum.Font.Gotham
	sub.TextSize = 14
	sub.TextColor3 = Color3.fromRGB(200,200,200)
	sub.TextXAlignment = Enum.TextXAlignment.Left
	sub.Text = ("Map: %s   Pos: x=%.1f y=%.1f z=%.1f"):format((Scanner.resultsByMap[Scanner.mapKey] and Scanner.resultsByMap[Scanner.mapKey].mapName) or "unknown", entry.position.X, entry.position.Y, entry.position.Z)

	local note = Instance.new("TextLabel", panel)
	note.Size = UDim2.new(1, -16, 0, 40)
	note.Position = UDim2.new(0, 8, 0, 56)
	note.BackgroundTransparency = 1
	note.Font = Enum.Font.Gotham
	note.TextSize = 14
	note.TextColor3 = Color3.fromRGB(220,220,220)
	note.TextWrapped = true
	note.Text = entry.note or ""

	return overlay
end

local function captureAnnotatedScreenshot(entry)
	-- Hide Panel and Loading and toggled GUI elements
	local prevPanel = Panel.Visible
	local prevLoading = Loading.Visible
	local prevEsp = Scanner.espOn

	Panel.Visible = false
	Loading.Visible = false
	Scanner.espOn = false
	espToggle.Text = "ESP: OFF"

	-- Remove any selectionboxes temporarily
	for _,mapv in pairs(Scanner.resultsByMap) do
		for _,b in ipairs(mapv.bugs) do
			if b.sel and b.sel.Parent then pcall(function() b.sel:Destroy() end) end
			b.sel = nil
		end
	end

	-- create overlay with text annotations
	local overlay = createScreenshotOverlay(entry)

	-- attempt to call capture
	local ok, err = pcall(function()
		-- UserInputService:CaptureScreenshot() exists on many platforms; returns nothing client-side but saves screenshot to device
		UserInputService:CaptureScreenshot()
	end)

	-- restore UI/ESP after a short delay to allow capture to complete
	task.spawn(function()
		task.wait(0.6) -- small delay (tweak if platform needs more)
		-- clean up
		if overlay and overlay.Parent then pcall(function() overlay:Destroy() end) end
		Scanner.espOn = prevEsp
		espToggle.Text = Scanner.espOn and "ESP: ON" or "ESP: OFF"
		Panel.Visible = prevPanel
		Loading.Visible = prevLoading
	end)

	-- if unsupported, notify player (overlay remains briefly so player can manually screenshot)
	if not ok then
		-- show small warning
		local msg = Instance.new("TextLabel", playerGui)
		msg.Size = UDim2.new(0.8, 0, 0, 36)
		msg.Position = UDim2.new(0.1, 0, 0.9, 0)
		msg.BackgroundColor3 = Color3.fromRGB(40,40,40)
		msg.TextColor3 = Color3.new(1,1,1)
		msg.Font = Enum.Font.Gotham
		msg.TextSize = 16
		msg.Text = "Screenshot not supported on this platform — overlay shown briefly for manual capture"
		Instance.new("UICorner", msg).CornerRadius = UDim.new(0,8)
		task.delay(3, function() pcall(function() msg:Destroy() end) end)
	end
end

screenshotBtn.MouseButton1Click:Connect(function()
	local list = Scanner.resultsByMap[Scanner.mapKey] and Scanner.resultsByMap[Scanner.mapKey].bugs or {}
	if #list == 0 then return end
	local entry = list[currentIndex]
	if not entry then return end
	-- take annotated screenshot (non-blocking)
	task.spawn(function() captureAnnotatedScreenshot(entry) end)
end)

-- ========== INITIAL AUTO-SCAN (on join) ==========
task.spawn(function()
	task.wait(1.2)
	local root = detectMapRoot()
	if root then
		subheader.Text = ("Map: %s"):format(root.Name)
		local res = runFullScan(root)
		if res then
			currentIndex = 1
			Scanner.mapKey = tostring(root:GetFullName()) .. ":" .. tostring(#root:GetDescendants())
			updatePanelDisplay()
			subheader.Text = ("Map: %s    Scanned: %s"):format(root.Name, os.date("!%Y-%m-%d %H:%M:%S (UTC)", res.scannedAt or now()))
			resCountLabel.Text = "Bugs: " .. tostring(#res.bugs)
		end
	end
end)

-- keep UI updated
RunService.Heartbeat:Connect(function()
	if Scanner.mapKey and Scanner.resultsByMap[Scanner.mapKey] then
		resCountLabel.Text = "Bugs: " .. tostring(#Scanner.resultsByMap[Scanner.mapKey].bugs)
		subheader.Text = ("Map: %s    Scanned: %s"):format(Scanner.resultsByMap[Scanner.mapKey].mapName or "unknown", os.date("!%Y-%m-%d %H:%M:%S (UTC)", Scanner.resultsByMap[Scanner.mapKey].scannedAt or now()))
	end
end)

warn("Map Intelligence QA Scanner (A2,B3) loaded. Toggle with the MAP QA button. Use Rescan for new maps.")
