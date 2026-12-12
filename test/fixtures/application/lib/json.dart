import 'helpers.dart';

class Payload {
  Payload({required this.name});

  final String name;

  // Called by `jsonEncode` through dynamic dispatch, never by name.
  Map<String, Object?> toJson() => {'name': encodeName(name)};
}
