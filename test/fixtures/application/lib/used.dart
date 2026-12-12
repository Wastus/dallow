void usedFromMain() {}

class UsedClass {
  void usedMember() {}

  // Public, never called: an application has no outside caller for it.
  void unusedMember() {}

  void _unusedPrivateMember() {}
}
