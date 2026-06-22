# Software rendering

This fork adds a path for running with shadows on a **GPU-less / software renderer**
(llvmpipe, softpipe). The shadow pass is the cost; two knobs cut it.

## Half-resolution shadows

```lua
LightWorld({ shadowScale = 0.5 })   -- shadow pipeline at half res, upscaled at composite
```

Shadows are low-frequency (blurred), so dropping their resolution is cheap and barely
visible. `0.5` is ~4x fewer shadow fragments. Real GPUs are byte-identical at `1.0`.

## Static shadow cache

A light that is world-fixed (it only translates with the camera) casts the same shadow
every frame, just shifted. Tag those lights static and their shadows are rendered once
into a screen-space aggregate, then shifted with the camera instead of recomputed:

```lua
roomLight:setStatic(true)   -- world-fixed: cached
-- leave screen-fixed / moving lights (a follow-lamp, hazards) untagged: they stay live
```

The library tracks camera scroll and rebuilds only what is needed. You must tell it about
the one thing it can't see — a **caster change** within a static light's range (a door
opens, a wall is destroyed):

```lua
world:invalidateStaticShadows()    -- rebuild every static light's cache next frame
light:invalidateShadowCache()      -- or just one light
```

Changing a static light's own colour / range / direction / glow invalidates it
automatically. Plain movement does not (that's the point).

## Measured

Endless Dark on llvmpipe, `shadowScale = 0.5`, 21 room lights, half-res:

| | shadow pass / frame | fps |
|---|---|---|
| upstream | ~90 ms standing, ~112 ms moving | ~8 |
| this fork | ~34 ms standing, ~28 ms moving | ~23 |

Strict improvement (never slower than the live path, even mid-scroll). ~3x fps.

## Try it

```sh
love .                      # example browser → "Software Render (static shadow cache)"
                            #   SPACE toggles the cache; watch the frame time
love . bench mine 8 0.5     # headless benchmark, captures frames + prints frame time
love . benchdiff base mine  # perceptual diff of two benchmark runs (proves look is kept)
```
