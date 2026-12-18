module reduction_test {
  import evidence.* from "./evidence"
  import reduction.* from "./reduction"
  pure val rules = [rule(3,0,[0],[1]),rule(3,0,[1],[2]),rule(3,0,[0],[2])]
  pure val domain = 0.to(7).map(i => {key:i,complete:true,events:[],rows:[[i/4,i/2%2,i%2]]})
  run redundantChainTest = {
    val result = reduce(rules,domain)
    and {
      result == (rules.slice(0,2),[rules.nth(2)]),
      accepted(rules,domain).map(h => h.key) == Set(0,1,3,7),
      accepted(result._1,domain) == accepted(rules,domain),
      asSet(result._1).forall(r => accepted([r],domain).size() > 4),
    }
  }
  run undecidedTest = {
    val rs = [rule(3,1,[0],[1])]
    and {
      reduce(rules,Set()) == (rules,[]),
      reduce(rs,domain.map(h => {...h,complete:false})) == (rs,[]),
    }
  }
}
