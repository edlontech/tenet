module conservation {
  import evidence.* from "./evidence"

  pure def ordered(schema: Schema): List[Rule] = {
    val terms = subsets(schema.counters.concat(schema.numbers),3)
    terms.foldl([], (acc,l) => terms.foldl(acc, (out,r) =>
      if (l.head() < r.head() and asSet(l).intersect(asSet(r)) == Set())
        out.concat(timed(1,l,r)) else out))
  }
  pure def candidates(schema: Schema): Set[Rule] = asSet(ordered(schema))

  pure def total(row: Row, side: Row): int = {
    val limit = 9007199254740991
    side.foldl(0, (n,i) => {
      val x = row.nth(i)
      if (n > limit or x > limit or x < -limit or n+x > limit or n+x < -limit)
        limit+1 else n+x
    })
  }
  pure def evaluate(r: Rule, h: History): Verdict = assess(r,h, row => {
    val l = total(row,r.left)
    val rhs = total(row,r.right)
    if (l > 9007199254740991 or rhs > 9007199254740991) 3
    else if (l == rhs) 1 else 2
  })
}
