//! How strong the player is, in games. Each scale stands alone: a rating
//! against the app's bots, and the player's own rating at each site and
//! speed. A Chess.com 1200 and a Lichess 1200 are different players.
//!
//! Against the bots it is worked out here, with Glicko-2, from games without
//! help. The sites already do that for theirs, with every game the player
//! has, so there the rating in the game is taken as it is.
//!
//! Everything is read from the games: nothing is stored.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::glicko::{Glicko, Outcome};

/// Games against bots before their rating is worth showing.
pub const MIN_GAMES: u32 = 10;
/// Where the bots' scale starts from, before the first game.
const START: f64 = 1200.0;
/// A bot is placed on the scale to within about this much: the levels were
/// measured against each other (`test/play/bot_levels_test.dart`).
const BOT_RD: f64 = 75.0;
const TAU: f64 = 0.5;
const DAY_MS: i64 = 86_400_000;
/// Uncertainty grows by one empty rating period for each so many days.
const PERIOD_DAYS: f64 = 7.0;
/// Change is told over this long.
const CHANGE_DAYS: i64 = 90;

/// A game that says something about the player's strength.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct RatedGame {
    /// When it was played, or learned when that is not known.
    pub at_ms: i64,
    pub site: String,
    pub time_control: Option<String>,
    pub bot: bool,
    pub result: Option<f64>,
    /// How strong the bot plays.
    pub opponent: Option<i32>,
    /// The player's own rating at the site.
    pub own: Option<i32>,
}

/// The player's strength on one scale.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Strength {
    /// "bots", or a site and speed: "lichess:blitz".
    pub id: String,
    /// "Against the app's bots", "Lichess blitz".
    pub name: String,
    pub rating: f64,
    /// How far off it may be; none for a site's own rating.
    pub rd: Option<f64>,
    pub games: u32,
    /// Games still to play before it is worth showing.
    pub needs: u32,
    /// Since about three months ago, when there was a rating then.
    pub change: Option<f64>,
    /// (time, rating), one a day, oldest first.
    pub line: Vec<(i64, f64)>,
}

/// Bullet, blitz, rapid..., as the site itself draws the line. None without
/// a clock.
pub fn speed(site: &str, time_control: &str) -> Option<&'static str> {
    if time_control.contains('/') {
        return Some(if site == "lichess" { "correspondence" } else { "daily" });
    }
    let (base, increment) = time_control.split_once('+').unwrap_or((time_control, "0"));
    let seconds = base.parse::<u32>().ok()? + 40 * increment.parse::<u32>().ok()?;
    Some(match (site, seconds) {
        (_, 0..180) => "bullet",
        ("lichess", 1500..) => "classical",
        ("lichess", 480..) | (_, 600..) => "rapid",
        _ => "blitz",
    })
}

fn site_name(site: &str) -> Option<&'static str> {
    match site {
        "chesscom" => Some("Chess.com"),
        "lichess" => Some("Lichess"),
        _ => None, // A pasted game does not say what its rating means.
    }
}

/// One point a day: where the day ended.
fn daily(line: Vec<(i64, f64)>) -> Vec<(i64, f64)> {
    let mut out: Vec<(i64, f64)> = Vec::new();
    for p in line {
        match out.last_mut() {
            Some(last) if last.0.div_euclid(DAY_MS) == p.0.div_euclid(DAY_MS) => *last = p,
            _ => out.push(p),
        }
    }
    out
}

/// `line` is every rating worth showing, oldest first.
fn view(id: String, name: String, now: (f64, Option<f64>), games: u32, line: Vec<(i64, f64)>, now_ms: i64) -> Strength {
    let then = line.iter().rev().find(|p| p.0 <= now_ms - CHANGE_DAYS * DAY_MS);
    Strength {
        id,
        name,
        rating: now.0,
        rd: now.1,
        games,
        needs: if now.1.is_some() { MIN_GAMES.saturating_sub(games) } else { 0 },
        change: then.map(|t| now.0 - t.1),
        line: daily(line),
    }
}

