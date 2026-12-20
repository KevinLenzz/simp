local function describe(percent)
    local level = "weak"
    if percent >= 75 then
        level = "strong"
    elseif percent >= 25 then
        level = "steady"
    end
    return percent .. "%: " .. level
end

return { describe = describe }
