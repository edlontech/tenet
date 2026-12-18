module exclusion {
  import evidence.* from "./evidence"
  pure def ordered(s: Schema): List[Rule] = subsets(s.facts,3)
    .select(xs => xs.length() > 1).foldl([], (acc,xs) => acc.concat(timed(2,xs,[])))
  pure def candidates(s: Schema): Set[Rule] = asSet(ordered(s))
  pure def evaluate(r: Rule, h: History): Verdict = assess(r,h, row =>
    if (asSet(r.left).forall(i => row.nth(i) == 1)) 2 else 1)

  // Each maximal proper subset must be witnessed somewhere in the corpus.
  pure def coverage(r: Rule, h: History): Row = {
    val rows = snapshots(r,h)
    r.left.transform(x => if (rows.indices().exists(j =>
      asSet(r.left).forall(i => i == x or rows.nth(j).nth(i) == 1))) 1 else 0)
  }
}
