package hub

import (
	"io"
	"math/rand/v2"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"doodo/internal/game"
	"doodo/internal/protocol"
	"doodo/internal/room"
)

func TestJoinPage(t *testing.T) {
	h := New(nil)
	r := room.New("ABC123", &room.Member{ID: "u1", Name: "sly"},
		protocol.Options{
			Game:       game.Options{DicePerPlayer: 5, PacoJoker: true},
			MaxPlayers: 6,
		},
		rand.New(rand.NewPCG(1, 1+1)), func(_ []string, _ protocol.Envelope) {},
		func(d time.Duration, f func()) interface{ Stop() bool } {
			return time.AfterFunc(d, f)
		})
	h.mu.Lock()
	h.rooms["ABC123"] = r
	h.mu.Unlock()

	srv := httptest.NewServer(h.Handler())
	defer srv.Close()

	// Salle existante : la page affiche le code + l'état.
	resp, err := srv.Client().Get(srv.URL + "/join/ABC123")
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if resp.StatusCode != 200 || !strings.Contains(string(body), "ABC123") ||
		!strings.Contains(string(body), "En attente") {
		t.Fatalf("join: status=%d body=%s", resp.StatusCode, body)
	}

	// Salle inconnue : 200 + message explicite (le lien reste partageable).
	resp, err = srv.Client().Get(srv.URL + "/join/ZZZ999")
	if err != nil {
		t.Fatal(err)
	}
	body, _ = io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if resp.StatusCode != 200 || !strings.Contains(string(body), "introuvable") {
		t.Fatalf("inconnue: status=%d body=%s", resp.StatusCode, body)
	}

	// Code invalide : 404.
	resp, err = srv.Client().Get(srv.URL + "/join/<script>")
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != 404 {
		t.Fatalf("code invalide: status=%d, want 404", resp.StatusCode)
	}

	// Pas d'APK déployé : 404.
	resp, err = srv.Client().Get(srv.URL + "/doodo.apk")
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != 404 {
		t.Fatalf("apk absent: status=%d, want 404", resp.StatusCode)
	}
}
