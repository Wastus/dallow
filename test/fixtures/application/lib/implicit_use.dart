// Members that run without a name or an operator expression: an object passed
// where a function is expected runs its `call`, and a relational pattern runs
// the operator of the matched value's type.

abstract class Task {
  void call();

  void neverRun();
}

class TaskImpl implements Task {
  @override
  void call() {}

  @override
  void neverRun() {}
}

class PlainCallable {
  void call() {}
}

void runIt(void Function() function) => function();

abstract class Ranked {
  bool operator <(Ranked other);

  bool operator >(Ranked other);
}

class Rank implements Ranked {
  const Rank(this.value);

  final int value;

  @override
  bool operator <(Ranked other) => value < (other as Rank).value;

  @override
  bool operator >(Ranked other) => value > (other as Rank).value;
}

const lowLimit = Rank(3);

bool isLow(Ranked rank) => switch (rank) {
      < lowLimit => true,
      _ => false,
    };

void useImplicitly() {
  final Task task = TaskImpl();
  runIt(task);
  runIt(PlainCallable());
  isLow(const Rank(1));
}
