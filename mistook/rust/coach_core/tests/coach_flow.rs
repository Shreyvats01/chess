//! The coaching loop end to end, on a synthetic puzzle pack.

use std::path::PathBuf;

use coach_core::{
    builder::{self, CoreOptions, Quality, SourceInfo},
    coach::{Coach, DrillKind, DrillResult, GameDigest, Level, Moment, TrainMode},
    planner::BlockKind,
    store::CardKind,
    synth::{self, SynthOptions},
    util::{Clock, DAY_MS},
};

fn pack(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("coach-flow-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let csv = dir.join("p.csv");
    std::fs::write(&csv, synth::rows(&SynthOptions { rows: 6000, seed: 5, invalid_share: 0.0 })).unwrap();
    let out = dir.join("core.sqlite");
    let opts = CoreOptions {
        quality: Quality { min_popularity: 0, min_plays: 0, max_rd: 200 },
        per_theme_band: 50,
        per_band: 200,
        ..CoreOptions::default()
    };
    builder::build_core(&csv, &out, &opts, &SourceInfo { name: "synthetic".into(), built_at: "now".into() }).unwrap();
    out
}

fn fork_game() -> GameDigest {
    GameDigest {
        id: "game-1".into(),
        site: "test".into(),
        side: "white".into(),
        result: Some(0.0),
        accuracy: Some(71.0),
        opening: Some("Italian Game: Classical".into()),
        plies: 40,
        accuracy_middlegame: Some(70.0),
        moments: vec![Moment {
            ply: 21,
            fen: "r3k3/8/8/3N4/8/8/8/4K3 w - - 1 2".into(),
            prev_fen: Some("r2k4/8/8/3N4/8/8/8/4K3 b - - 0 1".into()),
            prev_move: Some("d8e8".into()),
            played: "e1e2".into(),
            best: "d5c7".into(),
            best_line: vec!["d5c7".into(), "e8d7".into(), "c7a8".into()],
            punish_line: vec!["a8a2".into()],
            accepted: vec![],
            ep_before: 0.55,
            ep_loss: 0.35,
            only_move_gap: 0.3,
            class: "blunder".into(),
            phase: "middlegame".into(),
            motif: None,
            clock_ms: Some(240_000),
            kind: "mistake".into(),
            note: "Ke2 missed Nc7+, a fork of king and rook.".into(),
            ..Moment::default()
        }],
        ..GameDigest::default()
    }
}

/// Plays a session to the end, solving every other drill.
fn play_session(coach: &mut Coach, id: i64, clock: Clock) -> (u32, bool) {
    let mut n = 0;
    let mut finished = false;
    while let Some(d) = coach.session_next(id, clock).unwrap() {
        let success = n % 2 == 0 || d.kind == DrillKind::Concept;
        let fb = coach.record(&d.id, DrillResult { success, ms: 15_000, hints: 0 }, clock).unwrap();
        if d.kind == DrillKind::Puzzle {
            // A missed puzzle is kept for review and says when it returns.
            let back = fb.next_review_days.filter(|&days| days > 0.0);
            assert_eq!(back.is_some(), !success, "{:?}", fb.next_review_days);
        }
        finished |= fb.session_done;
        n += 1;
        assert!(n < 100, "session never ends");
    }
    (n, finished)
}

#[test]
fn the_coaching_loop() {
    let core = pack("loop");
    let mut coach = Coach::in_memory(1).unwrap();
    coach.set_packs(Some(&core), None).unwrap();
    let day0 = Clock::new(1_765_000_000_000, 60);
    coach.set_level(Level::Casual, day0).unwrap();

    let t = coach.today(day0).unwrap();
    assert!(t.has_puzzles && !t.placement_done);
    let themes = coach.train_themes();
    assert!(themes.iter().any(|t| t.key == "fork" && t.puzzles > 0), "{themes:?}");
    assert_eq!(t.rating, 1300.0);
    assert!(t.coach_line.contains("ten puzzles"), "{}", t.coach_line);

    // Placement.
    let s = coach.start_session(Some(10), day0).unwrap();
    assert_eq!(s.blocks[0].kind, BlockKind::Placement);
    let (n, finished) = play_session(&mut coach, s.id, day0);
    assert_eq!(n, 10);
    assert!(finished);
    let t = coach.today(day0).unwrap();
    assert!(t.placement_done);
    assert!(t.rating_rd < 300.0);
    assert!(t.xp_today > 0);

    // A reviewed game becomes evidence and a card.
    let r = coach.ingest_game(&fork_game(), day0).unwrap();
    assert_eq!((r.mistakes, r.cards_created), (1, 1));
    assert!(r.costs.iter().any(|c| c.skill == "forks"), "{:?}", r.costs);
    assert!(r.skills.iter().any(|c| c.skill == "forks" && c.after < c.before));
    assert!(coach.ingest_game(&fork_game(), day0).unwrap().already_known);
    let drills = coach.game_drills("game-1").unwrap();
    assert_eq!(drills.len(), 1);
    let card = drills[0].puzzle.as_ref().unwrap();
    assert_eq!(card.moves, vec!["d8e8", "d5c7", "e8d7", "c7a8"]);
    assert!(drills[0].note.as_deref().unwrap().contains("fork"));

    // Next day: a full session with the game's mistake in it.
    let day1 = day0.plus_days(1);
    let s = coach.start_session(Some(15), day1).unwrap();
    let kinds: Vec<_> = s.blocks.iter().map(|b| b.kind).collect();
    assert!(kinds.contains(&BlockKind::OwnMistakes), "{kinds:?}");
    assert!(kinds.contains(&BlockKind::Review), "failed placement puzzles are due: {kinds:?}");
    assert!(s.blocks.iter().all(|b| !b.why.is_empty()));
    let (n, finished) = play_session(&mut coach, s.id, day1);
    assert!(finished && n >= 8, "{n}");
    assert!(coach.session(s.id).unwrap().done);

    // Cards come back on schedule; review mode serves due ones first.
    let later = day1.plus_days(30);
    let d = coach.next(&TrainMode::Review, later).unwrap().expect("a due card");
    assert_eq!(d.kind, DrillKind::Card);
    let fb = coach.record(&d.id, DrillResult { success: true, ms: 10_000, hints: 0 }, later).unwrap();
    let card = coach.card(d.card_id.unwrap()).unwrap().unwrap();
    assert!(fb.next_review_days.unwrap() > 1.0, "{:?} {card:?}", fb.next_review_days);

    // Other modes.
    for mode in
        [TrainMode::Adaptive, TrainMode::Skill("forks".into()), TrainMode::Theme("pin".into()), TrainMode::Rush(3)]
    {
        let d = coach.next(&mode, later).unwrap().unwrap_or_else(|| panic!("{mode:?}"));
        let before = coach.today(later).unwrap().rating;
        let fb = coach.record(&d.id, DrillResult { success: true, ms: 9_000, hints: 1 }, later).unwrap();
        if matches!(mode, TrainMode::Rush(_)) {
            assert_eq!(fb.rating_after, None);
            assert_eq!(coach.today(later).unwrap().rating, before);
        } else {
            assert!(fb.rating_after.is_some());
        }
    }
    assert!(coach.record("nope", DrillResult::default(), later).is_err());

    let p = coach.progress(later).unwrap();
    assert_eq!(p.skills.len(), coach_core::skills::SKILLS.len());
    assert_eq!(p.games.games, 1);
    assert!(p.puzzles >= 14, "{}", p.puzzles);
    assert!(p.rating_history.len() >= 2);
    assert_eq!(p.openings[0].name, "Italian Game");

    let path = coach.path(later).unwrap();
    assert_eq!(path.iter().filter(|u| u.recommended).count(), 1);

    let lesson = coach.lesson_concept("forks").unwrap();
    assert!(lesson.unit.as_ref().unwrap().title.contains("Fork"));
    coach.record(&lesson.id, DrillResult { success: true, ms: 30_000, hints: 0 }, later).unwrap();
    assert!(coach.path(later).unwrap().iter().any(|u| u.unit.skill == "forks" && u.step >= 1));

    // A whole lesson from the path: concept, two examples, three practice
    // puzzles. It is not today's session.
    let today_session = coach.today(later).unwrap().session.map(|s| s.id);
    let lesson = coach.start_lesson("pins", later).unwrap();
    assert_eq!(lesson.steps, 6);
    let mut kinds = Vec::new();
    while let Some(d) = coach.session_next(lesson.id, later).unwrap() {
        kinds.push(d.kind);
        let fb = coach.record(&d.id, DrillResult { success: true, ms: 15_000, hints: 0 }, later).unwrap();
        if kinds.len() == 6 {
            assert!(fb.session_done);
        }
    }
    assert_eq!(kinds[0], DrillKind::Concept);
    assert_eq!(&kinds[1..3], &[DrillKind::Example, DrillKind::Example]);
    assert!(kinds[3..].iter().all(|k| *k == DrillKind::Puzzle), "{kinds:?}");
    let pins = coach.path(later).unwrap().into_iter().find(|u| u.unit.skill == "pins").unwrap();
    assert!(pins.complete && pins.stars >= 1, "{pins:?}");
    assert_eq!(coach.today(later).unwrap().session.map(|s| s.id), today_session);
}

#[test]
fn streaks_and_freezes_over_days() {
    let core = pack("streaks");
    let mut coach = Coach::in_memory(2).unwrap();
    coach.set_packs(Some(&core), None).unwrap();
    coach.set_goal_xp(20).unwrap();
    let start = Clock::new(1_765_000_000_000, -300);
    // What a puzzle is worth depends on how hard it is, so: until it is met.
    let meet_goal = |coach: &mut Coach, clock: Clock| {
        while !coach.today(clock).unwrap().goal_met {
            let d = coach.next(&TrainMode::Adaptive, clock).unwrap().unwrap();
            coach.record(&d.id, DrillResult { success: true, ms: 5_000, hints: 0 }, clock).unwrap();
        }
    };
    for day in 0..7 {
        let c = start.plus_days(day);
        coach.today(c).unwrap();
        meet_goal(&mut coach, c);
    }
    let t = coach.today(start.plus_days(6)).unwrap();
    assert_eq!(t.streak.current, 7);
    assert!(t.goal_met);
    assert_eq!(t.freezes, 1, "a week earns a freeze");

    // Skip a day: the freeze keeps the streak.
    let c = start.plus_days(8);
    let t = coach.today(c).unwrap();
    assert_eq!(t.freezes, 0);
    assert_eq!(t.streak.current, 8);
    meet_goal(&mut coach, c);
    assert_eq!(coach.today(c).unwrap().streak.current, 9);

    // Skip two more: it breaks.
    let c = start.plus_days(11);
    assert_eq!(coach.today(c).unwrap().streak.current, 0);
    let _ = DAY_MS;
}

#[test]
fn a_caught_blunder_is_evidence_but_not_a_played_mistake() {
    let mut coach = Coach::in_memory(3).unwrap();
    let day0 = Clock::new(1_765_000_000_000, 60);
    let mut g = fork_game();
    g.id = "played-1".into();
    g.moments[0].kind = "caught".into();
    g.moments[0].note = "The blunder check stopped Ke2.".into();
    let r = coach.ingest_game(&g, day0).unwrap();
    assert_eq!((r.mistakes, r.found, r.cards_created), (0, 0, 1));
    assert!(r.skills.iter().any(|c| c.skill == "forks" && c.after < c.before), "{:?}", r.skills);
    assert!(r.costs.is_empty(), "a caught move cost nothing in the game: {:?}", r.costs);
    let p = coach.progress(day0).unwrap();
    assert_eq!(p.games.mistakes_per_game + p.games.blunders_per_game, 0.0);
    assert_eq!(coach.game_drills("played-1").unwrap().len(), 1);
}

#[test]
fn the_knowledge_memory_learns_from_rated_puzzles_in_shadow() {
    let mut coach = Coach::in_memory(4).unwrap();
    coach.set_packs(Some(&pack("knowledge")), None).unwrap();
    let clock = Clock::new(1_765_000_000_000, 0);
    coach.set_level(Level::Casual, clock).unwrap();
    for i in 0..12 {
        let d = coach.next(&TrainMode::Adaptive, clock).unwrap().unwrap();
        coach.record(&d.id, DrillResult { success: i % 3 != 0, ms: 20_000, hints: 0 }, clock).unwrap();
    }
    // A run's puzzles are not rated, so they teach it nothing.
    let d = coach.next(&TrainMode::Rush(0), clock).unwrap().unwrap();
    coach.record(&d.id, DrillResult { success: false, ms: 5_000, hints: 0 }, clock).unwrap();
    let k = coach.progress(clock).unwrap().knowledge;
    assert_eq!((k.predictions, k.needed, k.active), (12, 200, false), "{k:?}");
    assert!(k.base_loss > 0.0 && k.loss > 0.0);
    // Switching it off keeps what it learned; resetting forgets it.
    coach.set_knowledge_enabled(false).unwrap();
    let p = coach.progress(clock).unwrap();
    assert!(p.knowledge_off && p.knowledge.predictions == 12);
    coach.reset_knowledge().unwrap();
    assert_eq!(coach.progress(clock).unwrap().knowledge.predictions, 0);
}

/// Once the coach brain has compared them, practice starts with the puzzles
/// that look most like the player's own mistakes.
#[test]
fn a_habit_is_practised_on_the_closest_puzzles_first() {
    use coach_core::recall::Code;
    let core = pack("near");
    let mut coach = Coach::in_memory(3).unwrap();
    coach.set_packs(Some(&core), None).unwrap();
    let day = |n: i64| Clock::new(1_765_000_000_000 + n * DAY_MS + 3_600_000, 0);
    coach.set_level(Level::Casual, day(0)).unwrap();
    for n in 0..3 {
        coach.ingest_game(&numbered(n, false), day(n)).unwrap();
    }
    let s = coach.start_habit("missed:fork", day(2)).unwrap();
    let task = coach.near_task(s.id, day(2)).unwrap().unwrap();
    assert_eq!((task.key.as_str(), task.own.len()), ("missed:fork", 3));
    assert!(task.own[0].contains(" w "), "the player is to move: {}", task.own[0]);
    assert!((5..=24).contains(&task.puzzles.len()), "{}", task.puzzles.len());

    // Looking less and less like the player's: the last, the one before…
    let look = |x: f32| {
        Code::fold(&(0..4096).map(|i| ((i * 37) % 11) as f32 + x * ((i * 53) % 13) as f32).collect::<Vec<_>>())
    };
    let n = task.puzzles.len();
    let want: Vec<String> = task.puzzles.iter().rev().map(|p| p.0.clone()).collect();
    let codes: Vec<Code> = (0..n).map(|i| look((n - 1 - i) as f32 * 0.1)).collect();
    coach.rank_near(task, &[look(5.0), look(0.0)], &codes);
    let mut near = Vec::new();
    while let Some(d) = coach.session_next(s.id, day(2)).unwrap() {
        if d.kind == DrillKind::Puzzle && d.puzzle.as_ref().unwrap().themes.iter().any(|t| t == "fork") {
            near.push(d.id.clone());
            // Compared already, for this session.
            assert_eq!(coach.near_task(s.id, day(2)).unwrap(), None);
        }
        coach.record(&d.id, DrillResult { success: true, ms: 15_000, hints: 0 }, day(2)).unwrap();
    }
    assert!(near.len() >= 3 && near[..2] == want[..2], "{near:?} {want:?}");
    assert_eq!(coach.near_task(s.id, day(2)).unwrap(), None, "the session is over");
    // The next one compares anew, with other puzzles.
    let s = coach.start_habit("missed:fork", day(3)).unwrap();
    let next = coach.near_task(s.id, day(3)).unwrap().unwrap();
    assert!(!next.puzzles.iter().any(|p| near.contains(&p.0)));
}

/// Game number `n`: the same fork as [`fork_game`], shifted along the board,
/// missed or found.
fn numbered(n: i64, found: bool) -> GameDigest {
    let mut g = fork_game();
    g.id = format!("n{n}");
    g.played_ms = Some(1_765_000_000_000 + n * DAY_MS);
    g.usual_think_ms = Some(9_000);
    g.base_ms = Some(600_000);
    let m = &mut g.moments[0];
    m.think_ms = Some(8_000);
    // A pawn elsewhere each time, so no two games share a position.
    let row = ["P7", "1P6", "2P5", "3P4", "4P3", "5P2", "6P1", "7P"][(n % 8) as usize];
    let rank = if n % 16 < 8 { 2 } else { 3 };
    for fen in [Some(&mut m.fen), m.prev_fen.as_mut()].into_iter().flatten() {
        let mut rows: Vec<&str> = fen.split('/').collect();
        rows[8 - rank] = row;
        *fen = rows.join("/");
    }
    if found {
        m.played = m.best.clone();
        m.ep_loss = 0.0;
        m.kind = "found".into();
        m.punish_line.clear();
    }
    g.moves = (0..15)
        .map(|i| coach_core::coach::MoveFact { ply: 2 * i + 1, phase: "middlegame".into(), ..Default::default() })
        .collect();
    g
}

#[test]
fn a_repeated_mistake_becomes_a_habit_is_trained_and_gets_fixed() {
    use coach_core::mistakes::habit::HabitStatus;
    let core = pack("habit");
    let mut coach = Coach::in_memory(3).unwrap();
    coach.set_packs(Some(&core), None).unwrap();
    let day = |n: i64| Clock::new(1_765_000_000_000 + n * DAY_MS + 3_600_000, 0);
    coach.set_level(Level::Casual, day(0)).unwrap();

    // Two misses are not a habit; the third makes one, and the game says so.
    for n in 0..2 {
        coach.ingest_game(&numbered(n, false), day(n)).unwrap();
        assert!(coach.habits().unwrap().habits.is_empty());
    }
    coach.ingest_game(&numbered(2, false), day(2)).unwrap();
    let news = coach.game_habits("n2").unwrap();
    assert_eq!((news[0].key.as_str(), news[0].became), ("missed:fork", Some(HabitStatus::New)));
    let h = coach.habits().unwrap().habits.remove(0);
    assert_eq!((h.label.as_str(), h.misses, h.moments.len()), ("You miss forks", 3, 3));

    // Training it: an own position, what gave it away, then new positions.
    let s = coach.start_habit("missed:fork", day(2)).unwrap();
    assert_eq!(s.blocks[0].title, "Fix a habit: forks");
    assert!(s.blocks[0].why.starts_with("You missed 3 of your last 3 chances."), "{}", s.blocks[0].why);
    let mut kinds = Vec::new();
    let mut puzzles = Vec::new();
    while let Some(d) = coach.session_next(s.id, day(2)).unwrap() {
        if let Some(q) = &d.question {
            assert_eq!(q.options.len(), 3);
            assert!(q.options[q.answer as usize].contains("hit both"));
            assert!(d.puzzle.is_some(), "the question is about a position");
        }
        if d.kind == DrillKind::Puzzle {
            puzzles.push(d.puzzle.clone().unwrap());
        }
        kinds.push(d.kind);
        coach.record(&d.id, DrillResult { success: true, ms: 15_000, hints: 0 }, day(2)).unwrap();
    }
    assert_eq!(kinds.len(), 7);
    assert_eq!(kinds[..2], [DrillKind::Card, DrillKind::Question]);
    assert!(puzzles.iter().filter(|p| p.themes.iter().any(|t| t == "fork")).count() >= 3);
    assert!(coach.session(s.id).unwrap().done);

    // The idea comes back later, on another position each time; every third
    // review goes back to a position of the player's own.
    let mut served = |clock: Clock| loop {
        let d = coach.next(&TrainMode::Review, clock).unwrap().expect("something due");
        let habit = coach.card(d.card_id.unwrap()).unwrap().unwrap().kind == CardKind::Habit;
        coach.record(&d.id, DrillResult { success: true, ms: 15_000, hints: 0 }, clock).unwrap();
        if habit {
            return d.puzzle.unwrap().id;
        }
    };
    let (first, own, second) = (served(day(40)), served(day(500)), served(day(1_000)));
    assert!(own.starts_with("game:n"), "{own}");
    assert_ne!(first, second);
    assert!(!puzzles.iter().any(|p| p.id == first || p.id == second));

    // Chances taken in later games fix it; nothing else does.
    let needed = i64::from(h.needed.unwrap());
    for n in 3..3 + needed {
        assert_ne!(coach.habits().unwrap().habits[0].status, HabitStatus::Fixed);
        coach.ingest_game(&numbered(n, true), day(n)).unwrap();
    }
    let news = coach.game_habits(&format!("n{}", 2 + needed)).unwrap();
    assert_eq!((news[0].became, news[0].misses), (Some(HabitStatus::Fixed), 0));
    assert_eq!(coach.habits().unwrap().habits[0].status, HabitStatus::Fixed);
    coach.set_packs(None, None).unwrap(); // Or Today asks for the placement first.
    let line = |c: &mut Coach, n: i64| c.today(day(n)).unwrap().coach_line;
    assert_eq!(line(&mut coach, 3 + needed), "Well done: you no longer miss forks.");
    assert!(!line(&mut coach, 20 + needed).contains("forks"), "old news");

    // Forgotten, it is gone, with its card; old mistakes do not revive it.
    coach.forget_habit("missed:fork", day(500)).unwrap();
    assert!(coach.habits().unwrap().habits.is_empty());
    assert!(coach.start_habit("missed:fork", day(500)).is_err());
    assert!(coach.forget_habit("missed:nothing", day(500)).is_err());
    coach.reset_habits().unwrap();
    assert_eq!(coach.habits().unwrap().games, 0);
}

#[test]
fn something_allowed_is_drilled_from_the_other_side() {
    let mut coach = Coach::in_memory(3).unwrap();
    let day = |n: i64| Clock::new(1_765_000_000_000 + n * DAY_MS + 3_600_000, 0);
    for n in 0..4 {
        let mut g = numbered(n, false);
        // Qd1-d5 leaves the queen to the rook on d8; other moves were fine.
        g.moments[0] = Moment {
            fen: "3r2k1/5ppp/8/8/8/8/5PPP/3Q2K1 w - - 0 1".into(),
            prev_fen: Some("3r3k/5ppp/8/8/8/8/5PPP/3Q2K1 b - - 0 1".into()),
            prev_move: Some("h8g8".into()),
            played: "d1d5".into(),
            best: "d1c1".into(),
            best_line: vec!["d1c1".into()],
            punish_line: vec!["d8d5".into(), "g1f1".into(), "d5d1".into()],
            only_move_gap: 0.0,
            ep_before: 0.9,
            ep_loss: 0.85,
            ..g.moments[0].clone()
        };
        let r = coach.ingest_game(&g, day(n)).unwrap();
        assert_eq!(r.cards_created, u32::from(n == 0), "one card for one position");
    }
    let h = coach.habits().unwrap().habits.remove(0);
    assert_eq!(h.key, "allowed:loose");
    let plan = coach.start_habit(&h.key, day(4)).unwrap();
    let d = coach.session_next(plan.id, day(4)).unwrap().unwrap();
    assert_eq!(d.kind, DrillKind::Moment);
    let p = d.puzzle.clone().unwrap();
    // The player's move sets it up; Rxd5 is the answer.
    assert_eq!((p.moves[0].as_str(), p.moves[1].as_str(), p.moves.len()), ("d1d5", "d8d5", 2));
    assert!(d.note.unwrap().starts_with("You played Qd5 here."));
    coach.record(&d.id, DrillResult { success: false, ms: 9_000, hints: 3 }, day(4)).unwrap();
    let q = coach.session_next(plan.id, day(4)).unwrap().unwrap();
    assert_eq!(q.question.unwrap().explain, "Before each move, check that every piece of yours is defended.");

    // Today names it, and the daily session has it, unless switched off.
    let line = coach.today(day(5)).unwrap().coach_line;
    assert_eq!(line, "You leave pieces hanging. It happened in 4 of your last 4 games. Let's work on it.");
    let titles = |c: &mut Coach| {
        let s = c.start_session(Some(15), day(9)).unwrap();
        s.blocks.into_iter().map(|b| b.title).collect::<Vec<_>>()
    };
    assert!(titles(&mut coach).contains(&"Fix a habit: you leave pieces hanging".to_string()));
    coach.set_habits_enabled(false).unwrap();
    assert!(!titles(&mut coach).iter().any(|t| t.starts_with("Fix a habit")));
    assert!(!coach.today(day(5)).unwrap().coach_line.contains("hanging"));
}

#[test]
fn a_rush_pays_little_and_a_strike_nothing() {
    let mut c = Coach::in_memory(1).unwrap();
    c.set_packs(Some(&pack("rush")), None).unwrap();
    let clock = Clock::new(20_000 * DAY_MS, 0);
    let mut rush = |i: u32, success: bool| {
        let d = c.next(&TrainMode::Rush(i), clock).unwrap().unwrap();
        c.record(&d.id, DrillResult { success, ms: 5_000, hints: 0 }, clock).unwrap().xp
    };
    // The same for the first and for one far above the player.
    assert_eq!((rush(0, true), rush(12, true), rush(13, false)), (2, 2, 0));
}
