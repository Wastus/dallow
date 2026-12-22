import 'annotated.dart';
import 'columns.g.dart';
import 'dead.dart';
import 'dispatch.dart';
import 'doc_comments.dart';
import 'entry.dart';
import 'implicit_use.dart';
import 'inherit.dart';
import 'json.dart';
import 'model.g.dart';
import 'nameless_extension.dart';
import 'operators.dart';
import 'used.dart';

// A top-level `main` under lib/ is an entrypoint of the application.
void main() {
  usedFromMain();
  UsedClass().usedMember();
  describeGenerated();
  final Shape shape = Circle();
  shape.name;
  Payload(name: 'x');
  usesOperators();
  usesGeneric();
  usesIncrements();
  readsColumns();
  keepEntry();
  useNamelessExtension();
  useAnnotated();
  useDocComments();
  useDispatch();
  useImplicitly();
}
