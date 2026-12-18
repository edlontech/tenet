// Count eligible attempts, never elapsed offers. Remember the first missed deadline.
module deadline {
  type Event = (str, List[int])
  type Window = { index: int, rejects: int, done: bool, missed: int }
  pure def advance(s: Window, e: Event): Window = {
    val pos = s.index + 1
    val n = if (e._1 == "rejected") s.rejects + 1 else s.rejects
    if (s.done or s.missed > 0) s
    else { index: pos, rejects: n, done: e._1 == "finished", missed: if (n == 10) pos else 0 }
  }
  pure def tenet(es: List[Event], complete: bool): (int, str) = {
    val s = es.foldl({ index: 0, rejects: 0, done: false, missed: 0 }, advance)
    if (s.missed > 0) (s.missed, "finish by attempt ten")
    else if (s.done) (0, "")
    else (-2 - s.index, "tenet:inconclusive")
  }
}
