// Avatars (§2.5) : upload et service HTTP — séparés du canal WS (JSON)
// pour ne pas encombrer le protocole de blobs base64.
//
//	POST /avatar           Authorization: Bearer <jeton> → PNG 128×128
//	GET  /avatars/{id}.png → le blob (public : les avatars sont visibles)
//
// L'upload est normalisé côté serveur : décodage png/jpeg/webp, recadrage
// carré centré, redimension 128×128, ré-encodage PNG — le client n'a pas
// à maitriser le format source.
package hub

import (
	"bytes"
	"image"
	"image/png"
	"io"
	"log/slog"
	"net/http"
	"strconv"
	"strings"

	"golang.org/x/image/draw"

	_ "image/jpeg"           // décodage jpeg
	_ "golang.org/x/image/webp" // décodage webp
)

const (
	avatarSize    = 128          // px de côté — badge profil et futurs emplacements
	avatarMaxBody = 1024 * 1024  // 1 Mio — largement assez pour une photo de tél.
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
	slog.Info("avatar", "account", aid, "bytes", buf.Len())
	w.WriteHeader(http.StatusNoContent)
}

// avatarServe : GET /avatars/{id}.png — public, cache 1 h.
func (h *Hub) avatarServe(w http.ResponseWriter, r *http.Request) {
	if h.store == nil {
		http.NotFound(w, r)
		return
	}
	name := r.PathValue("id")
	id, err := strconv.ParseInt(strings.TrimSuffix(name, ".png"), 10, 64)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	b, err := h.store.Avatar(id)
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
