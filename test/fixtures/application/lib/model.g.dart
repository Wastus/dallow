import 'helpers.dart';

// Reachable from main: what it references stays alive.
String describeGenerated() => helperOfGeneratedCode();

// Unreachable, but generated: never reported.
void unusedInGenerated() {}

class UnusedGeneratedClass {
  void unusedGeneratedMember() {}
}
