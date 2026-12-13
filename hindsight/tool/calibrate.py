#!/usr/bin/env python3
"""Hindsight calibration: fit the Game Rating model and the phase-grade
bands to real games, and write the result into review_config.json.

This is the offline, once-per-release step from section 7 of the design.
The app never runs it. It needs python-chess, numpy and scipy (see
tool/requirements-calibration.txt), a Stockfish binary, and the Dart SDK
(the exporter runs the app's own review code, so the scoring rules used
for fitting are exactly the app's).

Steps (numbers as in the design):

  1. collect-chesscom    Rated games from Chess.com's public API, crawled
                         until every 100-point band of every time class has
                         enough players. Needs --contact (Chess.com asks API
                         clients for a contact address in the User-Agent).
     collect-lichess-db  Optional volume from a Lichess database dump (CC0).
                         Kept on its own rating scale ("lichess").
  2. analyse             Stockfish at the app's quick-pass settings
                         (depth 12, MultiPV 5) on every position.
     export              Runs the app's review on each analysed game
                         (packages/review_core/tool/export_decisions.dart)
                         and writes each player's Game Rating decisions.
  3-5. fit               3: s(R) and c(R) per time control by maximum
                            likelihood, with R = each player's listed rating.
                         4: tempering τ so 80% intervals contain the true
                            rating about 80% of the time on held-out games.
                         5: opponent weight w and prior spread σ0 against
                            the Game Ratings Chess.com displayed (--recorded),
                            plus the phase-grade band edges when the
                            recorded file has phase icons.
  run                    2 to 5 in one go.
  selftest               Checks the Python model against numbers computed
                         by the Dart package, and that fitting recovers known
                         parameters from synthetic games.

Typical use:

  python3 tool/calibrate.py collect-chesscom --seeds seeds.txt \\
      --contact you@example.com --out data/chesscom.jsonl
  python3 tool/calibrate.py run --games data/chesscom.jsonl \\
      --stockfish /usr/local/bin/stockfish --recorded data/recorded.csv \\
      --work data/ --out assets/config/review_config.json

The recorded CSV has a header row and the columns
  url,side,game_rating[,opening,middlegame,endgame]
where url is the Chess.com game URL, side is white or black, game_rating
is the number Chess.com's review showed for that player, and the optional
phase columns hold the phase icon names (brilliant, great, best,
excellent, good, inaccuracy, mistake, blunder, book) or "-".
"""
from __future__ import annotations

import argparse
import copy
import csv
import hashlib
import heapq
import io
import json
import math
import os
import re
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from collections import defaultdict
from datetime import date
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_CONFIG = ROOT / "assets" / "config" / "review_config.json"
DEFAULT_BOOK = ROOT / "assets" / "book" / "book.sqlite"
REVIEW_CORE = ROOT / "packages" / "review_core"

PHASES = ("opening", "middlegame", "endgame")
# Phase icons from worst to best; band edges sit between neighbours.
ICON_ORDER = ("blunder", "mistake", "inaccuracy", "good", "excellent", "best", "great", "brilliant")


def log(*args):
    print(*args, file=sys.stderr, flush=True)


def need(module: str):
    try:
        return __import__(module)
    except ImportError:
        sys.exit(f"This step needs the Python package '{module}': pip install -r tool/requirements-calibration.txt")


def read_jsonl(paths):
    for path in paths:
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                line = line.strip()
                if line:
                    yield json.loads(line)


def stable_fraction(key: str) -> float:
    """A number in [0, 1) fixed by the key, for reproducible splits."""
    return int(hashlib.sha256(key.encode()).hexdigest()[:8], 16) / 2**32


def band_of(rating: int) -> int:
    return rating // 100 * 100


# ---------------------------------------------------------------------------
# Step 1: collection
# ---------------------------------------------------------------------------

class ChessComClient:
    """Serial requests (Chess.com's guidance), backing off on HTTP 429."""

    def __init__(self, contact: str, delay: float):
        self.user_agent = f"HindsightCalibration/1.0 (contact: {contact})"
        self.delay = delay
        self.requests = 0

    def get(self, url: str):
        for attempt in range(5):
            time.sleep(self.delay)
            self.requests += 1
            req = urllib.request.Request(url, headers={"User-Agent": self.user_agent, "Accept": "application/json"})
            try:
                with urllib.request.urlopen(req, timeout=60) as resp:
                    return json.loads(resp.read().decode("utf-8"))
            except urllib.error.HTTPError as e:
                if e.code == 429:
                    wait = 60 * (attempt + 1)
                    log(f"  rate limited; waiting {wait}s")
                    time.sleep(wait)
                    continue
                if e.code in (404, 410):
                    return None
                log(f"  HTTP {e.code} for {url}")
                return None
            except (urllib.error.URLError, TimeoutError) as e:
                log(f"  {e} for {url}; retrying")
                time.sleep(5 * (attempt + 1))
        return None


