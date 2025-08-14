const express = require('express');
const http = require('http');
const socketIo = require('socket.io');
const cors = require('cors');
const { v4: uuidv4 } = require('uuid');

const app = express();
const server = http.createServer(app);
const io = socketIo(server, {
  cors: {
    origin: "*",
    methods: ["GET", "POST"]
  }
});

// Middleware
app.use(cors());
app.use(express.json());

// In-memory storage (in production, use a database)
const users = new Map();
const games = new Map();
const gameInvitations = new Map();

// Routes
app.get('/api/health', (req, res) => {
  res.json({ status: 'ok', message: 'Chess server is running!' });
});

// Auth routes
app.post('/api/auth/register', (req, res) => {
  const { name, email, password } = req.body;
  
  // Check if user exists
  const existingUser = Array.from(users.values()).find(user => user.email === email);
  if (existingUser) {
    return res.status(400).json({ error: 'User already exists' });
  }
  
  // Create new user
  const userId = uuidv4();
  const user = {
    id: userId,
    name,
    email,
    password, // In production, hash this!
    createdAt: new Date().toISOString()
  };
  
  users.set(userId, user);
  
  // Return user without password
  const { password: _, ...userWithoutPassword } = user;
  res.status(201).json({ user: userWithoutPassword });
});

app.post('/api/auth/login', (req, res) => {
  const { email, password } = req.body;
  
  const user = Array.from(users.values()).find(u => u.email === email && u.password === password);
  if (!user) {
    return res.status(401).json({ error: 'Invalid credentials' });
  }
  
  // Return user without password
  const { password: _, ...userWithoutPassword } = user;
  res.json({ user: userWithoutPassword });
});

// Socket.io connection handling
io.on('connection', (socket) => {
  console.log('User connected:', socket.id);

  // User authentication
  socket.on('authenticate', (userData) => {
    socket.userId = userData.id;
    socket.userName = userData.name;
    socket.userEmail = userData.email;
    
    // Broadcast updated online users
    broadcastOnlineUsers();
    
    console.log(`User authenticated: ${userData.name}`);
  });

  // Handle game invitations
  socket.on('send_game_invitation', (data) => {
    const { toUserId } = data;
    const fromUser = {
      id: socket.userId,
      name: socket.userName,
      email: socket.userEmail
    };
    
    const gameId = uuidv4();
    const invitation = {
      gameId,
      from: fromUser,
      to: users.get(toUserId),
      status: 'pending',
      createdAt: Date.now()
    };
    
    gameInvitations.set(gameId, invitation);
    
    // Send invitation to target user
    const targetSocket = getSocketByUserId(toUserId);
    if (targetSocket) {
      targetSocket.emit('game_invitation_received', invitation);
    }
    
    console.log(`Game invitation sent from ${socket.userName} to ${users.get(toUserId)?.name}`);
  });

  // Accept game invitation
  socket.on('accept_game_invitation', (data) => {
    const { gameId } = data;
    const invitation = gameInvitations.get(gameId);
    
    if (!invitation) {
      socket.emit('error', { message: 'Invitation not found' });
      return;
    }
    
    // Create game
    const game = {
      id: gameId,
      players: [invitation.from, invitation.to],
      status: 'active',
      gameState: null,
      currentPlayer: invitation.from.id, // Inviter starts as white
      createdAt: Date.now()
    };
    
    games.set(gameId, game);
    gameInvitations.delete(gameId);
    
    // Notify both players
    const fromSocket = getSocketByUserId(invitation.from.id);
    const toSocket = getSocketByUserId(invitation.to.id);
    
    if (fromSocket) {
      fromSocket.join(gameId);
      fromSocket.emit('game_started', { gameId, playerColor: 'white' });
    }
    
    if (toSocket) {
      toSocket.join(gameId);
      toSocket.emit('game_started', { gameId, playerColor: 'black' });
    }
    
    console.log(`Game started: ${gameId}`);
  });

  // Reject game invitation
  socket.on('reject_game_invitation', (data) => {
    const { gameId } = data;
    const invitation = gameInvitations.get(gameId);
    
    if (invitation) {
      gameInvitations.delete(gameId);
      
      // Notify inviter
      const fromSocket = getSocketByUserId(invitation.from.id);
      if (fromSocket) {
        fromSocket.emit('game_invitation_rejected', { gameId });
      }
    }
  });

  // Handle game moves
  socket.on('game_move', (data) => {
    const { gameId, gameState } = data;
    const game = games.get(gameId);
    
    if (!game) {
      socket.emit('error', { message: 'Game not found' });
      return;
    }
    
    // Verify player is part of the game
    const isPlayerInGame = game.players.some(player => player.id === socket.userId);
    if (!isPlayerInGame) {
      socket.emit('error', { message: 'Not authorized for this game' });
      return;
    }
    
    // Update game state
    game.gameState = gameState;
    game.lastMoveBy = socket.userId;
    game.lastMoveAt = Date.now();
    
    // Broadcast to other player in the game
    socket.to(gameId).emit('game_state_update', gameState);
    
    console.log(`Game move made in game: ${gameId}`);
  });

  // Handle disconnect
  socket.on('disconnect', () => {
    console.log('User disconnected:', socket.id);
    broadcastOnlineUsers();
  });

  // Helper function to get socket by user ID
  function getSocketByUserId(userId) {
    const sockets = io.sockets.sockets;
    for (let socket of sockets.values()) {
      if (socket.userId === userId) {
        return socket;
      }
    }
    return null;
  }

  // Broadcast online users to all connected clients
  function broadcastOnlineUsers() {
    const onlineUsers = [];
    const sockets = io.sockets.sockets;
    
    for (let socket of sockets.values()) {
      if (socket.userId) {
        onlineUsers.push({
          id: socket.userId,
          name: socket.userName,
          email: socket.userEmail
        });
      }
    }
    
    io.emit('online_users_update', onlineUsers);
  }
});

const PORT = process.env.PORT || 3001;
server.listen(PORT, () => {
  console.log(`Chess server running on port ${PORT}`);
  console.log(`Socket.io server ready for connections`);
});