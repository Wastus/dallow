// A generator overrides an explicit getter of its input class with a field and
// callers only ever read the field of the generated class, as drift does for
// the columns of a table.
class ColumnsDefinition {
  String get title => 'declared';

  set label(String value) {}

  String get unrelated => 'declared';
}
