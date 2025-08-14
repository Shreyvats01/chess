import { Board, ChessPiece, Position, PieceColor, PieceType } from '../types/chess';

export const createInitialBoard = (): Board => {
  const board: Board = Array(8).fill(null).map(() => Array(8).fill(null));
  
  // Place pawns
  for (let col = 0; col < 8; col++) {
    board[1][col] = { type: 'pawn', color: 'black' };
    board[6][col] = { type: 'pawn', color: 'white' };
  }
  
  // Place other pieces
  const pieceOrder: PieceType[] = ['rook', 'knight', 'bishop', 'queen', 'king', 'bishop', 'knight', 'rook'];
  
  for (let col = 0; col < 8; col++) {
    board[0][col] = { type: pieceOrder[col], color: 'black' };
    board[7][col] = { type: pieceOrder[col], color: 'white' };
  }
  
  return board;
};

export const isValidPosition = (pos: Position): boolean => {
  return pos.row >= 0 && pos.row < 8 && pos.col >= 0 && pos.col < 8;
};

export const isSamePosition = (pos1: Position, pos2: Position): boolean => {
  return pos1.row === pos2.row && pos1.col === pos2.col;
};

export const getPieceAt = (board: Board, pos: Position): ChessPiece | null => {
  if (!isValidPosition(pos)) return null;
  return board[pos.row][pos.col];
};

export const isOpponentPiece = (piece1: ChessPiece | null, piece2: ChessPiece | null): boolean => {
  return piece1 && piece2 && piece1.color !== piece2.color;
};

export const isSameColorPiece = (piece1: ChessPiece | null, piece2: ChessPiece | null): boolean => {
  return piece1 && piece2 && piece1.color === piece2.color;
};

const getPawnMoves = (board: Board, pos: Position, piece: ChessPiece): Position[] => {
  const moves: Position[] = [];
  const direction = piece.color === 'white' ? -1 : 1;
  const startRow = piece.color === 'white' ? 6 : 1;
  
  // Forward move
  const oneForward = { row: pos.row + direction, col: pos.col };
  if (isValidPosition(oneForward) && !getPieceAt(board, oneForward)) {
    moves.push(oneForward);
    
    // Two squares forward from starting position
    if (pos.row === startRow) {
      const twoForward = { row: pos.row + 2 * direction, col: pos.col };
      if (isValidPosition(twoForward) && !getPieceAt(board, twoForward)) {
        moves.push(twoForward);
      }
    }
  }
  
  // Diagonal captures
  [-1, 1].forEach(colDir => {
    const capturePos = { row: pos.row + direction, col: pos.col + colDir };
    if (isValidPosition(capturePos)) {
      const targetPiece = getPieceAt(board, capturePos);
      if (isOpponentPiece(piece, targetPiece)) {
        moves.push(capturePos);
      }
    }
  });
  
  return moves;
};

const getRookMoves = (board: Board, pos: Position, piece: ChessPiece): Position[] => {
  const moves: Position[] = [];
  const directions = [[0, 1], [0, -1], [1, 0], [-1, 0]];
  
  directions.forEach(([rowDir, colDir]) => {
    for (let i = 1; i < 8; i++) {
      const newPos = { row: pos.row + i * rowDir, col: pos.col + i * colDir };
      
      if (!isValidPosition(newPos)) break;
      
      const targetPiece = getPieceAt(board, newPos);
      
      if (!targetPiece) {
        moves.push(newPos);
      } else {
        if (isOpponentPiece(piece, targetPiece)) {
          moves.push(newPos);
        }
        break;
      }
    }
  });
  
  return moves;
};

