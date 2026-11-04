class Alpha {
  Alpha(this.value);

  /// The value.
  final int value;

  /// One more than the value.
  int get next => value + 1;

  /// Two more than the value.
  int get afterNext => value + 2;
}

class Beta {
  Beta(this.count);

  /// The count.
  final int count;

  /// One more than the count.
  int get next => count + 1;

  /// Two more than the count.
  int get afterNext => count + 2;
}
