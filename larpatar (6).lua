--[[
	Larpatar v2 - catalog avatar creator
	Client-side: only you and other players running this script see the changes.

	Everything you wear lives in one table (Look). Wearing, saving, restoring after a
	respawn and the 3D preview all go through the same two steps:
		Avatar.prepare(look)   loads assets (may yield)
		Avatar.apply(...)      puts them on a character (never yields)
	so an outfit always saves exactly what you are wearing, bundles included.
]]

local function main()
if not game:IsLoaded() then game.Loaded:Wait() end

local sharedEnv = (type(getgenv) == "function" and getgenv()) or _G
sharedEnv.__LarpatarRunGeneration = (sharedEnv.__LarpatarRunGeneration or 0) + 1
local RUN = sharedEnv.__LarpatarRunGeneration
if type(sharedEnv.__LarpatarCleanup) == "function" then pcall(sharedEnv.__LarpatarCleanup) end

local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local AvatarEditorService = game:GetService("AvatarEditorService")
local AssetService = game:GetService("AssetService")
local MarketplaceService = game:GetService("MarketplaceService")
local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")

local player = Players.LocalPlayer

local function alive()
	return sharedEnv.__LarpatarRunGeneration == RUN
end

---------------------------------------------------------------------------
-- Utilities
---------------------------------------------------------------------------
local Util = {}

function Util.copy(value)
	if type(value) ~= "table" then return value end
	local out = {}
	for k, v in pairs(value) do out[k] = Util.copy(v) end
	return out
end

function Util.maid()
	local tasks = {}
	local maid = {}
	function maid.add(item)
		table.insert(tasks, item)
		return item
	end
	function maid.clean()
		local list = tasks
		tasks = {}
		for _, item in ipairs(list) do
			if typeof(item) == "RBXScriptConnection" then
				item:Disconnect()
			elseif typeof(item) == "Instance" then
				item:Destroy()
			elseif type(item) == "function" then
				pcall(item)
			end
		end
	end
	return maid
end

function Util.idString(id)
	local n = tonumber(id)
	return n and string.format("%.0f", n) or tostring(id)
end

function Util.trim(text)
	return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- 16 hex digits that stand in for a text.
function Util.hash(text)
	local a, b = 5381, 52711
	for index = 1, #text do
		local byte = string.byte(text, index)
		a = (a * 33 + byte) % 4294967296
		b = (b * 65599 + byte) % 4294967291
	end
	return string.format("%08x", a) .. string.format("%08x", b)
end

-- Yields. Returns the response text, or nil and the reason (a status code when there is one).
-- The executor's own request comes first: sites like imgur refuse Roblox's downloader (429).
function Util.http(url, method, body)
	local requester = request or http_request or (syn and syn.request) or (http and http.request)
	local reason = "unsupported"
	if requester then
		local ok, response = pcall(requester, {
			Url = url, Method = method, Body = body, Headers = {["User-Agent"] = "Larpatar", ["Content-Type"] = "text/plain"},
		})
		if ok and type(response) == "table" then
			local code = tonumber(response.StatusCode)
			if code and code >= 200 and code < 300 then return response.Body or "" end
			reason = code or "no answer"
		else
			reason = "no answer"
		end
	end
	if method == "GET" and type(reason) ~= "number" then -- a site that already said no is not asked twice
		local ok, text = pcall(function() return game:HttpGet(url) end)
		if ok and type(text) == "string" then return text end
		reason = tonumber(tostring(text):match("%d%d%d")) or "no answer"
	end
	return nil, reason
end

-- Calls the first method name that works. Roblox renamed many yielding methods to
-- "...Async"; trying both keeps this working on old and new clients.
function Util.call(object, names, ...)
	local args = table.pack(...)
	local lastError = "no such method"
	for _, name in ipairs(names) do
		local exists, method = pcall(function() return object[name] end)
		if exists and method then
			local result = table.pack(pcall(method, object, table.unpack(args, 1, args.n)))
			if result[1] then return true, result[2] end
			lastError = result[2]
		end
	end
	return false, lastError
end

-- Runs jobs in parallel and waits for all of them (or the timeout).
function Util.parallel(jobs, timeout)
	local left = #jobs
	for _, job in ipairs(jobs) do
		task.spawn(function()
			pcall(job)
			left -= 1
		end)
	end
	local started = os.clock()
	while left > 0 and os.clock() - started < (timeout or 20) do task.wait() end
end

local globalMaid = Util.maid()
sharedEnv.__LarpatarCleanup = globalMaid.clean

---------------------------------------------------------------------------
-- Saved files (same names as v1, so old data keeps working)
---------------------------------------------------------------------------
local Store = {
	SettingsFile = "RobCatalogSettings.json",
	OutfitsFile = "RobCatalogOutfits.json",
	FavoritesFile = "RobCatalogFavorites.json",
}

function Store.read(file)
	if not (isfile and readfile) then return {} end
	local ok, data = pcall(function()
		if not isfile(file) then return {} end
		return HttpService:JSONDecode(readfile(file))
	end)
	if ok and type(data) == "table" then return data end
	-- Keep a copy of a file we could not read instead of silently overwriting it.
	if writefile then pcall(function() writefile(file .. ".broken", readfile(file)) end) end
	return {}
end

function Store.write(file, data)
	if not writefile then return false end
	local ok = pcall(function() writefile(file, HttpService:JSONEncode(data)) end)
	return ok
end

local Settings = Store.read(Store.SettingsFile)
if Settings.AutoLoad == nil then Settings.AutoLoad = true end
Settings.UI = type(Settings.UI) == "table" and Settings.UI or {}
local UIDefaults = {
	-- Colors
	Accent = "Blue", Accent2 = "Purple", BackgroundColor = "Charcoal", BackgroundColor2 = "Navy", Font = "Gotham",
	HighContrast = true,
	-- Background
	Image = "", ImageTransparency = 0.5, ImageFit = "Fill", ImageMotion = false,
	Texture = "Studs", StudOpacity = 0.7, MovingTexture = true,
	-- Effects
	Gradients = true, MovingGradients = true, GradientSpeed = 1, AnimatedBorder = true, Outline = "Soft",
	AnimationSpeed = 1, Ripple = true, CornerRadius = 8, PanelOpacity = 0.15,
	-- Sounds
	Sounds = true, ClickSound = "Classic", ClickCustom = "", ClickVolume = 0.35,
	HoverSound = "Soft", HoverCustom = "", HoverVolume = 0.2, WearSound = "Bubble", WearCustom = "", WearVolume = 0.35,
	-- Online
	ShareLook = true, SeeLooks = true,
	-- General
	CompactCards = false, ShowItemNames = true, Scale = 1, ToggleKey = "LeftAlt",
}
if Settings.UI.Texture == nil and Settings.UI.StudBackground == false then Settings.UI.Texture = "None" end
Settings.UI.StudBackground = nil
for key, value in pairs(UIDefaults) do
	if type(Settings.UI[key]) ~= type(value) then Settings.UI[key] = value end
end

local SavedOutfits = Store.read(Store.OutfitsFile)
local Favorites = Store.read(Store.FavoritesFile)
function Store.saveSettings() return Store.write(Store.SettingsFile, Settings) end
function Store.saveOutfits() return Store.write(Store.OutfitsFile, SavedOutfits) end
function Store.saveFavorites() return Store.write(Store.FavoritesFile, Favorites) end

---------------------------------------------------------------------------
-- Asset types
---------------------------------------------------------------------------
local Types = {
	ById = {
		[2] = "TShirt", [8] = "Hat", [11] = "Shirt", [12] = "Pants", [17] = "Head", [18] = "Face",
		[27] = "Torso", [28] = "RightArm", [29] = "LeftArm", [30] = "LeftLeg", [31] = "RightLeg",
		[41] = "HairAccessory", [42] = "FaceAccessory", [43] = "NeckAccessory", [44] = "ShoulderAccessory",
		[45] = "FrontAccessory", [46] = "BackAccessory", [47] = "WaistAccessory",
		[48] = "ClimbAnimation", [50] = "FallAnimation", [51] = "IdleAnimation", [52] = "JumpAnimation",
		[53] = "RunAnimation", [54] = "SwimAnimation", [55] = "WalkAnimation", [61] = "EmoteAnimation",
		[64] = "TShirtAccessory", [65] = "ShirtAccessory", [66] = "PantsAccessory", [67] = "JacketAccessory",
		[68] = "SweaterAccessory", [69] = "ShortsAccessory", [70] = "LeftShoeAccessory",
		[71] = "RightShoeAccessory", [72] = "DressSkirtAccessory", [76] = "EyebrowAccessory",
		[77] = "EyelashAccessory", [78] = "MoodAnimation", [79] = "DynamicHead",
	},
	Slots = {"Head", "Torso", "LeftArm", "RightArm", "LeftLeg", "RightLeg"},
	SlotLabel = {
		Head = "Head", Torso = "Torso", LeftArm = "Left Arm", RightArm = "Right Arm",
		LeftLeg = "Left Leg", RightLeg = "Right Leg",
	},
	R15Parts = {
		Head = {"Head"}, Torso = {"UpperTorso", "LowerTorso"},
		LeftArm = {"LeftUpperArm", "LeftLowerArm", "LeftHand"},
		RightArm = {"RightUpperArm", "RightLowerArm", "RightHand"},
		LeftLeg = {"LeftUpperLeg", "LeftLowerLeg", "LeftFoot"},
		RightLeg = {"RightUpperLeg", "RightLowerLeg", "RightFoot"},
	},
	ClothingClass = {Shirt = "Shirt", Pants = "Pants", TShirt = "ShirtGraphic"},
	Anims = {
		{Key = "idle", Label = "Idle", Folders = {"idle"}, Type = "IdleAnimation"},
		{Key = "walk", Label = "Walk", Folders = {"walk"}, Type = "WalkAnimation"},
		{Key = "run", Label = "Run", Folders = {"run"}, Type = "RunAnimation"},
		{Key = "jump", Label = "Jump", Folders = {"jump"}, Type = "JumpAnimation"},
		{Key = "fall", Label = "Fall", Folders = {"fall"}, Type = "FallAnimation"},
		{Key = "climb", Label = "Climb", Folders = {"climb"}, Type = "ClimbAnimation"},
		{Key = "swim", Label = "Swim", Folders = {"swim", "swimidle"}, Type = "SwimAnimation"},
	},
	AnimByType = {},
	AnimByKey = {},
}
for _, anim in ipairs(Types.Anims) do
	Types.AnimByType[anim.Type] = anim
	Types.AnimByKey[anim.Key] = anim
end

-- Accepts an EnumItem, an id, "Hat", "Hair Accessory", "T-Shirt" or "Enum.AvatarAssetType.Hat".
function Types.name(raw)
	if raw == nil then return nil end
	if typeof(raw) == "EnumItem" then return raw.Name end
	if type(raw) == "table" then return Types.name(raw.Id or raw.id or raw.Name) end
	if tonumber(raw) then return Types.ById[tonumber(raw)] end
	local text = tostring(raw):match("([^%.]+)$") or ""
	text = text:gsub("[^%w]", "")
	return text ~= "" and text or nil
end

-- Returns the kind of thing an asset type is, plus the slot it goes in.
function Types.kind(typeName)
	if not typeName then return nil end
	if Types.ClothingClass[typeName] then return "Clothes", typeName end
	if typeName == "Face" then return "Face" end
	if typeName == "DynamicHead" then return "Body", "Head" end
	if Types.SlotLabel[typeName] then return "Body", typeName end
	if Types.AnimByType[typeName] then return "Anim", Types.AnimByType[typeName].Key end
	if typeName == "Hat" or typeName:find("Accessory$") then return "Item" end
	if typeName == "EmoteAnimation" then return "Emote" end -- lives on the emote wheel, not on the body
	return nil
end

---------------------------------------------------------------------------
-- Avatar engine
---------------------------------------------------------------------------
local Avatar = {
	OnChanged = {}, -- listeners, called whenever the look changes
	OnBusy = {},
	Notify = function() end, -- replaced by the UI
	OnSession = function() end, -- called for every new character
}
local Look -- what the player is wearing right now
local Session -- per-character data: snapshot of the original avatar etc.
local LocalBundles -- optional RBundles.rbxmx pack
local localPackLoading = true

-- The local pack is optional and loads in the background. Loading it must never hold up
-- the window: a missing or slow file used to mean no UI at all.
task.spawn(function()
	pcall(function()
		local toAsset = getcustomasset or getsynasset
		if toAsset and isfile and isfile("RBundles.rbxmx") then
			LocalBundles = game:GetObjects(toAsset("RBundles.rbxmx"))[1]
		end
	end)
	localPackLoading = false
end)

function Avatar.waitForLocalPack(timeout)
	local started = os.clock()
	while localPackLoading and os.clock() - started < timeout do task.wait(0.1) end
	return not localPackLoading
end

function Avatar.emptyLook()
	return {Version = 2, Kept = {}, Items = {}, Clothes = {}, Body = {}, Anims = {}, Colors = {}}
end

function Avatar.getLook() return Look end
function Avatar.session() return Session end

local function fire(list, ...)
	for _, listener in ipairs(list) do task.spawn(listener, ...) end
end

function Avatar.isR15(character)
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	return humanoid ~= nil and humanoid.RigType == Enum.HumanoidRigType.R15
end

-- Identifies an item that came with the player's real avatar. Must stay the same as in
-- v1, because old outfit files contain these strings.
function Avatar.originalKey(item)
	if item:IsA("Accoutrement") then
		local handle = item:FindFirstChild("Handle")
		local meshId, textureId = "", ""
		if handle then
			local mesh = handle:FindFirstChildOfClass("SpecialMesh")
			if mesh then meshId, textureId = mesh.MeshId, mesh.TextureId end
			local meshPart = handle:FindFirstChildOfClass("MeshPart")
			if meshPart then meshId, textureId = meshPart.MeshId, meshPart.TextureID end
		end
		local accessoryType = ""
		pcall(function() accessoryType = tostring(item.AccessoryType) end)
		return table.concat({"Accessory", item.Name, accessoryType, meshId, textureId}, "|"), "Item"
	elseif item:IsA("Shirt") then
		return "Shirt|" .. tostring(item.ShirtTemplate), "Shirt"
	elseif item:IsA("Pants") then
		return "Pants|" .. tostring(item.PantsTemplate), "Pants"
	elseif item:IsA("ShirtGraphic") then
		return "ShirtGraphic|" .. tostring(item.Graphic), "TShirt"
	end
	return nil
end

-- Asset loading -----------------------------------------------------------
local assetCache, assetLoading = {}, {}

-- Returns a Folder holding the asset. Clone out of it, never reparent from it.
function Avatar.loadAsset(id)
	id = Util.idString(id)
	if assetCache[id] then return assetCache[id] end
	if assetLoading[id] then
		local started = os.clock()
		while assetLoading[id] and os.clock() - started < 15 do task.wait() end
		return assetCache[id]
	end
	assetLoading[id] = true
	local url = "rbxassetid://" .. id
	for attempt = 1, 2 do
		local ok, objects = pcall(function() return game:GetObjects(url) end)
		if not ok or type(objects) ~= "table" or not objects[1] then
			ok, objects = pcall(function()
				return {game:GetService("InsertService"):LoadLocalAsset(url)}
			end)
		end
		if ok and type(objects) == "table" and objects[1] then
			local folder = Instance.new("Folder")
			folder.Name = id
			for _, object in ipairs(objects) do object.Parent = folder end
			for _, object in ipairs(folder:GetDescendants()) do -- looks only: never any code
				if object:IsA("LuaSourceContainer") then object:Destroy() end
			end
			assetCache[id] = folder
			break
		end
		if attempt == 1 then task.wait(0.5) end
	end
	assetLoading[id] = nil
	return assetCache[id]
end

local function assetOfClass(id, className)
	local folder = Avatar.loadAsset(id)
	return folder and folder:FindFirstChildWhichIsA(className, true)
end

-- Body bundles -------------------------------------------------------------
function Avatar.bodyKey(entry)
	if not entry then return "" end
	if entry.Id then return "id" .. Util.idString(entry.Id) end
	if entry.Local then return "local" .. tostring(entry.Local.Bundle) .. "/" .. tostring(entry.Local.Name) end
	if entry.Mesh then return "mesh" .. tostring(entry.Mesh.MeshId) .. "/" .. tostring(entry.Mesh.TextureId) end
	return ""
end

local dummies = {} -- small cache of {Key, Model, Session}

-- Builds a hidden rig wearing the requested body parts; pieces are then copied off it.
-- Returns model, failed.
local function getDummy(look, rigType, session)
	local key, any = rigType.Name, false
	for _, slot in ipairs(Types.Slots) do
		local entry = look.Body[slot]
		if entry and entry.Id then
			any = true
			key = key .. "|" .. slot .. Util.idString(entry.Id)
		end
	end
	if not any then return nil, false end
	for _, cached in ipairs(dummies) do
		if cached.Key == key and cached.Session == session then return cached.Model, false end
	end

	local description = Instance.new("HumanoidDescription")
	if session and session.BaseDescription then
		for _, property in ipairs({"HeightScale", "WidthScale", "DepthScale", "HeadScale", "BodyTypeScale",
			"ProportionScale", "Head", "Torso", "LeftArm", "RightArm", "LeftLeg", "RightLeg"}) do
			pcall(function() description[property] = session.BaseDescription[property] end)
		end
	end
	-- A game can use other body sizes than the avatar asks for; the character itself is right.
	local humanoid = session and session.Snapshot and session.Snapshot:FindFirstChildOfClass("Humanoid")
	for property, name in pairs({HeightScale = "BodyHeightScale", WidthScale = "BodyWidthScale", DepthScale = "BodyDepthScale",
		HeadScale = "HeadScale", BodyTypeScale = "BodyTypeScale", ProportionScale = "BodyProportionScale"}) do
		local value = humanoid and humanoid:FindFirstChild(name)
		if value and value:IsA("NumberValue") then pcall(function() description[property] = value.Value end) end
	end
	for _, slot in ipairs(Types.Slots) do
		local entry = look.Body[slot]
		if entry and entry.Id then pcall(function() description[slot] = tonumber(entry.Id) end) end
	end
	for attempt = 1, 2 do
		local ok, model = Util.call(Players,
			{"CreateHumanoidModelFromDescriptionAsync", "CreateHumanoidModelFromDescription"}, description, rigType)
		if ok and model then
			table.insert(dummies, {Key = key, Model = model, Session = session})
			if #dummies > 24 then table.remove(dummies, 1) end
			return model, false
		end
		if attempt == 1 then task.wait(1) end
	end
	return nil, true
end

-- Animations ----------------------------------------------------------------
local clipCache = {}

-- Returns {folderName = {Animation, ...}} for one animation asset.
function Avatar.loadClips(id, animKey)
	local cacheKey = Util.idString(id) .. animKey
	if clipCache[cacheKey] then return clipCache[cacheKey] end
	local anim = Types.AnimByKey[animKey]
	if not anim then return nil end

	local function collect(root)
		local result, found = {}, false
		for _, folderName in ipairs(anim.Folders) do
			local folder = root:FindFirstChild(folderName, true)
			if folder then
				local list = {}
				for _, child in ipairs(folder:GetChildren()) do
					if child:IsA("Animation") and child.AnimationId ~= "" then table.insert(list, child) end
				end
				if #list > 0 then
					result[folderName] = list
					found = true
				end
			end
		end
		return found and result or nil
	end

	local folder = Avatar.loadAsset(id)
	local clips = folder and collect(folder)
	if not clips then
		local description = Instance.new("HumanoidDescription")
		pcall(function() description[anim.Type] = tonumber(id) end)
		local ok, model = Util.call(Players,
			{"CreateHumanoidModelFromDescriptionAsync", "CreateHumanoidModelFromDescription"},
			description, Enum.HumanoidRigType.R15)
		local animate = ok and model and model:FindFirstChild("Animate")
		clips = animate and collect(animate)
	end
	clipCache[cacheKey] = clips or nil
	return clipCache[cacheKey]
end

-- Prepare: load everything a look needs ---------------------------------------
-- session is whose avatar it is; left out, it is the player's own.
function Avatar.prepare(look, character, session)
	session = session or Session
	local r15 = Avatar.isR15(character)
	local prep = {Session = session, Assets = {}, Clips = {}, Failed = {}, R15 = r15}
	local jobs = {}
	local function want(entry, className)
		if not entry or not entry.Id then return end
		local id = Util.idString(entry.Id)
		prep.Failed[id] = entry.Name or id
		table.insert(jobs, function()
			local object = assetOfClass(id, className)
			if object then
				prep.Assets[id] = object
				prep.Failed[id] = nil
			end
		end)
	end
	for _, item in ipairs(look.Items) do want(item, "Accoutrement") end
	for kind, entry in pairs(look.Clothes) do want(entry, Types.ClothingClass[kind]) end
	want(look.Face, "Decal")
	table.insert(jobs, function()
		prep.BodyFailed = true
		local rigType = r15 and Enum.HumanoidRigType.R15 or Enum.HumanoidRigType.R6
		prep.Dummy, prep.BodyFailed = getDummy(look, rigType, session)
	end)
	for _, entry in pairs(look.Body) do
		if entry.Local then
			table.insert(jobs, function() Avatar.waitForLocalPack(10) end)
			break
		end
	end
	if r15 then
		for key, entry in pairs(look.Anims) do
			local id = Util.idString(entry.Id)
			prep.Failed[id] = entry.Name or id
			table.insert(jobs, function()
				local clips = Avatar.loadClips(id, key)
				if clips then
					prep.Clips[key] = clips
					prep.Failed[id] = nil
				end
			end)
		end
	end
	Util.parallel(jobs, 25)
	return prep
end

-- Accessories ---------------------------------------------------------------
-- Size and colour are always computed from the stored originals, so edits never stack up.
local function studioAppearance(accessory, studio)
	local scale = studio and tonumber(studio.Scale) or 1
	local color = studio and studio.Color
	local tint = color and Color3.fromRGB(color[1], color[2], color[3])
	for _, object in ipairs(accessory:GetDescendants()) do
		if object:IsA("BasePart") then
			if not object:GetAttribute("LarpSize") then
				object:SetAttribute("LarpSize", object.Size)
				object:SetAttribute("LarpColor", object.Color)
			end
			object.Size = object:GetAttribute("LarpSize") * scale
			object.Color = tint or object:GetAttribute("LarpColor")
		elseif object:IsA("SpecialMesh") then
			if not object:GetAttribute("LarpSize") then
				object:SetAttribute("LarpSize", object.Scale)
				object:SetAttribute("LarpColor", object.VertexColor)
			end
			object.Scale = object:GetAttribute("LarpSize") * scale
			object.VertexColor = tint and Vector3.new(tint.R, tint.G, tint.B) or object:GetAttribute("LarpColor")
		elseif object:IsA("SurfaceAppearance") then
			pcall(function()
				if not object:GetAttribute("LarpColor") then object:SetAttribute("LarpColor", object.Color) end
				object.Color = tint or object:GetAttribute("LarpColor")
			end)
		end
	end
	return scale
end

-- Welds an accessory to the matching body attachment. Only looks at real body parts, so
-- a hat can no longer end up welded to another hat.
function Avatar.attach(accessory, character, studio)
	local handle = accessory:FindFirstChild("Handle")
	if not handle or not handle:IsA("BasePart") then return false end
	local scale = 1
	if studio or accessory:GetAttribute("LarpStudio") then
		scale = studioAppearance(accessory, studio)
		accessory:SetAttribute("LarpStudio", studio and true or nil)
	end

	local bodyPart, bodyFrame, handleFrame
	for _, attachment in ipairs(handle:GetChildren()) do
		if attachment:IsA("Attachment") then
			for _, part in ipairs(character:GetChildren()) do
				if part:IsA("BasePart") then
					local match = part:FindFirstChild(attachment.Name)
					if match and match:IsA("Attachment") then
						bodyPart, bodyFrame, handleFrame = part, match.CFrame, attachment.CFrame
						break
					end
				end
			end
		end
		if bodyPart then break end
	end
	if not bodyPart then -- very old hats have no attachment
		bodyPart = character:FindFirstChild("Head")
		if not bodyPart then return false end
		bodyFrame = CFrame.new(0, bodyPart.Size.Y / 2, 0)
		handleFrame = accessory.AttachmentPoint
	end

	for _, joint in ipairs(handle:GetChildren()) do
		if joint:IsA("JointInstance") or joint:IsA("WeldConstraint") then joint:Destroy() end
	end
	if studio then
		local pos, rot = studio.Pos or {0, 0, 0}, studio.Rot or {0, 0, 0}
		bodyFrame = bodyFrame * CFrame.new(pos[1] / 100, pos[2] / 100, pos[3] / 100)
			* CFrame.Angles(math.rad(rot[1]), math.rad(rot[2]), math.rad(rot[3]))
	end
	handleFrame = CFrame.new(handleFrame.Position * scale) * handleFrame.Rotation

	for _, part in ipairs(accessory:GetDescendants()) do
		if part:IsA("BasePart") then
			part.Anchored = false
			part.CanCollide = false
			part.Massless = true
		end
	end
	handle.CFrame = bodyPart.CFrame * bodyFrame * handleFrame:Inverse()
	local weld = Instance.new("Weld")
	weld.Name = "AccessoryWeld"
	weld.Part0 = handle
	weld.Part1 = bodyPart
	weld.C0 = handleFrame
	weld.C1 = bodyFrame
	weld.Parent = handle
	return true
end

-- Body part copying -----------------------------------------------------------
local COPIED = {"SurfaceAppearance", "WrapTarget", "FaceControls", "SpecialMesh", "Vector3Value", "StringValue"}

local function copyAttachments(target, source)
	for _, from in ipairs(source:GetChildren()) do
		if from:IsA("Attachment") then
			local to = target:FindFirstChild(from.Name)
			if to and to:IsA("Attachment") then
				to.CFrame = from.CFrame
				for _, value in ipairs(to:GetChildren()) do
					if value:IsA("Vector3Value") then value:Destroy() end
				end
				for _, value in ipairs(from:GetChildren()) do
					if value:IsA("Vector3Value") then value:Clone().Parent = to end
				end
			elseif not to then
				from:Clone().Parent = target
			end
		end
	end
end

local function copyPart(target, source)
	for _, child in ipairs(target:GetChildren()) do
		if table.find(COPIED, child.ClassName) then child:Destroy() end
	end
	-- Some parts are meant to be invisible, like the shin and foot of the Korblox leg.
	target.Transparency = source.Transparency
	if target:IsA("MeshPart") and source:IsA("MeshPart") then
		target:ApplyMesh(source)
		target.TextureID = source.TextureID
		target.Size = source.Size
	elseif source:IsA("MeshPart") then -- classic block head receiving a mesh head
		local mesh = Instance.new("SpecialMesh")
		mesh.MeshType = Enum.MeshType.FileMesh
		mesh.MeshId = source.MeshId
		mesh.TextureId = source.TextureID
		if source.MeshSize.Magnitude > 0 then mesh.Scale = source.Size / source.MeshSize end
		mesh.Parent = target
	else
		target.Size = source.Size
	end
	for _, child in ipairs(source:GetChildren()) do
		if table.find(COPIED, child.ClassName) then child:Clone().Parent = target end
	end
	copyAttachments(target, source)
end

local function localMesh(entry)
	if entry.Local then
		local folder = LocalBundles and LocalBundles:FindFirstChild(tostring(entry.Local.Bundle))
		return folder and folder:FindFirstChild(tostring(entry.Local.Name))
	elseif entry.Mesh then -- head mesh stored by v1 outfit files
		local info = entry.Mesh
		local mesh = Instance.new("SpecialMesh")
		mesh.MeshId = info.MeshId or ""
		mesh.TextureId = info.TextureId or ""
		if info.Scale then mesh.Scale = Vector3.new(table.unpack(info.Scale)) end
		if info.Offset then mesh.Offset = Vector3.new(table.unpack(info.Offset)) end
		if info.VertexColor then mesh.VertexColor = Vector3.new(table.unpack(info.VertexColor)) end
		return mesh
	end
	return nil
end

local function applyR6Limb(character, slot, custom, source)
	for _, mesh in ipairs(character:GetChildren()) do
		if mesh:IsA("CharacterMesh") and mesh.BodyPart.Name == slot then mesh:Destroy() end
	end
	if custom then
		custom:Clone().Parent = character
		return
	end
	for _, mesh in ipairs(source:GetChildren()) do
		if mesh:IsA("CharacterMesh") and mesh.BodyPart.Name == slot then mesh:Clone().Parent = character end
	end
end

