// dallow targets analyzer's unified element model (analyzer >= 14): the legacy
// `Element`/`Element2` split has collapsed back into a single `Element` model
// with a parallel `Fragment` tree. Source locations and `isSynthetic` now live
// on fragments; declaration nodes expose `declaredFragment` rather than
// `declaredElement`.

import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/file_system/file_system.dart' show ResourceProvider;
import 'package:analyzer/file_system/overlay_file_system.dart';
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:path/path.dart' as p;
import 'package:pubspec_parse/pubspec_parse.dart';
import 'package:yaml/yaml.dart';

/// Thrown when no Dart SDK can be located to back the analyzer. dallow
/// resolves the package against a real SDK, so one must be discoverable.
class SdkNotFoundException implements Exception {
  const SdkNotFoundException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A hole in the symbol graph: a source file the analyzer could not resolve,
/// or a directive inside one whose URI it could not find. Every symbol that
/// is reachable only through that hole looks unreachable, so a graph with
/// problems reports confidently-wrong dead code unless the caller opts in.
class ResolutionProblem {
  const ResolutionProblem({
    required this.relativePath,
    required this.message,
    this.line,
  });

  /// Path relative to the analysed package root.
  final String relativePath;

  /// The line of the offending directive, or null when the whole file failed.
  final int? line;

  final String message;

  @override
  String toString() => line == null
      ? '$relativePath: $message'
      : '$relativePath:$line: $message';
}

/// Locates a Dart SDK root, or null if none can be found. Resolution order:
/// the `DART_SDK` environment variable, the running VM's own SDK (when dallow
/// is invoked via `dart`), then the first `dart` on `PATH` — covering both a
/// stand-alone SDK and a Flutter-bundled one. This lets a compiled binary,
/// which has no SDK of its own, resolve against whatever Dart is installed.
String? resolveSdkPath() {
  bool isSdkRoot(String dir) =>
      File(p.join(dir, 'version')).existsSync() &&
      Directory(p.join(dir, 'lib', '_internal')).existsSync();

  final env = Platform.environment['DART_SDK'];
  if (env != null && env.isNotEmpty && isSdkRoot(env)) return env;

  final vmSdk = p.dirname(p.dirname(Platform.resolvedExecutable));
  if (isSdkRoot(vmSdk)) return vmSdk;

  final dartOnPath = _which('dart');
  if (dartOnPath != null) {
    final binDir = p.dirname(_realpath(dartOnPath));
    final candidates = [
      p.dirname(binDir), // stand-alone SDK: <sdk>/bin/dart
      p.join(binDir, 'cache', 'dart-sdk'), // Flutter: <flutter>/bin/cache/...
    ];
    for (final candidate in candidates) {
      if (isSdkRoot(candidate)) return candidate;
    }
  }
  return null;
}

String? _which(String executable) {
  final command = Platform.isWindows ? 'where' : 'which';
  try {
    final result = Process.runSync(command, [executable]);
    if (result.exitCode != 0) return null;
    final output = (result.stdout as String).trim();
    if (output.isEmpty) return null;
    return output.split(RegExp(r'[\r\n]')).first.trim();
  } on ProcessException {
    return null;
  }
}

String _realpath(String path) {
  try {
    return File(path).resolveSymbolicLinksSync();
  } on FileSystemException {
    return path;
  }
}

/// A declared symbol in the analysed package — either a top-level declaration
/// or, when [isMember] is true, a class/mixin/enum/extension member.
class CodeNode {
  CodeNode({
    required this.element,
    required this.name,
    required this.absolutePath,
    required this.relativePath,
    required this.line,
    required this.isPrivate,
    required this.isUnderLibSrc,
    required this.isConsumerFile,
    required this.isPublicApi,
    this.isGenerated = false,
    this.isEntryPoint = false,
    this.isMember = false,
    this.owner,
    this.enclosingName,
  });

  final Element element;
  final String name;
  final String absolutePath;
  final String relativePath;
  final int line;
  final bool isPrivate;

  /// Declared under `lib/src/`, i.e. package-internal by convention.
  final bool isUnderLibSrc;

  /// Declared outside `lib/` (bin, test, example, tool, web, …) — a place
  /// that consumes the library rather than defining its public surface.
  final bool isConsumerFile;

  /// A public symbol declared directly under `lib/`, forming the package's
  /// exported API surface. Always false for members (a member's API status is
  /// derived from its [owner]).
  final bool isPublicApi;

  /// Declared in a generated file (`*.g.dart`, `*.freezed.dart` or
  /// `*.mocks.dart`), whose code nobody edits: it is part of the graph, but a
  /// finding about it could only be fixed by changing the generator's input.
  final bool isGenerated;

  /// Something the runtime or a library calls by name, so it is a root of an
  /// application: a top-level `main`, an element annotated
  /// `@pragma('vm:entry-point')` or a `toJson` method (reached by
  /// `jsonEncode`). Always false outside an application.
  final bool isEntryPoint;

  /// True when this node is a class member (method, getter, setter or field)
  /// rather than a top-level declaration.
  final bool isMember;

  /// The top-level node enclosing this member, or null for a top-level node.
  final CodeNode? owner;

  /// The simple name of the enclosing type, for member findings (e.g. `Foo`
  /// in `Foo.bar`).
  final String? enclosingName;

  final Set<CodeNode> references = {};
}

/// A function-like body whose cyclomatic complexity can be measured without
/// re-parsing source files outside [CodeGraph.build].
class FunctionComplexity {
  const FunctionComplexity({
    required this.symbol,
    required this.relativePath,
    required this.line,
    required this.complexity,
  });

