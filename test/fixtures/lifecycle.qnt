module lifecycle {
  import tenet.* from "../../quint/tenet"

  type Phase = Fresh | Attached | Drained | Detached | Replayed
  type State = { phase: Phase, captureOk: bool }
  type Event = Attach | Drain(bool) | Detach(bool) | Replay | Unknown
  pure val initial: State = { phase: Fresh, captureOk: true }

  pure def pre(s: State, e: Event): str = match e {
    | Attach => if (s.phase == Fresh) "" else "attach once"
    | Drain(_) => if (s.phase == Attached) "" else "drain once after attach"
    | Detach(_) => if (s.phase == Drained) "" else "detach once after drain"
    | Replay => if (s.phase == Detached and s.captureOk) "" else "replay requires successful capture and detach"
    | Unknown => "unknown event"
  }

  pure def advance(s: State, e: Event): State = match e {
    | Attach => { ...s, phase: Attached }
    | Drain(ok) => { phase: Drained, captureOk: ok }
    | Detach(ok) => { phase: Detached, captureOk: s.captureOk and ok }
    | Replay => { ...s, phase: Replayed }
    | Unknown => s
  }

  pure def safety(s: State): str =
    if (s.phase == Replayed and not(s.captureOk)) "replayed failed capture" else ""

  pure def finished(s: State): str =
    if (s.phase == Replayed) ""
    else if (s.phase != Detached) "detach required"
    else if (s.captureOk) "replay required"
    else ""

  pure def decode(e: WireEvent): Event =
    if (e._2 != []) Unknown
    else if (e._1 == "attach") Attach
    else if (e._1 == "drain") Drain(true)
    else if (e._1 == "drain_failed") Drain(false)
    else if (e._1 == "detach") Detach(true)
    else if (e._1 == "detach_failed") Detach(false)
    else if (e._1 == "replay") Replay
    else Unknown

  pure def tenet(events: List[WireEvent], complete: bool): Verdict = {
    val decoded = events.foldl([], (acc, e) => acc.append(decode(e)))
    checkTrace(decoded, complete, initial, pre, advance, safety, finished)
  }

  var state: State
  action init = state' = initial
  action take(e: Event): bool = all {
    pre(state, e) == "",
    state' = advance(state, e),
  }
  action step = any {
    take(Attach), take(Drain(true)), take(Drain(false)),
    take(Detach(true)), take(Detach(false)), take(Replay),
  }
  val safe = safety(state) == ""
  observation attached = state.phase == Attached
  observation drained = state.phase == Drained
  observation cleanedAfterFailure = state.phase == Detached and not(state.captureOk)
  observation replayed = state.phase == Replayed
}