-- Distance from the middle of the root part down to the sole of the longest visible leg, or nil.
local function standingHeight(model)
	local function offset(partName, joint)
		local part = model:FindFirstChild(partName)
		local attachment = part and part:FindFirstChild(joint .. "RigAttachment")
		return attachment and attachment:IsA("Attachment") and attachment.CFrame.Position.Y or nil
	end
	local longest, longestHidden
	for _, side in ipairs({"Left", "Right"}) do
		local foot = model:FindFirstChild(side .. "Foot")
		local chain = {
			{"HumanoidRootPart", "LowerTorso", "Root"}, {"LowerTorso", side .. "UpperLeg", side .. "Hip"},
			{side .. "UpperLeg", side .. "LowerLeg", side .. "Knee"}, {side .. "LowerLeg", side .. "Foot", side .. "Ankle"},
		}
		local height = foot and foot.Size.Y / 2
		for _, link in ipairs(chain) do
			local above, below = offset(link[1], link[3]), offset(link[2], link[3])
			height = height and above and below and height - above + below or nil
		end
		if height and foot.Transparency < 1 then
			longest = math.max(longest or height, height)
		elseif height then
			longestHidden = math.max(longestHidden or height, height)
		end
	end
	return longest or longestHidden
end

-- Joints sit on attachments named "<Joint>RigAttachment" in both connected parts.
local function refreshR15Joints(character, base, snapshot)
	local root, baseRoot = character:FindFirstChild("HumanoidRootPart"), base:FindFirstChild("HumanoidRootPart")
	if root and baseRoot then copyAttachments(root, baseRoot) end
	for _, part in ipairs(character:GetChildren()) do
		if part:IsA("BasePart") then
			for _, motor in ipairs(part:GetChildren()) do
				if motor:IsA("Motor6D") and motor.Part0 and motor.Part1 then
					local a = motor.Part0:FindFirstChild(motor.Name .. "RigAttachment")
					local b = motor.Part1:FindFirstChild(motor.Name .. "RigAttachment")
					if a and b then
						motor.C0 = a.CFrame
						motor.C1 = b.CFrame
					end
				end
			end
		end
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local baseHumanoid = base:FindFirstChildOfClass("Humanoid")
	local realHumanoid = snapshot:FindFirstChildOfClass("Humanoid")
	local before, after = standingHeight(snapshot), standingHeight(character)
	if humanoid and realHumanoid and before and after then
		-- The real height, changed only by how much longer or shorter the legs became.
		humanoid.HipHeight = math.max(realHumanoid.HipHeight + after - before, 0)
	elseif humanoid and baseHumanoid and baseHumanoid.HipHeight > 0 then
		humanoid.HipHeight = baseHumanoid.HipHeight
	end
end

-- Returns true when any body part changed.
local function applyBody(character, look, prep, applied)
	local changed = false
	for _, slot in ipairs(Types.Slots) do
		local entry = look.Body[slot]
		local key = Avatar.bodyKey(entry)
		local source = prep.Session.Snapshot
		if entry and entry.Id then source = prep.Dummy end
		if source and (applied.Body[slot] or "") ~= key then
			changed = true
			applied.Body[slot] = key
			local custom = entry and not entry.Id and localMesh(entry) or nil
			local head = character:FindFirstChild("Head")
			if custom and custom:IsA("SpecialMesh") then
				if head then
					for _, mesh in ipairs(head:GetChildren()) do
						if mesh:IsA("SpecialMesh") then mesh:Destroy() end
					end
					custom:Clone().Parent = head
				end
			elseif not prep.R15 and slot ~= "Head" then
				applyR6Limb(character, slot, custom, source)
			else
				for _, partName in ipairs(Types.R15Parts[slot]) do
					local target, from = character:FindFirstChild(partName), source:FindFirstChild(partName)
					if target and from then
						local ok, problem = pcall(copyPart, target, from)
						if not ok then warn("[Larpatar] " .. partName .. ": " .. tostring(problem)) end
					end
				end
			end
		end
	end
	if changed and prep.R15 then
		local lower = look.Body.Torso or look.Body.LeftLeg or look.Body.RightLeg
		refreshR15Joints(character, lower and prep.Dummy or prep.Session.Snapshot, prep.Session.Snapshot)
	end
	return changed
end

local function applyFace(character, look, prep, applied)
	local key = Avatar.bodyKey(look.Body.Head) .. "|" .. (look.Face and Util.idString(look.Face.Id) or "")
	if applied.Face == key then return end
	applied.Face = key
	local head = character:FindFirstChild("Head")
	if not head then return end
	for _, child in ipairs(head:GetChildren()) do
		if child:IsA("Decal") then child:Destroy() end
	end
	local custom = look.Face and prep.Assets[Util.idString(look.Face.Id)]
	if custom then
		local decal = custom:Clone()
		decal.Name = "face"
		decal.Parent = head
		return
	end
	local source = (look.Body.Head and look.Body.Head.Id) and prep.Dummy or prep.Session.Snapshot
	local from = source and source:FindFirstChild("Head")
	for _, child in ipairs(from and from:GetChildren() or {}) do
		if child:IsA("Decal") then child:Clone().Parent = head end
	end
end

local function applyColors(character, look, prep, applied)
	local bodyColors = character:FindFirstChildOfClass("BodyColors")
	local snapshotColors = prep.Session.Snapshot:FindFirstChildOfClass("BodyColors")
	for _, slot in ipairs(Types.Slots) do
		local rgb = look.Colors[slot]
		if rgb or applied.Colors[slot] then
			applied.Colors[slot] = rgb and true or nil
			local color = rgb and Color3.new(rgb[1], rgb[2], rgb[3])
			local property = slot .. "Color3"
			if bodyColors then
				bodyColors[property] = color or (snapshotColors and snapshotColors[property]) or bodyColors[property]
			end
			local names = table.clone(Types.R15Parts[slot])
			table.insert(names, Types.SlotLabel[slot])
			for _, name in ipairs(names) do
				local part, original = character:FindFirstChild(name), prep.Session.Snapshot:FindFirstChild(name)
				if part and part:IsA("BasePart") then
					part.Color = color or (original and original.Color) or part.Color
				end
			end
		end
	end
end

local function applyAnims(character, look, prep, applied)
	local animate = character:FindFirstChild("Animate")
	local originalAnimate = prep.Session.Snapshot:FindFirstChild("Animate")
	if not animate then return end
	local changed = false
	for _, anim in ipairs(Types.Anims) do
		local entry = look.Anims[anim.Key]
		local key = entry and Util.idString(entry.Id) or ""
		if (applied.Anims[anim.Key] or "") ~= key then
			applied.Anims[anim.Key] = key
			for _, folderName in ipairs(anim.Folders) do
				local folder = animate:FindFirstChild(folderName)
				local clips = entry and prep.Clips[anim.Key] and prep.Clips[anim.Key][folderName]
				if not entry then
					local original = originalAnimate and originalAnimate:FindFirstChild(folderName)
					clips = original and original:GetChildren()
				end
				if folder and clips then
					if not changed then
						changed = true
						animate.Disabled = true
					end
					for _, child in ipairs(folder:GetChildren()) do
						if child:IsA("Animation") then child:Destroy() end
					end
					for _, clip in ipairs(clips) do
						if clip:IsA("Animation") then clip:Clone().Parent = folder end
					end
				end
			end
		end
	end
	if not changed then return end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local animator = humanoid and humanoid:FindFirstChildOfClass("Animator")
	for _, track in ipairs(animator and animator:GetPlayingAnimationTracks() or {}) do track:Stop(0) end
	task.delay(0.1, function()
		if animate.Parent then animate.Disabled = false end
	end)
end

-- Apply: never yields -----------------------------------------------------------
function Avatar.apply(character, look, prep, applied, isPreview)
	local bodyChanged = applyBody(character, look, prep, applied)
	applyFace(character, look, prep, applied)

	local liveItems, liveOriginals = {}, {}
	for _, child in ipairs(character:GetChildren()) do
		local id, key = child:GetAttribute("LarpId"), child:GetAttribute("LarpKey")
		if id then
			liveItems[id] = child
		elseif key then
			liveOriginals[key] = child
		end
	end

	-- Catalog items that were taken off.
	local wanted = {}
	for _, entry in pairs(look.Clothes) do wanted[Util.idString(entry.Id)] = true end
	for _, item in ipairs(look.Items) do wanted[Util.idString(item.Id)] = true end
	for id, child in pairs(liveItems) do
		if not wanted[id] then
			child:Destroy()
			liveItems[id] = nil
		end
	end

	-- Things that belong to the real avatar. A catalog shirt covers the original shirt,
	-- which comes back when the catalog one is taken off.
	for key, original in pairs(prep.Session.Originals) do
		local kept = look.Kept[key]
		local live = liveOriginals[key]
		local covered = original.Kind ~= "Item" and look.Clothes[original.Kind] ~= nil
		if not kept or covered then
			if live then live:Destroy() end
		else
			local studio = type(kept) == "table" and kept.Studio or nil
			local fresh = not live
			if fresh then
				live = original.Template:Clone()
				live:SetAttribute("LarpKey", key)
				live.Parent = character
			end
			if original.Kind == "Item" and (fresh or bodyChanged or studio or live:GetAttribute("LarpStudio")) then
				Avatar.attach(live, character, studio)
			end
		end
	end

	for kind, entry in pairs(look.Clothes) do
		local id = Util.idString(entry.Id)
		if not liveItems[id] and prep.Assets[id] then
			local className = Types.ClothingClass[kind]
			for _, child in ipairs(character:GetChildren()) do
				if child.ClassName == className then child:Destroy() end
			end
			local clothing = prep.Assets[id]:Clone()
			clothing:SetAttribute("LarpId", id)
			clothing.Parent = character
		end
	end

	for _, item in ipairs(look.Items) do
		local id = Util.idString(item.Id)
		local live = liveItems[id]
		local fresh = not live
		if fresh and prep.Assets[id] then
			live = prep.Assets[id]:Clone()
			live:SetAttribute("LarpId", id)
			live.Parent = character
		end
		if live and (fresh or bodyChanged or item.Studio or live:GetAttribute("LarpStudio")) then
			Avatar.attach(live, character, item.Studio)
		end
	end

	applyColors(character, look, prep, applied)
	if not isPreview and prep.R15 then applyAnims(character, look, prep, applied) end
end

-- Calls visit(entry, remove) for every worn catalog entry.
function Avatar.each(look, visit)
	for index = #look.Items, 1, -1 do
		visit(look.Items[index], function() table.remove(look.Items, index) end)
	end
	for _, group in ipairs({look.Clothes, look.Body, look.Anims}) do
		for key, entry in pairs(group) do
			visit(entry, function() group[key] = nil end)
		end
	end
	if look.Face then visit(look.Face, function() look.Face = nil end) end
end

-- Sync: bring the real character in line with Look ----------------------------------
local syncToken = 0

