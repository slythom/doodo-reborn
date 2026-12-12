package hub

import (
	"testing"

	"doodo/internal/protocol"
)

// Audit bis #2 : la file matchmaking doit être purgée quand la session
// quitte, crée/rejoint une salle, ou se déconnecte — sinon des fantômes
// sont matchés (membre connecté sans connexion → salle immortelle).

func mkSession(t *testing.T, h *Hub, token string, withConn bool) (*session, *conn) {
	t.Helper()
	s := &session{token: token}
	h.mu.Lock()
	h.sessions[token] = s
	var c *conn
	if withConn {
		c = &conn{send: make(chan []byte, sendBuffer), done: make(chan struct{})}
		h.conns[token] = c
	}
	h.mu.Unlock()
	return s, c
}

func TestLeaveDequeuesMatchmaking(t *testing.T) {
	h := New(nil)
	s, c := mkSession(t, h, "t1", true)
	h.quickMatch(c, s)
	h.mu.Lock()
	n := len(h.queue)
	h.mu.Unlock()
	if n != 1 {
		t.Fatalf("queue=%d, want 1", n)
	}
	h.leave(s)
	h.mu.Lock()
	defer h.mu.Unlock()
	if len(h.queue) != 0 {
		t.Fatalf("leave devrait purger la file, queue=%d", len(h.queue))
	}
	if h.queueTmr != nil {
		t.Fatal("file vide : le timer doit être stoppé")
	}
}

func TestOnCloseDequeues(t *testing.T) {
	h := New(nil)
	s, c := mkSession(t, h, "t1", true)
	h.quickMatch(c, s)
	h.onClose(c, s)
	h.mu.Lock()
	defer h.mu.Unlock()
	if len(h.queue) != 0 {
		t.Fatalf("onClose devrait purger la file, queue=%d", len(h.queue))
	}
}

func TestMatchmakeSkipsDisconnectedAndBusy(t *testing.T) {
	h := New(nil)
	live, _ := mkSession(t, h, "live", true)
	dead, _ := mkSession(t, h, "dead", false)   // pas de conn — déconnecté
	busy, bc := mkSession(t, h, "busy", true)    // en salle entre-temps
	h.createRoom(bc, busy, protocol.ClientMsg{})
	h.mu.Lock()
	other := busy.room
	h.mu.Unlock()
	if other == nil {
		t.Fatal("busy devrait être dans sa propre salle")
	}

	h.matchmake([]queuedPlayer{
		{sess: dead, token: "dead", name: "dead"},
		{sess: busy, token: "busy", name: "busy"},
		{sess: live, token: "live", name: "live"},
	})

	h.mu.Lock()
	defer h.mu.Unlock()
	if dead.room != nil {
		t.Error("un déconnecté ne doit pas être matché")
	}
	if busy.room != other {
		t.Error("un joueur déjà en salle ne doit pas être déplacé")
	}
	if live.room == nil {
		t.Fatal("le joueur vivant et libre doit être matché")
	}
	humans := 0
	for _, m := range live.room.Members() {
		if !m.Bot {
			humans++
			if m.ID != "live" {
				t.Errorf("membre humain inattendu: %s", m.ID)
			}
		}
	}
	if humans != 1 {
		t.Errorf("humains dans la salle matchée=%d, want 1", humans)
	}
}
