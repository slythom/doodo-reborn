// Page d'invitation (lien de salle, §niveau 1 du partage) : GET /join/CODE
// sert une page web statique montrant le code + l'état de la salle, et un
// lien de téléchargement de l'APK. Le niveau 2 (Android App Links —
// ouverture directe dans l'app via intent-filter https, build gradle)
// reste à faire : voir ROADMAP.
package hub

import (
	"fmt"
	"html/template"
	"io"
	"net/http"
	"os"
	"regexp"
	"strconv"
)

var joinCodeRe = regexp.MustCompile(`^[A-Z0-9]{1,10}$`)

// apkPath : emplacement de l'APK servi sur /doodo.apk — DOODO_APK,
// défaut à côté de la base.
func apkPath() string {
	if p := os.Getenv("DOODO_APK"); p != "" {
		return p
	}
	return "/var/lib/doodo/doodo.apk"
}

// joinPage : page publique d'invitation — affiche le code, l'état de la
// salle (en attente / en cours / introuvable), copie presse-papiers et
// téléchargement de l'app.
func (h *Hub) joinPage(w http.ResponseWriter, r *http.Request) {
	code := r.PathValue("code")
	if !joinCodeRe.MatchString(code) {
		http.NotFound(w, r)
		return
	}
	h.mu.Lock()
	rm := h.rooms[code]
	h.mu.Unlock()

	status := "Salle introuvable ou terminée — demande un nouveau lien."
	if rm != nil {
		sum := rm.Summary()
		switch sum.State {
		case "lobby":
			status = fmt.Sprintf("En attente de joueurs — %d/%d", sum.Players, sum.MaxPlayers)
		case "playing":
			if sum.Options.Spectators {
				status = "Partie en cours — tu peux venir observer."
			} else {
				status = "Partie en cours — attends la revanche !"
			}
		default:
			status = "Salle terminée — demande un nouveau lien."
		}
	}
	_, apkErr := os.Stat(apkPath())

	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	_ = joinTpl.Execute(w, map[string]any{
		"Code":   code,
		"Status": status,
		"HasApk": apkErr == nil,
	})
}

// apkServe : téléchargement de l'APK (pour les invités sans l'app).
func (h *Hub) apkServe(w http.ResponseWriter, r *http.Request) {
	p := apkPath()
	f, err := os.Open(p)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	defer func() { _ = f.Close() }()
	st, err := f.Stat()
	if err != nil {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", "application/vnd.android.package-archive")
	w.Header().Set("Content-Disposition", `attachment; filename="doodo.apk"`)
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Accept-Ranges", "none")
	w.Header().Set("Content-Length", strconv.FormatInt(st.Size(), 10))
	// io.Copy au lieu de ServeFile : pas de gestion Range — une requête à
	// ranges multiples sur 58 Mio serait une amplification (audit mineur).
	_, _ = io.Copy(w, f)
}

var joinTpl = template.Must(template.New("join").Parse(`<!doctype html>
<html lang="fr">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Doodo — salle {{.Code}}</title>
<style>
body{background:#14100c;color:#e8dcc8;font-family:monospace;text-align:center;padding:2em 1em}
h1{font-size:2.2em;letter-spacing:.1em;margin:.3em 0}
.code{font-size:3em;color:#5aa0e0;letter-spacing:.3em;margin:.4em 0}
.status{color:#b8a888;margin-bottom:2em}
a.btn,button{display:block;margin:1em auto;padding:.9em 1.6em;max-width:20em;
background:#5aa0e0;color:#14100c;border:0;border-radius:6px;font:inherit;
font-size:1.1em;text-decoration:none;cursor:pointer}
a.dl{background:#8a6f3f}
.hint{color:#6a5f4f;font-size:.85em;margin-top:2em}
</style>
</head>
<body>
<h1>DOODO</h1>
<div>On t'invite à une partie de Perudo !</div>
<div class="code">{{.Code}}</div>
<div class="status">{{.Status}}</div>
{{if .HasApk}}<a class="btn" href="/doodo.apk">TÉLÉCHARGER L'APP (Android)</a>{{end}}
<button class="btn" onclick="navigator.clipboard.writeText('{{.Code}}').then(function(){this.textContent='CODE COPIÉ !'}.bind(this))">COPIER LE CODE</button>
<div class="hint">Dans l'app : pseudo → REJOINDRE → colle le code.</div>
</body>
</html>`))