-- Removes whatever could not be loaded. Returns true if body parts were dropped.
local function dropFailed(prep)
	local names, droppedBody = {}, false
	for id, name in pairs(prep.Failed) do
		table.insert(names, name)
		Avatar.each(Look, function(entry, remove)
			if entry.Id and Util.idString(entry.Id) == id then remove() end
		end)
	end
	if prep.BodyFailed then
		for _, slot in ipairs(Types.Slots) do
			local entry = Look.Body[slot]
			if entry and entry.Id and Session.Applied.Body[slot] ~= Avatar.bodyKey(entry) then
				Look.Body[slot] = nil
				droppedBody = true
				table.insert(names, Types.SlotLabel[slot])
			end
		end
	end
	if #names > 0 then
		local shown = table.concat(names, ", ", 1, math.min(#names, 3))
		if #names > 3 then shown = shown .. " and " .. (#names - 3) .. " more" end
		Avatar.Notify("Could not load " .. shown, "bad")
	end
	return droppedBody
end

function Avatar.sync()
	if not Session then return end
	syncToken += 1
	local token, session = syncToken, Session
	session.Look = Look
	fire(Avatar.OnChanged, false)
	fire(Avatar.OnBusy, true)
	task.spawn(function()
		local ok, prep = pcall(Avatar.prepare, Look, session.Character)
		if token ~= syncToken or not alive() then return end
		if Session == session and session.Character.Parent then
			if not ok then
				warn("[Larpatar] " .. tostring(prep))
				Avatar.Notify("Something went wrong while loading. See the console.", "bad")
			elseif dropFailed(prep) then
				Avatar.sync() -- again, without the parts that failed
				return
			else
				local applied, problem = pcall(Avatar.apply, session.Character, Look, prep, session.Applied, false)
				if not applied then
					warn("[Larpatar] " .. tostring(problem))
					Avatar.Notify("Something went wrong while dressing. See the console.", "bad")
				end
			end
		end
		fire(Avatar.OnBusy, false)
		fire(Avatar.OnChanged, true)
	end)
end

-- Changing the look -----------------------------------------------------------------
-- Writes an item into a look table. Returns false when the type cannot be worn.
function Avatar.put(look, item)
	local typeName = Types.name(item.Type)
	local kind, slot = Types.kind(typeName)
	local entry = {
		Id = tonumber(item.Id), Name = item.Name, Type = typeName,
		BundleId = item.BundleId, BundleName = item.BundleName, Local = item.Local,
	}
	if kind == "Item" then
		for _, worn in ipairs(look.Items) do
			if worn.Id == entry.Id then return true end
		end
		table.insert(look.Items, entry)
	elseif kind == "Clothes" then
		look.Clothes[slot] = entry
	elseif kind == "Face" then
		look.Face = entry
	elseif kind == "Body" then
		look.Body[slot] = entry
	elseif kind == "Anim" then
		look.Anims[slot] = entry
	else
		return false
	end
	return true
end

function Avatar.canWear(item)
	if not Session then return false, "Your character is still loading." end
	local kind = Types.kind(Types.name(item.Type))
	if not kind or kind == "Emote" then return false, "This item type cannot be worn here." end
	local r15 = Avatar.isR15(Session.Character)
	if kind == "Anim" and not r15 then return false, "Animations need an R15 avatar." end
	if item.Local and r15 then return false, "The local pack only works on R6 avatars." end
	return true
end

function Avatar.wear(items)
	local worn, reason = 0, nil
	for _, item in ipairs(items) do
		local ok, why = Avatar.canWear(item)
		if ok and Avatar.put(Look, item) then
			worn += 1
		else
			reason = why or reason
		end
	end
	if worn == 0 then
		Avatar.Notify(reason or "Nothing here can be worn.", "bad")
		return false
	end
	Avatar.sync()
	return true
end

local function matches(entry, item)
	if item.Kind == "Bundle" then
		return entry.BundleId ~= nil and tonumber(entry.BundleId) == tonumber(item.Id)
	elseif item.Local then
		return entry.Local ~= nil and entry.Local.Bundle == item.Local.Bundle and entry.Local.Name == item.Local.Name
	end
	return entry.Id ~= nil and tonumber(entry.Id) == tonumber(item.Id)
end

function Avatar.isWorn(item)
	if not Look then return false end
	local worn = false
	Avatar.each(Look, function(entry)
		if matches(entry, item) then worn = true end
	end)
	return worn
end

function Avatar.takeOff(item)
	if not Look then return end
	Avatar.each(Look, function(entry, remove)
		if matches(entry, item) then remove() end
	end)
	Avatar.sync()
end

function Avatar.originalLook()
	local look = Avatar.emptyLook()
	for key in pairs(Session and Session.Originals or {}) do look.Kept[key] = {} end
	return look
end

function Avatar.setLook(look)
	if not Session or not look then
		Avatar.Notify("Your character is still loading.", "bad")
		return false
	end
	Look = look
	Avatar.sync()
	return true
end

-- Outfits -------------------------------------------------------------------------
-- Turns any saved outfit (v1 or v2) into a complete look table.
function Avatar.readOutfit(data)
	if type(data) ~= "table" then return nil end
	if data.Version == 2 then
		local look = Util.copy(data)
		for key, value in pairs(Avatar.emptyLook()) do
			if type(look[key]) ~= type(value) then look[key] = value end
		end
		return look
	end

	local look = Avatar.emptyLook()
	if type(data.OriginalAvatarItems) == "table" then
		for _, key in ipairs(data.OriginalAvatarItems) do look.Kept[key] = {} end
	else
		look.Kept = Avatar.originalLook().Kept
	end
	for _, accessory in ipairs(type(data.Accessories) == "table" and data.Accessories or {}) do
		if tonumber(accessory.Id) then
			table.insert(look.Items, {Id = tonumber(accessory.Id), Name = accessory.Name or "Accessory", Type = "Hat"})
		end
	end
	for kind, id in pairs(type(data.Clothes) == "table" and data.Clothes or {}) do
		if Types.ClothingClass[kind] and tonumber(id) then
			look.Clothes[kind] = {Id = tonumber(id), Name = kind, Type = kind}
		end
	end
	-- v1 crashed here when a mesh had no bundle name (it came from the real avatar).
	for _, mesh in ipairs(type(data.Meshes) == "table" and data.Meshes or {}) do
		if mesh.Bundle and mesh.Name and mesh.BodyPart and Types.SlotLabel[mesh.BodyPart] then
			look.Body[mesh.BodyPart] = {
				Name = mesh.Name, Type = mesh.BodyPart, BundleName = mesh.Bundle,
				Local = {Bundle = mesh.Bundle, Name = mesh.Name},
			}
		end
	end
	local headMesh = data.HeadMesh
	if type(headMesh) == "table" and headMesh.MeshId and headMesh.MeshId ~= "" then
		local head = Session and Session.Snapshot:FindFirstChild("Head")
		local original = head and head:FindFirstChildOfClass("SpecialMesh")
		if not original or original.MeshId ~= headMesh.MeshId then
			look.Body.Head = {Name = "Saved head", Type = "Head", Mesh = Util.copy(headMesh)}
		end
	end
	if type(data.BodyColors) == "table" then
		for _, slot in ipairs(Types.Slots) do
			local color = data.BodyColors[Types.SlotLabel[slot]] or data.BodyColors[Types.R15Parts[slot][1]]
			if type(color) == "table" and #color == 3 then look.Colors[slot] = Util.copy(color) end
		end
	end
	return look
end

-- Bundle details ----------------------------------------------------------------------
local bundleCache = {}

-- Finds the asset type of every id: one batch request, then one by one for the rest.
local function resolveTypes(ids, types)
	if #ids == 0 then return end
	local ok, batch = Util.call(AvatarEditorService,
		{"GetBatchItemDetailsAsync", "GetBatchItemDetails"}, ids, Enum.AvatarItemType.Asset)
	if ok and type(batch) == "table" then
		for _, info in ipairs(batch) do
			if info.Id and not types[info.Id] then types[info.Id] = Types.name(info.AssetType) end
		end
	end
	local jobs = {}
	for _, id in ipairs(ids) do
		if not types[id] then
			table.insert(jobs, function()
				local got, info = Util.call(MarketplaceService, {"GetProductInfoAsync", "GetProductInfo"}, id)
				if got and info then types[id] = Types.name(info.AssetTypeId) end
			end)
		end
	end
	Util.parallel(jobs, 15)
end

Avatar.resolveTypes = resolveTypes

-- Yields. Returns {Id, Name, Pieces = {{Id, Name, Type, BundleId, BundleName}}} or nil.
function Avatar.getBundle(id)
	id = tonumber(id)
	if not id then return nil end
	if bundleCache[id] then return bundleCache[id] end
	local ok, details = Util.call(AssetService, {"GetBundleDetailsAsync"}, id)
	if not ok or type(details) ~= "table" or type(details.Items) ~= "table" then return nil end

	local bundle = {Id = id, Name = details.Name or "Bundle", Pieces = {}}
	local function add(assetId, name, typeName)
		table.insert(bundle.Pieces, {
			Id = tonumber(assetId), Name = name, Type = typeName, BundleId = id, BundleName = bundle.Name,
		})
	end
	local ids, types, outfitId = {}, {}, nil
	for _, item in ipairs(details.Items) do
		if item.Type == "UserOutfit" then
			outfitId = outfitId or item.Id
		elseif item.Id then
			table.insert(ids, item.Id)
			types[item.Id] = Types.name(item.AssetType)
		end
	end
	resolveTypes(ids, types)

	local complete = true
	for _, item in ipairs(details.Items) do
		if item.Type ~= "UserOutfit" and item.Id then
			local typeName = types[item.Id]
			if not typeName then complete = false end
			if Types.kind(typeName) then add(item.Id, item.Name or typeName, typeName) end
		end
	end

	-- Some bundles only expose a finished outfit; read the parts out of that.
	if #bundle.Pieces == 0 and outfitId then
		local got, description = Util.call(Players,
			{"GetHumanoidDescriptionFromOutfitIdAsync", "GetHumanoidDescriptionFromOutfitId"}, outfitId)
		if got and description then
			complete = true
			for _, typeName in ipairs({"Head", "Torso", "LeftArm", "RightArm", "LeftLeg", "RightLeg",
				"Face", "Shirt", "Pants"}) do
				local assetId = description[typeName]
				if tonumber(assetId) and assetId > 0 then
					add(assetId, bundle.Name .. " " .. (Types.SlotLabel[typeName] or typeName), typeName)
				end
			end
			local gotList, list = pcall(function() return description:GetAccessories(true) end)
			for _, accessory in ipairs(gotList and list or {}) do
				add(accessory.AssetId, bundle.Name .. " Accessory", "Hat")
			end
		end
	end
	if complete and #bundle.Pieces > 0 then bundleCache[id] = bundle end
	return bundle
end

function Avatar.localBundles()
	local list = {}
	for _, folder in ipairs(LocalBundles and LocalBundles:GetChildren() or {}) do
		local pieces = {}
		for _, mesh in ipairs(folder:GetChildren()) do
			local slot = mesh:IsA("CharacterMesh") and mesh.BodyPart.Name or (mesh:IsA("SpecialMesh") and "Head")
			if slot then
				table.insert(pieces, {
					Name = mesh.Name, Type = slot, BundleName = folder.Name,
					Local = {Bundle = folder.Name, Name = mesh.Name},
				})
			end
		end
		if #pieces > 0 then table.insert(list, {Name = folder.Name, Pieces = pieces}) end
	end
	return list
end

-- Character lifecycle --------------------------------------------------------------------
local function registerOriginal(session, child)
	if child:GetAttribute("LarpId") or child:GetAttribute("LarpKey") then return end
	local key, kind = Avatar.originalKey(child)
	if not key then return end
	if not session.Originals[key] then
		local wasArchivable = child.Archivable
		child.Archivable = true
		local template = child:Clone()
		child.Archivable = wasArchivable
		if not template then return end
		session.Originals[key] = {Kind = kind, Template = template, Name = child.Name}
	end
	child:SetAttribute("LarpKey", key)
	if not session.Peer and not session.Known[key] then -- never seen before: wear it until the player removes it
		session.Known[key] = true
		-- Right after an outfit was loaded by itself, late parts of the real avatar must not join it.
		local dressing = session.AutoLoadedAt and os.clock() - session.AutoLoadedAt < 15
		if not dressing then Look.Kept[key] = {} end
	end
end

Avatar.registerOriginal = registerOriginal

local characterConnection
local function watchCharacter(session)
	if characterConnection then characterConnection:Disconnect() end
	-- Accessories can arrive late. Our own clones are already tagged and get skipped.
	characterConnection = globalMaid.add(session.Character.ChildAdded:Connect(function(child)
		task.wait()
		if not alive() or Session ~= session or child.Parent ~= session.Character then return end
		if child:GetAttribute("LarpId") or child:GetAttribute("LarpKey") then return end
		if Avatar.originalKey(child) then
			registerOriginal(session, child)
			Avatar.sync()
		end
	end))
end

-- The outfit marked to load by itself, or nil.
function Avatar.autoOutfit()
	for _, outfit in ipairs(SavedOutfits) do
		if type(outfit) == "table" and outfit.AutoLoad == true then return outfit end
	end
	return nil
end

local function setupCharacter(character)
	if not character then return end
	local humanoid = character:WaitForChild("Humanoid", 15)
	local head = character:WaitForChild("Head", 15)
	if not humanoid or not head or not character:WaitForChild("HumanoidRootPart", 15) then return end
	local started = os.clock()
	while not player:HasAppearanceLoaded() and os.clock() - started < 6 do task.wait(0.1) end
	task.wait(0.4)
	if not alive() or player.Character ~= character or not character.Parent then return end

	local restore = Settings.AutoLoad and Look ~= nil
	local session = {
		Version = 2, Character = character, Originals = {},
		Known = restore and Session and Session.Known or {},
		Applied = {Body = {}, Anims = {}, Colors = {}, Face = "|"},
	}
	local wasArchivable = character.Archivable
	character.Archivable = true
	session.Snapshot = character:Clone()
	character.Archivable = wasArchivable
	if not session.Snapshot then return end
	local ok, description = pcall(function() return humanoid:GetAppliedDescription() end)
	session.BaseDescription = ok and description or nil

	if not restore then Look = Avatar.emptyLook() end
	Session = session
	sharedEnv.__LarpatarSession = session
	task.spawn(Avatar.OnSession, session)
	for _, child in ipairs(character:GetChildren()) do registerOriginal(session, child) end
	-- Nothing to restore: start with the chosen outfit. Read after the session is set up,
	-- because old outfit files are compared with the real avatar.
	local auto = not restore and Avatar.autoOutfit()
	local look = auto and Avatar.readOutfit(auto.Data)
	if look then
		Look = look
		session.AutoLoadedAt = os.clock()
		Avatar.Notify("Loaded " .. tostring(auto.Name))
	end
	watchCharacter(session)
	Avatar.sync()
end

function Avatar.start()
	local old = sharedEnv.__LarpatarSession
	if type(old) == "table" and old.Version == 2 and old.Look and old.Character
		and old.Character == player.Character and old.Character.Parent then
		-- Script was run again on the same character: keep the real "original" snapshot.
		Session, Look = old, old.Look
		watchCharacter(Session)
		task.spawn(Avatar.OnSession, Session)
		Avatar.sync()
	else
		task.spawn(setupCharacter, player.Character)
	end
	globalMaid.add(player.CharacterAdded:Connect(function(character)
		if alive() then setupCharacter(character) end
	end))
end

---------------------------------------------------------------------------
-- Emote wheel
---------------------------------------------------------------------------
-- Roblox reads its emote wheel from the HumanoidDescription inside the character, so filling
-- that in on this client is enough. Settings.Wheel = {{Slot, Id, Name}, ...}; nil means the
-- player never changed anything and keeps the emotes of their real avatar.
local Emotes = {Slots = 8, OnChanged = {}}

local function emoteHumanoid()
	local character = Session and Session.Character
	return character and character.Parent and character:FindFirstChildOfClass("Humanoid") or nil
end

-- {[slot] = {Id, Name}} out of a list of {Slot, Id, Name}; skips anything odd in the file.
local function readWheel(list)
	local slots = {}
	for _, entry in ipairs(type(list) == "table" and list or {}) do
		local slot = type(entry) == "table" and tonumber(entry.Slot)
		local id = slot and tonumber(entry.Id)
		if id and id > 0 and slot >= 1 and slot <= Emotes.Slots and slot == math.floor(slot) then
			slots[slot] = {Id = id, Name = tostring(entry.Name or id)}
		end
	end
	return slots
end

-- What the wheel looks like now.
function Emotes.wheel()
	if Settings.Wheel ~= nil then return readWheel(Settings.Wheel) end
	local real = Session and Session.RealEmotes
	return readWheel(real and real.List)
end

function Emotes.slotOf(id)
	for slot, emote in pairs(Emotes.wheel()) do
		if emote.Id == tonumber(id) then return slot end
	end
	return nil
end

function Emotes.freeSlot()
	local wheel = Emotes.wheel()
	for slot = 1, Emotes.Slots do
		if not wheel[slot] then return slot end
	end
	return nil
end

-- Writes the wheel into the character. Roblox finds emotes by name, so names must differ.
function Emotes.apply()
	local humanoid = emoteHumanoid()
	local description = humanoid and Session.EmoteSource
	if not description or description.Parent ~= humanoid then return end
	local real = Session.RealEmotes
	if Settings.Wheel == nil then
		if Session.EmotesChanged then
			description:SetEmotes(real.Emotes)
			description:SetEquippedEmotes(real.Equipped)
			Session.EmotesChanged = false
		end
		Session.EmoteNames = {}
		for slot, emote in pairs(readWheel(real.List)) do Session.EmoteNames[slot] = emote.Name end
		return
	end
	local emotes, equipped, names = Util.copy(real.Emotes), {}, {}
	local wheel = Emotes.wheel()
	for slot = 1, Emotes.Slots do
		local emote = wheel[slot]
		if emote then
			local name, number = emote.Name, 1
			while emotes[name] and tonumber(emotes[name][1]) ~= emote.Id do
				number += 1
				name = emote.Name .. " " .. number
			end
			emotes[name] = {emote.Id}
			names[slot] = name
			table.insert(equipped, {Slot = slot, Name = name})
		end
	end
	description:SetEmotes(emotes)
	description:SetEquippedEmotes(equipped)
	Session.EmoteNames, Session.EmotesChanged = names, true
end

-- Puts the emotes of the real avatar back (used when unloading).
function Emotes.restore(session)
	local description, real = session.EmoteSource, session.RealEmotes
	if session.EmotesChanged and description and description.Parent and real then
		pcall(function()
			description:SetEmotes(real.Emotes)
			description:SetEquippedEmotes(real.Equipped)
		end)
	end
	session.EmoteSource, session.RealEmotes, session.EmotesChanged = nil, nil, nil
end

local function emotesChanged()
	local ok, problem = pcall(Emotes.apply)
	if not ok then
		warn("[Larpatar] emotes: " .. tostring(problem))
		Avatar.Notify("The emote wheel could not be changed.", "bad")
	end
	for _, listener in ipairs(Emotes.OnChanged) do task.spawn(listener) end
	return ok
end

local function saveWheel(slots)
	local list = {}
	for slot = 1, Emotes.Slots do
		if slots[slot] then table.insert(list, {Slot = slot, Id = slots[slot].Id, Name = slots[slot].Name}) end
	end
	Settings.Wheel = list
	Store.saveSettings()
	return emotesChanged()
end

-- Puts an emote in a slot, replacing what was there. Returns false when it cannot.
function Emotes.equip(item, slot)
	if not Session then
		Avatar.Notify("Your character is still loading.", "bad")
		return false
	elseif not Avatar.isR15(Session.Character) then
		Avatar.Notify("Emotes need an R15 avatar.", "bad")
		return false
	end
	local slots = Emotes.wheel()
	local before = Emotes.slotOf(item.Id)
	if before then slots[before] = nil end -- moving, not doubling
	slots[slot] = {Id = tonumber(item.Id), Name = tostring(item.Name)}
	return saveWheel(slots)
end

function Emotes.remove(slot)
	local slots = Emotes.wheel()
	slots[slot] = nil
	saveWheel(slots)
end

function Emotes.reset()
	Settings.Wheel = nil
	Store.saveSettings()
	emotesChanged()
end

-- Called for every new character. Yields until Roblox has added the description.
function Emotes.attach(session)
	local humanoid = session.Character:FindFirstChildOfClass("Humanoid")
	if not humanoid then return end
	local function use(description)
		if not alive() or Session ~= session or description.Parent ~= humanoid then return end
		if session.EmoteSource ~= description then
			local emotes, equipped, list = description:GetEmotes(), description:GetEquippedEmotes(), {}
			for index, entry in ipairs(equipped) do
				local name = type(entry) == "table" and entry.Name or entry
				local ids = emotes[name]
				if ids and ids[1] then
					table.insert(list, {Slot = type(entry) == "table" and entry.Slot or index, Id = ids[1], Name = name})
				end
			end
			session.EmoteSource = description
			session.RealEmotes = {Emotes = emotes, Equipped = equipped, List = list}
			session.EmotesChanged = false
		end
		emotesChanged()
	end
	-- The game can dress the character again, which brings a new description.
	globalMaid.add(humanoid.ChildAdded:Connect(function(child)
		if child:IsA("HumanoidDescription") then
			task.wait()
			use(child)
		end
	end))
	local description = humanoid:FindFirstChildOfClass("HumanoidDescription")
	if description then use(description) end
end

Avatar.OnSession = Emotes.attach

-- Yields. Returns the Animation of an emote, or nil.
function Emotes.clip(id)
	local folder = Avatar.loadAsset(id)
	return folder and folder:FindFirstChildWhichIsA("Animation", true) or nil
end

-- Plays an emote on the real character; everyone sees it, like a normal emote.
function Emotes.play(slot)
	local emote, humanoid = Emotes.wheel()[slot], emoteHumanoid()
	if not emote or not humanoid then return end
	task.spawn(function()
		local name = Session.EmoteNames and Session.EmoteNames[slot]
		local ok, played = false, false
		if name then ok, played = Util.call(humanoid, {"PlayEmoteAsync", "PlayEmote"}, name) end
		if ok and played then return end
		-- Some games replace the script that plays emotes: play the animation directly.
		local clip = Emotes.clip(emote.Id)
		local animator = humanoid:FindFirstChildOfClass("Animator")
		if not clip or not animator or not alive() then
			Avatar.Notify("Could not play " .. emote.Name, "bad")
			return
		end
		if Emotes.Track then Emotes.Track:Stop(0.2) end
		local started, track = pcall(function() return animator:LoadAnimation(clip) end)
		if not started then
			Avatar.Notify("Could not play " .. emote.Name, "bad")
			return
		end
		Emotes.Track = track
		track:Play(0.2)
		while alive() and Emotes.Track == track and track.IsPlaying and humanoid.Parent do
			if humanoid.MoveDirection.Magnitude > 0 then break end -- walking ends an emote
			task.wait(0.1)
		end
		track:Stop(0.2)
	end)
end

-- Opens Roblox's own wheel. Returns false when the game switched it off.
function Emotes.open()
	local ok, opened = pcall(function()
		if not game:GetService("StarterGui"):GetCoreGuiEnabled(Enum.CoreGuiType.EmotesMenu) then return false end
		game:GetService("GuiService"):SetEmotesMenuOpen(true)
		return true
	end)
	return ok and opened
end

---------------------------------------------------------------------------
-- Sharing looks between players who run this script
---------------------------------------------------------------------------
-- Roblox does not let one client change another, so looks travel through a public message
-- relay (ntfy.sh). Everyone in the same game server uses the same channel.
--   Sent: catalog ids, colours and studio edits. Server and player are sent as hashes.
--   Received: never trusted. Every value is checked, and an id is only loaded when Roblox
--   says it really is the kind of item it claims to be.
local Net = {
	Relay = "https://ntfy.sh/",
	Peers = {}, -- [Player] = {Token, Session, Record, Character, Busy}
	Records = {}, -- [player hash] = {Text, Data, Time}
	JoinedAt = {},
	Types = {}, -- [asset id] = type name, as told by Roblox
	Status = "Starting...",
	PollEvery = 8, RefreshEvery = 600, Expires = 1500, MaxItems = 60, MaxSize = 3800,
	NextSend = 0, NextPoll = 0, Delay = 0,
}
Net.Plain = {Data = {Items = {}, Clothes = {}, Body = {}, Colors = {}, Off = {}, Edits = {}}}
local CLOTHES = {"Shirt", "Pants", "TShirt"}

function Net.now()
	local ok, value = pcall(function() return game:GetService("Workspace"):GetServerTimeNow() end)
	return ok and value or os.time()
end

function Net.who(target)
	return Util.hash(game.JobId .. ":" .. Util.idString(target.UserId))
end

-- Packing. Lists in a fixed order, so the same look always gives the same text ------------
local function packStudio(first, studio)
	if not studio then return {first} end
	local pos, rot, color = studio.Pos or {0, 0, 0}, studio.Rot or {0, 0, 0}, studio.Color
	local out = {first, math.floor((studio.Scale or 1) * 100 + 0.5), pos[1], pos[2], pos[3], rot[1], rot[2], rot[3]}
	for index = 1, color and 3 or 0 do table.insert(out, color[index]) end
	return out
end

function Net.pack(look, session)
	local items, clothes, body, colors, off, edits = {}, {}, {}, {}, {}, {}
	for index, item in ipairs(look and look.Items or {}) do
		if index <= Net.MaxItems then table.insert(items, packStudio(item.Id, item.Studio)) end
	end
	for index, kind in ipairs(CLOTHES) do
		clothes[index] = look and look.Clothes[kind] and look.Clothes[kind].Id or 0
	end
	for index, slot in ipairs(Types.Slots) do
		local entry, rgb = look and look.Body[slot], look and look.Colors[slot]
		body[index] = entry and (entry.Id or (entry.Local and {entry.Local.Bundle, entry.Local.Name})) or 0
		colors[index] = 0
		if rgb then
			colors[index] = {math.floor(rgb[1] * 255 + 0.5), math.floor(rgb[2] * 255 + 0.5), math.floor(rgb[3] * 255 + 0.5)}
		end
	end
	for key in pairs(look and session and session.Originals or {}) do
		local kept = look.Kept[key]
		if not kept then
			table.insert(off, Util.hash(key))
		elseif type(kept) == "table" and kept.Studio then
			table.insert(edits, packStudio(Util.hash(key), kept.Studio))
		end
	end
	table.sort(off)
	table.sort(edits, function(a, b) return a[1] < b[1] end)
	return HttpService:JSONEncode({
		1, Net.who(player), items, clothes, look and look.Face and look.Face.Id or 0, body, colors, off, edits,
	})
end

-- Unpacking: anything odd is dropped --------------------------------------------------------
local function number(value, low, high, fallback)
	if type(value) ~= "number" or value ~= value then return fallback end
	return math.clamp(value, low, high)
end
local function assetId(value)
	if type(value) == "number" and value >= 1 and value < 1e15 and value == math.floor(value) then return value end
	return nil
end
local function list(value)
	return type(value) == "table" and value or {}
end
local function unpackStudio(row)
	if row[2] == nil then return nil end
	local studio = {Scale = number(row[2], 20, 300, 100) / 100, Pos = {}, Rot = {}}
	for index = 1, 3 do
		studio.Pos[index] = number(row[2 + index], -200, 200, 0)
		studio.Rot[index] = number(row[5 + index], -180, 180, 0)
	end
	if row[9] ~= nil then
		studio.Color = {number(row[9], 0, 255, 255), number(row[10], 0, 255, 255), number(row[11], 0, 255, 255)}
	end
	return studio
end

-- Returns player hash, data. Returns nil when it is not one of our messages.
function Net.unpack(text)
	local ok, raw = pcall(function() return HttpService:JSONDecode(text) end)
	if not ok or type(raw) ~= "table" or raw[1] ~= 1 or type(raw[2]) ~= "string" then return nil end
	local data = {Items = {}, Clothes = {}, Body = {}, Colors = {}, Off = {}, Edits = {}}
	local seen = {}
	for index, row in ipairs(list(raw[3])) do
		local id = assetId(list(row)[1])
		if id and not seen[id] and index <= Net.MaxItems then
			seen[id] = true
			table.insert(data.Items, {Id = id, Name = "Item", Type = "Hat", Studio = unpackStudio(row)})
		end
	end
	for index, kind in ipairs(CLOTHES) do
		local id = assetId(list(raw[4])[index])
		if id then data.Clothes[kind] = {Id = id, Name = kind, Type = kind} end
	end
	local face = assetId(raw[5])
	if face then data.Face = {Id = face, Name = "Face", Type = "Face"} end
	for index, slot in ipairs(Types.Slots) do
		local part, rgb = list(raw[6])[index], list(raw[7])[index]
		if assetId(part) then
			data.Body[slot] = {Id = part, Name = slot, Type = slot}
		elseif type(part) == "table" and type(part[1]) == "string" and type(part[2]) == "string" then
			-- Names inside the optional local pack; shown only if this player has the pack too.
			data.Body[slot] = {Name = slot, Type = slot, Local = {Bundle = part[1], Name = part[2]}}
		end
		if type(rgb) == "table" then
			data.Colors[slot] = {
				number(rgb[1], 0, 255, 255) / 255, number(rgb[2], 0, 255, 255) / 255, number(rgb[3], 0, 255, 255) / 255,
			}
		end
	end
	for _, key in ipairs(list(raw[8])) do
		if type(key) == "string" then data.Off[key] = true end
	end
	for _, row in ipairs(list(raw[9])) do
		if type(list(row)[1]) == "string" then data.Edits[row[1]] = unpackStudio(row) end
	end
	return raw[2], data
end

-- Dressing other players -----------------------------------------------------------------------
-- Yields. Takes a snapshot of someone's real avatar, once per character.
local function peerSession(target, peer)
	local character = target.Character
	if not character then return nil end
	local humanoid = character:WaitForChild("Humanoid", 10)
	local head = character:WaitForChild("Head", 10)
	if not humanoid or not head or not character:WaitForChild("HumanoidRootPart", 10) then return nil end
	local started = os.clock()
	while not target:HasAppearanceLoaded() and os.clock() - started < 6 do task.wait(0.1) end
	local old = peer.Session
	if old and old.Character == character and old.Head == head then return old end
	task.wait(0.4)
	if not alive() or target.Character ~= character or not character.Parent then return nil end

	local session = {
		Peer = true, Character = character, Head = head, Known = {},
		Originals = old and old.Character == character and old.Originals or {},
		Applied = {Body = {}, Anims = {}, Colors = {}, Face = "|"},
	}
	local wasArchivable = character.Archivable
	character.Archivable = true
	session.Snapshot = character:Clone()
	character.Archivable = wasArchivable
	if not session.Snapshot then return nil end
	local ok, description = pcall(function() return humanoid:GetAppliedDescription() end)
	session.BaseDescription = ok and description or nil
	for _, child in ipairs(character:GetChildren()) do Avatar.registerOriginal(session, child) end
	return session
end

-- Yields. Removes every id that is not what the sender says it is.
-- Returns true when Roblox did not answer for some of them, so it is worth asking again.
local function dropWrongTypes(look)
	local ids = {}
	Avatar.each(look, function(entry)
		if entry.Id and not Net.Types[entry.Id] then table.insert(ids, entry.Id) end
	end)
	Avatar.resolveTypes(ids, Net.Types)
	local unknown = false
	Avatar.each(look, function(entry, remove)
		if not entry.Id then return end
		if not Net.Types[entry.Id] then unknown = true end
		local realKind, realSlot = Types.kind(Net.Types[entry.Id])
		local kind, slot = Types.kind(entry.Type)
		if realKind ~= kind or realSlot ~= slot then remove() end
	end)
	return unknown
end

-- Remembers what a dressed player looks like, to notice when the game dresses them again.
local function remember(peer, look)
	peer.Wears, peer.Meshes = {}, {}
	for _, child in ipairs(peer.Session.Character:GetChildren()) do
		local id = child:GetAttribute("LarpId")
		if id then table.insert(peer.Wears, id) end
		for slot in pairs(look.Body) do
			if child:IsA("MeshPart") and table.find(Types.R15Parts[slot], child.Name) then
				peer.Meshes[child.Name] = child.MeshId
			end
		end
	end
end

local function stillDressed(peer)
	local character, worn = peer.Session.Character, {}
	for _, child in ipairs(character:GetChildren()) do
		local id = child:GetAttribute("LarpId")
		if id then worn[id] = true end
	end
	for _, id in ipairs(peer.Wears or {}) do
		if not worn[id] then return false end
	end
	for name, mesh in pairs(peer.Meshes or {}) do
		local part = character:FindFirstChild(name)
		if part and part.MeshId ~= mesh then return false end
	end
	return true
end

-- Something did not load: try again after 4, 8, 16... seconds, six times at most.
function Net.retry(peer)
	peer.Tries = (peer.Tries or 0) + 1
	if peer.Tries <= 6 then peer.RetryAt = os.clock() + 2 ^ (peer.Tries + 1) end
end

function Net.dress(target, record)
	local peer = Net.Peers[target]
	if not peer then
		peer = {Token = 0}
		Net.Peers[target] = peer
	end
	peer.Token += 1
	local token = peer.Token
	if peer.Record ~= record or peer.Character ~= target.Character then peer.Tries = 0 end
	peer.RetryAt = nil
	peer.Record, peer.Character, peer.Busy = record, target.Character, true

	local function current()
		return alive() and token == peer.Token and Net.Peers[target] == peer
	end
	task.spawn(function()
		local ok, problem = pcall(function()
			local session = peerSession(target, peer)
			if not current() then return end
			if not session then
				peer.Character = nil -- still loading: the next round tries again
				return
			end
			peer.Session = session
			local data, look = Util.copy(record.Data), Avatar.emptyLook()
			look.Items, look.Clothes, look.Face = data.Items, data.Clothes, data.Face
			look.Body, look.Colors = data.Body, data.Colors
			local incomplete = dropWrongTypes(look)
			local prep = Avatar.prepare(look, session.Character, session)
			if not current() or session.Character ~= target.Character then return end
			Avatar.each(look, function(entry, remove)
				if entry.Id and prep.Failed[Util.idString(entry.Id)] then
					incomplete = true
					remove()
				end
			end)
			if incomplete or prep.BodyFailed then Net.retry(peer) end
			for key in pairs(session.Originals) do
				local hash = Util.hash(key)
				if not data.Off[hash] then look.Kept[key] = {Studio = data.Edits[hash]} end
			end
			-- "Preview" mode skips animations: those already replicate through Roblox itself.
			Avatar.apply(session.Character, look, prep, session.Applied, true)
			remember(peer, look)
			if not peer.Watch or peer.Watched ~= session then
				if peer.Watch then peer.Watch:Disconnect() end
				peer.Watched = session
				peer.Watch = globalMaid.add(session.Character.ChildAdded:Connect(function(child)
					task.wait()
					if not alive() or peer.Session ~= session or child.Parent ~= session.Character then return end
					if child:GetAttribute("LarpId") or child:GetAttribute("LarpKey") then return end
					if Avatar.originalKey(child) then -- a hat that loaded late
						Avatar.registerOriginal(session, child)
						Net.dress(target, peer.Record)
					end
				end))
			end
		end)
		if not ok then
			warn("[Larpatar] could not show another player's avatar: " .. tostring(problem))
			if current() then Net.retry(peer) end
		end
		if token == peer.Token then peer.Busy = false end
	end)
end

-- Brings every other player in line with the newest message about them.
function Net.reconcile()
	local now, count = Net.now(), 0
	for hash, record in pairs(Net.Records) do
		if now - record.Time > Net.Expires then Net.Records[hash] = nil end
	end
	for _, target in ipairs(Players:GetPlayers()) do
		if target ~= player then
			local record, peer = Net.Records[Net.who(target)], Net.Peers[target]
			-- Older than their join: left over from before they left and came back.
			if record and record.Time + 10 < (Net.JoinedAt[target] or 0) then record = nil end
			if record then count += 1 end
			if not Settings.UI.SeeLooks then record = nil end
			local session = peer and peer.Session
			local moved = peer and (peer.Character ~= target.Character
				or (session ~= nil and not peer.Busy and session.Head.Parent ~= target.Character))
			if record then
				if target.Character and (not peer or peer.Record ~= record or moved) then
					Net.dress(target, record)
				elseif peer and session and not peer.Busy then
					if not peer.RetryAt and (peer.Tries or 0) <= 6 and not stillDressed(peer) then
						-- The game put their real avatar back: forget what was done and do it again.
						session.Applied = {Body = {}, Anims = {}, Colors = {}, Face = "|"}
						Net.retry(peer)
					elseif peer.RetryAt and os.clock() >= peer.RetryAt then
						Net.dress(target, record)
					end
				end
			elseif session and session.Character == target.Character and peer.Record ~= Net.Plain then
				Net.dress(target, Net.Plain)
			end
		end
	end
	Net.Users = count
end

-- Talking to the relay ---------------------------------------------------------------------------
function Net.failed(status)
	Net.Delay = math.clamp(Net.Delay * 2, 15, 120)
	Net.Status = status == 429 and "Relay is busy. Trying again soon." or "Cannot reach the relay. Trying again soon."
end

-- Runs once a second. Waits until the look has been still for a moment, then sends it.
function Net.send()
	local ui, session = Settings.UI, Avatar.session()
	local plain = Net.pack(nil, nil)
	local text = plain
	if ui.ShareLook then
		if not session then return end
		text = Net.pack(Avatar.getLook(), session)
	elseif not Net.Sent then
		return
	end
	if text ~= Net.Pending then
		Net.Pending = text
		return
	end
	local fresh = text == Net.Sent and (text == plain or os.clock() - Net.SentAt < Net.RefreshEvery)
	if text ~= Net.Sent then Net.Resends = 0 end
	-- Our own message comes back with everyone else's. If it did not, it got lost: send it again.
	if fresh and Net.PolledAt and Net.PolledAt > Net.SentAt + 15 and (Net.Resends or 0) < 3 then
		local echo = Net.Records[Net.who(player)]
		if text ~= plain and not (echo and echo.Text == text) then
			fresh = false
			Net.Resends = (Net.Resends or 0) + 1
		end
	end
	if fresh or os.clock() < Net.NextSend then return end
	if #text > Net.MaxSize then
		if Net.TooBig ~= text then Avatar.Notify("This look has too many edits to share.", "bad") end
		Net.TooBig = text
		return
	end
	Net.NextSend = os.clock() + 6
	local body, status = Util.http(Net.Relay .. Net.Topic, "POST", text)
	if body then
		Net.Sent, Net.SentAt, Net.Delay, Net.SendProblem = text, os.clock(), 0, nil
	elseif status == "unsupported" then
		Net.NextSend = math.huge
		Net.SendProblem = "Your executor cannot send data, so others cannot see you."
	else
		Net.failed(status)
		Net.NextSend = os.clock() + Net.Delay
	end
end

function Net.poll()
	if os.clock() < Net.NextPoll then return end
	Net.NextPoll = os.clock() + Net.PollEvery
	if not Settings.UI.SeeLooks or #Players:GetPlayers() < 2 then
		Net.Status = Settings.UI.SeeLooks and "Nobody else is in this server." or "Other avatars are hidden."
		return
	end
	local url = Net.Relay .. Net.Topic .. "/json?poll=1&since=" .. (Net.LastId or "25m")
	-- "nocache" means nothing to the relay. Short names do: "t" would filter by title and hide everything.
	local body, status = Util.http(url .. "&nocache=" .. math.floor(os.clock() * 1000), "GET")
	if not body then
		Net.failed(status)
		Net.NextPoll = os.clock() + Net.Delay
		return
	end
	Net.Delay, Net.Ready, Net.PolledAt = 0, true, os.clock()
	for line in body:gmatch("[^\n]+") do
		local ok, message = pcall(function() return HttpService:JSONDecode(line) end)
		if ok and type(message) == "table" and message.event == "message" and type(message.message) == "string" then
			if type(message.id) == "string" and message.id:match("^%w+$") then Net.LastId = message.id end
			local hash, data = Net.unpack(message.message)
			local sentAt = tonumber(message.time)
			if hash and sentAt then
				local known = Net.Records[hash]
				if known and known.Text == message.message then
					known.Time = sentAt -- the same look again: only proves they are still here
				else
					Net.Records[hash] = {Text = message.message, Data = data, Time = sentAt}
				end
			end
		end
	end
	Net.Status = nil
end

function Net.statusText()
	if Net.SendProblem then return Net.SendProblem end
	if Net.Status then return Net.Status end
	local count = Net.Users or 0
	local shared = Settings.UI.ShareLook and Net.Sent and "Your look is shared. " or ""
	return shared .. (count == 1 and "1 other player here uses Larpatar" or count .. " other players here use Larpatar")
end

-- Stops the script: closes the window, puts every real avatar back and stops sharing.
function Net.unload()
	Store.saveSettings()
	local session, peers = Session, Net.Peers
	local goodbye = Net.Sent and Net.Sent ~= Net.pack(nil, nil) and Net.pack(nil, nil)
	sharedEnv.__LarpatarRunGeneration += 1 -- every loop and late task checks this and stops
	local generation = sharedEnv.__LarpatarRunGeneration
	sharedEnv.__LarpatarCleanup = nil
	globalMaid.clean()

	task.spawn(function()
		if goodbye then
			task.spawn(function()
				local wait = Net.NextSend - 5 - os.clock() -- lets a message that is still on its way land first
				if wait > 0 and wait < 10 then task.wait(wait) end
				if sharedEnv.__LarpatarRunGeneration == generation then
					Util.http(Net.Relay .. Net.Topic, "POST", goodbye)
				end
			end)
		end
		if session then Emotes.restore(session) end
		local sessions, ready = {}, {}
		if session then table.insert(sessions, session) end
		for _, peer in pairs(peers) do
			if peer.Session then table.insert(sessions, peer.Session) end
		end
		for _, each in ipairs(sessions) do
			local look = Avatar.emptyLook()
			for key in pairs(each.Originals) do look.Kept[key] = {} end
			local ok, prep = pcall(Avatar.prepare, look, each.Character, each)
			if ok then table.insert(ready, {Session = each, Look = look, Prep = prep}) end
		end
		-- Started again in the meantime: the new run has taken over these avatars.
		if sharedEnv.__LarpatarRunGeneration ~= generation then return end
		for _, entry in ipairs(ready) do
			local character = entry.Session.Character
			if character.Parent then
				local ok, problem = pcall(Avatar.apply, character, entry.Look, entry.Prep, entry.Session.Applied, entry.Session.Peer)
				if not ok then warn("[Larpatar] unload: " .. tostring(problem)) end
				-- Without the tags a later run sees a normal avatar again.
				for _, child in ipairs(character:GetChildren()) do child:SetAttribute("LarpKey", nil) end
			end
		end
		sharedEnv.__LarpatarSession, sharedEnv.__LarpatarPeers = nil, nil
	end)
end

function Net.start()
	if game.JobId == "" then
		Net.Status = "Works only in online servers."
		return
	end
	Net.Topic = "larpatar_" .. Util.hash("server" .. game.JobId)
	-- Script was run again: keep the snapshots of real avatars, the characters are already dressed.
	for target, old in pairs(type(sharedEnv.__LarpatarPeers) == "table" and sharedEnv.__LarpatarPeers or {}) do
		if target.Parent and old.Session then
			Net.Peers[target] = {Token = 0, Session = old.Session, Character = old.Session.Character}
		end
	end
	sharedEnv.__LarpatarPeers = Net.Peers

	local function watch(target)
		if target == player then return end
		globalMaid.add(target.CharacterAdded:Connect(function()
			if alive() and Net.Ready then Net.reconcile() end
		end))
	end
	for _, target in ipairs(Players:GetPlayers()) do watch(target) end
	globalMaid.add(Players.PlayerAdded:Connect(function(target)
		Net.JoinedAt[target] = Net.now()
		watch(target)
	end))
	globalMaid.add(Players.PlayerRemoving:Connect(function(target)
		Net.Peers[target], Net.JoinedAt[target] = nil, nil
		Net.Records[Net.who(target)] = nil
	end))
	for _, step in ipairs({"send", "poll"}) do
		task.spawn(function()
			while alive() do
				local ok, problem = pcall(Net[step])
				if not ok then warn("[Larpatar] sharing: " .. tostring(problem)) end
				if step == "poll" and Net.Ready and alive() then
					local done, reason = pcall(Net.reconcile)
					if not done then warn("[Larpatar] sharing: " .. tostring(reason)) end
				end
				task.wait(1)
			end
		end)
	end
end

---------------------------------------------------------------------------
-- Theme
---------------------------------------------------------------------------
-- Colours are either a name from these palettes or a "#RRGGBB" text typed by the player.
local Theme = {
	C = {}, -- current values, filled by Theme.compute
	Bound = {}, -- [instance] = {property = key}
	Gradients = {}, -- [UIGradient] = {Kind, Speed, Phase}
	Backgrounds = {
		Charcoal = Color3.fromRGB(22, 23, 28), Navy = Color3.fromRGB(14, 23, 40),
		Purple = Color3.fromRGB(29, 20, 42), Forest = Color3.fromRGB(16, 31, 25),
		Slate = Color3.fromRGB(38, 44, 54), Black = Color3.fromRGB(9, 9, 11),
		Wine = Color3.fromRGB(44, 18, 28), Light = Color3.fromRGB(236, 239, 244),
	},
	Accents = {
		Blue = Color3.fromRGB(56, 132, 255), Purple = Color3.fromRGB(139, 92, 246),
		Green = Color3.fromRGB(34, 166, 99), Red = Color3.fromRGB(226, 72, 84),
		Orange = Color3.fromRGB(234, 122, 40), Pink = Color3.fromRGB(226, 84, 160),
		Cyan = Color3.fromRGB(20, 158, 178), Gold = Color3.fromRGB(201, 148, 32),
	},
	BackgroundOrder = {"Charcoal", "Black", "Slate", "Navy", "Purple", "Wine", "Forest", "Light"},
	AccentOrder = {"Blue", "Cyan", "Green", "Gold", "Orange", "Red", "Pink", "Purple"},
	Fonts = {
		Gotham = {"Gotham", "GothamBold"}, BuilderSans = {"BuilderSans", "BuilderSansBold"},
		SourceSans = {"SourceSans", "SourceSansBold"}, SciFi = {"SciFi", "SciFi"},
		Code = {"Code", "Code"}, Arcade = {"Arcade", "Arcade"},
	},
	-- One-click looks. Every preset sets the same keys, so switching never leaves leftovers.
	Presets = {
		{"Midnight", "Charcoal", "Navy", "Blue", "Purple", "Studs", 0.7, "Gotham"},
		{"Aurora", "#0B1420", "#10332C", "#1FB886", "#3B82F6", "Stars", 0.3, "Gotham"},
		{"Sunset", "#25121F", "#43201A", "#F0544F", "#F2913D", "Bands", 0.7, "Gotham"},
		{"Candy", "#2B1430", "#1C1B40", "#E85BA8", "#8673F5", "Dots", 0.4, "BuilderSans"},
		{"Ocean", "#081724", "#0B3040", "#1496C4", "#3D6BFF", "Grid", 0.5, "Gotham"},
		{"Matrix", "#060D08", "#0C2013", "#1C9C50", "#57C23C", "Grid", 0.3, "Code"},
		{"Royal", "#170F2C", "#331A4A", "#8B5CF6", "#D19A2E", "Checker", 0.6, "Gotham"},
		{"Mono", "#101012", "#1E1E22", "#6C7280", "#9AA1AE", "None", 0.5, "BuilderSans"},
		{"Daylight", "Light", "#D9E4F7", "Blue", "Purple", "Dots", 0.5, "BuilderSans"},
	},
}

function Theme.color(value, palette, fallback)
	if palette[value] then return palette[value] end
	if type(value) == "string" and value:match("^#%x%x%x%x%x%x$") then return Color3.fromHex(value:sub(2, 7)) end
	return fallback
end

local function brightness(color)
	return color.R * 0.3 + color.G * 0.59 + color.B * 0.11
end

function Theme.compute()
	local ui, c = Settings.UI, Theme.C
	local white, black = Color3.new(1, 1, 1), Color3.new(0, 0, 0)
	local bg = Theme.color(ui.BackgroundColor, Theme.Backgrounds, Theme.Backgrounds.Charcoal)
	local accent = Theme.color(ui.Accent, Theme.Accents, Theme.Accents.Blue)
	local light = brightness(bg) > 0.5
	local lift = light and black or white
	c.Bg = bg
	c.Bg2 = ui.Gradients and Theme.color(ui.BackgroundColor2, Theme.Backgrounds, bg) or bg
	c.Side = light and white or black
	c.Surface = light and white or bg:Lerp(white, 0.045)
	c.Raised = bg:Lerp(lift, 0.09)
	c.Hover = bg:Lerp(lift, 0.17)
	c.Text = light and Color3.fromRGB(24, 27, 34) or Color3.fromRGB(242, 244, 248)
	c.Muted = c.Text:Lerp(bg, ui.HighContrast and 0.28 or 0.46)
	c.Accent = accent
	c.Accent2 = ui.Gradients and Theme.color(ui.Accent2, Theme.Accents, accent) or accent
	c.AccentSoft = bg:Lerp(accent, 0.24)
	c.AccentLine = bg:Lerp(accent, 0.6)
	-- Dark text on bright accents, so button labels stay readable with any colour.
	c.OnAccent = (brightness(accent) + brightness(c.Accent2)) / 2 > 0.62 and Color3.fromRGB(20, 22, 28) or white
	c.White = white
	c.Fill = Color3.new(0.9, 0.9, 0.9) -- multiplied with the accent gradient
	c.OnDanger = white
	c.Danger = Color3.fromRGB(206, 62, 76)
	c.DangerHover = Color3.fromRGB(226, 84, 98)
	c.Good = Color3.fromRGB(34, 166, 99)
	c.Texture = bg:Lerp(lift, 0.2)

	local outline = ui.Outline
	c.Outlined = outline ~= "None"
	c.Yes = true
	c.Stroke = outline == "Accent" and bg:Lerp(accent, 0.45) or bg:Lerp(lift, outline == "Bold" and 0.3 or 0.14)
	c.StrokeSize = outline == "Bold" and 2 or 1
	c.Border = ui.AnimatedBorder

	c.Panel = math.clamp(ui.PanelOpacity, 0, 0.6)
	c.SideGlass = light and 0.45 or 0.68
	local radius = math.clamp(ui.CornerRadius, 0, 24)
	c.Radius = UDim.new(0, radius)
	c.RadiusSmall = UDim.new(0, math.min(math.floor(radius * 0.75 + 0.5), 14))
	c.RadiusWindow = UDim.new(0, radius > 0 and radius + 6 or 0)
	local font = Theme.Fonts[ui.Font] or Theme.Fonts.Gotham
	c.Font = Enum.Font[font[1]]
	c.Bold = Enum.Font[font[2]]
end
Theme.compute()

-- Every animation goes through here, so one setting can speed up or stop all motion.
function Theme.tween(instance, duration, goal, style, direction)
	local speed = Settings.UI.AnimationSpeed
	if speed <= 0 then
		for property, value in pairs(goal) do instance[property] = value end
		return
	end
	TweenService:Create(instance, TweenInfo.new(duration / speed, style or Enum.EasingStyle.Quint,
		direction or Enum.EasingDirection.Out), goal):Play()
end

-- Sets a property from the theme and remembers it, so theme changes update it live.
function Theme.paint(instance, property, key, animate)
	local bound = Theme.Bound[instance]
	if not bound then
		bound = {}
		Theme.Bound[instance] = bound
		instance.Destroying:Connect(function() Theme.Bound[instance] = nil end)
	end
	bound[property] = key
	local value = Theme.C[key]
	if animate and typeof(value) == "Color3" then
		Theme.tween(instance, 0.2, {[property] = value})
	else
		instance[property] = value
	end
end

local function gradientColors(kind)
	local c = Theme.C
	if kind == "Window" then return ColorSequence.new(c.Bg, c.Bg2) end
	if kind == "Accent" then return ColorSequence.new(c.Accent, c.Accent2) end
	if kind == "Glow" then return ColorSequence.new(c.AccentSoft, c.Surface) end
	if kind == "Shine" then
		return ColorSequence.new({
			ColorSequenceKeypoint.new(0, c.Raised), ColorSequenceKeypoint.new(0.5, c.Hover),
			ColorSequenceKeypoint.new(1, c.Raised),
		})
	end
	return ColorSequence.new({ -- "Loop": same colour on both ends
		ColorSequenceKeypoint.new(0, c.Accent), ColorSequenceKeypoint.new(0.5, c.Accent2),
		ColorSequenceKeypoint.new(1, c.Accent),
	})
end

-- Adds a themed gradient. motion: "Spin", "Sway", "Sweep" or nil for a still one.
function Theme.gradient(parent, kind, motion, rotation)
	local gradient = Instance.new("UIGradient")
	gradient.Name = "ThemeGradient"
	gradient.Color = gradientColors(kind)
	gradient.Rotation = rotation or 0
	Theme.Gradients[gradient] = {Kind = kind, Motion = motion, Rotation = rotation or 0}
	gradient.Destroying:Connect(function() Theme.Gradients[gradient] = nil end)
	gradient.Parent = parent
	return gradient
end

local gradientClock = 0
function Theme.animateGradients(dt)
	local ui = Settings.UI
	local moving = ui.Gradients and ui.MovingGradients
	if moving then gradientClock += dt * ui.GradientSpeed end
	for gradient, info in pairs(Theme.Gradients) do
		if info.Motion == "Sweep" then -- loading shimmer, always on
			gradient.Offset = Vector2.new((os.clock() * 0.9) % 2 - 1, 0)
		elseif info.Motion and moving and gradient.Enabled then
			if info.Motion == "Spin" then
				gradient.Rotation = (info.Rotation + gradientClock * 60) % 360
			else
				gradient.Offset = Vector2.new(math.sin(gradientClock * 1.6) * 0.45, 0)
			end
		end
	end
end

function Theme.refresh()
	Theme.compute()
	for instance, bound in pairs(Theme.Bound) do
		for property, key in pairs(bound) do instance[property] = Theme.C[key] end
	end
	for gradient, info in pairs(Theme.Gradients) do
		gradient.Color = gradientColors(info.Kind)
		if not (Settings.UI.Gradients and Settings.UI.MovingGradients) then
			gradient.Rotation = info.Rotation
			gradient.Offset = Vector2.zero
		end
	end
end

---------------------------------------------------------------------------
-- Custom images and sounds
---------------------------------------------------------------------------
-- Turns what the player typed into something Roblox can load:
-- an asset id, a roblox.com link, a file in the executor's workspace folder, or a direct link.
local Media = {}
local MEDIA_TYPES = {
	Image = {"png", "jpg", "jpeg", "bmp", "tga"},
	Sound = {"mp3", "ogg", "wav"},
}

local function extensionOf(text, kind)
	local extension = text:lower():gsub("[%?#].*$", ""):match("%.(%w+)$")
	return extension and table.find(MEDIA_TYPES[kind], extension) and extension or nil
end

-- Yields. Returns content, or nil and the reason.
function Media.resolve(text, kind)
	text = Util.trim(text)
	if text == "" then return nil, "Nothing typed" end
	if text:match("^rbx%w*://") then
		local inner = text:match("^rbxassetid://(%d+)$")
		if not inner then return text end
		text = inner
	end
	local id = text:match("^%d+$")
	if not id and text:lower():find("roblox.com/", 1, true) then id = text:match("id=(%d+)") or text:match("/(%d+)") end
	if id then
		if kind == "Image" then
			-- A decal id is not an image id; read the picture out of the decal.
			local folder = Avatar.loadAsset(id)
			local decal = folder and folder:FindFirstChildWhichIsA("Decal", true)
			if decal and decal.Texture ~= "" then return decal.Texture end
		end
		return "rbxassetid://" .. id
	end

	local toAsset = getcustomasset or getsynasset
	if not (toAsset and isfile) then return nil, "Your executor cannot load files. Use an asset id." end
	local file = text
	if text:match("^https?://") then
		local extension = extensionOf(text, kind)
		if not extension then
			return nil, "The link must end in ." .. table.concat(MEDIA_TYPES[kind], ", .")
		end
		local hash = 5381
		for index = 1, #text do hash = (hash * 33 + string.byte(text, index)) % 4294967296 end
		file = "Larpatar_" .. string.format("%.0f", hash) .. "." .. extension
		if not isfile(file) then
			if not writefile then return nil, "Your executor cannot save files." end
			local body, reason = Util.http(text, "GET")
			if not body or #body < 16 then
				local why = type(reason) == "number" and " (error " .. reason .. ")" or ""
				return nil, "That site refused the download" .. why .. ". Save the file in your workspace folder and type its name."
			end
			if body:sub(1, 1) == "<" or body:sub(1, 1) == "{" then return nil, "That link is a web page, not a file." end
			if body:sub(1, 4) == "RIFF" and kind == "Image" then return nil, "That image is WebP. Roblox needs PNG or JPG." end
			writefile(file, body)
		end
	elseif not extensionOf(text, kind) then
		return nil, "Use an asset id, a link, or a ." .. table.concat(MEDIA_TYPES[kind], " / .") .. " file"
	elseif not isfile(file) then
		return nil, "No file called " .. text .. " in your workspace folder."
	end
	local ok, content = pcall(toAsset, file)
	if not ok or not content then return nil, "Could not load " .. file end
	return content
end

---------------------------------------------------------------------------
-- UI building blocks
---------------------------------------------------------------------------
local UI = {Drag = nil}

-- new("Frame", {Size = ..., Theme = {BackgroundColor3 = "Surface"}}, parent)
function UI.new(className, props, parent)
	local instance = Instance.new(className)
	if instance:IsA("GuiObject") then
		instance.BorderSizePixel = 0
		if instance:IsA("GuiButton") then instance.AutoButtonColor = false end
	end
	for property, value in pairs(props or {}) do
		if property ~= "Theme" then instance[property] = value end
	end
	for property, key in pairs(props and props.Theme or {}) do Theme.paint(instance, property, key) end
	instance.Parent = parent
	return instance
end

function UI.corner(parent, key)
	return UI.new("UICorner", {Theme = {CornerRadius = key or "Radius"}}, parent)
end

function UI.stroke(parent, key, thickness)
	return UI.new("UIStroke", {
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Thickness = thickness or 1,
		Theme = thickness and {Color = key or "Stroke"}
			or {Color = key or "Stroke", Thickness = "StrokeSize", Enabled = "Outlined"},
	}, parent)
end

function UI.pad(parent, all, x)
	local y = UDim.new(0, all)
	local side = UDim.new(0, x or all)
	return UI.new("UIPadding", {PaddingTop = y, PaddingBottom = y, PaddingLeft = side, PaddingRight = side}, parent)
end

function UI.list(parent, gap, horizontal, wraps)
	return UI.new("UIListLayout", {
		Padding = UDim.new(0, gap), SortOrder = Enum.SortOrder.LayoutOrder, Wraps = wraps == true,
		FillDirection = horizontal and Enum.FillDirection.Horizontal or Enum.FillDirection.Vertical,
	}, parent)
end

function UI.label(parent, text, props)
	local label = UI.new("TextLabel", {
		BackgroundTransparency = 1, Text = text, TextSize = 13, Size = UDim2.new(1, 0, 0, 18),
		TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
		Theme = {TextColor3 = "Text", Font = "Font"},
	}, nil)
	local theme = props and props.Theme
	for property, value in pairs(props or {}) do
		if property ~= "Theme" then label[property] = value end
	end
	for property, key in pairs(theme or {}) do Theme.paint(label, property, key) end
	label.Parent = parent
	return label
end

-- Sounds. Speed changes the pitch, so a few sources give clearly different presets.
local Sounds = {
	Order = {"Classic", "Deep", "Crisp", "Soft", "Bubble", "Tick", "Thud", "Step", "Splash", "Oof", "Custom", "Off"},
	Presets = {
		Classic = {"rbxassetid://6042054037", 1}, Deep = {"rbxassetid://6042054037", 0.6},
		Crisp = {"rbxassetid://6042054037", 1.6}, Soft = {"rbxassetid://876939830", 1},
		Bubble = {"rbxassetid://876939830", 1.8}, Tick = {"rbxasset://sounds/volume_slider.ogg", 1.3},
		Thud = {"rbxasset://sounds/action_jump_land.mp3", 1}, Step = {"rbxasset://sounds/action_footsteps_plastic.mp3", 1.4},
		Splash = {"rbxasset://sounds/impact_water.mp3", 1.5}, Oof = {"rbxasset://sounds/oof.ogg", 1},
	},
	Playing = {},
}
for _, event in ipairs({"Click", "Hover", "Wear"}) do
	local name = "Larpatar" .. event .. "Sound"
	local old = SoundService:FindFirstChild(name)
	if old then old:Destroy() end
	Sounds.Playing[event] = globalMaid.add(UI.new("Sound", {Name = name, Volume = 0.3}, SoundService))
end
local clickSound, hoverSound, wearSound = Sounds.Playing.Click, Sounds.Playing.Hover, Sounds.Playing.Wear

-- Loads the chosen sound for "Click", "Hover" or "Wear". May yield for custom sounds.
function Sounds.apply(event, report)
	local ui, sound = Settings.UI, Sounds.Playing[event]
	sound.Volume = math.clamp(ui[event .. "Volume"], 0, 1)
	local choice = ui[event .. "Sound"]
	if choice ~= "Custom" then
		local preset = Sounds.Presets[choice]
		sound.SoundId = preset and preset[1] or ""
		sound.PlaybackSpeed = preset and preset[2] or 1
		return choice ~= "Off"
	end
	local wanted = ui[event .. "Custom"]
	local content, problem = Media.resolve(wanted, "Sound")
	if ui[event .. "Sound"] ~= "Custom" or ui[event .. "Custom"] ~= wanted then return false end
	sound.SoundId = content or ""
	sound.PlaybackSpeed = 1
	if not content and report then UI.toast(problem, "bad") end
	return content ~= nil
end
for event in pairs(Sounds.Playing) do task.spawn(Sounds.apply, event) end

local function play(sound)
	if Settings.UI.Sounds and sound.SoundId ~= "" then sound:Play() end
end

local KINDS = { -- normal, hover, text
	primary = {"Fill", "White", "OnAccent"},
	ghost = {"Raised", "Hover", "Text"},
	danger = {"Danger", "DangerHover", "OnDanger"},
	soft = {"AccentSoft", "Hover", "Text"},
}

-- Changes how a button looks ("primary", "ghost", "danger", "soft").
function UI.setKind(button, kind)
	if button:GetAttribute("Kind") == kind then return end
	button:SetAttribute("Kind", kind)
	Theme.paint(button, "BackgroundColor3", KINDS[kind][1])
	Theme.paint(button, "TextColor3", KINDS[kind][3])
	local gradient = button:FindFirstChildOfClass("UIGradient")
	if kind == "primary" and not gradient then gradient = Theme.gradient(button, "Accent", "Sway", 20) end
	if gradient then gradient.Enabled = kind == "primary" end
end

-- Circle that grows from the pointer when something is pressed.
function UI.ripple(button, position)
	if Settings.UI.AnimationSpeed <= 0 or not Settings.UI.Ripple then return end
	local scale = math.max(UI.Scale or 1, 0.1)
	local padding = button:FindFirstChildOfClass("UIPadding")
	local x = (position.X - button.AbsolutePosition.X) / scale - (padding and padding.PaddingLeft.Offset or 0)
	local y = (position.Y - button.AbsolutePosition.Y) / scale
	local circle = UI.new("Frame", {
		Name = "Ripple", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(6, 6),
		BackgroundTransparency = 0.65, ZIndex = 1, Theme = {BackgroundColor3 = "Text"},
	}, button)
	UI.new("UICorner", {CornerRadius = UDim.new(1, 0)}, circle)
	local reach = button.AbsoluteSize.X / scale * 2.2
	Theme.tween(circle, 0.5, {Size = UDim2.fromOffset(reach, reach), BackgroundTransparency = 1})
	task.delay(0.6 / Settings.UI.AnimationSpeed, function() circle:Destroy() end)
end

-- The caption is a separate label, because the gradient on the button would tint its own text.
local CAPTION = {"Text", "TextColor3", "TextSize", "TextXAlignment", "Font"}
function UI.button(parent, text, kind, props, onClick)
	local button = UI.new("TextButton", {
		Text = text, TextSize = 13, Size = UDim2.fromOffset(100, 32), TextTransparency = 1,
		ClipsDescendants = true, Theme = {Font = "Bold"},
	}, nil)
	for property, value in pairs(props or {}) do button[property] = value end
	UI.corner(button, "RadiusSmall")
	UI.setKind(button, kind)
	local caption = UI.new("TextLabel", {
		Name = "Caption", BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), ZIndex = 2,
		-- Buttons that grow with their text never need the "...".
		TextTruncate = button.AutomaticSize == Enum.AutomaticSize.None and Enum.TextTruncate.AtEnd or Enum.TextTruncate.None,
	}, button)
	for _, property in ipairs(CAPTION) do
		caption[property] = button[property]
		button:GetPropertyChangedSignal(property):Connect(function() caption[property] = button[property] end)
	end
	button.MouseEnter:Connect(function()
		play(hoverSound)
		Theme.paint(button, "BackgroundColor3", KINDS[button:GetAttribute("Kind")][2], true)
	end)
	button.MouseLeave:Connect(function()
		Theme.paint(button, "BackgroundColor3", KINDS[button:GetAttribute("Kind")][1], true)
	end)
	button.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			UI.ripple(button, input.Position)
		end
	end)
	button.Activated:Connect(function()
		play(clickSound)
		if onClick then onClick(button) end
	end)
	button.Parent = parent
	return button
