// Experimental pure trace checker. Property callbacks return "" or the violated rule.
module tenet {
  type Verdict = (int, str)
  type WireEvent = (str, List[int])

  pure def checkTrace(
    events: List[e], complete: bool, initialState: s,
    pre: (s, e) => str, transition: (s, e) => s,
    invariant: s => str, completion: s => str
  ): Verdict = {
    val start = { state: initialState, index: 0, rule: invariant(initialState) }
    val last = events.foldl(start, (acc, event) => {
      if (acc.rule != "") acc
      else {
        val index = acc.index + 1
        val error = pre(acc.state, event)
        if (error != "") { ...acc, index: index, rule: error }
        else {
          val updated = transition(acc.state, event)
          { state: updated, index: index, rule: invariant(updated) }
        }
      }
    })
    if (last.rule != "") (if (last.index == 0) -1 else last.index, last.rule)
    else {
      val error = if (complete) completion(last.state) else ""
      if (error == "") (0, "") else (last.index + 1, error)
    }
  }
}