def cmd_collect_chesscom(args):
    time_classes = args.time_classes.split(",")
    bands = range(band_of(args.min_rating), band_of(args.max_rating) + 1, 100)
    target = {(tc, b): args.per_band for tc in time_classes for b in bands}
    counts = defaultdict(int)
    seen_games = set()
    out_path = Path(args.out)
    if out_path.exists():  # resume
        for g in read_jsonl([out_path]):
            seen_games.add(g["id"])
            for r in (g["whiteElo"], g["blackElo"]):
                counts[(g["timeClass"], band_of(r))] += 1

    def deficit(tc, rating):
        key = (tc, band_of(rating))
        return target.get(key, 0) - counts[key]

    def missing():
        return sum(max(0, t - counts[k]) for k, t in target.items())

    client = ChessComClient(args.contact, args.delay)
    queue = []  # (-priority, order, username)
    order = 0
    for name in Path(args.seeds).read_text().split():
        heapq.heappush(queue, (-10**9, order, name.lower()))
        order += 1
    visited = set()
    with open(out_path, "a", encoding="utf-8") as out:
        while queue and missing() > 0 and len(visited) < args.max_players:
            _, _, user = heapq.heappop(queue)
            if user in visited:
                continue
            visited.add(user)
            archives = client.get(f"https://api.chess.com/pub/player/{user}/games/archives")
            if not archives:
                continue
            kept = 0
            for url in list(reversed(archives.get("archives", [])))[: args.months]:
                month = client.get(url)
                for g in reversed((month or {}).get("games", [])):
                    tc = g.get("time_class")
                    white, black = g.get("white", {}), g.get("black", {})
                    wr, br = white.get("rating"), black.get("rating")
                    gid = "chesscom:" + (g.get("uuid") or g.get("url", ""))
                    if (
                        tc not in time_classes or g.get("rules") != "chess" or not g.get("rated")
                        or not isinstance(wr, int) or not isinstance(br, int) or "pgn" not in g
                        or "[SetUp \"1\"]" in g["pgn"] or gid in seen_games
                    ):
                        continue
                    plies = len(re.findall(r"\d+\.\s", g["pgn"].split("\n\n", 1)[-1]))
                    if plies * 2 < args.min_plies:
                        continue
                    for opp, r in ((white.get("username", ""), wr), (black.get("username", ""), br)):
                        opp = opp.lower()
                        if opp and opp not in visited and deficit(tc, r) > 0:
                            heapq.heappush(queue, (-deficit(tc, r), order, opp))
                            order += 1
                    if deficit(tc, wr) <= 0 and deficit(tc, br) <= 0:
                        continue
                    counts[(tc, band_of(wr))] += 1
                    counts[(tc, band_of(br))] += 1
                    seen_games.add(gid)
                    out.write(json.dumps({
                        "id": gid, "source": "chesscom", "url": g.get("url"), "timeClass": tc,
                        "whiteElo": wr, "blackElo": br, "pgn": g["pgn"],
                    }) + "\n")
                    kept += 1
            out.flush()
            log(f"{user}: kept {kept} games; {missing()} player-games still wanted; "
                f"{len(visited)} players, {client.requests} requests")
    log("done" if missing() == 0 else f"stopped with {missing()} player-games still wanted")


def iter_raw_games(fh):
    buf, in_moves = [], False
    for line in fh:
        if line.startswith("[") and in_moves:
            yield "".join(buf)
            buf, in_moves = [], False
        buf.append(line)
        if line.strip() and not line.startswith("["):
            in_moves = True
    if buf:
        yield "".join(buf)


def lichess_speed(tc: str):
    m = re.fullmatch(r"(\d+)\+(\d+)", tc or "")
    if not m:
        return None
    total = int(m.group(1)) + 40 * int(m.group(2))
    if total < 30:
        return None  # UltraBullet: no app category
    if total < 180:
        return "bullet"
    if total < 480:
        return "blitz"
    if total < 1500:
        return "rapid"
    return "classical"


def cmd_collect_lichess_db(args):
    speeds = args.speeds.split(",")
    bands = range(band_of(args.min_rating), band_of(args.max_rating) + 1, 100)
    target = {(s, b): args.per_band for s in speeds for b in bands}
    counts = defaultdict(int)
    if args.pgn.endswith(".zst"):
        zstandard = need("zstandard")
        raw = zstandard.ZstdDecompressor().stream_reader(open(args.pgn, "rb"))
        fh = io.TextIOWrapper(raw, encoding="utf-8", errors="replace")
    else:
        fh = open(args.pgn, encoding="utf-8", errors="replace")
    header_re = re.compile(r'^\[(\w+) "(.*)"\]\s*$', re.M)
    scanned = kept = 0
    with open(args.out, "w", encoding="utf-8") as out:
        for text in iter_raw_games(fh):
            scanned += 1
            if scanned % 200000 == 0:
                missing = sum(max(0, t - counts[k]) for k, t in target.items())
                log(f"scanned {scanned}, kept {kept}, {missing} player-games still wanted")
                if missing == 0:
                    break
            h = dict(header_re.findall(text))
            if "Rated" not in h.get("Event", "") or h.get("Variant", "Standard") != "Standard" or "FEN" in h:
                continue
            speed = lichess_speed(h.get("TimeControl", ""))
            if speed not in speeds or not h.get("WhiteElo", "").isdigit() or not h.get("BlackElo", "").isdigit():
                continue
            wr, br = int(h["WhiteElo"]), int(h["BlackElo"])
            kw, kb = (speed, band_of(wr)), (speed, band_of(br))
            if counts[kw] >= target.get(kw, 0) and counts[kb] >= target.get(kb, 0):
                continue
            moves = [int(n) for n in re.findall(r"(\d+)\.\s", text.split("\n\n", 1)[-1])]
            if not moves or max(moves) * 2 < args.min_plies:
                continue
            counts[kw] += 1
            counts[kb] += 1
            kept += 1
            site = h.get("Site", "")
            out.write(json.dumps({
                "id": "lichess:" + site.rsplit("/", 1)[-1], "source": "lichess", "url": site,
                "timeClass": speed, "whiteElo": wr, "blackElo": br, "pgn": text.strip() + "\n",
            }) + "\n")
    log(f"kept {kept} of {scanned} games")


# ---------------------------------------------------------------------------
# Step 2: engine analysis
# ---------------------------------------------------------------------------

_engine = None
_settings = None


def _worker_init(stockfish, nnue, hash_mb, depth, multipv):
    global _engine, _settings
    need("chess")
    import chess.engine
    _engine = chess.engine.SimpleEngine.popen_uci(stockfish)
    options = {"Threads": 1, "Hash": hash_mb}
    if nnue:
        options["EvalFile"] = nnue
    _engine.configure({k: v for k, v in options.items() if k in _engine.options})
    _settings = (depth, multipv)


def _eval_json(score):
    w = score.white()
    if w.is_mate():
        return {"mate": w.mate()}
    return {"cp": w.score()}


def _analyse_game(record):
    import chess
    import chess.engine
    import chess.pgn
    depth, multipv = _settings
    game = chess.pgn.read_game(io.StringIO(record["pgn"]))
    if game is None or game.errors:
        return record["id"], None
    board = game.board()
    moves = list(game.mainline_moves())
    quick = []
    key = object()  # a new game for the engine: clears its hash
    for i in range(len(moves) + 1):
        if board.is_checkmate():
            quick.append({"eval": {"mate": 0, "mated": "white" if board.turn else "black"}, "depth": 0, "lines": []})
        elif board.is_stalemate() or board.is_insufficient_material():
            quick.append({"eval": {"cp": 0}, "depth": 0, "lines": []})
        else:
            infos = _engine.analyse(board, chess.engine.Limit(depth=depth), multipv=multipv, game=key)
            lines = [
                {"uci": info["pv"][0].uci(), "eval": _eval_json(info["score"]), "pv": [m.uci() for m in info["pv"][:8]]}
                for info in infos if info.get("pv")
            ]
            if not lines:
                return record["id"], None
            quick.append({"eval": lines[0]["eval"], "depth": infos[0].get("depth", depth), "lines": lines})
        if i < len(moves):
            board.push(moves[i])
    out = dict(record)
    out["analysis"] = {"quick": quick, "full": [None] * len(quick)}
    return record["id"], out


