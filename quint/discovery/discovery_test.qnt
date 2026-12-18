module discovery_test {
  import evidence.* from "./evidence"
  import discovery.* from "./discovery"
  run prefixIsNotLossTest = {
    val h = {key:1,complete:false,events:[0],rows:[[0,0],[1,0]]}
    val r = rule(1,1,[0],[1])
    and {
      judge(r,h).status == 3,
      judge(r,{...h, complete:true}) == verdict(2,2),
      judge({...r,timing:0},h) == verdict(2,1),
    }
  }
  run catalogFrameTest = and {
    batch([[1,1,7,2,0],[0,0,0,2],[4],[-1,1,7,2,0]]) == [[1,1,7,1,0],[2],[-1,1,7,1,0]],
    batch([[1,2,8,3,0],[0,0,0,2],[4],[0,1],[-1,2,8,3,0]]) == [[1,2,8,1,0],[1,4,0,1,0,1],[-1,2,8,1,0]],
    batch([[1,1,7,2,0],[0,0,0,2],[4],[-1,1,8,2,0]]) == [],
  }
  run votesTest = and {
    batch([[1,3,9,3,2],[1,4,0,1,0,1],[8,0,2,0,1],[9,0,1,1],[-1,3,9,3,2]])
      == [[1,3,9,1,2],[1,1,1,0,0,9,1],[-1,3,9,1,2]],
    batch([[1,4,10,3,1000],[0],[1,4,0,1,0,1],[999,1,0,0,999,2],[-1,4,10,3,1000]])
      == [[1,4,10,1,1000],[1,2],[-1,4,10,1,1000]],
    classify(rule(4,0,[0],[1]),[0,2,0,0,1,1],true) == 2,
    classify(rule(3,0,[0],[1]),[2,0,0,0,0,0,1,1],false) == 0,
    classify(rule(1,0,[0],[1]),[1,0,0,0,0,0,2,2,2,2],false) == 0,
    classify(rule(2,0,[0,1,2],[]),[2,0,0,0,0,0,0,1,0,1,0,0],false) == 0,
  }
}
