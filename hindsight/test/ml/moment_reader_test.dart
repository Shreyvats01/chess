import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/engine/engine_leases.dart';
import 'package:hindsight/memory/memory_governor.dart';
import 'package:hindsight/ml/mind_service.dart';
import 'package:hindsight/ml/moment_reader.dart';

final _light = MindTier(id: 'maia3-5m', name: 'Light', file: 'x', bytes: BigInt.one, params: 1, sha256: '');

class _FakeMind extends MindService {
  _FakeMind({this.tier, this.unread = 0}) : super(Directory('/nonexistent'));
  final MindTier? tier;
  int unread, calls = 0;
  Object? fails;

  @override
  Future<MindTier?> installed() async => tier;

  @override
  Future<int> readMoments({required int limit}) async {
    calls++;
    if (fails case final e?) throw e;
    final n = unread < limit ? unread : limit;
    unread -= n;
    return n;
  }
}

class _FakeCoach implements CoachService {
  int asked = 0;

  @override
  Future<List<Lookalike>> lookalikes(String gameId, int ply) async {
    asked++;
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late MemoryGovernor memory;
  late _FakeCoach coach;

  ProviderContainer container(_FakeMind mind) {
    memory = MemoryGovernor();
    coach = _FakeCoach();
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        mindProvider.overrideWithValue(mind),
        memoryProvider.overrideWithValue(memory),
        coachProvider.overrideWithValue(coach),
        momentReaderProvider.overrideWith((ref) => MomentReader(ref, poll: const Duration(milliseconds: 5))),
      ],
    );
    addTearDown(c.dispose);
    addTearDown(memory.dispose);
    return c;
  }

  const at = (game: 'g', ply: 21);

  test('reads everything a few at a time, then what is shown is renewed', () async {
    final mind = _FakeMind(tier: _light, unread: 20);
    final c = container(mind);
    c.listen(lookalikesProvider(at), (_, _) {});
    await c.read(lookalikesProvider(at).future);
    expect(coach.asked, 1);
    await c.read(momentReaderProvider).run();
    expect((mind.unread, mind.calls), (0, 4), reason: '8, 8, 4 and then nothing');
    await c.read(lookalikesProvider(at).future);
    expect(coach.asked, 2);
    // Nothing new: nothing is renewed.
    await c.read(momentReaderProvider).run();
    await c.read(lookalikesProvider(at).future);
    expect(coach.asked, 2);
  });

  test('without the brain it does nothing, and a failure is not passed on', () async {
    final none = _FakeMind(unread: 3);
    await container(none).read(momentReaderProvider).run();
    expect(none.calls, 0);
    final broken = _FakeMind(tier: _light, unread: 3)..fails = StateError('no');
    final reader = container(broken).read(momentReaderProvider);
    await reader.run();
    expect((broken.calls, reader.running), (1, false));
    broken.fails = null;
    await reader.run();
    expect(broken.unread, 0, reason: 'tried again the next time');
  });

  test('it waits for a game, and while the app is out of sight', () async {
    final mind = _FakeMind(tier: _light, unread: 3);
    final c = container(mind);
    c.read(engineLeasesProvider.notifier).acquire('play');
    final done = c.read(momentReaderProvider).run();
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(mind.calls, 0);
    memory.hide();
    c.read(engineLeasesProvider.notifier).release('play');
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(mind.calls, 0);
    memory.show();
    await done;
    expect(mind.unread, 0);
  });

  test('a game learned meanwhile is read too', () async {
    final mind = _FakeMind(tier: _light, unread: 3);
    final c = container(mind);
    final reader = c.read(momentReaderProvider);
    final first = reader.run();
    await reader.run(); // Returns at once: the first will see to it.
    mind.unread += 5;
    await first;
    expect(mind.unread, 0);
  });
}