def cmd_analyse(args):
    need("chess")
    import multiprocessing as mp
    done = set()
    if Path(args.out).exists():
        done = {r["id"] for r in read_jsonl([args.out])}
    todo = [g for g in read_jsonl(args.games) if g["id"] not in done]
    if args.limit:
        todo = todo[: args.limit]
    log(f"analysing {len(todo)} games ({len(done)} already done) with {args.workers} engines "
        f"at depth {args.depth}, MultiPV {args.multipv}")
    start = time.time()
    with mp.get_context("spawn").Pool(
        args.workers, initializer=_worker_init,
        initargs=(args.stockfish, args.nnue, args.hash, args.depth, args.multipv),
    ) as pool, open(args.out, "a", encoding="utf-8") as out:
        for n, (gid, result) in enumerate(pool.imap_unordered(_analyse_game, todo), 1):
            if result is None:
                log(f"  skipped {gid} (unreadable PGN or no engine output)")
            else:
                out.write(json.dumps(result) + "\n")
            if n % 25 == 0 or n == len(todo):
                out.flush()
                rate = n / max(1e-9, time.time() - start)
                log(f"  {n}/{len(todo)} games, {rate * 60:.1f} per minute")


# ---------------------------------------------------------------------------
# Export: the app's own review decides which moves score
# ---------------------------------------------------------------------------

def cmd_export(args):
    need("chess")
    import chess.pgn
    epds = set()
    for g in read_jsonl(args.analysed):
        game = chess.pgn.read_game(io.StringIO(g["pgn"]))
        if game is None:
            continue
        board = game.board()
        epds.add(board.epd())
        for move in game.mainline_moves():
            board.push(move)
            epds.add(board.epd())
    games, named = {}, []
    if Path(args.book).exists():
        db = sqlite3.connect(args.book)
        epd_list = sorted(epds)
        for i in range(0, len(epd_list), 500):
            chunk = epd_list[i:i + 500]
            q = f"SELECT epd, games, named FROM positions WHERE epd IN ({','.join('?' * len(chunk))})"
            for epd, n, is_named in db.execute(q, chunk):
                if n:
                    games[epd] = n
                if is_named:
                    named.append(epd)
        log(f"book: {len(games)} of {len(epds)} positions have game counts, {len(named)} on named lines")
    else:
        log(f"warning: no book at {args.book}; no move will count as Book")
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as fh:
        json.dump({"games": games, "named": named}, fh)
        book_json = fh.name
    try:
        with open(args.out, "w", encoding="utf-8") as out:
            proc = subprocess.Popen(
                [args.dart, "run", "tool/export_decisions.dart", str(Path(args.config).resolve()), book_json],
                cwd=REVIEW_CORE, stdin=subprocess.PIPE, stdout=out, text=True,
            )
            for path in args.analysed:
                with open(path, encoding="utf-8") as fh:
                    for line in fh:
                        proc.stdin.write(line)
            proc.stdin.close()
            if proc.wait() != 0:
                sys.exit("export_decisions.dart failed")
    finally:
        os.unlink(book_json)


# ---------------------------------------------------------------------------
# The Game Rating model (a port of packages/review_core/lib/src/game_rating.dart)
# ---------------------------------------------------------------------------

def merged(base: dict, overrides: dict) -> dict:
    out = {k: v for k, v in base.items() if k != "ratingScales"}
    for k, v in overrides.items():
        if isinstance(v, dict) and isinstance(out.get(k), dict) and k != "byTimeControl":
            out[k] = {**out[k], **v}
        else:
            out[k] = v
    return out


def params_for(gr: dict, scale, category) -> dict:
    """GameRatingConfig.forGame: scale tables first, then time control."""
    scales = gr.get("ratingScales") or {}
    if scale in scales:
        o = scales[scale]
        gr = merged(gr, {**o, "byTimeControl": o.get("byTimeControl", {})})
    overrides = (gr.get("byTimeControl") or {}).get(category)
    if category is not None and isinstance(overrides, dict):
        gr = merged(gr, overrides)
        gr.pop("byTimeControl", None)
    return gr


class Model:
    def __init__(self, p: dict):
        s = p["sensitivity"]
        self.a, self.b, self.smin, self.smax = s["intercept"], s["slope"], s["min"], s["max"]
        self.c0, self.c1 = p["consistency"], p.get("consistencySlope", 0.0)
        self.tau, self.lapse = p["tempering"], p["lapseRate"]
        self.p = p
        self.grid = None

    def grid_ratings(self):
        np = need("numpy")
        if self.grid is None:
            self.grid = np.arange(self.p["gridMin"], self.p["gridMax"] + 1e-9, self.p["gridStep"], dtype=float)
        return self.grid


def log_probs(D, P, R, a, b, c0, c1, lapse, smin, smax, iterations=50):
    """ln p(played candidate) for each decision.

    D: (m, K) candidate losses δ, NaN-padded; P: (m,) played index;
    R: (m,) ratings. Mirrors GameRatingEstimator.logProbability.
    """
    np = need("numpy")
    s = np.clip(a + b * R, smin, smax)[:, None]
    c = np.maximum(0.05, c0 + c1 * R)[:, None]
    valid = ~np.isnan(D)
    Dz = np.where(valid, D, 0.0)
    pos = Dz > 0
    with np.errstate(over="ignore", invalid="ignore", divide="ignore"):
        x = np.where(pos, (np.where(pos, Dz, 1.0) / s) ** c, 0.0)
        e = np.where(pos, np.exp(np.minimum(x, 700.0)), 1.0)
    n = valid.sum(axis=1)
    lo = -np.log(n) - 1e-9
    hi = np.zeros_like(lo)
    for _ in range(iterations):
        mid = (lo + hi) / 2
        total = np.where(valid, np.exp(mid[:, None] * e), 0.0).sum(axis=1)
        above = total > 1
        hi = np.where(above, mid, hi)
        lo = np.where(above, lo, mid)
    t = (lo + hi) / 2
    pm = np.exp(t * e[np.arange(len(P)), P])
    p = (1 - lapse) * pm + lapse / n
    return np.log(np.maximum(p, 1e-300))


