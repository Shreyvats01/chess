import React, { useState, useCallback } from 'react';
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

function App() {
  const [gameState, setGameState] = useState<GameState>(createInitialGameState);
  const [showCheckmateModal, setShowCheckmateModal] = useState(false);

  const resetGame = useCallback(() => {
    setGameState(createInitialGameState());
    setShowCheckmateModal(false);
  }, []);

  const handleSquareClick = useCallback((clickedPosition: Position) => {
    if (gameState.gameOver) return;

    setGameState(prevState => {
      // If no square is selected, select the clicked square if it has a piece of the current player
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

        // Show checkmate modal after a short delay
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

      // Invalid move, deselect
      return {
        ...prevState,
        selectedSquare: null,
        validMoves: [],
      };
    });
  }, [gameState.gameOver]);

  return (
    <div className="min-h-screen bg-gradient-to-br from-amber-50 via-amber-100 to-amber-200 flex flex-col items-center justify-center p-8">
      <div className="text-center mb-8">
        <h1 className="text-6xl font-bold text-amber-900 mb-2 drop-shadow-lg">♔ Chess Master ♛</h1>
        <p className="text-xl text-amber-800 font-medium">Classic Chess Experience</p>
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
}

export default App;