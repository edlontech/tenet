// A single handle, abstracting task scheduling. Stuttering is a real pause.
module handoff {
  var phase: str
  action init = phase' = "Fresh"
  action owner = any {
    all { phase == "Fresh", phase' = "Ready" },
    all { phase == "Ready", phase' = "Dispatched" },
    all { phase == "Dispatched", phase' = "Finished" },
    all { phase == "Finished", phase' = phase },
  }
  action step = any {
    owner,
    all { phase == "Dispatched", phase' = "Ready" },
  }
  observation finished = phase == "Finished"
  temporal eventualFinish = eventually(phase == "Finished")
  temporal servedFinish = and {
    always(eventually(phase != "Fresh")),
    always(eventually(phase != "Ready")),
    always(eventually(phase != "Dispatched")),
  } implies eventualFinish
}