def pack(decisions):
    """Decision dicts → (D, P) arrays."""
    np = need("numpy")
    k = max((len(d["deltas"]) for d in decisions), default=1)
    D = np.full((len(decisions), k), np.nan)
    P = np.zeros(len(decisions), dtype=int)
    for i, d in enumerate(decisions):
        D[i, : len(d["deltas"])] = d["deltas"]
        P[i] = d["played"]
    return D, P


def grid_logp(model: Model, D, P, chunk=4000):
    """ln p of each decision at every grid rating: (m, G)."""
    np = need("numpy")
    grid = model.grid_ratings()
    g = len(grid)
    out = np.zeros((len(P), g))
    for i in range(0, len(P), chunk):
        d, p = D[i:i + chunk], P[i:i + chunk]
        lp = log_probs(np.repeat(d, g, axis=0), np.repeat(p, g), np.tile(grid, len(p)),
                       model.a, model.b, model.c0, model.c1, model.lapse, model.smin, model.smax)
        out[i:i + chunk] = lp.reshape(len(p), g)
    return out


def grid_loglik(model: Model, D, P, owner, n_owners):
    """Σ ln p over each owner's decisions, at every grid rating: (n_owners, G).
    Untempered; multiply by τ."""
    np = need("numpy")
    out = np.zeros((n_owners, len(model.grid_ratings())))
    if len(P):
        np.add.at(out, np.asarray(owner), grid_logp(model, D, P))
    return out


def posterior(model: Model, ll_row, tau, mean, sigma, interval):
    """Posterior mean and central interval, as GameRatingEstimator.estimate."""
    np = need("numpy")
    grid = model.grid_ratings()
    logpost = -((grid - mean) ** 2) / (2 * sigma * sigma) + tau * ll_row
    w = np.exp(logpost - logpost.max())
    post = w / w.sum()
    m = float((grid * post).sum())
    tail = (1 - interval) / 2
    step = model.p["gridStep"]

    def quantile(q):
        cdf = 0.0
        for i, pi in enumerate(post):
            nxt = cdf + pi
            if nxt >= q:
                frac = 0.0 if pi == 0 else (q - cdf) / pi
                return float(min(max(grid[i] - step / 2 + frac * step, grid[0]), grid[-1]))
            cdf = nxt
        return float(grid[-1])

    return m, quantile(tail), quantile(1 - tail)


def prior_for(p: dict, own, opponent, w=None, sigma0=None):
    w = p["opponentWeight"] if w is None else w
    sigma0 = p["priorSigma"] if sigma0 is None else sigma0
    if own is not None and opponent is not None:
        sigma = p["largeGapSigma"] if abs(own - opponent) > p["largeGap"] else sigma0
        return w * opponent + (1 - w) * own, sigma
    known = own if own is not None else opponent
    if known is not None:
        return float(known), sigma0
    return p["noRatingMean"], p["noRatingSigma"]


def game_key(url):
    """Chess.com game URLs in any spelling → "live/123"; others unchanged."""
    if not url:
        return None
    m = re.search(r"/game/(live|daily)/(\d+)", url)
    return f"{m.group(1)}/{m.group(2)}" if m else url.strip().rstrip("/")


def deep_update(base: dict, overrides: dict) -> dict:
    out = dict(base)
    for k, v in overrides.items():
        out[k] = deep_update(out[k], v) if isinstance(v, dict) and isinstance(out.get(k), dict) else v
    return out


def round_to(v, step):
    return int(math.floor(v / step + 0.5)) * step


# ---------------------------------------------------------------------------
# Steps 3-5: fitting
# ---------------------------------------------------------------------------

def fit_sensitivity(decisions, ratings, start: Model, fit_consistency_slope: bool):
    """Maximum likelihood for s(R) and c(R) with R = the listed rating.
    Parametrised by s and c at R = 1000 and 2500, which keeps the
    optimiser well scaled."""
    np = need("numpy")
    optimize = need("scipy.optimize")
    import scipy.optimize  # noqa: F401
    D, P = pack(decisions)
    R = np.asarray(ratings, dtype=float)

    def unpack(x):
        s1, s2, c1, c2 = x
        b = (s2 - s1) / 1500.0
        a = s1 - 1000.0 * b
        cs = (c2 - c1) / 1500.0 if fit_consistency_slope else 0.0
        c0 = c1 - 1000.0 * cs
        return a, b, c0, cs

    def nll(x):
        a, b, c0, cs = unpack(x)
        return -log_probs(D, P, R, a, b, c0, cs, start.lapse, start.smin, start.smax).sum()

    s = lambda r: min(max(start.a + start.b * r, start.smin), start.smax)  # noqa: E731
    c = lambda r: max(0.05, start.c0 + start.c1 * r)  # noqa: E731
    # s is clamped to [min, max] in the app, so anchors outside that range
    # leave the likelihood flat; keep the search inside it.
    bounds = [(start.smin, start.smax)] * 2 + [(0.1, 1.5)] * 2
    x0 = [min(max(v, lo), hi) for v, (lo, hi) in zip([s(1000), s(2500), c(1000), c(2500)], bounds)]
    if not fit_consistency_slope:
        x0[3] = x0[2]
    before = nll(x0)
    res = scipy.optimize.minimize(nll, x0, method="Nelder-Mead", bounds=bounds,
                                  options={"xatol": 1e-4, "fatol": 1e-3, "maxiter": 1500})
    a, b, c0, cs = unpack(res.x)
    return {"a": a, "b": b, "c0": c0, "c1": cs, "nllBefore": before, "nll": float(res.fun), "decisions": len(P)}


def coverage(model: Model, ll, truth, tau, interval, prior):
    hits = 0
    for row, t in zip(ll, truth):
        _, lo, hi = posterior(model, row, tau, prior[0], prior[1], interval)
        hits += lo <= t <= hi
    return hits / max(1, len(truth))


