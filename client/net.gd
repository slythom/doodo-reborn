# net.gd — client WebSocket, autoload "Net".
# Connexion au serveur Go, session par jeton invité (persistée en user://),
# réception des enveloppes {type, data} et dispatch en signaux.
extends Node

signal connection_opened
signal connection_closed
signal welcome(token: String)
signal room_state(view: Dictionary)
signal game_events(events: Array)
signal notice_msg(data: Dictionary)
signal net_error(code: String, message: String)
signal room_list(rooms: Array)
signal account(info: Dictionary)
signal profile(info: Dictionary)
signal friends(data: Dictionary)

const DEFAULT_URL := "wss://doodo.sylvainthomas.fr/ws"
# Version du protocole — doit coller à protocol.ProtoVersion côté
# serveur (#33) ; incrémentée ensemble à chaque rupture de compat.
const PROTO_VERSION := 2
# DOODO_PROFILE permet plusieurs instances sur la même machine (jetons
# distincts, sinon la seconde vole la session de la première).
var CFG: String = "user://session%s.cfg" % OS.get_environment("DOODO_PROFILE")

# Serveur choisi par l'utilisateur (persisté) ou via DOODO_SERVER — vide =
# défaut (localhost, dev). Résolution dans ws_url().
var server := ""

var ws: WebSocketPeer
var token := ""
var last_name := ""
var view := {}
var account_info := {} # {pseudo, email} quand le jeton est lié à un compte (v1)
var friends_data := {} # dernier message `friends` reçu (liste + demandes)
var _was_open := false

func _ready() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(CFG) == OK:
		token = cfg.get_value("session", "token", "")
		server = cfg.get_value("session", "server", "")
	var env := OS.get_environment("DOODO_SERVER")
	if env != "":
		server = env
	set_process(false)

# ws_url : URL effective — normalise « hote.fr » en « wss://hote.fr/ws »,
# sauf les hôtes locaux (localhost, 127.x, ::1) qui restent en ws://.
func ws_url() -> String:
	var u := server.strip_edges()
	if u == "":
		return DEFAULT_URL
	if "://" not in u:
		var host := u.split("/")[0].split(":")[0]
		u = ("ws://" if host == "localhost" or host.begins_with("127.") else "wss://") + u
	if not u.ends_with("/ws"):
		u = u.rstrip("/") + "/ws"
	return u

# http_base : racine HTTP(S) du serveur (avatars…), dérivée de ws_url() —
# wss→https, ws→http, suffixe /ws retiré.
func http_base() -> String:
	var u := ws_url().rstrip("/")
	if u.ends_with("/ws"):
		u = u.substr(0, u.length() - 3)
	if u.begins_with("wss://"):
		return "https://" + u.substr(6)
	if u.begins_with("ws://"):
		return "http://" + u.substr(5)
	return u

# set_server : mémorise le serveur saisi dans l'UI (persisté en user://).
func set_server(u: String) -> void:
	server = u.strip_edges()
	var cfg := ConfigFile.new()
	cfg.load(CFG)
	cfg.set_value("session", "server", server)
	cfg.save(CFG)

func connect_server() -> void:
	if is_open() or (ws != null and ws.get_ready_state() == WebSocketPeer.STATE_CONNECTING):
		return
	ws = WebSocketPeer.new()
	if ws.connect_to_url(ws_url()) != OK:
		net_error.emit("connect", "impossible de joindre le serveur")
		return
	_was_open = false
	set_process(true)

func is_open() -> bool:
	return ws != null and ws.get_ready_state() == WebSocketPeer.STATE_OPEN

func _process(_dt: float) -> void:
	if ws == null:
		set_process(false)
		return
	ws.poll()
	match ws.get_ready_state():
		WebSocketPeer.STATE_OPEN:
			if not _was_open:
				_was_open = true
				connection_opened.emit()
			while ws.get_available_packet_count() > 0:
				_on_packet(ws.get_packet().get_string_from_utf8())
		WebSocketPeer.STATE_CLOSED:
			_was_open = false
			set_process(false)
			connection_closed.emit()
			_auto_reconnect()

