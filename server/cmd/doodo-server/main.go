// doodo-server : serveur de jeu Doodo (WebSocket + hub de rooms).
// Dev : go run ./cmd/doodo-server — écoute sur :8080 (ws://localhost:8080/ws).
package main

import (
	"io"
	"log/slog"
	"net/http"
	"os"
	"time"

	"doodo/internal/hub"
	"doodo/internal/store"
)

func main() {
	// DOODO_LOG_LEVEL=debug affiche les pings keep-alive (#29) et autres
	// détails — Info par défaut pour garder les logs exploitables.
	level := slog.LevelInfo
	if os.Getenv("DOODO_LOG_LEVEL") == "debug" {
		level = slog.LevelDebug
	}
	// DOODO_LOG_FILE duplique les logs vers un fichier (append) en plus de
	// stderr/journald — utilisé par le receiver filelog du collector SigNoz.
	out := io.Writer(os.Stderr)
	if p := os.Getenv("DOODO_LOG_FILE"); p != "" {
		if f, err := os.OpenFile(p, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o644); err == nil {
			defer func() { _ = f.Close() }()
			out = io.MultiWriter(os.Stderr, f)
		} else {
			slog.Error("log file open", "path", p, "err", err)
		}
	}
	slog.SetDefault(slog.New(slog.NewTextHandler(out,
		&slog.HandlerOptions{Level: level})))
	addr := os.Getenv("DOODO_ADDR")
	if addr == "" {
		addr = ":8080"
	}
	// Persistance v1 : DOODO_DB = chemin SQLite (défaut ./doodo.db).
	// DOODO_DB=off désactive — utile pour des tests sans stockage.
	var st *store.Store
	if dbPath := os.Getenv("DOODO_DB"); dbPath != "off" {
		if dbPath == "" {
			dbPath = "doodo.db"
		}
		var err error
		st, err = store.Open(dbPath)
		if err != nil {
			slog.Error("store open", "path", dbPath, "err", err)
			os.Exit(1)
		}
		defer func() { _ = st.Close() }()
		slog.Info("store", "path", dbPath)
	}
	h := hub.New(st)
	slog.Info("doodo-server", "addr", addr)
	// Timeouts explicites (audit : ReadHeaderTimeout contre les connexions
	// qui traînent des requêtes partielles). Pas de WriteTimeout global —
	// les connexions WS sont longues par nature.
	srv := &http.Server{
		Addr:              addr,
		Handler:           h.Handler(),
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       30 * time.Second,
		IdleTimeout:       120 * time.Second,
	}
	if err := srv.ListenAndServe(); err != nil {
		slog.Error("serveur arrêté", "err", err)
		os.Exit(1)
	}
}
