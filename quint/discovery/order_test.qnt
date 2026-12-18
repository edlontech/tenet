module order_test {
  import evidence.* from "./evidence"
  import precedence as p from "./precedence"
  import monotonicity as m from "./monotonicity"
  pure val h = {key:1, complete:false, events:[1,2,3,4], rows:[[1],[0],[0],[1],[2]]}
  run lifecycleTest = {
    val r = rule(4,0,[3],[4])
    and {
      p::evaluate(r,h).status == 1,
      p::evaluate(r,{...h,events:[1,5,3]}).status == 4,
      p::evaluate(r,{...h,events:[1,2,4,3,4]}) == verdict(2,3),
      p::evaluate(r,{...h,key:2,events:[4]}) == verdict(2,1),
    }
  }
  run reversalTest = and {
    m::candidates({numbers:[0],counters:[1],facts:[],tags:[]}).size() == 2,
    m::evaluate(rule(5,0,[0],[1]),h) == verdict(2,1),
    m::evaluate(rule(5,0,[0],[-1]),h) == verdict(2,3),
    not(m::changed(0,{...h,rows:[[1],[1]]})),
    m::evaluate(rule(5,0,[0],[1]),{...h,events:[]}).status == 4,
  }
  run noChangeTest = {
    val flat = {...h,rows:[[1],[1],[1],[1],[1]]}
    and {
      m::evaluate(rule(5,0,[0],[1]),flat).status == 4,
      m::evaluate(rule(5,0,[0],[-1]),flat).status == 4,
    }
  }
}
