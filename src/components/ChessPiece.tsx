import React from 'react';
import { ChessPiece as ChessPieceType } from '../types/chess';

interface ChessPieceProps {
  piece: ChessPieceType;
  isSelected: boolean;
  isInCheck?: boolean;
}

// Classic chess piece symbols with traditional styling
const PieceIcon: React.FC<{ type: string; color: string; isSelected: boolean; isInCheck?: boolean }> = ({ 
  type, 
  color, 
  isSelected, 
  isInCheck 
}) => {
  const baseClasses = `
    w-16 h-16 flex items-center justify-center rounded-lg
    transition-all duration-300 font-bold text-4xl select-none
    ${isSelected ? 'scale-110 shadow-2xl ring-4 ring-yellow-400 bg-yellow-100' : 'hover:scale-105'}
    ${isInCheck ? 'animate-pulse ring-4 ring-red-500 bg-red-100 shadow-red-500/50' : ''}
    shadow-lg border-2
  `;
  
  const pieceData = {
    'white-king': { 
      symbol: '♔', 
      bg: 'bg-gradient-to-b from-gray-100 to-gray-200', 
      text: 'text-gray-800',
      border: 'border-gray-300',
      shadow: 'shadow-gray-400/30'
    },
    'white-queen': { 
      symbol: '♕', 
      bg: 'bg-gradient-to-b from-gray-100 to-gray-200', 
      text: 'text-gray-800',
      border: 'border-gray-300',
      shadow: 'shadow-gray-400/30'
    },
    'white-rook': { 
      symbol: '♖', 
      bg: 'bg-gradient-to-b from-gray-100 to-gray-200', 
      text: 'text-gray-800',
      border: 'border-gray-300',
      shadow: 'shadow-gray-400/30'
    },
    'white-bishop': { 
      symbol: '♗', 
      bg: 'bg-gradient-to-b from-gray-100 to-gray-200', 
      text: 'text-gray-800',
      border: 'border-gray-300',
      shadow: 'shadow-gray-400/30'
    },
    'white-knight': { 
      symbol: '♘', 
      bg: 'bg-gradient-to-b from-gray-100 to-gray-200', 
      text: 'text-gray-800',
      border: 'border-gray-300',
      shadow: 'shadow-gray-400/30'
    },
    'white-pawn': { 
      symbol: '♙', 
      bg: 'bg-gradient-to-b from-gray-100 to-gray-200', 
      text: 'text-gray-800',
      border: 'border-gray-300',
      shadow: 'shadow-gray-400/30'
    },
    'black-king': { 
      symbol: '♚', 
      bg: 'bg-gradient-to-b from-gray-800 to-gray-900', 
      text: 'text-gray-100',
      border: 'border-gray-600',
      shadow: 'shadow-gray-900/50'
    },
    'black-queen': { 
      symbol: '♛', 
      bg: 'bg-gradient-to-b from-gray-800 to-gray-900', 
      text: 'text-gray-100',
      border: 'border-gray-600',
      shadow: 'shadow-gray-900/50'
    },
    'black-rook': { 
      symbol: '♜', 
      bg: 'bg-gradient-to-b from-gray-800 to-gray-900', 
      text: 'text-gray-100',
      border: 'border-gray-600',
      shadow: 'shadow-gray-900/50'
    },
    'black-bishop': { 
      symbol: '♝', 
      bg: 'bg-gradient-to-b from-gray-800 to-gray-900', 
      text: 'text-gray-100',
      border: 'border-gray-600',
      shadow: 'shadow-gray-900/50'
    },
    'black-knight': { 
      symbol: '♞', 
      bg: 'bg-gradient-to-b from-gray-800 to-gray-900', 
      text: 'text-gray-100',
      border: 'border-gray-600',
      shadow: 'shadow-gray-900/50'
    },
    'black-pawn': { 
      symbol: '♟', 
      bg: 'bg-gradient-to-b from-gray-800 to-gray-900', 
      text: 'text-gray-100',
      border: 'border-gray-600',
      shadow: 'shadow-gray-900/50'
    },
  };
  
  const pieceKey = `${color}-${type}` as keyof typeof pieceData;
  const piece = pieceData[pieceKey];
  
  return (
    <div className={`${baseClasses} ${piece.bg} ${piece.text} ${piece.border} ${piece.shadow}`}>
      {piece.symbol}
    </div>
  );
};

export const ChessPiece: React.FC<ChessPieceProps> = ({ piece, isSelected, isInCheck }) => {
  return (
    <div className="select-none cursor-pointer">
      <PieceIcon 
        type={piece.type} 
        color={piece.color} 
        isSelected={isSelected}
        isInCheck={isInCheck && piece.type === 'king'}
      />
    </div>
  );
};