const getBishopMoves = (board: Board, pos: Position, piece: ChessPiece): Position[] => {
  const moves: Position[] = [];
  const directions = [[1, 1], [1, -1], [-1, 1], [-1, -1]];
  
  directions.forEach(([rowDir, colDir]) => {
    for (let i = 1; i < 8; i++) {
      const newPos = { row: pos.row + i * rowDir, col: pos.col + i * colDir };
      
      if (!isValidPosition(newPos)) break;
      
      const targetPiece = getPieceAt(board, newPos);
      
      if (!targetPiece) {
        moves.push(newPos);
      } else {
        if (isOpponentPiece(piece, targetPiece)) {
          moves.push(newPos);
        }
        break;
      }
    }
  });
  
  return moves;
};

const getKnightMoves = (board: Board, pos: Position, piece: ChessPiece): Position[] => {
  const moves: Position[] = [];
  const knightMoves = [
    [-2, -1], [-2, 1], [-1, -2], [-1, 2],
    [1, -2], [1, 2], [2, -1], [2, 1]
  ];
  
  knightMoves.forEach(([rowDir, colDir]) => {
    const newPos = { row: pos.row + rowDir, col: pos.col + colDir };
    
    if (isValidPosition(newPos)) {
      const targetPiece = getPieceAt(board, newPos);
      
      if (!targetPiece || isOpponentPiece(piece, targetPiece)) {
        moves.push(newPos);
      }
    }
  });
  
  return moves;
};

const getQueenMoves = (board: Board, pos: Position, piece: ChessPiece): Position[] => {
  return [...getRookMoves(board, pos, piece), ...getBishopMoves(board, pos, piece)];
};

const canCastle = (board: Board, kingPos: Position, rookPos: Position, color: PieceColor): boolean => {
  const king = getPieceAt(board, kingPos);
  const rook = getPieceAt(board, rookPos);
  
  // Check if king and rook exist and haven't moved
  if (!king || !rook || king.hasMoved || rook.hasMoved) return false;
  if (king.type !== 'king' || rook.type !== 'rook') return false;
  if (king.color !== color || rook.color !== color) return false;
  
  // Check if king is in check
  if (isInCheck(board, color)) return false;
  
  // Check if squares between king and rook are empty
  const direction = rookPos.col > kingPos.col ? 1 : -1;
  const start = Math.min(kingPos.col, rookPos.col) + 1;
  const end = Math.max(kingPos.col, rookPos.col);
  
  for (let col = start; col < end; col++) {
    if (getPieceAt(board, { row: kingPos.row, col })) return false;
  }
  
  // Check if king passes through or ends up in check
  const opponentColor = color === 'white' ? 'black' : 'white';
  for (let step = 1; step <= 2; step++) {
    const testPos = { row: kingPos.row, col: kingPos.col + step * direction };
    if (isSquareAttacked(board, testPos, opponentColor)) return false;
  }
  
  return true;
};

const getKingMoves = (board: Board, pos: Position, piece: ChessPiece): Position[] => {
  const moves: Position[] = [];
  const directions = [
    [-1, -1], [-1, 0], [-1, 1],
    [0, -1], [0, 1],
    [1, -1], [1, 0], [1, 1]
  ];
  
  directions.forEach(([rowDir, colDir]) => {
    const newPos = { row: pos.row + rowDir, col: pos.col + colDir };
    
    if (isValidPosition(newPos)) {
      const targetPiece = getPieceAt(board, newPos);
      
      if (!targetPiece || isOpponentPiece(piece, targetPiece)) {
        moves.push(newPos);
      }
    }
  });
  
  // Add castling moves
  if (!piece.hasMoved && !isInCheck(board, piece.color)) {
    const row = piece.color === 'white' ? 7 : 0;
    
    // Kingside castling
    const kingsideRook = { row, col: 7 };
    if (canCastle(board, pos, kingsideRook, piece.color)) {
      moves.push({ row, col: pos.col + 2 });
    }
    
    // Queenside castling
    const queensideRook = { row, col: 0 };
    if (canCastle(board, pos, queensideRook, piece.color)) {
      moves.push({ row, col: pos.col - 2 });
    }
  }
  
  return moves;
};

