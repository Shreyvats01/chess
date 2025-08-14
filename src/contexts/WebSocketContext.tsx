// src/contexts/WebSocketContext.tsx
import React, { createContext, useContext, useState, useEffect, ReactNode } from 'react';
import { useAuth } from './AuthContext';

interface OnlineUser {
  id: string;
  name: string;
  email: string;
}

interface GameInvitation {
  from: OnlineUser;
  to: OnlineUser;
  gameId: string;
}

interface WebSocketContextType {
  onlineUsers: OnlineUser[];
  sendGameInvitation: (toUserId: string) => void;
  acceptGameInvitation: (gameId: string) => void;
  rejectGameInvitation: (gameId: string) => void;
  gameInvitation: GameInvitation | null;
  currentGame: string | null;
  gameState: any;
  sendGameMove: (move: any) => void;
  isConnected: boolean;
}

const WebSocketContext = createContext<WebSocketContextType | undefined>(undefined);

export const useWebSocket = () => {
  const context = useContext(WebSocketContext);
  if (context === undefined) {
    throw new Error('useWebSocket must be used within a WebSocketProvider');
  }
  return context;
};

interface WebSocketProviderProps {
  children: ReactNode;
}

export const WebSocketProvider: React.FC<WebSocketProviderProps> = ({ children }) => {
  const { user, isAuthenticated } = useAuth();
  const [onlineUsers, setOnlineUsers] = useState<OnlineUser[]>([]);
  const [gameInvitation, setGameInvitation] = useState<GameInvitation | null>(null);
  const [currentGame, setCurrentGame] = useState<string | null>(null);
  const [gameState, setGameState] = useState<any>(null);
  const [isConnected, setIsConnected] = useState(false);

  // Simple simulation of WebSocket functionality using localStorage and polling
  useEffect(() => {
    if (!isAuthenticated || !user) return;

    setIsConnected(true);

    // Add current user to online users
    const addUserToOnline = () => {
      const onlineUsersData = JSON.parse(localStorage.getItem('chess_online_users') || '[]');
      const userExists = onlineUsersData.find((u: OnlineUser) => u.id === user.id);
      
      if (!userExists) {
        const updatedUsers = [...onlineUsersData, { id: user.id, name: user.name, email: user.email }];
        localStorage.setItem('chess_online_users', JSON.stringify(updatedUsers));
      }
    };

    addUserToOnline();

    // Poll for online users and invitations
    const pollInterval = setInterval(() => {
      // Get online users
      const onlineUsersData = JSON.parse(localStorage.getItem('chess_online_users') || '[]');
      const filteredUsers = onlineUsersData.filter((u: OnlineUser) => u.id !== user.id);
      setOnlineUsers(filteredUsers);

      // Check for game invitations
      const invitations = JSON.parse(localStorage.getItem('chess_invitations') || '[]');
      const myInvitation = invitations.find((inv: any) => inv.to.id === user.id && inv.status === 'pending');
      
      if (myInvitation && !gameInvitation) {
        setGameInvitation(myInvitation);
      }

      // Check for active games
      const games = JSON.parse(localStorage.getItem('chess_active_games') || '[]');
      const myGame = games.find((game: any) => 
        game.players.some((p: any) => p.id === user.id) && game.status === 'active'
      );
      
      if (myGame && myGame.id !== currentGame) {
        setCurrentGame(myGame.id);
        setGameState(myGame.gameState);
      } else if (myGame && myGame.id === currentGame) {
        setGameState(myGame.gameState);
      }
    }, 1000);

    // Cleanup on unmount or user change
    return () => {
      clearInterval(pollInterval);
      
      // Remove user from online users
      const onlineUsersData = JSON.parse(localStorage.getItem('chess_online_users') || '[]');
      const updatedUsers = onlineUsersData.filter((u: OnlineUser) => u.id !== user.id);
      localStorage.setItem('chess_online_users', JSON.stringify(updatedUsers));
      
      setIsConnected(false);
    };
  }, [user, isAuthenticated, gameInvitation, currentGame]);

  const sendGameInvitation = (toUserId: string) => {
    if (!user) return;

    const targetUser = onlineUsers.find(u => u.id === toUserId);
    if (!targetUser) return;

    const invitation: GameInvitation = {
      from: { id: user.id, name: user.name, email: user.email },
      to: targetUser,
      gameId: `game_${Date.now()}_${user.id}_${toUserId}`
    };

    const invitations = JSON.parse(localStorage.getItem('chess_invitations') || '[]');
    invitations.push({ ...invitation, status: 'pending', createdAt: Date.now() });
    localStorage.setItem('chess_invitations', JSON.stringify(invitations));
  };

  const acceptGameInvitation = (gameId: string) => {
    if (!gameInvitation || !user) return;

    // Update invitation status
    const invitations = JSON.parse(localStorage.getItem('chess_invitations') || '[]');
    const updatedInvitations = invitations.map((inv: any) => 
      inv.gameId === gameId ? { ...inv, status: 'accepted' } : inv
    );
    localStorage.setItem('chess_invitations', JSON.stringify(updatedInvitations));

    // Create active game
    const games = JSON.parse(localStorage.getItem('chess_active_games') || '[]');
    const newGame = {
      id: gameId,
      players: [gameInvitation.from, gameInvitation.to],
      status: 'active',
      gameState: null,
      currentPlayer: gameInvitation.from.id, // Inviter starts
      createdAt: Date.now()
    };
    games.push(newGame);
    localStorage.setItem('chess_active_games', JSON.stringify(games));

    setGameInvitation(null);
    setCurrentGame(gameId);
  };

  const rejectGameInvitation = (gameId: string) => {
    const invitations = JSON.parse(localStorage.getItem('chess_invitations') || '[]');
    const updatedInvitations = invitations.map((inv: any) => 
      inv.gameId === gameId ? { ...inv, status: 'rejected' } : inv
    );
    localStorage.setItem('chess_invitations', JSON.stringify(updatedInvitations));
    setGameInvitation(null);
  };

  const sendGameMove = (move: any) => {
    if (!currentGame || !user) return;

    const games = JSON.parse(localStorage.getItem('chess_active_games') || '[]');
    const updatedGames = games.map((game: any) => {
      if (game.id === currentGame) {
        return {
          ...game,
          gameState: move,
          lastMoveBy: user.id,
          lastMoveAt: Date.now()
        };
      }
      return game;
    });
    localStorage.setItem('chess_active_games', JSON.stringify(updatedGames));
  };

  const value: WebSocketContextType = {
    onlineUsers,
    sendGameInvitation,
    acceptGameInvitation,
    rejectGameInvitation,
    gameInvitation,
    currentGame,
    gameState,
    sendGameMove,
    isConnected,
  };

  return <WebSocketContext.Provider value={value}>{children}</WebSocketContext.Provider>;
};