# Reconnexion auto : le serveur garde le siège 60 s (jeton invité).
func _auto_reconnect() -> void:
	await get_tree().create_timer(1.5).timeout
	if not is_open():
		connect_server()

# Retour au premier plan (#26) : Android suspend l'app en arrière-plan et
# la socket peut mourir sans que la fermeture ait été détectée. Si la conn
# semble ouverte on la sonde par un hello (idempotent + resync côté
# serveur) ; sinon on repart sur une socket neuve tout de suite.
func _notification(what: int) -> void:
	if what != NOTIFICATION_APPLICATION_RESUMED:
		return
	# Les print() sont voulus ici : diagnostics logcat terrain (bêta
	# sideloadée, #26) — pas du debug oublié.
	if is_open():
		print("[net] resume : socket ouverte — hello de sonde")
		hello()
	else:
		print("[net] resume : socket morte — reconnexion")
		connection_closed.emit() # « reconnexion… » sur l'écran courant
		ws = null # un CONNECTING stale ne doit pas bloquer connect_server
		_was_open = false
		connect_server()

func _on_packet(txt: String) -> void:
	var env: Variant = JSON.parse_string(txt)
	if not env is Dictionary:
		return
	var data: Variant = env.get("data")
	if data == null:
		data = {}
	match env.get("type", ""):
		"welcome":
			_persist_token(String(data.get("token", token)))
			var proto := int(data.get("proto", 0))
			if proto != PROTO_VERSION:
				net_error.emit("version",
					"serveur incompatible (proto v%d) — mets à jour l'APK" % proto)
			account_info = UI.obj(data.get("account"))
			welcome.emit(token)
		"account":
			# Logout = AccountInfo vide ({pseudo:"",email:""}) — un dict
			# non vide ferait croire à une session compte (branche « connecté »).
			# Le serveur y joint parfois un jeton fraîchement roté : il
			# remplace immédiatement l'ancien bearer persisté.
			_persist_token(String(data.get("token", "")))
			account_info = data if data.get("pseudo", "") != "" else {}
			account.emit(data)
		"profile":
			profile.emit(data)
		"friends":
			friends_data = data
			friends.emit(data)
		"room_state":
			view = data
			room_state.emit(data)
		"events":
			game_events.emit(UI.arr(data.get("events")))
		"notice":
			notice_msg.emit(data)
		"room_list":
			room_list.emit(UI.arr(data.get("rooms")))
		"error":
			net_error.emit(data.get("code", "?"), data.get("message", "?"))

func _send(d: Dictionary) -> void:
	if is_open():
		ws.send_text(JSON.stringify(_intify(d)))

# Les nombres lus depuis JSON sont des float en GDScript ; le serveur exige
# des int — toute valeur float entière est reconvertie à l'envoi (ex. le
# dict options réémis tel quel par set_options).
static func _intify(v: Variant) -> Variant:
	if v is Dictionary:
		for k in v:
			v[k] = _intify(v[k])
	elif v is Array:
		for i in v.size():
			v[i] = _intify(v[i])
	elif v is float and v == floor(v):
		return int(v)
	return v


func _persist_token(new_token: String) -> void:
	if new_token == "":
		return
	token = new_token
	var cfg := ConfigFile.new()
	cfg.set_value("session", "token", token)
	cfg.save(CFG)

# ---- Commandes (miroir du protocole serveur) ----

func hello(pseudo: String = "") -> void:
	if pseudo != "":
		last_name = pseudo
	_send({"type": "hello", "token": token, "name": last_name})
func create_room() -> void: _send({"type": "create"})
func join_room(code: String) -> void: _send({"type": "join", "code": code.to_upper()})
func quick_match() -> void: _send({"type": "quick"})
func launch() -> void: _send({"type": "launch"})
func set_scene(id: String) -> void: _send({"type": "set_scene", "scene": id})
func set_options(opts: Dictionary) -> void: _send({"type": "set_options", "options": opts})
func add_bot() -> void: _send({"type": "add_bot"})
func remove_bot(id: String) -> void: _send({"type": "remove_bot", "target": id})
func leave() -> void: _send({"type": "leave"})
func chat(text: String) -> void: _send({"type": "chat", "text": text})
# Signalement UGC (Play Store) : target = pseudo affiché, text = message cité.
func report(target: String, text: String) -> void:
	_send({"type": "report", "target": target, "text": text})
