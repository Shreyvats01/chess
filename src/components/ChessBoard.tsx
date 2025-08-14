import React from 'react';
import { Board, Position } from '../types/chess';
import { ChessPiece } from './ChessPiece';
import { isSamePosition } from '../utils/chessLogic';

interface ChessBoardProps {
  board: Board;
  selectedSquare: Position | null;
  validMoves: Position[];
  isCheck: boolean;
  currentPlayer: string;
  onSquareClick: (position: Position) => void;
}

export const ChessBoard: React.FC<ChessBoardProps> = ({
  board,
  selectedSquare,
  validMoves,
  isCheck,
  currentPlayer,
  onSquareClick,
}) => {
  const isSquareSelected = (row: number, col: number): boolean => {
    return selectedSquare ? isSamePosition(selectedSquare, { row, col }) : false;
  };

  const isValidMoveSquare = (row: number, col: number): boolean => {
    return validMoves.some(move => isSamePosition(move, { row, col }));
  };

  const getSquareColor = (row: number, col: number): string => {
    const isLight = (row + col) % 2 === 0;
    const isSelected = isSquareSelected(row, col);
    const isValidMove = isValidMoveSquare(row, col);
    const piece = board[row][col];
    const isKingInCheck = isCheck && piece?.type === 'king' && piece?.color === currentPlayer;
    
    if (isSelected) {
      return isLight ? 'bg-yellow-200 ring-4 ring-yellow-400' : 'bg-yellow-300 ring-4 ring-yellow-500';
    }
    
    if (isKingInCheck) {
      return 'bg-red-500 animate-pulse ring-4 ring-red-700 shadow-lg shadow-red-500/50';
    }
    
    if (isValidMove) {
      return isLight ? 'bg-green-200 ring-2 ring-green-400' : 'bg-green-300 ring-2 ring-green-500';
    }
    
    return isLight ? 'bg-amber-50' : 'bg-amber-800';
  };

  const getSquareContent = (piece: any, row: number, col: number) => {
    const isKingInCheck = isCheck && piece?.type === 'king' && piece?.color === currentPlayer;
    
    if (piece) {
      return (
        <ChessPiece
          piece={piece}
          isSelected={isSquareSelected(row, col)}
          isInCheck={isKingInCheck}
        />
      );
    }
    
    if (isValidMoveSquare(row, col)) {
      return (
        <div className="w-6 h-6 bg-green-500 rounded-full opacity-70 shadow-md" />
      );
    }
    
    return null;
  };

  return (
    <div className="inline-block p-8 bg-gradient-to-br from-amber-900 to-amber-950 rounded-2xl shadow-2xl border-4 border-amber-700">
      <div className="grid grid-cols-8 gap-0 border-4 border-amber-800 rounded-lg overflow-hidden shadow-inner">
        {board.map((row, rowIndex) =>
          row.map((piece, colIndex) => (
            <div
              key={`${rowIndex}-${colIndex}`}
              className={`
                w-24 h-24 flex items-center justify-center cursor-pointer
                transition-all duration-300 hover:brightness-110 relative
                ${getSquareColor(rowIndex, colIndex)}
              `}
              onClick={() => onSquareClick({ row: rowIndex, col: colIndex })}
            >
              {getSquareContent(piece, rowIndex, colIndex)}
              
              {/* Coordinate labels */}
              {colIndex === 0 && (
                <div className="absolute left-1 top-1 text-xs font-bold text-amber-900 opacity-70">
                  {8 - rowIndex}
                </div>
              )}
              {rowIndex === 7 && (
                <div className="absolute right-1 bottom-1 text-xs font-bold text-amber-900 opacity-70">
                  {String.fromCharCode(97 + colIndex)}
                </div>
              )}
            </div>
          ))
        )}
      </div>
    </div>
  );
};