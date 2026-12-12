// A generator overrides an explicit getter of its input class with a field and
// callers only ever read the field of the generated class, as drift does for
// the columns of a table.
class ColumnsDefinition {
  String get title => 'declared';

  set label(String value) {}

  String get unrelated => 'declared';
}

class ColumnsGenerated extends ColumnsDefinition {
  @override
  late final String title = 'generated';

  @override
  late String label = 'generated';
}

void readsColumns() {
  final columns = ColumnsGenerated();
  columns.title;
  columns.label = 'x';
}
