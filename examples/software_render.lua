-- Software-render demo: the static-light shadow cache in motion.
--
-- A world of fixed room lights + walls scrolls past the camera with one screen-
-- fixed lamp, rendered at half resolution (shadowScale = 0.5). The room lights are
-- world-fixed, so they are tagged static (light:setStatic(true)) and their shadows
-- are cached into a screen-space aggregate that is shifted with the scroll instead
-- of recomputed every frame. Press SPACE to toggle the cache off (every light
-- recomputed live, like upstream) and watch the frame time -- the gap is small on a
-- GPU and large on a software renderer (llvmpipe), which is what this targets.
local LightWorld = require "lib"

local WORLD_LIGHTS = {
  {180, 160, 1.0, 0.40, 0.20}, {560, 240, 0.30, 0.60, 1.0}, {1000, 200, 0.90, 0.90, 0.50},
  {260, 640, 0.50, 1.0, 0.60}, {760, 820, 1.0, 0.80, 0.30}, {1200, 560, 0.60, 0.50, 1.0},
  {1480, 320, 0.80, 0.30, 0.90}, {1380, 980, 0.40, 0.90, 0.90},
}
local WORLD_RANGE, LAMP_RANGE, BOX = 150, 190, 44
local SCROLL = 70 -- world px/sec

local world, lights, boxes, font
local cacheOn, paused, t, msAvg = true, false, 0, 0

local function worldBoxPositions()
  local p = {}
  for wx = 120, 1560, 130 do
    for wy = 120, 1080, 125 do p[#p + 1] = {wx, wy} end
  end
  return p
end

local function setCache(on)
  cacheOn = on
  for _, e in ipairs(lights) do e[1]:setStatic(on) end
end

local function load()
  world = LightWorld({ambient = {0.10, 0.10, 0.12}, shadowScale = 0.5})
  world:setShadowBlur(10)
  lights, boxes = {}, {}
  for _, L in ipairs(WORLD_LIGHTS) do
    local lt = world:newLight(0, 0, L[3], L[4], L[5], WORLD_RANGE)
    lights[#lights + 1] = {lt, L[1], L[2]}
  end
  world:newLight(400, 300, 0.85, 0.85, 0.80, LAMP_RANGE) -- screen-fixed lamp, stays dynamic
  for _, b in ipairs(worldBoxPositions()) do
    boxes[#boxes + 1] = {world:newRectangle(0, 0, BOX, BOX), b[1], b[2]}
  end
  font = love.graphics.newFont(13)
  setCache(true)
end

local function cam() return t * SCROLL, t * SCROLL * 0.5 end

local function update(dt)
  if not paused then t = t + dt end
  local cx, cy = cam()
  for _, e in ipairs(lights) do e[1]:setPosition(e[2] - cx, e[3] - cy) end
  for _, e in ipairs(boxes) do e[1]:setPosition(e[2] - cx, e[3] - cy) end
  world:update(dt)
  msAvg = msAvg + (love.timer.getDelta() * 1000 - msAvg) * 0.1
end

local function draw()
  local cx, cy = cam()
  world:draw(function()
    love.graphics.clear(0.16, 0.16, 0.20)
    love.graphics.setColor(0.70, 0.70, 0.75)
    for _, e in ipairs(boxes) do
      love.graphics.rectangle("fill", e[2] - cx - BOX / 2, e[3] - cy - BOX / 2, BOX, BOX)
    end
    love.graphics.setColor(1, 1, 1)
  end)

  love.graphics.setFont(font)
  love.graphics.setColor(0, 0, 0, 0.55)
  love.graphics.rectangle("fill", 8, 8, 286, 86)
  love.graphics.setColor(1, 1, 1)
  love.graphics.print(string.format("fps %d   frame %.2f ms", love.timer.getFPS(), msAvg), 18, 16)
  love.graphics.print("static shadow cache: " .. (cacheOn and "ON" or "OFF (all lights live)"), 18, 36)
  love.graphics.print("shadowScale 0.5   " .. #lights .. " static + 1 dynamic", 18, 56)
  love.graphics.print("[space] toggle cache   [p] pause scroll", 18, 76)
end

local function keypressed(k)
  if k == "space" then setCache(not cacheOn) end
  if k == "p" then paused = not paused end
end

return {
  load = load,
  update = update,
  draw = draw,
  keypressed = keypressed,
}