def fit_tempering(model: Model, ll, truth, interval, prior):
    """τ where the held-out coverage of the interval crosses its nominal
    level from above. Coverage is not monotone in τ (as τ → 0 the prior
    alone sets it), so scan a grid first, then bisect on the falling side."""
    np = need("numpy")
    taus = np.geomspace(0.02, 3.0, 30)
    covs = [coverage(model, ll, truth, t, interval, prior) for t in taus]
    above = [i for i, c in enumerate(covs) if c >= interval]
    if not above:
        return float(taus[int(np.argmax(covs))])
    i = above[-1]
    if i == len(taus) - 1:
        return float(taus[-1])
    lo, hi = float(taus[i]), float(taus[i + 1])
    for _ in range(12):
        mid = (lo + hi) / 2
        if coverage(model, ll, truth, mid, interval, prior) >= interval:
            lo = mid
        else:
            hi = mid
    return (lo + hi) / 2


def fit_band_edges(samples, bands, min_samples):
    """Ordinal thresholds between neighbouring phase icons that misclassify
    the fewest recorded phases. samples: [(delta, icon_index, has_brilliant)]."""
    current = {b["icon"]: b.get("minDelta") for b in bands}
    edges = {}
    for j in range(len(ICON_ORDER) - 1):
        upper_icon = ICON_ORDER[j + 1]
        pool = samples if upper_icon != "brilliant" else [s for s in samples if s[2]]
        lower = sorted(d for d, k, _ in pool if k <= j)
        upper = sorted(d for d, k, _ in pool if k > j)
        if len(lower) < min_samples or len(upper) < min_samples:
            edges[upper_icon] = current.get(upper_icon)
            continue
        values = sorted(set(lower + upper))
        cuts = [(values[i] + values[i + 1]) / 2 for i in range(len(values) - 1)] or values
        best, best_err = None, None
        import bisect
        for cut in cuts:
            err = (len(lower) - bisect.bisect_left(lower, cut)) + bisect.bisect_left(upper, cut)
            if best_err is None or err < best_err:
                best, best_err = cut, err
        edges[upper_icon] = round(best / 5) * 5
    # Keep the bands in order.
    previous = -math.inf
    for icon in ICON_ORDER[1:]:
        if edges[icon] is not None:
            edges[icon] = max(edges[icon], previous)
            previous = edges[icon]
    out = []
    for b in bands:
        nb = dict(b)
        if b.get("minDelta") is not None:
            nb["minDelta"] = edges.get(b["icon"], b["minDelta"])
        out.append(nb)
    return out


def icon_for(delta, has_brilliant, bands):
    for b in bands:
        if b.get("minDelta") is None or delta >= b["minDelta"]:
            if b.get("requiresBrilliant") and not has_brilliant:
                continue
            return b["icon"]
    return bands[-1]["icon"]


