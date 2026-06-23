-- TURTLE PROGRAM (runs ON the crafting turtle)
-- File: turtle_craft.lua
-- Place a Wireless Modem on the turtle, then run this program
-- This turtle listens for craft commands and executes them

-- Find and open wireless modem
local modemSide = nil
for _, side in ipairs(peripheral.getNames()) do
    if peripheral.getType(side) == "modem" then
        modemSide = side
        break
    end
end

if not modemSide then
    error("No modem found! Place a Wireless Modem on the turtle.")
end

rednet.open(modemSide)
print("Modem opened on: " .. modemSide)

local TURTLE_ID = os.getComputerID()
local CRAFT_INPUT_SETTLE_DELAY = 0
print("================================")
print("  TURTLE AUTOCRAFT SERVICE")
print("================================")
print("Turtle ID: " .. TURTLE_ID)
print("Waiting for craft commands...")
print("")

-- Main loop - listen for commands
while true do
    local senderID, message = rednet.receive()

    if message and type(message) == "table" then
        if message.command == "ping" then
            print("Ping from " .. senderID .. " - responding")
            rednet.send(senderID, {
                status = "ready",
                turtleID = TURTLE_ID
            })

        elseif message.command == "craft" then
            print("Craft command received from " .. senderID)

            -- Small delay to make sure items arrived
            os.sleep(CRAFT_INPUT_SETTLE_DELAY)

            -- Check if we have items in crafting area
            -- Turtle uses 4x4 grid, we check top-left 3x3
            local craftSlots = {1, 2, 3, 5, 6, 7, 9, 10, 11}
            local hasItems = false
            for _, slot in ipairs(craftSlots) do
                if turtle.getItemCount(slot) > 0 then
                    hasItems = true
                    break
                end
            end

            if not hasItems then
                print("ERROR: No items in turtle!")
                rednet.send(senderID, {
                    success = false,
                    error = "No items in turtle inventory"
                })
            else
                -- Attempt to craft
                local success = turtle.craft()

                if success then
                    -- Collect result info from ALL slots
                    local results = {}
                    local resultName = "unknown"
                    local resultCount = 0

                    for i = 1, 16 do
                        local detail = turtle.getItemDetail(i)
                        if detail then
                            table.insert(results, {
                                slot = i,
                                name = detail.name,
                                count = detail.count
                            })
                            if resultName == "unknown" then
                                resultName = detail.name
                            end
                            resultCount = resultCount + detail.count
                        end
                    end

                    print("SUCCESS! Crafted: " .. resultCount .. "x " .. resultName)

                    rednet.send(senderID, {
                        success = true,
                        result = resultName,
                        count = resultCount,
                        items = results
                    })
                else
                    print("FAILED: turtle.craft() returned false")

                    rednet.send(senderID, {
                        success = false,
                        error = "Craft failed - invalid recipe"
                    })
                end
            end

        elseif message.command == "status" then
            local itemCount = 0
            for i = 1, 16 do
                itemCount = itemCount + turtle.getItemCount(i)
            end
            rednet.send(senderID, {
                status = "ok",
                itemsInInventory = itemCount,
                fuel = turtle.getFuelLevel()
            })
        end
    end
end
