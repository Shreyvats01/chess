"""Reference outputs of a Maia-3 ONNX model, for the Rust runtime's tests.

    python golden_maia3.py <maia3-*.fp16.onnx> <fixtures dir> <out.json>

The models are published with fp16 weights and an fp16 graph. The app widens
them to fp32 when it loads them (fp16 arithmetic is slow on most CPUs), so the
reference is computed the same way: the graph is widened to fp32 here and run
by ONNX Runtime. Each case records the top raw logits, the value head, and the
five most likely legal moves after the softmax over legal moves only.

Encoding (established by experiment on the fixture games, see
docs/coach-architecture.md, "The Mind"): 64 square tokens a1..h8 with 12
planes (side to move's P N B R Q K, then the opponent's), ranks mirrored when
Black is to move; move index from*64+to in that frame, promotions at
4096 + from_file*32 + to_file*4 + (Q R B N).
"""
import glob, json, sys

import chess, chess.pgn, numpy as np, onnx, onnxruntime as ort
from onnx import TensorProto as T, numpy_helper


def widen(model):
    def tensor(t):
        if t.data_type == T.FLOAT16:
            t.CopyFrom(numpy_helper.from_array(numpy_helper.to_array(t).astype(np.float32), t.name))
    g = model.graph
    for t in g.initializer:
        tensor(t)
    for n in g.node:
        for a in n.attribute:
            if a.name == 'to' and a.i == T.FLOAT16:
                a.i = T.FLOAT
            if a.type == onnx.AttributeProto.TENSOR:
                tensor(a.t)
    for vi in list(g.value_info) + list(g.input) + list(g.output):
        if vi.type.tensor_type.elem_type == T.FLOAT16:
            vi.type.tensor_type.elem_type = T.FLOAT
    onnx.checker.check_model(model)
    return model


def encode(board):
    flip = 56 if board.turn == chess.BLACK else 0
    x = np.zeros((64, 12), np.float32)
    for sq, pc in board.piece_map().items():
        x[sq ^ flip, (0 if pc.color == board.turn else 6) + 'PNBRQK'.index(pc.symbol().upper())] = 1
    return x


def index(board, m):
    flip = 56 if board.turn == chess.BLACK else 0
    f, t = m.from_square ^ flip, m.to_square ^ flip
    if m.promotion:
        return 4096 + (f - 48) * 32 + (t - 56) * 4 + 'QRBN'.index(chess.piece_symbol(m.promotion).upper())
    return f * 64 + t


def positions(fixtures):
    fens = ["rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
            "rnbqkb1r/pppp1ppp/5n2/4p3/2B1P3/5N2/PPPP1PPP/RNBQK2R b KQkq - 3 3",
            "r7/4k1P1/7q/8/8/8/8/1K6 w - - 0 1", "8/8/8/8/8/1k6/p7/2K5 b - - 0 1",
            "4k3/8/8/8/8/8/3Q4/4K3 w - - 0 1", "8/8/8/4k3/8/8/8/4K3 w - - 0 1"]
    for path in sorted(glob.glob(fixtures + '/*.pgn')):
        with open(path) as f:
            game = chess.pgn.read_game(f)
            board = game.board()
            for i, mv in enumerate(game.mainline_moves()):
                if i % 9 == 4:
                    fens.append(board.fen())
                board.push(mv)
    return fens[:30]


def main(model_path, fixtures, out):
    o = ort.SessionOptions()
    # ORT_ENABLE_ALL crashes on this graph in onnxruntime 1.32.
    o.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_BASIC
    s = ort.InferenceSession(widen(onnx.load(model_path)).SerializeToString(), o,
                             providers=['CPUExecutionProvider'])
    ratings = [(800, 800), (1500, 1500), (1900, 1500), (2500, 2600)]
    cases = []
    for fen in positions(fixtures):
        board = chess.Board(fen)
        x = np.stack([encode(board)] * len(ratings))
        logits, value = s.run(None, {'tokens': x,
                                     'elo_self': np.array([r[0] for r in ratings], np.float32),
                                     'elo_oppo': np.array([r[1] for r in ratings], np.float32)})
        legal = list(board.legal_moves)
        for k, (me, op) in enumerate(ratings):
            top = np.argsort(-logits[k])[:8]
            z = np.array([logits[k, index(board, m)] for m in legal], np.float64)
            p = np.exp(z - z.max())
            p /= p.sum()
            best = np.argsort(-p)[:5]
            cases.append({'fen': fen, 'elo_self': me, 'elo_oppo': op,
                          'top': [[int(i), round(float(logits[k, i]), 4)] for i in top],
                          'value': [round(float(v), 5) for v in value[k]],
                          'legal': [[legal[i].uci(), round(float(p[i]), 5)] for i in best]})
    with open(out, 'w') as f:
        json.dump({'model': model_path.split('/')[-1],
                   'runtime': f'onnxruntime {ort.__version__}, graph widened to fp32, basic optimisation',
                   'cases': cases}, f, separators=(',', ':'))
    print(len(cases), 'cases ->', out)


if __name__ == '__main__':
    main(*sys.argv[1:4])