  final String symbol;
  final String relativePath;
  final int line;
  final int complexity;
}

/// The resolved symbol graph for a single package, plus the file-level import
/// graph used for circular-dependency detection.
class CodeGraph {
  CodeGraph._(this.rootPath, {required this.applicationLib});

  final String rootPath;

  /// True when the package is an application: its `lib/` is internal, no
  /// symbol there is public API and nothing is a root because it is exported.
  final bool applicationLib;

  final Map<Element, CodeNode> _nodes = {};

  /// Class/mixin/enum/extension members, keyed by their declaring element.
  final Map<Element, CodeNode> _memberNodes = {};

  /// File-level import edges, keyed by absolute path, restricted to files
  /// inside the analysed package.
  final Map<String, Set<String>> imports = {};

  final Set<CodeNode> _exportedApi = {};
  final List<FunctionComplexity> _functions = [];
  final List<ResolutionProblem> _resolutionProblems = [];

  /// Files and directives the analyzer could not resolve while building this
  /// graph. Non-empty means reachability results are untrustworthy.
  List<ResolutionProblem> get resolutionProblems =>
      List.unmodifiable(_resolutionProblems);

  Iterable<CodeNode> get nodes => _nodes.values;

  /// All registered class members (methods, getters, setters, fields).
  Iterable<CodeNode> get memberNodes => _memberNodes.values;

  /// Function, method, constructor, and closure complexity measurements.
  Iterable<FunctionComplexity> get functions => _functions;

  /// Nodes that form the package's public API surface, including symbols
  /// surfaced from `lib/src/` through a re-`export` from a public library.
  /// These are reachability roots: exporting a symbol is using it.
  Set<CodeNode> get exportedApi => _exportedApi;

  /// Resolves every `.dart` file reachable from [rootPath] and builds the
  /// symbol and import graphs.
  ///
  /// [sdkPath] overrides Dart SDK discovery; when omitted the SDK is located
  /// via [resolveSdkPath]. Throws [SdkNotFoundException] when none is found.
  static Future<CodeGraph> build(
    String rootPath, {
    String? sdkPath,
    bool applicationLib = false,
  }) async {
    final sdk = sdkPath ?? resolveSdkPath();
    if (sdk == null) {
      throw const SdkNotFoundException(
        'Could not locate a Dart SDK. Install Dart and ensure `dart` is on '
        'PATH, or set the DART_SDK environment variable to the SDK root.',
      );
    }

    final graph = CodeGraph._(rootPath, applicationLib: applicationLib);
    final collection = AnalysisContextCollection(
      includedPaths: [rootPath],
      sdkPath: sdk,
      resourceProvider:
          applicationLib ? _resourcesWithGeneratedFiles(rootPath) : null,
    );

    final paths = <String>[];
    for (final context in collection.contexts) {
      paths.addAll(context.contextRoot.analyzedFiles());
    }
    final dartFiles = paths.where((f) => f.endsWith('.dart')).toSet().toList()
      ..sort();

    final resolvedUnits = <ResolvedUnitResult>[];
    for (final path in dartFiles) {
      final context = collection.contextFor(path);
      final result = await context.currentSession.getResolvedUnit(path);
      if (result is ResolvedUnitResult) {
        resolvedUnits.add(result);
        graph
          .._registerDeclarations(result)
          .._recordUnresolvedDirectives(result);
      } else {
        graph._resolutionProblems.add(
          ResolutionProblem(
            relativePath: p.relative(path, from: rootPath),
            message: 'the analyzer returned ${result.runtimeType} instead of '
                'a resolved unit',
          ),
        );
      }
    }

    for (final unit in resolvedUnits) {
      graph
        .._registerReferences(unit)
        .._registerExportedApi(unit);
      // An application reads its generated files for what they reference;
      // their imports and complexity are the generator's, not findings.
      if (applicationLib && _isGeneratedFile(unit.path)) continue;
      graph
        .._registerImports(unit)
        .._registerComplexity(unit);
    }
    for (final unit in resolvedUnits) {
      await graph._registerConditionalAlternates(
        unit,
        collection.contextFor(unit.path).currentSession,
      );
    }
    graph._registerDispatch();

    return graph;
  }

  /// Members that a caller the analysis does not see may call, so that nothing
  /// of the package has to reach them: the implementation, in some type of the
  /// package, of a member declared outside it (`build`, `dispose`, `toString`,
  /// `==`), and a member that a member of a generated file of `lib/` overrides
  /// (the generator wrote the override from it, as drift does for the columns
  /// of a table class). A generated file of a test, a mock, keeps nothing
  /// alive: it only overrides what the tests need.
  final Set<CodeNode> dispatchRoots = {};

  /// Links each member to what runs when it is called. An object of a type
  /// that is called through a supertype runs the implementation the type has
  /// for the member: one it declares or one it inherits from a superclass or a
  /// mixin. So each member a supertype declares reaches that implementation.
  void _registerDispatch() {
    final declared = <CodeNode, List<CodeNode>>{};
    for (final member in _memberNodes.values) {
      final owner = member.owner;
      if (owner != null) declared.putIfAbsent(owner, () => []).add(member);
    }
    final implementationsOf = <Element, Set<CodeNode>>{};
    for (final typeNode in _nodes.values) {
      final type = typeNode.element;
      if (type is! InterfaceElement) continue;
      final implementations = implementationsOf[type] = <CodeNode>{
        ...?declared[typeNode],
        ...[
          for (final inherited in type.inheritedConcreteMembers.values)
            memberNodeOf(inherited.baseElement),
        ].nonNulls,
      };
      for (final implementation in implementations) {
        _linkOverridden(typeNode, type, implementation);
      }
    }
    for (final type in implementationsOf.keys) {
      _linkSuperCalls(type as InterfaceElement, implementationsOf);
    }
  }