/// The player's rating against the app's bots, however few the games.
fn against_bots(games: &[&RatedGame], now_ms: i64) -> Option<Strength> {
    let mut g = Glicko::new(START, crate::glicko::MAX_RD);
    let mut line = Vec::new();
    let (mut n, mut last) = (0, None);
    for game in games {
        let (Some(score), Some(opponent)) = (game.result, game.opponent) else { continue };
        let idle = last.map_or(0, |l| game.at_ms - l) as f64 / DAY_MS as f64;
        g = g.decayed(idle / PERIOD_DAYS).update(&[Outcome { rating: f64::from(opponent), rd: BOT_RD, score }], TAU);
        n += 1;
        last = Some(game.at_ms);
        if n >= MIN_GAMES {
            line.push((game.at_ms, g.rating));
        }
    }
    let idle = (now_ms - last?).max(0) as f64 / DAY_MS as f64;
    let rd = g.decayed(idle / PERIOD_DAYS).rd;
    Some(view("bots".into(), "Against the app's bots".into(), (g.rating, Some(rd)), n, line, now_ms))
}

/// Every scale the player has games on: the bots first, then the sites, the
/// one with the most games first.
pub fn scales(games: &[RatedGame], now_ms: i64) -> Vec<Strength> {
    let mut games: Vec<&RatedGame> = games.iter().collect();
    games.sort_by_key(|g| g.at_ms);
    let (bots, own): (Vec<&RatedGame>, Vec<&RatedGame>) = games.into_iter().partition(|g| g.bot);
    let mut sites: BTreeMap<(String, &str), Vec<(i64, f64)>> = BTreeMap::new();
    for g in own {
        let Some(rating) = g.own else { continue };
        let Some(speed) = g.time_control.as_deref().and_then(|t| speed(&g.site, t)) else { continue };
        sites.entry((g.site.clone(), speed)).or_default().push((g.at_ms, f64::from(rating)));
    }
    let mut sites: Vec<Strength> = sites
        .into_iter()
        .filter_map(|((site, speed), line)| {
            let name = format!("{} {speed}", site_name(&site)?);
            Some(view(format!("{site}:{speed}"), name, (line.last()?.1, None), line.len() as u32, line, now_ms))
        })
        .collect();
    sites.sort_by_key(|s| std::cmp::Reverse(s.games));
    against_bots(&bots, now_ms).into_iter().chain(sites).collect()
}

/// The bot to suggest: as strong as the player. Until there are games enough
/// to say, their `puzzles` rating less `above` counts for the missing ones.
pub fn suggested_bot(bots: Option<&Strength>, puzzles: Option<f64>, above: f64) -> i32 {
    let guess = puzzles.map_or(START, |p| p - above);
    let known = bots.map_or(0.0, |b| f64::from(b.games.min(MIN_GAMES)) / f64::from(MIN_GAMES));
    (guess * (1.0 - known) + bots.map_or(0.0, |b| b.rating) * known).round() as i32
}

#[cfg(test)]
mod tests {
    use super::*;

    fn bot(day: i64, opponent: i32, result: f64) -> RatedGame {
        RatedGame {
            at_ms: day * DAY_MS,
            bot: true,
            result: Some(result),
            opponent: Some(opponent),
            ..RatedGame::default()
        }
    }

    fn own(day: i64, site: &str, time: &str, rating: i32) -> RatedGame {
        RatedGame {
            at_ms: day * DAY_MS,
            site: site.into(),
            time_control: Some(time.into()),
            own: Some(rating),
            ..RatedGame::default()
        }
    }

