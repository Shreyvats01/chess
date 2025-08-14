// src/components/MultiplayerChessGame.tsx
import React, { useState, useCallback, useEffect } from 'react';
import { ChessBoard } from './ChessBoard';
import { GameStatus } from './GameStatus';
import { CheckmateModal } from './CheckmateModal';
import { useAuth } from '../contexts/AuthContext';
import { useWebSocket } from '../contexts/WebSocketContext';
import { GameState, Position } from '../types/chess';
import {
  createInitialBoard,
  getPossibleMoves,
  isValidMove,
  makeMove,
  isInCheck,
  isCheckmate,
  isStalemate,
  isSamePosition,
} from '../utils/chessLogic';
import { ArrowLeft, Wifi, WifiOff } from 'lucide-react';

interface MultiplayerChessGameProps {
  gameId: string;
  onBack: () => void;
}

const createInitialGameState = (): GameState => ({
  board: createInitialBoard(),
  currentPlayer: 'white',
  selectedSquare: null,
  validMoves: [],
  isCheck: false,
  isCheckmate: false,
  isStalemate: false,
  gameOver: false,
  winner: null,
  moveHistory: [],
});

export const MultiplayerChessGame: React.FC<MultiplayerChessGameProps> = ({ gameId, onBack }) => {
  const { user } = useAuth();
  const { gameState: networkGameState, sendGameMove, isConnected } = useWebSocket();
  const [gameState, setGameState] = useState<GameState>(createInitialGameState);
  const [showCheckmateModal, setShowCheckmateModal] = useState(false);
  const [playerColor, setPlayerColor] = useState<'white' | 'black'>('white');
  const [opponent, setOpponent] = useState<string>('');

  // Initialize game and determine player colors
  useEffect(() => {
    const games = JSON.parse(localStorage.getItem('chess_active_games') || '[]');
    const currentGame = games.find((game: any) => game.id === gameId);
    
    if (currentGame && user) {
      const isFirstPlayer = currentGame.players[0].id === user.id;
      setPlayerColor(isFirstPlayer ? 'white' : 'black');
      const opponentPlayer = currentGame.players.find((p: any) => p.id !== user.id);
      setOpponent(opponentPlayer?.name || 'Unknown');
    }
  }, [gameId, user]);

  // Handle incoming game state updates
  useEffect(() => {
    if (networkGameState) {
      setGameState(networkGameState);
      
      if (networkGameState.isCheckmate) {
        setTimeout(() => setShowCheckmateModal(true), 500);
      }
    }
  }, [networkGameState]);

  const resetGame = useCallback(() => {
    const newGameState = createInitialGameState();
    setGameState(newGameState);
    setShowCheckmateModal(false);
    sendGameMove(newGameState);
  }, [sendGameMove]);

  const handleSquareClick = useCallback((clickedPosition: Position) => {
    // Only allow moves if it's the player's turn
    if (gameState.gameOver || gameState.currentPlayer !== playerColor) return;

    setGameState(prevState => {
      // If no square is selected, select the clicked square if it has a piece of the current player
      if (!prevState.selectedSquare) {
        const piece = prevState.board[clickedPosition.row][clickedPosition.col];
        
        if (piece && piece.color === prevState.currentPlayer && piece.color === playerColor) {
          const validMoves = getPossibleMoves(prevState.board, clickedPosition).filter(
            move => isValidMove(prevState.board, clickedPosition, move, prevState.currentPlayer)
          );
          
          return {
            ...prevState,
            selectedSquare: clickedPosition,
            validMoves,
          };
        }
        return prevState;
      }

      // If the same square is clicked, deselect it
      if (isSamePosition(prevState.selectedSquare, clickedPosition)) {
        return {
          ...prevState,
          selectedSquare: null,
          validMoves: [],
        };
      }

      // If a different square with the current player's piece is clicked, select that instead
      const clickedPiece = prevState.board[clickedPosition.row][clickedPosition.col];
      if (clickedPiece && clickedPiece.color === prevState.currentPlayer && clickedPiece.color === playerColor) {
        const validMoves = getPossibleMoves(prevState.board, clickedPosition).filter(
          move => isValidMove(prevState.board, clickedPosition, move, prevState.currentPlayer)
        );
        
        return {
          ...prevState,
          selectedSquare: clickedPosition,
          validMoves,
        };
      }

      // Check if the clicked position is a valid move
      const isValidMoveClick = prevState.validMoves.some(move => 
        isSamePosition(move, clickedPosition)
      );

      if (isValidMoveClick) {
        // Make the move
        const newBoard = makeMove(prevState.board, prevState.selectedSquare, clickedPosition);
        const nextPlayer = prevState.currentPlayer === 'white' ? 'black' : 'white';
        
        // Check game state
        const isNextPlayerInCheck = isInCheck(newBoard, nextPlayer);
        const isNextPlayerCheckmate = isCheckmate(newBoard, nextPlayer);
        const isNextPlayerStalemate = isStalemate(newBoard, nextPlayer);
        const gameOver = isNextPlayerCheckmate || isNextPlayerStalemate;
        const winner = isNextPlayerCheckmate ? prevState.currentPlayer : null;

        const newGameState = {
          ...prevState,
          board: newBoard,
          currentPlayer: nextPlayer,
          selectedSquare: null,
          validMoves: [],
          isCheck: isNextPlayerInCheck,
          isCheckmate: isNextPlayerCheckmate,
          isStalemate: isNextPlayerStalemate,
          gameOver,
          winner,
        };

        // Send the move to the opponent
        sendGameMove(newGameState);

        // Show checkmate modal after a short delay
        if (isNextPlayerCheckmate) {
          setTimeout(() => setShowCheckmateModal(true), 500);
        }

        return newGameState;
      }

      // Invalid move, deselect
      return {
        ...prevState,
        selectedSquare: null,
        validMoves: [],
      };
    });
  }, [gameState.gameOver, gameState.currentPlayer, playerColor, sendGameMove]);

  const isMyTurn = gameState.currentPlayer === playerColor;

  return (
    <div className="min-h-screen bg-gradient-to-br from-amber-50 via-amber-100 to-amber-200 flex flex-col items-center justify-center p-8">
      {/* Header */}
      <div className="w-full max-w-6xl mb-6">
        <div className="bg-white/95 backdrop-blur-sm rounded-2xl p-4 shadow-2xl border-2 border-white/60">
          <div className="flex items-center justify-between">
            <button
              onClick={onBack}
              className="flex items-center gap-2 px-4 py-2 bg-gray-200 hover:bg-gray-300 rounded-lg transition-colors"
            >
              <ArrowLeft className="w-5 h-5" />
              Back to Lobby
            </button>
            
            <div className="text-center">
              <h1 className="text-2xl font-bold text-amber-900">Multiplayer Chess</h1>
              <p className="text-amber-700">vs {opponent}</p>
            </div>
            
            <div className="flex items-center gap-2">
              {isConnected ? (
                <Wifi className="w-5 h-5 text-green-600" />
              ) : (
                <WifiOff className="w-5 h-5 text-red-600" />
              )}
              <span className={`text-sm font-medium ${isConnected ? 'text-green-600' : 'text-red-600'}`}>
                {isConnected ? 'Connected' : 'Disconnected'}
              </span>
            </div>
          </div>
        </div>
      </div>

      <div className="flex flex-col lg:flex-row items-center gap-8">
        <ChessBoard
          board={gameState.board}
          selectedSquare={gameState.selectedSquare}
          validMoves={gameState.validMoves}
          isCheck={gameState.isCheck}
          currentPlayer={gameState.currentPlayer}
          onSquareClick={handleSquareClick}
        />

        <div className="bg-white/95 backdrop-blur-sm rounded-2xl p-8 shadow-2xl min-w-[400px] border-2 border-white/60">
          {/* Player Info */}
          <div className="mb-6">
            <div className="text-center">
              <p className="text-lg font-semibold text-amber-900">
                You are playing as: <span className={playerColor === 'white' ? 'text-gray-700' : 'text-gray-900'}>
                  {playerColor === 'white' ? '⚪ White' : '⚫ Black'}
                </span>
              </p>
              <p className="text-sm text-amber-700 mt-1">
                {isMyTurn ? "It's your turn!" : `Waiting for ${opponent}...`}
              </p>
            </div>
          </div>

          <GameStatus
            currentPlayer={gameState.currentPlayer}
            isCheck={gameState.isCheck}
            isCheckmate={gameState.isCheckmate}
            isStalemate={gameState.isStalemate}
            winner={gameState.winner}
            onReset={resetGame}
          />
        </div>
      </div>

      <div className="mt-8 text-center text-amber-800">
        <p className="text-sm">
          🎯 Click on your pieces to select them, then click on a highlighted square to move.
        </p>
        <p className="text-xs mt-2 opacity-80 font-medium">
          ♔ You can only move when it's your turn • ⚠️ Red squares indicate check
        </p>
      </div>

      {/* Checkmate Modal */}
      {showCheckmateModal && gameState.winner && (
        <CheckmateModal
          winner={gameState.winner}
          onNewGame={resetGame}
          onClose={() => setShowCheckmateModal(false)}
        />
      )}
    </div>
  );
};