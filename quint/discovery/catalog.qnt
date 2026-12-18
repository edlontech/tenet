module catalog {
  import evidence.* from "./evidence"
  import conservation as c from "./conservation"
  import exclusion as e from "./exclusion"
  import implication as i from "./implication"
  import precedence as p from "./precedence"
  import monotonicity as m from "./monotonicity"

  pure def pairs(n: int): int = n*(n-1)/2
  pure def triples(n: int): int = n*(n-1)*(n-2)/6
  pure def sums(n: int): int = n+pairs(n)+triples(n)
  // Two timings cancel the symmetry factor of two for conservation.
  pure def countRules(s: Schema, fs: Set[int]): int = {
    val n = s.counters.length()+s.numbers.length()
    val b = s.facts.length()
    val t = s.tags.length()
    val total = (if (fs.contains(1)) n*sums(n-1)+pairs(n)*sums(n-2)+triples(n)*sums(n-3) else 0)
      + (if (fs.contains(2)) 2*(pairs(b)+triples(b)) else 0)
      + (if (fs.contains(3)) 2*b*((b-1)+pairs(b-1)) else 0)
      + (if (fs.contains(4)) t*(t-1) else 0)
      + (if (fs.contains(5)) 2*s.numbers.length() else 0)
    if (total > 10000) 10001 else total
  }
  pure def page(s: Schema, fs: Set[int], offset: int, limit: int): List[Rule] = {
    val n = countRules(s,fs)
    if (n > 10000 or offset >= n or offset < 0 or limit <= 0) []
    else {
      val rules = (if (fs.contains(1)) c::ordered(s) else [])
        .concat(if (fs.contains(2)) e::ordered(s) else [])
        .concat(if (fs.contains(3)) i::ordered(s) else [])
        .concat(if (fs.contains(4)) p::ordered(s) else [])
        .concat(if (fs.contains(5)) m::ordered(s) else [])
      rules.slice(offset, if (offset+limit > n) n else offset+limit)
    }
  }
}
