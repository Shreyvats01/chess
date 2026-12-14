/// Hindsight's on-device coach, written in Rust (hindsight/rust) and bound
/// with flutter_rust_bridge. Call [RustLib.init] once before anything else.
library;

export 'src/rust/api/coach.dart';
export 'src/rust/api/mind.dart';
export 'src/rust/api/puzzles.dart';
export 'src/rust/frb_generated.dart' show RustLib;
