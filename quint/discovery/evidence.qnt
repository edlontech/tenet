module evidence {
  type Row = List[int]
  // Sorted, disjoint column IDs. Projected numbers are observations, not intent.
  type Schema = { counters: Row, numbers: Row, facts: Row, tags: Row }
  type History = { key: int, complete: bool, events: Row, rows: List[Row] }
  type Rule = { family: int, timing: int, left: Row, right: Row }
  // 1 support, 2 contradiction, 3 unknown, 4 absent trigger.
  type Verdict = { status: int, pos: int }

  pure def rule(f: int, t: int, l: Row, r: Row): Rule =
    { family: f, timing: t, left: l, right: r }
  pure def verdict(s: int, i: int): Verdict = { status: s, pos: i }
  pure def asSet(xs: List[a]): Set[a] = xs.indices().map(i => xs.nth(i))
  pure def transform(xs: List[a], f: a => b): List[b] = xs.foldl([], (acc,x) => acc.append(f(x)))
  pure def subsets(ids: Row, bound: int): List[Row] =
    ids.foldl([], (acc, i) => acc.append([i]).concat(
      acc.select(xs => xs.length() < bound).transform(xs => xs.append(i))))
  pure def timed(f: int, l: Row, r: Row): List[Rule] = [rule(f,0,l,r), rule(f,1,l,r)]

  pure def snapshots(r: Rule, h: History): List[Row] =
    if (r.timing == 0) h.rows
    else if (h.complete) [h.rows.nth(h.rows.length()-1)] else []

  pure def assess(r: Rule, h: History, check: Row => int): Verdict = {
    val rows = snapshots(r,h)
    if (rows == []) verdict(3,h.rows.length())
    else range(0,rows.length()).foldl(verdict(4,0), (v,i) => {
      val s = check(rows.nth(i))
      if (v.status == 2 or s == 4 or (v.status == 3 and s != 2)) v
      else verdict(s, if (r.timing == 1) h.rows.length() else i)
    })
  }
}
