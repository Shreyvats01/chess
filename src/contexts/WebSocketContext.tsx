import React, {
  createContext,
  useContext,
  useState,
  useEffect,
  type ReactNode,
} from "react";
import { useAuth } from "./AuthContext";
import { io, type Socket } from "socket.io-client";

/** === (Optional) Strong types for events === */
type ServerToClientEvents = {
  online_users_update: (users: OnlineUser[]) => void;
  game_invitation_received: (inv: GameInvitation) => void;
  game_started: (data: { gameId: string; playerColor: "white" | "black" }) => void;
  game_state_update: (state: any) => void;
  game_invitation_rejected: (data: { gameId: string }) => void;
  connect: () => void;
  disconnect: () => void;
  error: (err: { message: string }) => void;
};
type ClientToServerEvents = {
  authenticate: (payload: { id: string; name: string; email: string }) => void;
  send_game_invitation: (payload: { toUserId: string }) => void;
  accept_game_invitation: (payload: { gameId: string }) => void;
  reject_game_invitation: (payload: { gameId: string }) => void;
  game_move: (payload: { gameId: string; gameState: any }) => void;
};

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
  playerColor: "white" | "black" | null;
}

const WebSocketContext = createContext<WebSocketContextType | undefined>(
  undefined
);

export const useWebSocket = () => {
  const context = useContext(WebSocketContext);
  if (!context) throw new Error("useWebSocket must be used within a WebSocketProvider");
  return context;
};

interface WebSocketProviderProps {
  children: ReactNode;
}

const SERVER_URL = "http://localhost:3001"; // adjust as needed

export const WebSocketProvider: React.FC<WebSocketProviderProps> = ({ children }) => {
  const { user, isAuthenticated } = useAuth();

  // ✅ Socket instance type (no `typeof Socket`)
  const [socket, setSocket] = useState<
    Socket<ServerToClientEvents, ClientToServerEvents> | null
  >(null);

  const [onlineUsers, setOnlineUsers] = useState<OnlineUser[]>([]);
  const [gameInvitation, setGameInvitation] = useState<GameInvitation | null>(null);
  const [currentGame, setCurrentGame] = useState<string | null>(null);
  const [gameState, setGameState] = useState<any>(null);
  const [isConnected, setIsConnected] = useState(false);
  const [playerColor, setPlayerColor] = useState<"white" | "black" | null>(null);

  useEffect(() => {
    // if user logs out or not ready → disconnect any existing socket
    if (!isAuthenticated || !user) {
      socket?.disconnect();
      setSocket(null);
      setOnlineUsers([]);
      setGameInvitation(null);
      setCurrentGame(null);
      setGameState(null);
      setIsConnected(false);
      setPlayerColor(null);
      return;
    }

    // create a fresh socket (autoConnect true by default)
    const s: Socket<ServerToClientEvents, ClientToServerEvents> = io(SERVER_URL, {
      transports: ["websocket", "polling"],
      withCredentials: true,
    });

    setSocket(s);

    // ---- listeners ----
    s.on("connect", () => {
      setIsConnected(true);
      // authenticate after connection
      s.emit("authenticate", {
        id: user.id,
        name: user.name,
        email: user.email,
      });
    });

    s.on("disconnect", () => {
      setIsConnected(false);
    });

    s.on("online_users_update", (users) => {
      setOnlineUsers(users.filter((u) => u.id !== user.id));
    });

    s.on("game_invitation_received", (invitation) => {
      setGameInvitation(invitation);
    });

    s.on("game_started", ({ gameId, playerColor }) => {
      setCurrentGame(gameId);
      setPlayerColor(playerColor);
      setGameInvitation(null);
    });

    s.on("game_state_update", (newState) => {
      setGameState(newState);
    });

    s.on("game_invitation_rejected", () => {
      // optionally show a toast/notification
    });

    s.on("error", (err) => {
      console.error("Socket error:", err?.message);
    });

    // cleanup
    return () => {
      s.removeAllListeners();
      s.disconnect();
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [isAuthenticated, user?.id]); // keep deps minimal to avoid duplicate listeners

  // ---- action wrappers ----
  const sendGameInvitation = (toUserId: string) => {
    socket?.emit("send_game_invitation", { toUserId });
  };

  const acceptGameInvitation = (gameId: string) => {
    socket?.emit("accept_game_invitation", { gameId });
  };

  const rejectGameInvitation = (gameId: string) => {
    socket?.emit("reject_game_invitation", { gameId });
    setGameInvitation(null);
  };

  const sendGameMove = (move: any) => {
    if (!currentGame) return;
    socket?.emit("game_move", { gameId: currentGame, gameState: move });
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
