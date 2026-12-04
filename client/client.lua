-- Track the local test horse and the active trip separately.
local horse = 0
local trip = nil

local function log(message)
    print(('[travel_test] %s'):format(message))
end

-- End automatic travel and clear the map route. Keep the horse available for another trip.
local function stopTrip(message)
    local current = trip
    if not current then return end
    trip = nil

    if current.driving and DoesEntityExist(current.rider)
        and DoesEntityExist(horse) and GetMount(current.rider) == horse then
        ClearPedTasks(current.rider)
    end

    if current.gps then
        ClearGpsMultiRoute()
    end

    log(message)
end

-- Load and spawn a local horse a few steps ahead of the rider.
local function spawnHorse(current)
    local rider = current.rider
    local model = GetHashKey(TravelTest.horseModel)
    if not IsModelValid(model) then
        return false, 'Invalid horse model.'
    end

    RequestModel(model)
    local deadline = GetGameTimer() + 5000
    while trip == current and not HasModelLoaded(model) and GetGameTimer() < deadline do
        Wait(50)
    end

    if trip ~= current then return false end

    if not HasModelLoaded(model) or rider ~= PlayerPedId() or IsEntityDead(rider) then
        SetModelAsNoLongerNeeded(model)
        return false, 'Horse model did not load.'
    end

    local spawn = GetOffsetFromEntityInWorldCoords(rider, 1.5, 2.5, 0.0)
    local ped = CreatePed(model, spawn.x, spawn.y, spawn.z, GetEntityHeading(rider), false, false, false, false)
    SetModelAsNoLongerNeeded(model)
    if ped == 0 or not DoesEntityExist(ped) then
        return false, 'Could not spawn the test horse.'
    end

    horse = ped
    SetEntityAsMissionEntity(horse, true, false)
    SetRandomOutfitVariation(horse, true)
    SetBlockingOfNonTemporaryEvents(horse, true)
    return true
end

local function runTrip(current, destination)
    local rider = current.rider
    if not horse or not DoesEntityExist(horse) or IsEntityDead(horse) then
        if horse and DoesEntityExist(horse) then DeletePed(horse) end
        horse = 0
        local spawned, reason = spawnHorse(current)
        if not spawned then return reason end
    end

    -- Wait for the game to confirm the rider is mounted before handing off to the road task.
    if GetMount(rider) ~= horse then
        TaskMountAnimal(rider, horse, -1, -1, 2.0, 1, 0.0, 0.0)

        local deadline = GetGameTimer() + 10000
        while trip == current and DoesEntityExist(horse) and not IsEntityDead(rider)
            and GetMount(rider) ~= horse and GetGameTimer() < deadline do
            Wait(100)
        end

        if trip ~= current then return end

        if GetMount(rider) ~= horse then
            if not IsEntityDead(rider) then ClearPedTasks(rider) end
            return 'Could not mount the test horse. Move closer to it and retry.'
        end
    end

    ClearGpsMultiRoute()
    current.gps = true
    -- Draw the map route to the destination. The road task chooses its own path.
    StartGpsMultiRoute(GetHashKey('COLOR_YELLOW'), true, true)
    AddPointToGpsMultiRoute(destination.x, destination.y, destination.z, false)
    SetGpsMultiRouteRender(true)

    local lastPosition = GetEntityCoords(horse)
    if #(lastPosition - destination) <= TravelTest.arrivalRadius then
        return 'Already at the destination.'
    end

    -- Issue the road task once to the mounted rider.
    current.driving = true
    Citizen.InvokeNative(
        0x79482C12482A860D, -- TaskMoveFollowRoadUsingNavmesh
        rider,
        TravelTest.roadSpeed,
        destination.x,
        destination.y,
        destination.z,
        0
    )

    log(('Travel started toward %.2f, %.2f, %.2f. Open the map to see the GPS line.')
        :format(destination.x, destination.y, destination.z))

    local lastProgress = GetGameTimer()
    local deadline = lastProgress + TravelTest.travelTimeoutMs
    while trip == current do
        if not DoesEntityExist(horse) or IsEntityDead(horse) or IsEntityDead(rider)
            or GetMount(rider) ~= horse then
            return 'Travel ended because the rider or horse became unavailable.'
        end

        local now = GetGameTimer()
        local position = GetEntityCoords(horse)
        if #(position - destination) <= TravelTest.arrivalRadius then
            return 'Arrived at the destination.'
        end

        -- Count movement in one-meter steps so small idle shifts do not reset the stall timer.
        if #(position - lastPosition) >= 1.0 then
            lastPosition = position
            lastProgress = now
        end

        if now - lastProgress >= TravelTest.stuckTimeoutMs then
            return ('Horse stopped making progress, %.1f m from the destination.')
                :format(#(position - destination))
        end

        if now >= deadline then
            return ('Travel timed out, %.1f m from the destination.')
                :format(#(position - destination))
        end

        Wait(250)
    end
end

-- Cancel the trip and remove the test horse, including when the resource stops.
local function clearTest()
    local current = trip
    stopTrip('Travel cancelled.')
    if horse and DoesEntityExist(horse) then
        local rider = PlayerPedId()
        if GetMount(rider) == horse then
            ClearPedTasksImmediately(rider)
        elseif current and not current.driving and DoesEntityExist(current.rider) then
            ClearPedTasks(current.rider)
        end
        DeletePed(horse)
    end
    horse = 0
end

RegisterCommand('traveltest', function(_, args)
    if args[1] == 'clear' and #args == 1 then
        clearTest()
        log('Test horse and route cleared.')
        return
    end

    if trip then
        log('Travel is active. Use traveltest clear to cancel.')
        return
    end

    -- Three coordinates in F8 override the configured destination for this trip.
    local destination = TravelTest.destination
    if #args > 0 then
        local x, y, z = tonumber(args[1]), tonumber(args[2]), tonumber(args[3])
        if #args ~= 3 or not x or not y or not z
            or math.abs(x) == math.huge or math.abs(y) == math.huge or math.abs(z) == math.huge then
            log('Usage: traveltest [x y z] | traveltest clear')
            return
        end
        destination = vector3(x, y, z)
    end

    local rider = PlayerPedId()
    if IsEntityDead(rider) or IsPedInAnyVehicle(rider, false)
        or (IsPedOnMount(rider) and GetMount(rider) ~= horse) then
        log('Start on foot or already on the test horse.')
        return
    end

    local current = { rider = rider }
    trip = current
    CreateThread(function()
        local ok, result = pcall(runTrip, current, destination)
        if trip == current then
            stopTrip(ok and result or ('Travel failed with an error: %s'):format(result))
        end
    end)
end, false)

AddEventHandler('onClientResourceStop', function(resourceName)
    if resourceName == GetCurrentResourceName() then
        clearTest()
    end
end)
