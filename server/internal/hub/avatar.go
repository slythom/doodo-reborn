// Avatars (§2.5) : upload et service HTTP — séparés du canal WS (JSON)
// pour ne pas encombrer le protocole de blobs base64.
//
//	POST /avatar           Authorization: Bearer <jeton> → PNG 128×128
//	GET  /avatars/{key}.png → le blob (public : les avatars sont visibles)
//
// L'upload est normalisé côté serveur : décodage png/jpeg/webp, recadrage
// carré centré, redimension 128×128, ré-encodage PNG — le client n'a pas
// à maitriser le format source.
package hub

import (
	"bytes"
	"encoding/hex"
	"image"
	"image/png"
	"io"
	"log/slog"
	"net/http"
	"strings"
	"time"

	"golang.org/x/image/draw"

	_ "golang.org/x/image/webp" // décodage webp
	_ "image/jpeg"              // décodage jpeg
)

const (
	avatarSize    = 128         // px de côté — badge profil et futurs emplacements
	avatarMaxBody = 1024 * 1024 // 1 Mio — largement assez pour une photo de tél.
	avatarMaxDim  = 4096        // px — un 1 Mio compressé peut décoder en 100+ Mio
)

// avatarUpload : POST /avatar — Authorization: Bearer <jeton de session>.
// Le jeton doit être lié à un compte (les invités n'ont pas d'avatar).
func (h *Hub) avatarUpload(w http.ResponseWriter, r *http.Request) {
	if h.store == nil {
		http.Error(w, "comptes indisponibles", http.StatusServiceUnavailable)
		return
	}
	tok := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
	if tok == "" || tok == r.Header.Get("Authorization") {
		http.Error(w, "jeton manquant", http.StatusUnauthorized)
		return
	}
	aid, err := h.store.TokenAccount(tok)
	if err != nil || aid == 0 {
		http.Error(w, "compte requis", http.StatusForbidden)
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, avatarMaxBody)
	body, err := io.ReadAll(r.Body)
	if err != nil {
		http.Error(w, "image trop lourde (1 Mio max)", http.StatusRequestEntityTooLarge)
		return
	}
	// DecodeConfig d'abord : les dimensions déclarées en en-tête sont
	// contrôlées AVANT l'allocation du décodage — sinon une image 1 Mio
	// compressée déclarant 30000×30000 px épuise la mémoire (audit #11).
	cfg, _, err := image.DecodeConfig(bytes.NewReader(body))
	if err != nil {
		http.Error(w, "format d'image non reconnu (png, jpeg, webp)", http.StatusBadRequest)
		return
	}
	if cfg.Width <= 0 || cfg.Height <= 0 || cfg.Width > avatarMaxDim || cfg.Height > avatarMaxDim {
		http.Error(w, "dimensions d'image excessives", http.StatusBadRequest)
		return
	}
	src, _, err := image.Decode(bytes.NewReader(body))
	if err != nil {
		http.Error(w, "format d'image non reconnu (png, jpeg, webp)", http.StatusBadRequest)
		return
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, squareThumb(src, avatarSize)); err != nil {
		http.Error(w, "encodage impossible", http.StatusInternalServerError)
		return
	}
	if err := h.store.SetAvatar(aid, buf.Bytes()); err != nil {
		slog.Error("set avatar", "err", err)
		http.Error(w, "enregistrement impossible", http.StatusInternalServerError)
		return
	}
	// Invalide le cache de badge : la prochaine vue porte le nouvel avatar.
	h.mu.Lock()
	if s := h.sessions[tok]; s != nil {
		s.metaAt = time.Time{}
	}
	h.mu.Unlock()
	slog.Info("avatar", "account", aid, "bytes", buf.Len())
	w.WriteHeader(http.StatusNoContent)
}

// avatarServe : GET /avatars/{key}.png — public, cache 1 h. La clé est
// opacifiante (128 bits) : l'id séquentiel rendait tous les avatars
// énumérables (audit bas).
func (h *Hub) avatarServe(w http.ResponseWriter, r *http.Request) {
	if h.store == nil {
		http.NotFound(w, r)
		return
	}
	key := strings.TrimSuffix(r.PathValue("key"), ".png")
	if len(key) != 32 {
		http.NotFound(w, r)
		return
	}
	if raw, err := hex.DecodeString(key); err != nil || len(raw) != 16 {
		http.NotFound(w, r)
		return
	}
	b, err := h.store.AvatarByKey(key)
	if err != nil || len(b) == 0 {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", "image/png")
	w.Header().Set("Cache-Control", "public, max-age=3600")
	_, _ = w.Write(b)
}

// squareThumb : recadrage carré centré + redimension bilinéaire.
func squareThumb(src image.Image, size int) *image.RGBA {
	b := src.Bounds()
	w, hgt := b.Dx(), b.Dy()
	side := min(w, hgt)
	crop := image.Rect(b.Min.X+(w-side)/2, b.Min.Y+(hgt-side)/2, 0, 0)
	crop.Max.X = crop.Min.X + side
	crop.Max.Y = crop.Min.Y + side
	dst := image.NewRGBA(image.Rect(0, 0, size, size))
	draw.ApproxBiLinear.Scale(dst, dst.Bounds(), src, crop, draw.Src, nil)
	return dst
}
