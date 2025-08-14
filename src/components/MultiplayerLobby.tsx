// src/components/MultiplayerLobby.tsx
import React from 'react';
import { useAuth } from '../contexts/AuthContext';
import { useWebSocket } from '../contexts/WebSocketContext';
import { ArrowLeft, Users, Send, CheckCircle, XCircle, Wifi } from 'lucide-react';

interface MultiplayerLobbyProps {
  onBack: () => void;
  onStartGame: (gameId: string) => void;
}

export const MultiplayerLobby: React.FC<MultiplayerLobbyProps> = ({ onBack, onStartGame }) => {
  const { user } = useAuth();
  const { 
    onlineUsers, 
    sendGameInvitation, 
    acceptGameInvitation, 
    rejectGameInvitation, 
    gameInvitation,
    currentGame,
    isConnected 
  } = useWebSocket();

  React.useEffect(() => {
    if (currentGame) {
      onStartGame(currentGame);
    }
  }, [currentGame, onStartGame]);

  const handleSendInvitation = (userId: string) => {
    sendGameInvitation(userId);
  };

  const handleAcceptInvitation = () => {
    if (gameInvitation) {
      acceptGameInvitation(gameInvitation.gameId);
    }
  };

  const handleRejectInvitation = () => {
    if (gameInvitation) {
      rejectGameInvitation(gameInvitation.gameId);
    }
  };

  return (
    <div className="min-h-screen bg-gradient-to-br from-amber-50 via-amber-100 to-amber-200 p-8">
      <div className="max-w-6xl mx-auto">
        {/* Header */}
        <div className="bg-white/95 backdrop-blur-sm rounded-2xl p-6 shadow-2xl border-2 border-white/60 mb-6">
          <div className="flex items-center justify-between">
            <div className="flex items-center gap-4">
              <button
                onClick={onBack}
                className="flex items-center gap-2 px-4 py-2 bg-gray-200 hover:bg-gray-300 rounded-lg transition-colors"
              >
                <ArrowLeft className="w-5 h-5" />
                Back to Home
              </button>
              <h1 className="text-3xl font-bold text-amber-900">Multiplayer Lobby</h1>
            </div>
            <div className="flex items-center gap-2">
              <Wifi className={`w-5 h-5 ${isConnected ? 'text-green-600' : 'text-red-600'}`} />
              <span className={`text-sm font-medium ${isConnected ? 'text-green-600' : 'text-red-600'}`}>
                {isConnected ? 'Connected' : 'Disconnected'}
              </span>
            </div>
          </div>
        </div>

        <div className="grid md:grid-cols-3 gap-6">
          {/* Online Users Sidebar */}
          <div className="md:col-span-1">
            <div className="bg-white/95 backdrop-blur-sm rounded-2xl p-6 shadow-2xl border-2 border-white/60">
              <div className="flex items-center gap-2 mb-4">
                <Users className="w-6 h-6 text-amber-700" />
                <h2 className="text-xl font-bold text-amber-900">
                  Online Players ({onlineUsers.length})
                </h2>
              </div>
              
              <div className="space-y-3">
                {onlineUsers.length === 0 ? (
                  <div className="text-center py-8">
                    <p className="text-gray-500 mb-2">No other players online</p>
                    <p className="text-sm text-gray-400">
                      Share the app with friends to play together!
                    </p>
                  </div>
                ) : (
                  onlineUsers.map((onlineUser) => (
                    <div
                      key={onlineUser.id}
                      className="bg-amber-50 border-2 border-amber-200 rounded-lg p-4"
                    >
                      <div className="flex items-center justify-between">
                        <div>
                          <h3 className="font-semibold text-amber-900">{onlineUser.name}</h3>
                          <p className="text-sm text-amber-700">{onlineUser.email}</p>
                        </div>
                        <button
                          onClick={() => handleSendInvitation(onlineUser.id)}
                          className="flex items-center gap-1 px-3 py-2 bg-green-600 hover:bg-green-700 text-white text-sm rounded-lg transition-colors"
                        >
                          <Send className="w-4 h-4" />
                          Invite
                        </button>
                      </div>
                    </div>
                  ))
                )}
              </div>
            </div>
          </div>

          {/* Main Content */}
          <div className="md:col-span-2">
            <div className="bg-white/95 backdrop-blur-sm rounded-2xl p-6 shadow-2xl border-2 border-white/60">
              {gameInvitation ? (
                /* Game Invitation */
                <div className="text-center">
                  <h2 className="text-2xl font-bold text-amber-900 mb-6">Game Invitation!</h2>
                  
                  <div className="bg-blue-50 border-2 border-blue-200 rounded-lg p-6 mb-6">
                    <div className="flex items-center justify-center mb-4">
                      <div className="w-16 h-16 bg-blue-600 rounded-full flex items-center justify-center text-white text-2xl font-bold">
                        {gameInvitation.from.name.charAt(0).toUpperCase()}
                      </div>
                    </div>
                    
                    <h3 className="text-xl font-bold text-blue-900 mb-2">
                      {gameInvitation.from.name}
                    </h3>
                    <p className="text-blue-700 mb-4">
                      wants to play chess with you!
                    </p>
                    <p className="text-sm text-blue-600">
                      {gameInvitation.from.email}
                    </p>
                  </div>

                  <div className="flex gap-4 justify-center">
                    <button
                      onClick={handleAcceptInvitation}
                      className="flex items-center gap-2 px-6 py-3 bg-green-600 hover:bg-green-700 text-white font-bold rounded-lg transition-colors"
                    >
                      <CheckCircle className="w-5 h-5" />
                      Accept
                    </button>
                    <button
                      onClick={handleRejectInvitation}
                      className="flex items-center gap-2 px-6 py-3 bg-red-600 hover:bg-red-700 text-white font-bold rounded-lg transition-colors"
                    >
                      <XCircle className="w-5 h-5" />
                      Decline
                    </button>
                  </div>
                </div>
              ) : (
                /* Instructions */
                <div className="text-center py-12">
                  <h2 className="text-2xl font-bold text-amber-900 mb-6">Ready to Play!</h2>
                  
                  <div className="bg-amber-50 border-2 border-amber-200 rounded-lg p-6 mb-6">
                    <h3 className="text-lg font-semibold text-amber-900 mb-4">How to start a game:</h3>
                    <div className="text-left space-y-2 text-amber-800">
                      <p>1. See online players in the sidebar</p>
                      <p>2. Click "Invite" to challenge someone</p>
                      <p>3. Wait for them to accept your invitation</p>
                      <p>4. Game starts automatically once accepted!</p>
                    </div>
                  </div>

                  <div className="text-amber-700">
                    <p className="mb-2">
                      Currently logged in as: <span className="font-semibold">{user?.name}</span>
                    </p>
                    <p className="text-sm">
                      Waiting for other players to join...
                    </p>
                  </div>
                </div>
              )}
            </div>
          </div>
        </div>
      </div>
    </div>
  );
};