export const getPossibleMoves = (board: Board, pos: Position): Position[] => {
  const piece = getPieceAt(board, pos);
  if (!piece) return [];
  
  switch (piece.type) {
    case 'pawn': return getPawnMoves(board, pos, piece);
    case 'rook': return getRookMoves(board, pos, piece);
    case 'knight': return getKnightMoves(board, pos, piece);
    case 'bishop': return getBishopMoves(board, pos, piece);
    case 'queen': return getQueenMoves(board, pos, piece);
    case 'king': return getKingMoves(board, pos, piece);
    default: return [];
  }
};

export const findKing = (board: Board, color: PieceColor): Position | null => {
  for (let row = 0; row < 8; row++) {
    for (let col = 0; col < 8; col++) {
      const piece = board[row][col];
      if (piece && piece.type === 'king' && piece.color === color) {
        return { row, col };
      }
    }
  }
  return null;
};

export const isSquareAttacked = (board: Board, pos: Position, byColor: PieceColor): boolean => {
  for (let row = 0; row < 8; row++) {
    for (let col = 0; col < 8; col++) {
      const piece = board[row][col];
      if (piece && piece.color === byColor) {
        const moves = getPossibleMoves(board, { row, col });
        if (moves.some(move => isSamePosition(move, pos))) {
          return true;
        }
      }
    }
  }
  return false;
};

export const isInCheck = (board: Board, color: PieceColor): boolean => {
  const kingPos = findKing(board, color);
  if (!kingPos) return false;
  
  const opponentColor = color === 'white' ? 'black' : 'white';
  return isSquareAttacked(board, kingPos, opponentColor);
};

export const makeMove = (board: Board, from: Position, to: Position): Board => {
  const newBoard = board.map(row => [...row]);
  const piece = newBoard[from.row][from.col];
  
  // Handle castling
  if (piece && piece.type === 'king' && Math.abs(to.col - from.col) === 2) {
    const isKingside = to.col > from.col;
    const rookFromCol = isKingside ? 7 : 0;
    const rookToCol = isKingside ? to.col - 1 : to.col + 1;
    
    // Move the rook
    const rook = newBoard[from.row][rookFromCol];
    newBoard[from.row][rookToCol] = rook;
    newBoard[from.row][rookFromCol] = null;
    if (rook) rook.hasMoved = true;
  }
  
  newBoard[to.row][to.col] = piece;
  newBoard[from.row][from.col] = null;
  
  if (piece) {
    piece.hasMoved = true;
  }
  
  return newBoard;
};

export const isValidMove = (board: Board, from: Position, to: Position, playerColor: PieceColor): boolean => {
  const piece = getPieceAt(board, from);
  if (!piece || piece.color !== playerColor) return false;
  
  const possibleMoves = getPossibleMoves(board, from);
  if (!possibleMoves.some(move => isSamePosition(move, to))) return false;
  
  // Check if move would put own king in check
  const testBoard = makeMove(board, from, to);
  return !isInCheck(testBoard, playerColor);
};

export const getAllValidMoves = (board: Board, color: PieceColor): Position[] => {
  const validMoves: Position[] = [];
  
  for (let row = 0; row < 8; row++) {
    for (let col = 0; col < 8; col++) {
      const piece = board[row][col];
      if (piece && piece.color === color) {
        const moves = getPossibleMoves(board, { row, col });
        moves.forEach(move => {
          if (isValidMove(board, { row, col }, move, color)) {
            validMoves.push(move);
          }
        });
      }
    }
  }
  
  return validMoves;
};

export const isCheckmate = (board: Board, color: PieceColor): boolean => {
  return isInCheck(board, color) && getAllValidMoves(board, color).length === 0;
};

export const isStalemate = (board: Board, color: PieceColor): boolean => {
  return !isInCheck(board, color) && getAllValidMoves(board, color).length === 0;
};