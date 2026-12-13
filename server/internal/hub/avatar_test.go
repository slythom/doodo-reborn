package hub

import (
	"bytes"
	"image"
	"image/png"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
)

// Avatar : upload PNG → recadré 128×128 → servi sur /avatars/{id}.png ;
// refus sans compte / sans jeton.
func TestAvatarUploadAndServe(t *testing.T) {
	st := openStore(t)
	h := New(st)
	srv := httptest.NewServer(h.Handler())
	defer srv.Close()

	// Compte + jeton lié.
	aid, _ := st.CreateAccount("av", "av@x.fr", "h")
	acct, err := st.AccountByID(aid)
	if err != nil || len(acct.AvatarKey) != 32 {
		t.Fatalf("clé d'avatar attendue à la création: key=%q err=%v", acct.AvatarKey, err)
	}
	_ = st.UpsertToken("tok-av")
	_ = st.LinkAccount("tok-av", aid)

	// Image source 200×100 non carrée → doit ressortir 128×128.
	src := image.NewRGBA(image.Rect(0, 0, 200, 100))
	var buf bytes.Buffer
	if err := png.Encode(&buf, src); err != nil {
		t.Fatal(err)
	}

	req, _ := http.NewRequest("POST", srv.URL+"/avatar", &buf)
	req.Header.Set("Authorization", "Bearer tok-av")
	resp, err := http.DefaultClient.Do(req)
	if err != nil || resp.StatusCode != 204 {
		t.Fatalf("upload: code=%v err=%v", resp.StatusCode, err)
	}
	_ = resp.Body.Close()

	// Sans jeton → 401 ; jeton invité → 403.
	resp2, _ := http.Post(srv.URL+"/avatar", "application/octet-stream", &buf)
	_ = resp2.Body.Close()
	if resp2.StatusCode != 401 {
		t.Fatalf("sans jeton attendu 401, got %d", resp2.StatusCode)
	}
	_ = st.UpsertToken("tok-guest")
	req3, _ := http.NewRequest("POST", srv.URL+"/avatar", &buf)
	req3.Header.Set("Authorization", "Bearer tok-guest")
	resp3, _ := http.DefaultClient.Do(req3)
	_ = resp3.Body.Close()
	if resp3.StatusCode != 403 {
		t.Fatalf("invité attendu 403, got %d", resp3.StatusCode)
	}

	// GET : 200 image/png, dimensions 128×128.
	resp4, err := http.Get(srv.URL + "/avatars/" + acct.AvatarKey + ".png")
	if err != nil || resp4.StatusCode != 200 {
		t.Fatalf("serve: code=%v err=%v", resp4.StatusCode, err)
	}
	body, _ := io.ReadAll(resp4.Body)
	_ = resp4.Body.Close()
	img, err := png.Decode(bytes.NewReader(body))
	if err != nil {
		t.Fatalf("blob non décodable: %v", err)
	}
	if img.Bounds().Dx() != 128 || img.Bounds().Dy() != 128 {
		t.Fatalf("avatar attendu 128×128, got %v", img.Bounds())
	}
	// Inconnu → 404.
	resp5, _ := http.Get(srv.URL + "/avatars/999.png")
	_ = resp5.Body.Close()
	if resp5.StatusCode != 404 {
		t.Fatalf("inconnu attendu 404, got %d", resp5.StatusCode)
	}
}