  /// Links the member of a mixin to the implementation its `super` call runs.
  /// A mixin applied to a class runs, for `super.name()`, the implementation of
  /// the class it is applied after: the mixin applied before it, or else the
  /// superclass. The call itself resolves to the member the mixin's `on` type
  /// declares, so nothing else connects the two. A mixin that does not call
  /// `super` keeps the implementation too, which errs toward keeping code.
  void _linkSuperCalls(
    InterfaceElement type,
    Map<Element, Set<CodeNode>> implementationsOf,
  ) {
    final applied = <Element>[
      if (type.supertype != null) type.supertype!.element,
      ...type.mixins.map((mixin) => mixin.element),
    ];
    for (var after = 1; after < applied.length; after++) {
      for (final later
          in implementationsOf[applied[after]] ?? const <CodeNode>{}) {
        if (!_isInstanceMember(later.element)) continue;
        for (var before = after - 1; before >= 0; before--) {
          final earlier = [
            for (final candidate
                in implementationsOf[applied[before]] ?? const <CodeNode>{})
              if (candidate.name == later.name &&
                  !identical(candidate, later) &&
                  _isInstanceMember(candidate.element))
                candidate,
          ];
          if (earlier.isEmpty) continue;
          later.references.addAll(earlier);
          break;
        }
      }
    }
  }

  /// Links the members that the supertypes of [type] declare under the name of
  /// [implementation] to it, or roots it when one of them is declared outside
  /// the package.
  void _linkOverridden(
    CodeNode typeNode,
    InterfaceElement type,
    CodeNode implementation,
  ) {
    final element = implementation.element;
    if (!_isInstanceMember(element)) return;
    for (final supertype in type.allSupertypes) {
      for (final overridden in _instanceMembers(
        supertype.element,
        implementation.name,
        element,
      )) {
        final target = memberNodeOf(overridden);
        if (target == null) {
          dispatchRoots.add(implementation);
        } else if (!identical(target, implementation)) {
          target.references.add(implementation);
          if (implementation.isGenerated &&
              !implementation.isConsumerFile &&
              identical(implementation.owner, typeNode)) {
            dispatchRoots.add(target);
          }
        }
      }
    }
  }

  /// The instance members named [name] that [type] declares directly and that
  /// a member of the kind of [reference] overrides or implements. A field
  /// stands for a getter, a setter or both, so a field matches all three and
  /// a getter or setter also matches a field. A supertype's explicit accessor
  /// has only a synthetic field behind it, which is no member.
  static List<Element> _instanceMembers(
    InterfaceElement type,
    String name,
    Element reference,
  ) {
    final found = switch (reference) {
      MethodElement() => [type.getMethod(name)],
      GetterElement() => [type.getGetter(name), type.getField(name)],
      SetterElement() => [type.getSetter(name), type.getField(name)],
      FieldElement() => [
          type.getField(name),
          type.getGetter(name),
          type.getSetter(name),
        ],
      _ => <Element?>[],
    };
    return [
      for (final member in found.nonNulls)
        if (!_isSyntheticProperty(member) && _isInstanceMember(member)) member,
    ];
  }

  /// Whether [element] is a method, accessor or field of an instance. A
  /// static member is never overridden: a subclass may declare an instance
  /// member of the same name.
  static bool _isInstanceMember(Element element) => switch (element) {
        ExecutableElement() => !element.isStatic,
        FieldElement() => !element.isStatic,
        _ => false,
      };

  /// Records every import or export in [result] of this package's own code
  /// that the analyzer could not resolve. Skipping such a directive silently
  /// drops the whole subtree behind it from the graph, which is what turns a
  /// missing `pub get` into a page of false dead-code findings.
  ///
  /// A hole is a relative URI, a `package:<this package>/` URI, or a package
  /// that `pubspec.yaml` declares but the analyzer could not find — the
  /// signature of a missing `pub get`, after which every class built on that
  /// package resolves to nothing. A package that is imported but *not*
  /// declared is the dependency check's `missing-dependency` finding, not a
  /// hole, and a `dart:` library that fails to resolve is an SDK problem.
  void _recordUnresolvedDirectives(ResolvedUnitResult result) {
    final relativePath = p.relative(result.path, from: rootPath);
    for (final directive in result.unit.directives) {
      final resolved = switch (directive) {
        ImportDirective() => directive.libraryImport?.importedLibrary,
        ExportDirective() => directive.libraryExport?.exportedLibrary,
        _ => null,
      };
      if (directive is! NamespaceDirective || resolved != null) continue;

      final uri = directive.uri.stringValue;
      if (uri == null) continue;
      final reason = _holeReason(uri);
      if (reason == null) continue;

      final keyword = directive is ImportDirective ? 'import' : 'export';
      _resolutionProblems.add(
        ResolutionProblem(
          relativePath: relativePath,
          line: _lineOf(result, directive.offset),
          message: "$keyword '$uri' could not be resolved ($reason)",
        ),
      );
    }
  }

  /// Why an unresolved [uri] leaves a hole in the graph, or null when it does
  /// not (an undeclared or `dart:` URI).
  String? _holeReason(String uri) {
    final parsed = Uri.tryParse(uri);
    if (parsed == null) return null;
    if (!parsed.hasScheme) return 'a file of this package';
    if (parsed.scheme != 'package') return null;
    final package = parsed.pathSegments.firstOrNull;
    if (package == null) return null;
    if (package == _pubspec?.name) return 'a file of this package';
    if (_declaredDependencies.contains(package)) {
      return "'$package' is declared in pubspec.yaml; run `pub get`";
    }
    return null;
  }

