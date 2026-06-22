-- Scrolling benchmark for the software-render path. Run from the repo root:
--   love . bench <label> [scrollPxPerFrame=8] [shadowScale=1.0]
-- Mirrors a scrolling game: a static WORLD (walls + room lights at fixed world
-- positions) scrolls past the camera -- every light/body repositioned in screen
-- space each frame (no setTranslation), exactly how a screen-coord-fed game bakes
-- the camera in -- plus one screen-fixed lamp. The world lights are setStatic-
-- tagged, so this exercises the static aggregate + scroll-patch. Captures fixed
-- frames to the save dir, labelled by arg 1, and prints avg frame time. Compare two
-- runs with `love . benchdiff <a> <b>` (see bench/diff.lua).
local LightWorld = require "lib"

local WORLD_LIGHTS = {
  {180, 160, 1.0, 0.40, 0.20}, {560, 240, 0.30, 0.60, 1.0}, {1000, 200, 0.90, 0.90, 0.50},
  {260, 640, 0.50, 1.0, 0.60}, {760, 820, 1.0, 0.80, 0.30}, {1200, 560, 0.60, 0.50, 1.0},
  {1480, 320, 0.80, 0.30, 0.90}, {1380, 980, 0.40, 0.90, 0.90},
}
local WORLD_RANGE, LAMP_RANGE, BOX = 150, 190, 44
local CAPTURE_FRAMES = {12, 28, 44, 60}
local LAST_FRAME = 64

local function worldBoxPositions()
  local p = {}
  for wx = 120, 1560, 130 do
    for wy = 120, 1080, 125 do p[#p + 1] = {wx, wy} end
  end
  return p
end

local function start(args)
  local label, scroll, shadowScale = args[2] or "shot", tonumber(args[3]) or 8, tonumber(args[4]) or 1.0
  local opts = {ambient = {0.10, 0.10, 0.12}}
  if shadowScale ~= 1.0 then opts.shadowScale = shadowScale end
  local world = LightWorld(opts)
  world:setShadowBlur(10)

  local worldLights, worldBoxes = {}, {}
  for _, L in ipairs(WORLD_LIGHTS) do
    local lt = world:newLight(0, 0, L[3], L[4], L[5], WORLD_RANGE)
    lt:setStatic(true) -- world-fixed room light: cacheable
    worldLights[#worldLights + 1] = {lt, L[1], L[2]}
  end
  world:newLight(400, 300, 0.85, 0.85, 0.80, LAMP_RANGE) -- screen-fixed, dynamic
  for _, b in ipairs(worldBoxPositions()) do
    worldBoxes[#worldBoxes + 1] = {world:newRectangle(0, 0, BOX, BOX), b[1], b[2]}
  end

  local frame, fpsAccum, fpsFrames = 0, 0, 0
  local function camAt(f) return f * scroll, f * scroll * 0.625 end

  love.update = function()
    frame = frame + 1
    local cx, cy = camAt(frame)
    for _, e in ipairs(worldLights) do e[1]:setPosition(e[2] - cx, e[3] - cy) end
    for _, e in ipairs(worldBoxes) do e[1]:setPosition(e[2] - cx, e[3] - cy) end
    world:update(1 / 60)
    if frame >= 6 then
      fpsAccum = fpsAccum + love.timer.getDelta()
      fpsFrames = fpsFrames + 1
    end
  end

  love.draw = function()
    local cx, cy = camAt(frame)
    world:draw(function()
      love.graphics.clear(0.16, 0.16, 0.20)
      love.graphics.setColor(0.70, 0.70, 0.75)
      for _, e in ipairs(worldBoxes) do
        love.graphics.rectangle("fill", e[2] - cx - BOX / 2, e[3] - cy - BOX / 2, BOX, BOX)
      end
      love.graphics.setColor(1, 1, 1)
    end)
    for _, cf in ipairs(CAPTURE_FRAMES) do
      if frame == cf then
        love.graphics.captureScreenshot(string.format("%s_f%02d.png", label, cf))
      end
    end
    if frame >= LAST_FRAME then
      local avg = fpsFrames > 0 and (fpsAccum / fpsFrames) or 0
      print(string.format("BENCH[%s] scroll=%g shadowScale=%g avg_frame_ms=%.3f fps=%.1f over %d frames",
        label, scroll, shadowScale, avg * 1000, avg > 0 and (1 / avg) or 0, fpsFrames))
      print("screenshots -> " .. love.filesystem.getSaveDirectory())
      love.event.quit()
    end
  end
end

return { start = start }
