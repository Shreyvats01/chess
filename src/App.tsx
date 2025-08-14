import React, { useState } from 'react';
import { AuthProvider, useAuth } from './contexts/AuthContext';
import { WebSocketProvider } from './contexts/WebSocketContext';
import { Login } from './components/Login';
import { Home } from './components/Home';
import { MultiplayerLobby } from './components/MultiplayerLobby';
import { MultiplayerChessGame } from './components/MultiplayerChessGame';
import { ChessBoard } from './components/ChessBoard';
import { GameStatus } from './components/GameStatus';
import { CheckmateModal } from './components/CheckmateModal';
import { GameState, Position } from './types/chess';
import {
  createInitialBoard,
  getPossibleMoves,
  isValidMove,
  makeMove,
  isInCheck,
  isCheckmate,
  isStalemate,
  isSamePosition,
} from './utils/chessLogic';

type AppState = 'home' | 'offline' | 'lobby' | 'multiplayer';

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

const OfflineChessGame: React.FC<{ onBack: () => void }> = ({ onBack }) => {
  const [gameState, setGameState] = useState<GameState>(createInitialGameState);
  const [showCheckmateModal, setShowCheckmateModal] = useState(false);

  const resetGame = () => {
    setGameState(createInitialGameState());
    setShowCheckmateModal(false);
  };

  const handleSquareClick = (clickedPosition: Position) => {
    if (gameState.gameOver) return;

    setGameState(prevState => {
      if (!prevState.selectedSquare) {
        const piece = prevState.board[clickedPosition.row][clickedPosition.col];
        
        if (piece && piece.color === prevState.currentPlayer) {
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

      if (isSamePosition(prevState.selectedSquare, clickedPosition)) {
        return {
          ...prevState,
          selectedSquare: null,
          validMoves: [],
        };
      }

      const clickedPiece = prevState.board[clickedPosition.row][clickedPosition.col];
      if (clickedPiece && clickedPiece.color === prevState.currentPlayer) {
        const validMoves = getPossibleMoves(prevState.board, clickedPosition).filter(
          move => isValidMove(prevState.board, clickedPosition, move, prevState.currentPlayer)
        );
        
        return {
          ...prevState,
          selectedSquare: clickedPosition,
          validMoves,
        };
      }

      const isValidMoveClick = prevState.validMoves.some(move => 
        isSamePosition(move, clickedPosition)
      );

      if (isValidMoveClick) {
        const newBoard = makeMove(prevState.board, prevState.selectedSquare, clickedPosition);
        const nextPlayer = prevState.currentPlayer === 'white' ? 'black' : 'white';
        
        const isNextPlayerInCheck = isInCheck(newBoard, nextPlayer);
        const isNextPlayerCheckmate = isCheckmate(newBoard, nextPlayer);
        const isNextPlayerStalemate = isStalemate(newBoard, nextPlayer);
        const gameOver = isNextPlayerCheckmate || isNextPlayerStalemate;
        const winner = isNextPlayerCheckmate ? prevState.currentPlayer : null;

        if (isNextPlayerCheckmate) {
          setTimeout(() => setShowCheckmateModal(true), 500);
        }

        return {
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
      }

      return {
        ...prevState,
        selectedSquare: null,
        validMoves: [],
      };
    });
  };

  return (
    <div className="min-h-screen bg-gradient-to-br from-amber-50 via-amber-100 to-amber-200 flex flex-col items-center justify-center p-8">
      <div className="w-full max-w-6xl mb-6">
        <div className="bg-white/95 backdrop-blur-sm rounded-2xl p-4 shadow-2xl border-2 border-white/60">
          <div className="flex items-center justify-between">
            <button
              onClick={onBack}
              className="flex items-center gap-2 px-4 py-2 bg-gray-200 hover:bg-gray-300 rounded-lg transition-colors"
            >
              ← Back to Home
            </button>
            <div className="text-center">
              <h1 className="text-6xl font-bold text-amber-900 mb-2 drop-shadow-lg">♔ Chess Master ♛</h1>
              <p className="text-xl text-amber-800 font-medium">Classic Chess Experience</p>
            </div>
            <div className="w-24"></div>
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
          🎯 Click on a piece to select it, then click on a highlighted square to move.
        </p>
        <p className="text-xs mt-2 opacity-80 font-medium">
          ♔ Castling: Move king 2 squares toward rook • ⚠️ Red squares indicate check
        </p>
      </div>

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

const AppContent: React.FC = () => {
  const { isAuthenticated } = useAuth();
  const [appState, setAppState] = useState<AppState>('home');
  const [currentGameId, setCurrentGameId] = useState<string>('');

  if (!isAuthenticated) {
    return <Login />;
  }

  const handlePlayOffline = () => setAppState('offline');
  const handlePlayMultiplayer = () => setAppState('lobby');
  const handleBackToHome = () => setAppState('home');
  const handleStartMultiplayerGame = (gameId: string) => {
    setCurrentGameId(gameId);
    setAppState('multiplayer');
  };

  switch (appState) {
    case 'offline':
      return <OfflineChessGame onBack={handleBackToHome} />;
    case 'lobby':
      return (
        <MultiplayerLobby 
          onBack={handleBackToHome} 
          onStartGame={handleStartMultiplayerGame}
        />
      );
    case 'multiplayer':
      return (
        <MultiplayerChessGame 
          gameId={currentGameId} 
          onBack={() => setAppState('lobby')}
        />
      );
    default:
      return (
        <Home 
          onPlayOffline={handlePlayOffline}
          onPlayMultiplayer={handlePlayMultiplayer}
        />
      );
  }
};

function App() {
  return (
    <AuthProvider>
      <WebSocketProvider>
        <AppContent />
      </WebSocketProvider>
    </AuthProvider>
  );
}

export default App;