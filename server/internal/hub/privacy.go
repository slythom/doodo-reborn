// Politique de confidentialité — exigée par le Play Store (audit §2.2) :
// GET /privacy sert une page HTML statique. Aucun cookie, aucun traceur —
// la page elle-même respecte ce qu'elle annonce.
package hub

import (
	"io"
	"net/http"
)

// privacyPage : page publique de confidentialité. Statique — pas de
// template car aucune donnée dynamique.
func (h *Hub) privacyPage(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	_, _ = io.WriteString(w, privacyHTML)
}

const privacyHTML = `<!doctype html>
<html lang="fr">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Doodo — Politique de confidentialité</title>
<meta name="description" content="Politique de confidentialité du jeu Doodo : données traitées, droits, contact.">
<style>
:root{--bg:#14100c;--card:#1e1812;--txt:#e8dcc8;--dim:#b8a888;--faint:#6a5f4f;
--gold:#d4a017;--blue:#5aa0e0;--green:#7ec96e;--line:#3a3227}
*{box-sizing:border-box}
body{background:var(--bg);color:var(--txt);font-family:system-ui,-apple-system,"Segoe UI",sans-serif;
margin:0;padding:0;line-height:1.6}
header{border-bottom:1px solid var(--line);padding:2.5em 1.5em 1.8em;text-align:center;
background:linear-gradient(180deg,#1a1410,var(--bg))}
h1{font-size:2em;letter-spacing:.15em;margin:0;color:var(--gold)}
.sub{color:var(--dim);margin-top:.5em}
.date{color:var(--faint);font-size:.85em;margin-top:.8em}
main{max-width:44em;margin:0 auto;padding:1.5em 1.2em 4em}
section{background:var(--card);border:1px solid var(--line);border-left:3px solid var(--gold);
border-radius:8px;padding:1.2em 1.4em;margin:1.4em 0}
section.no{border-left-color:var(--green)}
section.info{border-left-color:var(--blue)}
h2{font-size:1.15em;margin:.2em 0 .6em;letter-spacing:.03em}
ul{margin:.4em 0;padding-left:1.3em}
li{margin:.35em 0}
table{width:100%;border-collapse:collapse;font-size:.92em;margin:.5em 0}
th{text-align:left;color:var(--gold);padding:.45em .6em;border-bottom:1px solid var(--line);font-weight:600}
td{padding:.45em .6em;border-bottom:1px solid #2a241c;vertical-align:top;color:var(--dim)}
td:first-child{color:var(--txt)}
tr:last-child td{border-bottom:0}
.badges{display:flex;flex-wrap:wrap;gap:.5em;margin:.6em 0}
.badge{background:#20301c;color:var(--green);border:1px solid #35502e;border-radius:99px;
padding:.25em .9em;font-size:.85em}
a{color:var(--blue)}
.small{font-size:.85em;color:var(--faint)}
footer{text-align:center;color:var(--faint);font-size:.8em;padding:2em;border-top:1px solid var(--line)}
</style>
</head>
<body>
<header>
<h1>DOODO</h1>
<div class="sub">Politique de confidentialité</div>
<div class="date">Dernière mise à jour : 17 décembre 2026</div>
</header>
<main>

<section class="no">
<h2>En résumé</h2>
<div class="badges">
<span class="badge">Pas de publicité</span>
<span class="badge">Pas de traceur</span>
<span class="badge">Pas de revente</span>
<span class="badge">Pas de cookie</span>
<span class="badge">Compte optionnel</span>
</div>
<p>Doodo est un jeu de dés multijoueur développé par un passionné.
Vous pouvez jouer en invité sans créer de compte. Les données restent sur
un serveur administré par l'éditeur, hébergé en Europe, et ne sont
transmises à personne.</p>
</section>

<section>
<h2>Données traitées</h2>
<table>
<tr><th>Donnée</th><th>Pourquoi</th></tr>
<tr><td>Pseudo</td><td>Vous identifier en partie et dans les classements</td></tr>
<tr><td>Adresse email</td><td>Identifiant de compte (comptes uniquement)</td></tr>
<tr><td>Mot de passe</td><td>Authentification — stocké <strong>haché</strong> (argon2id), jamais en clair</td></tr>
<tr><td>Avatar</td><td>Personnage choisi dans le catalogue intégré — aucune image n'est envoyée par les joueurs</td></tr>
<tr><td>Statistiques de jeu</td><td>Parties, victoires, classement ELO, dés perdus</td></tr>
<tr><td>Liste d'amis</td><td>Fonctionnalité sociale, créée à votre demande</td></tr>
<tr><td>Adresse IP &amp; journaux</td><td>Anti-abus et diagnostic technique, conservation courte</td></tr>
</table>
</section>

<section class="no">
<h2>Ce qui n'est <em>pas</em> collecté</h2>
<ul>
<li>Localisation, contacts, micro, caméra, fichiers de l'appareil</li>
<li>Identifiants publicitaires, analytics tiers, cookies de suivi</li>
<li>Aucune donnée n'est vendue, partagée ou analysée par des tiers</li>
</ul>
<p class="small">Cette page web et la page d'invitation <code>/join/</code>
ne déposent aucun cookie sur votre navigateur.</p>
</section>

<section>
<h2>Bases légales (RGPD)</h2>
<ul>
<li><strong>Exécution du service</strong> — fournir le jeu en ligne et vos statistiques</li>
<li><strong>Intérêt légitime</strong> — sécurité du serveur et lutte contre les abus</li>
<li><strong>Consentement</strong> — avatar et création de compte, retirables à tout moment</li>
</ul>
</section>

<section>
<h2>Conservation</h2>
<ul>
<li>Compte : jusqu'à sa suppression, sur simple demande</li>
<li>Statistiques de parties : rattachées au compte tant qu'il existe</li>
<li>Journaux techniques : durée courte, uniquement pour le diagnostic</li>
</ul>
</section>

<section>
<h2>Sécurité</h2>
<ul>
<li>Connexions chiffrées (TLS / WSS)</li>
<li>Mots de passe hachés en argon2id, jetons de session hachés en base</li>
<li>Accès serveur restreint à l'éditeur</li>
</ul>
</section>

<section class="info">
<h2>Vos droits</h2>
<p>Accès, rectification (pseudo, email et avatar modifiables dans
l'app), effacement, portabilité, opposition : écrivez à
<a href="mailto:doodo@sylvainthomas.fr">doodo@sylvainthomas.fr</a>.
Réponse sous 30 jours. Vous pouvez aussi saisir la
<a href="https://www.cnil.fr">CNIL</a> en cas de litige.</p>
<p><strong>Suppression de compte</strong> : dans l'app
(Compte → Supprimer le compte) ou
<a href="/delete-account">via cette page</a>.</p>
</section>

<section>
<h2>Enfants &amp; modifications</h2>
<p>Le jeu ne vise pas les moins de 15 ans et ne collecte pas sciemment
leurs données. Toute évolution de cette politique sera publiée sur
cette page.</p>
</section>

</main>
<footer>Doodo — jeu de dés · doodo.sylvainthomas.fr</footer>
</body>
</html>`
