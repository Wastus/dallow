// What a nameless extension calls is used when the extension is: it has no
// name to be referenced by, so the application's own code never names it.

int helperOfNameless() => 1;

class Grant {
  Grant copyWith({int? id}) => Grant();

  Grant viaThis() => Grant();

  Grant viaOther() => Grant();

  // Called by nothing, nameless extension or not.
  void neverCalled() {}
}

extension on Grant {
  Grant revoke() => copyWith(id: 1);

  Grant revokeThis() => this.viaThis();

  Grant revokeOther(Grant other) => other.viaOther();

  int helper() => helperOfNameless();

  // The extension is used, this member is not.
  void unusedInNameless() {}
}

/// A nameless extension nothing can reach, with a doc comment and an
/// annotation above it: reported as a whole, on its keyword.
@Deprecated('nothing uses it')
extension on List<Grant> {
  void unusedExtensionMember() {}
}

void useNamelessExtension() {
  final grant = Grant();
  grant.revoke();
  grant.revokeThis();
  grant.revokeOther(grant);
  grant.helper();
}
