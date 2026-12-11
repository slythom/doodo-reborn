package hub

import (
	"net/http/httptest"
	"testing"
)

// clientIP : clé du throttle auth — un client ne doit pas pouvoir choisir
// sa clé (audit 2026-12-11 bis #1).
func TestClientIP(t *testing.T) {
	cases := []struct {
		name       string
		remoteAddr string
		xff        string
		want       string
	}{
		// Derrière le reverse proxy local : le dernier saut XFF est
		// l'IP vue par Caddy — les sauts précédents sont forgeables.
		{"proxy sans xff", "127.0.0.1:8080", "", "127.0.0.1"},
		{"proxy xff simple", "127.0.0.1:8080", "203.0.113.7", "203.0.113.7"},
		{"proxy xff chaîne", "127.0.0.1:8080", "1.1.1.1, 2.2.2.2, 203.0.113.7", "203.0.113.7"},
		{"proxy xff forgé en tête ignoré", "127.0.0.1:8080", "9.9.9.9, 203.0.113.7", "203.0.113.7"},
		{"proxy ipv6 loopback", "[::1]:8080", "203.0.113.7", "203.0.113.7"},
		{"proxy xff vide retombe sur remoteaddr", "127.0.0.1:8080", " , ", "127.0.0.1"},
		// Port exposé directement : XFF ignoré, jamais honoré.
		{"direct xff ignoré", "198.51.100.4:5000", "9.9.9.9", "198.51.100.4"},
		{"direct sans xff", "198.51.100.4:5000", "", "198.51.100.4"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			r := httptest.NewRequest("GET", "/ws", nil)
			r.RemoteAddr = tc.remoteAddr
			if tc.xff != "" {
				r.Header.Set("X-Forwarded-For", tc.xff)
			}
			if got := clientIP(r); got != tc.want {
				t.Fatalf("clientIP = %q, want %q", got, tc.want)
			}
		})
	}
}

// Le throttle doit isoler les clés : deux IPs distinctes ont chacune leur
// budget de 5 tentatives/min.
func TestThrottleKeyIsolation(t *testing.T) {
	for i := 0; i < 5; i++ {
		if !throttle("10.0.0.1") {
			t.Fatal("premier budget devrait passer")
		}
	}
	if throttle("10.0.0.1") {
		t.Fatal("6e tentative en une minute devrait être bloquée")
	}
	if !throttle("10.0.0.2") {
		t.Fatal("une autre IP a son propre budget")
	}
}
