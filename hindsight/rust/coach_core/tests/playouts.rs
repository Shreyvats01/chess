//! Where the fixture games turned. Their moves are those the app's review
//! made of them (`test/coach/fixture_facts_test.dart`); two of the games
//! have no result, so each is taken as won, drawn and lost.

use coach_core::{
    coach::{Coach, GameDigest, MoveFact, PlayoutGoal},
    util::Clock,
};
use serde::Deserialize;

#[derive(Deserialize)]
struct Played {
    game: String,
    side: String,
    moves: Vec<MoveFact>,
}

#[test]
fn the_right_positions_come_out_of_real_games() {
    let games: Vec<Played> = serde_json::from_str(include_str!("fixtures/game_facts.json")).unwrap();
    assert_eq!(games.len(), 6);
    let now = Clock::new(1_765_000_000_000, 0);
    let mut found = Vec::new();
    for g in &games {
        for result in [0.0, 0.5, 1.0] {
            let mut c = Coach::in_memory(1).unwrap();
            let digest = GameDigest {
                id: g.game.clone(),
                side: g.side.clone(),
                result: Some(result),
                plies: 80,
                moves: g.moves.clone(),
                ..GameDigest::default()
            };
            c.ingest_game(&digest, now).unwrap();
            found
                .extend(c.playouts(now).unwrap().into_iter().map(|p| (p.id, g.side.clone(), result, p.goal, p.played)));
        }
    }
    // Black was better, and 11...g6 dropped the pinned knight's pawn and
    // with it the game. The other mistakes left the game open, and the two
    // strong games were not decided by one move.
    assert_eq!(
        found,
        [("playout:beginner_500:22".to_string(), "black".to_string(), 0.0, PlayoutGoal::Hold, "g7g6".to_string())]
    );
}
