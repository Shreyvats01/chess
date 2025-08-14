// src/components/Home.tsx
import React from 'react';
import { useAuth } from '../contexts/AuthContext';
import { Users, Monitor, LogOut } from 'lucide-react';

interface HomeProps {
  onPlayOffline: () => void;
  onPlayMultiplayer: () => void;
}

export const Home: React.FC<HomeProps> = ({ onPlayOffline, onPlayMultiplayer }) => {
  const { user, logout } = useAuth();

  return (
    <div className="min-h-screen bg-gradient-to-br from-amber-50 via-amber-100 to-amber-200 flex items-center justify-center p-8">
      <div className="bg-white/95 backdrop-blur-sm rounded-2xl p-8 shadow-2xl w-full max-w-2xl border-2 border-white/60">
        {/* Header */}
        <div className="text-center mb-8">
          <h1 className="text-6xl font-bold text-amber-900 mb-2 drop-shadow-lg">♔ Chess Master ♛</h1>
          <p className="text-xl text-amber-800 font-medium">Welcome back, {user?.name}!</p>
        </div>

        {/* User Info */}
        <div className="bg-amber-50 rounded-lg p-4 mb-8 border-2 border-amber-200">
          <div className="flex justify-between items-center">
            <div>
              <p className="text-lg font-semibold text-amber-900">{user?.name}</p>
              <p className="text-amber-700">{user?.email}</p>
            </div>
            <button
              onClick={logout}
              className="flex items-center gap-2 px-4 py-2 bg-red-100 hover:bg-red-200 text-red-700 rounded-lg transition-colors"
            >
              <LogOut className="w-4 h-4" />
              Logout
            </button>
          </div>
        </div>

        {/* Game Mode Selection */}
        <div className="space-y-6">
          <h2 className="text-2xl font-bold text-center text-amber-900 mb-6">Choose Game Mode</h2>
          
          <div className="grid gap-4 md:grid-cols-2">
            {/* Offline Mode */}
            <button
              onClick={onPlayOffline}
              className="group bg-gradient-to-br from-blue-500 to-blue-600 hover:from-blue-600 hover:to-blue-700 text-white p-8 rounded-xl shadow-lg hover:shadow-xl transform hover:scale-105 transition-all duration-300"
            >
              <div className="flex flex-col items-center space-y-4">
                <div className="p-4 bg-white/20 rounded-full group-hover:bg-white/30 transition-colors">
                  <Monitor className="w-12 h-12" />
                </div>
                <div className="text-center">
                  <h3 className="text-2xl font-bold mb-2">Offline Mode</h3>
                  <p className="text-blue-100">Play against a friend on the same device</p>
                </div>
              </div>
            </button>

            {/* Multiplayer Mode */}
            <button
              onClick={onPlayMultiplayer}
              className="group bg-gradient-to-br from-green-500 to-green-600 hover:from-green-600 hover:to-green-700 text-white p-8 rounded-xl shadow-lg hover:shadow-xl transform hover:scale-105 transition-all duration-300"
            >
              <div className="flex flex-col items-center space-y-4">
                <div className="p-4 bg-white/20 rounded-full group-hover:bg-white/30 transition-colors">
                  <Users className="w-12 h-12" />
                </div>
                <div className="text-center">
                  <h3 className="text-2xl font-bold mb-2">Multiplayer</h3>
                  <p className="text-green-100">Challenge players online</p>
                </div>
              </div>
            </button>
          </div>
        </div>

        {/* Instructions */}
        <div className="mt-8 text-center text-amber-800">
          <p className="text-sm">
            🎯 Choose your preferred game mode to start playing chess
          </p>
        </div>
      </div>
    </div>
  );
};