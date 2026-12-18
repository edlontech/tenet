module implication {
  import evidence.* from "./evidence"
  pure def ordered(s: Schema): List[Rule] = subsets(s.facts,2).foldl([], (acc,xs) =>
    s.facts.foldl(acc, (out,i) => if (asSet(xs).contains(i)) out else out.concat(timed(3,xs,[i]))))
  pure def candidates(s: Schema): Set[Rule] = asSet(ordered(s))
  pure def evaluate(r: Rule, h: History): Verdict = assess(r,h, row =>
    if (asSet(r.left).exists(i => row.nth(i) == 0)) 4
    else if (row.nth(r.right.head()) == 1) 1 else 2)
}
