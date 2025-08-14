import React from 'react';
import { PieceColor } from '../types/chess';
import { RotateCcw, Crown, AlertTriangle, Shield } from 'lucide-react';

interface GameStatusProps {
  currentPlayer: PieceColor;
  isCheck: boolean;
  isCheckmate: boolean;
  isStalemate: boolean;
  winner: PieceColor | null;
  onReset: () => void;
}

export const GameStatus: React.FC<GameStatusProps> = ({
  currentPlayer,
  isCheck,
  isCheckmate,
  isStalemate,
  winner,
  onReset,
}) => {
  const getStatusText = (): string => {
    if (isCheckmate) {
      return `Checkmate! ${winner === 'white' ? 'White' : 'Black'} Wins!`;
    }
    
    if (isStalemate) {
      return "Stalemate! It's a Draw!";
    }
    
    if (isCheck) {
      return `${currentPlayer === 'white' ? 'White' : 'Black'} King in Check!`;
    }
    
    return `${currentPlayer === 'white' ? '⚪ White' : '⚫ Black'}'s Turn`;
  };

  const getStatusColor = (): string => {
    if (isCheckmate) return 'text-green-700';
    if (isStalemate) return 'text-blue-700';
    if (isCheck) return 'text-red-700 animate-pulse';
    return currentPlayer === 'white' ? 'text-gray-100' : 'text-gray-800';
  };

  const getStatusIcon = () => {
    if (isCheckmate) return <Crown className="w-10 h-10 text-yellow-600 animate-bounce" />;
    if (isStalemate) return <Shield className="w-10 h-10 text-blue-600" />;
    if (isCheck) return <AlertTriangle className="w-10 h-10 text-red-600 animate-pulse" />;
    return null;
  };

  return (
    <div className="text-center space-y-6">
      <div className="flex flex-col items-center gap-4">
        {getStatusIcon()}
        <h2 className={`text-3xl font-bold ${getStatusColor()} drop-shadow-lg`}>
          {getStatusText()}
        </h2>
      </div>
      
      {(isCheck && !isCheckmate) && (
        <div className="bg-red-50 border-2 border-red-400 p-4 rounded-lg shadow-lg animate-pulse">
          <p className="text-red-800 font-bold text-lg">
            ⚠️ DANGER! 
          </p>
          <p className="text-red-700 font-semibold mt-1">
            The king must move to safety or the check must be blocked!
          </p>
        </div>
      )}
      
      {isCheckmate && (
        <div className="bg-green-50 border-2 border-green-500 p-4 rounded-lg shadow-lg">
          <p className="text-green-800 font-bold text-lg">
            🎉 Game Over! The king cannot escape capture.
          </p>
        </div>
      )}
      
      {isStalemate && (
        <div className="bg-blue-50 border-2 border-blue-500 p-4 rounded-lg shadow-lg">
          <p className="text-blue-800 font-bold text-lg">
            No legal moves available, but the king is not in check.
          </p>
        </div>
      )}
      
      <button
        onClick={onReset}
        className="inline-flex items-center gap-3 px-8 py-4 bg-gradient-to-r from-amber-600 to-amber-700 hover:from-amber-700 hover:to-amber-800 text-white font-bold rounded-xl transition-all duration-300 shadow-lg hover:shadow-xl transform hover:scale-105"
      >
        <RotateCcw className="w-6 h-6" />
        New Game
      </button>
    </div>
  );
};