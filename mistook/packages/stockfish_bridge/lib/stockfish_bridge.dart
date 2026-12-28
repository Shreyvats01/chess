/// In-process Stockfish 19 for Flutter, spoken to over UCI from a
/// background isolate.
library;

export 'src/bindings.dart' show StockfishBindings, openStockfishLibrary;
export 'src/engine.dart';
export 'src/uci_channel.dart';
export 'src/uci_parser.dart';
