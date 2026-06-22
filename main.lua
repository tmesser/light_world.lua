function love.load(args)
  local mode = args and args[1]
  if mode == "bench" then
    require("bench.run").start(args)         -- love . bench <label> [scroll] [shadowScale]
  elseif mode == "benchdiff" then
    require("bench.diff").start(args)        -- love . benchdiff <labelA> <labelB>
  else
    require('examples.examples_list').start("examples_list.lua")
  end
end