  late final Pubspec? _pubspec = _readPubspec();

  late final Set<String> _declaredDependencies = {
    ...?_pubspec?.dependencies.keys,
    ...?_pubspec?.devDependencies.keys,
  };

  Pubspec? _readPubspec() {
    final file = File(p.join(rootPath, 'pubspec.yaml'));
    if (!file.existsSync()) return null;
    try {
      return Pubspec.parse(file.readAsStringSync());
    } on Object {
      return null;
    }
  }

  /// Makes the alternates of a conditional import or export reachable
  /// whenever the default branch is.
  ///
  /// `import 'stub.dart' if (dart.library.io) 'io.dart';` resolves to
  /// `stub.dart` for analysis, so nothing ever references the symbols in
  /// `io.dart` even though that is the file that runs on the VM. The
  /// alternates declare the same names by construction, so each top-level
  /// name exported by an alternate is linked from the default library's
  /// symbol of the same name; when the default is reachable, so is the
  /// alternate. Only the symbol graph is touched — the file-level import
  /// graph keeps the analyzer's view, so this cannot introduce cycles.
  Future<void> _registerConditionalAlternates(
    ResolvedUnitResult result,
    AnalysisSession session,
  ) async {
    for (final directive in result.unit.directives) {
      if (directive is! NamespaceDirective) continue;
      if (directive.configurations.isEmpty) continue;

      final defaultLibrary = switch (directive) {
        ImportDirective() => directive.libraryImport?.importedLibrary,
        ExportDirective() => directive.libraryExport?.exportedLibrary,
      };
      if (defaultLibrary == null) continue;
      final defaults = defaultLibrary.exportNamespace.definedNames2;

      for (final configuration in directive.configurations) {
        final alternate = await _libraryFor(configuration, result, session);
        if (alternate == null) continue;
        for (final entry in alternate.exportNamespace.definedNames2.entries) {
          final alternateNode = ownerOf(entry.value);
          final defaultNode = ownerOf(defaults[entry.key]);
          if (alternateNode == null || defaultNode == null) continue;
          defaultNode.references.add(alternateNode);
          _linkAlternateMembers(defaults[entry.key], entry.value);
        }
      }
    }
  }

  /// Links each member of an alternate type to the same-named member of the
  /// default type, so a platform implementation's methods and fields are
  /// reachable exactly when the default's are.
  void _linkAlternateMembers(Element? defaultType, Element alternateType) {
    if (defaultType is! InterfaceElement ||
        alternateType is! InterfaceElement) {
      return;
    }
    final members = <Element>[
      ...alternateType.methods,
      ...alternateType.fields,
      ...alternateType.getters,
      ...alternateType.setters,
    ];
    for (final member in members) {
      final name = member.name;
      if (name == null) continue;
      final counterpart = switch (member) {
        MethodElement() => defaultType.getMethod(name),
        FieldElement() => defaultType.getField(name),
        GetterElement() => defaultType.getGetter(name),
        SetterElement() => defaultType.getSetter(name),
        _ => null,
      };
      final defaultNode = memberNodeOf(counterpart);
      final alternateNode = memberNodeOf(member);
      if (defaultNode == null || alternateNode == null) continue;
      defaultNode.references.add(alternateNode);
    }
  }

  Future<LibraryElement?> _libraryFor(
    Configuration configuration,
    ResolvedUnitResult result,
    AnalysisSession session,
  ) async {
    final resolved = configuration.resolvedUri;
    if (resolved is DirectiveUriWithLibrary) return resolved.library;

    final text = configuration.uri.stringValue;
    if (text == null) return null;
    final uri = result.libraryElement.uri.resolve(text);
    final library = await session.getLibraryByUri(uri.toString());
    return library is LibraryElementResult ? library.element : null;
  }

  /// Records the public export surface of each public (`lib/`, non-`src`)
  /// library. Walking the resolved export namespace captures re-exports and
  /// `show`/`hide` combinators without re-implementing combinator logic.
  void _registerExportedApi(ResolvedUnitResult result) {
    // Nothing imports the library of an application, so what it exports is
    // not a root.
    if (applicationLib) return;
    final library = result.libraryElement;
    if (library.firstFragment.source.fullName != result.path) return;

    final relativePath = p.relative(result.path, from: rootPath);
    final isUnderLib = _isUnder(relativePath, 'lib');
    final isUnderLibSrc = _isUnder(relativePath, p.join('lib', 'src'));
    if (!isUnderLib || isUnderLibSrc) return;

    for (final element in library.exportNamespace.definedNames2.values) {
      final node = ownerOf(element);
      if (node != null) _exportedApi.add(node);
    }
  }

  void _registerDeclarations(ResolvedUnitResult result) {
    final relativePath = p.relative(result.path, from: rootPath);
    final isUnderLib = _isUnder(relativePath, 'lib');
    final isUnderLibSrc = _isUnder(relativePath, p.join('lib', 'src'));
    final isConsumerFile = !isUnderLib;

    for (final element in _topLevelElements(result.libraryElement)) {
      final fragment = element.firstFragment;
      final name = _declarationName(element);
      if (name == null || name.isEmpty) continue;
      if (_isSyntheticProperty(element)) continue;
      if (result.path != fragment.libraryFragment?.source.fullName) continue;

      // A nameless extension is private to its library by construction.
      final isPrivate = _isNamelessExtension(element) || name.startsWith('_');
      final node = CodeNode(
        element: element,
        name: name,
        absolutePath: result.path,
        relativePath: relativePath,
        line: _lineOf(result, _nameOffsetOf(result, fragment)),
        isPrivate: isPrivate,
        isUnderLibSrc: isUnderLibSrc,
        isConsumerFile: isConsumerFile,
        isPublicApi:
            !applicationLib && isUnderLib && !isUnderLibSrc && !isPrivate,
        isGenerated: _isGeneratedFile(relativePath),
        isEntryPoint: applicationLib && _isEntryPoint(element),
      );
      _nodes[element] = node;

      // Register the members of types so dead-code analysis can reach below the
      // top-level granularity (unused methods/fields). Functions, typedefs and
      // variables have no members.
      if (element is InstanceElement) {
        _registerMembers(
          node,
          element,
          result,
          relativePath: relativePath,
          isUnderLibSrc: isUnderLibSrc,
          isConsumerFile: isConsumerFile,
        );
      }
    }
  }

