module boolean_test {
  import evidence.* from "./evidence"
  import exclusion as ex from "./exclusion"
  import implication as imp from "./implication"
  pure val schema = { counters: [], numbers: [], facts: [0,1,2], tags: [] }
  pure val h = { key: 1, complete: true, events: [1,2,3,4,5,6],
    rows: [[0,0,0],[1,0,0],[0,1,0],[0,0,1],[1,1,0],[1,0,1],[0,1,1]] }
  run minimalTripleTest = {
    val triple = rule(2,0,[0,1,2],[])
    and {
      ex::candidates(schema).filter(r => r.timing == 0 and ex::evaluate(r,h).status == 1) == Set(triple),
      ex::coverage(triple,h) == [1,1,1],
      ex::coverage(triple,{...h,rows:h.rows.slice(0,6)}) == [0,1,1],
      ex::evaluate(triple,{...h,rows:[[1,1,1]]}).status == 2,
    }
  }
  run premisesTest = {
    val r = rule(3,0,[0,1],[2])
    val endOk = {...h,rows:h.rows.append([1,1,1])}
    and {
      imp::candidates(schema).size() == 18,
      imp::evaluate(r,h) == verdict(2,4),
      imp::evaluate(r,{...h,rows:[[1,0,1],[0,1,1]]}).status == 4,
      imp::evaluate({...r,timing:1},endOk).status == 1,
      imp::evaluate(r,endOk).status == 2,
    }
  }
  run absentFactsTest = {
    val pair = rule(2,0,[0,1],[])
    and {
      ex::evaluate(pair,{...h,rows:[[0,0,0],[0,0,1]]}).status == 4,
      ex::evaluate(pair,{...h,rows:[[0,0,0],[1,0,0]]}).status == 1,
    }
  }
}
