// One job, one lost acknowledgement and at most one restart. No timing or concurrency.
module recovery {
  type Job = { input: str, effects: int, cached: bool }
  var job: Job
  action init = job' = { input: "", effects: 0, cached: false }
  action submit = all {
    job.input == "",
    job' = { input: "submit", effects: 1, cached: true },
  }
  action loseAck = all {
    job.input == "submit",
    job' = { ...job, input: "lose_ack" },
  }
  action crash = all {
    job.input == "lose_ack",
    job' = { ...job, input: "crash", cached: false },
  }
  pure def retry(s: Job, durable: bool): Job = {
    val seen = if (durable) s.effects > 0 else s.cached
    { input: "retry", cached: true, effects: if (seen or s.effects >= 2) s.effects else s.effects + 1 }
  }
  action advance(durable: bool): bool = any {
    submit, loseAck, crash,
    all { job.input == "crash", job' = retry(job, durable) },
  }
  action step = advance(true)
  action faulty = advance(false)
  observation recoveryAfterCommit = job.input == "retry" and job.effects > 0
  val atMostOneEffect = job.effects <= 1
}