func emote(target_seat: int, kind: String) -> void: _send({"type": "emote", "target": str(target_seat), "text": kind})
func bid(quantity: int, value: int) -> void: _send({"type": "action", "action": "bid", "quantity": quantity, "value": value})
func dudo() -> void: _send({"type": "action", "action": "dudo"})
func calza() -> void: _send({"type": "action", "action": "calza"})
# Règle Calzone (§1.5) : le calzeur désigne la victime de son vol de dé.
func steal(seat: int) -> void: _send({"type": "action", "action": "steal", "seat": seat})
func god_dice(dice: Array) -> void: _send({"type": "god_dice", "dice": dice})
func rematch() -> void: _send({"type": "rematch"})
func list_rooms() -> void: _send({"type": "list_rooms"})
# Comptes v1 : register = aussi la conversion invité → compte (les stats
# du jeton suivent). login rattache le jeton au compte existant.
func acc_register(pseudo: String, email: String, pass_: String) -> void:
	_send({"type": "register", "name": pseudo, "email": email, "pass": pass_})
func acc_login(ident: String, pass_: String) -> void:
	_send({"type": "login", "name": ident, "pass": pass_}) # pseudo ou email (#63)
func acc_logout() -> void: _send({"type": "logout"})
func acc_delete_account(pass_: String) -> void: _send({"type": "delete_account", "pass": pass_})
func acc_profile() -> void: _send({"type": "profile"})
func friend_add(pseudo: String) -> void: _send({"type": "friend_add", "target": pseudo})
func friend_accept(id: int) -> void: _send({"type": "friend_accept", "friend": id})
func friend_remove(id: int) -> void: _send({"type": "friend_remove", "friend": id})
func friend_invite(id: int) -> void: _send({"type": "friend_invite", "friend": id})
func friend_list() -> void: _send({"type": "friend_list"})

# ---- Admin (§4.5) — réservé au flag account.admin côté serveur ----

func admin_dice(seat: int, dice: Array) -> void:
	_send({"type": "admin_dice", "seat": seat, "dice": dice})
func admin_kick(member_id: String) -> void:
	_send({"type": "admin_kick", "target": member_id})
func admin_resolve() -> void: _send({"type": "admin_resolve"})
func admin_end() -> void: _send({"type": "admin_end"})

# ---- Avatars (§2.3) : GET /avatars/{avatar_key}.png, cache en mémoire ----

var _avatar_cache := {}   # avatar_key -> ImageTexture
var _avatar_pending := {} # avatar_key -> [TextureRect en attente]

# Télécharge puis applique l'avatar du compte dans `into` (rendu visible
# à l'arrivée). Appels multiples pour une même clé mutualisés.
func load_avatar(avatar_key: String, into: TextureRect) -> void:
	if avatar_key == "" or not is_instance_valid(into):
		return
	if _avatar_cache.has(avatar_key):
		into.texture = _avatar_cache[avatar_key]
		into.visible = true
		return
	if _avatar_pending.has(avatar_key):
		_avatar_pending[avatar_key].append(into)
		return
	_avatar_pending[avatar_key] = [into]
	var req := HTTPRequest.new()
	add_child(req)
	req.request_completed.connect(_on_avatar_done.bind(avatar_key, req))
	req.request("%s/avatars/%s.png" % [http_base(), avatar_key])

func _on_avatar_done(result: int, code: int, _h: PackedStringArray, body: PackedByteArray,
		avatar_key: String, req: HTTPRequest) -> void:
	req.queue_free()
	var waiting: Array = _avatar_pending.get(avatar_key, [])
	_avatar_pending.erase(avatar_key)
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		return
	var img := Image.new()
	if img.load_png_from_buffer(body) != OK:
		return
	var tex := ImageTexture.create_from_image(img)
	_avatar_cache[avatar_key] = tex
	for into in waiting:
		if is_instance_valid(into):
			into.texture = tex
			into.visible = true
