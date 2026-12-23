//! The coaching loop end to end, on a synthetic puzzle pack.

use std::path::PathBuf;

use coach_core::{
    builder::{self, CoreOptions, Quality, SourceInfo},
    coach::{Coach, DrillKind, DrillResult, GameDigest, Level, Moment, TrainMode},
    planner::BlockKind,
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
    for mode in [TrainMode::Adaptive, TrainMode::Skill("forks".into()), TrainMode::Theme("pin".into()), TrainMode::Rush(3)] {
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
    let solve = |coach: &mut Coach, clock: Clock, n: usize| {
        for _ in 0..n {
            let d = coach.next(&TrainMode::Adaptive, clock).unwrap().unwrap();
            coach.record(&d.id, DrillResult { success: true, ms: 5_000, hints: 0 }, clock).unwrap();
        }
    };
    for day in 0..7 {
        let c = start.plus_days(day);
        coach.today(c).unwrap();
        solve(&mut coach, c, 2);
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
    solve(&mut coach, c, 2);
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
