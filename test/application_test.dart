import 'dart:convert';
import 'dart:io';

import 'package:dallow/dallow.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  final fixture = p.absolute('test', 'fixtures', 'application');
  final repo = p.absolute('test', 'fixtures', 'application_repo');

  Set<String?> symbolsOf(Iterable<Finding> findings) =>
      findings.map((f) => f.symbol).toSet();

  group('without --application', () {
    late List<Finding> findings;

    setUpAll(() async {
      findings = await analyze(fixture, checks: {Check.deadCode});
    });

    test('reports nothing that is public', () {
      final symbols = symbolsOf(findings);
      expect(symbols, isNot(contains('unusedPublicFunction')));
      expect(symbols, isNot(contains('UnusedPublicClass')));
      expect(symbols, isNot(contains('UsedClass.unusedMember')));
      expect(symbols, isNot(contains('exportedButUnused')));
    });

    test('still reports a private member that nothing uses', () {
      expect(symbolsOf(findings), contains('UsedClass._unusedPrivateMember'));
    });
  });

  group('with --application', () {
    late List<Finding> findings;
    late Set<String?> symbols;

    setUpAll(() async {
      findings = await analyze(
        fixture,
        checks: {Check.deadCode},
        applications: {'application_fixture'},
      );
      symbols = symbolsOf(findings);
    });

    test('reports an unused public top-level function and class', () {
      expect(symbols, contains('unusedPublicFunction'));
      expect(symbols, contains('UnusedPublicClass'));
      final function = findings.firstWhere(
        (f) => f.symbol == 'unusedPublicFunction',
      );
      expect(function.file, 'lib/dead.dart');
      expect(function.message, contains('function'));
    });

    test('reports an unused public member of a reachable class', () {
      expect(symbols, contains('UsedClass.unusedMember'));
      expect(symbols, contains('UsedClass._unusedPrivateMember'));
      expect(symbols, isNot(contains('UsedClass.usedMember')));
    });

    test('reports what only dead code uses, and the dead code itself', () {
      expect(symbols, contains('deadCaller'));
      expect(symbols, contains('usedOnlyByDeadFunction'));
    });

    test('does not treat an export as a root', () {
      expect(symbols, contains('exportedButUnused'));
    });

    test('keeps what the top-level main of lib/ reaches', () {
      expect(symbols, isNot(contains('main')));
      expect(symbols, isNot(contains('usedFromMain')));
      expect(symbols, isNot(contains('UsedClass')));
    });

    test('keeps what a consumer file such as a test uses', () {
      expect(symbols, isNot(contains('usedOnlyByTest')));
    });

    test('keeps a vm:entry-point element, and only the annotated one', () {
      expect(symbols, isNot(contains('nativeCallback')));
      expect(symbols, isNot(contains('NativeEntry')));
      expect(symbols, contains('NativeEntry.unusedMemberOfEntry'));
    });

    test('keeps toJson and what it uses', () {
      expect(symbols, isNot(contains('Payload.toJson')));
      expect(symbols, isNot(contains('encodeName')));
    });

    test('reports a member of a hierarchy that nothing calls', () {
      // `area` is overridden, and nothing calls it through `Shape` or `Circle`.
      expect(symbols, contains('Shape.area'));
      expect(symbols, contains('Circle.area'));
    });

    test('keeps the override of a member that is called', () {
      // `shape.name` calls `Shape.name`, which runs `Circle.name`.
      expect(symbols, isNot(contains('Shape.name')));
      expect(symbols, isNot(contains('Circle.name')));
    });

    test('reports an interface member nothing calls with its implementation',
        () {
      expect(symbols, contains('RoundRepository.deleteById'));
      expect(symbols, contains('DriftRoundRepository.deleteById'));
      expect(symbols, isNot(contains('RoundRepository.save')));
      expect(symbols, isNot(contains('DriftRoundRepository.save')));
    });

    test('lets a call reach every implementation of the member it calls', () {
      for (final name in [
        'InheritedBase.run', // inherited from a superclass
        'RunMixin.run', // inherited from a mixin
        'Runner.run', // declared by an enum
        'BoundImpl.boundCall', // called through the bound of a type parameter
        'IntStore.put', // implements a generic interface
        'NamedImpl.label', // a field that implements a getter
        'NamedImpl.mark', // and one that implements a setter
        'Named.mark',
        'Polite.greet', // run by the super call of the mixin applied after it
        'Loud.greet',
        'BaseGreeter.greet',
        'Greeter.greet',
        'Iface.run',
        'Bound.boundCall',
        'Store.put',
        'Named.label',
      ]) {
        expect(symbols, isNot(contains(name)), reason: '$name runs');
      }
    });

    test('reports what the same types declare and nothing calls', () {
      for (final name in [
        'Bound.boundUnused',
        'BoundImpl.boundUnused',
        'Store.drop',
        'IntStore.drop',
        'Named.unusedLabel',
        'NamedImpl.unusedLabel',
      ]) {
        expect(symbols, contains(name), reason: '$name is called by nothing');
      }
    });

    test('keeps an implementation of a member declared outside the package',
        () {
      for (final name in [
        'Outside.toString',
        'Outside.==',
        'Outside.hashCode',
        'Describing.toString',
        'Plain.toString',
      ]) {
        expect(symbols, isNot(contains(name)), reason: '$name is called');
      }
      expect(symbols, contains('Describing.describeUnused'));
    });

    test('does not let a static member be overridden', () {
      expect(symbols, isNot(contains('StaticBase.shadowed')));
      expect(symbols, contains('StaticSub.shadowed'));
    });

    test('keeps nothing of lib alive because a test overrides it', () {
      expect(symbols, contains('Fakeable.onlyTheFakeOverrides'));
      expect(symbols, contains('RealFakeable.onlyTheFakeOverrides'));
    });

    test('keeps nothing of lib alive because a generated mock overrides it',
        () {
      expect(symbols, contains('Mockable.onlyTheMockOverrides'));
      expect(symbols, contains('RealMockable.onlyTheMockOverrides'));
    });

    test('never reports a declaration of a generated file', () {
      final generated = findings.where(
        (f) =>
            f.file!.endsWith('.g.dart') ||
            f.file!.endsWith('.freezed.dart') ||
            f.file!.endsWith('.mocks.dart'),
      );
      expect(generated, isEmpty);
      for (final name in [
        'unusedInGenerated',
        'UnusedGeneratedClass',
        'UnusedGeneratedClass.unusedGeneratedMember',
        'unusedInFreezed',
        'unusedInMocks',
      ]) {
        expect(symbols, isNot(contains(name)));
      }
    });

    test('reads the generated files an analysis_options.yaml excludes', () {
      // The fixture's options exclude them; reading them is what lets a
      // generated declaration keep alive what only it uses.
      expect(symbols, isNot(contains('helperOfGeneratedCode')));
      expect(symbols, isNot(contains('ColumnsDefinition.title')));
    });

    test('keeps every other exclusion of analysis_options.yaml', () {
      expect(symbols, isNot(contains('unusedInExcludedDirectory')));
    });

    test('lets a reachable generated declaration keep what it uses', () {
      expect(symbols, isNot(contains('describeGenerated')));
      expect(symbols, isNot(contains('helperOfGeneratedCode')));
    });

    test('counts an operator used only by an expression', () {
      // None of these is ever named by an identifier.
      for (final owner in [
        'Slash',
        'Tilde',
        'Ticker',
        'Remainder',
        'Indexed'
      ]) {
        expect(
          symbols.where((s) => s!.startsWith('$owner.')),
          isEmpty,
          reason: 'an operator of $owner is used by an expression',
        );
      }
      expect(symbols, contains('UnusedOperators.*'));
    });

    test('counts an implicit call() of an object', () {
      expect(symbols, isNot(contains('Callback.call')));
      expect(symbols, contains('Callback.neverCalled'));
    });

    test('counts a call() and an operator that only an expression runs', () {
      // `runIt(task)` tears off `call` of an object, and `< lowLimit` in a
      // pattern calls an operator: neither names the member.
      for (final name in [
        'Task.call',
        'TaskImpl.call',
        'PlainCallable.call',
        'Ranked.<',
        'Rank.<',
      ]) {
        expect(symbols, isNot(contains(name)), reason: '$name runs');
      }
      expect(symbols, contains('Task.neverRun'));
      expect(symbols, contains('TaskImpl.neverRun'));
      expect(symbols, contains('Ranked.>'));
      expect(symbols, contains('Rank.>'));
    });

    test('keeps a getter that a field of a subclass overrides', () {
      expect(symbols, isNot(contains('ColumnsDefinition.title')));
      expect(symbols, isNot(contains('ColumnsDefinition.label')));
      expect(symbols, contains('ColumnsDefinition.unrelated'));
    });

    test('counts a member used through a parameterized receiver', () {
      expect(symbols, isNot(contains('Generic.stored')));
      expect(symbols, isNot(contains('Generic.usedGeneric')));
      expect(symbols, isNot(contains('Generic.+')));
      expect(symbols, contains('Generic.unusedGeneric'));
    });

    test('counts a field or variable that only ++ and -- touch', () {
      expect(symbols, isNot(contains('Counters.postfixed')));
      expect(symbols, isNot(contains('Counters.prefixed')));
      expect(symbols, isNot(contains('Counters.total')));
      expect(symbols, isNot(contains('tally')));
      expect(symbols, isNot(contains('Slots.[]')));
      expect(symbols, isNot(contains('Slots.[]=')));
      expect(symbols, contains('Counters.untouched'));
    });

    test('counts a getter read only by an object pattern', () {
      expect(symbols, isNot(contains('Boxed.value')));
      expect(symbols, isNot(contains('Boxed.other')));
      expect(symbols, contains('Boxed.unread'));
    });

    test('counts no reference of a doc comment as a use', () {
      expect(symbols, contains('Milestone.maxDigits'));
      expect(symbols, contains('getForTrainer'));
      // Controls: nothing names these in a comment either.
      expect(symbols, contains('Milestone.namedByNoComment'));
      expect(symbols, contains('getForNobody'));
      // What the code of the documented declarations calls stays used.
      expect(symbols, isNot(contains('Milestone.parse')));
      expect(symbols, isNot(contains('watchForTrainer')));
    });

    test('counts what the annotation of a field or variable names', () {
      expect(symbols, isNot(contains('onlyAFieldAnnotationNamesIt')));
      expect(symbols, isNot(contains('onlyAVariableAnnotationNamesIt')));
      expect(symbols, contains('nothingNamesIt'));
    });

    test('counts what a nameless extension calls', () {
      // Nothing names `extension on Grant`, so its bodies are the only place
      // that reaches these: unqualified, through `this`, on another receiver
      // and as a top-level function.
      for (final name in [
        'Grant.copyWith',
        'Grant.viaThis',
        'Grant.viaOther',
        'helperOfNameless',
      ]) {
        expect(symbols, isNot(contains(name)), reason: '$name is called');
      }
      expect(symbols, contains('Grant.neverCalled'));
    });

    test('names the members of a nameless extension by the type it extends',
        () {
      expect(symbols, contains('<extension on Grant>.unusedInNameless'));
      expect(symbols, isNot(contains('<extension on Grant>')));
      for (final name in ['revoke', 'revokeThis', 'revokeOther', 'helper']) {
        expect(symbols, isNot(contains('<extension on Grant>.$name')));
      }
    });

    test('reports an unused nameless extension on its keyword line', () {
      final unused = findings.singleWhere(
        (f) => f.symbol == '<extension on List<Grant>>',
      );
      expect(unused.file, 'lib/nameless_extension.dart');
      final lines = File(p.join(fixture, unused.file)).readAsLinesSync();
      expect(
        unused.line,
        lines.indexWhere((l) => l.startsWith('extension on List<Grant>')) + 1,
      );
      expect(unused.message, contains('extension'));
      // The members of a dead type are not listed again.
      expect(
        symbols,
        isNot(contains('<extension on List<Grant>>.unusedExtensionMember')),
      );
    });
  });

  group('generated files of an application', () {
    // The checks of a hand-written file stay; those of a generated one do not
    // apply, since nobody may change the file to satisfy them.
    test('add no complexity finding', () async {
      final findings = await analyze(
        fixture,
        checks: {Check.complexity},
        maxComplexity: minComplexityThreshold,
        applications: {'application_fixture'},
      );
      final files = findings
          .where((f) => f.kind == CheckKind.highComplexity)
          .map((f) => f.file)
          .toSet();
      expect(files, contains('lib/operators.dart'));
      expect(files.where((f) => f!.endsWith('.g.dart')), isEmpty);
    });

    test('add no import cycle', () async {
      final findings = await analyze(
        fixture,
        checks: {Check.circularImports},
        applications: {'application_fixture'},
      );
      expect(
          findings.where((f) => f.kind == CheckKind.circularImport), isEmpty);
    });
  });

  group('--application in a monorepo', () {
    late Map<String, Set<String?>> byPackage;

    Future<Map<String, Set<String?>>> run(Set<String> applications) async {
      final findings = await analyzeWorkspace(
        repo,
        checks: {Check.deadCode},
        applications: applications,
      );
      return {
        for (final package in {for (final f in findings) f.package})
          package!: symbolsOf(findings.where((f) => f.package == package)),
      };
    }

    setUpAll(() async => byPackage = await run({'app_package'}));

    test('changes only the named package', () {
      expect(byPackage['app'], contains('unusedInApp'));
      expect(byPackage['shared'], isNot(contains('publicApiOfShared')));
      expect(byPackage['shared'], contains('unusedInternalOfShared'));
    });

    test('changes nothing without the option', () async {
      final plain = await run({});
      expect(plain['app'] ?? <String?>{}, isNot(contains('unusedInApp')));
      expect(plain['shared'], isNot(contains('publicApiOfShared')));
      expect(plain['shared'], contains('unusedInternalOfShared'));
    });

    test('both packages can be named', () async {
      final both = await run({'app_package', 'shared_package'});
      expect(both['app'], contains('unusedInApp'));
      expect(both['shared'], contains('publicApiOfShared'));
    });
  });

  group('unknown application names', () {
    test('are the names no analysed package has', () {
      expect(
        unknownApplications({'application_fixture', 'nope'}, [fixture]),
        ['nope'],
      );
      expect(unknownApplications({}, [fixture]), isEmpty);
    });

    test('are looked up among every package of a workspace', () {
      final roots = discoverWorkspace(repo).packageRoots;
      expect(
        unknownApplications({'app_package', 'shared_package'}, roots),
        isEmpty,
      );
      expect(unknownApplications({'other'}, roots), ['other']);
    });

    test('are read from the name of the pubspec', () {
      expect(readPackageName(fixture), 'application_fixture');
      expect(readPackageName(p.join(fixture, 'lib')), isNull);
    });
  });

  group('command line', () {
    Future<ProcessResult> dallow(List<String> args) => Process.run(
          Platform.resolvedExecutable,
          [p.absolute('bin', 'dallow.dart'), ...args],
        );

    test('exits 64 for a name that is no package', () async {
      final result = await dallow([
        'dead-code',
        fixture,
        '--application',
        'nope',
      ]);
      expect(result.exitCode, 64);
      expect(result.stderr, contains('nope'));
      expect(result.stderr, contains('application_fixture'));
    });

    test('exits 64 for a name that is no package of the workspace', () async {
      final result = await dallow([
        'dead-code',
        '-r',
        repo,
        '--application',
        'app_package',
        '--application',
        'nope',
      ]);
      expect(result.exitCode, 64);
      expect(result.stderr, contains('nope'));
    });

    test('takes the option once per package and reports with it', () async {
      final result = await dallow([
        'dead-code',
        '-r',
        repo,
        '--application',
        'app_package',
        '-f',
        'json',
        '--fail-on',
        'never',
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final rows = (jsonDecode(result.stdout as String)
          as Map<String, dynamic>)['findings'] as List<dynamic>;
      final symbols = rows.map((r) => (r as Map)['symbol']).toSet();
      expect(symbols, contains('unusedInApp'));
      expect(symbols, isNot(contains('publicApiOfShared')));
    });
  });
}