  /// Where the name of the declaration of [fragment] stands. A nameless
  /// extension has none, so its `extension` keyword stands for it: the offset
  /// of the fragment is the start of the doc comment and the annotations above.
  static int? _nameOffsetOf(ResolvedUnitResult result, Fragment fragment) {
    final nameOffset = fragment.nameOffset;
    if (nameOffset != null) return nameOffset;
    for (final declaration in result.unit.declarations) {
      if (declaration is ExtensionDeclaration &&
          identical(declaration.declaredFragment, fragment)) {
        return declaration.extensionKeyword.offset;
      }
    }
    return fragment.offset;
  }

  /// The name a top-level declaration is reported under. A nameless extension
  /// (`extension on Grant { ... }`) has none, so it is named by the type it
  /// extends: `<extension on Grant>`. Without a node, every reference inside
  /// its body would be dropped.
  static String? _declarationName(Element element) {
    if (element is ExtensionElement && _isNamelessExtension(element)) {
      return '<extension on ${element.extendedType.getDisplayString()}>';
    }
    return element.name;
  }

  static bool _isNamelessExtension(Element element) =>
      element is ExtensionElement && (element.name?.isEmpty ?? true);

  /// Registers the declared members (methods, explicit getters/setters and
  /// fields) of [type] as member nodes owned by [owner]. Synthetic members,
  /// constructors and enum constants are skipped: they are either implicit or
  /// reached through their type rather than as standalone dead candidates.
  void _registerMembers(
    CodeNode owner,
    InstanceElement type,
    ResolvedUnitResult result, {
    required String relativePath,
    required bool isUnderLibSrc,
    required bool isConsumerFile,
  }) {
    // The representation field of an `extension type` is implicit to the type
    // and always "used"; never report it as a standalone dead field.
    final representation =
        type is ExtensionTypeElement ? type.representation : null;
    final members = <Element>[
      ...type.methods,
      ...type.fields.where(
        (f) =>
            !_isSyntheticProperty(f) &&
            !f.isEnumConstant &&
            f != representation,
      ),
      ...type.getters.where((a) => !_isSyntheticProperty(a)),
      ...type.setters.where((a) => !_isSyntheticProperty(a)),
    ];

    for (final element in members) {
      final fragment = element.firstFragment;
      final name = element.name;
      if (name == null || name.isEmpty) continue;
      if (_isSyntheticProperty(element)) continue;
      if (result.path != fragment.libraryFragment?.source.fullName) continue;

      _memberNodes[element] = CodeNode(
        element: element,
        name: name,
        absolutePath: result.path,
        relativePath: relativePath,
        line: _lineOf(result, fragment.nameOffset),
        isPrivate: name.startsWith('_'),
        isUnderLibSrc: isUnderLibSrc,
        isConsumerFile: isConsumerFile,
        isPublicApi: false,
        isGenerated: _isGeneratedFile(relativePath),
        isEntryPoint: applicationLib && _isEntryPoint(element),
        isMember: true,
        owner: owner,
        enclosingName: owner.name,
      );
    }
  }

  void _registerReferences(ResolvedUnitResult result) {
    result.unit.accept(_ReferenceVisitor(this));
  }

  void _registerComplexity(ResolvedUnitResult result) {
    result.unit.accept(_ComplexityCollector(this, result));
  }

  void _registerImports(ResolvedUnitResult result) {
    final from = result.path;
    final library = result.libraryElement;
    final edges = imports.putIfAbsent(from, () => {});
    final targets = <LibraryElement>[
      ...library.fragments.expand((fragment) => fragment.importedLibraries),
      ...library.exportedLibraries,
    ];
    for (final target in targets) {
      final resolved = target.firstFragment.source.fullName;
      if (resolved != from && p.isWithin(rootPath, resolved)) {
        edges.add(resolved);
      }
    }
  }

  /// Maps a referenced [element] to its member node, or null when it is not a
  /// registered member. A synthetic property accessor (the implicit getter or
  /// setter of a field) is unwrapped to its backing field, so reading or
  /// writing a field resolves to the field's node.
  CodeNode? memberNodeOf(Element? element) {
    var current = element;
    if (current is PropertyAccessorElement && _isSyntheticProperty(current)) {
      current = current.variable;
    }
    if (current == null) return null;
    return _memberNodes[current];
  }

  /// Maps an arbitrary referenced [element] back to the top-level [CodeNode]
  /// that owns it, or null when it lives outside this package.
  CodeNode? ownerOf(Element? element) {
    var current = element;
    while (current != null) {
      if (current is PropertyAccessorElement && _isSyntheticProperty(current)) {
        current = current.variable;
        continue;
      }
      final node = _nodes[current];
      if (node != null) return node;
      final enclosing = current.enclosingElement;
      if (enclosing is LibraryElement || enclosing == null) break;
      current = enclosing;
    }
    return null;
  }

