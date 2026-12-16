// Yach-shaped turn and queue rules behind Tenet's pure checker convention.
module queue {
  import tenet.* from "../../quint/tenet"

  type Event = TurnStarted(int) | Finished(int) | Cancelled(int) | Queued(int) | Started(int)
    | Removed(int) | Retry((int, int)) | Delta | Unknown
  // `active` holds at most one turn. Cancelling a turn keeps its pending prompts.
  type State = { active: Set[int], turns: Set[int], pending: List[int], seen: Set[int] }
  pure val initial: State = { active: Set(), turns: Set(), pending: [], seen: Set() }

  pure def ends(s: State, id: int): str =
    if (s.active == Set(id)) "" else "only the active turn can end"

  pure def pre(s: State, e: Event): str = match e {
    | TurnStarted(id) =>
      if (s.active != Set()) "one turn at a time"
      else if (s.turns.contains(id)) "turn ids are not reused"
      else ""
    | Finished(id) => ends(s, id)
    | Cancelled(id) => ends(s, id)
    | Queued(id) => if (s.seen.contains(id)) "prompt ids are not reused" else ""
    | Removed(id) =>
      if (s.pending.select(p => p == id).length() == 0) "only pending prompts can be removed"
      else ""
    | Started(id) =>
      if (s.pending.length() == 0 or s.pending.head() != id) "start the oldest pending prompt"
      else ""
    | Retry(r) =>
      if (s.active == Set()) "retry only during a turn"
      else if (r._1 < 1 or r._1 > r._2) "retry within budget"
      else ""
    | Delta => if (s.active == Set()) "text only during a turn" else ""
    | Unknown => "unknown event"
  }

  pure def advance(s: State, e: Event): State = match e {
    | TurnStarted(id) => { ...s, active: Set(id), turns: s.turns.union(Set(id)) }
    | Finished(_) => { ...s, active: Set() }
    | Cancelled(_) => { ...s, active: Set() }
    | Queued(id) => { ...s, pending: s.pending.append(id), seen: s.seen.union(Set(id)) }
    | Removed(id) => { ...s, pending: s.pending.select(p => p != id) }
    | Started(_) => { ...s, pending: s.pending.tail() }
    | Retry(_) => s
    | Delta => s
    | Unknown => s
  }

  pure def invariant(s: State): str = ""

  // Only checked when the caller asks for a complete history.
  pure def finished(s: State): str =
    if (s.active != Set()) "no active turn"
    else if (s.pending.length() > 0) "queue drained"
    else ""

  pure def decode(e: WireEvent): Event = {
    val tag = e._1
    val ids = e._2
    if (ids.length() == 1) {
      val id = ids[0]
      if (tag == "turn_started") TurnStarted(id)
      else if (tag == "finished") Finished(id)
      else if (tag == "cancelled") Cancelled(id)
      else if (tag == "queued") Queued(id)
      else if (tag == "started") Started(id)
      else if (tag == "removed") Removed(id)
      else Unknown
    }
    else if (tag == "retry" and ids.length() == 2) Retry((ids[0], ids[1]))
    else if (tag == "delta" and ids.length() == 0) Delta
    else Unknown
  }

  pure def tenet(events: List[WireEvent], complete: bool): Verdict = {
    val decoded = events.foldl([], (acc, e) => acc.append(decode(e)))
    checkTrace(decoded, complete, initial, pre, advance, invariant, finished)
  }
}
