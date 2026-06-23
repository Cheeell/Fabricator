-- COMPUTER PROGRAM (runs on the Main Computer)
-- File: autocraft.lua
-- ComputerCraft Advanced Autocraft System
-- Supports Create mod storage with auto-detection
-- Place items in barrel slots: 3,4,5,12,13,14,21,22,23

-- ====== CONFIGURATION ======
-- UPDATE THESE IDs to match your setup!
-- Use peripheral.getNames() to find peripheral IDs
local BARREL_ID = "minecraft:barrel_2"
local TURTLE_ID = "turtle_3"
local MONITOR_ID = "monitor_2"

-- Turtle's COMPUTER ID for rednet (different from peripheral ID!)
-- Set to nil for auto-detect, or set manually if you know it
local TURTLE_COMPUTER_ID = 1

-- EXPLICIT STORAGE WHITELIST (optional)
-- If set, ONLY these peripherals are treated as Create storage.
-- Leave empty {} for full auto-detect.
-- Example: {"create:item_vault_0", "storagedrawers:drawer_controller_0"}
local STORAGE_WHITELIST = {}

-- Timing settings (reduce delays to speed up turtle crafting)
local DELAY_TRANSFER = 0
local DELAY_AFTER_CRAFT = 0
local DELAY_BATCH_STEP = 0
local DELAY_UI_FEEDBACK = 0

-- Barrel slots that map to the 3x3 crafting grid
local BARREL_SLOTS = {3, 4, 5, 12, 13, 14, 21, 22, 23}

-- Turtle uses 4x4 grid (slots 1-16), but we only use top-left 3x3
-- Barrel 3x3 pattern maps to turtle slots: 1,2,3,5,6,7,9,10,11
local TURTLE_CRAFT_SLOTS = {1, 2, 3, 5, 6, 7, 9, 10, 11}

-- ====== GLOBALS ======
local barrel = peripheral.wrap(BARREL_ID)
local monitor = peripheral.wrap(MONITOR_ID)
local recipes = {}
local storageDevices = {}
local processWorkstations = {}
local selectedWorkstationIndex = 1
local workstationPage = 1
local workstationFilterKind = nil -- nil/all, "smelt", "cut"

-- Verify peripherals are wrapped correctly
if not barrel then
    print("ERROR: Barrel not found at " .. BARREL_ID)
    print("Available peripherals:")
    for _, name in ipairs(peripheral.getNames()) do
        print("  - " .. name .. " (" .. peripheral.getType(name) .. ")")
    end
    error("Barrel peripheral required! Update BARREL_ID in config.")
end

if not monitor then
    print("WARNING: Monitor not found at " .. MONITOR_ID)
    print("Touch UI will be disabled.")
end

-- ====== REDNET SETUP ======
local modem = peripheral.find("modem")
if modem then
    rednet.open(peripheral.getName(modem))
    print("Rednet opened")
else
    print("WARNING: No modem found!")
end

-- ====== FIND TURTLE ======
function findTurtle()
    -- If manually set, just verify it
    if TURTLE_COMPUTER_ID then
        print("Using manual turtle computer ID: " .. TURTLE_COMPUTER_ID)
        
        if modem then
            print("Pinging turtle to verify...")
            rednet.send(TURTLE_COMPUTER_ID, {command = "ping"})
            
            local timer = os.startTimer(3)
            while true do
                local event, senderID, message = os.pullEvent()
                if event == "rednet_message" and senderID == TURTLE_COMPUTER_ID then
                    if type(message) == "table" and message.status == "ready" then
                        print("Turtle verified! Connected.")
                        return true
                    end
                elseif event == "timer" and senderID == timer then
                    print("WARNING: Turtle set to ID " .. TURTLE_COMPUTER_ID .. " but not responding!")
                    print("Check: 1) Turtle program running? 2) Wireless modems on both?")
                    return false
                end
            end
        else
            print("WARNING: No modem for rednet!")
            return false
        end
    end
    
    -- Auto-detect mode
    if not modem then
        print("ERROR: No modem - cannot find turtle via rednet")
        return false
    end

    print("Searching for turtle (auto-detect)...")
    rednet.broadcast({command = "ping"})

    local timeout = 5
    local timer = os.startTimer(timeout)

    while true do
        local event, senderID, message = os.pullEvent()

        if event == "rednet_message" then
            if type(message) == "table" and message.status == "ready" then
                TURTLE_COMPUTER_ID = senderID
                print("Found turtle! Computer ID: " .. senderID)
                print("TIP: Set TURTLE_COMPUTER_ID = " .. senderID .. " in config to skip auto-detect")
                return true
            end
        elseif event == "timer" and senderID == timer then
            break
        end
    end

    print("Turtle not found!")
    print("Make sure:")
    print("  1. Turtle program (turtle_craft.lua) is running")
    print("  2. Both have wireless modems attached")
    print("  3. Modems are on same wireless network")
    return false
end


-- ====== CREATE STORAGE AUTO-DETECT ======
-- IMPORTANT: The barrel (BARREL_ID) is NEVER treated as storage.
-- It is the USER interface only (manual input of patterns + result retrieval).
-- Only dedicated Create/storage peripherals are added to storageDevices.

-- Peripherals that must NEVER be scanned as storage
local EXCLUDED_PERIPHERALS = {
    [BARREL_ID] = true,    -- Barrel = user interface only
    [TURTLE_ID] = true,    -- Turtle = crafter
    [MONITOR_ID] = true,   -- Monitor = display
}

-- Known Create mod & storage peripheral type patterns
local STORAGE_TYPE_PATTERNS = {
    "vault",                          -- Create: item vaults
    "create",                         -- Create mod blocks
    "drawer",                         -- Storage Drawers
    "storage",                        -- Generic storage
    "chest",                          -- Chests
    "shulker",                        -- Shulker boxes
    "barrel",                         -- Other barrels (NOT our BARREL_ID)
    "inventory",                      -- Generic inventory
}

-- Build a quick lookup set from the whitelist
local whitelistLookup = {}
for _, name in ipairs(STORAGE_WHITELIST) do
    whitelistLookup[name] = true
end

local function isStorageType(pType)
    if not pType then return false end
    local lower = string.lower(pType)
    for _, pattern in ipairs(STORAGE_TYPE_PATTERNS) do
        if string.find(lower, pattern) then
            return true
        end
    end
    return false
end

