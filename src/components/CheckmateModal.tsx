import React from 'react';
import { Crown, Trophy, RotateCcw, X } from 'lucide-react';
import { PieceColor } from '../types/chess';

interface CheckmateModalProps {
  winner: PieceColor;
  onNewGame: () => void;
  onClose: () => void;
}

export const CheckmateModal: React.FC<CheckmateModalProps> = ({ winner, onNewGame, onClose }) => {
  return (
    <div className="fixed inset-0 bg-black/70 backdrop-blur-sm flex items-center justify-center z-50 animate-fadeIn">
      <div className="bg-white rounded-2xl p-8 max-w-md w-full mx-4 shadow-2xl transform animate-slideUp">
        <div className="text-center">
          {/* Close button */}
          <button
            onClick={onClose}
            className="absolute top-4 right-4 text-gray-400 hover:text-gray-600 transition-colors"
          >
            <X className="w-6 h-6" />
          </button>

          {/* Victory animation */}
          <div className="mb-6">
            <div className="relative">
              <Crown className="w-20 h-20 text-yellow-500 mx-auto animate-bounce" />
              <div className="absolute inset-0 w-20 h-20 mx-auto">
                <div className="w-full h-full rounded-full bg-yellow-400/20 animate-ping"></div>
              </div>
            </div>
          </div>

          {/* Victory message */}
          <h2 className="text-4xl font-bold text-gray-800 mb-2">
            🎉 Checkmate!
          </h2>
          
          <div className="flex items-center justify-center gap-3 mb-6">
            <Trophy className="w-8 h-8 text-yellow-600" />
            <p className="text-2xl font-semibold text-gray-700">
              {winner === 'white' ? '⚪ White' : '⚫ Black'} Wins!
            </p>
            <Trophy className="w-8 h-8 text-yellow-600" />
          </div>

          <p className="text-gray-600 mb-8 text-lg">
            The king has been captured and cannot escape!
          </p>

          {/* Action buttons */}
          <div className="flex gap-4 justify-center">
            <button
              onClick={onNewGame}
              className="flex items-center gap-2 px-6 py-3 bg-gradient-to-r from-green-600 to-green-700 hover:from-green-700 hover:to-green-800 text-white font-bold rounded-xl transition-all duration-300 shadow-lg hover:shadow-xl transform hover:scale-105"
            >
              <RotateCcw className="w-5 h-5" />
              New Game
            </button>
            
            <button
              onClick={onClose}
              className="px-6 py-3 bg-gray-200 hover:bg-gray-300 text-gray-700 font-semibold rounded-xl transition-all duration-300"
            >
              Continue Viewing
            </button>
          </div>
        </div>
      </div>

      <style jsx>{`
        @keyframes fadeIn {
          from { opacity: 0; }
          to { opacity: 1; }
        }
        
        @keyframes slideUp {
          from { 
            opacity: 0;
            transform: translateY(50px) scale(0.9);
          }
          to { 
            opacity: 1;
            transform: translateY(0) scale(1);
          }
        }
        
        .animate-fadeIn {
          animation: fadeIn 0.3s ease-out;
        }
        
        .animate-slideUp {
          animation: slideUp 0.4s ease-out;
        }
      `}</style>
    </div>
  );
};