  /// Whether [element] is an implicitly-induced property: the synthetic getter
  /// or setter of a variable, or the synthetic backing variable of an explicit
  /// getter/setter. The unified model has no blanket `isSynthetic` flag, so the
  /// induced-vs-declared distinction is read from `isOriginDeclaration`.
  static bool _isSyntheticProperty(Element element) {
    if (element is PropertyAccessorElement) return !element.isOriginDeclaration;
    if (element is PropertyInducingElement) return !element.isOriginDeclaration;
    return false;
  }

  Iterable<Element> _topLevelElements(LibraryElement library) sync* {
    // The unified element model exposes top-level declarations directly on the
    // library, merged across its fragments. Synthetic accessors that back a
    // top-level variable are filtered out at registration via
    // `_isSyntheticProperty`, so getters and setters can be yielded wholesale
    // here.
    yield* library.topLevelFunctions;
    yield* library.classes;
    yield* library.enums;
    yield* library.mixins;
    yield* library.extensions;
    yield* library.extensionTypes;
    yield* library.typeAliases;
    yield* library.topLevelVariables;
    yield* library.getters;
    yield* library.setters;
  }

  int _lineOf(ResolvedUnitResult result, int? offset) {
    if (offset == null || offset < 0) return 0;
    return result.lineInfo.getLocation(offset).lineNumber;
  }

  /// A file system that shows the generated files `analysis_options.yaml`
  /// leaves out of the analysis (`exclude: ['**/*.g.dart']` is the usual line,
  /// since nobody may fix a lint in them) as analysed, by overlaying each
  /// options file with a copy that does not exclude them. They hold the other
  /// half of the code: the generated table that overrides the column getters
  /// of a drift table class, the `_$FromJson` a `fromJson` calls. Without
  /// them, whatever only generated code uses would look unused. Every other
  /// option, and every other exclusion, is kept.
  static ResourceProvider _resourcesWithGeneratedFiles(String rootPath) {
    final provider = OverlayResourceProvider(PhysicalResourceProvider.INSTANCE);
    for (final file in _optionsFilesAround(rootPath)) {
      final text = _withoutGeneratedExcludes(file.readAsStringSync());
      if (text != null) {
        provider.setOverlay(file.path, content: text, modificationStamp: 0);
      }
    }
    return provider;
  }

  /// The `analysis_options.yaml` files that can govern [rootPath]: those of
  /// the directories above it and of every directory below it.
  static Iterable<File> _optionsFilesAround(String rootPath) sync* {
    for (var dir = rootPath;; dir = p.dirname(dir)) {
      final file = File(p.join(dir, _optionsName));
      if (file.existsSync()) yield file;
      if (p.dirname(dir) == dir) break;
    }
    final pending = [Directory(rootPath)];
    while (pending.isNotEmpty) {
      for (final entity in pending.removeLast().listSync(followLinks: false)) {
        final name = p.basename(entity.path);
        if (entity is Directory) {
          if (!name.startsWith('.') && name != 'build') pending.add(entity);
        } else if (entity is File && name == _optionsName) {
          if (p.dirname(entity.path) != rootPath) yield entity;
        }
      }
    }
  }

  static const _optionsName = 'analysis_options.yaml';

  /// The text of an options file without the generated-file patterns of its
  /// `analyzer: exclude:` list, as JSON (which is YAML), or null when there is
  /// nothing to change.
  static String? _withoutGeneratedExcludes(String text) {
    try {
      final options = _plain(loadYaml(text));
      if (options is! Map<String, dynamic>) return null;
      final analyzer = options['analyzer'];
      if (analyzer is! Map<String, dynamic>) return null;
      final exclude = analyzer['exclude'];
      if (exclude is! List<dynamic>) return null;
      final kept = [
        for (final pattern in exclude)
          if (!(pattern is String && _isGeneratedFile(pattern))) pattern,
      ];
      if (kept.length == exclude.length) return null;
      analyzer['exclude'] = kept;
      return jsonEncode(options);
    } on YamlException {
      return null;
    }
  }

  /// [node] as plain maps and lists, which `jsonEncode` accepts.
  static Object? _plain(Object? node) => switch (node) {
        YamlMap() => {
            for (final e in node.entries) '${e.key}': _plain(e.value)
          },
        YamlList() => [for (final e in node) _plain(e)],
        _ => node,
      };

  static bool _isGeneratedFile(String relativePath) =>
      _generatedSuffixes.any(relativePath.endsWith);

  static const _generatedSuffixes = ['.g.dart', '.freezed.dart', '.mocks.dart'];

  /// Whether [element] is called by name from outside the code the analyzer
  /// sees: a top-level `main`, a `toJson` method, or an element annotated
  /// `@pragma('vm:entry-point')`.
  static bool _isEntryPoint(Element element) {
    if (element is TopLevelFunctionElement && element.name == 'main') {
      return true;
    }
    if (element is MethodElement && element.name == 'toJson') return true;
    return element.metadata.annotations.any(_isEntryPointPragma);
  }

  static bool _isEntryPointPragma(ElementAnnotation annotation) {
    final value = annotation.computeConstantValue();
    return value?.type?.element?.name == 'pragma' &&
        value?.getField('name')?.toStringValue() == 'vm:entry-point';
  }

  static bool _isUnder(String relativePath, String dir) {
    final normalized = p.normalize(relativePath);
    return normalized == dir || p.isWithin(dir, normalized);
  }
}

class _ReferenceVisitor extends RecursiveAstVisitor<void> {
  _ReferenceVisitor(this._graph);

  final CodeGraph _graph;
  CodeNode? _current;

