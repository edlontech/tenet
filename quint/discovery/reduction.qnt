module reduction {
  import evidence.* from "./evidence"
  import discovery.judge from "./discovery"

  pure def accepted(rs: List[Rule], universe: Set[History]): Set[History] =
    universe.filter(h => asSet(rs).forall(r => judge(r,h).status != 2))

  // Remove larger checks first. Break ties in reverse input order.
  pure def reduce(rs: List[Rule], universe: Set[History]): (List[Rule],List[Rule]) =
    if (universe == Set() or universe.exists(h => asSet(rs).exists(r => judge(r,h).status == 3))) (rs,[])
    else {
      val target = accepted(rs,universe)
      val ids = range(0,rs.length())
      val order = [6,5,4,3,2,1].foldl([], (acc,n) => acc.concat(ids.foldl([], (out,i) =>
        if (rs.nth(i).left.length()+rs.nth(i).right.length() == n) [i].concat(out) else out)))
      val core = order.foldl(ids, (keep,i) => {
        val rest = keep.select(j => j != i)
        if (accepted(rest.transform(j => rs.nth(j)),universe) == target) rest else keep
      })
      (core.transform(i => rs.nth(i)),ids.select(i => not(asSet(core).contains(i))).transform(i => rs.nth(i)))
    }
}
