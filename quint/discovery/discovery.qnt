module discovery {
  import evidence.* from "./evidence"
  import catalog as cat from "./catalog"
  import conservation as c from "./conservation"
  import exclusion as e from "./exclusion"
  import implication as imp from "./implication"
  import precedence as p from "./precedence"
  import monotonicity as m from "./monotonicity"

  pure def judge(r: Rule, h: History): Verdict =
    if (r.family == 1) c::evaluate(r,h)
    else if (r.family == 2) e::evaluate(r,h)
    else if (r.family == 3) imp::evaluate(r,h)
    else if (r.family == 4) p::evaluate(r,h)
    else if (r.family == 5) m::evaluate(r,h) else verdict(3,0)

  // Eligibility travels as min/max pairs. A flag is the range [0,flag].
  pure def mergeRanges(a: Row, b: Row): Row =
    if (a == []) b else if (b == []) a else
    range(0,a.length()).transform(i => {
      val x = a.nth(i)
      val y = b.nth(i)
      if ((i%2 == 0) == (x < y)) x else y
    })
  pure def stats(r: Rule, h: History): Row =
    if (r.family == 4) []
    else if (r.family == 5) [0,if (m::changed(r.left.head(),h)) 1 else 0]
    else if (r.family == 2) e::coverage(r,h).foldl([], (acc,x) => acc.concat([0,x]))
    else {
      val cols = if (r.family == 1) r.left.concat(r.right) else r.right
      val rows = if (r.family == 1) h.rows else snapshots(r,h)
      rows.foldl([], (acc,row) => mergeRanges(acc,
        cols.foldl([], (xs,i) => xs.concat([row.nth(i),row.nth(i)]))))
    }

  type Located = { h: History, trace: int, positions: Row }
  pure def collect(r: Rule, groups: List[Located]): Row = {
    val initial = { counts:[0,0,0,0], witness:[0,0], trace:0, pos:0, bounds:[] }
    val result = groups.foldl(initial, (acc,g) => {
      val h = g.h
      val v = judge(r,h)
      val i = v.status-1
      val pos = if (g.positions == [] or v.pos == 0) v.pos
        else if (v.pos > h.events.length()) 1001 else g.positions.nth(v.pos-1)
      val first = i == 1 and (acc.trace == 0 or g.trace < acc.trace or (g.trace == acc.trace and pos < acc.pos))
      { counts: acc.counts.replaceAt(i,acc.counts.nth(i)+1),
        trace: if (first) g.trace else acc.trace, pos: if (first) pos else acc.pos,
        witness: if (first) [h.key,v.pos] else acc.witness,
        bounds: mergeRanges(acc.bounds,stats(r,h)) }
    })
    result.counts.concat(result.witness).concat(result.bounds)
  }

  // Zero means suppressed during discovery only. No eligibility test on fresh data.
  pure def classify(r: Rule, summary: Row, frozen: bool): int = {
    val varied = range(6,summary.length()).select(i => i%2 == 0)
      .foldl(true, (ok,i) => ok and summary.nth(i) < summary.nth(i+1))
    val supports = summary.head()
    if (not(frozen) and (not(varied) or supports == 0)) 0
    else if (summary.nth(1) > 0) 2
    else if (summary.nth(2) > 0 or supports == 0) 3 else 1
  }

  // v1: [1,operation,batch,body length,groups], body, same header with -1.
  // 1 count / 2 page: [#counters,#numbers,#facts,#tags], families, [offset,limit] for page.
  // IDs start at zero within the flattened schema; tags have their own namespace.
  // Rules: [one-based ID,family,timing,left length,left...,right...].
  pure def descriptor(xs: Row): Rule = {
    val split = xs.nth(3)+4
    rule(xs.nth(1),xs.nth(2),xs.slice(4,split),xs.slice(split,xs.length()))
  }
  pure def catalogRows(op: int, body: List[Row]): List[Row] = {
    val widths = body.head()
    val a = widths.head()
    val b = a+widths.nth(1)
    val s = { counters: range(0,a), numbers: range(a,b), facts: range(b,b+widths.nth(2)), tags: range(0,widths.nth(3)) }
    val fs = asSet(body.nth(1))
    if (op == 1) [[cat::countRules(s,fs)]]
    else {
      val start = body.nth(2).head()
      cat::page(s,fs,start,body.nth(2).nth(1)).foldl([], (out,r) =>
        out.append([start+out.length()+1,r.family,r.timing,r.left.length()].concat(r.left).concat(r.right)))
    }
  }

  // 3 evaluate: rule rows then [key,complete,n,tags...,flattened snapshots including init...].
  // Reply: [ID,support,contradiction,unknown,absent,first key,local position,bounds...].
  // Bit 1 adds trace and n original positions after the tags for interleaved identities.
  pure def history(xs: Row): Located = {
    val n = xs.nth(2)
    val located = xs.nth(1) >= 2
    val start = if (located) 4+2*n else 3+n
    val width = (xs.length()-start)/(n+1)
    val rows = range(0,n+1).transform(i => xs.slice(start+i*width,start+(i+1)*width))
    { h: { key:xs.head(), complete:xs.nth(1)%2 == 1, events:xs.slice(3,3+n), rows:rows },
      trace: if (located) xs.nth(3+n) else xs.head(),
      positions: if (located) xs.slice(4+n,start) else [] }
  }
  pure def evaluateRows(body: List[Row], n: int): List[Row] = {
    val split = body.length()-n
    val groups = body.slice(split,body.length()).foldl([], (acc,xs) => acc.append(history(xs)))
    body.slice(0,split).foldl([], (acc,xs) => acc.append([xs.head()].concat(collect(descriptor(xs),groups))))
  }

  // 4 classify: [frozen], alternating rule and merged summary (without ID). Reply [ID,status].
  pure def decisions(body: List[Row]): List[Row] =
    range(0,(body.length()-1)/2).transform(i => {
      val xs = body.nth(1+2*i)
      List(xs.head(),classify(descriptor(xs),body.nth(2+2*i),body.head() == [1]))
    })
  pure def batch(request: List[Row]): List[Row] =
    if (request.length() < 3 or request.head().length() != 5) [] else {
      val header = request.head()
      val op = header.nth(1)
      val id = header.nth(2)
      val n = header.nth(3)
      val groups = header.nth(4)
      val body = request.slice(1,request.length()-1)
      val valid = and {
        header.head() == 1, id > 0, n == body.length(),
        request.nth(request.length()-1) == header.replaceAt(0,-1),
        or {
          op.in(Set(1,2)) and groups == 0 and n == op+1 and body.head().length() == 4,
          op == 3 and groups > 0 and groups < n,
          op == 4 and groups > 0 and n >= 3 and n%2 == 1 and body.head().in(Set([0],[1])),
        },
      }
      if (not(valid)) [] else {
        val rows = if (op < 3) catalogRows(op,body) else if (op == 3) evaluateRows(body,groups) else decisions(body)
        val reply = header.replaceAt(3,rows.length())
        List(reply).concat(rows).append(reply.replaceAt(0,-1))
      }
    }
}