function scanCreateStorage()
    local peripherals = peripheral.getNames()
    storageDevices = {}
    local excludedCount = 0

    print("Scanning peripherals for storage...")
    for _, name in ipairs(peripherals) do
        -- RULE 1: Never include our own core peripherals (barrel, turtle, monitor)
        if EXCLUDED_PERIPHERALS[name] then
            print("  [SKIP - user/craft device] " .. name)
            excludedCount = excludedCount + 1

        -- RULE 2: If whitelist is set, only accept whitelisted names
        elseif #STORAGE_WHITELIST > 0 and not whitelistLookup[name] then
            -- not in whitelist, skip silently
            excludedCount = excludedCount + 1

        else
            local pType = peripheral.getType(name)
            local ok, dev = pcall(peripheral.wrap, name)

            if ok and dev then
                -- Must have a list() method to be a usable inventory
                local hasList = pcall(function() return dev.list() end)

                if hasList then
                    -- If using whitelist, accept it. Otherwise check the type pattern.
                    if #STORAGE_WHITELIST > 0 or isStorageType(pType) then
                        table.insert(storageDevices, {
                            name = name,
                            type = pType,
                            device = dev
                        })
                        print("  [STORAGE] " .. name .. " (" .. pType .. ")")
                    else
                        print("  [SKIP - not a storage type] " .. name .. " (" .. pType .. ")")
                        excludedCount = excludedCount + 1
                    end
                end
            end
        end
    end

    print("Storage scan complete: " .. #storageDevices .. " devices, " .. excludedCount .. " excluded")
    print("Barrel (" .. BARREL_ID .. ") is reserved for USER input only")
    scanProcessWorkstations()
    return #storageDevices
end

-- ====== PROCESS WORKSTATIONS DISABLED ======
-- Processing logic has been removed.
function inferWorkstationKind(name, pType)
    return nil
end

function scanProcessWorkstations()
    processWorkstations = {}
    return 0
end

function getFilteredWorkstations()
    local list = {}
    for _, ws in ipairs(processWorkstations) do
        if workstationFilterKind == nil or ws.kind == workstationFilterKind then
            table.insert(list, ws)
        end
    end
    table.sort(list, function(a, b)
        if a.kind == b.kind then
            return a.name < b.name
        end
        return a.kind < b.kind
    end)
    return list
end

function getWorkstationGlobalIndex(wsRef)
    if not wsRef then return nil end
    for i, ws in ipairs(processWorkstations) do
        if ws == wsRef or ws.name == wsRef.name then
            return i
        end
    end
    return nil
end

function findItemInStorage(itemName)
    for _, storage in ipairs(storageDevices) do
        -- Defensive: NEVER read from the barrel (user-only device)
        if storage.name == BARREL_ID then
            -- this should never happen, but guard anyway
        else
            local ok, items = pcall(storage.device.list)
            if ok and items then
                for slot, item in pairs(items) do
                    if item.name == itemName and item.count > 0 then
                        return storage, slot, item.count
                    end
                end
            end
        end
    end
    return nil, nil, 0
end

-- Pull item FROM storage directly to TURTLE (faster for autocrafting!)
function pullItemFromStorageToTurtle(itemName, count, turtleSlot)
    local remaining = count
    local movedTotal = 0

    -- Pull from multiple inventories/slots until fulfilled.
    for _, storage in ipairs(storageDevices) do
        if remaining <= 0 then break end
        if storage.name ~= BARREL_ID then
            local okList, items = pcall(storage.device.list)
            if okList and items then
                for slot, item in pairs(items) do
                    if remaining <= 0 then break end
                    if item.name == itemName and item.count > 0 then
                        local toMove = math.min(item.count, remaining)
                        local okPush, pushed = pcall(storage.device.pushItems, TURTLE_ID, slot, toMove, turtleSlot)
                        if okPush and pushed and pushed > 0 then
                            movedTotal = movedTotal + pushed
                            remaining = remaining - pushed
                        end
                    end
                end
            end
        end
    end

    if movedTotal > 0 then
        print("  Storage -> Turtle slot " .. turtleSlot .. ": " .. itemName .. " (" .. movedTotal .. "/" .. count .. ")")
    end
    return movedTotal
end

-- Pull item FROM storage to barrel (used for manual recipe learning)
function pullItemFromStorageToBarrel(itemName, count, targetBarrelSlot)
    local remaining = count
    local movedTotal = 0

    for _, storage in ipairs(storageDevices) do
        if remaining <= 0 then break end
        if storage.name ~= BARREL_ID then
            local okList, items = pcall(storage.device.list)
            if okList and items then
                for slot, item in pairs(items) do
                    if remaining <= 0 then break end
                    if item.name == itemName and item.count > 0 then
                        local toMove = math.min(item.count, remaining)
                        local okPush, pushed = pcall(storage.device.pushItems, BARREL_ID, slot, toMove, targetBarrelSlot)
                        if okPush and pushed and pushed > 0 then
                            movedTotal = movedTotal + pushed
                            remaining = remaining - pushed
                        end
                    end
                end
            end
        end
    end

    return movedTotal
end

-- Push item FROM barrel INTO storage (for returning crafted results, optional)
function pushItemToStorage(itemName, count, fromBarrelSlot)
    for _, storage in ipairs(storageDevices) do
        if storage.name ~= BARREL_ID then
            local ok, moved = pcall(barrel.pushItems, storage.name, fromBarrelSlot, count)
            if ok and moved and moved > 0 then
                return moved
            end
        end
    end
    return 0
end

-- Push ALL items from barrel into storage devices.
-- After process crafting, results end up in the barrel via pullAnyOutput.
-- This function ensures they are moved to proper storage.
-- Returns total items moved.
function pushAllBarrelToStorage()
    local totalMoved = 0
    if not barrel then return totalMoved end
    
    for slot = 1, barrel.size() do
        local item = barrel.getItemDetail(slot)
        if item and item.count > 0 then
            local moved = pushItemToStorage(item.name, item.count, slot)
            totalMoved = totalMoved + moved
        end
    end
    
    if totalMoved > 0 then
        print("  Barrel -> Storage: " .. totalMoved .. " items transferred")
    end
    return totalMoved
end

-- ====== ITEM TRANSFER: BARREL -> TURTLE (for recipe learning only) ======
function pushItemsFromBarrelToTurtle()
    print("Transferring items from barrel to turtle (for learning)...")
    
    if not barrel then
        print("ERROR: Barrel peripheral not available!")
        return false
    end
    
    -- Clear turtle first
    print("Clearing turtle inventory...")
    for slot = 1, 16 do
        local ok, pulled = pcall(barrel.pullItems, TURTLE_ID, slot, 64)
        -- Ignore errors
    end
    
    os.sleep(DELAY_TRANSFER)
    
    local totalMoved = 0
    for i = 1, 9 do
        local barrelSlot = BARREL_SLOTS[i]
        local turtleSlot = TURTLE_CRAFT_SLOTS[i]  -- Map to 4x4 grid correctly!
        local item = barrel.getItemDetail(barrelSlot)
        if item then
            -- Try to push items to turtle
            local ok, moved = pcall(barrel.pushItems, TURTLE_ID, barrelSlot, 1, turtleSlot)
            
            if ok and moved and moved > 0 then
                print("  Barrel slot " .. barrelSlot .. " -> Turtle slot " .. turtleSlot .. " (" .. item.name .. ")")
                totalMoved = totalMoved + moved
            else
                print("  WARNING: Failed to push from slot " .. barrelSlot)
            end
        end
    end
    
    if totalMoved == 0 then
        print("ERROR: No items were transferred to turtle!")
        print("Check that TURTLE_ID '" .. TURTLE_ID .. "' is correct")
        return false
    end
    
    print("Successfully transferred " .. totalMoved .. " items to turtle")
    return true
end

-- ====== ITEM TRANSFER: TURTLE -> BARREL ======
function pullItemsFromTurtle()
    print("Pulling items from turtle back to barrel...")
    
    if not barrel then
        print("ERROR: Barrel peripheral not available!")
        return 0
    end
    
    local totalPulled = 0

    for turtleSlot = 1, 16 do
        -- Try to pull from this turtle slot into the barrel
        -- Don't specify barrel slot - let it auto-stack
        local ok, pulled = pcall(barrel.pullItems, TURTLE_ID, turtleSlot, 64)
        if ok and pulled and pulled > 0 then
            totalPulled = totalPulled + pulled
        end
    end

    print("Pulled " .. totalPulled .. " items back to barrel")
    
    if totalPulled == 0 then
        print("WARNING: No items pulled from turtle")
        print("Turtle may be empty, or TURTLE_ID may be wrong")
    end
    
    return totalPulled
end

-- ====== SEND CRAFT COMMAND TO TURTLE ======
function sendCraftCommand()
    if not TURTLE_COMPUTER_ID then
        print("ERROR: Turtle not connected!")
        return false, "Turtle not connected"
    end

    rednet.send(TURTLE_COMPUTER_ID, {command = "craft"})

    print("Waiting for turtle to craft...")
    local timeout = 15
    local timer = os.startTimer(timeout)

    while true do
        local event, senderID, message = os.pullEvent()

        if event == "rednet_message" and senderID == TURTLE_COMPUTER_ID then
            if type(message) == "table" then
                if message.success then
                    return true, message.result, message.count
                else
                    return false, message.error or "Craft failed"
                end
            end
        elseif event == "timer" and senderID == timer then
            return false, "Turtle timeout - no response"
        end
    end
end

-- ====== MONITOR DISPLAY & TOUCH UI ======
-- UI State Machine
local UI_STATE = {
    MAIN_MENU = 1,
    RECIPE_LIST = 2,
    LEARN_RECIPE = 3,
    LEARN_PROCESS = 4,
    CRAFTING = 5,
}

local currentState = UI_STATE.MAIN_MENU
local currentPage = 1
local recipesPerPage = 6
local selectedRecipeIndex = nil
local selectedQuantity = 1
local learnPattern = {}  -- For learning recipes on monitor

-- Sorting and filtering state
local SORT_MODE = {
    NAME = 1,
    MOD = 2,
    RECENT = 3,
}
local currentSortMode = SORT_MODE.NAME
local currentModFilter = nil  -- nil = all mods, or "minecraft", "cobblemon", etc.
local availableMods = {}  -- List of mod names found in recipes

function clearMonitor()
    if monitor then
        monitor.clear()
        monitor.setBackgroundColor(colors.black)
        monitor.setTextColor(colors.white)
        monitor.setCursorPos(1, 1)
        monitor.setTextScale(0.5)
    end
end

function drawButton(x, y, width, height, text, bgColor, textColor, centerText)
    if not monitor then return end
    
    height = height or 1
    centerText = centerText == nil and true or centerText
    
    monitor.setBackgroundColor(bgColor)
    monitor.setTextColor(textColor)
    
    -- Draw button background
    for row = 0, height - 1 do
        monitor.setCursorPos(x, y + row)
        monitor.write(string.rep(" ", width))
    end
    
    -- Draw text (centered by default)
    if centerText then
        local textX = x + math.floor((width - #text) / 2)
        local textY = y + math.floor(height / 2)
        monitor.setCursorPos(textX, textY)
        monitor.write(text)
    else
        monitor.setCursorPos(x + 1, y)
        monitor.write(text)
    end
    
    -- Reset colors
    monitor.setBackgroundColor(colors.black)
    monitor.setTextColor(colors.white)
end

function drawHeader(title)
    if not monitor then return end
    
    local w, h = monitor.getSize()
    
    -- Header bar
    monitor.setBackgroundColor(colors.blue)
    monitor.setTextColor(colors.white)
    monitor.setCursorPos(1, 1)
    monitor.write(string.rep(" ", w))
    
    -- Title
    local titleX = math.floor((w - #title) / 2)
    monitor.setCursorPos(titleX, 1)
    monitor.write(title)
    
    -- Reset
    monitor.setBackgroundColor(colors.black)
    monitor.setTextColor(colors.white)
end

-- ====== MAIN MENU SCREEN ======
function drawMainMenu()
    clearMonitor()
    local w, h = monitor.getSize()
    
    drawHeader("AUTOCRAFT SYSTEM v2.5")
    
    -- Info
    monitor.setCursorPos(2, 3)
    monitor.setTextColor(colors.lightGray)
    monitor.write("Recipes: " .. #recipes)
    monitor.setCursorPos(2, 4)
    monitor.write("Storage: " .. #storageDevices)
    monitor.setCursorPos(2, 5)
    monitor.setTextColor(TURTLE_COMPUTER_ID and colors.lime or colors.red)
    monitor.write("Turtle: " .. (TURTLE_COMPUTER_ID and "Online" or "Offline"))
    
    monitor.setTextColor(colors.white)
    
    -- Large buttons
    local btnY = 8
    local btnHeight = 3
    local btnWidth = w - 4
    
    drawButton(3, btnY, btnWidth, btnHeight, "CRAFT RECIPES", colors.green, colors.white)
    drawButton(3, btnY + btnHeight + 1, btnWidth, btnHeight, "LEARN NEW RECIPE", colors.orange, colors.white)
    -- Processing disabled
    drawButton(3, btnY + (btnHeight + 1) * 2, btnWidth, btnHeight, "PROCESSING DISABLED", colors.gray, colors.white)
    
    -- Footer
    monitor.setCursorPos(2, h - 1)
    monitor.setTextColor(colors.gray)
    monitor.write("Touch to select")
end

-- ====== RECIPE LIST SCREEN (with sorting & filtering) ======
function drawRecipeList()
    clearMonitor()
    local w, h = monitor.getSize()
    
    drawHeader("CRAFT RECIPES")
    
    if #recipes == 0 then
        monitor.setCursorPos(2, math.floor(h / 2))
        monitor.setTextColor(colors.gray)
        monitor.write("No recipes yet!")
        monitor.setCursorPos(2, math.floor(h / 2) + 1)
        monitor.write("Learn one first.")
        
        drawButton(2, h - 2, 12, 2, "< BACK", colors.red, colors.white)
        return
    end
    
    -- Get filtered and sorted recipes
    local displayRecipes = getFilteredAndSortedRecipes()
    local totalRecipes = #displayRecipes
    
    -- Filter/Sort bar (row 2)
    local filterY = 2
    monitor.setCursorPos(2, filterY)
    monitor.setTextColor(colors.lightGray)
    
    -- Sort buttons
    local sortBtnWidth = 6
    local sortX = 2
    
    drawButton(sortX, filterY, sortBtnWidth, 1, "Name", 
        currentSortMode == SORT_MODE.NAME and colors.cyan or colors.gray,
        currentSortMode == SORT_MODE.NAME and colors.black or colors.white)
    
    drawButton(sortX + sortBtnWidth + 1, filterY, sortBtnWidth, 1, "Mod",
        currentSortMode == SORT_MODE.MOD and colors.cyan or colors.gray,
        currentSortMode == SORT_MODE.MOD and colors.black or colors.white)
    
    drawButton(sortX + (sortBtnWidth + 1) * 2, filterY, sortBtnWidth, 1, "New",
        currentSortMode == SORT_MODE.RECENT and colors.cyan or colors.gray,
        currentSortMode == SORT_MODE.RECENT and colors.black or colors.white)
    
    -- Mod filter button (cycles through mods)
    local filterBtnX = sortX + (sortBtnWidth + 1) * 3
    local filterText = currentModFilter or "All"
    if #filterText > 8 then
        filterText = string.sub(filterText, 1, 5) .. "..."
    end
    
    drawButton(filterBtnX, filterY, 9, 1, filterText,
        currentModFilter and colors.orange or colors.gray,
        colors.white)
    
    monitor.setTextColor(colors.white)
    
    -- Calculate pagination - maximize recipes per page
    local availableHeight = h - 10  -- Less space due to filter bar
    local maxRecipes = math.floor(availableHeight / 2)
    recipesPerPage = math.max(4, maxRecipes)
    
    local totalPages = math.ceil(totalRecipes / recipesPerPage)
    local startIdx = (currentPage - 1) * recipesPerPage + 1
    local endIdx = math.min(startIdx + recipesPerPage - 1, totalRecipes)
    
    -- Draw recipes list (left side)
    local listWidth = math.floor(w * 0.5)
    local startY = 4  -- Moved down to make room for filter bar
    
    monitor.setCursorPos(2, startY)
    monitor.setTextColor(colors.lightGray)
    monitor.write("Recipes (" .. totalRecipes .. " | Page " .. currentPage .. "/" .. totalPages .. "):")
    
    for i = startIdx, endIdx do
        local recipe = displayRecipes[i]  -- Use filtered list!
        local relativeIdx = i - startIdx
        local y = startY + 2 + (relativeIdx * 2)
        
        local isSelected = (recipe == selectedRecipeIndex)
        local bgColor = isSelected and colors.cyan or colors.gray
        local textColor = isSelected and colors.black or colors.white
        
        -- Recipe button
        drawButton(2, y, listWidth - 2, 1, "", bgColor, textColor, false)
        
        monitor.setCursorPos(3, y)
        local name = recipe.name
        if #name > listWidth - 4 then
            name = string.sub(name, 1, listWidth - 7) .. "..."
        end
        monitor.write(name)
    end
    
    monitor.setTextColor(colors.white)
    
    -- Right side: Selected recipe details with quantity selector
    local rightX = listWidth + 2
    local rightWidth = w - listWidth - 2
    
    if selectedRecipeIndex then
        local recipe = selectedRecipeIndex  -- selectedRecipeIndex is now the recipe object itself
        
        -- Recipe info box
        monitor.setCursorPos(rightX, startY)
        monitor.setTextColor(colors.yellow)
        monitor.write("Selected:")
        
        monitor.setCursorPos(rightX, startY + 1)
        monitor.setTextColor(colors.white)
        local recipeName = recipe.name
        if #recipeName > rightWidth then
            recipeName = string.sub(recipeName, 1, rightWidth - 3) .. "..."
        end
        monitor.write(recipeName)
        
        monitor.setCursorPos(rightX, startY + 2)
        monitor.setTextColor(colors.lightGray)
        local output = recipe.count .. "x " .. (recipe.result:match(":(.+)") or recipe.result)
        if #output > rightWidth then
            output = string.sub(output, 1, rightWidth - 3) .. "..."
        end
        monitor.write(output)
        
        -- Quantity selector (OPTIMIZED - calculate once!)
        monitor.setCursorPos(rightX, startY + 4)
        monitor.setTextColor(colors.white)
        monitor.write("Quantity:")
        
        local quantities = {1, 2, 5, 10, 16, 32, 64}
        local qtyY = startY + 5
        local qtyBtnWidth = 5
        
        -- Fast quantity evaluation for visible buttons
        local recipeIdx = getRecipeIndexByRef(recipe)
        local availableByQty, maxCraftable = calculateAvailableQuantities(recipe, recipeIdx, quantities)
        if type(maxCraftable) ~= "number" or maxCraftable < 0 then
            maxCraftable = 0
        end
        
        -- Draw quantity buttons using cached calculation
        for i, qty in ipairs(quantities) do
            local row = math.floor((i - 1) / 2)
            local col = (i - 1) % 2
            local x = rightX + (col * (qtyBtnWidth + 1))
            local y = qtyY + row
            
            local canCraft = availableByQty[qty] == true
            local isSelected = (qty == selectedQuantity)
            
            local bgColor
            local textColor
            
            if isSelected then
                bgColor = canCraft and colors.lime or colors.red
                textColor = colors.black
            else
                bgColor = canCraft and colors.green or colors.gray
                textColor = colors.white
            end
            
            -- If panel is narrow, use a slightly smaller button width so text remains visible.
            local actualBtnWidth = (rightWidth < 12) and 4 or qtyBtnWidth
            drawButton(x, y, actualBtnWidth, 1, "x" .. qty, bgColor, textColor)
        end
        
        -- Resource status (show max craftable)
        local statusY = qtyY + 4
        
        monitor.setCursorPos(rightX, statusY)
        if maxCraftable >= selectedQuantity then
            monitor.setTextColor(colors.lime)
            monitor.write("Ready!")
            monitor.setCursorPos(rightX, statusY + 1)
            monitor.setTextColor(colors.lightGray)
            monitor.write("Max: x" .. maxCraftable)
        else
            monitor.setTextColor(colors.red)
            monitor.write("Max: x" .. maxCraftable)
            
            -- Show what's missing for selected quantity
            local canCraftSelected, missingItems = checkRecipeAvailability(recipe, selectedQuantity, recipeIdx)
            if #missingItems > 0 then
                local missing = missingItems[1]
                monitor.setCursorPos(rightX, statusY + 1)
                local shortName = missing.item:match(":(.+)") or missing.item
                if #shortName > rightWidth - 4 then
                    shortName = string.sub(shortName, 1, rightWidth - 7) .. "..."
                end
                monitor.write(shortName)
                monitor.setCursorPos(rightX, statusY + 2)
                monitor.setTextColor(colors.orange)
                monitor.write(missing.have .. "/" .. missing.needed)
            end
        end
        
        monitor.setTextColor(colors.white)
        
        -- Hint: tap quantity to craft
        monitor.setCursorPos(rightX, h - 3)
        monitor.setTextColor(colors.yellow)
        monitor.write("Tap qty to craft")
    else
        -- No recipe selected
        monitor.setCursorPos(rightX, startY + 5)
        monitor.setTextColor(colors.gray)
        monitor.write("Select a recipe")
        monitor.setCursorPos(rightX, startY + 6)
        monitor.write("from the list")
    end
    
    monitor.setTextColor(colors.white)
    
    -- Navigation buttons (bottom left)
    if totalPages > 1 then
        if currentPage > 1 then
            drawButton(2, h - 2, 10, 2, "< PREV", colors.blue, colors.white)
        end
        if currentPage < totalPages then
            drawButton(13, h - 2, 10, 2, "NEXT >", colors.blue, colors.white)
        end
    end
    
    -- Back button
    drawButton(24, h - 2, 10, 2, "BACK", colors.red, colors.white)
end

-- ====== RECIPE DETAIL SCREEN ======
function drawRecipeDetail()
    clearMonitor()
    local w, h = monitor.getSize()
    
    local recipe = recipes[selectedRecipeIndex]
    if not recipe then
        currentState = UI_STATE.RECIPE_LIST
        drawRecipeList()
        return
    end
    
    drawHeader(recipe.name)
    
    -- Recipe info
    monitor.setCursorPos(2, 3)
    monitor.setTextColor(colors.yellow)
    monitor.write("Output: " .. recipe.count .. "x " .. recipe.result)
    
    -- Pattern preview (mini 3x3)
    monitor.setTextColor(colors.white)
    monitor.setCursorPos(2, 5)
    monitor.write("Pattern:")
    
    for row = 0, 2 do
        monitor.setCursorPos(2, 6 + row)
        for col = 1, 3 do
            local idx = row * 3 + col
            if recipe.pattern[idx] then
                monitor.setTextColor(colors.lime)
                monitor.write("[X] ")
            else
                monitor.setTextColor(colors.gray)
                monitor.write("[ ] ")
            end
        end
    end
    
    monitor.setTextColor(colors.white)
    
    -- Quantity selection with availability check
    monitor.setCursorPos(2, 10)
    monitor.write("Select Quantity:")
    
    local quantities = {1, 2, 5, 10, 16, 32, 64}
    local qtyY = 12
    local qtyX = 2
    local qtyWidth = 8
    
    -- Check availability for each quantity
    local availabilityCache = {}
    for i, qty in ipairs(quantities) do
        availabilityCache[qty] = checkRecipeAvailability(recipe, qty)
    end
    
    for i, qty in ipairs(quantities) do
        local x = qtyX + ((i - 1) % 4) * (qtyWidth + 1)
        local y = qtyY + math.floor((i - 1) / 4) * 2
        
        local canCraft = availabilityCache[qty]
        local isSelected = (qty == selectedQuantity)
        
        -- Color based on availability and selection
        local bgColor
        local textColor
        
        if isSelected then
            bgColor = canCraft and colors.lime or colors.red
            textColor = colors.black
        else
            bgColor = canCraft and colors.green or colors.gray
            textColor = colors.white
        end
        
        drawButton(x, y, qtyWidth, 1, "x" .. qty, bgColor, textColor)
    end
    
    -- Show resource status below quantities
    local canCraftSelected, missingItems = checkRecipeAvailability(recipe, selectedQuantity)
    
    if not canCraftSelected and #missingItems > 0 then
        monitor.setCursorPos(2, qtyY + 4)
        monitor.setTextColor(colors.red)
        monitor.write("Missing resources:")
        
        local msgY = qtyY + 5
        for i, missing in ipairs(missingItems) do
            if i <= 2 then  -- Show first 2 missing items
                monitor.setCursorPos(2, msgY + i - 1)
                local shortName = missing.item:match(":(.+)") or missing.item
                monitor.write(shortName .. ": " .. missing.have .. "/" .. missing.needed)
            end
        end
        monitor.setTextColor(colors.white)
    else
        monitor.setCursorPos(2, qtyY + 4)
        monitor.setTextColor(colors.lime)
        monitor.write("Resources available!")
        monitor.setTextColor(colors.white)
    end
    
    -- Craft button (green if available, gray if not)
    local craftBtnColor = canCraftSelected and colors.green or colors.gray
    local craftBtnText = canCraftSelected and colors.white or colors.lightGray
    drawButton(2, h - 4, w - 3, 2, "CRAFT x" .. selectedQuantity, craftBtnColor, craftBtnText)
    
    -- Back button
    drawButton(2, h - 2, 12, 2, "< BACK", colors.red, colors.white)
end

-- ====== LEARN RECIPE SCREEN ======
function drawLearnRecipe()
    clearMonitor()
    local w, h = monitor.getSize()
    
    drawHeader("LEARN RECIPE")
    
    monitor.setCursorPos(2, 3)
    monitor.setTextColor(colors.yellow)
    monitor.write("Place items in barrel:")
    monitor.setTextColor(colors.gray)
    monitor.setCursorPos(2, 4)
    monitor.write("Slots 3,4,5,12,13,14,21,22,23")
    
    monitor.setTextColor(colors.white)
    monitor.setCursorPos(2, 6)
    monitor.write("Barrel Pattern (3x3):")
    
    -- Show current barrel pattern
    local pattern = getBarrelPattern()
    for row = 0, 2 do
        monitor.setCursorPos(2, 8 + row)
        for col = 1, 3 do
            local idx = row * 3 + col
            if pattern[idx] then
                monitor.setTextColor(colors.lime)
                monitor.write("[X] ")
            else
                monitor.setTextColor(colors.gray)
                monitor.write("[ ] ")
            end
        end
    end
    
    monitor.setTextColor(colors.white)
    
    -- Instructions
    monitor.setCursorPos(2, 12)
    monitor.setTextColor(colors.cyan)
    monitor.write("Touch LEARN to start")
    monitor.setTextColor(colors.gray)
    monitor.setCursorPos(2, 13)
    monitor.write("Auto-names from result")
    monitor.setCursorPos(2, 14)
    monitor.write("No computer input needed!")
    
    monitor.setTextColor(colors.white)
    
    -- Buttons
    drawButton(2, h - 4, w - 3, 2, "LEARN RECIPE NOW", colors.orange, colors.white)
    drawButton(2, h - 2, 12, 2, "< BACK", colors.red, colors.white)
end

-- ====== LEARN PROCESS SCREEN (DISABLED) ======
function drawLearnProcess()
    clearMonitor()
    local w, h = monitor.getSize()

    drawHeader("PROCESSING DISABLED")
    monitor.setCursorPos(2, 4)
    monitor.setTextColor(colors.red)
    monitor.write("Processing features removed")
    monitor.setCursorPos(2, 6)
    monitor.setTextColor(colors.gray)
    monitor.write("This build only supports")
    monitor.setCursorPos(2, 7)
    monitor.write("manual crafting recipes.")

    drawButton(2, h - 2, 12, 2, "< BACK", colors.red, colors.white)
end

-- Show approval screen with +/- input count adjustment.
-- Returns: approved (bool), inputCount (number)
function requestApprovalOnMonitor(resultName, wsName, pattern)
    if not monitor then return true, 1 end
    
    local inputCount = 0
    if pattern then
        for i = 1, 9 do
            if pattern[i] then
                inputCount = inputCount + 1
            end
        end
    end
    if inputCount == 0 then inputCount = 1 end
    
    clearMonitor()
    local w, h = monitor.getSize()
    drawHeader("APPROVE PROCESS RECIPE")
    
    monitor.setCursorPos(2, 4)
    monitor.setTextColor(colors.yellow)
    monitor.write("Result: " .. (resultName or "unknown"))
    monitor.setCursorPos(2, 6)
    monitor.setTextColor(colors.lightGray)
    monitor.write("Workstation: " .. wsName)
    
    -- Input count selector
    monitor.setCursorPos(2, 8)
    monitor.setTextColor(colors.white)
    monitor.write("Inputs per operation:")
    
    local countText = "x" .. inputCount
    local countX = 2 + #"Inputs per operation:" + 2
    drawButton(countX, 8, 8, 1, countText, colors.cyan, colors.black, true)
    
    -- +/- buttons
    local minusX, minusY = 2, 10
    local plusX, plusY = 12, 10
    drawButton(minusX, minusY, 6, 2, "- 1", colors.red, colors.white)
    drawButton(minusX + 8, minusY, 6, 2, "+ 1", colors.green, colors.white)
    
    -- Minus 5 / Plus 5 for faster adjustment
    drawButton(minusX + 16, minusY, 8, 2, "- 5", colors.red, colors.white)
    drawButton(minusX + 26, minusY, 8, 2, "+ 5", colors.green, colors.white)
    
    monitor.setCursorPos(2, 14)
    monitor.setTextColor(colors.gray)
    monitor.write("Tap count to confirm")
    
    -- Approve / Decline buttons
    local approveX, approveY, approveW = 2, h - 3, 12
    local declineX, declineY, declineW = 16, h - 3, 12
    drawButton(approveX, approveY, approveW, 2, "APPROVE", colors.green, colors.white)
    drawButton(declineX, declineY, declineW, 2, "DECLINE", colors.red, colors.white)

    while true do
        local event, side, tx, ty = os.pullEvent("monitor_touch")
        if side == peripheral.getName(monitor) then
            -- Approve
            if ty >= approveY and ty < approveY + 2 and tx >= approveX and tx < approveX + approveW then
                return true, inputCount
            end
            -- Decline
            if ty >= declineY and ty < declineY + 2 and tx >= declineX and tx < declineX + declineW then
                return false, inputCount
            end
            -- Minus 1
            if ty >= minusY and ty < minusY + 2 and tx >= minusX and tx < minusX + 6 then
                if inputCount > 1 then
                    inputCount = inputCount - 1
                    -- Redraw count
                    drawButton(countX, 8, 8, 1, "x" .. inputCount, colors.cyan, colors.black, true)
                end
            end
            -- Plus 1
            if ty >= plusY and ty < plusY + 2 and tx >= plusX and tx < plusX + 6 then
                inputCount = inputCount + 1
                drawButton(countX, 8, 8, 1, "x" .. inputCount, colors.cyan, colors.black, true)
            end
            -- Minus 5
            if ty >= minusY and ty < minusY + 2 and tx >= minusX + 16 and tx < minusX + 24 then
                if inputCount > 5 then
                    inputCount = inputCount - 5
                else
                    inputCount = 1
                end
                drawButton(countX, 8, 8, 1, "x" .. inputCount, colors.cyan, colors.black, true)
            end
            -- Plus 5
            if ty >= plusY and ty < plusY + 2 and tx >= plusX + 16 and tx < plusX + 24 then
                inputCount = inputCount + 5
                drawButton(countX, 8, 8, 1, "x" .. inputCount, colors.cyan, colors.black, true)
            end
        end
    end
end

-- ====== CRAFTING PROGRESS SCREEN ======
function drawCrafting(message, isError)
    clearMonitor()
    local w, h = monitor.getSize()
    
    drawHeader("CRAFTING...")
    
    local color = isError and colors.red or colors.yellow
    monitor.setTextColor(color)
    
    -- Split message by newlines
    local lines = {}
    
    -- Split by actual newline characters
    for line in string.gmatch(message, "[^\r\n]+") do
        table.insert(lines, line)
    end
    
    -- If no lines found, treat whole message as one line
    if #lines == 0 then
        table.insert(lines, message)
    end
    
    local startY = math.floor((h - #lines) / 2)
    for i, line in ipairs(lines) do
        local x = math.floor((w - #line) / 2)
        monitor.setCursorPos(x, startY + i - 1)
        monitor.write(line)
    end
    
    monitor.setTextColor(colors.white)
end

function drawUI(statusMsg)
    if not monitor then return end
    
    -- Route to appropriate screen based on state
    if currentState == UI_STATE.MAIN_MENU then
        drawMainMenu()
    elseif currentState == UI_STATE.RECIPE_LIST then
        drawRecipeList()
    elseif currentState == UI_STATE.LEARN_RECIPE then
        drawLearnRecipe()
    elseif currentState == UI_STATE.LEARN_PROCESS then
        drawLearnProcess()
    elseif currentState == UI_STATE.CRAFTING then
        drawCrafting(statusMsg or "Processing...", false)
    end
end

-- Legacy function for backwards compatibility
function drawUILegacy(statusMsg)
    if not monitor then return end
    
    clearMonitor()
    local w, h = monitor.getSize()
    
    -- Header
    monitor.setTextColor(colors.yellow)
    monitor.setCursorPos(1, 1)
    monitor.write("================================")
    monitor.setCursorPos(1, 2)
    monitor.write("  AUTOCRAFT SYSTEM v2.1")
    monitor.setCursorPos(1, 3)
    monitor.write("================================")
    
    -- Status info
    monitor.setTextColor(colors.lightGray)
    monitor.setCursorPos(1, 5)
    monitor.write("Recipes: " .. #recipes)
    monitor.setCursorPos(1, 6)
    monitor.write("Storage: " .. #storageDevices .. " devices")
    monitor.setCursorPos(1, 7)
    monitor.setTextColor(TURTLE_COMPUTER_ID and colors.lime or colors.red)
    monitor.write("Turtle:  " .. (TURTLE_COMPUTER_ID and "Connected" or "OFFLINE"))
    
    -- Status message
    monitor.setTextColor(colors.cyan)
    monitor.setCursorPos(1, 9)
    monitor.write("Status: " .. (statusMsg or "Ready"))
    
    monitor.setTextColor(colors.white)
    
    if #recipes == 0 then
        monitor.setCursorPos(1, 12)
        monitor.setTextColor(colors.gray)
        monitor.write("No recipes yet.")
        monitor.setCursorPos(1, 13)
        monitor.write("Learn recipes in main menu.")
        return
    end
    
    -- Calculate pagination
    local totalPages = math.ceil(#recipes / recipesPerPage)
    local startIdx = (currentPage - 1) * recipesPerPage + 1
    local endIdx = math.min(startIdx + recipesPerPage - 1, #recipes)
    
    -- Draw recipes as buttons (2 columns)
    local buttonWidth = math.floor(w / 2) - 2
    local startY = 11
    local col1X = 1
    local col2X = buttonWidth + 3
    
    for i = startIdx, endIdx do
        local recipe = recipes[i]
        local relativeIdx = i - startIdx
        local col = relativeIdx % 2
        local row = math.floor(relativeIdx / 2)
        
        local x = col == 0 and col1X or col2X
        local y = startY + (row * 3)
        
        drawRecipeButton(x, y, buttonWidth, recipe, i, i == selectedRecipeIndex)
    end
    
    -- Navigation buttons at bottom
    local navY = h - 2
    if totalPages > 1 then
        -- Previous button
        if currentPage > 1 then
            drawButton(1, navY, 12, 2, "< PREV", colors.blue, colors.white)
        end
        
        -- Page indicator
        monitor.setCursorPos(math.floor(w / 2) - 3, navY)
        monitor.setTextColor(colors.lightGray)
        monitor.write("Page " .. currentPage .. "/" .. totalPages)
        
        -- Next button
        if currentPage < totalPages then
            drawButton(w - 12, navY, 12, 2, "NEXT >", colors.blue, colors.white)
        end
    end
    
    -- Craft button
    if selectedRecipeIndex then
        drawButton(math.floor(w / 2) - 6, navY + 2, 12, 2, "CRAFT", colors.lime, colors.black)
    end
    
    monitor.setTextColor(colors.white)
end

-- Touch event handler
-- Touch handler - routes to state-specific handlers
function handleTouch(x, y)
    if not monitor then return end
    
    if currentState == UI_STATE.MAIN_MENU then
        handleTouchMainMenu(x, y)
    elseif currentState == UI_STATE.RECIPE_LIST then
        handleTouchRecipeList(x, y)
    elseif currentState == UI_STATE.LEARN_RECIPE then
        handleTouchLearnRecipe(x, y)
    elseif currentState == UI_STATE.LEARN_PROCESS then
        handleTouchLearnProcess(x, y)
    end
end

-- handleTouchRecipeDetail removed - quantity tap now instant crafts

-- MAIN MENU touch handler
function handleTouchMainMenu(x, y)
    local w, h = monitor.getSize()
    local btnY = 8
    local btnHeight = 3
    
    -- Craft Recipes button
    if y >= btnY and y < btnY + btnHeight then
        currentState = UI_STATE.RECIPE_LIST
        currentPage = 1
        selectedRecipeIndex = nil
        selectedQuantity = 1
        drawUI()
    -- Learn Recipe button
    elseif y >= btnY + btnHeight + 1 and y < btnY + btnHeight + 1 + btnHeight then
        currentState = UI_STATE.LEARN_RECIPE
        drawUI()
    -- Learn Process button (disabled)
    elseif y >= btnY + (btnHeight + 1) * 2 and y < btnY + (btnHeight + 1) * 2 + btnHeight then
        drawUI()
    end
end

-- RECIPE LIST touch handler (redesigned with filters)
function handleTouchRecipeList(x, y)
    local w, h = monitor.getSize()
    
    if #recipes == 0 then
        -- Back button
        if y == h - 1 and x >= 2 and x < 12 then
            currentState = UI_STATE.MAIN_MENU
            drawUI()
        end
        return
    end
    
    -- Filter/Sort buttons (row 2)
    local filterY = 2
    local sortBtnWidth = 6
    local sortX = 2
    
    if y == filterY then
        -- Name sort
        if x >= sortX and x < sortX + sortBtnWidth then
            currentSortMode = SORT_MODE.NAME
            currentPage = 1
            selectedRecipeIndex = nil
            drawUI()
            return
        end
        -- Mod sort
        if x >= sortX + sortBtnWidth + 1 and x < sortX + (sortBtnWidth + 1) * 2 then
            currentSortMode = SORT_MODE.MOD
            currentPage = 1
            selectedRecipeIndex = nil
            drawUI()
            return
        end
        -- Recent sort
        if x >= sortX + (sortBtnWidth + 1) * 2 and x < sortX + (sortBtnWidth + 1) * 3 then
            currentSortMode = SORT_MODE.RECENT
            currentPage = 1
            selectedRecipeIndex = nil
            drawUI()
            return
        end
        -- Mod filter (cycle through mods)
        local filterBtnX = sortX + (sortBtnWidth + 1) * 3
        if x >= filterBtnX and x < filterBtnX + 9 then
            -- Cycle to next mod filter
            if currentModFilter == nil then
                -- Go to first mod
                updateAvailableMods()
                if #availableMods > 0 then
                    currentModFilter = availableMods[1]
                end
            else
                -- Find current mod and go to next
                local currentIdx = nil
                for i, mod in ipairs(availableMods) do
                    if mod == currentModFilter then
                        currentIdx = i
                        break
                    end
                end
                
                if currentIdx and currentIdx < #availableMods then
                    currentModFilter = availableMods[currentIdx + 1]
                else
                    currentModFilter = nil  -- Back to "All"
                end
            end
            
            currentPage = 1
            selectedRecipeIndex = nil
            drawUI()
            return
        end
    end
    
    local listWidth = math.floor(w * 0.5)
    local rightX = listWidth + 2
    local rightWidth = w - listWidth - 2
    local startY = 4  -- Adjusted for filter bar
    
    -- Get filtered recipes list
    local displayRecipes = getFilteredAndSortedRecipes()
    
    -- Calculate recipes per page (must match drawRecipeList calculation)
    local availableHeight = h - 10
    local maxRecipes = math.floor(availableHeight / 2)
    recipesPerPage = math.max(4, maxRecipes)
    
    local startIdx = (currentPage - 1) * recipesPerPage + 1
    local endIdx = math.min(startIdx + recipesPerPage - 1, #displayRecipes)
    
    for i = startIdx, endIdx do
        local relativeIdx = i - startIdx
        local btnY = startY + 2 + (relativeIdx * 2)
        
        if x >= 2 and x < listWidth and y == btnY then
            selectedRecipeIndex = displayRecipes[i]  -- Store recipe object!
            selectedQuantity = 1
            drawUI()
            return
        end
    end
    
    -- Quantity buttons (right side) - TAP TO CRAFT INSTANTLY!
    if selectedRecipeIndex then
        local quantities = {1, 2, 5, 10, 16, 32, 64}
        local qtyY = startY + 5
        local qtyBtnWidth = 5
        
        for i, qty in ipairs(quantities) do
            local row = math.floor((i - 1) / 2)
            local col = (i - 1) % 2
            local btnX = rightX + (col * (qtyBtnWidth + 1))
            local btnY = qtyY + row
            
            if x >= btnX and x < btnX + qtyBtnWidth and y == btnY then
                -- TAP ON QUANTITY = START CRAFTING IMMEDIATELY!
                selectedQuantity = qty
                
                local recipe = selectedRecipeIndex
                local recipeIdx = getRecipeIndexByRef(recipe)
                
                local canCraft, schedule, missingMap = resolveCraftPlan(recipe, qty, recipeIdx)
                
                if not canCraft then
                    currentState = UI_STATE.CRAFTING
                    drawCrafting("Insufficient base resources!" .. "\n" .. "Check storage", true)
                    os.sleep(DELAY_UI_FEEDBACK)
                    currentState = UI_STATE.RECIPE_LIST
                    drawUI()
                    return
                end
                
                -- Start crafting schedule
                currentState = UI_STATE.CRAFTING
                
                parallel.waitForAny(function()
                    local totalSteps = #schedule
                    local anyFailed = false
                    
                    for stepNum, step in ipairs(schedule) do
                        local stepName = step.recipe.name
                    local stepQty = step.quantity
                    local displayMsg = "Craft Tree (" .. stepNum .. "/" .. totalSteps .. ")" .. "\n"
                    displayMsg = displayMsg .. stepName .. " x" .. stepQty
                    drawCrafting(displayMsg, false)

                    -- Batch craft this step in one operation
                    local success = executeRecipe(step.recipeIndex, stepQty)
                    if not success then
                        drawCrafting("Failed:" .. "\n" .. stepName, true)
                        anyFailed = true
                        os.sleep(DELAY_UI_FEEDBACK)
                        break
                    end
                    os.sleep(DELAY_BATCH_STEP)
                    end
                    
                    if not anyFailed then
                        drawCrafting("Done!" .. "\n" .. "Crafted x" .. qty, false)
                        os.sleep(DELAY_UI_FEEDBACK)
                    end
                    
                    currentState = UI_STATE.MAIN_MENU
                    selectedRecipeIndex = nil
                    drawUI()
                end)
                return
            end
        end
    end
    
    -- Navigation buttons (bottom left)
    local totalPages = math.ceil(#recipes / recipesPerPage)
    
    -- Safety check: ensure currentPage is valid
    if currentPage > totalPages then
        currentPage = totalPages
    end
    if currentPage < 1 then
        currentPage = 1
    end
    
    if totalPages > 1 then
        if currentPage > 1 and y == h - 1 and x >= 2 and x < 10 then
            currentPage = currentPage - 1
            selectedRecipeIndex = nil
            selectedQuantity = 1
            drawUI()
            return
        end
        if currentPage < totalPages and y == h - 1 and x >= 11 and x < 19 then
            currentPage = currentPage + 1
            selectedRecipeIndex = nil
            selectedQuantity = 1
            drawUI()
            return
        end
    end
    
    -- Back button
    if y == h - 1 and x >= 20 and x < 28 then
        currentState = UI_STATE.MAIN_MENU
        currentPage = 1
        selectedRecipeIndex = nil
        selectedQuantity = 1
        drawUI()
    end
end

-- RECIPE DETAIL touch handler
function handleTouchRecipeDetail(x, y)
    local w, h = monitor.getSize()
    
    -- Back button
    if y == h - 1 and x >= 2 and x < 12 then
        currentState = UI_STATE.RECIPE_LIST
        drawUI()
        return
    end
    
    -- Quantity buttons
    local quantities = {1, 2, 5, 10, 16, 32, 64}
    local qtyY = 12
    local qtyX = 2
    local qtyWidth = 8
    
    for i, qty in ipairs(quantities) do
        local btnX = qtyX + ((i - 1) % 4) * (qtyWidth + 1)
        local btnY = qtyY + math.floor((i - 1) / 4) * 2
        
        if x >= btnX and x < btnX + qtyWidth and y == btnY then
            selectedQuantity = qty
            drawUI()
            return
        end
    end
    
    -- Craft button
    if y >= h - 4 and y < h - 2 and x >= 2 and x < w - 1 then
        -- Check if resources are available before starting
        local recipe = recipes[selectedRecipeIndex]
        local canCraft = checkRecipeAvailability(recipe, selectedQuantity)
        
        if not canCraft then
            -- Show error message
            currentState = UI_STATE.CRAFTING
            drawCrafting("Insufficient resources!" .. "\n" .. "Check storage and barrel", true)
            os.sleep(DELAY_UI_FEEDBACK)
            currentState = UI_STATE.RECIPE_DETAIL
            drawUI()
            return
        end
        
        currentState = UI_STATE.CRAFTING
        drawUI("Preparing to craft x" .. selectedQuantity .. "...")
        
        -- Craft in background
        parallel.waitForAny(function()
            os.sleep(DELAY_TRANSFER)
            local successCount = 0
            local failCount = 0
            
            for i = 1, selectedQuantity do
                drawCrafting("Crafting " .. i .. "/" .. selectedQuantity .. "...", false)
                local success = executeRecipe(selectedRecipeIndex)
                
                if success then
                    successCount = successCount + 1
                else
                    failCount = failCount + 1
                    if failCount >= 3 then
                        drawCrafting("Too many failures!" .. "\n" .. "Stopped at " .. i .. "/" .. selectedQuantity, true)
                        os.sleep(DELAY_UI_FEEDBACK)
                        break
                    end
                end
                
                os.sleep(DELAY_BATCH_STEP)
            end
            
            local msg = "Complete!" .. "\n" .. successCount .. " crafted"
            if failCount > 0 then
                msg = msg .. "\n" .. failCount .. " failed"
            end
            drawCrafting(msg, failCount > 0)
            os.sleep(DELAY_UI_FEEDBACK)
            
            currentState = UI_STATE.MAIN_MENU
            drawUI()
        end)
    end
end

-- LEARN RECIPE touch handler (fully autonomous - no computer needed!)
function handleTouchLearnRecipe(x, y)
    local w, h = monitor.getSize()
    
    -- Back button
    if y == h - 1 and x >= 2 and x < 12 then
        currentState = UI_STATE.MAIN_MENU
        drawUI()
        return
    end
    
    -- Learn button - instant start, no computer prompt!
    if y >= h - 4 and y < h - 2 and x >= 2 and x < w - 1 then
        currentState = UI_STATE.CRAFTING
        drawCrafting("Learning recipe (auto-name enabled)", false)
        
        parallel.waitForAny(function()
            os.sleep(DELAY_TRANSFER)
            learnRecipe()
            os.sleep(DELAY_UI_FEEDBACK)
            currentState = UI_STATE.MAIN_MENU
            drawUI()
        end)
    end
end

function handleTouchLearnProcess(x, y)
    local w, h = monitor.getSize()
    -- Back only (processing disabled)
    if y >= h - 2 and y <= h - 1 and x >= 2 and x < 14 then
        currentState = UI_STATE.MAIN_MENU
        drawUI()
        return
    end
end

-- Monitor event loop (runs in parallel with main menu)
function monitorEventLoop()
    if not monitor then
        print("No monitor - touch UI disabled")
        return
    end
    
    print("Touch UI enabled on monitor")
    drawUI("Touch UI Ready")
    
    while true do
        local event, side, x, y = os.pullEvent("monitor_touch")
        if side == peripheral.getName(monitor) then
            handleTouch(x, y)
        end
    end
end

-- ====== RECIPE SORTING & FILTERING (OPTIMIZED) ======
local modNameCache = {}

function extractModName(itemId)
    if not itemId then return "unknown" end
    
    -- Check cache
    if modNameCache[itemId] then
        return modNameCache[itemId]
    end
    
    -- Extract and cache
    local mod = itemId:match("^([^:]+):") or "unknown"
    modNameCache[itemId] = mod
    return mod
end

function updateAvailableMods()
    availableMods = {}
    local modSet = {}
    
    for _, recipe in ipairs(recipes) do
        if recipe.result then
            local mod = extractModName(recipe.result)
            if not modSet[mod] then
                modSet[mod] = true
                table.insert(availableMods, mod)
            end
        end
    end
    
    -- Sort mod names alphabetically
    table.sort(availableMods)
end

-- Cache for filtered/sorted recipes
local filteredRecipesCache = nil
local lastFilterState = nil

function getFilteredAndSortedRecipes()
    -- Check if we can use cache
    local currentState = currentSortMode .. "_" .. (currentModFilter or "all")
    if filteredRecipesCache and lastFilterState == currentState then
        return filteredRecipesCache
    end
    
    local filtered = {}
    
    -- Filter by mod
    if currentModFilter == nil then
        -- No filter - use all recipes (faster)
        for i = 1, #recipes do
            filtered[i] = recipes[i]
        end
    else
        -- Filter by mod
        for _, recipe in ipairs(recipes) do
            local recipeMod = extractModName(recipe.result)
            if recipeMod == currentModFilter then
                table.insert(filtered, recipe)
            end
        end
    end
    
    -- Sort (optimized with pre-computed keys where possible)
    if currentSortMode == SORT_MODE.NAME then
        table.sort(filtered, function(a, b)
            return string.lower(a.name) < string.lower(b.name)
        end)
    elseif currentSortMode == SORT_MODE.MOD then
        table.sort(filtered, function(a, b)
            local modA = extractModName(a.result)
            local modB = extractModName(b.result)
            if modA == modB then
                return string.lower(a.name) < string.lower(b.name)
            end
            return modA < modB
        end)
    elseif currentSortMode == SORT_MODE.RECENT then
        -- Reverse list in-place (faster)
        local i, j = 1, #filtered
        while i < j do
            filtered[i], filtered[j] = filtered[j], filtered[i]
            i = i + 1
            j = j - 1
        end
    end
    
    -- Cache result
    filteredRecipesCache = filtered
    lastFilterState = currentState
    
    return filtered
end

function invalidateRecipeCache()
    filteredRecipesCache = nil
    lastFilterState = nil
end

-- Recipe lookup cache: result item -> recipe + index
local recipeByResult = {}
function rebuildRecipeLookup()
    recipeByResult = {}
    for idx, r in ipairs(recipes) do
        if r.result then
            recipeByResult[r.result] = { recipe = r, index = idx }
        end
    end
end

function getRecipeIndexByRef(recipeRef)
    if not recipeRef then return nil end
    for idx, r in ipairs(recipes) do
        if r == recipeRef then
            return idx
        end
    end
    return nil
end

-- ====== READ BARREL PATTERN ======
function getBarrelPattern()
    local pattern = {}
    if not barrel then return pattern end

    for i = 1, 9 do
        local barrelSlot = BARREL_SLOTS[i]
        local item = barrel.getItemDetail(barrelSlot)
        if item then
            pattern[i] = item.name
        else
            pattern[i] = nil
        end
    end
    return pattern
end

-- ====== CHECK RESOURCE AVAILABILITY (OPTIMIZED WITH CACHING) ======
local storageCountCache = {}
local cacheTimestamp = {}
local CACHE_DURATION = 3  -- Cache for 3 seconds

-- Full inventory snapshot cache (much faster for tree calculations)
local inventorySnapshotCache = nil
local inventorySnapshotTime = 0
local inventorySnapshotVersion = 0
local INVENTORY_SNAPSHOT_TTL = 1.0

function cloneMap(src)
    local out = {}
    for k, v in pairs(src) do
        out[k] = v
    end
    return out
end

function buildInventorySnapshot()
    local inv = {}

    -- Count all storage devices once
    for _, storage in ipairs(storageDevices) do
        if storage.name ~= BARREL_ID then
            local ok, items = pcall(storage.device.list)
            if ok and items then
                for _, item in pairs(items) do
                    inv[item.name] = (inv[item.name] or 0) + item.count
                end
            end
        end
    end

    -- Include barrel inventory as fallback pool
    if barrel then
        for slot = 1, barrel.size() do
            local item = barrel.getItemDetail(slot)
            if item then
                inv[item.name] = (inv[item.name] or 0) + item.count
            end
        end
    end

    return inv
end

function getInventorySnapshot(useCache)
    useCache = useCache == nil and true or useCache
    local now = os.clock()

    if useCache and inventorySnapshotCache and (now - inventorySnapshotTime) < INVENTORY_SNAPSHOT_TTL then
        return inventorySnapshotCache, inventorySnapshotVersion
    end

    inventorySnapshotCache = buildInventorySnapshot()
    inventorySnapshotTime = now
    inventorySnapshotVersion = inventorySnapshotVersion + 1
    return inventorySnapshotCache, inventorySnapshotVersion
end

function countItemInStorage(itemName, useCache)
    useCache = useCache == nil and true or useCache  -- Default true
    
    -- Check cache
    if useCache then
        local now = os.clock()
        if storageCountCache[itemName] and cacheTimestamp[itemName] then
            if (now - cacheTimestamp[itemName]) < CACHE_DURATION then
                return storageCountCache[itemName]
            end
        end
    end
    
    local total = 0
    
    -- Count in Create storage
    for _, storage in ipairs(storageDevices) do
        if storage.name ~= BARREL_ID then
            local ok, items = pcall(storage.device.list)
            if ok and items then
                for slot, item in pairs(items) do
                    if item.name == itemName then
                        total = total + item.count
                    end
                end
            end
        end
    end
    
    -- Count in barrel
    if barrel then
        for slot = 1, barrel.size() do
            local item = barrel.getItemDetail(slot)
            if item and item.name == itemName then
                total = total + item.count
            end
        end
    end
    
    -- Update cache
    if useCache then
        storageCountCache[itemName] = total
        cacheTimestamp[itemName] = os.clock()
    end
    
    return total
end

function clearStorageCache()
    storageCountCache = {}
    cacheTimestamp = {}
    inventorySnapshotCache = nil
    inventorySnapshotTime = 0
    inventorySnapshotVersion = inventorySnapshotVersion + 1
    maxCraftableCache = {}
    availabilityCache = {}
end

-- ====== RECURSIVE CRAFTING PLANNER (CRAFT TREE) ======
function resolveCraftPlan(mainRecipe, mainQty, mainRecipeIdx, inventorySnapshot)
    if not mainRecipe or not mainRecipe.pattern or mainQty == 0 then
        return true, {}, {}
    end
    
    local baseInv = inventorySnapshot or getInventorySnapshot(true)
    local simulatedInventory = cloneMap(baseInv)
    local craftSchedule = {}
    local missingBaseItems = {}
    local initialInventory = {}
    
    local function getSimCount(itemName)
        local count = simulatedInventory[itemName] or 0
        if initialInventory[itemName] == nil then
            initialInventory[itemName] = baseInv[itemName] or 0
        end
        return count
    end

    local function demandItem(itemName, qtyNeeded, depth)
        if depth > 10 then
            -- Prevent infinite recursion loops (e.g. ingots <-> blocks)
            missingBaseItems[itemName] = (missingBaseItems[itemName] or 0) + qtyNeeded
            return false
        end
        
        local have = getSimCount(itemName)
        if have >= qtyNeeded then
            simulatedInventory[itemName] = have - qtyNeeded
            return true
        else
            local deficit = qtyNeeded - have
            simulatedInventory[itemName] = 0
            
            -- Look up recipe that crafts this item
            local lookup = recipeByResult[itemName]
            local matchingRecipe = lookup and lookup.recipe or nil
            local matchingIdx = lookup and lookup.index or nil
            
            if not matchingRecipe then
                -- Cannot craft it, missing base resource
                missingBaseItems[itemName] = (missingBaseItems[itemName] or 0) + deficit
                return false
            else
                -- Calculate how many craft operations needed
                local craftsNeeded = math.ceil(deficit / matchingRecipe.count)
                local produced = craftsNeeded * matchingRecipe.count
                local surplus = produced - deficit
                simulatedInventory[itemName] = surplus
                
                -- Demand ingredients for this sub-recipe
                local ingCounts = {}
                if matchingRecipe.processType then
                    -- Process recipe: use explicit inputItem/inputCount
                    local inputItem = matchingRecipe.inputItem
                    if not inputItem then
                        -- fallback: first non-empty pattern slot
                        for i = 1, 9 do
                            if matchingRecipe.pattern[i] then
                                inputItem = matchingRecipe.pattern[i]
                                break
                            end
                        end
                    end
                    local inputCount = matchingRecipe.inputCount or 1
                    if inputItem then
                        ingCounts[inputItem] = craftsNeeded * inputCount
                    end
                else
                    -- Normal recipe: count per slot
                    for i = 1, 9 do
                        local ing = matchingRecipe.pattern[i]
                        if ing then
                            ingCounts[ing] = (ingCounts[ing] or 0) + craftsNeeded
                        end
                    end
                end
                
                local allOk = true
                for ingName, ingQty in pairs(ingCounts) do
                    if not demandItem(ingName, ingQty, depth + 1) then
                        allOk = false
                    end
                end
                
                if allOk then
                    table.insert(craftSchedule, {
                        recipe = matchingRecipe,
                        quantity = craftsNeeded,
                        recipeIndex = matchingIdx
                    })
                end
                
                return allOk
            end
        end
    end
    
    -- For the main recipe, we demand its ingredients for mainQty crafts
    local mainIngCounts = {}
    if mainRecipe.processType then
        local inputItem = mainRecipe.inputItem
        if not inputItem then
            for i = 1, 9 do
                if mainRecipe.pattern[i] then
                    inputItem = mainRecipe.pattern[i]
                    break
                end
            end
        end
        local inputCount = mainRecipe.inputCount or 1
        if inputItem then
            mainIngCounts[inputItem] = mainQty * inputCount
        end
    else
        -- Normal 3x3 recipe: count per slot
        for i = 1, 9 do
            local ing = mainRecipe.pattern[i]
            if ing then
                mainIngCounts[ing] = (mainIngCounts[ing] or 0) + mainQty
            end
        end
    end
    
    local success = true
    for ingName, ingQty in pairs(mainIngCounts) do
        if not demandItem(ingName, ingQty, 1) then
            success = false
        end
    end
    
    if success then
        table.insert(craftSchedule, {
            recipe = mainRecipe,
            quantity = mainQty,
            recipeIndex = mainRecipeIdx
        })
    end
    
    return success, craftSchedule, missingBaseItems, initialInventory
end

-- Fast availability cache for tree checks
local availabilityCache = {}
local maxCraftableCache = {}

local function canCraftWithSnapshot(recipe, quantity, recipeIdx, snapshot, snapshotVersion)
    local key = tostring(recipeIdx or "nil") .. "|" .. tostring(quantity) .. "|" .. tostring(snapshotVersion)
    local cached = availabilityCache[key]
    if cached ~= nil then
        return cached
    end

    local ok = resolveCraftPlan(recipe, quantity, recipeIdx, snapshot)
    availabilityCache[key] = ok and true or false
    return availabilityCache[key]
end

-- Fast max for UI: evaluate only visible quantity buttons first.
function calculateAvailableQuantities(recipe, recipeIdx, quantities)
    if not recipe or not recipe.pattern then
        return {}, 0
    end

    local snapshot, snapshotVersion = getInventorySnapshot(true)
    local availableByQty = {}
    local maxCraftable = 0

    for _, qty in ipairs(quantities) do
        local ok = canCraftWithSnapshot(recipe, qty, recipeIdx, snapshot, snapshotVersion)
        availableByQty[qty] = ok
        if ok and qty > maxCraftable then
            maxCraftable = qty
        end
    end

    return availableByQty, maxCraftable
end

-- Keep API for other callers; use lightweight preset quantites for speed.
function calculateMaxCraftable(recipe, recipeIdx)
    local quantities = {1, 2, 5, 10, 16, 32, 64}
    local _, maxCraftable = calculateAvailableQuantities(recipe, recipeIdx, quantities)
    return maxCraftable
end

-- Check if specific quantity is craftable (builds recursive tree)
function checkRecipeAvailability(recipe, quantity, recipeIdx)
    if not recipe or not recipe.pattern then
        return false, {}
    end
    
    if not recipeIdx then
        for idx, r in ipairs(recipes) do
            if r == recipe then
                recipeIdx = idx
                break
            end
        end
    end
    
    local snapshot, snapshotVersion = getInventorySnapshot(true)
    local success = canCraftWithSnapshot(recipe, quantity, recipeIdx, snapshot, snapshotVersion)

    if success then
        return true, {}
    end

    -- Only compute detailed missing list on failure (heavier path)
    local _, schedule, missingMap, initialInv = resolveCraftPlan(recipe, quantity, recipeIdx, snapshot)
    
    if success then
        return true, {}
    else
        local missingItems = {}
        for itemName, deficit in pairs(missingMap) do
            local have = initialInv[itemName] or 0
            local needed = have + deficit
            table.insert(missingItems, {
                item = itemName,
                needed = needed,
                have = have,
                short = deficit
            })
        end
        return false, missingItems
    end
end

-- ====== PROCESS WORKSTATION EXECUTION ======
function getWorkstationByName(name)
    for _, ws in ipairs(processWorkstations) do
        if ws.name == name then return ws end
    end
    return nil
end

function ensureFuelForSmelt(wsName)
    local ws = getWorkstationByName(wsName)
    if not ws then return false end

    local fuel = ws.device.getItemDetail(2)
    if fuel then return true end

    local fuels = {
        "minecraft:coal",
        "minecraft:charcoal",
        "minecraft:coal_block",
        "minecraft:lava_bucket",
    }

    for _, fuelName in ipairs(fuels) do
        local pulled = pullItemFromStorageToTurtle(fuelName, 1, 1)
        if pulled > 0 then
            -- Move from turtle slot 1 to workstation fuel slot 2
            local moved = peripheral.call(wsName, "pullItems", TURTLE_ID, 1, 1, 2)
            if moved and moved > 0 then
                return true
            end
        end
    end
    return false
end

-- Track items placed in workstation for learning, to avoid detecting input as output
function pushBarrelInputsToWorkstation(wsName)
    local movedAny = false
    local targetSlot = 1
    
    for i = 1, 9 do
        local barrelSlot = BARREL_SLOTS[i]
        local item = barrel.getItemDetail(barrelSlot)
        if item then
            local moved = barrel.pushItems(wsName, barrelSlot, item.count, targetSlot)
            if moved and moved > 0 then
                movedAny = true
                targetSlot = targetSlot + 1
            end
        end
    end
    return movedAny
end

function waitForWorkstationOutput(wsName, kind, timeoutSec)
    timeoutSec = timeoutSec or 45
    local start = os.clock()
    local ws = getWorkstationByName(wsName)
    if not ws then return nil end

    -- Get the actual slot count of this workstation
    local maxSlots = 3
    if ws.device.size then
        maxSlots = ws.device.size()
    end
    if maxSlots < 1 then maxSlots = 1 end

    -- Known fuel items for smelt-type workstations
    local FUEL_NAMES = {
        ["minecraft:coal"] = true,
        ["minecraft:charcoal"] = true,
        ["minecraft:coal_block"] = true,
        ["minecraft:lava_bucket"] = true,
    }

    -- Give the machine a moment to start processing
    os.sleep(1)

    -- Poll for output in any slot (excluding fuel slot)
    while (os.clock() - start) < timeoutSec do
        for slotNum = 1, maxSlots do
            local item = ws.device.getItemDetail(slotNum)
            if item then
                if kind == "smelt" and slotNum == 2 and FUEL_NAMES[item.name] then
                    -- fuel slot, skip
                else
                    return slotNum, item
                end
            end
        end
        os.sleep(0.2)
    end
    return nil, nil
end

function learnProcessRecipe(ws)
    drawCrafting("Processing disabled", true)
    return false
end

function craftProcessRecipe(recipeIndex, craftTimes)
    print("Processing disabled")
    return false
end

function executeRecipe(recipeIndex, craftTimes)
    local recipe = recipes[recipeIndex]
    if not recipe then return false end
    -- Processing disabled
    if recipe.processType then
        print("Processing disabled for recipe: " .. recipe.name)
        return false
    end
    return craftRecipe(recipeIndex, craftTimes)
end

-- ====== LEARN RECIPE ======
function learnRecipe()
    print("")
    print("====== LEARN RECIPE ======")
    print("Reading barrel pattern...")

    local pattern = getBarrelPattern()
    local hasItems = false
    for _, item in pairs(pattern) do
        if item then
            hasItems = true
            break
        end
    end

    if not hasItems then
        print("ERROR: No items in crafting slots!")
        return
    end

    -- Step 1: Push items from barrel to turtle (manual learning)
    print("Transferring items from barrel to turtle...")
    local transferOK = pushItemsFromBarrelToTurtle()
    if not transferOK then
        print("")
        print("ERROR: Could not transfer items to turtle!")
        print("Possible issues:")
        print("  1. TURTLE_ID is wrong (current: " .. TURTLE_ID .. ")")
        print("  2. Turtle is not connected to computer")
        print("  3. Run option 6 (Diagnostics) to check peripherals")
        print("")
        return
    end
    os.sleep(DELAY_TRANSFER)

    -- Step 2: Send craft command
    print("Attempting to craft...")
    drawUI("Crafting...")
    local success, result, count = sendCraftCommand()

    -- Step 3: ALWAYS pull items back from turtle
    os.sleep(DELAY_AFTER_CRAFT)
    pullItemsFromTurtle()

    if success then
        -- Auto-name from result (no user prompt needed!)
        local rawName = result:match(":(.+)") or result
        local name = rawName .. "_recipe"
        
        -- Check for duplicate names, append number if needed
        local baseName = name
        local counter = 2
        for _, r in ipairs(recipes) do
            if r.name == name then
                name = baseName .. "_" .. counter
                counter = counter + 1
            end
        end

        print("")
        print("================================")
        print("CRAFT SUCCESSFUL!")
        print("Result: " .. (count or 1) .. "x " .. (result or "item"))
        print("Auto-named: " .. name)
        print("================================")

        table.insert(recipes, {
            name = name,
            pattern = pattern,
            result = result,
            count = count or 1
        })

        saveRecipes()
        drawUI("Learned: " .. name)
        print("")
        print("Recipe '" .. name .. "' saved!")
    else
        print("")
        print("================================")
        print("CRAFT FAILED!")
        print("Error: " .. (result or "unknown error"))
        print("================================")
        print("Items returned to barrel.")
        print("Recipe NOT saved.")
        drawUI("Failed")
    end

    os.sleep(DELAY_UI_FEEDBACK)
end

-- ====== CRAFT RECIPE ======
function craftRecipe(recipeIndex, craftTimes)
    craftTimes = craftTimes or 1
    local recipe = recipes[recipeIndex]
    if not recipe then
        print("ERROR: Recipe not found!")
        return false
    end

    print("")
    print("====== CRAFT: " .. recipe.name .. " x" .. craftTimes .. " ======")
    print("Recipe pattern:")
    
    -- Debug: Show the pattern
    for i = 1, 9 do
        if recipe.pattern[i] then
            print("  Position " .. i .. ": " .. recipe.pattern[i])
        end
    end
    
    drawUI("Crafting: " .. recipe.name)

    -- Step 1: Clear turtle inventory first
    print("Clearing turtle inventory...")
    for slot = 1, 16 do
        local ok, pulled = pcall(barrel.pullItems, TURTLE_ID, slot, 64)
        -- Ignore errors, just try to clear
    end
    os.sleep(DELAY_TRANSFER)

    -- Step 2: Pull items DIRECTLY from storage to turtle (FAST PATH)
    print("Pulling items directly to turtle...")
    local itemsNeeded = {}
    local itemsGathered = {}
    
    -- Build list of items needed
    for i = 1, 9 do
        local itemName = recipe.pattern[i]
        if itemName then
            itemsNeeded[i] = itemName
        end
    end
    
    -- Try to pull all items directly from storage to turtle
    for i, itemName in pairs(itemsNeeded) do
        local turtleSlot = TURTLE_CRAFT_SLOTS[i]
        
        print("Need " .. (craftTimes) .. "x " .. itemName .. " in turtle slot " .. turtleSlot .. " (pattern pos " .. i .. ")")
        
        -- Try pulling directly from storage to turtle (BYPASS BARREL)
        local pulled = pullItemFromStorageToTurtle(itemName, craftTimes, turtleSlot)
        
        if pulled >= craftTimes then
            itemsGathered[i] = true
        end
    end
    
    -- Step 3: For any items NOT in storage, check barrel as fallback
    local missingItems = {}
    for i, itemName in pairs(itemsNeeded) do
        if not itemsGathered[i] then
            print("Not in storage, checking barrel for " .. itemName .. "...")
            
            -- Search barrel for this item
            local found = false
            local remaining = craftTimes
            for slot = 1, barrel.size() do
                local item = barrel.getItemDetail(slot)
                if item and item.name == itemName and item.count >= 1 then
                    -- Found in barrel! Push to turtle
                    local turtleSlot = TURTLE_CRAFT_SLOTS[i]
                    local toMove = math.min(item.count, remaining)
                    local ok, moved = pcall(barrel.pushItems, TURTLE_ID, slot, toMove, turtleSlot)
                    
                    if ok and moved and moved > 0 then
                        remaining = remaining - moved
                        if remaining <= 0 then
                            print("  Found in barrel -> Turtle slot " .. turtleSlot .. " (" .. craftTimes .. ")")
                            itemsGathered[i] = true
                            found = true
                            break
                        end
                    end
                end
            end
            
            if not found then
                table.insert(missingItems, itemName)
            end
        end
    end
    
    -- Check if we have all items
    if #missingItems > 0 then
        print("")
        print("ERROR: Missing items:")
        for _, item in ipairs(missingItems) do
            print("  - " .. item)
        end
        print("")
        print("Please add these items to storage or barrel")
        drawUI("Missing items!")
        
        -- Return any items we did gather
        pullItemsFromTurtle()
        return false
    end

    -- Step 4: All items gathered! Send craft command
    print("All items ready! Crafting in one operation...")
    os.sleep(DELAY_TRANSFER)
    local success, result, count = sendCraftCommand()

    -- Step 5: ALWAYS pull items back
    os.sleep(DELAY_AFTER_CRAFT)
    pullItemsFromTurtle()

    if success then
        print("SUCCESS! Crafted: " .. (count or 1) .. "x " .. (result or recipe.result) .. " (batch)")
        clearStorageCache()  -- Clear cache after crafting
        drawUI("Done: " .. recipe.name)
        return true
    else
        print("FAILED: " .. (result or "unknown"))
        clearStorageCache()  -- Clear cache even on failure
        drawUI("Failed: " .. recipe.name)
        return false
    end
end

-- ====== SAVE/LOAD RECIPES ======
function saveRecipes()
    local file = fs.open("recipes.dat", "w")
    file.write(textutils.serialize(recipes))
    file.close()
    print("Recipes saved (" .. #recipes .. ")")
    
    -- Invalidate caches
    updateAvailableMods()
    rebuildRecipeLookup()
    invalidateRecipeCache()
    modNameCache = {}  -- Clear mod name cache
    clearStorageCache()
end

function loadRecipes()
    if fs.exists("recipes.dat") then
        local file = fs.open("recipes.dat", "r")
        local data = file.readAll()
        file.close()
        recipes = textutils.unserialize(data) or {}
        print("Loaded " .. #recipes .. " recipes")
        
        -- Validate recipes
        for i, recipe in ipairs(recipes) do
            if not recipe.pattern or not recipe.name or not recipe.result then
                print("WARNING: Recipe " .. i .. " is invalid!")
            end
        end
        
        -- Update available mods for filtering
        updateAvailableMods()
        rebuildRecipeLookup()
        invalidateRecipeCache()
    end

    -- Ensure lookup exists even when no file is present
    if #recipes == 0 then
        rebuildRecipeLookup()
        invalidateRecipeCache()
    end
end

-- Helper function to print recipe pattern in 3x3 grid
function printRecipePattern(recipe)
    print("Pattern for: " .. recipe.name)
    print("┌─────┬─────┬─────┐")
    for row = 0, 2 do
        local line = "│"
        for col = 1, 3 do
            local idx = row * 3 + col
            local item = recipe.pattern[idx]
            if item then
                local shortName = item:match(":(.+)") or item
                shortName = string.sub(shortName, 1, 5)
                line = line .. " " .. shortName
                -- Pad to 5 chars
                line = line .. string.rep(" ", 5 - #shortName) .. "│"
            else
                line = line .. "     │"
            end
        end
        print(line)
        if row < 2 then
            print("├─────┼─────┼─────┤")
        end
    end
    print("└─────┴─────┴─────┘")
    print("Result: " .. recipe.count .. "x " .. recipe.result)
end

-- ====== DIAGNOSTICS ======
function showDiagnostics()
    print("")
    print("================================")
    print("  DIAGNOSTIC INFORMATION")
    print("================================")
    print("")
    print("Computer ID: " .. os.getComputerID())
    print("")
    
    print("Configured Peripherals:")
    print("  BARREL_ID:  " .. BARREL_ID .. " " .. (barrel and "[OK]" or "[MISSING]"))
    print("  TURTLE_ID:  " .. TURTLE_ID .. " " .. (peripheral.wrap(TURTLE_ID) and "[OK]" or "[MISSING]"))
    print("  MONITOR_ID: " .. MONITOR_ID .. " " .. (monitor and "[OK]" or "[MISSING]"))
    print("")
    
    print("All Connected Peripherals:")
    local peripherals = peripheral.getNames()
    for _, name in ipairs(peripherals) do
        local pType = peripheral.getType(name)
        local isExcluded = EXCLUDED_PERIPHERALS[name] and " [EXCLUDED]" or ""
        print("  " .. name .. " (" .. pType .. ")" .. isExcluded)
    end
    print("")
    
    print("Rednet/Turtle:")
    print("  Turtle Computer ID: " .. (TURTLE_COMPUTER_ID or "NOT FOUND"))
    print("  Modem: " .. (modem and "OK" or "MISSING"))
    print("")
    
    print("Press Enter to continue...")
    read()
end

-- ====== MAIN MENU ======
function mainMenu()
    while true do
        print("")
        print("================================")
        print("  AUTOCRAFT SYSTEM v2.1")
        print("================================")
        print("1. Learn Recipe")
        print("2. Craft Recipe")
        print("3. List Recipes")
        print("4. Scan Storage")
        print("5. Find Turtle")
        print("6. Diagnostics")
        print("7. Exit")
        print("")
        print("Choice:")

        local choice = read()

        if choice == "1" then
            learnRecipe()
        elseif choice == "2" then
            if #recipes == 0 then
                print("No recipes! Learn one first.")
            else
                print("Enter recipe number (1-" .. #recipes .. "):")
                for i, recipe in ipairs(recipes) do
                    print("  " .. i .. ". " .. recipe.name .. " -> " .. recipe.count .. "x " .. recipe.result)
                end
                local num = tonumber(read())
                if num and num >= 1 and num <= #recipes then
                    print("Enter quantity to craft:")
                    local qty = tonumber(read()) or 1
                    
                    print("")
                    print("Resolving craft tree for " .. recipes[num].name .. " x" .. qty .. "...")
                    local canCraft, schedule, missingMap, initialInv = resolveCraftPlan(recipes[num], qty, num)
                    
                    if not canCraft then
                        print("")
                        print("ERROR: Insufficient base resources!")
                        for itemName, deficit in pairs(missingMap) do
                            local have = initialInv[itemName] or 0
                            print("  - Need " .. itemName .. ": " .. have .. "/" .. (have + deficit))
                        end
                    else
                        print("")
                        print("Craft Schedule (" .. #schedule .. " steps):")
                        for stepNum, step in ipairs(schedule) do
                            print("  Step " .. stepNum .. ": " .. step.recipe.name .. " x" .. step.quantity)
                        end
                        print("")
                        print("Starting execution...")
                        
                        local anyFailed = false
                        for stepNum, step in ipairs(schedule) do
                            print("")
                            print("--- Executing Step " .. stepNum .. ": " .. step.recipe.name .. " x" .. step.quantity .. " ---")
                            local ok = executeRecipe(step.recipeIndex, step.quantity)
                            if not ok then
                                print("ERROR: Craft failed at step " .. step.recipe.name)
                                anyFailed = true
                                break
                            end
                        end
                        
                        if not anyFailed then
                            print("")
                            print("SUCCESS! Craft tree execution complete.")
                        end
                    end
                else
                    print("Invalid number")
                end
            end
        elseif choice == "3" then
            print("")
            print("================================")
            print("SAVED RECIPES (" .. #recipes .. ")")
            print("================================")
            
            if #recipes == 0 then
                print("No recipes saved yet!")
            else
                for i, recipe in ipairs(recipes) do
                    print("")
                    print("[" .. i .. "] " .. recipe.name)
                    printRecipePattern(recipe)
                end
            end
            
            print("")
            print("Press Enter to continue...")
            read()
        elseif choice == "4" then
            local count = scanCreateStorage()
            print("")
            print("================================")
            print("STORAGE SCAN RESULTS")
            print("================================")
            print("Storage devices (program access): " .. count)
            for i, storage in ipairs(storageDevices) do
                print("  " .. i .. ". " .. storage.name .. " (" .. storage.type .. ")")
            end
            print("")
            print("Barrel (" .. BARREL_ID .. "): USER ONLY - excluded from storage")
            print("Process workstations: " .. #processWorkstations)
            for i, ws in ipairs(processWorkstations) do
                print("  " .. i .. ". " .. ws.name .. " (" .. ws.kind .. ")")
            end
            print("================================")
        elseif choice == "5" then
            findTurtle()
        elseif choice == "6" then
            showDiagnostics()
        elseif choice == "7" then
            print("Goodbye!")
            break
        end
    end
end

-- ====== STARTUP ======
print("================================")
print("  AUTOCRAFT SYSTEM v2.1")
print("================================")
print("")
print("Computer ID: " .. os.getComputerID())
print("")
print("Checking peripherals...")
print("  Barrel:  " .. (barrel and "OK" or "MISSING") .. " (" .. BARREL_ID .. ")")
print("  Monitor: " .. (monitor and "OK" or "MISSING") .. " (" .. MONITOR_ID .. ")")
print("  Modem:   " .. (modem and "OK" or "MISSING"))
print("")

-- Find turtle via rednet
if modem then
    print("Connecting to turtle...")
    if not findTurtle() then
        print("")
        print("WARNING: Turtle not connected!")
        print("")
        print("Troubleshooting:")
        print("  1. Start turtle_craft.lua on the turtle FIRST")
        print("  2. Turtle should show 'Turtle ID: X' - note that number")
        print("  3. Set TURTLE_COMPUTER_ID = X in this program (line 13)")
        print("  4. Make sure both have wireless modems")
        print("  5. Choose option 5 in menu to retry connection")
        print("")
    end
else
    print("WARNING: No modem! Turtle communication disabled.")
end

-- Scan for Create storage
print("Scanning storage devices...")
scanCreateStorage()
print("Process workstations: " .. #processWorkstations)

-- Load saved recipes
print("Loading recipes...")
loadRecipes()

-- Draw monitor UI
drawUI()

print("")
print("Ready!")
print("")
print("Monitor Touch UI: " .. (monitor and "ENABLED" or "DISABLED"))
print("Use monitor to select and craft recipes!")
print("")

-- Run main menu and monitor touch UI in parallel
parallel.waitForAny(
    mainMenu,
    monitorEventLoop
)
