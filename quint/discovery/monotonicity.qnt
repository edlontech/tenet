module monotonicity {
  import evidence.* from "./evidence"
  pure def ordered(s: Schema): List[Rule] = s.numbers.foldl([], (acc,i) =>
    acc.append(rule(5,0,[i],[1])).append(rule(5,0,[i],[-1])))
  pure def candidates(s: Schema): Set[Rule] = asSet(ordered(s))
  pure def changed(i: int, h: History): bool =
    h.rows.indices().exists(j => h.rows.nth(j).nth(i) != h.rows.head().nth(i))

  pure def evaluate(r: Rule, h: History): Verdict = {
    val col = r.left.head()
    if (h.events == [] or h.events.length()+1 != h.rows.length()) verdict(4,0)
    // A value that never changes is evidence for neither direction.
    else if (not(changed(col,h))) verdict(4,0)
    else range(1,h.rows.length()).foldl(verdict(1,0), (v,i) => {
      val before = h.rows.nth(i-1).nth(col)
      val after = h.rows.nth(i).nth(col)
      if (v.status == 2 or (if (r.right.head() == 1) before <= after else before >= after)) v
      else verdict(2,i)
    })
  }
}
