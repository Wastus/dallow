// The VM calls these by name, so the annotation makes them roots.
@pragma('vm:entry-point')
void nativeCallback() {}

@pragma('vm:entry-point')
class NativeEntry {
  void unusedMemberOfEntry() {}
}

void keepEntry() {}
