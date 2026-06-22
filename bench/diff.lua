-- Perceptual diff between two labelled benchmark runs (see bench/run.lua). Run:
--   love . benchdiff <labelA> <labelB>
-- Reads <a>_fNN.png / <b>_fNN.png from the save dir, prints per-frame max / mean
-- per-channel delta (0..255) and the fraction of pixels whose worst channel exceeds
-- a visible threshold, and writes an amplified difference image for eyeballing. A
-- pixel-exact change reports maxDelta=0 on every frame; a near-identical change
-- shows a small maxDelta and a tiny pctOver. A built-in CONTROL (labelA's own f12 vs
-- f60, which must differ) guards against a silent all-zero bug.
local CAPTURE_FRAMES = {12, 28, 44, 60}
local THRESH = 8

local function compare(na, nb, outName)
  local a = love.image.newImageData(na)
  local b = love.image.newImageData(nb)
  local w, h = a:getWidth(), a:getHeight()
  if b:getWidth() ~= w or b:getHeight() ~= h then return nil, "dimension mismatch" end
  local diff = outName and love.image.newImageData(w, h) or nil
  local maxD, sumD, over, n = 0, 0, 0, w * h
  for y = 0, h - 1 do
    for x = 0, w - 1 do
      local ar, ag, ab = a:getPixel(x, y)
      local br, bg, bb = b:getPixel(x, y)
      local dr, dg, db = math.abs(ar - br) * 255, math.abs(ag - bg) * 255, math.abs(ab - bb) * 255
      local m = dr; if dg > m then m = dg end; if db > m then m = db end
      if m > maxD then maxD = m end
      sumD = sumD + (dr + dg + db) / 3
      if m > THRESH then over = over + 1 end
      if diff then local amp = math.min(1, m / 64); diff:setPixel(x, y, amp, amp, amp, 1) end
    end
  end
  if diff then diff:encode("png", outName) end
  return { maxD = maxD, meanD = sumD / n, pctOver = 100 * over / n }
end

local function start(args)
  local labelA, labelB = args[2] or "baseline", args[3] or "opt"
  print(string.format("DIFF %s vs %s  (save dir: %s)", labelA, labelB, love.filesystem.getSaveDirectory()))
  local worstMax = 0
  for _, f in ipairs(CAPTURE_FRAMES) do
    local na = string.format("%s_f%02d.png", labelA, f)
    local nb = string.format("%s_f%02d.png", labelB, f)
    if not love.filesystem.getInfo(na) or not love.filesystem.getInfo(nb) then
      print(string.format("  f%02d: MISSING", f))
    else
      local r, err = compare(na, nb, string.format("%s_vs_%s_f%02d.png", labelA, labelB, f))
      if not r then
        print(string.format("  f%02d: ERROR %s", f, err))
      else
        if r.maxD > worstMax then worstMax = r.maxD end
        print(string.format("  f%02d: maxDelta=%-3.0f meanDelta=%-6.3f pctOver%d=%.4f%%", f, r.maxD, r.meanD, THRESH, r.pctOver))
      end
    end
  end
  print(string.format("WORST maxDelta across frames = %.0f / 255", worstMax))
  local cn1, cn2 = string.format("%s_f12.png", labelA), string.format("%s_f60.png", labelA)
  if love.filesystem.getInfo(cn1) and love.filesystem.getInfo(cn2) then
    local c = compare(cn1, cn2, nil)
    print(string.format("CONTROL %s f12-vs-f60 maxDelta=%.0f (must be > 0)", labelA, c and c.maxD or -1))
  end
  love.event.quit()
end

return { start = start }