def cmd_fit(args):
    np = need("numpy")
    config = json.loads(Path(args.config).read_text())
    gr = config["gameRating"]
    records = [r for r in read_jsonl(args.decisions)]
    for r in records:
        r["scale"] = r.get("scale") or "chesscom"
    log(f"{len(records)} players from {len({r['id'] for r in records})} games")

    # Parity: the Python model must reproduce the app's Game Rating.
    diffs = []
    for r in records[: args.parity_sample]:
        if r.get("gameRating") is None:
            continue
        p = params_for(gr, r["scale"], r.get("timeControl"))
        m = Model(p)
        D, P = pack(r["decisions"])
        ll = grid_loglik(m, D, P, np.zeros(len(P), dtype=int), 1)[0]
        mean, sigma = prior_for(p, r.get("rating"), r.get("opponentRating"))
        diffs.append(abs(posterior(m, ll, m.tau, mean, sigma, p["interval"])[0] - r["gameRating"]))
    if diffs:
        log(f"parity with the app on {len(diffs)} players: max |Δ| = {max(diffs):.3f} rating points")
        if max(diffs) > 1.0:
            sys.exit("The Python model disagrees with the Dart package; fix the port before fitting.")

    for r in records:
        r["holdout"] = stable_fraction(r["id"]) < args.holdout

    new_gr = copy.deepcopy(gr)

    report = {"date": date.today().isoformat(), "players": len(records), "groups": {}}
    groups = defaultdict(list)
    for r in records:
        if r.get("rating") is not None and r["decisions"]:
            groups[(r["scale"], r.get("timeControl"))].append(r)

    def fit_group(rows, start_params, label):
        train = [r for r in rows if not r["holdout"]]
        decisions, ratings = [], []
        for r in train:
            decisions += r["decisions"]
            ratings += [r["rating"]] * len(r["decisions"])
        if len(decisions) > args.max_decisions:
            idx = np.random.default_rng(1).choice(len(decisions), args.max_decisions, replace=False)
            decisions = [decisions[i] for i in idx]
            ratings = [ratings[i] for i in idx]
        if len(decisions) < args.min_decisions:
            log(f"{label}: {len(decisions)} decisions, too few to fit; keeping the defaults")
            return None
        start = Model(start_params)
        res = fit_sensitivity(decisions, ratings, start, not args.constant_consistency)
        log(f"{label}: {res['decisions']} decisions, mean -ln p {res['nllBefore'] / res['decisions']:.4f} → "
            f"{res['nll'] / res['decisions']:.4f}")
        fitted = merged(start_params, {
            "sensitivity": {"intercept": res["a"], "slope": res["b"]},
            "consistency": res["c0"], "consistencySlope": res["c1"],
        })
        # Step 4: tempering, on held-out players.
        test = [r for r in rows if r["holdout"] and len(r["decisions"]) >= fitted["minScoringMoves"]]
        tau = None
        if len(test) >= args.min_holdout:
            m = Model(fitted)
            D, P = pack([d for r in test for d in r["decisions"]])
            owner = np.concatenate([np.full(len(r["decisions"]), i) for i, r in enumerate(test)])
            ll = grid_loglik(m, D, P, owner, len(test))
            prior = (fitted["noRatingMean"], fitted["noRatingSigma"])
            truth = [r["rating"] for r in test]
            tau = fit_tempering(m, ll, truth, fitted["interval"], prior)
            cov = coverage(m, ll, truth, tau, fitted["interval"], prior)
            log(f"{label}: τ = {tau:.3f} ({cov:.1%} of {len(test)} held-out players inside the "
                f"{fitted['interval']:.0%} interval)")
        else:
            log(f"{label}: {len(test)} held-out players, too few to fit τ; keeping τ = {fitted['tempering']}")
        report["groups"][label] = {
            "decisions": res["decisions"], "meanNllBefore": res["nllBefore"] / res["decisions"],
            "meanNll": res["nll"] / res["decisions"], "tempering": tau, "heldOutPlayers": len(test),
        }
        values = {
            "sensitivity": {"intercept": round(res["a"], 5), "slope": round(res["b"], 8)},
            "consistency": round(res["c0"], 4), "consistencySlope": round(res["c1"], 8),
        }
        if tau is not None:
            values["tempering"] = round(tau, 3)
        return values

    for scale in sorted({s for s, _ in groups}):
        rows = [r for (s, _), rs in groups.items() if s == scale for r in rs]
        pooled = fit_group(rows, params_for(gr, scale, None), f"{scale}/all")
        base = merged(params_for(gr, scale, None), pooled or {})
        table = {}
        for (s, tc), rs in sorted(groups.items(), key=lambda kv: str(kv[0])):
            if s != scale or tc is None:
                continue
            values = fit_group(rs, base, f"{scale}/{tc}")
            if values:
                table[tc] = values
        if scale == "chesscom":
            new_gr = deep_update(new_gr, pooled or {})
            new_gr["byTimeControl"] = table
        else:
            new_gr.setdefault("ratingScales", {})[scale] = {**(pooled or {}), "byTimeControl": table}

    # Step 5: w and σ0 against Chess.com's displayed Game Ratings.
    if args.recorded:
        by_key = {(game_key(r.get("url")), r["side"]): r for r in records}
        rows, missing = [], 0
        with open(args.recorded, newline="", encoding="utf-8") as fh:
            for row in csv.DictReader(fh):
                r = by_key.get((game_key(row["url"]), row["side"].strip().lower()))
                if r is None:
                    missing += 1
                    continue
                rows.append((r, float(row["game_rating"]), row))
        log(f"recorded Game Ratings: {len(rows)} matched, {missing} not among the exported games")
        rows = [x for x in rows if len(x[0]["decisions"]) >= new_gr["minScoringMoves"]]
        if rows:
            cache = []
            for r, target, row in rows:
                p = params_for(new_gr, r["scale"], r.get("timeControl"))
                m = Model(p)
                D, P = pack(r["decisions"])
                phases = np.array([PHASES.index(d["phase"]) for d in r["decisions"]])
                ll_moves = grid_logp(m, D, P)
                cache.append((r, target, row, p, m, ll_moves, phases))
            held = [stable_fraction(game_key(c[0].get("url")) or c[0]["id"]) < args.recorded_holdout for c in cache]
            fit_rows = [c for c, h in zip(cache, held) if not h]
            test_rows = [c for c, h in zip(cache, held) if h]

            def mae(rows_, w, sigma0):
                errs = []
                for r, target, _, p, m, ll_moves, _ in rows_:
                    mean, sigma = prior_for(p, r.get("rating"), r.get("opponentRating"), w, sigma0)
                    est = posterior(m, ll_moves.sum(axis=0), m.tau, mean, sigma, p["interval"])[0]
                    errs.append(abs(round_to(est, p["roundTo"]) - target))
                return sum(errs) / max(1, len(errs))

            before = mae(cache, None, None)
            best = None
            for w in np.arange(0.0, 1.0001, 0.05):
                for sigma0 in range(100, 801, 25):
                    e = mae(fit_rows, float(w), float(sigma0))
                    if best is None or e < best[0]:
                        best = (e, float(w), float(sigma0))
            _, w, sigma0 = best
            new_gr["opponentWeight"] = round(w, 2)
            new_gr["priorSigma"] = sigma0
            test_mae = mae(test_rows, w, sigma0) if test_rows else None
            log(f"w = {w:.2f}, σ0 = {sigma0:.0f}: MAE {before:.0f} → {best[0]:.0f} on {len(fit_rows)} fitting players"
                + (f", {test_mae:.0f} on {len(test_rows)} held-out players (target ≤ 150)" if test_mae is not None else ""))
            report["recorded"] = {"players": len(cache), "maeBefore": before, "maeFit": best[0],
                                  "maeHeldOut": test_mae, "heldOutPlayers": len(test_rows)}

            # Phase-grade band edges against Chess.com's phase icons.
            pg = config["phaseGrades"]
            samples = []
            for r, _, row, p, m, ll_moves, phases in cache:
                mean, sigma = prior_for(p, r.get("rating"), r.get("opponentRating"), w, sigma0)
                game_mean = posterior(m, ll_moves.sum(axis=0), m.tau, mean, sigma, p["interval"])[0]
                listed = r.get("rating")
                for k, phase in enumerate(PHASES):
                    icon = (row.get(phase) or "").strip().lower()
                    flags = r["phases"][phase]
                    mask = phases == k
                    if (icon not in ICON_ORDER or not flags["present"] or flags["allBook"]
                            or flags["blunder"] or flags["collapse"] or mask.sum() < pg["minScoringMoves"]):
                        continue
                    perf = posterior(m, ll_moves[mask].sum(axis=0), m.tau, game_mean,
                                     pg["performancePriorSigma"], p["interval"])[0]
                    base = listed if listed is not None else game_mean
                    samples.append((perf - base, ICON_ORDER.index(icon), flags["brilliant"]))
            if samples:
                old_hits = sum(icon_for(d, b, pg["bands"]) == ICON_ORDER[k] for d, k, b in samples)
                bands = fit_band_edges(samples, pg["bands"], args.min_band_samples)
                new_hits = sum(icon_for(d, b, bands) == ICON_ORDER[k] for d, k, b in samples)
                log(f"phase icons: {len(samples)} phases; agreement {old_hits / len(samples):.0%} → "
                    f"{new_hits / len(samples):.0%}")
                config["phaseGrades"]["bands"] = bands
                report["phaseIcons"] = {"phases": len(samples), "agreementBefore": old_hits / len(samples),
                                        "agreementAfter": new_hits / len(samples)}

    config["gameRating"] = new_gr
    config["version"] = int(config.get("version", 0)) + 1  # cached reviews are recomputed
    config["_calibration"] = report
    Path(args.out).write_text(json.dumps(config, indent=2, ensure_ascii=False) + "\n")
    log(f"wrote {args.out} (config version {config['version']})")


