// A call reaches every member of the package that overrides or implements the
// member it calls. A member nothing calls, and what only it reaches, is unused.

// An interface member that is called, and one that nothing calls.
abstract class RoundRepository {
  Future<void> save(int id);

  Future<void> deleteById(int id);
}

class DriftRoundRepository implements RoundRepository {
  @override
  Future<void> save(int id) async {}

  @override
  Future<void> deleteById(int id) async {}
}

// An implementation inherited from a superclass, from a mixin, declared by an
// enum, and reached through the bound of a type parameter.
abstract class Iface {
  void run();
}

class InheritedBase {
  void run() {}
}

class InheritsImpl extends InheritedBase implements Iface {}

mixin RunMixin {
  void run() {}
}

class MixedRunner extends Object with RunMixin implements Iface {}

enum Runner implements Iface {
  only;

  @override
  void run() {}
}

abstract class Bound {
  void boundCall();

  void boundUnused();
}

class BoundImpl implements Bound {
  @override
  void boundCall() {}

  @override
  void boundUnused() {}
}

void callThroughBound<T extends Bound>(T value) => value.boundCall();

// A generic interface, and a getter implemented by a field.
abstract class Store<T> {
  void put(T value);

  void drop(T value);
}

class IntStore implements Store<int> {
  @override
  void put(int value) {}

  @override
  void drop(int value) {}
}

abstract class Named {
  String get label;

  set mark(String value);

  String get unusedLabel;
}

class NamedImpl implements Named {
  @override
  String label = '';

  @override
  String mark = '';

  @override
  String get unusedLabel => '';
}

// An instance member of a subclass does not override a static one.
class StaticBase {
  static void shadowed() {}
}

class StaticSub extends StaticBase {
  void shadowed() {}
}

// A `super` call in a mixin runs the implementation of whatever the mixin is
// applied after: the mixin applied before it, or the superclass.
abstract class Greeter {
  void greet();
}

class BaseGreeter implements Greeter {
  @override
  void greet() {}
}

mixin Polite {
  void greet() {}
}

mixin Loud on Greeter {
  @override
  void greet() {
    super.greet();
  }
}

class Fancy extends BaseGreeter with Polite, Loud {}

// What the VM and the SDK call, which the analysis does not see.
class Outside {
  @override
  String toString() => 'outside';

  @override
  bool operator ==(Object other) => identical(this, other);

  @override
  int get hashCode => 0;
}

mixin Describing on Object {
  @override
  String toString() => 'described';

  void describeUnused() {}
}

mixin Plain {
  @override
  String toString() => 'plain';
}

class UsesDescribing with Describing {}

class UsesPlain with Plain {}

// A fake of a test overrides an interface member, which keeps nothing alive.
abstract class Fakeable {
  void onlyTheFakeOverrides();
}

class RealFakeable implements Fakeable {
  @override
  void onlyTheFakeOverrides() {}
}

// A mock that a generator wrote into a test overrides an interface member the
// same way, and keeps nothing of lib/ alive either.
abstract class Mockable {
  void onlyTheMockOverrides();
}

class RealMockable implements Mockable {
  @override
  void onlyTheMockOverrides() {}
}

void useDispatch() {
  final RoundRepository repository = DriftRoundRepository();
  repository.save(1);
  final Iface inherited = InheritsImpl();
  inherited.run();
  MixedRunner();
  Runner.only;
  callThroughBound(BoundImpl());
  final Store<int> store = IntStore();
  store.put(1);
  final Named named = NamedImpl();
  named.label;
  named.mark = 'x';
  StaticBase.shadowed();
  StaticSub();
  Outside();
  UsesDescribing();
  UsesPlain();
  RealFakeable();
  RealMockable();
  final Greeter greeter = Fancy();
  greeter.greet();
}