end

function UI.popIn(object)
	local scale = object:FindFirstChildOfClass("UIScale") or UI.new("UIScale", {}, object)
	scale.Scale = 0.85
	Theme.tween(scale, 0.35, {Scale = 1}, Enum.EasingStyle.Back)
end

-- First press asks, second press within 3 seconds does it.
function UI.confirmButton(parent, text, props, onConfirm)
	local armed = 0
	return UI.button(parent, text, "ghost", props, function(button)
		if button:GetAttribute("Kind") == "danger" then
			UI.setKind(button, "ghost")
			button.Text = text
			onConfirm()
			return
		end
		armed += 1
		local mine = armed
		UI.setKind(button, "danger")
		button.Text = "Sure?"
		task.delay(3, function()
			if mine == armed and button.Parent then
				UI.setKind(button, "ghost")
				button.Text = text
			end
		end)
	end)
end

function UI.input(parent, placeholder, props)
	local box = UI.new("TextBox", {
		PlaceholderText = placeholder, Text = "", TextSize = 13, ClearTextOnFocus = false,
		TextXAlignment = Enum.TextXAlignment.Left, Size = UDim2.new(1, 0, 0, 34), ClipsDescendants = true,
		Theme = {BackgroundColor3 = "Surface", TextColor3 = "Text", PlaceholderColor3 = "Muted", Font = "Font"},
	}, nil)
	for property, value in pairs(props or {}) do box[property] = value end
	UI.corner(box, "RadiusSmall")
	UI.pad(box, 0, 10)
	local stroke = UI.stroke(box)
	box.Focused:Connect(function() Theme.paint(stroke, "Color", "Accent", true) end)
	box.FocusLost:Connect(function() Theme.paint(stroke, "Color", "Stroke", true) end)
	box.Parent = parent
	return box
end

function UI.scroll(parent, props)
	local scroll = UI.new("ScrollingFrame", {
		BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y, ScrollingDirection = Enum.ScrollingDirection.Y,
		ScrollBarThickness = 4, ScrollBarImageTransparency = 0.3, Theme = {ScrollBarImageColor3 = "Muted"},
	}, nil)
	for property, value in pairs(props or {}) do scroll[property] = value end
	scroll.Parent = parent
	return scroll
end

local function isPress(input)
	return input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch
end

-- One shared drag handler for sliders, the window and the preview camera.
function UI.draggable(object, onStart)
	object.InputBegan:Connect(function(input)
		if isPress(input) then UI.Drag = onStart(input) end
	end)
end
globalMaid.add(UserInputService.InputChanged:Connect(function(input)
	if UI.Drag and (input.UserInputType == Enum.UserInputType.MouseMovement
		or input.UserInputType == Enum.UserInputType.Touch) then
		UI.Drag(input)
	end
end))
globalMaid.add(UserInputService.InputEnded:Connect(function(input)
	if isPress(input) then UI.Drag = nil end
end))

-- options = {Label, Min, Max, Step, Get, Set}. Returns a function that re-reads the value.
function UI.slider(parent, options)
	local row = UI.new("Frame", {Size = UDim2.new(1, 0, 0, 40), BackgroundTransparency = 1}, parent)
	UI.label(row, options.Label, {Size = UDim2.new(1, -64, 0, 18), TextSize = 12, Theme = {TextColor3 = "Muted"}})
	local box = UI.input(row, "", {
		Size = UDim2.fromOffset(56, 24), Position = UDim2.new(1, -56, 0, 8),
		TextXAlignment = Enum.TextXAlignment.Center, TextSize = 12,
	})
	box:FindFirstChildOfClass("UIPadding"):Destroy()
	local hit = UI.new("TextButton", {
		Text = "", BackgroundTransparency = 1, Size = UDim2.new(1, -70, 0, 20), Position = UDim2.fromOffset(0, 18),
	}, row)
	local track = UI.new("Frame", {
		Size = UDim2.new(1, 0, 0, 4), Position = UDim2.new(0, 0, 0.5, -2), Theme = {BackgroundColor3 = "Hover"},
	}, hit)
	UI.new("UICorner", {CornerRadius = UDim.new(1, 0)}, track)
	local fill = UI.new("Frame", {Theme = {BackgroundColor3 = "Accent"}}, track)
	UI.new("UICorner", {CornerRadius = UDim.new(1, 0)}, fill)
	local knob = UI.new("Frame", {
		Size = UDim2.fromOffset(14, 14), AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundColor3 = Color3.new(1, 1, 1),
	}, track)
	UI.new("UICorner", {CornerRadius = UDim.new(1, 0)}, knob)
	UI.stroke(knob, "Accent", 2)

	local function show()
		local value = options.Get()
		local alpha = math.clamp((value - options.Min) / (options.Max - options.Min), 0, 1)
		fill.Size = UDim2.fromScale(alpha, 1)
		knob.Position = UDim2.fromScale(alpha, 0.5)
		box.Text = options.Step < 1 and string.format("%.2f", value) or tostring(math.round(value))
	end
	local function set(value)
		value = math.clamp(value, options.Min, options.Max)
		options.Set(math.round(value / options.Step) * options.Step)
		show()
	end
	UI.draggable(hit, function(input)
		local function move(current)
			local alpha = (current.Position.X - track.AbsolutePosition.X) / math.max(track.AbsoluteSize.X, 1)
			set(options.Min + (options.Max - options.Min) * math.clamp(alpha, 0, 1))
		end
		move(input)
		return move
	end)
	box.FocusLost:Connect(function()
		local typed = tonumber(box.Text)
		if typed then set(typed) else show() end
	end)
	show()
	return show
end

---------------------------------------------------------------------------
-- Window
---------------------------------------------------------------------------
local playerGui = player:WaitForChild("PlayerGui")
for _, name in ipairs({"Larpatar", "Rob's Catalog Avatar Creator"}) do
	local old = playerGui:FindFirstChild(name)
	if old then old:Destroy() end
end
local gui = globalMaid.add(UI.new("ScreenGui", {
	Name = "Larpatar", ResetOnSpawn = false, IgnoreGuiInset = true, DisplayOrder = 50,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
}, playerGui))

local WINDOW = Vector2.new(980, 600)
local window = UI.new("Frame", {
	Name = "Window", Size = UDim2.fromOffset(WINDOW.X, WINDOW.Y), Position = UDim2.fromScale(0.5, 0.5),
	AnchorPoint = Vector2.new(0.5, 0.5), Active = true, BackgroundTransparency = 1,
}, gui)
local windowScale = UI.new("UIScale", {}, window)
local windowPop = globalMaid.add(Instance.new("NumberValue")) -- 0..1, animated when opening and closing
windowPop.Value = 1

-- Stays on screen: the chosen scale is reduced automatically on small displays.
function UI.fit()
	local view = gui.AbsoluteSize
	if view.X < 1 or view.Y < 1 then return end
	local room = math.min((view.X - 16) / WINDOW.X, (view.Y - 16) / WINDOW.Y)
	UI.Scale = math.max(math.min(math.clamp(Settings.UI.Scale, 0.6, 1.4), room), 0.3)
	windowScale.Scale = math.max(UI.Scale * windowPop.Value, 0.01)
end
gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(UI.fit)
windowPop:GetPropertyChangedSignal("Value"):Connect(UI.fit)
UI.fit()

-- Soft shadow: a few large, faint layers behind the window.
for layer = 1, 5 do
	local spread = layer * 7
	local shadow = UI.new("Frame", {
		Name = "Shadow", Size = UDim2.new(1, spread * 2, 1, spread * 2), Position = UDim2.fromOffset(-spread, -spread + 8),
		BackgroundColor3 = Color3.new(0, 0, 0), BackgroundTransparency = 0.9, ZIndex = -10,
	}, window)
	UI.new("UICorner", {CornerRadius = UDim.new(0, 14 + spread)}, shadow)
end

-- Backdrop: gradient, picture and texture. A CanvasGroup clips all of it to round corners.
local Backdrop = {Time = 0, Stars = {}, Token = 0}
local backdrop = UI.new("CanvasGroup", {
	Name = "Backdrop", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ZIndex = -5,
}, window)
UI.corner(backdrop, "RadiusWindow")
-- On its own frame: a gradient on the group would also tint the picture.
Theme.gradient(UI.new("Frame", {
	Name = "Base", Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(1, 1, 1), ZIndex = 0,
}, backdrop), "Window", "Spin", 45)
local picture = UI.new("ImageLabel", {
	Name = "Picture", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromScale(1, 1),
	BackgroundTransparency = 1, ImageTransparency = 1, ZIndex = 1,
}, backdrop)
local texture = UI.new("Frame", {
	Name = "Texture", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ZIndex = 2,
}, backdrop)
UI.new("Frame", { -- darker glass strip behind the navigation
	Name = "SideGlass", Size = UDim2.new(0, 168, 1, 0), ZIndex = 3,
	Theme = {BackgroundColor3 = "Side", BackgroundTransparency = "SideGlass"},
}, backdrop)

local TILE = 48
local function tiles(build)
	for row = -1, math.ceil(WINDOW.Y / TILE) do
		for column = -1, math.ceil(WINDOW.X / TILE) do build(column * TILE, row * TILE, (row + column) % 2 == 0) end
	end
end
local function shape(x, y, width, height, round)
	local frame = UI.new("Frame", {
		Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(width, height), Theme = {BackgroundColor3 = "Texture"},
		BackgroundTransparency = Settings.UI.StudOpacity,
	}, texture)
	if round then UI.new("UICorner", {CornerRadius = UDim.new(1, 0)}, frame) end
	return frame
end

