import 'columns.dart';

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