# ---------------------------------------------------------------------------
# run, selftest
# ---------------------------------------------------------------------------

def cmd_run(args):
    work = Path(args.work)
    work.mkdir(parents=True, exist_ok=True)
    analysed = work / "analysed.jsonl"
    decisions = work / "decisions.jsonl"
    cmd_analyse(argparse.Namespace(games=args.games, stockfish=args.stockfish, nnue=args.nnue, out=str(analysed),
                                   workers=args.workers, depth=args.depth, multipv=args.multipv, hash=args.hash,
                                   limit=None))
    cmd_export(argparse.Namespace(analysed=[str(analysed)], book=args.book, config=args.config,
                                  out=str(decisions), dart=args.dart))
    fit_args = {k: getattr(args, k) for k in FIT_DEFAULTS}
    cmd_fit(argparse.Namespace(decisions=[str(decisions)], config=args.config, out=args.out, **fit_args))


# Values computed by packages/review_core (GameRatingEstimator) for the
# parameters in SELFTEST_PARAMS: ln p at three ratings, and two estimates.
SELFTEST_PARAMS = {
    "gridMin": 100, "gridMax": 3200, "gridStep": 25,
    "sensitivity": {"intercept": 0.296, "slope": -0.00008, "min": 0.05, "max": 0.3},
    "consistency": 0.5, "tempering": 0.5, "lapseRate": 0.02, "opponentWeight": 0.6, "priorSigma": 300,
    "noRatingMean": 1500, "noRatingSigma": 600, "largeGap": 400, "largeGapSigma": 450, "interval": 0.8,
}
SELFTEST_MOVES = [([0, 0.3, 0.5], 1), ([0, 0.1], 0), ([0, 0.8, 1.2, 2.0], 3),
                  ([0, 0.05, 0.07, 0.4, 0.9, 1.5], 2), ([0, 0.0, 0.2], 1), ([0], 0)]
SELFTEST_LOGP = {
    600: [-1.4222747581685935, -0.5004381041253748, -4.444736988631213, -1.4273620835185832, -0.8367569735558181, 0.0],
    1500: [-1.4912785387776797, -0.4693702840836224, -5.04324035775257, -1.4514884103955226, -0.8023821810082348, 0.0],
    2400: [-1.6317434438630984, -0.4142102815171474, -5.295048929643499, -1.527068507955667, -0.7511395017106779, 0.0],
}
SELFTEST_ESTIMATES = [((1500, 300), (1472.7812568256506, 1085.5705214992602, 1860.7429888836002)),
                      ("own900_opp1500", (1204.0043985828174, 631.1736295416686, 1780.2452506656803))]


def synthetic(rng, truth, players, per):
    """Players with ratings drawn from N(1600, 450) and `per` decisions each,
    the played move sampled from the model with the `truth` parameters."""
    np = need("numpy")
    ratings_p = np.clip(rng.normal(1600, 450, players), 300, 3000)
    ratings = np.repeat(ratings_p, per)
    m_total = players * per
    ks = rng.integers(2, 7, m_total)
    D = np.full((m_total, 6), np.nan)
    for i, k in enumerate(ks):
        D[i, :k] = np.concatenate([[0.0], np.cumsum(rng.exponential(0.12, k - 1))])
    probs = np.stack([
        np.exp(log_probs(D, np.full(m_total, j), ratings, truth["a"], truth["b"], truth["c0"], truth["c1"],
                         0.02, 0.05, 0.3)) for j in range(6)
    ], axis=1)
    probs = np.where(np.isnan(D), 0.0, probs)
    probs /= probs.sum(axis=1, keepdims=True)
    played = (probs.cumsum(axis=1) < rng.random(m_total)[:, None]).sum(axis=1)
    return ratings_p, D, played


def cmd_selftest(args):
    np = need("numpy")
    m = Model(SELFTEST_PARAMS)
    decisions = [{"deltas": d, "played": p} for d, p in SELFTEST_MOVES]
    D, P = pack(decisions)
    worst = 0.0
    for r, expected in SELFTEST_LOGP.items():
        got = log_probs(D, P, np.full(len(P), float(r)), m.a, m.b, m.c0, m.c1, m.lapse, m.smin, m.smax)
        worst = max(worst, float(np.max(np.abs(got - np.array(expected)))))
    ll = grid_loglik(m, D, P, np.zeros(len(P), dtype=int), 1)[0]
    for prior, expected in SELFTEST_ESTIMATES:
        mean, sigma = prior if prior != "own900_opp1500" else prior_for(SELFTEST_PARAMS, 900, 1500)
        got = posterior(m, ll, m.tau, mean, sigma, 0.8)
        worst = max(worst, max(abs(g - e) for g, e in zip(got, expected)) / 1000)
    print(f"parity with the Dart model: max error {worst:.2e}")
    assert worst < 1e-6, "the Python model disagrees with game_rating.dart"

    # Synthetic recovery: decisions drawn from known parameters.
    rng = np.random.default_rng(7)
    truth = {"a": 0.27, "b": -0.00007, "c0": 0.55, "c1": 0.0}
    players = 2000 if not args.quick else 600
    ratings_p, D, played = synthetic(rng, truth, players, 25)
    ks = (~np.isnan(D)).sum(axis=1)
    decisions = [{"deltas": D[i, :ks[i]].tolist(), "played": int(played[i])} for i in range(len(played))]
    ratings = np.repeat(ratings_p, 25).tolist()
    start = Model(SELFTEST_PARAMS)
    res = fit_sensitivity(decisions, ratings, start, fit_consistency_slope=False)
    s_true = [min(max(truth["a"] + truth["b"] * r, 0.05), 0.3) for r in (1000, 2500)]
    s_fit = [min(max(res["a"] + res["b"] * r, 0.05), 0.3) for r in (1000, 2500)]
    print(f"s(1000), s(2500): true {s_true[0]:.3f}, {s_true[1]:.3f}; fitted {s_fit[0]:.3f}, {s_fit[1]:.3f}")
    print(f"c: true {truth['c0']:.3f}; fitted {res['c0']:.3f}")
    assert all(abs(f - t) / t < 0.15 for f, t in zip(s_fit, s_true)), "sensitivity not recovered"
    assert abs(res["c0"] - truth["c0"]) < 0.08, "consistency not recovered"

    # Tempering: independent moves need none (τ ≈ 1); counting every move
    # twice, the crudest form of correlated moves, needs τ ≈ 1/2. Long
    # synthetic games, so the likelihood rather than the prior sets the
    # interval width.
    fitted = merged(SELFTEST_PARAMS, {"sensitivity": {"intercept": res["a"], "slope": res["b"]},
                                      "consistency": res["c0"]})
    fm = Model(fitted)
    n_test, per_test = (400, 120) if not args.quick else (200, 120)
    rt, Dt, Pt = synthetic(rng, truth, n_test, per_test)
    ll = grid_loglik(fm, Dt, Pt, np.repeat(np.arange(n_test), per_test), n_test)
    tau = fit_tempering(fm, ll, rt.tolist(), 0.8, (1600.0, 450.0))
    tau2 = fit_tempering(fm, 2 * ll, rt.tolist(), 0.8, (1600.0, 450.0))
    print(f"tempering: independent moves τ = {tau:.2f} (expected near 1); "
          f"every move counted twice τ = {tau2:.2f} (expected near {tau / 2:.2f})")
    assert 0.7 < tau < 1.45, "tempering fit is off"
    assert 0.35 < tau2 / tau < 0.65, "tempering does not respond to correlated moves"
    print("selftest passed")


