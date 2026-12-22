/// A package-internal class whose members are called only inside the body of a
/// nameless extension.
class Account {
  Account copyWith() => Account();
}

int _calledByNameless() => 1;

extension on Account {
  int total() => copyWith().hashCode + _calledByNameless();

  void unusedInNameless() {}
}

/// Reachable from the public API, and it is the only thing that names a member
/// of the nameless extension.
int describeNameless() => Account().total();
