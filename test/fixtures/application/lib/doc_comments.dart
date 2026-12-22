// A `[name]` in a doc comment resolves to its declaration so that dartdoc can
// link it, but it runs nothing: a declaration that only a comment names is
// unused.

class Milestone {
  /// Refuses a text wider than [maxDigits] digits.
  int parse(String text) => text.length;

  /// Read by no code, named only by the comment of [parse].
  static const int maxDigits = 4;

  // Control: no comment names this either.
  static const int namedByNoComment = 5;
}

/// The stream twin of [getForTrainer].
Stream<int> watchForTrainer() => Stream.value(1);

/// Called by no code, named only by the comment of [watchForTrainer].
int getForTrainer() => 1;

// Control: no comment names this either.
int getForNobody() => 1;

void useDocComments() {
  Milestone().parse('x');
  watchForTrainer();
}
