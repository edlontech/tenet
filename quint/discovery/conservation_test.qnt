module conservation_test {
  import evidence.* from "./evidence"
  import conservation as c from "./conservation"

  pure def discover(rows: List[Row]): Set[Rule] = {
    val schema = { counters: [], numbers: range(0,rows.head().length()), facts: [], tags: [] }
    val h = { key: 1, complete: true, events: [0,0,0], rows: rows }
    c::candidates(schema).filter(r => r.timing == 0 and c::evaluate(r,h).status == 1)
  }
  run findBalanceTest = and {
    discover([[0,0,0],[1,0,1],[2,1,1],[2,2,0]]) == Set(rule(1,0,[0],[1,2])),
    discover([[0,0,0],[1,1,0],[1,2,1],[0,2,2]]) == Set(rule(1,0,[0,2],[1])),
    discover([[0,0,0],[1,0,1],[2,1,1],[2,2,1]]) == Set(),
    discover([[0,0,0,0,0],[1,0,1,0,0],[0,1,0,1,0],[2,1,1,1,1]]).contains(rule(1,0,[0,1],[2,3,4])),
  }
  run frozenTest = {
    val h = { key: 1, complete: true, events: [0], rows: [[2,2,1],[2,2,0]] }
    val r = rule(1,0,[0],[1,2])
    and {
      c::evaluate(r,h) == verdict(2,0),
      c::evaluate({...r,timing:1},h).status == 1,
      c::evaluate(r,{...h,rows:[[0,0,0],[1,9007199254740991,1]]}).status == 3,
    }
  }
  run absentTriggerTest = {
    val idle = { key: 1, complete: true, events: [0], rows: [[0,0],[0,0]] }
    val r = rule(1,1,[0],[1])
    and {
      c::evaluate(r,idle).status == 4,
      c::evaluate({...r,timing:0},idle).status == 4,
      c::evaluate(r,{...idle,rows:[[0,0],[1,1]]}).status == 1,
      c::evaluate(r,{...idle,rows:[[0,0],[1,0],[1,1]]}).status == 1,
      c::evaluate(r,{...idle,rows:[[1,0],[1,0]]}).status == 2,
    }
  }
}
