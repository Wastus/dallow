import '../lib/dispatch.dart';

// A fake overrides an interface member of lib/, which does not call it.
class FakeFakeable implements Fakeable {
  @override
  void onlyTheFakeOverrides() {}
}

void main() {
  FakeFakeable();
}
