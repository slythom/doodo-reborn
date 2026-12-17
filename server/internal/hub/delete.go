// Suppression de compte hors-app — exigence Play Store (audit §2.1) :
// en plus du bouton dans l'app, Google demande un lien web public.
// GET /delete-account affiche le formulaire, POST vérifie le mot de
// passe puis efface. Mêmes protections que le login : throttle par IP,
// comparaison argon2 factice sur compte inconnu.
package hub

import (
	"html/template"
	"log/slog"
	"net/http"
	"strings"

	"doodo/internal/store"
)

func (h *Hub) deleteAccountPage(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	_ = deleteTpl.Execute(w, map[string]any{})
}

func (h *Hub) deleteAccountPost(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	fail := func(msg string) {
		_ = deleteTpl.Execute(w, map[string]any{"Err": msg})
	}
	if h.store == nil {
		fail("Service indisponible.")
		return
	}
	if !throttle(clientIP(r)) {
		fail("Trop de tentatives — réessaie dans une minute.")
		return
	}
	if err := r.ParseForm(); err != nil {
		fail("Formulaire illisible.")
		return
	}
	ident := strings.TrimSpace(r.PostFormValue("ident"))
	pass := r.PostFormValue("pass")
	var a *store.Account
	var err error
	if strings.Contains(ident, "@") {
		a, err = h.store.AccountByEmail(ident)
	} else {
		a, err = h.store.AccountByPseudo(ident)
	}
	hash := dummyPassHash
	if err == nil && a != nil {
		hash = a.PassHash
	}
	if err != nil || a == nil || !checkPass(hash, pass) {
		fail("Identifiants incorrects.")
		return
	}
	if err := h.store.DeleteAccount(a.ID); err != nil {
		slog.Error("delete account web", "err", err)
		fail("Suppression impossible — réessaie plus tard.")
		return
	}
	h.detachAccount(a.ID)
	slog.Info("compte supprimé (web)", "account", a.ID)
	_ = deleteTpl.Execute(w, map[string]any{"Done": true})
}

var deleteTpl = template.Must(template.New("del").Parse(`<!doctype html>
<html lang="fr">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Doodo — Supprimer mon compte</title>
<style>
body{background:#14100c;color:#e8dcc8;font-family:system-ui,-apple-system,sans-serif;
margin:0;padding:2em 1em;line-height:1.6}
main{max-width:26em;margin:0 auto}
h1{text-align:center;letter-spacing:.15em;color:#d4a017;font-size:1.8em;margin:.4em 0}
.card{background:#1e1812;border:1px solid #3a3227;border-left:3px solid #c0392b;
border-radius:8px;padding:1.4em 1.5em;margin-top:1.5em}
.warn{color:#e8a09a;font-weight:600;margin-top:0}
ul{color:#b8a888;padding-left:1.3em}
.err{background:#3a1f1c;color:#e8a09a;border-radius:6px;padding:.6em .9em;margin:1em 0}
.ok{background:#20301c;color:#7ec96e;border-radius:6px;padding:.8em 1em;margin:1em 0;font-weight:600}
label{display:block;color:#b8a888;font-size:.85em;margin:1em 0 .3em}
input{width:100%;box-sizing:border-box;background:#14100c;border:1px solid #3a3227;
border-radius:6px;color:#e8dcc8;padding:.7em .9em;font:inherit}
input:focus{outline:none;border-color:#5aa0e0}
button{width:100%;margin-top:1.4em;padding:.9em;background:#c0392b;color:#fff;
border:0;border-radius:6px;font:inherit;font-weight:700;letter-spacing:.05em;cursor:pointer}
a{color:#5aa0e0}
.back{display:block;text-align:center;margin-top:1.6em;font-size:.85em;color:#6a5f4f}
</style>
</head>
<body>
<main>
<h1>DOODO</h1>
<div class="card">
{{if .Done}}
<div class="ok">Compte supprimé.</div>
<p>Votre compte, vos statistiques, votre liste d'amis et votre
historique de parties ont été effacés. Vous pouvez fermer cette page —
et merci d'avoir joué !</p>
{{else}}
<p class="warn">La suppression est définitive et immédiate.</p>
<ul>
<li>Pseudo, email, mot de passe et avatar</li>
<li>Statistiques, classement ELO et historique de parties</li>
<li>Liste d'amis et invitations</li>
</ul>
{{if .Err}}<div class="err">{{.Err}}</div>{{end}}
<form method="post" action="/delete-account" autocomplete="off">
<label for="ident">Pseudo ou email du compte</label>
<input id="ident" name="ident" required autocomplete="username">
<label for="pass">Mot de passe</label>
<input id="pass" name="pass" type="password" required autocomplete="current-password">
<button type="submit">SUPPRIMER DÉFINITIVEMENT</button>
</form>
{{end}}
</div>
<a class="back" href="/privacy">← Politique de confidentialité</a>
</main>
</body>
</html>`))