FIT_DEFAULTS = {
    "recorded": None, "holdout": 0.2, "recorded_holdout": 0.5, "min_decisions": 2000, "min_holdout": 100,
    "max_decisions": 400000, "constant_consistency": False, "min_band_samples": 10, "parity_sample": 300,
}


def add_fit_options(p):
    p.add_argument("--recorded", help="CSV of Game Ratings (and phase icons) Chess.com displayed")
    p.add_argument("--holdout", type=float, default=FIT_DEFAULTS["holdout"],
                   help="share of games held out for fitting τ (default 0.2)")
    p.add_argument("--recorded-holdout", type=float, default=FIT_DEFAULTS["recorded_holdout"],
                   help="share of recorded players held out to report MAE (default 0.5)")
    p.add_argument("--min-decisions", type=int, default=FIT_DEFAULTS["min_decisions"])
    p.add_argument("--min-holdout", type=int, default=FIT_DEFAULTS["min_holdout"])
    p.add_argument("--max-decisions", type=int, default=FIT_DEFAULTS["max_decisions"],
                   help="subsample larger groups to this many decisions when fitting s and c")
    p.add_argument("--constant-consistency", action="store_true", help="fit one c for all ratings")
    p.add_argument("--min-band-samples", type=int, default=FIT_DEFAULTS["min_band_samples"])
    p.add_argument("--parity-sample", type=int, default=FIT_DEFAULTS["parity_sample"])


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("collect-chesscom", help="step 1: rated games from Chess.com's public API")
    p.add_argument("--seeds", required=True, help="file of Chess.com usernames to start the crawl from")
    p.add_argument("--contact", required=True, help="your contact email, sent in the User-Agent")
    p.add_argument("--out", required=True)
    p.add_argument("--per-band", type=int, default=40, help="player-games wanted per time class and band")
    p.add_argument("--min-rating", type=int, default=100)
    p.add_argument("--max-rating", type=int, default=2900)
    p.add_argument("--time-classes", default="bullet,blitz,rapid,daily")
    p.add_argument("--months", type=int, default=2, help="newest monthly archives to read per player")
    p.add_argument("--max-players", type=int, default=5000)
    p.add_argument("--min-plies", type=int, default=20)
    p.add_argument("--delay", type=float, default=0.3, help="seconds between requests")
    p.set_defaults(func=cmd_collect_chesscom)

    p = sub.add_parser("collect-lichess-db", help="step 1 (optional): games from a Lichess database dump")
    p.add_argument("--pgn", required=True, help="lichess_db_standard_rated_YYYY-MM.pgn[.zst]")
    p.add_argument("--out", required=True)
    p.add_argument("--per-band", type=int, default=40)
    p.add_argument("--min-rating", type=int, default=600)
    p.add_argument("--max-rating", type=int, default=3000)
    p.add_argument("--speeds", default="bullet,blitz,rapid,classical")
    p.add_argument("--min-plies", type=int, default=20)
    p.set_defaults(func=cmd_collect_lichess_db)

    def engine_options(p):
        p.add_argument("--stockfish", required=True, help="path to a Stockfish binary")
        p.add_argument("--nnue", help="NNUE file, if the binary has no embedded network (EvalFile)")
        p.add_argument("--workers", type=int, default=max(1, (os.cpu_count() or 2) - 1))
        p.add_argument("--depth", type=int, default=12, help="the app's quick pass uses 12")
        p.add_argument("--multipv", type=int, default=5, help="the app's quick pass uses 5")
        p.add_argument("--hash", type=int, default=64)

    p = sub.add_parser("analyse", help="step 2: Stockfish on every position")
    p.add_argument("--games", nargs="+", required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--limit", type=int)
    engine_options(p)
    p.set_defaults(func=cmd_analyse)

    p = sub.add_parser("export", help="run the app's review and export Game Rating decisions")
    p.add_argument("--analysed", nargs="+", required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--book", default=str(DEFAULT_BOOK))
    p.add_argument("--config", default=str(DEFAULT_CONFIG))
    p.add_argument("--dart", default="dart")
    p.set_defaults(func=cmd_export)

    p = sub.add_parser("fit", help="steps 3-5: fit and write the config")
    p.add_argument("--decisions", nargs="+", required=True)
    p.add_argument("--config", default=str(DEFAULT_CONFIG))
    p.add_argument("--out", required=True, help="where to write the fitted config (may be --config itself)")
    add_fit_options(p)
    p.set_defaults(func=cmd_fit)

    p = sub.add_parser("run", help="steps 2-5 in one go")
    p.add_argument("--games", nargs="+", required=True)
    p.add_argument("--work", required=True, help="directory for intermediate files")
    p.add_argument("--config", default=str(DEFAULT_CONFIG))
    p.add_argument("--book", default=str(DEFAULT_BOOK))
    p.add_argument("--dart", default="dart")
    p.add_argument("--out", required=True)
    engine_options(p)
    add_fit_options(p)
    p.set_defaults(func=cmd_run)

    p = sub.add_parser("selftest", help="check the model port and the fitter")
    p.add_argument("--quick", action="store_true")
    p.set_defaults(func=cmd_selftest)

    args = ap.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
