// Two clients read a single immutable bit. The generator always predicts zero.
module explore {
  var lastClient: int
  var prediction: int

  action init = all { lastClient' = 0, prediction' = 0 }
  action step = {
    nondet client = Set(1, 2).oneOf()
    all { lastClient' = client, prediction' = prediction }
  }
  // A directed scenario for `test: "rereadTest"`, which records no picks.
  action read(client: int): bool = all { lastClient' = client, prediction' = prediction }
  run rereadTest = init.then(read(2)).then(read(1)).then(read(1))
  val readHappened = lastClient != 0
  val stable = prediction == 0

  // Either constant history is legal, even if it differs from the prediction.
  pure def tenet(events: List[(str, List[int])], complete: bool): (int, str) = {
    val result = events.foldl((0, ""), (acc, e) =>
      if (acc._2 != "") acc
      else if (e == events.head() and Set("zero", "one").contains(e._1) and e._2 == [])
        (acc._1 + 1, "")
      else (acc._1 + 1, "stable reads"))
    if (result._2 == "") (0, "") else result
  }
}
