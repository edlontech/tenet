module precedence {
  import evidence.* from "./evidence"
  pure def ordered(s: Schema): List[Rule] = s.tags.foldl([], (acc,a) =>
    s.tags.foldl(acc, (out,b) => if (a == b) out else out.append(rule(4,0,[a],[b]))))
  pure def candidates(s: Schema): Set[Rule] = asSet(ordered(s))

  pure def firstIndex(events: Row, tag: int): int =
    range(0,events.length()).foldl(0, (found,i) =>
      if (found == 0 and events.nth(i) == tag) i+1 else found)

  pure def evaluate(r: Rule, h: History): Verdict = {
    val a = firstIndex(h.events,r.left.head())
    val b = firstIndex(h.events,r.right.head())
    if (b == 0) verdict(4,0) else if (a > 0 and a < b) verdict(1,b) else verdict(2,b)
  }
}