    #[test]
    fn a_strength_is_found_from_games() {
        // Someone of 1500, playing bots around them with the results their
        // strength foretells.
        let me = Glicko::new(1500.0, 50.0);
        let mut owed = 0.0;
        let games: Vec<RatedGame> = (0..60)
            .map(|i| {
                let level = 1300 + (i as i32 % 5) * 100;
                owed += me.expected(f64::from(level), 0.0);
                let score = if owed >= 0.5 { 1.0 } else { 0.0 };
                owed -= score;
                bot(i, level, score)
            })
            .collect();
        let s = &scales(&games, 60 * DAY_MS)[0];
        assert_eq!((s.id.as_str(), s.games, s.needs), ("bots", 60, 0));
        assert!((s.rating - 1500.0).abs() < 60.0, "{}", s.rating);
        assert!(s.rd.unwrap() < 80.0, "{:?}", s.rd);
        assert_eq!(s.line.len(), 51);
        assert_eq!(s.change, None);
        // Months without a game make it less certain, not lower.
        let later = &scales(&games, 460 * DAY_MS)[0];
        assert_eq!(later.rating, s.rating);
        assert!(later.rd > s.rd);
    }

    #[test]
    fn few_games_say_how_many_are_missing() {
        let games: Vec<_> = (0..4).map(|i| bot(i, 1000, 0.0)).collect();
        let s = &scales(&games, 4 * DAY_MS)[0];
        assert_eq!((s.games, s.needs), (4, 6));
        assert!(s.line.is_empty());
        assert!(scales(&[], 0).is_empty());
        // A game without a result, or against a bot of unknown strength.
        assert!(
            scales(
                &[RatedGame { opponent: None, ..bot(0, 0, 1.0) }, RatedGame { result: None, ..bot(0, 900, 0.0) }],
                0
            )
            .is_empty()
        );
    }

    #[test]
    fn the_sites_keep_their_own_ratings() {
        let games = [
            own(0, "chesscom", "600", 1100),
            own(100, "chesscom", "600", 1150),
            own(100, "chesscom", "900+10", 1162),
            own(101, "chesscom", "180+2", 980),
            own(50, "lichess", "300+3", 1400),
            own(51, "lichess", "300+3", 1410),
            own(52, "lichess", "-", 1500),
            own(53, "pgn", "600", 1900),
        ];
        let s = scales(&games, 102 * DAY_MS);
        let short: Vec<_> = s.iter().map(|s| (s.name.as_str(), s.rating, s.games, s.change, s.line.len())).collect();
        assert_eq!(
            short,
            [
                ("Chess.com rapid", 1162.0, 3, Some(62.0), 2),
                ("Lichess blitz", 1410.0, 2, None, 2),
                ("Chess.com blitz", 980.0, 1, None, 1),
            ]
        );
        assert!(s.iter().all(|s| s.rd.is_none() && s.needs == 0));
    }

    #[test]
    fn speeds_are_the_sites_own() {
        for (site, time, want) in [
            ("chesscom", "60", "bullet"),
            ("chesscom", "120+1", "bullet"),
            ("chesscom", "300+5", "blitz"),
            ("chesscom", "600", "rapid"),
            ("chesscom", "1/86400", "daily"),
            ("lichess", "180", "blitz"),
            ("lichess", "300+5", "rapid"),
            ("lichess", "1800", "classical"),
        ] {
            assert_eq!(speed(site, time), Some(want), "{site} {time}");
        }
        assert_eq!(speed("lichess", "-"), None);
    }

    #[test]
    fn suggestions_move_from_puzzles_to_games() {
        assert_eq!(suggested_bot(None, None, 300.0), 1200);
        assert_eq!(suggested_bot(None, Some(1700.0), 300.0), 1400);
        let games: Vec<_> = (0..20).map(|i| bot(i, 1000, f64::from(i as u32 % 2))).collect();
        let few = scales(&games[..5], 0);
        let many = scales(&games, 0);
        let half = suggested_bot(few.first(), Some(1700.0), 300.0);
        assert!((1100..1300).contains(&half), "{half}");
        assert_eq!(suggested_bot(many.first(), Some(1700.0), 300.0), many[0].rating.round() as i32);
    }
}
