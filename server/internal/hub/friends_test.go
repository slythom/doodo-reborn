package hub

import (
	"net/http/httptest"
	"testing"
	"time"

	"doodo/internal/protocol"

	"github.com/coder/websocket"
)

// Flow ami complet (§2.3) : demande par pseudo → notice à la cible →
// acceptation → liste avec présence → invitation en salle.
func TestFriendsFlow(t *testing.T) {
	st := openStore(t)
	h := New(st)
	srv := httptest.NewServer(h.Handler())
	defer srv.Close()
	wsURL := "ws" + srv.URL[4:] + "/ws"

	alice := dial(t, wsURL)
	defer alice.ws.Close(websocket.StatusNormalClosure, "")
	hello(t, alice, "alice")
	alice.send(t, map[string]any{"type": "register", "name": "alice", "email": "a@x.fr", "pass": "motdepasse42"})
	alice.recv(t, "account", 5*time.Second)

	bob := dial(t, wsURL)
	defer bob.ws.Close(websocket.StatusNormalClosure, "")
	hello(t, bob, "bob")
	bob.send(t, map[string]any{"type": "register", "name": "bob", "email": "b@x.fr", "pass": "motdepasse42"})
	bob.recv(t, "account", 5*time.Second)

	// Un invité ne peut pas ajouter d'ami.
	carol := dial(t, wsURL)
	defer carol.ws.Close(websocket.StatusNormalClosure, "")
	hello(t, carol, "carol")
	carol.send(t, map[string]any{"type": "friend_add", "target": "alice"})
	if e := recvErr(t, carol); e.Code != "guest" {
		t.Fatalf("attendu guest, got %+v", e)
	}

	// Demande par pseudo → bob reçoit une notice friend_request.
	alice.send(t, map[string]any{"type": "friend_add", "target": "bob"})
	n := decode[protocol.Notice](t, bob.recv(t, "notice", 3*time.Second))
	if n.Kind != "friend_request" || n.From != "alice" {
		t.Fatalf("notice: %+v", n)
	}
	l := decode[protocol.FriendsList](t, alice.recv(t, "friends", 3*time.Second))
	if len(l.RequestsOut) != 1 || l.RequestsOut[0].Pseudo != "bob" {
		t.Fatalf("requests_out: %+v", l)
	}
	lb := decode[protocol.FriendsList](t, bob.recv(t, "friends", 3*time.Second))
	if len(lb.RequestsIn) != 1 {
		t.Fatalf("requests_in: %+v", lb)
	}
	aliceID := lb.RequestsIn[0].ID

	// bob accepte la demande d'alice → notice + listes à jour des 2 côtés.
	bob.send(t, map[string]any{"type": "friend_accept", "friend": aliceID})
	n = decode[protocol.Notice](t, alice.recv(t, "notice", 3*time.Second))
	if n.Kind != "friend_accepted" {
		t.Fatalf("notice accepted: %+v", n)
	}
	l = decode[protocol.FriendsList](t, alice.recv(t, "friends", 3*time.Second))
	if len(l.Friends) != 1 || l.Friends[0].Pseudo != "bob" ||
		l.Friends[0].Presence != "online" {
		t.Fatalf("friends alice: %+v", l.Friends)
	}
	lb = decode[protocol.FriendsList](t, bob.recv(t, "friends", 3*time.Second))
	if len(lb.Friends) != 1 || lb.Friends[0].Pseudo != "alice" {
		t.Fatalf("friends bob: %+v", lb.Friends)
	}

	// Invitation : alice crée une salle puis invite bob → notice+code.
	alice.send(t, map[string]any{"type": "create"})
	v := decode[protocol.View](t, alice.recv(t, "room_state", 3*time.Second))
	alice.send(t, map[string]any{"type": "friend_invite", "friend": l.Friends[0].ID})
	n = decode[protocol.Notice](t, bob.recv(t, "notice", 3*time.Second))
	if n.Kind != "friend_invite" || n.Code != v.Code || n.From != "alice" {
		t.Fatalf("invite: %+v vs code %s", n, v.Code)
	}
	// Inviter sans salle → erreur.
	bob.send(t, map[string]any{"type": "friend_invite", "friend": aliceID})
	if e := recvErr(t, bob); e.Code != "no_room" {
		t.Fatalf("attendu no_room, got %+v", e)
	}
}

