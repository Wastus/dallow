/// A package-internal interface that is called through, and a superclass that
/// holds the implementation of the member the call runs.
abstract class Runnable {
  void run();
}

class RunBase {
  void run() {}
}

class RunBaseImpl extends RunBase implements Runnable {}

/// Runs `RunBase.run`, which nothing calls by its own name.
String runThroughInterface() {
  final Runnable runnable = RunBaseImpl();
  runnable.run();
  return 'ran';
}
