// The badge screens in every state they can be in: nothing yet, what the
// history had earned, one new piece, many things at once, and all of it.
import 'dart:typed_data';

import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/badges/badge_screen.dart';
import 'package:hindsight/ui/badges/badges_screen.dart';
import 'package:hindsight/ui/badges/emblem.dart';
import 'package:hindsight/ui/badges/moments.dart';
import 'package:hindsight/ui/badges/quests_card.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Coach implements CoachService {
  _Coach({this.news = const Moments(first: false, news: [], months: [], finds: [], records: [])});
  Moments news;
  bool shown = true;
  int seen = 0;
  final swapped = <int>[];

  @override
  Future<Moments> moments() async => news;
  @override
  Future<void> seeMoments() async {
    seen++;
    news = const Moments(first: false, news: [], months: [], finds: [], records: []);
  }

  @override
  Future<bool> badgesShown() async => shown;
  @override
  Future<void> showBadges(bool on) async => shown = on;
  @override
  Future<Quests> quests() async => _quests();
  @override
  Future<Quests> swapQuest(int slot) async {
    swapped.add(slot);
    return _quests(canSwap: false);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Future<List<ProofItem>> badgeProof(String id, int step) async => const [
    ProofItem(kind: Proof.game, id: 'g1', title: 'Anna 1450', detail: 'Won', atMs: 1765000000000, game: 'g1'),
  ];
}

const _ladder = [1, 2, 3, 5, 7, 10, 15, 20, 25, 30, 35, 40, 45, 50, 55, 60, 65, 70];

BadgeView _badge(
  String id,
  String name, {
  int value = 0,
  int step = 0,
  Rank? rank,
  List<int> ladder = _ladder,
  String toNext = '1 more to the next step.',
}) => BadgeView(
  id: id,
  name: name,
  what: 'What $name is about',
  rule: 'What counts for $name.',
  value: value,
  step: step,
  rank: rank,
  next: step < ladder.length ? ladder[step] : null,
  left: 1,
  said: step == 0 ? '' : 'You did it $value times.',
  toNext: toNext,
  earned: [
    for (var s = 1; s <= step; s++) BadgeStep(step: s, atMs: 1765000000000 + s * 86400000, value: ladder[s - 1]),
  ],
  ladder: Uint32List.fromList(ladder),
);

BadgeNews _step(
  String name, {
  bool newPiece = false,
  Rank rank = const Rank(piece: BadgePiece.knight, thirds: 2, crowns: 0),
}) => BadgeNews(
  id: name.toLowerCase(),
  name: name,
  step: 5,
  rank: rank,
  newPiece: newPiece,
  value: 12,
  said: 'You have won 12 games you were winning.',
  toNext: '10 more to Bishop.',
);

const _month = MonthView(year: 2026, month: 3, points: 25, target: 23, earned: true, open: true);

Quests _quests({
  bool canSwap = true,
  MonthView month = const MonthView(year: 2026, month: 12, points: 14, target: 23, earned: false, open: true),
}) => Quests(
  quests: const [
    Quest(
      slot: 0,
      kind: QuestKind.session,
      key: '',
      title: 'Finish today\'s session',
      detail: '',
      target: 1,
      progress: 1,
      done: true,
    ),
    Quest(
      slot: 1,
      kind: QuestKind.skill,
      key: 'forks',
      title: 'Forks: 3 at the first try',
      detail: 'In the session, or from Train',
      target: 3,
      progress: 1,
      done: false,
    ),
    Quest(
      slot: 2,
      kind: QuestKind.review,
      key: 'g1',
      title: 'Review your last game to the end',
      detail: 'Against Anna',
      target: 1,
      progress: 0,
      done: false,
    ),
  ],
  canSwap: canSwap,
  month: month,
);

