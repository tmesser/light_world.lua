--[[
The MIT License (MIT)

Copyright (c) 2014 Marcus Ihde, Tim Anema

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
]]
local _PACKAGE = string.gsub(...,"%.","/") or ""
if string.len(_PACKAGE) > 0 then _PACKAGE = _PACKAGE .. "/" end
local Light = require(_PACKAGE..'light')
local Body = require(_PACKAGE..'body')
local util = require(_PACKAGE..'util')
local PostShader = require(_PACKAGE..'postshader')

local light_world = {}
light_world.__index = light_world

-- median of a non-empty array (sorts in place). Used to derive the camera scroll
-- from the per-frame movement of the visible static lights: most move by the true
-- scroll, so the median rejects any whose screen position went stale.
local function median(t)
  table.sort(t)
  return t[math.ceil(#t / 2)]
end

light_world.image_mask       = util.loadShader(_PACKAGE.."/shaders/image_mask.glsl")
light_world.shadowShader     = util.loadShader(_PACKAGE.."/shaders/shadow.glsl")
light_world.refractionShader = util.loadShader(_PACKAGE.."/shaders/refraction.glsl")
light_world.reflectionShader = util.loadShader(_PACKAGE.."/shaders/reflection.glsl")

local function new(options)
  local obj = {}
  obj.lights = {}
  obj.bodies = {}
  obj.visibleLights = {}
  obj.visibleBodies = {}
  obj.shadowCasters = {}
  obj.post_shader = PostShader()

  obj.l, obj.t, obj.s      =  0, 0, 1
  obj.ambient              = {0, 0, 0}
  obj.refractionStrength   = 8.0
  obj.reflectionStrength   = 16.0
  obj.reflectionVisibility = 1.0
  obj.shadowBlur           = 2.0
  obj.shadowScale          = 1.0
  obj.glowBlur             = 1.0
  obj.glowTimer            = 0.0
  obj.glowDown             = false

  obj.disableGlow          = false
  obj.disableMaterial      = false
  obj.disableReflection    = true
  obj.disableRefraction    = true

  options = options or {}
  for k, v in pairs(options) do obj[k] = v end
  for i, v in ipairs(obj.ambient) do if v > 1 then obj.ambient[i] = v / 255 end end

  local world = setmetatable(obj, light_world)
  world:refreshScreenSize()

  return world
end

function light_world:refreshScreenSize(w, h)
  w, h = w or love.graphics.getWidth(), h or love.graphics.getHeight()

  self.w, self.h        = w, h
  -- The shadow pipeline (normalMap, per-light shadowMap, the accumulated
  -- shadow_buffer + its blur) can render at a reduced resolution and be upscaled
  -- at the final multiply composite. Shadows are low-frequency (heavily blurred),
  -- so this trades a little softening for ~1/shadowScale^2 the fragment cost -- the
  -- main lever on the software-render path. The scene/glow/refraction buffers,
  -- which carry full-detail art, stay full resolution.
  local ss              = self.shadowScale or 1.0
  local sw, sh          = math.max(1, math.floor(w * ss)), math.max(1, math.floor(h * ss))
  self.sw, self.sh      = sw, sh
  self.render_buffer    = love.graphics.newCanvas(w, h)
  self.shadow_buffer    = love.graphics.newCanvas(sw, sh)
  self.normalMap        = love.graphics.newCanvas(sw, sh)
  self.shadowMap        = love.graphics.newCanvas(sw, sh)
  self.glowMap          = love.graphics.newCanvas(w, h)
  -- Screen-space aggregate of every static light's shadow contribution, and the
  -- scratch canvas the scroll-patch self-blits through (see drawShadows). Both are
  -- allocated lazily the first frame a static light exists so the common (no-static)
  -- case carries no extra canvas; their size tracks sw,sh, so a resize drops them
  -- and clears the cache state to force a rebuild. _aggResX,_aggResY is the
  -- sub-pixel residue between the aggregate's whole-pixel grid and the true scroll.
  self.static_shadow_buffer  = nil
  self._aggScratch           = nil
  self._staticValid          = false
  self._aggResX, self._aggResY = 0, 0
  self._aggStamp             = 0
  -- Refraction and reflection are off unless a body of that kind is added, and
  -- their full-screen canvases are only ever touched by drawRefraction/
  -- drawReflection (themselves gated by the disable flags). Allocate them only
  -- when the feature is enabled so the common case carries two fewer canvases;
  -- newRefraction/newReflection allocate on demand when they flip the flag.
  self.refractionMap    = nil
  self.reflectionMap    = nil
  if not self.disableRefraction then self.refractionMap = love.graphics.newCanvas(w, h) end
  if not self.disableReflection then self.reflectionMap = love.graphics.newCanvas(w, h) end

  self.post_shader:refreshScreenSize(w, h)
end

function light_world:update(dt)
  self.visibleBodies = {}
  self.visibleLights = {}
  for i = 1, #self.bodies do
    local body = self.bodies[i]
    body.is_on_screen = body:inRange(-self.l,-self.t,self.w,self.h,self.s)
    if body:isVisible() then
      body:update(dt)
      table.insert(self.visibleBodies, body)
    end
  end
  for i = 1, #self.lights do
    local light = self.lights[i]
    light.is_on_screen = light:inRange(self.l,self.t,self.w,self.h,self.s)
    if light.is_on_screen then
      table.insert(self.visibleLights, light)
    end
  end
end

function light_world:draw(cb)
  util.drawto(self.render_buffer, self.l, self.t, self.s, false, function()
    cb(self.l,self.t,self.w,self.h,self.s)
    _ = self.disableMaterial   or self:drawMaterial(      self.l,self.t,self.w,self.h,self.s)
    self:drawShadows( self.l,self.t,self.w,self.h,self.s)
    _ = self.disableGlow       or self:drawGlow(          self.l,self.t,self.w,self.h,self.s)
    _ = self.disableRefraction or self:drawRefraction(    self.l,self.t,self.w,self.h,self.s)
    _ = self.disableReflection or self:drawReflection(    self.l,self.t,self.w,self.h,self.s)
  end)
  self.post_shader:drawWith(self.render_buffer, self.l, self.t, self.s)
end

-- Drop the cached static-light shadow aggregate so it is rebuilt next frame. The
-- consumer calls this when something within a static light's range changes the
-- shadows it casts (a door opens, a wall is destroyed) -- the topology change the
-- library cannot detect from light or camera motion on its own. A per-light
-- light:invalidateShadowCache() (or any contribution-changing setter) has the
-- same effect for that one light via its _cacheValid flag.
function light_world:invalidateStaticShadows()
  self._staticValid = false
end

-- Gather (into light._staticCasters, reusing the table) the bodies in a static
-- light's range. The set is camera-invariant -- a static light and its casters
-- translate together under scroll -- so it is built once per static light at the
-- aggregate's full rebuild and reused on every scroll-patch band frame instead of
-- rescanning all self.bodies per light per frame. Any change that alters the
-- contribution forces a full rebuild (see drawShadows), which refreshes these lists,
-- so their validity rides the aggregate's own invalidation contract. The scan order
-- matches the inline scan in _drawLightShadow so the cached and freshly-scanned draws
-- are identical. Returns the list as {n=count, [1..n]=body}.
function light_world:_gatherStaticCasters(light)
  local cl = light._staticCasters
  if not cl then cl = {}; light._staticCasters = cl end
  local bodies, n = self.bodies, 0
  for k = 1, #bodies do
    local body = bodies[k]
    if body:inLightRange(light) then
      n = n + 1
      cl[n] = body
    end
  end
  cl.n = n
  return cl
end

-- Render one light's shadow contribution into `target` (a sw x sh canvas), adding
-- it to whatever is already there. This is the per-light core of the shadow pass,
-- extracted so the identical sequence can paint either the live shadow_buffer or
-- the cached static aggregate. Uses shadowMap as per-light scratch. ss is the
-- shadowScale and sl,st,ssc are the ss-folded camera transform (see drawShadows).
-- ax,ay shift the whole contribution (light + its casters) by that many canvas
-- pixels -- the scroll-patch renders into the aggregate's snapped frame rather
-- than the true screen position. clip, if given as {x,y,w,h} in canvas pixels,
-- restricts output to that rectangle intersected with the light's box; a light
-- whose box misses the clip is skipped entirely. bodies is the caster source list
-- (visibleBodies for the live pass; for a cached static light it must be the full
-- self.bodies so the cache's caster set is the camera-invariant world set -- a
-- caster scrolling off-screen would otherwise drop from visibleBodies and make the
-- cached shadow drift from a fresh render).
-- casterList, if given as {n=count, [1..n]=body}, is a precomputed in-range caster
-- set for this light (see _gatherStaticCasters); it replaces the per-call scan over
-- `bodies` -- the hot saving for the static aggregate's scroll-patch band, where the
-- same camera-invariant set would otherwise be rescanned for every static light every
-- scroll frame. When nil the casters are gathered from `bodies` as before.
function light_world:_drawLightShadow(light, target, l, t, s, ss, sl, st, ssc, ax, ay, clip, bodies, casterList)
  ax, ay = ax or 0, ay or 0
  bodies = bodies or self.visibleBodies

  -- A light only affects the pixels inside its range arc, whose screen-space
  -- bounding box is the square centred on the light with half-width light.range*s.
  -- Restricting every per-pixel step below to that box with a scissor leaves the
  -- output identical while letting software rendering skip the rest of the screen.
  -- Coords are in reduced-resolution (canvas) pixels: fold ss and the ax,ay shift in.
  -- Resolve the box (and the clip intersection) FIRST and bail before gathering any
  -- casters -- during a scroll-patch most lights miss the thin repaint strip, and
  -- the caster scan over every body is the expensive part to skip.
  local cx, cy, r = (light.x + l/s) * s * ss + ax, (light.y + t/s) * s * ss + ay, light.range * s * ss
  local bx = math.max(0, math.floor(cx - r))
  local by = math.max(0, math.floor(cy - r))
  local bx2 = math.min(self.sw, math.ceil(cx + r))
  local by2 = math.min(self.sh, math.ceil(cy + r))
  if clip then
    if clip[1] > bx then bx = clip[1] end
    if clip[2] > by then by = clip[2] end
    if clip[1] + clip[3] < bx2 then bx2 = clip[1] + clip[3] end
    if clip[2] + clip[4] < by2 then by2 = clip[2] + clip[4] end
    if bx2 <= bx or by2 <= by then return end
  end
  local bw, bh = bx2 - bx, by2 - by
  local scissored = bw > 0 and bh > 0

  -- The bodies that can cast a shadow for this light are those within the light's
  -- range, reused for both the stencil and shadow passes below. A precomputed
  -- casterList is used as-is (its n is the live length); otherwise gather over
  -- `bodies` into the shared scratch, where casterCount tracks the live length so it
  -- needs no clear.
  local casters, casterCount
  if casterList then
    casters, casterCount = casterList, casterList.n
  else
    casters, casterCount = self.shadowCasters, 0
    for k = 1, #bodies do
      local body = bodies[k]
      if body:inLightRange(light) then
        casterCount = casterCount + 1
        casters[casterCount] = body
      end
    end
  end

  -- Canvas framebuffer origin is bottom-left while draw coords are top-left, and
  -- the scissor is in framebuffer space, so flip its y to line up with content.
  if scissored then love.graphics.setScissor(bx, self.sh - (by + bh), bw, bh) end

  -- create shadow map for this light
  love.graphics.setCanvas( self.shadowMap )
  love.graphics.clear()
  love.graphics.setCanvas()

  util.drawto(self.shadowMap, sl + ax, st + ay, ssc, true, function()
    love.graphics.stencil(function()
      local angle = light.direction - (light.angle / 2.0)
      love.graphics.arc("fill", light.x, light.y, light.range, angle, angle + light.angle)
    end)
    love.graphics.setStencilTest("greater",0)
    love.graphics.stencil(function()
      love.graphics.setShader(self.image_mask)
      for k = 1, casterCount do
        casters[k]:drawStencil()
      end
      love.graphics.setShader()
    end)
    love.graphics.setStencilTest("equal", 0)
    for k = 1, casterCount do
      casters[k]:drawShadow(light)
    end
  end)

  -- draw scene for this light using normals and shadowmap
  self.shadowShader:send('lightColor', {light.red, light.green, light.blue})
  self.shadowShader:send("lightPosition", {cx, cy, (light.z * 10) / 255})
  self.shadowShader:send('lightRange', r)
  self.shadowShader:send("lightSmooth", light.smooth)
  self.shadowShader:send("lightGlow", {1.0 - light.glowSize, light.glowStrength})
  util.drawCanvasToCanvas(self.shadowMap, target, {
    blendmode = 'add',
    shader = self.shadowShader,
    stencil = function()
      local angle = light.direction - (light.angle / 2.0)
      love.graphics.arc("fill", cx, cy, r, angle, angle + light.angle)
    end
  })

  if scissored then love.graphics.setScissor() end
end

-- Incrementally update the static aggregate for a camera scroll of (idx,idy) whole
-- canvas pixels (computed by drawShadows so the carried content stays integer-
-- aligned). The existing aggregate is self-blitted by that integer offset into a
-- scratch canvas -- an integer shift resamples nothing, so the carried region is
-- bit-preserved -- then the band uncovered by the shift, widened inward by the
-- largest static range so a light entering from just off-screen is painted in
-- full, is cleared and repainted from the static lights that overlap it. maxR is
-- that largest range in canvas pixels. ax,ay place the repaint in the aggregate's
-- snapped frame (the sub-pixel residue is applied later, on the composite stamp).
function light_world:_scrollPatchStatic(idx, idy, maxR, l, t, s, ss, sl, st, ssc, ax, ay)
  local sw, sh = self.sw, self.sh
  self._aggScratch = self._aggScratch or love.graphics.newCanvas(sw, sh)

  -- The repaint band is the strip the shift exposed (width |idx| / height |idy|)
  -- only as wide as the shift exposed (|idx| / |idy|, plus a 1px guard). Everything
  -- else is correctly carried by the self-blit, so it needs no repaint -- a light
  -- entering from off-screen builds up its contribution strip-by-strip across frames
  -- (each sliver painted once as it is exposed, then carried), so the band never has
  -- to be range-deep. The vertical band spans full height; the horizontal band
  -- excludes the vertical band's columns so the two are disjoint (corner painted
  -- once). The complement -- everything outside both -- is a single carried rectangle.
  local vDepth = (idx ~= 0) and math.min(sw, math.abs(idx) + 1) or 0
  local hDepth = (idy ~= 0) and math.min(sh, math.abs(idy) + 1) or 0
  local vx, vw = 0, 0
  if idx > 0 then vx, vw = 0, vDepth elseif idx < 0 then vx, vw = sw - vDepth, vDepth end
  local hy, hh = 0, 0
  if idy > 0 then hy, hh = 0, hDepth elseif idy < 0 then hy, hh = sh - hDepth, hDepth end
  -- carried rectangle: the block opposite the exposed edges (band complement).
  local cx = (idx > 0) and vDepth or 0
  local cy = (idy > 0) and hDepth or 0
  local cw, ch = sw - vDepth, sh - hDepth

  -- Self-blit only the carried rectangle of the aggregate, shifted by (idx,idy),
  -- into a cleared scratch -- so the band comes up transparent (zero) and needs no
  -- separate clear (a clear rectangle is unreliable here: a transparent fill is
  -- culled and a scissored clear() wipes the whole canvas). The copy is premultiplied
  -- replace: the aggregate is lit rgb with ~zero alpha, so the default alphamultiply
  -- would scale it away. An integer offset resamples nothing, so content is exact.
  love.graphics.setCanvas(self._aggScratch)
  love.graphics.clear()
  love.graphics.setCanvas()
  love.graphics.setScissor(cx, sh - (cy + ch), cw, ch)
  util.drawto(self._aggScratch, 0, 0, 1, false, function()
    love.graphics.setBlendMode("replace", "premultiplied")
    love.graphics.setColor(1, 1, 1, 1)
    love.graphics.draw(self.static_shadow_buffer, idx, idy)
    love.graphics.setBlendMode("alpha")
  end)
  love.graphics.setScissor()
  self.static_shadow_buffer, self._aggScratch = self._aggScratch, self.static_shadow_buffer

  -- Paint the bands by adding every overlapping static light, clipped to the band
  -- (the band is already zero from the scratch clear, so no clear is needed).
  local function repaint(rx, ry, rw, rh)
    if rw <= 0 or rh <= 0 then return end
    local clip = {rx, ry, rw, rh}
    for i = 1, #self.visibleLights do
      local light = self.visibleLights[i]
      if light.static then
        -- Reuse the caster set gathered at the last rebuild (light._staticCasters);
        -- if it is somehow absent, _drawLightShadow falls back to scanning self.bodies.
        self:_drawLightShadow(light, self.static_shadow_buffer, l, t, s, ss, sl, st, ssc, ax, ay, clip, self.bodies, light._staticCasters)
      end
    end
  end

  repaint(vx, 0, vw, sh)
  -- horizontal band, with the vertical band's columns removed
  local hx, hw = 0, sw
  if idx > 0 then hx, hw = vw, sw - vw elseif idx < 0 then hx, hw = 0, sw - vw end
  repaint(hx, hy, hw, hh)
end

-- draw normal shading
function light_world:drawShadows(l,t,w,h,s)
  -- The shadow pipeline renders into reduced-resolution canvases (size sw,sh =
  -- w,h * shadowScale) and is upscaled at the final composite. Everything drawn
  -- into those canvases is scaled by `ss`: the camera transform (sl,st,ssc) folds
  -- ss into the translate+scale, while values the transform can't reach -- the
  -- shadowShader's pixel-space uniforms, the scissor box, and the composite-stencil
  -- arc -- are scaled by ss explicitly. At shadowScale=1 every ss factor is 1 and
  -- this reduces exactly to the full-resolution path.
  local ss = self.shadowScale or 1.0
  local sl, st, ssc = l * ss, t * ss, s * ss
  love.graphics.setCanvas( self.normalMap )
  love.graphics.clear()
  love.graphics.setCanvas()
  util.drawto(self.normalMap, sl, st, ssc, false, function()
    for i = 1, #self.visibleBodies do
      self.visibleBodies[i]:drawNormal()
    end
  end)

  self.shadowShader:send('normalMap', self.normalMap)
  self.shadowShader:send("invert_normal", self.normalInvert == true)

  -- Lights tagged static (light:setStatic(true)) are world-fixed: under camera
  -- scroll they and their casters translate together, so the whole set's shadow
  -- contribution is one screen-space picture that merely shifts. It is rendered
  -- once into an aggregate canvas and reused: while still it is stamped as-is; while
  -- it scrolls the aggregate is shifted by the whole-pixel part of the scroll and
  -- only the newly-exposed strip is repainted (see _scrollPatchStatic); a
  -- contribution change (invalidateStaticShadows or a per-light setter clearing
  -- _cacheValid) forces a full rebuild. The scroll is measured as the MEDIAN of the
  -- visible static lights' per-frame screen movement -- robust to a light whose
  -- position goes stale (off-screen in a pooled / screen-fed consumer), which a
  -- single-anchor reading would mistake for the camera stopping. The aggregate is
  -- kept on a whole-pixel grid so the shifts never resample; the leftover sub-pixel
  -- residue rides the final stamp (resX,resY), resampled once and never fed back.
  self._aggStamp = self._aggStamp + 1
  local stamp = self._aggStamp
  local hasStatic, invalidated, maxR = false, not self._staticValid, 0
  local dxs, dys = {}, {}
  for i = 1, #self.visibleLights do
    local light = self.visibleLights[i]
    if light.static then
      hasStatic = true
      if not light._cacheValid then invalidated = true end
      local rr = light.range * s * ss
      if rr > maxR then maxR = rr end
      -- record this light's screen position; if it was visible last frame, its
      -- movement since then is one sample of the camera scroll.
      local lsx, lsy = (light.x + l/s) * s * ss, (light.y + t/s) * s * ss
      if light._psStamp == stamp - 1 then
        dxs[#dxs + 1] = lsx - light._psx
        dys[#dys + 1] = lsy - light._psy
      end
      light._psx, light._psy, light._psStamp = lsx, lsy, stamp
    end
  end

  local resX, resY = 0, 0
  if hasStatic then
    self.static_shadow_buffer = self.static_shadow_buffer or love.graphics.newCanvas(self.sw, self.sh)

    -- whole-pixel scroll to apply this frame (accumulate the median delta into the
    -- residue, snap off the integer part), and whether an incremental patch is
    -- viable (have a measured scroll, not invalidated, shift small enough that
    -- repainting beats a rebuild).
    local idx, idy, canPatch = 0, 0, false
    if self._staticValid and not invalidated and #dxs > 0 then
      self._aggResX = self._aggResX + median(dxs)
      self._aggResY = self._aggResY + median(dys)
      idx = math.floor(self._aggResX + 0.5)
      idy = math.floor(self._aggResY + 0.5)
      canPatch = (math.abs(idx) + maxR < self.sw) and (math.abs(idy) + maxR < self.sh)
    end

    if not canPatch then
      -- full rebuild: render every static light at its true position; the aggregate
      -- frame is now exactly the true scroll, so the residue resets to zero.
      love.graphics.setCanvas( self.static_shadow_buffer )
      love.graphics.clear()
      love.graphics.setCanvas()
      for i = 1, #self.visibleLights do
        local light = self.visibleLights[i]
        if light.static then
          -- Build this light's camera-invariant caster set here, at the rebuild, and
          -- reuse it on the scroll-patch band frames until the next rebuild.
          self:_drawLightShadow(light, self.static_shadow_buffer, l, t, s, ss, sl, st, ssc, 0, 0, nil, self.bodies, self:_gatherStaticCasters(light))
          light._cacheValid = true
        end
      end
      self._staticValid = true
      self._aggResX, self._aggResY = 0, 0
    elseif idx ~= 0 or idy ~= 0 then
      -- incremental scroll: shift the aggregate by whole pixels and repaint the
      -- exposed strip in the snapped frame (offset by -residue); ride the residue on
      -- the stamp below.
      self._aggResX, self._aggResY = self._aggResX - idx, self._aggResY - idy
      resX, resY = self._aggResX, self._aggResY
      self:_scrollPatchStatic(idx, idy, maxR, l, t, s, ss, sl, st, ssc, -resX, -resY)
    else
      -- sub-pixel-only scroll: keep the aggregate, ride the accumulated residue.
      resX, resY = self._aggResX, self._aggResY
    end
  end

  love.graphics.setCanvas( self.shadow_buffer )
  love.graphics.clear()
  love.graphics.setCanvas()

  -- Stamp the cached static aggregate. The shadowShader writes lit rgb with alpha 1
  -- only where a light reached, so a premultiplied add deposits exactly those
  -- contributions (a plain add would scale rgb by the accumulated alpha). The
  -- aggregate sits on a whole-pixel grid; resX,resY is the leftover sub-pixel shift
  -- to its true screen position, resampled here once (never fed back, so no drift).
  if hasStatic then
    util.drawto(self.shadow_buffer, 0, 0, 1, false, function()
      love.graphics.setBlendMode("add", "premultiplied")
      love.graphics.setColor(1, 1, 1)
      love.graphics.draw(self.static_shadow_buffer, resX, resY)
      love.graphics.setBlendMode("alpha")
    end)
  end

  -- Render the dynamic (non-static) lights live on top. Add-blend clamping is
  -- order-independent for non-negative contributions, so grouping static-then-
  -- dynamic produces the same result as the original interleaved accumulation.
  for i = 1, #self.visibleLights do
    local light = self.visibleLights[i]
    if not light.static then
      self:_drawLightShadow(light, self.shadow_buffer, l, t, s, ss, sl, st, ssc)
    end
  end

  -- add in ambient color
  util.drawto(self.shadow_buffer, sl, st, ssc, false, function()
    love.graphics.setBlendMode("add")
    love.graphics.setColor({self.ambient[1], self.ambient[2], self.ambient[3]})
    love.graphics.rectangle("fill", -l/s, -t/s, w/s,h/s)
  end)

  -- Blur at the reduced resolution (shadowMap is free now, reuse it as the
  -- same-size ping-pong scratch). Scale the radius by ss so the blur covers the
  -- same SCREEN distance as full-res despite the coarser pixels.
  self.post_shader:drawBlur(self.shadow_buffer, {self.shadowBlur * ss}, self.shadowMap)
  -- Upscale the reduced-resolution shadow_buffer back to the full render_buffer.
  util.drawCanvasToCanvas(self.shadow_buffer, self.render_buffer, {blendmode = "multiply", scale = 1 / ss})
  love.graphics.setStencilTest()
end

-- draw material
function light_world:drawMaterial(l,t,w,h,s)
  for i = 1, #self.bodies do
    if self.bodies[i]:isVisible() then
      self.bodies[i]:drawMaterial()
    end
  end
end

-- draw glow
function light_world:drawGlow(l,t,w,h,s)
  if self.glowDown then
    self.glowTimer = math.max(0.0, self.glowTimer - love.timer.getDelta())
  else
    self.glowTimer = math.min(self.glowTimer + love.timer.getDelta(), 1.0)
  end

  if self.glowTimer == 1.0 or self.glowTimer == 0.0 then
    self.glowDown = not self.glowDown
  end

  local has_glow = false
  -- create glow map
  love.graphics.setCanvas( self.glowMap )
  love.graphics.clear()
  love.graphics.setCanvas()
  util.drawto(self.glowMap, l, t, s, false, function()
    for i = 1, #self.bodies do
      if self.bodies[i]:isVisible() and self.bodies[i].glowStrength > 0.0 then
        has_glow = true
        self.bodies[i]:drawGlow()
      end
    end
  end)

  if has_glow then
    self.post_shader:drawBlur(self.glowMap, {self.glowBlur})
    util.drawCanvasToCanvas(self.glowMap, self.render_buffer, {blendmode = "add"})
  end
end
-- draw refraction
function light_world:drawRefraction(l,t,w,h,s)
  -- create refraction map
  love.graphics.setCanvas( self.refractionMap )
  love.graphics.clear()
  love.graphics.setCanvas()
  util.drawto(self.refractionMap, l, t, s, false, function()
    for i = 1, #self.bodies do
      if self.bodies[i]:isVisible() then
        self.bodies[i]:drawRefraction()
      end
    end
  end)

  self.refractionShader:send("backBuffer", self.render_buffer)
  self.refractionShader:send("refractionStrength", self.refractionStrength)
  util.drawCanvasToCanvas(self.refractionMap, self.render_buffer, {shader = self.refractionShader})
end

-- draw reflection
function light_world:drawReflection(l,t,w,h,s)
  -- create reflection map
  love.graphics.setCanvas( self.reflectionMap )
  love.graphics.clear()
  love.graphics.setCanvas()
  util.drawto(self.reflectionMap, l, t, s, false, function()
    for i = 1, #self.bodies do
      if self.bodies[i]:isVisible() then
        self.bodies[i]:drawReflection()
      end
    end
  end)

  self.reflectionShader:send("backBuffer", self.render_buffer)
  self.reflectionShader:send("reflectionStrength", self.reflectionStrength)
  self.reflectionShader:send("reflectionVisibility", self.reflectionVisibility)
  util.drawCanvasToCanvas(self.reflectionMap, self.render_buffer, {shader = self.reflectionShader})
end

-- new light
function light_world:newLight(x, y, red, green, blue, range)
  self.lights[#self.lights + 1] = Light(x, y, red, green, blue, range)
  return self.lights[#self.lights]
end

function light_world:clear()
  light_world:clearLights()
  light_world:clearBodies()
end

function light_world:setTranslation(l, t, s)
  self.l, self.t, self.s = l or self.l, t or self.t, s or self.s
end

function light_world:setScale(s) self.s = s end
function light_world:clearLights() self.lights = {} end
function light_world:clearBodies() self.bodies = {} end
function light_world:setAmbientColor(red, green, blue)
  self.ambient = {red, green, blue}
  for i, v in ipairs(self.ambient) do if v > 1 then self.ambient[i] = v / 255 end end
end
function light_world:setShadowBlur(blur) self.shadowBlur = blur end
function light_world:setGlowStrength(strength) self.glowBlur = strength end
function light_world:setRefractionStrength(strength) self.refractionStrength = strength end
function light_world:setReflectionStrength(strength) self.reflectionStrength = strength end
function light_world:setReflectionVisibility(visibility) self.reflectionVisibility = visibility end
function light_world:getBodyCount() return #self.bodies end
function light_world:getBody(n) return self.bodies[n] end
function light_world:getLightCount() return #self.lights end
function light_world:getLight(n) return self.lights[n] end
function light_world:newRectangle(...) return self:newBody("rectangle", ...) end
function light_world:newAnimationGrid(...) return self:newBody("animation", ...) end
function light_world:newCircle(...) return self:newBody("circle", ...) end
function light_world:newPolygon(...) return self:newBody("polygon", ...) end
function light_world:newImage(...) return self:newBody("image", ...) end

function light_world:newRefraction(...)
  self.disableRefraction = false
  self.refractionMap = self.refractionMap or love.graphics.newCanvas(self.w, self.h)
  return self:newBody("refraction", ...)
end
function light_world:newReflection(normal, ...)
  self.disableReflection = false
  self.reflectionMap = self.reflectionMap or love.graphics.newCanvas(self.w, self.h)
  return self:newBody("reflection", ...)
end

-- new body
function light_world:newBody(type, ...)
  local id = #self.bodies + 1
  self.bodies[id] = Body(id, type, ...)
  return self.bodies[#self.bodies]
end

function light_world:is_body(target)
  return target.type ~= nil
end

function light_world:is_light(target)
  return target.angle ~= nil
end

function light_world:remove(to_kill)
  if self:is_body(to_kill) then
    for i = 1, #self.bodies do
      if self.bodies[i] == to_kill then
        table.remove(self.bodies, i)
        return true
      end
    end
  elseif self:is_light(to_kill) then
    for i = 1, #self.lights do
      if self.lights[i] == to_kill then
        table.remove(self.lights, i)
        return true
      end
    end
  end

  -- failed to find it
  return false
end

return setmetatable({new = new}, {__call = function(_, ...) return new(...) end})