-- Each texture repeats every two tiles, so it can drift forever without a visible jump.
local TEXTURES = {
	None = function() end,
	Studs = function()
		tiles(function(x, y)
			local stud = shape(x + 12, y + 12, 24, 24, true)
			UI.new("UIStroke", {Thickness = 2, Transparency = 0.55, Theme = {Color = "Bg"}}, stud)
		end)
	end,
	Dots = function()
		tiles(function(x, y)
			shape(x + 9, y + 9, 5, 5, true)
			shape(x + 33, y + 33, 5, 5, true)
		end)
	end,
	Grid = function()
		for x = -TILE, WINDOW.X + TILE, TILE do shape(x, -TILE, 1, WINDOW.Y + TILE * 3) end
		for y = -TILE, WINDOW.Y + TILE, TILE do shape(-TILE, y, WINDOW.X + TILE * 3, 1) end
	end,
	Checker = function()
		tiles(function(x, y, even)
			if even then shape(x, y, TILE, TILE) end
		end)
	end,
	Bands = function() -- diagonal stripes made by one hard-edged gradient
		local bands = shape(-TILE * 2, -TILE * 2, WINDOW.X + TILE * 4, WINDOW.Y + TILE * 4)
		bands.BackgroundTransparency = 0
		local points, strength = {}, Settings.UI.StudOpacity
		for index = 0, 8 do
			local clear = index % 2 == 0
			table.insert(points, NumberSequenceKeypoint.new(index / 9 + (index > 0 and 0.001 or 0), clear and 1 or strength))
			table.insert(points, NumberSequenceKeypoint.new(index == 8 and 1 or (index + 1) / 9, clear and 1 or strength))
		end
		UI.new("UIGradient", {Rotation = 35, Transparency = NumberSequence.new(points)}, bands)
	end,
	Stars = function()
		for _ = 1, 70 do
			local size = math.random(2, 5)
			local star = shape(math.random(0, WINDOW.X), math.random(0, WINDOW.Y), size, size, true)
			Theme.paint(star, "BackgroundColor3", math.random() < 0.35 and "Accent2" or "Text")
			table.insert(Backdrop.Stars, {
				Frame = star, X = star.Position.X.Offset, Y = star.Position.Y.Offset, Speed = size * 5, Phase = math.random() * 6,
			})
		end
	end,
}

function UI.refreshTexture()
	for _, child in ipairs(texture:GetChildren()) do child:Destroy() end
	Backdrop.Stars = {}
	texture.Position = UDim2.new()
	local build = TEXTURES[Settings.UI.Texture] or TEXTURES.None
	build()
end

function UI.refreshPicture()
	local ui = Settings.UI
	local tile = ui.ImageFit == "Tile"
	picture.ImageTransparency = ui.Image ~= "" and math.clamp(ui.ImageTransparency, 0, 1) or 1
	picture.ScaleType = Enum.ScaleType[ui.ImageFit == "Fill" and "Crop" or ui.ImageFit]
	if tile then picture.TileSize = UDim2.fromOffset(200, 200) end
	picture.Size = UDim2.fromScale(1, 1)
	picture.Position = UDim2.fromScale(0.5, 0.5)
end

-- Loads Settings.UI.Image. Yields. Returns true when a picture was set.
function UI.loadPicture(report)
	Backdrop.Token += 1
	local token, wanted = Backdrop.Token, Settings.UI.Image
	if wanted == "" then
		picture.Image = ""
		UI.refreshPicture()
		return false
	end
	local content, problem = Media.resolve(wanted, "Image")
	if token ~= Backdrop.Token then return false end
	picture.Image = content or ""
	UI.refreshPicture()
	if not content then
		if report then UI.toast(problem, "bad") end
		return false
	end
	if report then
		local started = os.clock()
		while token == Backdrop.Token and not picture.IsLoaded and os.clock() - started < 8 do task.wait(0.2) end
		if token == Backdrop.Token and not picture.IsLoaded then
			UI.toast("Roblox would not load that image. It may be private or not an image.", "bad")
			return false
		end
	end
	return true
end
UI.refreshTexture()
task.spawn(UI.loadPicture)

-- Called every frame while the window is open.
function UI.animateBackdrop(dt)
	local ui = Settings.UI
	if ui.AnimationSpeed <= 0 then return end
	Backdrop.Time += dt
	local t = Backdrop.Time
	if ui.MovingTexture then
		if #Backdrop.Stars > 0 then
			for _, star in ipairs(Backdrop.Stars) do
				star.Frame.Position = UDim2.fromOffset(star.X, (star.Y - t * star.Speed) % (WINDOW.Y + 10) - 5)
				star.Frame.BackgroundTransparency = math.clamp(ui.StudOpacity + math.sin(t * 2 + star.Phase) * 0.3, 0, 1)
			end
		elseif ui.Texture == "Bands" then
			texture.Position = UDim2.fromOffset(math.sin(t * 0.4) * TILE, 0)
		else
			local drift = (t * 10) % TILE
			-- A checkerboard only matches itself when moved diagonally by one tile.
			texture.Position = UDim2.fromOffset(drift, drift)
		end
	end
	if ui.ImageMotion and ui.Image ~= "" then
		picture.Size = UDim2.fromScale(1.12 + math.sin(t * 0.25) * 0.05, 1.12 + math.sin(t * 0.25) * 0.05)
		picture.Position = UDim2.fromScale(0.5 + math.sin(t * 0.18) * 0.03, 0.5 + math.cos(t * 0.15) * 0.03)
	end
end

-- Outline: a plain line, plus an optional glowing border whose colours travel around it.
local outline = UI.new("Frame", {Name = "Outline", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ZIndex = 40}, window)
UI.corner(outline, "RadiusWindow")
UI.stroke(outline)
local border = UI.new("Frame", {
	Name = "Border", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ZIndex = 41, Theme = {Visible = "Border"},
}, window)
UI.corner(border, "RadiusWindow")
for _, line in ipairs({{2, 0}, {6, 0.72}}) do
	local glow = UI.new("UIStroke", {
		Thickness = line[1], Transparency = line[2], Color = Color3.new(1, 1, 1), ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	}, line[1] == 2 and border or UI.new("Frame", {Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1}, border))
	if glow.Parent ~= border then UI.corner(glow.Parent, "RadiusWindow") end
	Theme.gradient(glow, "Loop", "Spin")
end

local sidebar = UI.new("Frame", {
	Name = "Sidebar", Size = UDim2.new(0, 168, 1, 0), Active = true, BackgroundTransparency = 1,
}, window)
UI.new("Frame", {
	Size = UDim2.new(0, 1, 1, -32), Position = UDim2.new(1, -1, 0, 16), Theme = {BackgroundColor3 = "Stroke", Visible = "Outlined"},
}, sidebar)

local logo = UI.label(sidebar, "Larpatar", {
	Position = UDim2.fromOffset(20, 14), Size = UDim2.new(1, -40, 0, 28), TextSize = 23, Theme = {Font = "Bold", TextColor3 = "White"},
})
Theme.gradient(logo, "Loop", "Sway")
UI.label(sidebar, "Avatar creator", {
	Position = UDim2.fromOffset(20, 42), Size = UDim2.new(1, -40, 0, 14), TextSize = 11, Theme = {TextColor3 = "Muted"},
})
-- One highlight that slides to the open page.
local navGlow = UI.new("Frame", {
	Name = "NavGlow", Position = UDim2.fromOffset(10, 72), Size = UDim2.new(1, -20, 0, 36),
	Theme = {BackgroundColor3 = "White"},
}, sidebar)
UI.corner(navGlow, "RadiusSmall")
Theme.gradient(navGlow, "Accent", "Sway", 15)
local navHolder = UI.new("Frame", {
	BackgroundTransparency = 1, Position = UDim2.fromOffset(10, 72), Size = UDim2.new(1, -20, 1, -130), ZIndex = 2,
}, sidebar)
UI.list(navHolder, 4)
local footer = UI.label(sidebar, "", {
	Position = UDim2.new(0, 20, 1, -44), Size = UDim2.new(1, -36, 0, 30), TextSize = 11, TextWrapped = true,
	TextYAlignment = Enum.TextYAlignment.Bottom, Theme = {TextColor3 = "Muted"},
})

local header = UI.new("Frame", {
	Name = "Header", BackgroundTransparency = 1, Active = true,
	Position = UDim2.fromOffset(168, 0), Size = UDim2.fromOffset(568, 64),
}, window)
local pageTitle = UI.label(header, "", {
	Position = UDim2.fromOffset(16, 13), Size = UDim2.fromOffset(250, 22), TextSize = 18, Theme = {Font = "Bold"},
})
local pageNote = UI.label(header, "", {
	Position = UDim2.fromOffset(16, 35), Size = UDim2.fromOffset(250, 16), TextSize = 11, Theme = {TextColor3 = "Muted"},
})
local searchBox = UI.input(header, "Search...", {
	Position = UDim2.new(1, -274, 0, 15), Size = UDim2.fromOffset(216, 34), Visible = false,
})
local clearSearch = UI.button(searchBox, "×", "ghost", {
	Size = UDim2.fromOffset(20, 20), Position = UDim2.new(1, -14, 0.5, -10), TextSize = 16, Visible = false,
	BackgroundTransparency = 1,
}, function() searchBox.Text = "" end)
searchBox:GetPropertyChangedSignal("Text"):Connect(function() clearSearch.Visible = searchBox.Text ~= "" end)
local filterButton = UI.button(header, "Filter", "ghost", {
	Position = UDim2.new(1, -52, 0, 15), Size = UDim2.fromOffset(48, 34), TextSize = 12, Visible = false,
})

local pageHolder = UI.new("Frame", {
	Name = "Page", BackgroundTransparency = 1, Position = UDim2.fromOffset(184, 64), Size = UDim2.fromOffset(540, 528),
}, window)

local panel = UI.new("Frame", {
	Name = "Panel", Position = UDim2.new(1, -240, 0, 12), Size = UDim2.new(0, 228, 1, -24),
	Theme = {BackgroundColor3 = "Surface", BackgroundTransparency = "Panel"},
}, window)
UI.corner(panel)
UI.stroke(panel)

for _, handle in ipairs({sidebar, header}) do
	UI.draggable(handle, function(input)
		local start, from = input.Position, window.Position
		return function(current)
			local delta = current.Position - start
			local half = gui.AbsoluteSize / 2
			window.Position = UDim2.new(0.5, math.clamp(from.X.Offset + delta.X, -half.X, half.X),
				0.5, math.clamp(from.Y.Offset + delta.Y, -half.Y, half.Y))
		end
	end)
end

-- Show / hide. Touch devices have no keyboard, so they get a small reopen button.
local reopen = UI.button(gui, "Larpatar", "primary", {
	Size = UDim2.fromOffset(96, 40), Position = UDim2.new(0, 20, 1, -70), Visible = false,
})
UI.Open = true
function UI.setVisible(visible)
	UI.Open = visible
	reopen.Visible = not visible and UserInputService.TouchEnabled
	if visible then
		window.Visible = true
		windowPop.Value = 0.86
		Theme.tween(windowPop, 0.4, {Value = 1}, Enum.EasingStyle.Back)
		return
	end
	local speed = Settings.UI.AnimationSpeed
	Theme.tween(windowPop, 0.18, {Value = speed > 0 and 0 or 1}, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
	task.delay(speed > 0 and 0.18 / speed or 0, function()
		if not UI.Open then window.Visible = false end
	end)
end
reopen.Activated:Connect(function() UI.setVisible(true) end)
globalMaid.add(UserInputService.InputBegan:Connect(function(input)
	if input.KeyCode.Name == Settings.UI.ToggleKey and not UserInputService:GetFocusedTextBox() then
		UI.setVisible(not UI.Open)
	end
end))

-- Toasts
local toasts = UI.new("Frame", {
	BackgroundTransparency = 1, AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -24),
	Size = UDim2.fromOffset(420, 200), ZIndex = 100,
}, gui)
local toastLayout = UI.list(toasts, 8)
toastLayout.VerticalAlignment = Enum.VerticalAlignment.Bottom
toastLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
function UI.toast(text, tone)
	local bounds = game:GetService("TextService"):GetTextSize(text, 13, Theme.C.Font, Vector2.new(1000, 38))
	local toast = UI.new("CanvasGroup", {
		Size = UDim2.fromOffset(math.min(bounds.X + 36, 480), bounds.X > 440 and 54 or 38), GroupTransparency = 1,
		Theme = {BackgroundColor3 = "Raised"},
	}, toasts)
	UI.corner(toast, "RadiusSmall")
	UI.new("Frame", {
		Size = UDim2.new(0, 4, 1, 0), Theme = {BackgroundColor3 = tone == "bad" and "Danger" or "Good"},
	}, toast)
	UI.label(toast, text, {
		Position = UDim2.fromOffset(16, 0), Size = UDim2.new(1, -28, 1, 0), TextWrapped = bounds.X > 440,
	})
	UI.popIn(toast)
	Theme.tween(toast, 0.2, {GroupTransparency = 0})
	task.delay(tone == "bad" and 4.5 or 2.5, function()
		if not toast.Parent then return end
		Theme.tween(toast, 0.25, {GroupTransparency = 1})
		task.wait(0.3)
		toast:Destroy()
	end)
end
Avatar.Notify = UI.toast

---------------------------------------------------------------------------
-- 3D preview
---------------------------------------------------------------------------
local Preview = {Yaw = 0, Zoom = 1, Token = 0, TryItems = nil, TryName = nil}

UI.label(panel, "Preview", {Position = UDim2.fromOffset(14, 12), Size = UDim2.new(1, -60, 0, 20), TextSize = 14, Theme = {Font = "Bold"}})
UI.button(panel, "×", "ghost", {
	Size = UDim2.fromOffset(28, 28), Position = UDim2.new(1, -38, 0, 8), TextSize = 18,
}, function()
	UI.setVisible(false)
	if not UserInputService.TouchEnabled then UI.toast("Press " .. Settings.UI.ToggleKey .. " to open Larpatar again") end
end)

local previewGlow = UI.new("Frame", {
	Position = UDim2.fromOffset(12, 42), Size = UDim2.new(1, -24, 0, 236), BackgroundColor3 = Color3.new(1, 1, 1),
}, panel)
UI.corner(previewGlow)
UI.stroke(previewGlow)
Theme.gradient(previewGlow, "Glow", nil, 90)
local busyBar = UI.new("Frame", { -- moving line while something is loading
	Position = UDim2.fromOffset(12, 281), Size = UDim2.new(1, -24, 0, 2), BackgroundColor3 = Color3.new(1, 1, 1), Visible = false,
}, panel)
Theme.gradient(busyBar, "Loop", "Sweep")
local viewport = UI.new("ViewportFrame", {
	Position = UDim2.fromOffset(12, 42), Size = UDim2.new(1, -24, 0, 236), Active = true,
	Ambient = Color3.fromRGB(170, 170, 180), LightColor = Color3.fromRGB(255, 255, 255),
	LightDirection = Vector3.new(-0.5, -1, 0.8), BackgroundTransparency = 1,
}, panel)
UI.corner(viewport)
local previewWorld = UI.new("WorldModel", {}, viewport)
local previewCamera = UI.new("Camera", {FieldOfView = 30}, viewport)
viewport.CurrentCamera = previewCamera
local previewHint = UI.label(viewport, "Loading your avatar...", {
	Position = UDim2.new(0, 8, 1, -22), Size = UDim2.new(1, -16, 0, 16), TextSize = 11,
	TextXAlignment = Enum.TextXAlignment.Center, Theme = {TextColor3 = "Muted"},
})
local previewWear = UI.button(panel, "Wear", "primary", {
	Position = UDim2.fromOffset(12, 286), Size = UDim2.new(0.5, -16, 0, 32), Visible = false,
})
local previewCancel = UI.button(panel, "Cancel", "ghost", {
	Position = UDim2.new(0.5, 4, 0, 286), Size = UDim2.new(0.5, -16, 0, 32), Visible = false,
})

local function previewPlay(animation)
	local rig = Preview.Rig
	local humanoid = rig and rig:FindFirstChildOfClass("Humanoid")
	if not humanoid or not animation then return end
	pcall(function()
		local animator = humanoid:FindFirstChildOfClass("Animator") or UI.new("Animator", {}, humanoid)
		for _, track in ipairs(animator:GetPlayingAnimationTracks()) do track:Stop(0.1) end
		local track = animator:LoadAnimation(animation)
		track.Looped = true
		track:Play(0.1)
	end)
end
Preview.play = previewPlay

-- Rebuilds the preview rig, with the try-on items added on top of the current look.
function Preview.refresh()
	Preview.Token += 1
	local token, session = Preview.Token, Avatar.session()
	if not session or not session.Character.Parent or not Avatar.getLook() then return end
	local look = Util.copy(Avatar.getLook())
	for _, item in ipairs(Preview.TryItems or {}) do
		if Avatar.canWear(item) then Avatar.put(look, item) end
	end
	local ok, prep = pcall(Avatar.prepare, look, session.Character)
	if not ok or token ~= Preview.Token or Avatar.session() ~= session or not session.Character.Parent then return end

	local character = session.Character
	local wasArchivable = character.Archivable
	character.Archivable = true
	local rig = character:Clone()
	character.Archivable = wasArchivable
	if not rig then return end
	local animate = rig:FindFirstChild("Animate")
	local idleFolder = animate and animate:FindFirstChild("idle")
	local idle = idleFolder and idleFolder:FindFirstChildOfClass("Animation")
	if idle then idle.Parent = nil end
	for _, object in ipairs(rig:GetDescendants()) do
		if object:IsA("LuaSourceContainer") or object:IsA("Sound") or object:IsA("Tool") or object:IsA("ForceField")
			or object:IsA("LayerCollector") then
			object:Destroy()
		elseif object:IsA("BasePart") then
			object.Anchored = object.Name == "HumanoidRootPart"
			object.CanCollide = false
		end
	end
	local humanoid = rig:FindFirstChildOfClass("Humanoid")
	if humanoid then
		humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
		humanoid.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
	end
	local root = rig:FindFirstChild("HumanoidRootPart")
	if root then rig.PrimaryPart = root end
	rig:PivotTo(CFrame.new())
	if Preview.Rig then Preview.Rig:Destroy() end
	rig.Parent = previewWorld
	Preview.Rig = rig
	local applied, problem = pcall(Avatar.apply, rig, look, prep, Util.copy(session.Applied), true)
	if not applied then warn("[Larpatar] preview: " .. tostring(problem)) end

	local box, size = rig:GetBoundingBox()
	Preview.Focus = Vector3.new(0, box.Position.Y, 0)
	local fit = math.max(size.Y, math.min(size.X, size.Y * 1.4)) * 0.58
	Preview.Distance = fit / math.tan(math.rad(previewCamera.FieldOfView / 2)) + math.min(size.Z, 4) / 2
	previewHint.Text = Preview.TryName or "Drag to turn, scroll to zoom"
	Theme.paint(previewHint, "TextColor3", Preview.TryName and "Text" or "Muted")
	previewPlay(Preview.Clip or idle)
end

function Preview.try(items, name, onWear)
	Preview.TryItems, Preview.TryName, Preview.OnWear = items, name, onWear
	Preview.Clip = nil
	previewWear.Visible = items ~= nil
	previewCancel.Visible = items ~= nil
	if items then previewHint.Text = "Loading " .. name .. "..." end
	task.spawn(Preview.refresh)
end
previewWear.Activated:Connect(function()
	local items, onWear = Preview.TryItems, Preview.OnWear
	Preview.TryItems, Preview.TryName, Preview.OnWear = nil, nil, nil
	previewWear.Visible, previewCancel.Visible = false, false
	if onWear then
		onWear()
	elseif items then
		Avatar.wear(items)
	end
end)
previewCancel.Activated:Connect(function() Preview.try(nil) end)

UI.draggable(viewport, function(input)
	local x, yaw = input.Position.X, Preview.Yaw
	Preview.Held = true
	return function(current) Preview.Yaw = yaw - (current.Position.X - x) * 0.012 end
end)
viewport.InputChanged:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseWheel then
		Preview.Zoom = math.clamp(Preview.Zoom - input.Position.Z * 0.1, 0.35, 1.8)
	end
end)
globalMaid.add(RunService.RenderStepped:Connect(function(dt)
	if not window.Visible then return end
	Theme.animateGradients(dt)
	UI.animateBackdrop(dt)
	if not Preview.Focus then return end
	if not UI.Drag then Preview.Held = false end
	if not Preview.Held and not Preview.Still then Preview.Yaw += dt * 0.35 end
	-- The rig faces -Z, so yaw 0 looks at its front.
	local direction = CFrame.Angles(0, Preview.Yaw, 0) * Vector3.new(0, 0.06, -1)
	local focus = Preview.Focus
	previewCamera.CFrame = CFrame.lookAt(focus + direction * Preview.Distance * Preview.Zoom, focus)
end))

---------------------------------------------------------------------------
-- Wearing list
---------------------------------------------------------------------------
local wearingTitle = UI.label(panel, "Wearing", {Size = UDim2.new(1, -100, 0, 20), TextSize = 14, Theme = {Font = "Bold"}})
local resetLook = UI.confirmButton(panel, "Reset", {Size = UDim2.fromOffset(62, 24), TextSize = 11}, function()
	if Avatar.setLook(Avatar.originalLook()) then UI.toast("Back to your real avatar") end
end)
local wearingScroll = UI.scroll(panel, {})
UI.list(wearingScroll, 4)
UI.new("UIPadding", {PaddingRight = UDim.new(0, 8)}, wearingScroll)
local wearingEmpty = UI.label(wearingScroll, "Nothing yet. Pick something from the catalog.", {
	TextWrapped = true, Size = UDim2.new(1, 0, 0, 34), TextSize = 12, Theme = {TextColor3 = "Muted"},
})

local function layoutPanel()
	local top = previewWear.Visible and 330 or 290
	wearingTitle.Position = UDim2.fromOffset(14, top)
	resetLook.Position = UDim2.new(1, -74, 0, top - 2)
	wearingScroll.Position = UDim2.fromOffset(12, top + 28)
	wearingScroll.Size = UDim2.new(1, -16, 1, -(top + 38))
end
previewWear:GetPropertyChangedSignal("Visible"):Connect(layoutPanel)
layoutPanel()

-- Groups bundle pieces into one row, so "take off" removes the whole bundle.
local function wearingRows()
	local look, session = Avatar.getLook(), Avatar.session()
	local rows, groups = {}, {}
	if not look or not session then return rows end
	Avatar.each(look, function(entry)
		local key = entry.BundleId and ("b" .. Util.idString(entry.BundleId)) or nil
		if key and groups[key] then
			groups[key].Count += 1
			return
		end
		local row = {Name = entry.Name or "Item", Note = "Catalog", Count = 1}
		if key then
			groups[key] = row
			local target = {Kind = "Bundle", Id = entry.BundleId}
			row.Name, row.Bundle = entry.BundleName or row.Name, true
			row.Remove = function() Avatar.takeOff(target) end
		elseif entry.Mesh then
			row.Remove = function()
				look.Body.Head = nil
				Avatar.sync()
			end
		else
			row.Remove = function() Avatar.takeOff(entry) end
		end
		table.insert(rows, row)
	end)
	for key, original in pairs(session.Originals) do
		local covered = original.Kind ~= "Item" and look.Clothes[original.Kind] ~= nil
		if look.Kept[key] and not covered then
			table.insert(rows, {
				Name = original.Name, Note = "Your avatar", Count = 1,
				Remove = function()
					Avatar.getLook().Kept[key] = nil
					Avatar.sync()
				end,
			})
		end
	end
	table.sort(rows, function(a, b)
		if a.Note ~= b.Note then return a.Note == "Catalog" end
		return a.Name < b.Name
	end)
	return rows
end

local function refreshWearing()
	for _, child in ipairs(wearingScroll:GetChildren()) do
		if child:IsA("Frame") then child:Destroy() end
	end
	local rows = wearingRows()
	wearingTitle.Text = #rows > 0 and ("Wearing  " .. #rows) or "Wearing"
	wearingEmpty.Visible = #rows == 0
	for index, row in ipairs(rows) do
		local frame = UI.new("Frame", {
			Size = UDim2.new(1, 0, 0, 38), LayoutOrder = index, Theme = {BackgroundColor3 = "Raised"},
		}, wearingScroll)
		UI.corner(frame, "RadiusSmall")
		UI.label(frame, row.Name, {Position = UDim2.fromOffset(10, 4), Size = UDim2.new(1, -46, 0, 16), TextSize = 12})
		local note = row.Bundle and ("Bundle, " .. row.Count .. (row.Count == 1 and " piece" or " pieces")) or row.Note
		UI.label(frame, note, {
			Position = UDim2.fromOffset(10, 20), Size = UDim2.new(1, -46, 0, 13), TextSize = 10, Theme = {TextColor3 = "Muted"},
		})
		UI.button(frame, "×", "ghost", {
			Size = UDim2.fromOffset(26, 26), Position = UDim2.new(1, -32, 0.5, -13), TextSize = 16,
		}, row.Remove)
	end
end

---------------------------------------------------------------------------
-- Pages
---------------------------------------------------------------------------
local Pages = {}
local page -- current page: {Name, Frame, Maid, OnLook = {}, OnSearch}
local navButtons = {}

function Pages.open(name)
	local info = Pages.Info[name]
	if page then page.Maid.clean() end
	local maid = Util.maid()
	page = {Name = name, Maid = maid, OnLook = {}}
	page.Frame = maid.add(UI.new("Frame", {Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1}, pageHolder))
	pageTitle.Text, pageNote.Text = info.Title or name, info.Note or ""
	searchBox.Text = ""
	searchBox.Visible, filterButton.Visible = false, false
	Preview.Still = name == "Studio"
	if Preview.Clip then -- an animation must not keep playing on other pages
		Preview.Clip = nil
		task.spawn(Preview.refresh)
	end
	for key, button in pairs(navButtons) do
		Theme.paint(button, "TextColor3", key == name and "OnAccent" or "Muted", true)
	end
	Theme.tween(navGlow, 0.4, {Position = UDim2.fromOffset(10, 72 + (info.Index - 1) * 40)}, Enum.EasingStyle.Back)
	page.Frame.Position = UDim2.fromOffset(0, 18)
	Theme.tween(page.Frame, 0.35, {Position = UDim2.new()})
	pageTitle.Position = UDim2.fromOffset(4, 13)
	Theme.tween(pageTitle, 0.35, {Position = UDim2.fromOffset(16, 13)})
	local ok, problem = pcall(info.Build, page)
	if not ok then
		warn("[Larpatar] " .. name .. ": " .. tostring(problem))
		UI.toast(name .. " page failed: " .. tostring(problem), "bad")
	end
end

local searchToken = 0
searchBox:GetPropertyChangedSignal("Text"):Connect(function()
	searchToken += 1
	local mine, current = searchToken, page
	task.wait(0.4)
	if mine == searchToken and page == current and page and page.OnSearch then
		page.OnSearch(Util.trim(searchBox.Text))
	end
end)

-- Row of selectable chips. Returns a function to select one by index.
function Pages.chips(parent, labels, props, onSelect)
	local row = UI.new("ScrollingFrame", {
		BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 34), CanvasSize = UDim2.new(), ScrollBarThickness = 0,
		AutomaticCanvasSize = Enum.AutomaticSize.X, ScrollingDirection = Enum.ScrollingDirection.X,
	}, nil)
	for property, value in pairs(props or {}) do row[property] = value end
	UI.list(row, 6, true)
	local buttons = {}
	local function select(index)
		for i, button in ipairs(buttons) do UI.setKind(button, i == index and "primary" or "ghost") end
		onSelect(index)
	end
	for index, text in ipairs(labels) do
		local button = UI.button(row, text, "ghost", {
			Size = UDim2.fromOffset(0, 30), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = index, TextSize = 12,
		}, function() select(index) end)
		UI.pad(button, 0, 12)
		buttons[index] = button
	end
	row.Parent = parent
	return select
end

local function thumbnail(item)
	if not item.Id then return "" end
	local kind = item.Kind == "Bundle" and "BundleThumbnail" or "Asset"
	return "rbxthumb://type=" .. kind .. "&id=" .. Util.idString(item.Id) .. "&w=150&h=150"
end

local function favoriteKey(item)
	return (item.Kind == "Bundle" and "bundle" or "") .. Util.idString(item.Id)
end

function Pages.isFavorite(item)
	return Favorites[favoriteKey(item)] ~= nil
end

function Pages.toggleFavorite(item)
	local key = favoriteKey(item)
	if Favorites[key] then
		Favorites[key] = nil
	else
		Favorites[key] = {Id = item.Id, Name = item.Name, AssetType = item.Type, Kind = item.Kind, Limited = item.Limited}
	end
	Store.saveFavorites()
end

-- What an item is, in plain words: "Hair accessory", "Left Leg", "Walk animation".
function Pages.typeLabel(item)
	local name = Types.name(item.Type)
	local kind, slot = Types.kind(name)
	if kind == "Body" then return Types.SlotLabel[slot] end
	if kind == "Anim" then return Types.AnimByKey[slot].Label .. " animation" end
	if kind == "Emote" then return "Emote" end
	local base = name and name:match("^(%a+)Accessory$")
	return base and base .. " accessory" or tostring(name or "Item")
end

-- "Roblox" for limiteds made by Roblox, "UGC" for limiteds made by players, nil for the rest.
-- Old Roblox ones are marked Limited or LimitedUnique, new ones (from anyone) Collectible.
function Pages.limitedKind(info)
	local classic = info.IsLimited == true or info.IsLimitedUnique == true
	local collectible = type(info.CollectibleItemId) == "string" and info.CollectibleItemId ~= "" and not info.ItemRestrictions
	for key, value in pairs(type(info.ItemRestrictions) == "table" and info.ItemRestrictions or {}) do
		local name = value == true and tostring(key) or tostring(value)
		if name:find("Limited") then classic = true end
		if name:find("Collectible") then collectible = true end
	end
	if classic then return "Roblox" end
	if not collectible then return nil end
	local maker = tonumber(info.CreatorTargetId) or (type(info.Creator) == "table" and tonumber(info.Creator.CreatorTargetId))
	return maker == 1 and info.CreatorType ~= "Group" and "Roblox" or "UGC"
