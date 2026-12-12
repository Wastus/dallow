// Each operator below is used through exactly one kind of expression and is
// never named by an identifier, so only the operator's resolved element
// connects the expression to the declaration.
class Slash {
  Slash operator /(Slash other) => this;
}

class Tilde {
  Tilde operator ~() => this;
}

class Ticker {
  Ticker operator +(int step) => this;
}

class Remainder {
  Remainder operator %(Remainder other) => this;
}

class Indexed {
  int operator [](int index) => index;
  void operator []=(int index, int value) {}
}

class UnusedOperators {
  // Never used by any expression: reported.
  UnusedOperators operator *(UnusedOperators other) => this;
}

class Callback {
  // Invoked implicitly: `callback(3)`.
  void call(int argument) {}

  void neverCalled() {}
}

class Boxed {
  // Read only by the object pattern in `usesOperators`.
  int get value => 1;

  int get other => 2;

  // Never read: reported.
  int get unread => 3;
}

void usesOperators() {
  final slash = Slash() / Slash();
  final tilde = ~Tilde();
  var ticker = Ticker();
  ticker++;
  var remainder = Remainder();
  remainder %= remainder;
  final indexed = Indexed();
  indexed[1] = indexed[0];
  final callback = Callback();
  callback(3);
  final boxed = Boxed();
  if (boxed case Boxed(:final value, other: final other)) {
    value + other;
  }
  UnusedOperators();
  [slash, tilde, ticker, remainder];
}

class Generic<T> {
  T? stored;

  void usedGeneric() {}

  Generic<T> operator +(Generic<T> other) => this;

  void unusedGeneric() {}
}

void usesGeneric() {
  final generic = Generic<int>();
  generic.usedGeneric();
  generic.stored;
  generic + generic;
}