  void _withOwner(Element? owner, void Function() body) {
    // Prefer the most specific (member) node so references made inside a member
    // body are attributed to that member, not just its enclosing type.
    final node = _graph.memberNodeOf(owner) ?? _graph.ownerOf(owner);
    final previous = _current;
    if (node != null) _current = node;
    body();
    _current = previous;
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    _withOwner(
      node.declaredFragment?.element,
      () => super.visitFunctionDeclaration(node),
    );
  }

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    _withOwner(node.declaredFragment?.element,
        () => super.visitClassDeclaration(node));
  }

  @override
  void visitEnumDeclaration(EnumDeclaration node) {
    _withOwner(
        node.declaredFragment?.element, () => super.visitEnumDeclaration(node));
  }

  @override
  void visitMixinDeclaration(MixinDeclaration node) {
    _withOwner(node.declaredFragment?.element,
        () => super.visitMixinDeclaration(node));
  }

  @override
  void visitExtensionDeclaration(ExtensionDeclaration node) {
    _withOwner(
      node.declaredFragment?.element,
      () => super.visitExtensionDeclaration(node),
    );
  }

  @override
  void visitGenericTypeAlias(GenericTypeAlias node) {
    _withOwner(node.declaredFragment?.element,
        () => super.visitGenericTypeAlias(node));
  }

  @override
  void visitFunctionTypeAlias(FunctionTypeAlias node) {
    _withOwner(node.declaredFragment?.element,
        () => super.visitFunctionTypeAlias(node));
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    // Covers methods, operators and explicit getters/setters.
    _withOwner(node.declaredFragment?.element,
        () => super.visitMethodDeclaration(node));
  }

  @override
  void visitFieldDeclaration(FieldDeclaration node) {
    final variables = node.fields.variables;
    final first =
        variables.isEmpty ? null : variables.first.declaredFragment?.element;
    _withOwner(first, () {
      node.metadata.accept(this);
      node.fields.type?.accept(this);
    });
    for (final variable in variables) {
      _withOwner(
          variable.declaredFragment?.element, () => variable.accept(this));
    }
  }

  @override
  void visitFieldFormalParameter(FieldFormalParameter node) {
    // `MyClass(this.x)` initialises field `x`; treat it as a use so a field
    // only ever set through a constructor is not reported as dead.
    final element = node.declaredFragment?.element;
    if (element is FieldFormalParameterElement) _record(element.field);
    super.visitFieldFormalParameter(node);
  }

  @override
  void visitSuperFormalParameter(SuperFormalParameter node) {
    // `MyClass(super.x)` forwards to a superclass field formal; keep that
    // field alive too.
    final element = node.declaredFragment?.element;
    if (element is SuperFormalParameterElement) {
      final forwarded = element.superConstructorParameter;
      if (forwarded is FieldFormalParameterElement) _record(forwarded.field);
    }
    super.visitSuperFormalParameter(node);
  }

  @override
  void visitTopLevelVariableDeclaration(TopLevelVariableDeclaration node) {
    final variables = node.variables.variables;
    final first =
        variables.isEmpty ? null : variables.first.declaredFragment?.element;
    _withOwner(first, () {
      node.metadata.accept(this);
      node.variables.type?.accept(this);
    });
    for (final variable in variables) {
      _withOwner(
          variable.declaredFragment?.element, () => variable.accept(this));
    }
  }

