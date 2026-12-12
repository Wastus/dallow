import 'helpers.dart';

// Reachable from main: what it references stays alive.
String describeGenerated() => helperOfGeneratedCode();

// Unreachable, but generated: never reported.
void unusedInGenerated() {}

class UnusedGeneratedClass {
  void unusedGeneratedMember() {}
}

// Over any complexity limit, but generated: nobody may simplify it.
int complexGenerated(int a) {
  if (a > 1) return 1;
  if (a > 2) return 2;
  if (a > 3) return 3;
  return a > 4 ? 4 : 5;
}