end

function Pages.limitedTag(parent, item)
	if not item.Limited then return end
	local tag = UI.new("TextLabel", {
		Name = "LimitedTag", Text = item.Limited == "UGC" and "UGC LIMITED" or "LIMITED", TextSize = 9,
		Position = UDim2.new(0, 4, 1, -19), Size = UDim2.fromOffset(item.Limited == "UGC" and 70 or 50, 15), ZIndex = 3,
		BackgroundColor3 = item.Limited == "UGC" and Color3.fromRGB(139, 92, 246) or Color3.fromRGB(214, 158, 36),
		TextColor3 = item.Limited == "UGC" and Color3.new(1, 1, 1) or Color3.fromRGB(28, 22, 8), Theme = {Font = "Bold"},
	}, parent)
	UI.new("UICorner", {CornerRadius = UDim.new(0, 4)}, tag)
end

-- Wears a whole bundle (or takes it off again).
local function wearBundle(item)
	task.spawn(function()
		local bundle = item.Pieces and item or Avatar.getBundle(item.Id)
		if not bundle or #bundle.Pieces == 0 then
			UI.toast("Could not load " .. tostring(item.Name), "bad")
		elseif Avatar.wear(bundle.Pieces) then
			UI.toast("Wearing " .. tostring(item.Name or bundle.Name))
		end
	end)
end

function Pages.isEmote(item)
	return item.Kind ~= "Bundle" and Types.kind(Types.name(item.Type)) == "Emote"
end

-- Whether it is in use, and the words for the button that changes that.
function Pages.wearState(item)
	if Pages.isEmote(item) then
		local slot = Emotes.slotOf(item.Id)
		return slot ~= nil, slot and "Remove" or "Equip"
	end
	local worn = Avatar.isWorn(item)
	return worn, worn and "Take off" or "Wear"
end

local function toggleWear(item)
	if Pages.isEmote(item) then
		Pages.toggleEmote(item)
	elseif Avatar.isWorn(item) then
		Avatar.takeOff(item)
	elseif item.Kind == "Bundle" then
		wearBundle(item)
	else
		Avatar.wear({item})
	end
end

Pages.toggleWear, Pages.thumbnail = toggleWear, thumbnail

function Pages.cardSize()
	local compact = Settings.UI.CompactCards
	local width, names = compact and 96 or 122, Settings.UI.ShowItemNames
	return Vector2.new(width, width + 40 + (names and 34 or 0))
end

function Pages.grid(parent, props)
	local scroll = UI.scroll(parent, props)
	local size = Pages.cardSize()
	UI.new("UIGridLayout", {
		CellSize = UDim2.fromOffset(size.X, size.Y), CellPadding = UDim2.fromOffset(10, 10),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, scroll)
	UI.pad(scroll, 5)
	return scroll
end

-- item = {Kind = "Asset"|"Bundle", Id, Name, Type, Note, Pieces}
function Pages.card(parent, item, order)
	local size = Pages.cardSize()
	-- The grid sizes the cell; the card inside it is free to grow and shrink.
	local cell = UI.new("Frame", {Name = "Cell", BackgroundTransparency = 1, LayoutOrder = order}, nil)
	local card = UI.new("TextButton", {
		Name = "Card", Text = "", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(1, 1), Theme = {BackgroundColor3 = "Surface", BackgroundTransparency = "Panel"},
	}, nil)
	UI.corner(card)
	local stroke = UI.stroke(card)
	local cardScale = UI.new("UIScale", {}, card)
	local imageBox = UI.new("Frame", {
		Position = UDim2.fromOffset(6, 6), Size = UDim2.fromOffset(size.X - 12, size.X - 12),
		BackgroundColor3 = Color3.new(1, 1, 1),
	}, card)
	Theme.gradient(imageBox, "Glow", nil, 90)
	UI.corner(imageBox, "RadiusSmall")
	if item.Id then
		UI.corner(UI.new("ImageLabel", {
			BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Image = thumbnail(item), ScaleType = Enum.ScaleType.Fit,
		}, imageBox), "RadiusSmall")
	else
		UI.label(imageBox, string.upper(string.sub(item.Name, 1, 1)), {
			Size = UDim2.fromScale(1, 1), TextSize = 36, TextXAlignment = Enum.TextXAlignment.Center,
			Theme = {Font = "Bold", TextColor3 = "Muted"},
		})
	end
	if Settings.UI.ShowItemNames then
		UI.label(card, item.Name, {
			Position = UDim2.fromOffset(8, size.X - 2), Size = UDim2.new(1, -16, 0, 16), TextSize = 12, Theme = {Font = "Bold"},
		})
		UI.label(card, item.Note or "", {
			Position = UDim2.fromOffset(8, size.X + 14), Size = UDim2.new(1, -16, 0, 13), TextSize = 10,
			Theme = {TextColor3 = "Muted"},
		})
	end
	local wear = UI.button(card, "Wear", "ghost", {
		Position = UDim2.new(0, 6, 1, -34), Size = UDim2.new(1, -12, 0, 28), TextSize = 12,
	}, function() toggleWear(item) end)

	if item.Id then
		local star = UI.new("ImageButton", {
			BackgroundTransparency = 1, Size = UDim2.fromOffset(22, 22), Position = UDim2.new(1, -26, 0, 4),
			ScaleType = Enum.ScaleType.Fit, ZIndex = 3,
		}, imageBox)
		local function showStar()
			star.Image = Favorites[favoriteKey(item)] and "rbxassetid://100050610003573" or "rbxassetid://105601623680776"
		end
		showStar()
		Pages.limitedTag(imageBox, item)
		star.Activated:Connect(function()
			play(clickSound)
			Pages.toggleFavorite(item)
			showStar()
			if page.Name == "Favorites" and page.Reload then page.Reload() end
		end)
	end

	local isWorn = false
	local function refresh()
		local worn, text = false, "Wear"
		if item.Id then worn, text = Pages.wearState(item) end
		wear.Text = text
		UI.setKind(wear, worn and "primary" or "ghost")
		isWorn = worn
		Theme.paint(stroke, "Color", worn and "Accent" or "Stroke")
		Theme.paint(stroke, "Enabled", worn and "Yes" or "Outlined")
	end
	refresh()
	local owner = page
	owner.OnLook[card] = refresh
	card.Destroying:Connect(function() owner.OnLook[card] = nil end)
	card.MouseEnter:Connect(function()
		play(hoverSound)
		Theme.paint(card, "BackgroundColor3", "Raised", true)
		Theme.paint(stroke, "Color", isWorn and "Accent" or "AccentLine", true)
		Theme.tween(cardScale, 0.25, {Scale = 1.035}, Enum.EasingStyle.Back)
	end)
	card.MouseLeave:Connect(function()
		Theme.paint(card, "BackgroundColor3", "Surface", true)
		Theme.paint(stroke, "Color", isWorn and "Accent" or "Stroke", true)
		Theme.tween(cardScale, 0.2, {Scale = 1})
	end)
	card.Activated:Connect(function()
		play(clickSound)
		if item.Kind == "Bundle" then
			Pages.bundle(item)
		else
			Pages.preview(item, function() return card.Parent ~= nil and page == owner end)
		end
	end)
	card.Parent = cell
	cell.Parent = parent
	if Settings.UI.AnimationSpeed > 0 then -- cards pop in one after another
		cardScale.Scale = 0.01
		task.delay((((order or 1) - 1) % 30) * 0.018 / Settings.UI.AnimationSpeed, function()
			if cell.Parent then Theme.tween(cardScale, 0.35, {Scale = 1}, Enum.EasingStyle.Back) end
		end)
	end
	return cell
end

function Pages.clearGrid(grid)
	for _, child in ipairs(grid:GetChildren()) do
		if child:IsA("GuiObject") then child:Destroy() end
	end
end

-- Shimmering placeholders while the catalog answers.
function Pages.skeletons(grid)
	for index = 1, 12 do
		local box = UI.new("Frame", {Name = "Skeleton", LayoutOrder = index, BackgroundColor3 = Color3.new(1, 1, 1)}, grid)
		UI.corner(box)
		Theme.gradient(box, "Shine", "Sweep", 15)
	end
end

-- Plays one animation piece on the preview.
function Pages.previewClip(piece, stillWanted)
	local kind, slot = Types.kind(Types.name(piece.Type))
	Preview.ClipToken = (Preview.ClipToken or 0) + 1
	local token = Preview.ClipToken
	task.spawn(function()
		local clip
		if kind == "Emote" then
			clip = Emotes.clip(piece.Id)
		else
			local clips = Avatar.loadClips(piece.Id, slot)
			local folder = clips and (clips[Types.AnimByKey[slot].Folders[1]] or select(2, next(clips)))
			clip = folder and folder[1]
		end
		if not stillWanted() or token ~= Preview.ClipToken then return end
		if clip then
			Preview.Clip = clip
			Preview.play(clip)
			previewHint.Text = piece.Name
		else
			UI.toast("Could not load " .. piece.Name, "bad")
		end
	end)
end

-- Window over the page with every piece of a bundle.
function Pages.bundle(item)
	local current = page
	if current.Overlay then current.Overlay:Destroy() end
	local overlay = current.Maid.add(UI.new("TextButton", {
		Text = "", Size = UDim2.new(1, 16, 1, 0), Position = UDim2.fromOffset(-8, 0), ZIndex = 20,
		BackgroundTransparency = 1, Theme = {BackgroundColor3 = "Bg"},
	}, current.Frame))
	UI.corner(overlay)
	Theme.tween(overlay, 0.25, {BackgroundTransparency = 0.2})
	current.Overlay = overlay
	local box = UI.new("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(440, 440),
		Active = true, Theme = {BackgroundColor3 = "Surface"},
	}, overlay)
	UI.corner(box)
	Theme.gradient(UI.new("UIStroke", {
		Thickness = 2, Color = Color3.new(1, 1, 1), ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	}, box), "Loop", "Spin")
	UI.popIn(box)
	local rowRefreshers = {}
	local function close()
		current.OnLook[overlay] = nil
		current.Overlay = nil
		overlay:Destroy()
		Preview.Clip = nil
		if Preview.TryItems then Preview.try(nil) end
	end
	overlay.Activated:Connect(close)

	UI.corner(UI.new("ImageLabel", {
		Position = UDim2.fromOffset(16, 16), Size = UDim2.fromOffset(84, 84), Image = thumbnail(item),
		ScaleType = Enum.ScaleType.Fit, Theme = {BackgroundColor3 = "Raised"},
	}, box), "RadiusSmall")
	UI.label(box, item.Name, {
		Position = UDim2.fromOffset(114, 18), Size = UDim2.new(1, -164, 0, 22), TextSize = 16, Theme = {Font = "Bold"},
	})
	local status = UI.label(box, "Loading pieces...", {
		Position = UDim2.fromOffset(114, 40), Size = UDim2.new(1, -164, 0, 16), TextSize = 12, Theme = {TextColor3 = "Muted"},
	})
	UI.button(box, "×", "ghost", {Size = UDim2.fromOffset(28, 28), Position = UDim2.new(1, -40, 0, 14), TextSize = 18}, close)
	local wearAll = UI.button(box, "Wear everything", "primary", {
		Position = UDim2.fromOffset(114, 66), Size = UDim2.fromOffset(150, 34), Visible = false,
	})
	local list = UI.scroll(box, {Position = UDim2.fromOffset(16, 114), Size = UDim2.new(1, -24, 1, -126)})
	UI.list(list, 6)
	UI.new("UIPadding", {PaddingRight = UDim.new(0, 10)}, list)

	current.OnLook[overlay] = function()
		for _, refresh in ipairs(rowRefreshers) do refresh() end
	end

	task.spawn(function()
		local bundle = item.Pieces and item or Avatar.getBundle(item.Id)
		if not overlay.Parent then return end
		if not bundle or #bundle.Pieces == 0 then
			status.Text = "This bundle could not be loaded. Close it and try again."
			return
		end
		local count = #bundle.Pieces
		status.Text = count .. (count == 1 and " piece" or " pieces")
		wearAll.Visible = true
		wearAll.Activated:Connect(function()
			if item.Id and Avatar.isWorn(item) then
				Avatar.takeOff(item)
			elseif Avatar.wear(bundle.Pieces) then
				UI.toast("Wearing " .. item.Name)
			end
		end)
		table.insert(rowRefreshers, function()
			local worn = item.Id ~= nil and Avatar.isWorn(item)
			wearAll.Text = worn and "Take off" or "Wear everything"
			UI.setKind(wearAll, worn and "ghost" or "primary")
		end)

		for index, piece in ipairs(bundle.Pieces) do
			local kind, slot = Types.kind(Types.name(piece.Type))
			local row = UI.new("Frame", {
				Size = UDim2.new(1, 0, 0, 46), LayoutOrder = index, Theme = {BackgroundColor3 = "Raised"},
			}, list)
			UI.corner(row, "RadiusSmall")
			UI.new("ImageLabel", {
				BackgroundTransparency = 1, Position = UDim2.fromOffset(6, 5), Size = UDim2.fromOffset(36, 36),
				Image = thumbnail(piece), ScaleType = Enum.ScaleType.Fit,
			}, row)
			UI.label(row, piece.Name, {Position = UDim2.fromOffset(50, 7), Size = UDim2.new(1, -220, 0, 16)})
			local label = kind == "Body" and Types.SlotLabel[slot]
				or kind == "Anim" and (Types.AnimByKey[slot].Label .. " animation")
				or kind == "Item" and "Accessory" or kind == "Emote" and "Emote" or tostring(piece.Type)
			UI.label(row, label, {
				Position = UDim2.fromOffset(50, 24), Size = UDim2.new(1, -220, 0, 14), TextSize = 11, Theme = {TextColor3 = "Muted"},
			})
			UI.button(row, "Preview", "ghost", {
				Size = UDim2.fromOffset(72, 30), Position = UDim2.new(1, -156, 0.5, -15), TextSize = 12,
			}, function()
				if kind ~= "Anim" and kind ~= "Emote" then
					Preview.try({piece}, piece.Name)
					return
				end
				Pages.previewClip(piece, function() return overlay.Parent ~= nil end)
			end)
			local wear = UI.button(row, "Wear", "primary", {
				Size = UDim2.fromOffset(72, 30), Position = UDim2.new(1, -78, 0.5, -15), TextSize = 12,
			}, function() toggleWear(piece) end)
			table.insert(rowRefreshers, function()
				local worn, text = Pages.wearState(piece)
				wear.Text = text
				UI.setKind(wear, worn and "ghost" or "primary")
			end)
		end
		for _, refresh in ipairs(rowRefreshers) do refresh() end
		if #bundle.Pieces > 0 and Types.kind(Types.name(bundle.Pieces[1].Type)) ~= "Anim" then
			Preview.try(bundle.Pieces, item.Name, function()
				if Avatar.wear(bundle.Pieces) then UI.toast("Wearing " .. item.Name) end
			end)
		end
	end)
end

---------------------------------------------------------------------------
-- Top of the Emotes page: the eight slots of the wheel
---------------------------------------------------------------------------
local WHEEL_HEIGHT = 116

-- Equips into the picked slot, else the first free one. With a full wheel a slot must be picked.
function Pages.toggleEmote(item)
	local slot = Emotes.slotOf(item.Id)
	if slot then
		Emotes.remove(slot)
		return
	end
	slot = Emotes.Picked or Emotes.freeSlot()
	if not slot then
		UI.toast("Your wheel is full. Pick a slot on the Emotes page to replace it.", "bad")
		return
	end
	local old = Emotes.wheel()[slot]
	if Emotes.equip(item, slot) then
		UI.toast(old and (item.Name .. " replaced " .. old.Name) or (item.Name .. " is in slot " .. slot))
		Emotes.Picked = nil
		for _, listener in ipairs(Emotes.OnChanged) do task.spawn(listener) end
	end
end

local function wheelStrip(current)
	local strip = UI.new("Frame", {
		Name = "Wheel", BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, WHEEL_HEIGHT),
	}, current.Frame)
	local width, gap = 58, 8
	local boxes = {}
	local label = UI.label(strip, "", {
		Position = UDim2.fromOffset(4, 72), Size = UDim2.new(1, -330, 0, 30), TextSize = 12, TextWrapped = true,
	})
	local buttons = {}
	local function show()
		if not strip.Parent then return end
		local wheel, picked = Emotes.wheel(), Emotes.Picked
		for slot, box in ipairs(boxes) do
			local emote = wheel[slot]
			box.Image.Image = emote and Pages.thumbnail(emote) or ""
			box.Number.Visible = emote == nil
			Theme.paint(box.Stroke, "Color", slot == picked and "Accent" or "Stroke")
			Theme.paint(box.Stroke, "Enabled", slot == picked and "Yes" or "Outlined")
			Theme.paint(box.Button, "BackgroundColor3", slot == picked and "AccentSoft" or "Surface", true)
		end
		local emote = picked and wheel[picked]
		if not picked then
			label.Text = "Click a slot to replace it, or just press Equip below."
		elseif emote then
			label.Text = "Slot " .. picked .. ": " .. emote.Name .. ". Equip below to replace it."
		else
			label.Text = "Slot " .. picked .. " is empty. Press Equip on an emote below."
		end
		buttons.Play.Visible, buttons.Remove.Visible = emote ~= nil and emote ~= false, emote ~= nil and emote ~= false
	end
	for slot = 1, Emotes.Slots do
		local button = UI.new("TextButton", {
			Name = "Slot", Text = "", Position = UDim2.fromOffset(3 + (slot - 1) * (width + gap), 4),
			Size = UDim2.fromOffset(width, width), Theme = {BackgroundColor3 = "Surface"},
		}, strip)
		UI.corner(button, "RadiusSmall")
		local number = UI.label(button, tostring(slot), {
			Size = UDim2.fromScale(1, 1), TextSize = 18, TextXAlignment = Enum.TextXAlignment.Center,
			Theme = {Font = "Bold", TextColor3 = "Muted"},
		})
		boxes[slot] = {
			Button = button, Number = number, Stroke = UI.stroke(button),
			Image = UI.new("ImageLabel", {
				BackgroundTransparency = 1, Position = UDim2.fromOffset(3, 3), Size = UDim2.new(1, -6, 1, -6),
				ScaleType = Enum.ScaleType.Fit,
			}, button),
		}
		button.MouseEnter:Connect(function() play(hoverSound) end)
		button.Activated:Connect(function()
			play(clickSound)
			Emotes.Picked = Emotes.Picked ~= slot and slot or nil
			show()
		end)
	end
	local function action(text, x, size, press)
		return UI.button(strip, text, "ghost", {
			Position = UDim2.new(1, x, 0, 73), Size = UDim2.fromOffset(size, 28), TextSize = 11,
		}, press)
	end
	buttons.Play = action("Play", -318, 52, function()
		if Emotes.Picked then Emotes.play(Emotes.Picked) end
	end)
	buttons.Remove = action("Remove", -260, 64, function()
		if Emotes.Picked then Emotes.remove(Emotes.Picked) end
	end)
	action("Open wheel", -190, 84, function()
		if Emotes.open() then
			UI.setVisible(false)
		else
			UI.toast("This game turned the emote wheel off. Pick a slot and press Play instead.", "bad")
		end
	end)
	UI.confirmButton(strip, "Real emotes", {
		Position = UDim2.new(1, -100, 0, 73), Size = UDim2.fromOffset(88, 28), TextSize = 11,
	}, function()
		Emotes.reset()
		UI.toast("Your own emotes are back")
	end)
	show()
	current.ShowWheel = show
end

table.insert(Emotes.OnChanged, function()
	if not page then return end
	if page.ShowWheel then page.ShowWheel() end
	for _, refresh in pairs(page.OnLook) do refresh() end
end)

---------------------------------------------------------------------------
-- Catalog pages (accessories, clothing, bundles, animations)
---------------------------------------------------------------------------
-- The old names "BestSelling" and "MostPopular" do not exist in Roblox, so sorting never worked.
local SORTS = {
	{"Relevance", "Relevance"}, {"Best selling", "Bestselling"}, {"Most favorited", "MostFavorited"},
	{"Newest", "RecentlyCreated"}, {"Price: low", "PriceLowToHigh"}, {"Price: high", "PriceHighToLow"},
}
local Filters = {Sort = 1, Show = 1, OffSale = false, Creator = ""}
local SHOWS = {{"All items"}, {"All limiteds", Limited = "Any"}, {"UGC limiteds", Limited = "UGC"}, {"Roblox limiteds", Limited = "Roblox"}}

local CATALOG = {
	Accessories = {
		{"All", Assets = {"Hat", "HairAccessory", "FaceAccessory", "NeckAccessory", "ShoulderAccessory",
			"FrontAccessory", "BackAccessory", "WaistAccessory"}},
		{"Hats", Assets = {"Hat"}}, {"Hair", Assets = {"HairAccessory"}}, {"Face", Assets = {"FaceAccessory"}},
		{"Neck", Assets = {"NeckAccessory"}}, {"Shoulder", Assets = {"ShoulderAccessory"}},
		{"Front", Assets = {"FrontAccessory"}}, {"Back", Assets = {"BackAccessory"}},
		{"Waist", Assets = {"WaistAccessory"}},
	},
	Clothing = {
		{"Shirts", Assets = {"Shirt"}}, {"Pants", Assets = {"Pants"}}, {"T-Shirts", Assets = {"TShirt"}},
		{"Jackets", Assets = {"JacketAccessory"}}, {"Sweaters", Assets = {"SweaterAccessory"}},
		{"3D Tops", Assets = {"ShirtAccessory", "TShirtAccessory"}},
		{"3D Pants", Assets = {"PantsAccessory", "ShortsAccessory"}}, {"Skirts", Assets = {"DressSkirtAccessory"}},
	},
	Bundles = {
		{"All", Bundles = {"BodyParts", "DynamicHead", "DynamicHeadAvatar", "Shoes"}},
		{"Characters", Bundles = {"BodyParts", "DynamicHeadAvatar"}}, {"Heads", Bundles = {"DynamicHead"}},
		{"Shoes", Bundles = {"Shoes"}}, {"Faces", Assets = {"Face"}}, {"Local pack", LocalPack = true},
	},
	Animations = {{"Packs", Bundles = {"Animations"}}},
	Emotes = {{"Emotes", Assets = {"EmoteAnimation"}}},
}

local function searchCatalog(tab, query)
	local params = CatalogSearchParams.new()
	params.SearchKeyword = query
	local enumType = tab.Bundles and Enum.BundleType or Enum.AvatarAssetType
	local list = {}
	for _, name in ipairs(tab.Bundles or tab.Assets) do
		pcall(function() table.insert(list, enumType[name]) end)
	end
	if tab.Bundles then params.BundleTypes = list else params.AssetTypes = list end
	pcall(function() params.SortType = Enum.CatalogSortType[SORTS[Filters.Sort][2]] end)
	pcall(function() params.IncludeOffSale = Filters.OffSale end)
	pcall(function() params.Limit = 30 end)
	local limited = SHOWS[Filters.Show].Limited
	if limited then pcall(function() params.SalesTypeFilter = Enum.SalesTypeFilter.Collectibles end) end
	local creator = limited == "Roblox" and "Roblox" or Filters.Creator
	if creator ~= "" then pcall(function() params.CreatorName = creator end) end
	return Util.call(AvatarEditorService, {"SearchCatalogAsync", "SearchCatalog"}, params)
end

local function robux(amount)
	local text, changed = string.format("%.0f", amount), 1
	while changed > 0 do text, changed = text:gsub("^(%d+)(%d%d%d)", "%1,%2") end
	return "R$ " .. text
end

function Pages.priceText(info)
	-- Sold out limiteds have price 0; what counts is the cheapest one a player sells.
	if info.HasResellers then
		local resale = tonumber(info.LowestResalePrice) or 0
		if resale <= 0 then resale = tonumber(info.LowestPrice) or 0 end
		if resale > 0 then return robux(resale) end
	end
	local price = tonumber(info.Price) or tonumber(info.LowestPrice)
	local status = info.PriceStatus and tostring(info.PriceStatus)
	if price == 0 then return status and status ~= "" and status or "Free" end
	if price then return robux(price) end
	return status or "Off sale"
end

local function buildFilters(current, reload)
	local popup = current.Maid.add(UI.new("Frame", {
		Size = UDim2.fromOffset(264, 318), Position = UDim2.new(1, -264, 0, 0), Visible = false, Active = true,
		ZIndex = 30, Theme = {BackgroundColor3 = "Surface"},
	}, current.Frame))
	UI.corner(popup)
	UI.stroke(popup)
	UI.pad(popup, 14)
	UI.label(popup, "Sort by", {TextSize = 11, Size = UDim2.new(1, 0, 0, 14), Theme = {TextColor3 = "Muted"}})
	local sortBox = UI.new("Frame", {
		BackgroundTransparency = 1, Position = UDim2.fromOffset(0, 18), Size = UDim2.new(1, 0, 0, 96),
	}, popup)
	UI.new("UIGridLayout", {
		CellSize = UDim2.new(0.5, -3, 0, 28), CellPadding = UDim2.fromOffset(6, 6), SortOrder = Enum.SortOrder.LayoutOrder,
	}, sortBox)
	local sortButtons = {}
	local function showSort()
		for index, button in ipairs(sortButtons) do UI.setKind(button, index == Filters.Sort and "primary" or "ghost") end
	end
	for index, sort in ipairs(SORTS) do
		sortButtons[index] = UI.button(sortBox, sort[1], "ghost", {LayoutOrder = index, TextSize = 12}, function()
			Filters.Sort = index
			showSort()
			reload()
		end)
	end
	showSort()
	UI.label(popup, "Show", {
		TextSize = 11, Position = UDim2.fromOffset(0, 122), Size = UDim2.new(1, 0, 0, 14), Theme = {TextColor3 = "Muted"},
	})
	local showBox = UI.new("Frame", {
		BackgroundTransparency = 1, Position = UDim2.fromOffset(0, 140), Size = UDim2.new(1, 0, 0, 62),
	}, popup)
	UI.new("UIGridLayout", {
		CellSize = UDim2.new(0.5, -3, 0, 28), CellPadding = UDim2.fromOffset(6, 6), SortOrder = Enum.SortOrder.LayoutOrder,
	}, showBox)
	local showButtons, creator = {}, nil
	local function showShow()
		for index, button in ipairs(showButtons) do UI.setKind(button, index == Filters.Show and "primary" or "ghost") end
		-- The button stays lit while something is filtered, so missing items are no surprise.
		UI.setKind(filterButton, (Filters.Show > 1 or Filters.Creator ~= "") and "primary" or "ghost")
	end
	for index, entry in ipairs(SHOWS) do
		showButtons[index] = UI.button(showBox, entry[1], "ghost", {LayoutOrder = index, TextSize = 12}, function()
			Filters.Show = index
			if entry.Limited == "Roblox" then -- the creator is Roblox, so a typed one makes no sense
				Filters.Creator = ""
				creator.Text = ""
			end
			showShow()
			reload()
		end)
	end
	showShow()
	creator = UI.input(popup, "Creator name", {
		Position = UDim2.fromOffset(0, 212), Size = UDim2.new(1, 0, 0, 32), Text = Filters.Creator,
	})
	creator.FocusLost:Connect(function()
		local value = Util.trim(creator.Text)
		if value ~= Filters.Creator then
			Filters.Creator = value
			if value ~= "" and SHOWS[Filters.Show].Limited == "Roblox" then Filters.Show = 2 end
			showShow()
			reload()
		end
	end)
	local offSale
	local function showOffSale()
		offSale.Text = Filters.OffSale and "Off sale items: shown" or "Off sale items: hidden"
		UI.setKind(offSale, Filters.OffSale and "primary" or "ghost")
	end
	offSale = UI.button(popup, "", "ghost", {
		Position = UDim2.fromOffset(0, 254), Size = UDim2.new(1, 0, 0, 32), TextSize = 12,
	}, function()
		Filters.OffSale = not Filters.OffSale
		showOffSale()
		reload()
	end)
	showOffSale()
	filterButton.Visible = true
	current.Maid.add(filterButton.Activated:Connect(function()
		popup.Visible = not popup.Visible
		if popup.Visible then UI.popIn(popup) end
	end))
end