  @override
  void visitComment(Comment node) {
    // A `[name]` in a doc comment resolves to its declaration, so that dartdoc
    // can link it, but it runs nothing: a declaration that only a comment
    // names is unused.
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    _record(node.element);
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitNamedType(NamedType node) {
    _record(node.element);
    super.visitNamedType(node);
  }

  // The expressions below name no identifier for the member they use: an
  // operator, an implicit `call` (a call of an object or its tear-off), the
  // operator of a relational pattern or a getter an object pattern reads. Only
  // the element the analyzer resolved connects them to the declaration.

  @override
  void visitBinaryExpression(BinaryExpression node) {
    _record(node.element);
    super.visitBinaryExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    // `++x` and `--x` read and write `x`; `!x` and `-x` have neither element.
    _record(node.element);
    _record(node.readElement);
    _record(node.writeElement);
    super.visitPrefixExpression(node);
  }

  @override
  void visitPostfixExpression(PostfixExpression node) {
    // `x++` and `x--` read and write `x`.
    _record(node.element);
    _record(node.readElement);
    _record(node.writeElement);
    super.visitPostfixExpression(node);
  }

  @override
  void visitIndexExpression(IndexExpression node) {
    _record(node.element);
    super.visitIndexExpression(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    // The operator of a compound assignment (`a += b` uses `+`), and the
    // accessors the left-hand side reads and writes.
    _record(node.element);
    _record(node.readElement);
    _record(node.writeElement);
    super.visitAssignmentExpression(node);
  }

  @override
  void visitFunctionExpressionInvocation(FunctionExpressionInvocation node) {
    // `object(arguments)` calls the `call` method of the object's type.
    _record(node.element);
    super.visitFunctionExpressionInvocation(node);
  }

  @override
  void visitPatternField(PatternField node) {
    // `Type(:final getter)` reads `getter` without naming it as an expression.
    _record(node.element);
    super.visitPatternField(node);
  }

  @override
  void visitImplicitCallReference(ImplicitCallReference node) {
    // An object passed where a function type is expected is torn off at its
    // `call` method (`run(object)`).
    _record(node.element);
    super.visitImplicitCallReference(node);
  }

  @override
  void visitRelationalPattern(RelationalPattern node) {
    // `case < limit` calls the operator `<` of the matched value's type.
    _record(node.element);
    super.visitRelationalPattern(node);
  }

  void _record(Element? element) {
    // A member reached through `Generic<int>` is a substituted copy of the
    // declared member; the graph registers the declaration.
    final referenced = element?.baseElement;
    if (referenced == null) return;
    final from = _current;
    if (from == null) return;

    final memberTarget = _graph.memberNodeOf(referenced);
    final topLevelTarget = _graph.ownerOf(referenced);

    // The enclosing scope reaches both the referenced member (if the reference
    // resolves to one) and its top-level owner, so member-level and top-level
    // reachability stay independently correct.
    _addEdge(from, memberTarget);
    _addEdge(from, topLevelTarget);

    // Preserve the pre-member-analysis invariant: a reference made inside a
    // member body also counts as a *top-level* use by the enclosing type —
    // exactly as it did when the type was the only recorded scope. This keeps
    // top-level reachability a true superset of the old behaviour (byte-for-
    // byte), independent of whether the member itself is reachable, so a
    // member-level false positive can never demote a top-level symbol. Only the
    // top-level owner edge is replayed (not the member edge): leaking the
    // member target through the owner would mask genuinely-dead members
    // referenced only from other dead members.
    if (from.isMember) _addEdge(from.owner, topLevelTarget);
  }

  void _addEdge(CodeNode? from, CodeNode? target) {
    if (from == null || target == null || identical(from, target)) return;
    from.references.add(target);
  }
}

class _ComplexityCollector extends RecursiveAstVisitor<void> {
  _ComplexityCollector(this._graph, this._result);

  final CodeGraph _graph;
  final ResolvedUnitResult _result;

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    _record(node.name.lexeme, node.functionExpression.body);
    node.functionExpression.body.accept(this);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final owner = _enclosingTypeName(node);
    final name =
        owner == null ? node.name.lexeme : '$owner.${node.name.lexeme}';
    _record(name, node.body);
    node.body.accept(this);
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    final owner = _enclosingTypeName(node) ?? '<constructor>';
    final suffix = node.name == null ? '' : '.${node.name!.lexeme}';
    _record('$owner$suffix', node.body);
    node.body.accept(this);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    if (node.parent is FunctionDeclaration) return;
    final line = _result.lineInfo.getLocation(node.offset).lineNumber;
    _record('${_enclosingCallableName(node) ?? '<closure>'}.<closure>:$line',
        node.body);
    node.body.accept(this);
  }

  void _record(String symbol, FunctionBody body) {
    _graph._functions.add(
      FunctionComplexity(
        symbol: symbol,
        relativePath: p.relative(_result.path, from: _graph.rootPath),
        line: _result.lineInfo.getLocation(body.parent!.offset).lineNumber,
        complexity: _ComplexityCounter.count(body),
      ),
    );
  }

  String? _enclosingTypeName(AstNode node) {
    var current = node.parent;
    while (current != null) {
      // `ClassDeclaration`/`EnumDeclaration` moved their name token onto a
      // `namePart` in the unified AST; mixins and extensions keep `name`.
      if (current is ClassDeclaration) return current.namePart.typeName.lexeme;
      if (current is MixinDeclaration) return current.name.lexeme;
      if (current is EnumDeclaration) return current.namePart.typeName.lexeme;
      if (current is ExtensionDeclaration) {
        return current.name?.lexeme ?? '<extension>';
      }
      current = current.parent;
    }
    return null;
  }

  String? _enclosingCallableName(AstNode node) {
    var current = node.parent;
    while (current != null) {
      if (current is FunctionDeclaration) return current.name.lexeme;
      if (current is MethodDeclaration) {
        final owner = _enclosingTypeName(current);
        return owner == null
            ? current.name.lexeme
            : '$owner.${current.name.lexeme}';
      }
      if (current is ConstructorDeclaration) {
        final owner = _enclosingTypeName(current);
        if (owner == null) return null;
        final suffix = current.name == null ? '' : '.${current.name!.lexeme}';
        return '$owner$suffix';
      }
      if (current is VariableDeclaration) return current.name.lexeme;
      current = current.parent;
    }
    return null;
  }
}

class _ComplexityCounter extends RecursiveAstVisitor<void> {
  _ComplexityCounter();

  int complexity = 1;

  static int count(FunctionBody body) {
    final counter = _ComplexityCounter();
    body.accept(counter);
    return counter.complexity;
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {}

  @override
  void visitFunctionExpression(FunctionExpression node) {}

  @override
  void visitIfStatement(IfStatement node) {
    complexity++;
    super.visitIfStatement(node);
  }

  @override
  void visitForStatement(ForStatement node) {
    complexity++;
    super.visitForStatement(node);
  }

  @override
  void visitForElement(ForElement node) {
    complexity++;
    super.visitForElement(node);
  }

  @override
  void visitWhileStatement(WhileStatement node) {
    complexity++;
    super.visitWhileStatement(node);
  }

  @override
  void visitDoStatement(DoStatement node) {
    complexity++;
    super.visitDoStatement(node);
  }

  @override
  void visitSwitchCase(SwitchCase node) {
    complexity++;
    super.visitSwitchCase(node);
  }

  @override
  void visitSwitchPatternCase(SwitchPatternCase node) {
    complexity++;
    super.visitSwitchPatternCase(node);
  }

  @override
  void visitSwitchExpressionCase(SwitchExpressionCase node) {
    complexity++;
    super.visitSwitchExpressionCase(node);
  }

  @override
  void visitCatchClause(CatchClause node) {
    complexity++;
    super.visitCatchClause(node);
  }

  @override
  void visitConditionalExpression(ConditionalExpression node) {
    complexity++;
    super.visitConditionalExpression(node);
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    final type = node.operator.type;
    if (type == TokenType.AMPERSAND_AMPERSAND ||
        type == TokenType.BAR_BAR ||
        type == TokenType.QUESTION_QUESTION) {
      complexity++;
    }
    super.visitBinaryExpression(node);
  }
}
