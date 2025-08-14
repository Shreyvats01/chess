import React, { createContext, useContext, useState, useEffect, ReactNode } from 'react';
import { useAuth } from './AuthContext';
import  io, { Socket } from 'socket.io-client';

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
  playerColor: 'white' | 'black' | null;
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

const SERVER_URL = 'http://localhost:3001'; // Change this to your server URL

export const WebSocketProvider: React.FC<WebSocketProviderProps> = ({ children }) => {
  const { user, isAuthenticated } = useAuth();
  const [socket, setSocket] = useState<typeof Socket | null>(null);
  const [onlineUsers, setOnlineUsers] = useState<OnlineUser[]>([]);
  const [gameInvitation, setGameInvitation] = useState<GameInvitation | null>(null);
  const [currentGame, setCurrentGame] = useState<string | null>(null);
  const [gameState, setGameState] = useState<any>(null);
  const [isConnected, setIsConnected] = useState(false);
  const [playerColor, setPlayerColor] = useState<'white' | 'black' | null>(null);

  useEffect(() => {
    if (!isAuthenticated || !user) {
      if (socket) {
        socket.disconnect();
        setSocket(null);
      }
      return;
    }

    // Connect to server
    const newSocket = io(SERVER_URL);
    setSocket(newSocket);

    // Connection events
    newSocket.on('connect', () => {
      console.log('Connected to server');
      setIsConnected(true);
      
      // Authenticate with server
      newSocket.emit('authenticate', {
        id: user.id,
        name: user.name,
        email: user.email
      });
    });

    newSocket.on('disconnect', () => {
      console.log('Disconnected from server');
      setIsConnected(false);
    });

    // Online users update
    newSocket.on('online_users_update', (users: OnlineUser[]) => {
      setOnlineUsers(users.filter(u => u.id !== user.id)); // Exclude self
    });

    // Game invitation received
    newSocket.on('game_invitation_received', (invitation: GameInvitation) => {
      console.log('Game invitation received:', invitation);
      setGameInvitation(invitation);
    });

    // Game started
    newSocket.on('game_started', (data: { gameId: string; playerColor: 'white' | 'black' }) => {
      console.log('Game started:', data);
      setCurrentGame(data.gameId);
      setPlayerColor(data.playerColor);
      setGameInvitation(null);
    });

    // Game state update
    newSocket.on('game_state_update', (newGameState: any) => {
      console.log('Game state updated:', newGameState);
      setGameState(newGameState);
    });

    // Game invitation rejected
    newSocket.on('game_invitation_rejected', (data: { gameId: string }) => {
      console.log('Game invitation rejected');
      // You can show a notification here if needed
    });

    // Error handling
    newSocket.on('error', (error: { message: string }) => {
      console.error('Socket error:', error.message);
    });

    return () => {
      newSocket.disconnect();
    };
  }, [user, isAuthenticated]);

  const sendGameInvitation = (toUserId: string) => {
    if (socket && isConnected) {
      socket.emit('send_game_invitation', { toUserId });
    }
  };

  const acceptGameInvitation = (gameId: string) => {
    if (socket && isConnected) {
      socket.emit('accept_game_invitation', { gameId });
    }
  };

  const rejectGameInvitation = (gameId: string) => {
    if (socket && isConnected) {
      socket.emit('reject_game_invitation', { gameId });
      setGameInvitation(null);
    }
  };

  const sendGameMove = (move: any) => {
    if (socket && isConnected && currentGame) {
      socket.emit('game_move', {
        gameId: currentGame,
        gameState: move
      });
    }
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
    playerColor,
  };

  return <WebSocketContext.Provider value={value}>{children}</WebSocketContext.Provider>;
};