void main() {
  late SharedPreferences prefs;
  setUp(() async {
    SharedPreferences.setMockInitialValues({'settings.sound': false});
    prefs = await SharedPreferences.getInstance();
  });

  Future<void> show(WidgetTester tester, Widget child, {_Coach? coach, double text = 1, bool still = false}) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          coachProvider.overrideWithValue(coach ?? _Coach()),
        ],
        child: MaterialApp(
          theme: buildTheme(),
          builder: (context, c) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(text), disableAnimations: still),
            child: c!,
          ),
          home: Scaffold(body: child),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  group('the ladder', () {
    test('how far it is to the next piece', () {
      expect(_badge('a', 'A').towardPiece, 0, reason: 'the first pawn is still to come');
      // Pawn from 1 to the knight at 5.
      expect(_badge('a', 'A', value: 3, step: 3).towardPiece, 0.5);
      expect(_badge('a', 'A', value: 10, step: 6).towardPiece, closeTo(0.5, 1e-9));
      expect(_badge('a', 'A', value: 65, step: 17).towardPiece, isNull, reason: 'no piece after the king');
    });

    test('the nearest first, and those in the same place as they were', () {
      final b = [
        _badge('none', 'None'),
        _badge('far', 'Far', value: 2, step: 2),
        _badge('near', 'Near', value: 3, step: 3),
        _badge('none2', 'None'),
      ];
      expect(nearestFirst(b).map((b) => b.id), ['near', 'far', 'none', 'none2']);
    });

    test('a screen reader hears where a badge is', () {
      final b = _badge(
        'closer',
        'Closer',
        value: 20,
        step: 8,
        rank: const Rank(piece: BadgePiece.knight, thirds: 2, crowns: 0),
        toNext: '5 more to the next step.',
      );
      expect(b.spoken, 'Closer, Knight, step two of three, 20 of 25. 5 more to the next step.');
      expect(_badge('closer', 'Closer').spoken, 'Closer, not started, 0 of 1. 1 more to the next step.');
    });
  });

  testWidgets('a badge nobody has earned yet, and its whole ladder', (tester) async {
    var trained = false;
    await show(tester, BadgePage(badge: _badge('closer', 'Closer'), onTrain: () => trained = true));
    expect(find.text('What Closer is about.'), findsOneWidget);
    expect(find.text('Not started'), findsOneWidget);
    expect(find.text('0 of 1'), findsOneWidget);
    await tester.tap(find.text('Play a game'));
    expect(trained, isTrue);
    await tester.scrollUntilVisible(find.text('King'), 300);
    expect(find.text('at 60, 65, 70'), findsOneWidget);
    expect(find.text('Crowns'), findsNothing);
  });

  testWidgets('a full badge has its crowns, and each piece its proof', (tester) async {
    const crowned = Rank(piece: BadgePiece.king, thirds: 3, crowns: 2);
    final b = _badge(
      'closer',
      'Closer',
      value: 91,
      step: 20,
      rank: crowned,
      ladder: [..._ladder, 80, 90, 100],
      toNext: '9 more to the next crown.',
    );
    await show(tester, BadgePage(badge: b, onTrain: () {}));
    expect(find.text('King with 2 crowns'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Crowns'), 300);
    expect(find.text('2 so far, the next at 100'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Knight'), -100);
    await tester.tap(find.text('Knight'));
    await tester.pumpAndSettle();
    expect(find.text('Anna 1450'), findsOneWidget);
  });

  testWidgets('the badges screen: empty, and with everything on it', (tester) async {
    final none = [for (var i = 0; i < 12; i++) _badge('b$i', 'Badge $i')];
    Widget view(List<BadgeView> badges, {bool full = false}) => BadgesView(
      badges: badges,
      months: full ? const [_month] : const [],
      records: full
          ? const [Record(id: 'accuracy', title: 'Best game', value: '97.1%', detail: 'Against Anna', game: 'g1')]
          : const [],
      finds: full
          ? const [
              Find(
                id: 'smothered_mate',
                title: 'A smothered mate',
                text: 'Your knight gave mate.',
                atMs: 0,
                game: 'g1',
                ply: 61,
              ),
            ]
          : const [],
      onOpen: (_) {},
    );
    await show(tester, view(none));
    expect(find.text('Closest to a new piece'), findsOneWidget);
    expect(find.text('Months'), findsNothing);

    await show(
      tester,
      view([
        for (var i = 0; i < 12; i++)
          _badge(
            'b$i',
            'Badge $i',
            value: 70,
            step: 18,
            rank: const Rank(piece: BadgePiece.king, thirds: 3, crowns: 0),
          ),
      ], full: true),
    );
    expect(find.text('Closest to a new piece'), findsNothing);
    await tester.scrollUntilVisible(find.text('A smothered mate'), 400);
    expect(find.text('97.1%'), findsOneWidget);
  });

  testWidgets('Today says what is new, and nothing when there is nothing', (tester) async {
    await show(tester, const MomentsCard());
    expect(find.textContaining('New'), findsNothing);

    final coach = _Coach(
      news: Moments(
        first: false,
        news: [_step('Closer'), _step('Ladder')],
        months: const [],
        finds: const [],
        records: const [],
      ),
    );
    await show(tester, const MomentsCard(), coach: coach);
    expect(find.text('Closer: 12. 10 more to Bishop.'), findsOneWidget);
    expect(find.text('New, and 1 more'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    coach.shown = false;
    await show(tester, const MomentsCard(), coach: coach);
    expect(find.textContaining('Closer'), findsNothing, reason: 'hidden');
  });

  testWidgets('one new piece has the screen to itself, once', (tester) async {
    final coach = _Coach(
      news: Moments(
        first: false,
        news: [_step('Closer', newPiece: true, rank: const Rank(piece: BadgePiece.bishop, thirds: 1, crowns: 0))],
        months: const [],
        finds: const [],
        records: const [],
      ),
    );
    await show(tester, const MomentsCard(), coach: coach);
    await tester.tap(find.text('Closer: Bishop'));
    await tester.pumpAndSettle();
    expect(find.text('Bishop'), findsOneWidget);
    expect(find.text('You have won 12 games you were winning.'), findsOneWidget);
    expect(coach.seen, 1);
    await tester.tap(find.text('What earned it'));
    await tester.pumpAndSettle();
    expect(find.text('Anna 1450'), findsOneWidget);
    Navigator.of(tester.element(find.text('Anna 1450'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Closer: Bishop'), findsNothing, reason: 'it was seen');
  });

  testWidgets('many things at once are one list', (tester) async {
    final m = Moments(
      first: false,
      news: [_step('Closer', newPiece: true), _step('Ladder', newPiece: true)],
      months: const [_month],
      finds: const [
        Find(
          id: 'underpromotion',
          title: 'An underpromotion',
          text: 'Nothing else was as good.',
          atMs: 0,
          game: 'g1',
          ply: 61,
        ),
      ],
      records: const [Record(id: 'accuracy', title: 'Best game', value: '97.1%', detail: 'Against Anna', game: 'g1')],
    );
    await show(tester, MomentsScreen(m), still: true);
    for (final text in [
      'New for you',
      'Closer: Knight',
      'Ladder: Knight',
      'March 2026',
      'An underpromotion',
      'Best game',
    ]) {
      await tester.scrollUntilVisible(find.text(text), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text(text), findsOneWidget, reason: text);
    }
    expect(find.text('What earned it'), findsNothing);
  });

  testWidgets('the first time tells what was there before, and can hide it all', (tester) async {
    final coach = _Coach(
      news: Moments(
        first: true,
        news: [_step('Closer', newPiece: true)],
        months: const [],
        finds: const [],
        records: const [],
      ),
    );
    await show(tester, const MomentsCard(), coach: coach);
    await tester.tap(find.text('What you had already earned'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Badges here measure your chess, not your time.'), findsOneWidget);
    await tester.tap(find.text('Hide badges'));
    await tester.pumpAndSettle();
    expect(coach.shown, isFalse);
    expect(find.byType(MomentsScreen), findsNothing);
  });

  testWidgets('the end of a session tells its steps, and opens a screen only for more', (tester) async {
    Widget end() => Consumer(
      builder: (context, ref, _) => Column(
        children: [
          const MomentsLines(),
          TextButton(onPressed: () => finishMoments(context, ref), child: const Text('Leave')),
        ],
      ),
    );
    final coach = _Coach(
      news: Moments(
        first: false,
        news: [for (var i = 0; i < 5; i++) _step('Badge $i')],
        months: const [],
        finds: const [],
        records: const [],
      ),
    );
    await show(tester, end(), coach: coach);
    expect(find.textContaining('10 more to Bishop'), findsNWidgets(3));
    expect(find.text('and 2 more'), findsOneWidget);
    await tester.tap(find.text('Leave'));
    await tester.pumpAndSettle();
    expect((find.byType(MomentsScreen).evaluate().length, coach.seen), (0, 1));
  });

  testWidgets('quests show how far they are, start, and swap', (tester) async {
    Quest? started;
    Quest? swapped;
    await show(
      tester,
      SingleChildScrollView(
        child: QuestsView(quests: _quests(), onStart: (q) => started = q, onSwap: (q) => swapped = q),
      ),
    );
    expect(find.text('1/3'), findsOneWidget);
    expect(find.text('14 of 23 quests to its badge'), findsOneWidget);
    await tester.tap(find.text('Forks: 3 at the first try'));
    expect(started?.kind, QuestKind.skill);
    started = null;
    await tester.tap(find.text('Finish today\'s session'));
    expect(started, isNull, reason: 'it is done');
    expect(find.byTooltip('Swap for another'), findsNWidgets(2));
    await tester.tap(find.byTooltip('Swap for another').last);
    expect(swapped?.slot, 2);
    expect(
      tester
          .getSemantics(find.bySemanticsLabel('Forks: 3 at the first try, In the session, or from Train, 1 of 3'))
          .getSemanticsData()
          .hasAction(SemanticsAction.tap),
      isTrue,
    );
  });

  testWidgets('a month that is earned, and one out of reach', (tester) async {
    Future<void> month(MonthView m) => show(
      tester,
      QuestsView(
        quests: _quests(month: m),
        onStart: (_) {},
        onSwap: (_) {},
      ),
    );
    await month(const MonthView(year: 2026, month: 12, points: 23, target: 23, earned: true, open: true));
    expect(find.text('The badge is yours'), findsOneWidget);
    await month(const MonthView(year: 2026, month: 12, points: 2, target: 23, earned: false, open: false));
    expect(find.text('The next badge starts on 1 January'), findsOneWidget);
  });

  testWidgets('large text fits', (tester) async {
    await show(
      tester,
      SingleChildScrollView(
        child: QuestsView(quests: _quests(), onStart: (_) {}, onSwap: (_) {}),
      ),
      text: 2,
    );
    expect(tester.takeException(), isNull);
    await show(
      tester,
      BadgesView(
        badges: [for (var i = 0; i < 12; i++) _badge('b$i', 'Endgame Technique')],
        months: const [_month],
        records: const [],
        finds: const [],
        onOpen: (_) {},
      ),
      text: 2,
    );
    expect(tester.takeException(), isNull);
    await show(
      tester,
      MomentsScreen(
        Moments(
          first: false,
          news: [_step('Endgame Technique', newPiece: true)],
          months: const [],
          finds: const [],
          records: const [],
        ),
      ),
      text: 2,
      still: true,
    );
    expect(tester.takeException(), isNull);
  });
}
