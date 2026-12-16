module tenet_test {
  import tenet.* from "./tenet"

  // A second instantiation, with integers for both event and state.
  pure def counter(events: List[int], start: int, complete: bool): Verdict =
    checkTrace(events, complete, start,
      (s, n) => if (s + n < 0) "underflow" else "",
      (s, n) => s + n,
      s => if (s > 2) "capacity" else "",
      s => if (s != 0) "not empty" else "")

  run initialTest = counter([-1], 3, false) == (-1, "capacity")
  run firstFailureTest = counter([1, 2, -4], 0, true) == (2, "capacity")
  run preconditionTest = counter([-1, 1], 0, true) == (1, "underflow")
  run emptyTest = counter([], 1, true) == (1, "not empty")
  run successTest = counter([2, -2], 0, true) == (0, "")
}
