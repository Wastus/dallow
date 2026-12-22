import '../lib/dispatch.dart';

// What mockito generates for a test: a declaration of a generated file in a
// consumer file overrides a member of lib/ without calling it.
class MockMockable implements Mockable {
  @override
  void onlyTheMockOverrides() {}
}