-- header = {Height, Build}: extra controls above the results.
local function catalogPage(tabs, header)
	return function(current)
		local frame, query, tab = current.Frame, "", tabs[1]
		local hasChips = #tabs > 1
		local top = (hasChips and 42 or 0) + (header and header.Height or 0)
		if header then header.Build(current) end
		local grid = Pages.grid(frame, {Position = UDim2.fromOffset(0, top), Size = UDim2.new(1, 0, 1, -top)})
		local message = UI.label(frame, "", {
			Position = UDim2.new(0, 40, 0.42, 0), Size = UDim2.new(1, -80, 0, 44), TextSize = 14, TextWrapped = true,
			TextXAlignment = Enum.TextXAlignment.Center, Theme = {TextColor3 = "Muted"},
		})
		local retry = UI.button(frame, "Try again", "primary", {
			Position = UDim2.new(0.5, -55, 0.42, 52), Size = UDim2.fromOffset(110, 32), Visible = false,
		})

		local token, loading, pages, seen, count = 0, false, nil, {}, 0
		local function addCard(item)
			local key = favoriteKey(item)
			if seen[key] then return end
			seen[key] = true
			count += 1
			Pages.card(grid, item, count)
		end
		local function addResults(results)
			for _, info in ipairs(results) do
				local id, limited = tonumber(info.Id), Pages.limitedKind(info)
				local wanted = SHOWS[Filters.Show].Limited
				if id and id > 0 and (not wanted or limited == wanted or (limited and wanted == "Any")) then
					addCard({
						Kind = tab.Bundles and "Bundle" or "Asset", Id = id, Name = tostring(info.Name or id),
						Type = not tab.Bundles and (Types.name(info.AssetType) or tab.Assets[1]) or nil,
						Note = Pages.priceText(info), Limited = limited,
					})
				end
			end
		end

		local load
		local function needsMore()
			return grid.CanvasPosition.Y + grid.AbsoluteWindowSize.Y > grid.AbsoluteCanvasSize.Y - 300
		end
		-- first = true starts a new search, otherwise the next page is added.
		load = function(first)
			if first then
				token += 1
				pages, seen, count, loading = nil, {}, 0, false
			Pages.clearGrid(grid)
				grid.CanvasPosition = Vector2.zero
				retry.Visible = false
				message.Text = ""
				Pages.skeletons(grid)
			end
			if loading or (not first and (not pages or pages.IsFinished)) then return end
			loading = true
			local mine = token
			task.spawn(function()
				local ok, result
				if first then
					ok, result = searchCatalog(tab, query)
				else
					ok, result = Util.call(pages, {"AdvanceToNextPageAsync"})
				end
				if mine ~= token or not frame.Parent then return end
				if first then
					Pages.clearGrid(grid)
					if ok then pages = result end
				end
				-- A failed page turn must not add the old page again (that caused endless duplicates).
				local results
				if ok and pages then
					local got, list = pcall(function() return pages:GetCurrentPage() end)
					results = got and list or nil
				end
				if results then
					addResults(results)
				elseif not first then
					task.wait(2) -- most likely rate limited
					if mine ~= token then return end
				end
				loading = false
				if count > 0 then
					message.Text = ""
				elseif results and (pages.IsFinished or #results == 0) then
					message.Text = query ~= "" and ("Nothing found for \"" .. query .. "\"") or "Nothing found"
				elseif results then
					message.Text = "Searching..."
				elseif not results then
					message.Text = "The catalog did not answer."
					retry.Visible = true
					return
				end
				task.wait()
				if mine == token and frame.Parent and needsMore() then load(false) end
			end)
		end

		local function loadLocal()
			token += 1
			pages, seen, count, loading = nil, {}, 0, false
			Pages.clearGrid(grid)
			retry.Visible = false
			message.Text = "Loading..."
			local mine = token
			local ready = Avatar.waitForLocalPack(10)
			if mine ~= token or not frame.Parent then return end
			if not ready then
				message.Text = "RBundles.rbxmx is taking too long to load."
				retry.Visible = true
				return
			end
			for _, bundle in ipairs(Avatar.localBundles()) do
				if query == "" or bundle.Name:lower():find(query:lower(), 1, true) then
					count += 1
					Pages.card(grid, {Kind = "Bundle", Name = bundle.Name, Pieces = bundle.Pieces, Note = "Local, R6"}, count)
				end
			end
			message.Text = count == 0 and "No bundles. Put RBundles.rbxmx in your workspace folder to use this tab." or ""
		end
		local function reload()
			if tab.LocalPack then task.spawn(loadLocal) else load(true) end
		end

		retry.Activated:Connect(reload)
		grid:GetPropertyChangedSignal("CanvasPosition"):Connect(function()
			if needsMore() then load(false) end
		end)
		searchBox.Visible = true
		current.OnSearch = function(text)
			if text == query then return end
			if Pages.readId(text) and (#text >= 7 or not text:match("^%d+$")) then -- an id or a link, not a word
				Pages.PendingId = text
				Pages.open("Item ID")
				return
			end
			query = text
			reload()
		end
		buildFilters(current, reload)

		if hasChips then
			local labels = {}
			for index, entry in ipairs(tabs) do labels[index] = entry[1] end
			Pages.chips(frame, labels, nil, function(index)
				tab = tabs[index]
				reload()
			end)(1)
		else
			reload()
		end
	end
end

---------------------------------------------------------------------------
-- Item ID page: paste an id or link, see what it is, preview, wear or favorite it
---------------------------------------------------------------------------
-- Returns id, kind. kind is "Asset" or "Bundle" when the link says so, otherwise nil.
function Pages.readId(text)
	text = Util.trim(text)
	local id = text:match("^%d+$") or text:match("^rbxassetid://(%d+)$")
	local kind = nil
	if not id and text:lower():find("roblox.com/", 1, true) then
		id = text:match("/bundles/(%d+)")
		if id then
			kind = "Bundle"
		else
			id = text:match("/catalog/(%d+)") or text:match("[%?&]id=(%d+)") or text:match("/(%d+)")
			kind = "Asset"
		end
	end
	id = tonumber(id)
	if not id or id < 1 or id > 1e15 then return nil end
	return id, kind
end

-- For ids that exist but cannot be worn.
local OTHER_TYPES = {
	[1] = "an image", [3] = "a sound", [4] = "a mesh", [5] = "a script", [9] = "a game", [10] = "a model",
	[13] = "a decal", [19] = "a gear", [21] = "a badge", [24] = "an animation", [34] = "a game pass", [38] = "a plugin",
	[40] = "a mesh part", [62] = "a video", [73] = "a font",
}

-- Yields. Assets and bundles are numbered separately, so one id can be both.
-- Returns a list of items, and a sentence when there is nothing to wear.
function Pages.lookup(id, only)
	local asset, bundle, other
	local function details(itemType)
		local ok, info = Util.call(AvatarEditorService, {"GetItemDetailsAsync", "GetItemDetails"}, id, itemType)
		return ok and type(info) == "table" and info.Name and info or nil
	end
	local function describe(info, kind, typeName, creator)
		return {
			Kind = kind, Id = id, Name = tostring(info.Name), Type = typeName, Creator = creator and tostring(creator) or nil,
			Note = Pages.priceText(info), Limited = Pages.limitedKind(info),
		}
	end
	local jobs = {}
	if only ~= "Bundle" then
		table.insert(jobs, function()
			local info = details(Enum.AvatarItemType.Asset)
			local typeName = info and Types.name(info.AssetType)
			if Types.kind(typeName) then
				asset = describe(info, "Asset", typeName, info.CreatorName)
				return
			end
			-- Not in the avatar shop, or something else entirely: ask for the plain asset.
			local ok, product = Util.call(MarketplaceService, {"GetProductInfoAsync", "GetProductInfo"}, id)
			if not ok or type(product) ~= "table" or not product.Name then return end
			typeName = Types.name(product.AssetTypeId)
			if Types.kind(typeName) then
				product.Price = product.IsForSale and (product.PriceInRobux or 0) or nil
				asset = describe(product, "Asset", typeName, type(product.Creator) == "table" and product.Creator.Name)
			else
				other = "\"" .. tostring(product.Name) .. "\" is " .. (OTHER_TYPES[tonumber(product.AssetTypeId)] or "not an avatar item")
					.. ". It cannot be worn."
			end
		end)
	end
	if only ~= "Asset" then
		table.insert(jobs, function()
			local info = details(Enum.AvatarItemType.Bundle)
			if info then
				bundle = describe(info, "Bundle", nil, info.CreatorName)
				return
			end
			local found = Avatar.getBundle(id)
			if found and #found.Pieces > 0 then bundle = {Kind = "Bundle", Id = id, Name = found.Name} end
		end)
	end
	Util.parallel(jobs, 15)
	local list = {}
	if asset then table.insert(list, asset) end
	if bundle then table.insert(list, bundle) end
	return list, other
end

-- Shows any item on the 3D preview: things you wear, whole bundles and animations.
function Pages.preview(item, stillWanted)
	if item.Kind == "Bundle" then
		task.spawn(function()
			local bundle = Avatar.getBundle(item.Id)
			if not stillWanted() then return end
			if not bundle or #bundle.Pieces == 0 then
				UI.toast("Could not load the pieces of " .. item.Name, "bad")
				return
			end
			local first = bundle.Pieces[1]
			if Types.kind(Types.name(first.Type)) == "Anim" then
				Pages.previewClip(first, stillWanted)
			else
				Preview.try(bundle.Pieces, item.Name, function()
					if Avatar.wear(bundle.Pieces) then UI.toast("Wearing " .. item.Name) end
				end)
			end
		end)
	elseif Types.kind(item.Type) == "Anim" or Types.kind(item.Type) == "Emote" then
		Pages.previewClip(item, stillWanted)
	else
		Preview.try({item}, item.Name)
	end
end

local function lookupPage(current)
	local frame, token, shown = current.Frame, 0, nil
	local field = UI.input(frame, "Paste an item ID or a roblox.com link", {
		Position = UDim2.fromOffset(1, 1), Size = UDim2.new(1, -106, 0, 36),
	})
	local results = UI.scroll(frame, {Position = UDim2.fromOffset(0, 48), Size = UDim2.new(1, 0, 1, -48)})
	UI.list(results, 10)
	UI.new("UIPadding", {
		PaddingRight = UDim.new(0, 12), PaddingLeft = UDim.new(0, 3), PaddingTop = UDim.new(0, 3), PaddingBottom = UDim.new(0, 8),
	}, results)
	local hint = "Find the ID in the item's link:\nroblox.com/catalog/1365767/Valkyrie-Helm\nBundle links work too."
	local message = UI.label(frame, hint, {
		Position = UDim2.new(0, 40, 0.34, 0), Size = UDim2.new(1, -80, 0, 64), TextSize = 14, TextWrapped = true,
		TextXAlignment = Enum.TextXAlignment.Center, Theme = {TextColor3 = "Muted"},
	})
	local function clear()
		for _, child in ipairs(results:GetChildren()) do
			if child:IsA("GuiObject") then child:Destroy() end
		end
	end

	local function show(item, order)
		local box = UI.new("Frame", {
			Name = "Result", LayoutOrder = order, Size = UDim2.new(1, 0, 0, 172),
			Theme = {BackgroundColor3 = "Surface", BackgroundTransparency = "Panel"},
		}, results)
		UI.corner(box)
		UI.stroke(box)
		local imageBox = UI.new("Frame", {
			Position = UDim2.fromOffset(12, 12), Size = UDim2.fromOffset(148, 148), BackgroundColor3 = Color3.new(1, 1, 1),
		}, box)
		Theme.gradient(imageBox, "Glow", nil, 90)
		UI.corner(imageBox, "RadiusSmall")
		UI.new("ImageLabel", {
			BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Image = Pages.thumbnail(item), ScaleType = Enum.ScaleType.Fit,
		}, imageBox)
		Pages.limitedTag(imageBox, item)

		local typeText = item.Kind == "Bundle" and "Bundle" or Pages.typeLabel(item)
		local function line(text, y, props)
			local label = UI.label(box, text, {Position = UDim2.fromOffset(174, y), Size = UDim2.new(1, -188, 0, 16), TextSize = 12,
				Theme = {TextColor3 = "Muted"}})
			for property, value in pairs(props or {}) do label[property] = value end
			return label
		end
		UI.label(box, item.Name, {
			Position = UDim2.fromOffset(174, 12), Size = UDim2.new(1, -188, 0, 22), TextSize = 17, Theme = {Font = "Bold"},
		})
		line(typeText .. (item.Creator and (" by " .. item.Creator) or ""), 36)
		line((item.Note or "Price unknown") .. (item.Limited and (", " .. item.Limited .. " limited") or ""), 54)
		line("ID " .. Util.idString(item.Id), 72)

		local function stillWanted()
			return box.Parent ~= nil and alive()
		end
		local wear = UI.button(box, "Wear", "primary", {
			Position = UDim2.fromOffset(174, 96), Size = UDim2.new(0.5, -97, 0, 30), TextSize = 12,
		}, function() Pages.toggleWear(item) end)
		UI.button(box, "Preview", "ghost", {
			Position = UDim2.new(0.5, 83, 0, 96), Size = UDim2.new(0.5, -97, 0, 30), TextSize = 12,
		}, function() Pages.preview(item, stillWanted) end)
		local favorite
		local function showFavorite()
			local saved = Pages.isFavorite(item)
			favorite.Text = saved and "Remove favorite" or "Favorite"
			UI.setKind(favorite, saved and "soft" or "ghost")
		end
		favorite = UI.button(box, "", "ghost", {
			Position = UDim2.fromOffset(174, 132), TextSize = 12,
			Size = item.Kind == "Bundle" and UDim2.new(0.5, -97, 0, 30) or UDim2.new(1, -188, 0, 30),
		}, function()
			Pages.toggleFavorite(item)
			showFavorite()
		end)
		showFavorite()
		if item.Kind == "Bundle" then
			UI.button(box, "See pieces", "ghost", {
				Position = UDim2.new(0.5, 83, 0, 132), Size = UDim2.new(0.5, -97, 0, 30), TextSize = 12,
			}, function() Pages.bundle(item) end)
		end
		local function refresh()
			local worn, text = Pages.wearState(item)
			wear.Text = text
			UI.setKind(wear, worn and "ghost" or "primary")
		end
		refresh()
		current.OnLook[box] = refresh
		box.Destroying:Connect(function() current.OnLook[box] = nil end)
		UI.popIn(box)
		if order == 1 then Pages.preview(item, stillWanted) end
	end

	-- force: look again even when it is the same text.
	local function find(force)
		local text = Util.trim(field.Text)
		if text == shown and not force then return end
		shown = text
		token += 1
		local mine = token
		clear()
		if text == "" then
			message.Text = hint
			return
		end
		local id, kind = Pages.readId(text)
		if not id then
			message.Text = "That is not an item ID or a roblox.com item link."
			return
		end
		message.Text = "Looking up " .. Util.idString(id) .. "..."
		task.spawn(function()
			local list, other = Pages.lookup(id, kind)
			if mine ~= token or not frame.Parent then return end
			message.Text = ""
			for index, item in ipairs(list) do show(item, index) end
			if #list == 0 then
				message.Text = other or ("Nothing found for ID " .. Util.idString(id) .. ". Check the number, or try again in a moment.")
			end
		end)
	end
	UI.button(frame, "Find", "primary", {Position = UDim2.new(1, -96, 0, 1), Size = UDim2.fromOffset(95, 36)}, function() find(true) end)
	local typing = 0
	field:GetPropertyChangedSignal("Text"):Connect(function() -- pasting is enough, no button needed
		typing += 1
		local mine = typing
		task.delay(0.6, function()
			if mine == typing and frame.Parent then find(false) end
		end)
	end)
	if Pages.PendingId then
		field.Text = Pages.PendingId
		Pages.PendingId = nil
		find(true)
	end
end

---------------------------------------------------------------------------
-- Skin colours
---------------------------------------------------------------------------
local SKIN = {
	"FFCD94", "FFDCB1", "FFEBCD", "F2D7B4", "E0AC69", "C68642", "A16E4A", "78522D", "5A3C28", "3C281E",
	"FFFFFF", "DCDCDC", "AAAAAA", "646464", "000000", "FF0000", "FF8080", "FF8000", "FFFF00", "80FF00",
	"00FF00", "00FF80", "00FFFF", "00AAFF", "0000FF", "8000FF", "FF00FF", "FF0080", "8B4513", "D2B48C",
	"804000", "402000", "F2F3F3", "A1A5A2", "F9E999", "D7C59A", "C2DAB8", "E8BAC8", "80BBDB", "CB8442",
	"CC8E69", "C4281C", "C470A0", "0D69AC", "F5CD30", "624732", "1B2A35", "6D6E6C", "287F47", "A1C48C",
	"F3CF9B", "4B974B", "A05F35", "C1CADE", "ECECEC", "CD544B", "C1DFF0", "7BB6E8", "F7F18D", "B4D2E4",
	"D9856C", "84B68D", "F8F184", "ECE8DE", "EEC4B6", "DA867A", "6E99CA", "C7C1B7", "6B327C", "E29B40",
	"DA8541", "008F9C", "685C43", "435493", "BFB7B1", "6874AC", "E5ADC8", "C7D23C", "55A5AF", "B7D7D5",
	"A4BD47", "D9E4A7", "E7AC58", "D36F4C", "923978", "EAB892", "A5A5CB", "DCBC81", "AE7A59", "9CA3A8",
	"D5733D", "D8DD56", "74869D", "877C90", "E09864", "958A73", "203A56",
}

-- Accepts "255, 200, 100" and "#FFC864".
local function parseColor(text)
	local r, g, b = text:match("^%s*(%d+)%s*[,; ]%s*(%d+)%s*[,; ]%s*(%d+)%s*$")
	if r then
		return Color3.fromRGB(math.min(tonumber(r), 255), math.min(tonumber(g), 255), math.min(tonumber(b), 255))
	end
	local hex = text:match("^%s*#?(%x%x%x%x%x%x)%s*$")
	return hex and Color3.fromHex(hex) or nil
end

local function skinPage(current)
	local frame, slots = current.Frame, {"All"}
	for _, slot in ipairs(Types.Slots) do table.insert(slots, Types.SlotLabel[slot]) end
	local selected = 1
	Pages.chips(frame, slots, nil, function(index) selected = index end)(1)

	local function each(visit)
		for index, slot in ipairs(Types.Slots) do
			if selected == 1 or selected == index + 1 then visit(slot) end
		end
	end
	local function apply(color)
		local look = Avatar.getLook()
		if not look then
			UI.toast("Your character is still loading.", "bad")
			return
		end
		each(function(slot) look.Colors[slot] = color and {color.R, color.G, color.B} or nil end)
		Avatar.sync()
	end

	local grid = UI.scroll(frame, {Position = UDim2.fromOffset(0, 42), Size = UDim2.new(1, 0, 1, -92)})
	UI.new("UIGridLayout", {
		CellSize = UDim2.fromOffset(44, 44), CellPadding = UDim2.fromOffset(8, 8), SortOrder = Enum.SortOrder.LayoutOrder,
	}, grid)
	UI.pad(grid, 3)
	for index, hex in ipairs(SKIN) do
		local swatch = UI.new("TextButton", {Text = "", BackgroundColor3 = Color3.fromHex(hex), LayoutOrder = index}, grid)
		UI.corner(swatch, "RadiusSmall")
		local stroke = UI.stroke(swatch)
		swatch.MouseEnter:Connect(function() Theme.paint(stroke, "Color", "Text", true) end)
		swatch.MouseLeave:Connect(function() Theme.paint(stroke, "Color", "Stroke", true) end)
		swatch.Activated:Connect(function()
			play(clickSound)
			apply(Color3.fromHex(hex))
		end)
	end

	local box = UI.input(frame, "Custom color: 255, 200, 100 or #FFC864", {
		Position = UDim2.new(0, 2, 1, -38), Size = UDim2.new(1, -220, 0, 34),
	})
	local function applyTyped()
		local color = parseColor(box.Text)
		if color then apply(color) else UI.toast("Type a color like 255, 200, 100 or #FFC864", "bad") end
	end
	box.FocusLost:Connect(function(enter)
		if enter then applyTyped() end
	end)
	UI.button(frame, "Apply", "primary", {Position = UDim2.new(1, -208, 1, -38), Size = UDim2.fromOffset(80, 34)}, applyTyped)
	UI.button(frame, "Original colors", "ghost", {
		Position = UDim2.new(1, -120, 1, -38), Size = UDim2.fromOffset(116, 34), TextSize = 12,
	}, function() apply(nil) end)
end

---------------------------------------------------------------------------
-- Outfits
---------------------------------------------------------------------------
-- Up to four pictures describing an outfit; a bundle counts once.
local function outfitPictures(data)
	local pictures, bundles = {}, {}
	local look = Avatar.readOutfit(data)
	if not look then return pictures, 0 end
	local count = 0
	Avatar.each(look, function(entry)
		if entry.BundleId then
			local key = Util.idString(entry.BundleId)
			if bundles[key] then return end
			bundles[key] = true
			table.insert(pictures, 1, thumbnail({Kind = "Bundle", Id = entry.BundleId}))
		elseif entry.Id then
			table.insert(pictures, thumbnail(entry))
		end
		count += 1
	end)
	return pictures, count
end

local function outfitsPage(current)
	local frame = current.Frame
	local nameBox = UI.input(frame, "Name this outfit", {Position = UDim2.fromOffset(2, 2), Size = UDim2.new(1, -174, 0, 34)})
	local grid = UI.scroll(frame, {Position = UDim2.fromOffset(0, 48), Size = UDim2.new(1, 0, 1, -48)})
	UI.new("UIGridLayout", {
		CellSize = UDim2.fromOffset(166, 246), CellPadding = UDim2.fromOffset(10, 10), SortOrder = Enum.SortOrder.LayoutOrder,
	}, grid)
	UI.pad(grid, 2)
	local empty = UI.label(frame, "No outfits yet.\nDress up, give it a name and press Save outfit.", {
		Position = UDim2.new(0, 40, 0.4, 0), Size = UDim2.new(1, -80, 0, 44), TextWrapped = true, TextSize = 14,
		TextXAlignment = Enum.TextXAlignment.Center, Theme = {TextColor3 = "Muted"},
	})

	local function persist(message)
		if Store.saveOutfits() then
			UI.toast(message)
		else
			UI.toast("Kept for now, but could not write the outfits file", "bad")
		end
	end

	local build
	local function card(index, outfit)
		local box = UI.new("Frame", {
			LayoutOrder = -index, Theme = {BackgroundColor3 = "Surface", BackgroundTransparency = "Panel"},
		}, grid)
		UI.corner(box)
		local stroke = UI.stroke(box)
		if outfit.AutoLoad then
			Theme.paint(stroke, "Color", "Accent")
			Theme.paint(stroke, "Enabled", "Yes")
		end
		local collage = UI.new("Frame", {
			Position = UDim2.fromOffset(8, 8), Size = UDim2.new(1, -16, 0, 88), Theme = {BackgroundColor3 = "Raised"},
		}, box)
		UI.corner(collage, "RadiusSmall")
		local pictures, count = outfitPictures(outfit.Data)
		local shown = math.min(#pictures, 3)
		for i = 1, shown do
			UI.new("ImageLabel", {
				BackgroundTransparency = 1, AnchorPoint = Vector2.new(0.5, 0.5), ScaleType = Enum.ScaleType.Fit,
				Position = UDim2.fromScale((i - 0.5) / shown, 0.5),
				Size = shown == 1 and UDim2.fromOffset(80, 80) or UDim2.fromOffset(shown == 2 and 68 or 48, 80),
				Image = pictures[i],
			}, collage)
		end
		if shown == 0 then
			UI.label(collage, "Your avatar", {
				Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center, Theme = {TextColor3 = "Muted"},
			})
		end

		-- The name is editable in place.
		local name = UI.input(box, "Outfit name", {
			Position = UDim2.fromOffset(8, 102), Size = UDim2.new(1, -16, 0, 26), Text = tostring(outfit.Name or "Outfit"),
			TextSize = 12, TextTruncate = Enum.TextTruncate.AtEnd,
		})
		name.FocusLost:Connect(function()
			local value = Util.trim(name.Text)
			if value ~= "" and value ~= outfit.Name then
				outfit.Name = value
				persist("Renamed to " .. value)
			end
			name.Text = tostring(outfit.Name or "Outfit")
		end)
		UI.label(box, count .. (count == 1 and " catalog item" or " catalog items"), {
			Position = UDim2.fromOffset(10, 130), Size = UDim2.new(1, -20, 0, 14), TextSize = 10, Theme = {TextColor3 = "Muted"},
		})
		UI.button(box, "Wear", "primary", {
			Position = UDim2.fromOffset(8, 148), Size = UDim2.new(1, -16, 0, 28), TextSize = 12,
		}, function()
			local look = Avatar.readOutfit(outfit.Data)
			if not look then
				UI.toast("This outfit is empty or damaged", "bad")
			elseif Avatar.setLook(look) then
				UI.toast("Wearing " .. tostring(outfit.Name))
			end
		end)
		UI.confirmButton(box, "Overwrite", {
			Position = UDim2.fromOffset(8, 180), Size = UDim2.new(0.5, -11, 0, 26), TextSize = 11,
		}, function()
			if not Avatar.getLook() then return end
			outfit.Data = Util.copy(Avatar.getLook())
			persist("Updated " .. tostring(outfit.Name))
			build()
		end)
		UI.confirmButton(box, "Delete", {
			Position = UDim2.new(0.5, 3, 0, 180), Size = UDim2.new(0.5, -11, 0, 26), TextSize = 11,
		}, function()
			local at = table.find(SavedOutfits, outfit)
			if at then table.remove(SavedOutfits, at) end
			persist("Deleted " .. tostring(outfit.Name))
			build()
		end)
		UI.button(box, outfit.AutoLoad and "Autoload: on" or "Autoload: off", outfit.AutoLoad and "soft" or "ghost", {
			Position = UDim2.fromOffset(8, 212), Size = UDim2.new(1, -16, 0, 26), TextSize = 11,
		}, function()
			local on = not outfit.AutoLoad
			for _, other in ipairs(SavedOutfits) do -- only one outfit can be the one
				if type(other) == "table" then other.AutoLoad = nil end
			end
			outfit.AutoLoad = on or nil
			persist(on and (tostring(outfit.Name) .. " will load by itself") or "Autoload is off")
			build()
		end)
	end
	build = function()
		for _, child in ipairs(grid:GetChildren()) do
			if child:IsA("Frame") then child:Destroy() end
		end
		empty.Visible = #SavedOutfits == 0
		for index, outfit in ipairs(SavedOutfits) do
			if type(outfit) == "table" then card(index, outfit) end
		end
	end

	UI.button(frame, "Save outfit", "primary", {Position = UDim2.new(1, -162, 0, 2), Size = UDim2.fromOffset(152, 34)}, function()
		local look = Avatar.getLook()
		if not look then
			UI.toast("Your character is still loading.", "bad")
			return
		end
		local name = Util.trim(nameBox.Text)
		if name == "" then name = "Outfit " .. (#SavedOutfits + 1) end
		table.insert(SavedOutfits, {Name = name, Data = Util.copy(look)})
		nameBox.Text = ""
		persist("Saved " .. name)
		build()
	end)
	build()
end

---------------------------------------------------------------------------
-- Favorites
---------------------------------------------------------------------------
local function favoritesPage(current)
	local query = ""
	local grid = Pages.grid(current.Frame, {})
	local empty = UI.label(current.Frame, "", {
		Position = UDim2.new(0, 40, 0.4, 0), Size = UDim2.new(1, -80, 0, 44), TextSize = 14, TextWrapped = true,
		TextXAlignment = Enum.TextXAlignment.Center, Theme = {TextColor3 = "Muted"},
	})
	current.Reload = function()
			Pages.clearGrid(grid)
		local list = {}
		for key, saved in pairs(Favorites) do
			local id = type(saved) == "table" and tonumber(saved.Id) or tonumber(key)
			if id then
				local info = type(saved) == "table" and saved or {}
				local name = tostring(info.Name or ("Asset " .. id))
				if query == "" or name:lower():find(query:lower(), 1, true) then
					table.insert(list, {
						Kind = info.Kind == "Bundle" and "Bundle" or "Asset", Id = id, Name = name,
						Type = info.Kind ~= "Bundle" and (Types.name(info.AssetType) or "Hat") or nil,
						Note = info.Kind == "Bundle" and "Bundle" or Types.name(info.AssetType),
						Limited = (info.Limited == "UGC" or info.Limited == "Roblox") and info.Limited or nil,
					})
				end
			end
		end
		table.sort(list, function(a, b) return a.Name:lower() < b.Name:lower() end)
		for index, item in ipairs(list) do Pages.card(grid, item, index) end
		empty.Text = #list > 0 and "" or (query ~= "" and "No favorite matches your search."
			or "No favorites yet. Press the star on any item.")
	end
	searchBox.Visible = true
	current.OnSearch = function(text)
		if text == query then return end
		query = text
		current.Reload()
	end
	current.Reload()
end

---------------------------------------------------------------------------
-- Accessory studio
---------------------------------------------------------------------------
local function studioPage(current)
	local frame, refreshers = current.Frame, {}
	local selected -- {Holder = table that owns .Studio, Attribute, Value, Name}
	local list = UI.scroll(frame, {Size = UDim2.new(0, 190, 1, 0)})
	UI.list(list, 6)
	UI.new("UIPadding", {PaddingRight = UDim.new(0, 8), PaddingTop = UDim.new(0, 2)}, list)
	local controls = UI.scroll(frame, {Position = UDim2.fromOffset(204, 0), Size = UDim2.new(1, -204, 1, 0), Visible = false})
	UI.list(controls, 2)
	UI.new("UIPadding", {PaddingRight = UDim.new(0, 12), PaddingLeft = UDim.new(0, 2)}, controls)
	local empty = UI.label(frame, "Wear an accessory first, then move, turn, resize and tint it here.", {
		Position = UDim2.new(0, 60, 0.4, 0), Size = UDim2.new(1, -120, 0, 44), TextSize = 14, TextWrapped = true,
		TextXAlignment = Enum.TextXAlignment.Center, Theme = {TextColor3 = "Muted"},
	})

	local function studio()
		return selected and selected.Holder.Studio or {}
	end
	-- Updates the accessory directly on the character and in the preview: no reload needed.
	local function refit()
		local session = Avatar.session()
		for _, rig in ipairs({session and session.Character, Preview.Rig}) do
			if rig and rig.Parent then
				for _, child in ipairs(rig:GetChildren()) do
					if child:GetAttribute(selected.Attribute) == selected.Value then
						Avatar.attach(child, rig, selected.Holder.Studio)
					end
				end
			end
		end
	end
	local function edit(change)
		if not selected then return end
		local data = selected.Holder.Studio or {Scale = 1, Pos = {0, 0, 0}, Rot = {0, 0, 0}}
		selected.Holder.Studio = data
		change(data)
		refit()
	end
	local function slider(label, min, max, step, get, set)
		table.insert(refreshers, UI.slider(controls, {
			Label = label, Min = min, Max = max, Step = step,
			Get = function() return get(studio()) end,
			Set = function(value) edit(function(data) set(data, value) end) end,
		}))
	end
	local function showAll()
		for _, refresh in ipairs(refreshers) do refresh() end
	end

	slider("Size", 0.2, 3, 0.05, function(d) return d.Scale or 1 end, function(d, v) d.Scale = v end)
	for index, axis in ipairs({"left / right", "up / down", "front / back"}) do
		slider("Move " .. axis, -200, 200, 1, function(d) return d.Pos and d.Pos[index] or 0 end,
			function(d, v) d.Pos[index] = v end)
	end
	for index, axis in ipairs({"X", "Y", "Z"}) do
		slider("Turn " .. axis, -180, 180, 1, function(d) return d.Rot and d.Rot[index] or 0 end,
			function(d, v) d.Rot[index] = v end)
	end
	for index, name in ipairs({"Red", "Green", "Blue"}) do
		slider("Tint " .. name:lower(), 0, 255, 1, function(d) return d.Color and d.Color[index] or 255 end, function(d, v)
			d.Color = d.Color or {255, 255, 255}
			d.Color[index] = v
		end)
	end
	local actions = UI.new("Frame", {BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 44)}, controls)
	UI.button(actions, "Remove tint", "ghost", {Position = UDim2.fromOffset(0, 8), Size = UDim2.new(0.5, -4, 0, 32)}, function()
		edit(function(data) data.Color = nil end)
		showAll()
	end)
	UI.button(actions, "Reset item", "danger", {Position = UDim2.new(0.5, 4, 0, 8), Size = UDim2.new(0.5, -4, 0, 32)}, function()
		if not selected then return end
		selected.Holder.Studio = nil
		refit()
		showAll()
	end)

	local buttons = {}
	local function choose(entry)
		selected = entry
		controls.Visible = entry ~= nil
		for value, button in pairs(buttons) do
			UI.setKind(button, entry and value == entry.Value and "primary" or "ghost")
		end
		if entry then showAll() end
	end
	local shownKey
	local function rebuild()
		local look, session = Avatar.getLook(), Avatar.session()
		local entries = {}
		if look and session then
			for _, item in ipairs(look.Items) do
				table.insert(entries, {Holder = item, Attribute = "LarpId", Value = Util.idString(item.Id), Name = item.Name})
			end
			for key, original in pairs(session.Originals) do
				if original.Kind == "Item" and look.Kept[key] then
					if type(look.Kept[key]) ~= "table" then look.Kept[key] = {} end
					table.insert(entries, {Holder = look.Kept[key], Attribute = "LarpKey", Value = key, Name = original.Name})
				end
			end
		end
		table.sort(entries, function(a, b)
			if a.Name == b.Name then return a.Value < b.Value end
			return tostring(a.Name) < tostring(b.Name)
		end)
		local keys = {tostring(look)}
		for _, entry in ipairs(entries) do table.insert(keys, entry.Value) end
		local key = table.concat(keys, "\n")
		if key == shownKey then return end
		shownKey = key
		for _, button in pairs(buttons) do button:Destroy() end
		buttons = {}
		local again
		for index, entry in ipairs(entries) do
			buttons[entry.Value] = UI.button(list, entry.Name, "ghost", {
				Size = UDim2.new(1, 0, 0, 36), LayoutOrder = index, TextSize = 12,
			}, function() choose(entry) end)
			if selected and selected.Value == entry.Value then again = entry end
		end
		empty.Visible = #entries == 0
		choose(again or entries[1])
	end
	current.OnLook[frame] = rebuild
	rebuild()
end

---------------------------------------------------------------------------
-- Settings
---------------------------------------------------------------------------
local saveToken = 0
-- Sliders change settings many times a second, so the file is written once they rest.
local function saveSoon()
	saveToken += 1
	local mine = saveToken
	task.delay(0.6, function()
		if mine == saveToken then Store.saveSettings() end
	end)
end

local settingsTab = 1
local function settingsPage(current)
	local ui, scroll, order = Settings.UI, nil, 0

	local function refreshLook()
		Theme.refresh()
		UI.fit()
		UI.refreshFooter()
		saveSoon()
	end
	local function refreshTexture()
		UI.refreshTexture()
		saveSoon()
	end
	local function refreshPicture()
		UI.refreshPicture()
		saveSoon()
	end

	local function card(title, note, height)
		order += 1
		local box = UI.new("Frame", {
			LayoutOrder = order, Size = UDim2.new(1, 0, 0, height or 56),
			Theme = {BackgroundColor3 = "Surface", BackgroundTransparency = "Panel"},
		}, scroll)
		UI.corner(box)
		UI.stroke(box)
		UI.label(box, title, {Position = UDim2.fromOffset(14, 10), Size = UDim2.new(1, -240, 0, 18), Theme = {Font = "Bold"}})
		UI.label(box, note, {
			Position = UDim2.fromOffset(14, 29), Size = UDim2.new(1, -240, 0, 15), TextSize = 11, Theme = {TextColor3 = "Muted"},
		})
		return box
	end
	local function toggle(title, note, store, key, changed)
		local box = card(title, note)
		local switch = UI.new("TextButton", {
			Text = "", Size = UDim2.fromOffset(46, 24), Position = UDim2.new(1, -60, 0.5, -12),
		}, box)
		UI.new("UICorner", {CornerRadius = UDim.new(1, 0)}, switch)
		local knob = UI.new("Frame", {BackgroundColor3 = Color3.new(1, 1, 1)}, switch)
		UI.new("UICorner", {CornerRadius = UDim.new(1, 0)}, knob)
		local function show(animate)
			local on = store[key]
			Theme.paint(switch, "BackgroundColor3", on and "Accent" or "Hover", animate)
			local goal = {Position = UDim2.new(0, on and 25 or 3, 0.5, -9), Size = UDim2.fromOffset(18, 18)}
			if animate then
				knob.Size = UDim2.fromOffset(24, 18) -- squash, then settle
				Theme.tween(knob, 0.3, goal, Enum.EasingStyle.Back)
			else
				knob.Position, knob.Size = goal.Position, goal.Size
			end
		end
		switch.Activated:Connect(function()
			play(clickSound)
			store[key] = not store[key]
			changed()
			show(true)
		end)
		show(false)
	end
	-- choices = {{label, value}, ...}
	local function choice(title, note, key, choices, changed, height)
		local box = card(title, note, height)
		local value = UI.label(box, "", {
			Position = UDim2.new(1, -166, 0, 14), Size = UDim2.fromOffset(122, 28), TextXAlignment = Enum.TextXAlignment.Center,
		})
		local function show()
			value.Text = tostring(ui[key])
			for _, entry in ipairs(choices) do
				if entry[2] == ui[key] then value.Text = entry[1] end
			end
		end
		local function step(amount)
			local at = 1
			for index, entry in ipairs(choices) do
				if entry[2] == ui[key] then at = index end
			end
			ui[key] = choices[(at - 1 + amount) % #choices + 1][2]
			show()
			value.Position = UDim2.new(1, -166 + amount * 14, 0, 14)
			Theme.tween(value, 0.25, {Position = UDim2.new(1, -166, 0, 14)})
			changed()
		end
		UI.button(box, "‹", "ghost", {Size = UDim2.fromOffset(28, 28), Position = UDim2.new(1, -196, 0, 14), TextSize = 18},
			function() step(-1) end)
		UI.button(box, "›", "ghost", {Size = UDim2.fromOffset(28, 28), Position = UDim2.new(1, -42, 0, 14), TextSize = 18},
			function() step(1) end)
		show()
		return box
	end
	local function names(list)
		local out = {}
		for _, name in ipairs(list) do table.insert(out, {name, name}) end
		return out
	end
	local function slider(title, note, key, min, max, step, changed)
		local holder = UI.new("Frame", {
			BackgroundTransparency = 1, Size = UDim2.fromOffset(204, 40), Position = UDim2.new(1, -218, 0, 2),
		}, card(title, note))
		UI.slider(holder, {
			Label = "", Min = min, Max = max, Step = step,
			Get = function() return ui[key] end,
			Set = function(value)
				ui[key] = value
				changed()
			end,
		})
	end
	-- Row of colour circles plus a box for any custom colour.
	local function colors(title, note, key, palette, names_)
		local box = card(title, note, 96)
		local rings = {}
		local input
		local function show()
			for name, ring in pairs(rings) do ring.Enabled = ui[key] == name end
			input.Text = ui[key]:sub(1, 1) == "#" and ui[key] or ""
		end
		for index, name in ipairs(names_) do
			local dot = UI.new("TextButton", {
				Text = "", AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(26, 26),
				Position = UDim2.fromOffset(28 + (index - 1) * 37, 70), BackgroundColor3 = palette[name],
			}, box)
			UI.new("UICorner", {CornerRadius = UDim.new(1, 0)}, dot)
			local ring = Instance.new("UIStroke")
			ring.Thickness = 2
			ring.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
			Theme.paint(ring, "Color", "Text")
			ring.Parent = dot
			rings[name] = ring
			dot.MouseEnter:Connect(function()
				play(hoverSound)
				Theme.tween(dot, 0.25, {Size = UDim2.fromOffset(31, 31)}, Enum.EasingStyle.Back)
			end)
			dot.MouseLeave:Connect(function() Theme.tween(dot, 0.2, {Size = UDim2.fromOffset(26, 26)}) end)
			dot.Activated:Connect(function()
				play(clickSound)
				ui[key] = name
				refreshLook()
				show()
			end)
		end
		input = UI.input(box, "Custom, like #FF8800", {
			Position = UDim2.new(1, -184, 0, 54), Size = UDim2.fromOffset(170, 32), TextSize = 12,
		})
		input.FocusLost:Connect(function()
			local text = Util.trim(input.Text):upper()
			if text ~= "" and text:sub(1, 1) ~= "#" then text = "#" .. text end
			if text:match("^#%x%x%x%x%x%x$") then
				ui[key] = text
				refreshLook()
			elseif text ~= "" then
				UI.toast("Type a color like #FF8800", "bad")
			end
			show()
		end)
		show()
	end
	local function customSound(event, title, note)
		local choices = names(Sounds.Order)
		local field
		local function apply()
			saveSoon()
			local custom = ui[event .. "Sound"] == "Custom"
			field.Visible = custom
			if custom and ui[event .. "Custom"] == "" then return end
			task.spawn(function()
				if Sounds.apply(event, true) then play(Sounds.Playing[event]) end
			end)
		end
		local box = choice(title, note, event .. "Sound", choices, apply, 136)
		local holder = UI.new("Frame", {
			BackgroundTransparency = 1, Position = UDim2.fromOffset(14, 50), Size = UDim2.new(1, -28, 0, 40),
		}, box)
		UI.slider(holder, {
			Label = "Volume", Min = 0, Max = 1, Step = 0.05,
			Get = function() return ui[event .. "Volume"] end,
			Set = function(value)
				ui[event .. "Volume"] = value
				Sounds.Playing[event].Volume = value
				saveSoon()
			end,
		})
		UI.button(box, "Play", "soft", {Position = UDim2.fromOffset(14, 96), Size = UDim2.fromOffset(64, 30), TextSize = 12},
			function() play(Sounds.Playing[event]) end)
		field = UI.input(box, "Sound id, link, or file like click.mp3", {
			Position = UDim2.fromOffset(86, 96), Size = UDim2.new(1, -100, 0, 30), TextSize = 12, Text = ui[event .. "Custom"],
			Visible = ui[event .. "Sound"] == "Custom",
		})
		field.FocusLost:Connect(function()
			local text = Util.trim(field.Text)
			if text == ui[event .. "Custom"] then return end
			ui[event .. "Custom"] = text
			apply()
		end)
	end

	local tabs = {
		{"Themes", function()
			local rows = math.ceil(#Theme.Presets / 3)
			order += 1
			local holder = UI.new("Frame", {
				LayoutOrder = order, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, rows * 118 - 10),
			}, scroll)
			UI.new("UIGridLayout", {
				CellSize = UDim2.new(1 / 3, -7, 0, 108), CellPadding = UDim2.fromOffset(10, 10), SortOrder = Enum.SortOrder.LayoutOrder,
			}, holder)
			for index, preset in ipairs(Theme.Presets) do
				local bg = Theme.color(preset[2], Theme.Backgrounds, Color3.new())
				local bg2 = Theme.color(preset[3], Theme.Backgrounds, bg)
				local accent = Theme.color(preset[4], Theme.Accents, Color3.new(1, 1, 1))
				local accent2 = Theme.color(preset[5], Theme.Accents, accent)
				local tile = UI.new("TextButton", {Text = "", LayoutOrder = index, BackgroundColor3 = Color3.new(1, 1, 1)}, holder)
				UI.corner(tile)
				UI.new("UIGradient", {Color = ColorSequence.new(bg, bg2), Rotation = 45}, tile)
				local ring = UI.stroke(tile, "Stroke", 2)
				local bar = UI.new("Frame", {
					Position = UDim2.fromOffset(12, 14), Size = UDim2.new(1, -24, 0, 26), BackgroundColor3 = Color3.new(1, 1, 1),
				}, tile)
				UI.corner(bar, "RadiusSmall")
				UI.new("UIGradient", {Color = ColorSequence.new(accent, accent2)}, bar)
				local ink = brightness(bg) > 0.5 and Color3.new(0.1, 0.1, 0.13) or Color3.new(1, 1, 1)
				for line = 1, 2 do
					local strip = UI.new("Frame", {
						Position = UDim2.fromOffset(12, 38 + line * 10), Size = UDim2.new(line == 1 and 0.7 or 0.45, 0, 0, 5),
						BackgroundColor3 = ink, BackgroundTransparency = 0.7,
					}, tile)
					UI.new("UICorner", {CornerRadius = UDim.new(1, 0)}, strip)
				end
				local name = UI.label(tile, preset[1], {Position = UDim2.new(0, 12, 1, -30), Size = UDim2.new(1, -24, 0, 20), Theme = {Font = "Bold"}})
				Theme.Bound[name].TextColor3 = nil -- keeps its own colour, whatever theme is active
				name.TextColor3 = ink
				tile.MouseEnter:Connect(function()
					play(hoverSound)
					Theme.paint(ring, "Color", "Accent", true)
					Theme.tween(bar, 0.25, {Size = UDim2.new(1, -24, 0, 32)}, Enum.EasingStyle.Back)
				end)
				tile.MouseLeave:Connect(function()
					Theme.paint(ring, "Color", "Stroke", true)
					Theme.tween(bar, 0.2, {Size = UDim2.new(1, -24, 0, 26)})
				end)
				tile.Activated:Connect(function()
					play(clickSound)
					ui.BackgroundColor, ui.BackgroundColor2, ui.Accent, ui.Accent2 = preset[2], preset[3], preset[4], preset[5]
					ui.Texture, ui.StudOpacity, ui.Font = preset[6], preset[7], preset[8]
					refreshLook()
					refreshTexture()
					UI.toast(preset[1] .. " theme applied")
				end)
			end
			colors("Accent color", "Buttons and highlights", "Accent", Theme.Accents, Theme.AccentOrder)
			colors("Second accent", "Other end of the accent gradient", "Accent2", Theme.Accents, Theme.AccentOrder)
			choice("Font", "Used everywhere in this window", "Font",
				names({"Gotham", "BuilderSans", "SourceSans", "SciFi", "Code", "Arcade"}), refreshLook)
		end},
		{"Background", function()
			colors("Background color", "Main window color", "BackgroundColor", Theme.Backgrounds, Theme.BackgroundOrder)
			colors("Second background color", "Other end of the gradient", "BackgroundColor2", Theme.Backgrounds, Theme.BackgroundOrder)

			local box = card("Background image", "Image or decal id, direct link, or file like cat.png", 96)
			local field = UI.input(box, "Id, link or file name", {
				Position = UDim2.fromOffset(14, 54), Size = UDim2.new(1, -190, 0, 32), TextSize = 12, Text = ui.Image,
			})
			local function setImage(text)
				ui.Image = text
				saveSoon()
				task.spawn(function()
					if text ~= "" then UI.toast("Loading image...") end
					if UI.loadPicture(true) then UI.toast("Background image set") end
				end)
			end
			UI.button(box, "Set", "primary", {Position = UDim2.new(1, -168, 0, 54), Size = UDim2.fromOffset(74, 32), TextSize = 12},
				function() setImage(Util.trim(field.Text)) end)
			UI.button(box, "Remove", "ghost", {Position = UDim2.new(1, -88, 0, 54), Size = UDim2.fromOffset(74, 32), TextSize = 12},
				function()
					field.Text = ""
					setImage("")
				end)
			slider("Image transparency", "Higher keeps text easier to read", "ImageTransparency", 0, 0.95, 0.05, refreshPicture)
			choice("Image fit", "How the image fills the window", "ImageFit",
				names({"Fill", "Fit", "Stretch", "Tile"}), refreshPicture)
			toggle("Moving image", "Slow zoom and drift", ui, "ImageMotion", refreshPicture)

			choice("Texture", "Pattern on top of the background", "Texture",
				names({"None", "Studs", "Dots", "Grid", "Checker", "Bands", "Stars"}), refreshTexture)
			slider("Texture transparency", "Higher is more subtle", "StudOpacity", 0, 0.95, 0.05, refreshTexture)
			toggle("Moving texture", "Lets the pattern drift", ui, "MovingTexture", refreshTexture)
		end},
		{"Effects", function()
			toggle("Gradients", "Two-color buttons and background", ui, "Gradients", refreshLook)
			toggle("Moving gradients", "Colors flow through buttons and background", ui, "MovingGradients", refreshLook)
			slider("Gradient speed", "How fast the colors move", "GradientSpeed", 0.1, 3, 0.1, saveSoon)
			toggle("Glowing border", "Moving color line around the window", ui, "AnimatedBorder", refreshLook)
			choice("Outlines", "Lines around cards and panels", "Outline",
				names({"None", "Soft", "Bold", "Accent"}), refreshLook)
			choice("Animations", "Speed of every movement", "AnimationSpeed",
				{{"Off", 0}, {"Slow", 0.6}, {"Normal", 1}, {"Fast", 1.6}}, refreshLook)
			toggle("Click ripple", "Circle that spreads from your pointer", ui, "Ripple", saveSoon)
			choice("Corners", "How round panels and buttons are", "CornerRadius",
				{{"Square", 0}, {"Slight", 4}, {"Normal", 8}, {"Round", 12}, {"Rounder", 18}, {"Roundest", 24}}, refreshLook)
			slider("Panel transparency", "Lets the background show through", "PanelOpacity", 0, 0.6, 0.05, refreshLook)
			toggle("High contrast", "Brighter secondary text", ui, "HighContrast", refreshLook)
		end},
		{"Sounds", function()
			toggle("Sounds", "Turns every sound on or off", ui, "Sounds", saveSoon)
			customSound("Click", "Click sound", "Plays on every press")
			customSound("Hover", "Hover sound", "Plays when pointing at a button")
			customSound("Wear", "Wear sound", "Plays when you put something on")
		end},
		{"Online", function()
			local box = card("Status", "")
			local status = UI.label(box, "", {
				Position = UDim2.fromOffset(14, 29), Size = UDim2.new(1, -28, 0, 15), TextSize = 11, Theme = {TextColor3 = "Muted"},
			})
			task.spawn(function()
				while alive() and box.Parent do
					status.Text = Net.statusText()
					task.wait(1)
				end
			end)
			local function changed()
				Net.NextPoll = 0
				saveSoon()
			end
			toggle("Share my avatar", "Other Larpatar users in this server see your look", ui, "ShareLook", changed)
			toggle("See other avatars", "Shows looks made by other Larpatar users", ui, "SeeLooks", changed)
			local about = card("How it works", "", 74)
			UI.label(about, "Looks go through ntfy.sh, a free public relay. It gets item ids and colors, and player and server "
				.. "codes instead of names. Like any website, it can see your IP address.", {
				Position = UDim2.fromOffset(14, 29), Size = UDim2.new(1, -28, 0, 34), TextSize = 11, TextWrapped = true,
				TextYAlignment = Enum.TextYAlignment.Top, Theme = {TextColor3 = "Muted"},
			})
		end},
		{"General", function()
			toggle("Restore after respawn", "Put your look back on when you respawn", Settings, "AutoLoad", saveSoon)
			toggle("Compact cards", "Five items per row instead of four", ui, "CompactCards", saveSoon)
			toggle("Item names", "Show name and price on cards", ui, "ShowItemNames", saveSoon)
			choice("Window size", "Shrinks by itself on small screens", "Scale",
				{{"80%", 0.8}, {"90%", 0.9}, {"100%", 1}, {"110%", 1.1}, {"120%", 1.2}}, refreshLook)
			choice("Open / close key", "Shows and hides this window", "ToggleKey",
				{{"Left Alt", "LeftAlt"}, {"Right Shift", "RightShift"}, {"Right Ctrl", "RightControl"}, {"Insert", "Insert"}}, refreshLook)
			local box = card("Reset settings", "Everything except saved outfits and favorites")
			UI.confirmButton(box, "Reset settings", {Size = UDim2.fromOffset(120, 30), Position = UDim2.new(1, -134, 0.5, -15)}, function()
				for key, value in pairs(UIDefaults) do ui[key] = value end
				Settings.AutoLoad = true
				refreshLook()
				refreshTexture()
				task.spawn(UI.loadPicture)
				for event in pairs(Sounds.Playing) do task.spawn(Sounds.apply, event) end
				UI.toast("Settings are back to default")
				Pages.open("Settings")
			end)
			local unloadBox = card("Unload script", "Closes Larpatar and puts your real avatar back")
			UI.confirmButton(unloadBox, "Unload", {Size = UDim2.fromOffset(120, 30), Position = UDim2.new(1, -134, 0.5, -15)}, Net.unload)
		end},
	}

	local labels = {}
	for index, tab in ipairs(tabs) do labels[index] = tab[1] end
	Pages.chips(current.Frame, labels, nil, function(index)
		settingsTab = index
		if scroll then scroll:Destroy() end
		order = 0
		scroll = UI.scroll(current.Frame, {Position = UDim2.fromOffset(0, 54), Size = UDim2.new(1, 0, 1, -42)})
		UI.list(scroll, 8)
		UI.new("UIPadding", {
			PaddingRight = UDim.new(0, 12), PaddingLeft = UDim.new(0, 3), PaddingTop = UDim.new(0, 3), PaddingBottom = UDim.new(0, 8),
		}, scroll)
		tabs[index][2]()
		Theme.tween(scroll, 0.3, {Position = UDim2.fromOffset(0, 42)})
	end)(settingsTab)
end

---------------------------------------------------------------------------
-- Navigation and start
---------------------------------------------------------------------------
Pages.Info = {
	Accessories = {Note = "Click an item to preview it", Build = catalogPage(CATALOG.Accessories)},
	Clothing = {Note = "Classic and layered clothing", Build = catalogPage(CATALOG.Clothing)},
	Bundles = {Note = "Click a bundle to see its pieces", Build = catalogPage(CATALOG.Bundles)},
	Animations = {Note = "Needs an R15 avatar", Build = catalogPage(CATALOG.Animations)},
	["Item ID"] = {Title = "Find by ID", Note = "Paste an ID to preview and wear it", Build = lookupPage},
	Emotes = {
		Title = "Emote wheel", Note = "Click an emote to see it move",
		Build = catalogPage(CATALOG.Emotes, {Height = WHEEL_HEIGHT, Build = wheelStrip}),
	},
	Skin = {Title = "Skin color", Note = "Pick a body part, then a color", Build = skinPage},
	Outfits = {Note = "Saves everything you wear, bundles too", Build = outfitsPage},
	Favorites = {Note = "Items and bundles you starred", Build = favoritesPage},
	Studio = {Title = "Accessory studio", Note = "Changes are saved with your outfit", Build = studioPage},
	Settings = {Note = "Saved automatically", Build = settingsPage},
}

for index, name in ipairs({"Accessories", "Clothing", "Bundles", "Animations", "Emotes", "Item ID", "Skin", "Outfits", "Favorites", "Studio", "Settings"}) do
	local button = UI.button(navHolder, name, "ghost", {
		Size = UDim2.new(1, 0, 0, 36), LayoutOrder = index, TextXAlignment = Enum.TextXAlignment.Left, BackgroundTransparency = 1,
	}, function() Pages.open(name) end)
	UI.pad(button, 0, 14)
	button.MouseEnter:Connect(function()
		if page.Name ~= name then Theme.paint(button, "TextColor3", "Text", true) end
	end)
	button.MouseLeave:Connect(function()
		Theme.paint(button, "TextColor3", page.Name == name and "OnAccent" or "Muted", true)
	end)
	Pages.Info[name].Index = index
	navButtons[name] = button
end

local busy = false
function UI.refreshFooter()
	footer.Text = busy and "Dressing your avatar..." or (Settings.UI.ToggleKey .. " shows or hides this window")
end
UI.refreshFooter()
table.insert(Avatar.OnBusy, function(state)
	busy = state
	busyBar.Visible = state
	UI.refreshFooter()
end)
table.insert(Avatar.OnChanged, function(done)
	refreshWearing()
	for _, refresh in pairs(page and page.OnLook or {}) do refresh() end
	if done then Preview.refresh() end
end)

-- v1 left a music player behind in SoundService.
local oldMusic = SoundService:FindFirstChild("LarpatarRelaxingMusic")
if oldMusic then oldMusic:Destroy() end

-- The wear sound plays for single items, bundles and outfits alike.
for _, action in ipairs({"wear", "setLook"}) do
	local original = Avatar[action]
	Avatar[action] = function(...)
		local done = original(...)
		if done then play(wearSound) end
		return done
	end
end

Pages.open("Accessories")
UI.setVisible(true)
Avatar.start()
Net.start()
end -- main

-- If startup fails, show the reason on screen instead of showing nothing.
local ok, problem = xpcall(main, function(message)
	return tostring(message) .. "\n" .. debug.traceback()
end)
if not ok then
	warn("[Larpatar] failed to start: " .. tostring(problem))
	local errorGui = Instance.new("ScreenGui")
	errorGui.Name = "LarpatarError"
	errorGui.ResetOnSpawn = false
	errorGui.DisplayOrder = 100
	local box = Instance.new("TextBox")
	box.Size = UDim2.new(0, 560, 0, 220)
	box.Position = UDim2.new(0.5, -280, 0.5, -110)
	box.BackgroundColor3 = Color3.fromRGB(30, 22, 26)
	box.TextColor3 = Color3.fromRGB(255, 190, 190)
	box.TextSize = 14
	box.TextWrapped = true
	box.TextEditable = false
	box.ClearTextOnFocus = false
	box.TextXAlignment = Enum.TextXAlignment.Left
	box.TextYAlignment = Enum.TextYAlignment.Top
	box.Text = "Larpatar could not start. Send this text:\n\n" .. tostring(problem)
	box.Parent = errorGui
	errorGui.Parent = game:GetService("Players").LocalPlayer:WaitForChild("PlayerGui")
	task.delay(60, function() errorGui:Destroy() end)
end
