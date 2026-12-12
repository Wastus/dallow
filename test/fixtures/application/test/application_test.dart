import '../lib/test_only.dart';

// A test is a consumer of lib/: what it calls is not dead.
void main() {
  usedOnlyByTest();
}
