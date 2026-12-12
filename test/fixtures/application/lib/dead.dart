// Public and never referenced from an entrypoint: dead in an application.
void unusedPublicFunction() {}

class UnusedPublicClass {
  void method() {}
}

// Referenced only by dead code, which is itself reported.
void usedOnlyByDeadFunction() {}

void deadCaller() => usedOnlyByDeadFunction();
