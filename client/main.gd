# main.gd — scène de jeu 3D, pilotée par les snapshots serveur (Net.view).
# Le client ne simule rien : il affiche l'état et envoie des actions.
extends Node3D

const TABLE_TOP_Y := 0.78
const TABLE_RADIUS := 1.15
const SEAT_RADIUS := 1.6
const CUP_RADIUS := 0.98
const MY_SEAT_ANGLE := 90.0  # mon siège : face caméra
const ARC_LEFT := 215.0      # arc des adversaires : extrémité gauche
const ARC_RIGHT := 325.0     #                  extrémité droite
const ARC_CENTER := 270.0

# Projectiles lancés en tapant un adversaire (emotes §4.3) : couleur du
# projectile/particules, du splat, grimace de réaction (faces Mii : 0 normal,
# 1 joyeux, 2 en colère, 3 surpris), rotation en vol (spin : vrille Y pour le
# caca, culbute X pour l'œuf), dégoulinures sous le splat (drips) et volutes
# de puanteur au-dessus de la cible (stink). Ajouter une entrée suffit — le
# serveur whitelist les mêmes ids (room.go validEmotes).
const ITEMS := {
	"tomato": {"label": "Tomate", "color": Color(0.8, 0.1, 0.05), "splat": Color(0.8, 0.1, 0.05, 0.95), "face": 3, "spin": Vector3.ZERO, "drips": 1},
	"poop": {"label": "Caca", "color": Color(0.45, 0.28, 0.13), "splat": Color(0.42, 0.26, 0.11, 0.95), "face": 2, "spin": Vector3(0, PI * 3.0, 0), "drips": 2, "stink": true},
	"egg": {"label": "Œuf pourri", "color": Color(0.85, 0.83, 0.62), "splat": Color(0.83, 0.71, 0.16, 0.95), "face": 2, "spin": Vector3(PI * 2.5, 0, 0), "drips": 1},
}

var view := {}
var seats := {}          # seat_idx -> {mii, cup, badge, badge_sp}
var splat_texs := {}     # kind -> ImageTexture
var stink_tex: ImageTexture # volutes « miasme » du caca (_make_stink_texture)
var cur_item := "tomato" # projectile armé (sélecteur HUD)
var cam: Camera3D
var sway_t := 0.0
var splat_by_mii := {}   # mii -> splat node

# HUD (charte Wii — ui.gd)
var title_lbl: Label
var turn_lbl: Label          # pill orange « À TOI DE JOUER ! »
var bid_pill: PanelContainer # pill blanche de l'enchère en cours
var bid_row: HBoxContainer   # enchère en cours : quantité × icône + chip enchérisseur
var palifico_lbl: Label
var rules_row: HBoxContainer # pills des règles perso actives (§1.5)
var status_lbl: Label        # pill de toast (chat, élimination…)
var chat_panel: PanelContainer # panneau des messages prédéfinis (§4.3)
var _left_col: VBoxContainer    # colonne chat+mute (bord gauche, bas)
var _items_col: VBoxContainer   # colonne items (bord droit, bas)
var _drip_done := false         # coulissures d'écran déjà jouées cette manche (1er jet reçu)
var my_dice_box: HBoxContainer # ma main : icônes de dés 2D
var hand_cc: CenterContainer   # centreur de ma main (repositionné au-dessus du panneau)
var hud_layer: CanvasLayer     # modales (dés révélés) ajoutées ici : au-dessus de tout le HUD
var qty_val := 1               # quantité choisie (stepper −/+)
var qty_lbl: Label
var face_icons: Array = []   # sélecteur de face : DieIcons cliquables
var val_face := 1
var bid_btn: Button
var dudo_btn: Button
var calza_btn: Button
var steal_panel: Control # écran de vol — règle Calzone (§1.5)
var steal_box: VBoxContainer
var steal_row: HBoxContainer # chips des victimes potentielles
var action_bar: PanelContainer
var timer_gauge: Panel      # jauge de tour verticale (#22)
var timer_fill: ColorRect   # remplissage de la jauge
var _turn_deadline := 0.0   # échéance locale (unix s), 0 = pas de timer
var _turn_total := 15.0     # durée de référence pour le ratio de la jauge
var _shake := 0.0           # amplitude initiale du shake caméra (#42)
var _shake_t := -1.0        # temps depuis le déclenchement, < 0 = inactif
var _reveal_done_at := 0.0  # fin du comptage vert (unix s) — timing sfx (#46)
var _verdict_flash: Tween   # flash néon de « X perd/regagne un dé » (#45)
var item_icons := {}        # kind -> UI.ItemIcon (sélecteur de projectile)
var status_gen := 0
var _turn_tween: Tween
# Révélation (même layout que la maquette : contenu direct sur scrim, sans panneau)
var reveal_panel: Control
var reveal_title: Label
var reveal_sub: Label          # « X conteste l'enchère de Y »
var reveal_bid_line: HBoxContainer
var reveal_dice_box: VBoxContainer
var reveal_count: Label
var reveal_verdict: Label
var reveal_verdict_sub: Label  # « X perd un dé »
var reveal_fill: PanelContainer # remplissage du bouton « Continuer »
var reveal_glow: TextureRect   # halo coloré sous le titre (rouge/vert)
var reveal_tween: Tween
var _wobble_tween: Tween
var _glow_pulse: Tween
var reveal_gen := 0           # invalide les timers d'un reveal précédent
var _pending_sfx: Array = []  # SFX différés pendant la révélation
var over_root: Control        # overlay de fin de partie « night club »
var over_box: VBoxContainer
var rematch_btn: Button
var _last_bid_sig := ""       # signature de l'enchère (punch à chaque changement)
var _last_dice: Array = []    # ma main au dernier rafraîchissement
var _turn_was_mine := false   # détecte le début de mon tour (pop du badge)
var _turn_hl_seat := -1       # siège mis en valeur (tour en cours)
# Mode dieu : le créateur compose son tirage tant qu'aucune enchère n'est posée.
var god_bar: HBoxContainer
var god_icons_box: HBoxContainer
var god_icons: Array = []     # DieIcons cliquables (tap = face suivante)
var _god_done := -1           # manche dont le tirage a été confirmé
var _bid_history: Array = []  # enchères de la manche [{seat,q,v}] (#60)
var _bid_hist: PanelContainer
var _bid_hist_row: HBoxContainer

static func mat(color: Color, roughness := 0.8, emission := false) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = roughness
	if emission:
		m.emission_enabled = true
		m.emission = color
		m.emission_energy_multiplier = 1.5
	return m

func _mesh(mesh: PrimitiveMesh, color: Color, pos: Vector3, roughness := 0.8, emission := false) -> MeshInstance3D:
	mesh.material = mat(color, roughness, emission)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.position = pos
	return mi

func _ready() -> void:
	UI.load_theme()
	UI.load_audio()
	UI.load_crt()
	UI.load_anim()
	randomize()
	for kind in ITEMS:
		splat_texs[kind] = _make_splat_texture(ITEMS[kind].splat)
	stink_tex = _make_stink_texture()
	_warm_fx()
	view = Net.view
	_build_scene()
	_hud()
	UI.apply_crt(self)
	_build_seats()
	_refresh()
	Net.room_state.connect(_on_view)
	Net.game_events.connect(_on_events)
	Net.net_error.connect(func(_c: String, m: String) -> void: _set_status(m))
	Net.notice_msg.connect(_on_notice)
	Net.connection_closed.connect(func() -> void: _set_status("connexion perdue — reconnexion…"))
	Net.connection_opened.connect(func() -> void: Net.hello()) # re-join après reconnexion
	if OS.get_cmdline_user_args().has("--e2e"):
		get_tree().create_timer(3.0).timeout.connect(_e2e_items)

# e2e : lance chaque item sur le premier adversaire pour exercer impact/splat.
func _e2e_items() -> void:
	var delay := 0.0
	for kind in ITEMS:
		var k: String = kind
		get_tree().create_timer(delay).timeout.connect(func() -> void: _e2e_throw(k))
		delay += 1.2

func _e2e_throw(kind: String) -> void:
	for seat in seats:
		if seat != view.get("your_seat") and seats[seat].has("mii"):
			_throw_item(seats[seat]["mii"], kind)
			return

func _on_view(v: Dictionary) -> void:
	view = v
	var st: String = v.get("state", "")
	if st == "lobby" or st == "cancelled": # revanche ou annulation → retour menu
		get_tree().call_deferred("change_scene_to_file", "res://menu.tscn")
		return
	# Jauge de tour (#22) : échéance locale recalée sur la durée résiduelle
	# du serveur — UNIQUEMENT sur un nouveau snapshot. _update_actions
	# est aussi appelé par les interactions locales (stepper, faces) et
	# réutilisait le rem_ms périmé : la jauge repartait pleine (#41).
	var rem_ms: int = int(view.get("turn_remaining_ms", 0))
	var timer_secs: float = float(UI.obj(view.get("options")).get("timer_seconds", 0))
	var steal_pending: int = int(view.get("steal_pending", -1))
	var my_action: bool = int(view.get("turn", -1)) == int(view.get("your_seat", -2)) \
		or steal_pending == view.get("your_seat", -2)
	if my_action and rem_ms > 0:
		_turn_total = timer_secs if timer_secs > 0.0 else 15.0 # défaut serveur du choix de victime
		_turn_deadline = Time.get_unix_time_from_system() + rem_ms / 1000.0
	else:
		_turn_deadline = 0.0
	_refresh()

# ---- Construction des sièges depuis le snapshot ----

# Angle sur l'arc adverse : idx 0 → gauche (215°), total-1 → droite (325°).
func _arc_angle(idx: int, total: int) -> float:
	if total <= 1:
		return ARC_CENTER
	# ~30° d'écart par siège, centré : à 2 adversaires, les extrémités
	# de l'arc complet (215°/325°) sortaient du champ (#21).
	var spread := minf(ARC_RIGHT - ARC_LEFT, float(total - 1) * 30.0)
	return ARC_CENTER - spread / 2.0 + idx * spread / float(total - 1)

func _build_seats() -> void:
	var n: int = UI.arr(view.get("players")).size()
	var my_seat: int = view.get("your_seat", -1)
	var is_spectator := my_seat < 0
	# Factory de personnage de la scène (défaut : Miis aux palettes salon).
	var char_fn: Callable = _scene.get("char", _char_mii)

	# En spectateur, tous les joueurs sont sur l'arc (triés par siège).
	var plist: Array = UI.arr(view.get("players")).duplicate()
	if is_spectator:
		plist.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a.get("seat", 0)) < int(b.get("seat", 0)))

	for i in n:
		var p: Dictionary = plist[i]
		var p_seat: int = p.get("seat", i)
		var offset := -1 if is_spectator else (p_seat - my_seat + n) % n
		var arc_idx: int
		var arc_total := n - 1
		if is_spectator:
			arc_idx = i
			arc_total = n
		elif offset == 0:
			arc_idx = -1 # moi : pas d'arc
		else:
			arc_idx = offset - 1
		var a := deg_to_rad(MY_SEAT_ANGLE if offset == 0 else _arc_angle(arc_idx, arc_total))
		var pos := Vector3(cos(a) * SEAT_RADIUS, 0, sin(a) * SEAT_RADIUS)
		var seat := {}
		seats[p_seat] = seat

		# Gobelet de chaque joueur sur la table.
		var cup := _cup_mesh()
		cup.position = Vector3(cos(a) * CUP_RADIUS, TABLE_TOP_Y + 0.085, sin(a) * CUP_RADIUS)
		add_child(cup)
		seat["cup"] = cup

		if offset == 0:
			# Moi : dés visibles en 2D (vue subjective, pas de Mii).
			continue

		# Adversaire : personnage de la scène (variantes dérivées du nom).
		var h: int = abs(p.get("name", "?").hash())
		var mii: Node3D = char_fn.call(h)
		mii.position = pos
		mii.rotation.y = atan2(-pos.x, -pos.z)
		mii.set_meta("seat", p_seat)
		add_child(mii)
		seat["mii"] = mii

		# Pseudo + compteur : chip colorée + badge circulaire (comme la maquette),
		# rendus dans un SubViewport affiché en billboard au-dessus du Mii.
		var bdg := _seat_badge(p)
		bdg.sprite.position = pos + Vector3(0, 1.86, 0)
		# Zone cliquable du badge (mode dieu : tap → modale des dés, #20).
		bdg.hitbox.position = bdg.sprite.position
		seat["badge"] = bdg.badge
		seat["badge_sp"] = bdg.sprite
		seat["chip"] = bdg.chip

# Chip pseudo + badge compteur affichés en 2D au-dessus du Mii :
# un SubViewport rend un VBox [badge][avatar+chip] texturé sur un
# Sprite3D billboard. L'avatar n'apparaît que pour les comptes (§2.3).
func _seat_badge(p: Dictionary) -> Dictionary:
	var p_seat := int(p.get("seat", -1))
	var p_name := String(p.get("name", "?"))
	var vp := SubViewport.new()
	vp.transparent_bg = true
	vp.size = Vector2i(420, 136)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	# Badge compteur AU-DESSUS de la pill pseudo, centré.
	var v := VBoxContainer.new()
	v.set_anchors_preset(Control.PRESET_FULL_RECT)
	v.alignment = BoxContainer.ALIGNMENT_CENTER
	v.add_theme_constant_override("separation", 6)
	var badge := UI.CircleBadge.new("5", UI.PLAYER[p_seat % UI.PLAYER.size()], 48)
	badge.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	v.add_child(badge)
	var chip := UI.player_chip(p_name, p_seat, 26)
	chip.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	var acc := int(p.get("account", 0))
	if acc > 0 and p.get("avatar", false):
		var row := HBoxContainer.new()
		row.alignment = BoxContainer.ALIGNMENT_CENTER
		row.add_theme_constant_override("separation", 8)
		var av := UI.avatar_rect(40)
		row.add_child(av)
		row.add_child(chip)
		v.add_child(row)
		Net.load_avatar(String(p.get("avatar_key", "")), av)
	else:
		v.add_child(chip)
	vp.add_child(v)
	add_child(vp)

	var sp := Sprite3D.new()
	sp.texture = vp.get_texture()
	sp.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	sp.pixel_size = 0.004
	sp.shaded = false
	add_child(sp)

	# Hitbox du badge : le tap ouvre la modale des dés révélés (#20) —
	# le raycast la voit avant le corps du Mii (elle est au-dessus).
	var hb := StaticBody3D.new()
	hb.set_meta("badge", p_seat)
	var hcol := CollisionShape3D.new()
	var hshape := BoxShape3D.new()
	hshape.size = Vector3(1.3, 0.7, 0.2)
	hcol.shape = hshape
	hb.add_child(hcol)
	add_child(hb)
	return {"sprite": sp, "badge": badge, "chip": chip, "hitbox": hb}

# ---- Rafraîchissement depuis le snapshot ----

# Pills des règles perso actives : construites une fois, visibles tant que
# la partie tourne. Les ids sont traduits en libellés courts ici (même
# liste que le catalogue de menu.gd — prête pour la localisation v1).
# Descriptions des règles perso pour l'aide « ? » (#35) — mêmes textes
# que le catalogue du menu (menu.gd RULES).
const RULE_DESCS := {
	"de_public": "Un dé de chaque joueur est révélé à tous en début de manche",
	"double_paco": "Les pacos comptent double au décompte",
	"salsa": "Enchérir et douter hors de son tour",
	"calzone": "Calza réussi : vole un dé à l'adversaire de ton choix",
	"pacobye": "Tirage 100 % pacos avec 4 ou 5 dés : élimination immédiate",
}

const RULE_NAMES := {
	"de_public": "Dé public",
	"double_paco": "Double Paco",
	"salsa": "Salsa",
	"calzone": "Calzone",
	"pacobye": "Pacobye",
}
var _rules_built := false

func _update_rules_pills() -> void:
	if _rules_built:
		return
	_rules_built = true
	var game_opts := UI.obj(UI.obj(view.get("options")).get("game"))
	for id in UI.arr(game_opts.get("rules")):
		var pill := UI.pill(String(RULE_NAMES.get(id, id)), Color.BLACK, Color.WHITE, 14, 900)
		pill.tooltip_text = String(id)
		rules_row.add_child(pill)

func _refresh() -> void:
	_update_rules_pills()
	_update_players()
	_update_my_dice()
	_update_god_bar()
	_update_turn()
	_update_bid()
	_update_actions()

func _update_players() -> void:
	var players := UI.arr(view.get("players"))
	for i in players.size():
		var p: Dictionary = players[i]
		var p_seat: int = p.get("seat", i)
		if not seats.has(p_seat):
			continue
		var seat: Dictionary = seats[p_seat]
		var eliminated: bool = int(p.get("dice_count", 0)) == 0
		if seat.has("badge"):
			seat["badge"].set_text(str(int(p.get("dice_count", 0))))
		if seat.has("badge_sp"):
			seat["badge_sp"].visible = not eliminated
		if seat.has("mii"):
			seat["mii"].visible = not eliminated # éliminé : le Mii quitte la table
		# Dés révélés — le serveur ne remplit dice que pour les vues
		# privilégiées (mode dieu §4.5, admin) : tout l'adversaire alors ;
		# sinon la règle « Dé public » expose pub_dice (§1.5). Son propre
		# siège garde pub_dice (sa main est déjà dans le HUD). Affichés en
		# modale au tap sur le badge, plus en permanence au-dessus du Mii.
		var vals := UI.arr(p.get("dice"))
		if vals.is_empty() or p_seat == int(view.get("your_seat", -1)):
			vals = UI.arr(p.get("pub_dice"))
		seat["dice_vals"] = vals
		# Liseré ambre sur le compteur : le tap révèle les dés (#20).
		if seat.has("badge"):
			var cb: UI.CircleBadge = seat["badge"]
			var want := not vals.is_empty()
			if cb.accent != want:
				cb.accent = want
				cb.queue_redraw()
			# Badge grisé + barre pendant la fenêtre de reconnexion (#27).
			var disc: bool = not bool(p.get("connected", true))
			if cb.disc != disc:
				cb.disc = disc
				cb.queue_redraw()

# Ma main : rangée d'icônes 2D dans le HUD (plus de dés 3D sur la table).
# Les dés pop en cascade quand la main change (lancer, perte, gain).
func _update_my_dice() -> void:
	var me := _player_by_seat(view.get("your_seat", -1))
	var vals: Array = UI.arr(me.get("dice"))
	var changed: bool = vals != _last_dice
	_last_dice = vals
	for c in my_dice_box.get_children():
		c.queue_free()
	for i in vals.size():
		var di := UI.DieIcon.new(int(vals[i]), 46)
		di.pivot_offset = Vector2(23, 23)
		my_dice_box.add_child(di)
		if changed and not UI.reduce_anim:
			di.scale = Vector2.ZERO
			var t := di.create_tween()
			t.tween_property(di, "scale", Vector2.ONE, 0.3).set_delay(i * 0.05) \
				.set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)


# Barre mode dieu : visible tant que la manche n'a pas d'enchère posée et
# que le tirage n'a pas été confirmé. Reconstruite à chaque nouvelle manche
# (valeurs du lancer), les taps de l'utilisateur sont préservés entre les
# rafraîchissements d'une même manche.
var _god_built := -1 # manche pour laquelle les icônes ont été construites

func _update_god_bar() -> void:
	var me := _player_by_seat(view.get("your_seat", -1))
	var vals := UI.arr(me.get("dice"))
	var round_no: int = view.get("round", 0)
	# Fenêtre ouverte tant que JE n'ai pas enchéri (#62) — une ouverture
	# adverse ne ferme plus la barre.
	if not view.get("god", false) or view.get("state") != "playing" \
			or view.get("you_bid", false) or view.get("over", false) \
			or vals.is_empty() or round_no == _god_done:
		god_bar.visible = false
		# Rematch : round repart à 1 — les compteurs de manche doivent suivre.
		if view.get("state") != "playing" or view.get("over", false):
			_god_built = -1
			_god_done = -1
		return
	god_bar.visible = true
	if round_no == _god_built and god_icons.size() == vals.size():
		return
	_god_built = round_no
	for c in god_icons_box.get_children():
		c.queue_free()
	god_icons.clear()
	for v in vals:
		var di := UI.DieIcon.new(int(v), 38)
		di.mouse_filter = Control.MOUSE_FILTER_STOP
		di.gui_input.connect(func(ev: InputEvent) -> void:
			if UI.tap(ev):
				di.value = di.value % 6 + 1
				di.queue_redraw()
				UI.punch(di, 0.12))
		god_icons.append(di)
		god_icons_box.add_child(di)
	# e2e : confirme le tirage 1 s après chaque nouvelle manche.
	if OS.get_cmdline_user_args().has("--e2e-god"):
		get_tree().create_timer(1.0).timeout.connect(_god_confirm)

func _god_confirm() -> void:
	var dice: Array = []
	for di in god_icons:
		dice.append(di.value)
	_god_done = view.get("round", 0)
	god_bar.visible = false
	Net.god_dice(dice)
	_set_status("Tirage imposé")

# Rendu de l'historique (#60) : « Sly 3×⚂ → Bot1 5×⚂ → … » — toutes les
# enchères sauf la courante (déjà dans la pill), 5 dernières max.
func _update_bid_history() -> void:
	if not is_instance_valid(_bid_hist_row):
		return
	for c in _bid_hist_row.get_children():
		c.queue_free()
	var prev := _bid_history.slice(0, -1)
	_bid_hist.visible = not prev.is_empty()
	if prev.size() > 5:
		_bid_hist_row.add_child(UI.label("…", 20, Color(1, 1, 1, 0.6), 700))
		prev = prev.slice(-5)
	for h in prev:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 5)
		# Pastille couleur siège : l'info couleur reste, le texte reste blanc.
		var dot := UI.CircleBadge.new("", UI.PLAYER[int(h.seat) % UI.PLAYER.size()], 14)
		dot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(dot)
		var name_l := UI.label(_player_name(h.seat), 20, Color.WHITE, 800)
		name_l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		name_l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(name_l)
		var qty_l := UI.label("%d×" % int(h.q), 20, Color.WHITE, 900)
		qty_l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		qty_l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(qty_l)
		var die := UI.DieIcon.new(int(h.v), 26)
		die.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(die)
		_bid_hist_row.add_child(row)

func _player_by_seat(seat: int) -> Dictionary:
	for p in UI.arr(view.get("players")):
		if int(p.get("seat", -1)) == seat:
			return p
	return {}

func _update_turn() -> void:
	var turn: int = view.get("turn", -1)
	var mine: int = view.get("your_seat", -1)
	var mine_turn: bool = turn == mine and not view.get("over", false)
	if _turn_tween:
		_turn_tween.kill()
		_turn_tween = null
	turn_lbl.modulate.a = 1.0
	if mine_turn:
		turn_lbl.text = "À TOI DE JOUER !"
		turn_lbl.add_theme_color_override("font_color", Color.WHITE)
		turn_lbl.add_theme_stylebox_override("normal", UI.sb(UI.ORANGE, UI.ORANGE_DK, 20, 0, 3))
		turn_lbl.visible = true
		if not _turn_was_mine:
			UI.punch(turn_lbl, 0.3)
			_queue_sfx("notif-tour")
			# Vibration au début de mon tour (#25) — rappelle le joueur qui
			# ne regarde pas l'écran pendant les tours adverses.
			if OS.get_name() == "Android":
				Input.vibrate_handheld(80)
		if not UI.reduce_anim:
			_turn_tween = turn_lbl.create_tween().set_loops()
			_turn_tween.tween_property(turn_lbl, "modulate:a", 0.55, 0.45)
			_turn_tween.tween_property(turn_lbl, "modulate:a", 1.0, 0.45)
	elif turn >= 0:
		turn_lbl.text = "Tour de %s" % _player_name(turn)
		turn_lbl.add_theme_color_override("font_color", UI.DIM)
		var tsb := UI.sb(UI.PANEL, UI.EDGE, 20, 1)
		tsb.shadow_color = Color(0, 0, 0, 0.3)
		tsb.shadow_size = 6
		tsb.shadow_offset = Vector2(0, 3)
		turn_lbl.add_theme_stylebox_override("normal", tsb)
		turn_lbl.visible = true
	else:
		turn_lbl.visible = false
	_turn_was_mine = mine_turn
	# Pastille du joueur de tour : anneau blanc lumineux + pulse douce.
	if turn != _turn_hl_seat:
		_hl_seat(_turn_hl_seat, false)
		_turn_hl_seat = turn
		_hl_seat(turn, true)

# Active/désactive la mise en valeur du pseudo d'un siège (tour en cours).
func _hl_seat(s: int, on: bool) -> void:
	if s < 0 or not seats.has(s) or not seats[s].has("chip"):
		return
	var seat: Dictionary = seats[s]
	var chip: Label = seat["chip"]
	var sp: Sprite3D = seat["badge_sp"]
	if seat.has("hl_tween") and seat["hl_tween"]:
		seat["hl_tween"].kill()
		seat.erase("hl_tween")
		sp.scale = Vector3.ONE
	var col := UI.PLAYER[s % UI.PLAYER.size()]
	if on:
		var hsb := UI.sb(col, Color.WHITE, 20, 3)
		hsb.shadow_color = Color(1, 1, 1, 0.45)
		hsb.shadow_size = 10
		chip.add_theme_stylebox_override("normal", hsb)
		var tw := sp.create_tween().set_loops()
		tw.tween_property(sp, "scale", Vector3.ONE * 1.09, 0.55).set_trans(Tween.TRANS_SINE)
		tw.tween_property(sp, "scale", Vector3.ONE, 0.55).set_trans(Tween.TRANS_SINE)
		seat["hl_tween"] = tw
	else:
		chip.add_theme_stylebox_override("normal", UI.sb(col, col, 20, 0))

# Enchère en cours : « 5 × ⚄ par <chip> » dans la pill blanche du haut.
# La pill fait un punch à chaque nouvelle enchère (feedback du changement).
func _update_bid() -> void:
	var b := UI.obj(view.get("bid"))
	var sig := "%s.%d.%d.%d" % [view.get("has_bid", false), int(b.get("quantity", 0)),
		int(b.get("value", 0)), int(view.get("round", 1))]
	if sig != _last_bid_sig:
		_last_bid_sig = sig
		UI.punch(bid_pill, 0.1)
		# #15 : le stepper propose la quantité de l'enchère en cours (« 8 »
		# après un 8×5) au lieu de repartir à 1 — la face reste au choix
		# de l'utilisateur. Nouvelle manche sans enchère → retour à 1.
		qty_val = maxi(1, int(b.get("quantity", 0))) if view.get("has_bid", false) else 1
		if is_instance_valid(qty_lbl):
			qty_lbl.text = str(qty_val)
	for c in bid_row.get_children():
		c.queue_free()
	if view.get("has_bid", false):
		bid_row.add_child(UI.label(str(int(b.get("quantity", 0))), 34, UI.INK, 700, true))
		bid_row.add_child(UI.label("×", 24, UI.DIM, 800))
		# Le dé est un carré centré dans la ligne, le texte repose sur sa
		# baseline → décalage visuel (#67) : on le descend un peu.
		var dm := MarginContainer.new()
		dm.add_theme_constant_override("margin_top", 3)
		dm.add_child(UI.DieIcon.new(int(b.get("value", 1)), 34))
		bid_row.add_child(dm)
		bid_row.add_child(UI.label("par", 20, UI.DIM, 600))
		bid_row.add_child(UI.player_chip(_player_name(view.get("bidder", -1)), int(view.get("bidder", -1))))
	else:
		bid_row.add_child(UI.label("Manche %d — pas encore d'enchère" % int(view.get("round", 1)), 20, UI.DIM, 600))
	palifico_lbl.visible = view.get("palifico", false)

# Reproduction client-side de la légalité (miroir de game.LegalBid) pour
# activer/désactiver le bouton — le serveur reste l'arbitre.
func _legal(q: int, v: int) -> bool:
	if q < 1 or v < 1 or v > 6:
		return false
	if not view.get("has_bid", false):
		return view.get("palifico", false) or v != 1  # ouverture : paco interdit
	var c := UI.obj(view.get("bid"))
	var cq: int = c.get("quantity", 0)
	var cv: int = c.get("value", 1)
	if view.get("palifico", false):
		return q > cq  # valeur figée côté serveur
	if cv == 1 and v != 1:
		return q >= 2 * cq + 1
	if cv != 1 and v == 1:
		return q >= int(ceil(cq / 2.0))
	return q > cq or (q == cq and v > cv)

# Bouton de stepper : texte bleu plat dans la pill bordée (style maquette).
func _step_btn(t: String) -> Button:
	var b := Button.new()
	b.text = t
	b.custom_minimum_size = Vector2(76, 76)
	b.add_theme_font_override("font", UI.font_w(800))
	b.add_theme_font_size_override("font_size", 36)
	b.add_theme_color_override("font_color", UI.BLUE)
	b.add_theme_color_override("font_hover_color", UI.BLUE_HI)
	# Feedback du tap en turquoise, pas en bleu foncé (#19).
	b.add_theme_color_override("font_pressed_color", UI.BLUE_HI)
	var tr := UI.sb(Color(0, 0, 0, 0), Color(0, 0, 0, 0), 10, 0)
	for st in ["normal", "focus", "disabled"]:
		b.add_theme_stylebox_override(st, tr)
	b.add_theme_stylebox_override("pressed", UI.sb(Color(UI.BLUE_HI, 0.22), Color(0, 0, 0, 0), 10, 0))
	b.add_theme_stylebox_override("hover", UI.sb(Color(UI.BLUE, 0.16), Color(0, 0, 0, 0), 10, 0))
	return b

func _set_qty(delta: int) -> void:
	var nv: int = clampi(qty_val + delta, 1, 60)
	if nv == qty_val:
		return
	qty_val = nv
	qty_lbl.text = str(qty_val)
	UI.punch(qty_lbl, 0.2)
	# Tick haptique par pas (#48) — muet aux bornes, c'est le signal
	# qu'on est au min/max.
	if OS.get_name() == "Android":
		Input.vibrate_handheld(15)
	_update_actions()

# Sélecteur de face : la face choisie est cerclée bleu, les autres atténuées.
func _set_face(v: int) -> void:
	val_face = v
	for i in face_icons.size():
		var ic: UI.DieIcon = face_icons[i]
		ic.sel = i + 1 == v
		ic.modulate.a = 1.0 if ic.sel else 0.45
		ic.queue_redraw()
	_update_actions()

# Arme un projectile : l'anneau suit la sélection, punch sur la chip choisie.
func _set_item(kind: String) -> void:
	cur_item = kind
	for k in item_icons:
		var ic: UI.ItemIcon = item_icons[k]
		var now: bool = k == kind
		if ic.sel != now:
			ic.sel = now
			ic.queue_redraw()
		if now:
			UI.punch(ic, 0.15)

# Écran de vol Calzone (§1.5) : construit une fois par vol — titre,
# consigne, puis une chip cliquable par adversaire vivant. Le tap envoie
# l'action steal ; le snapshot suivant ferme l'écran (steal_pending → -1).
var _steal_built := -1 # manche pour laquelle l'écran a été construit

func _build_steal_picker() -> void:
	var round_no: int = view.get("round", 0)
	if _steal_built == round_no and steal_box.get_child_count() > 0:
		return
	_steal_built = round_no
	for c in steal_box.get_children():
		c.queue_free()
	var title := UI.label("CALZONE !", 58, Color("#63D97A"), 700, true)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_constant_override("shadow_offset_x", 0)
	title.add_theme_constant_override("shadow_offset_y", 5)
	title.resized.connect(func() -> void: title.pivot_offset = title.size / 2.0)
	steal_box.add_child(title)
	var sub := UI.label("Calza exact — vole un dé à qui ?", 15, Color("#9AA7C6"), 800)
	sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sub.uppercase = true
	steal_box.add_child(sub)
	steal_row = HBoxContainer.new()
	steal_row.alignment = BoxContainer.ALIGNMENT_CENTER
	steal_row.add_theme_constant_override("separation", 14)
	steal_box.add_child(steal_row)
	var mine: int = view.get("your_seat", -1)
	for p in UI.arr(view.get("players")):
		var s: int = int(p.get("seat", -1))
		if s == mine or int(p.get("dice_count", 0)) == 0:
			continue
		var chip := UI.player_chip(_player_name(s), s, 22)
		chip.mouse_filter = Control.MOUSE_FILTER_STOP
		var seat := s
		chip.gui_input.connect(func(ev: InputEvent) -> void:
			if UI.tap(ev):
				Net.steal(seat))
		steal_row.add_child(chip)
	var hint := UI.label("Pas de choix = victime automatique à la fin du timer", 13, Color("#7E8BAE"), 700)
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	steal_box.add_child(hint)
	UI.pop_in(title)

func _update_actions() -> void:
	var spectator: bool = view.get("your_seat", -1) < 0
	var steal_pending: int = int(view.get("steal_pending", -1))
	var must_steal: bool = steal_pending == view.get("your_seat", -2)
	# Pendant un vol Calzone, la barre d'enchères est masquée : le voleur a
	# son écran de choix, les autres (joueurs et spectateurs) attendent.
	if steal_pending >= 0 and not must_steal:
		_set_status("%s choisit sa victime…" % _player_name(steal_pending))
	action_bar.visible = not spectator and not view.get("over", false) and steal_pending < 0
	if spectator:
		if steal_panel:
			steal_panel.visible = false
		return
	if must_steal:
		_build_steal_picker()
	if steal_panel: # pas encore construit au premier appel (_set_face dans _hud)
		steal_panel.visible = must_steal
	if steal_pending >= 0:
		return
	var my_turn: bool = view.get("turn", -1) == view.get("your_seat", -2) and not view.get("over", false)
	var game_opts := UI.obj(UI.obj(view.get("options")).get("game"))
	# Salsa (§1.5) : enchère et dudo jouables hors de son tour — le calza
	# reste réservé au joueur de tour.
	var salsa: bool = UI.arr(game_opts.get("rules")).has("salsa")
	var can_bid: bool = my_turn or salsa
	bid_btn.disabled = not can_bid or not _legal(qty_val, val_face)
	dudo_btn.disabled = not can_bid or not view.get("has_bid", false)
	calza_btn.disabled = not my_turn or not view.get("has_bid", false) or not game_opts.get("calza_enabled", true)

# ---- Événements serveur (révélation, pertes, fin) ----

func _on_events(events: Array) -> void:
	for e in events:
		match e.get("type", ""):
			"round_start":
				_bid_history.clear()
				_update_bid_history()
				_queue_sfx("dices")
				_drip_done = false
			"bid":
				var b := UI.obj(e.get("bid"))
				_bid_history.append({"seat": int(e.get("player", -1)),
					"q": int(b.get("quantity", 0)), "v": int(b.get("value", 1))})
				_update_bid_history()
			"reveal":
				_shake = 0.13 # verdict dudo/calza (#42)
				_shake_t = 0.0
				# Battement dramatique : le panneau de révélation
				# arrive ~0,4 s après le début de la secousse.
				await get_tree().create_timer(0.4).timeout
				_show_reveal(e)
			"die_lost":
				if e.get("player", -1) == view.get("your_seat", -1):
					_shake = 0.18 # c'est TON dé (#42)
					_shake_t = 0.0
					_reveal_sfx("de-perdu") # réservé au perdant (#46)
				if reveal_panel.visible:
					_verdict_flash_sub("%s perd un dé" % _player_name(e.get("player", -1)), UI.RED)
			"die_gained":
				if e.get("player", -1) == view.get("your_seat", -1):
					_reveal_sfx("win-dice") # réservé au gagnant (#47)
				if reveal_panel.visible:
					_verdict_flash_sub("%s regagne un dé" % _player_name(e.get("player", -1)), UI.GREEN)
			"steal_pending":
				# Calzone (§1.5) : le voleur passe à l'écran de choix ;
				# les autres gardent la révélation (le jeu est suspendu).
				if e.get("player", -1) == view.get("your_seat", -2):
					_hide_reveal()
			"eliminated":
				_set_status("%s est éliminé" % _player_name(e.get("player", -1)))
			"game_over":
				_seq_sfx("partie-terminee")
				_show_game_over(e)

# SFX : un AudioStreamPlayer par son, créé à la demande (§4.3).
var _sfx_players := {}
const SFX_DIR := "res://audio/"

# Joue le son immédiatement, ou le diffère au retour à la table quand
# l'overlay de révélation est encore affiché (Continuer / fin du timer).
func _queue_sfx(name: String) -> void:
	if reveal_panel.visible:
		_pending_sfx.append(name)
	else:
		_seq_sfx(name)

# File séquentielle anti-superposition : chaque son attend la fin du
# précédent (ex. « Dudo ! » puis « dé perdu » pendant la révélation).
var _sfx_seq: Array = []
var _sfx_seq_busy := false

func _seq_sfx(name: String) -> void:
	_sfx_seq.append(name)
	_pump_sfx_seq()

func _pump_sfx_seq() -> void:
	if _sfx_seq_busy or _sfx_seq.is_empty():
		return
	_sfx_seq_busy = true
	var name: String = _sfx_seq.pop_front()
	_sfx(name)
	get_tree().create_timer(_sfx_len(name) + 0.15).timeout.connect(
		func() -> void:
			if is_instance_valid(self):
				_sfx_seq_busy = false
				_pump_sfx_seq())

func _sfx_len(name: String) -> float:
	var s: AudioStream = load(SFX_DIR + name + ".mp3")
	return s.get_length() if s != null else 0.5

func _sfx(name: String) -> void:
	if UI.sfx_muted:
		return
	var p: AudioStreamPlayer = _sfx_players.get(name)
	if not is_instance_valid(p):
		p = AudioStreamPlayer.new()
		p.stream = load(SFX_DIR + name + ".mp3")
		add_child(p)
		_sfx_players[name] = p
	p.volume_db = UI.sfx_db()
	p.play()

func _player_name(seat: int) -> String:
	return _player_by_seat(seat).get("name", "?")

# Toast éphémère (4 s) — génération pour invalider les timers précédents.
func _leave() -> void:
	Net.leave()
	get_tree().call_deferred("change_scene_to_file", "res://menu.tscn")

# Rappel des règles (#35) : bases du Perudo + options et règles perso
# actives sur cette table — pour un testeur qui découvre le jeu.
func _help_modal() -> void:
	var g := UI.obj(UI.obj(view.get("options")).get("game"))
	var opts := UI.obj(view.get("options"))
	var lines: Array = [
		"Enchéris une quantité de dés (tous ceux de la table) ou doute : Dudo = « tu mens », Calza = « l'enchère est exacte ».",
	]
	if bool(g.get("paco_joker", false)):
		var paco := "Le paco (face 1) est joker : il compte pour toutes les faces."
		if bool(g.get("palifico_enabled", false)):
			paco += " Il le perd en palifico."
		lines.append(paco)
	if bool(g.get("calza_enabled", false)):
		lines.append("Calza exact : tu regagnes un dé ; raté : tu en perds un.")
	if int(opts.get("timer_seconds", 0)) > 0:
		lines.append("Minuteur : %d s par action, sinon enchère auto." % int(opts.get("timer_seconds")))
	for id in UI.arr(g.get("rules")):
		lines.append("• %s : %s" % [String(RULE_NAMES.get(id, id)),
			String(RULE_DESCS.get(id, ""))])

	var m := UI.open_modal(self, minf(560.0, get_viewport().get_visible_rect().size.x - 60), false, 0.45, 14)
	var t := UI.pix_label("RÈGLES", 14, UI.BLUE)
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	m.add_child(t)
	for txt in lines:
		var d := UI.label(txt, 18, UI.INK, 600)
		d.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		m.add_child(d)
	var ok := UI.button("OK", "primary", true)
	ok.pressed.connect(m.close)
	m.add_child(ok)

# Scrim de confirmation d'abandon (#28) : Rester / Quitter, tap sur le
# fond = annuler.
func _confirm_quit() -> void:
	var m := UI.open_modal(self, 460)
	var t := UI.pix_label("QUITTER ?", 14, UI.RED_DK)
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	m.add_child(t)
	var d := UI.label("Abandonner la partie en cours ?", 19, UI.INK, 600)
	d.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	m.add_child(d)
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 12)
	m.add_child(row)
	var cancel := UI.button("RESTER", "btn", true)
	cancel.pressed.connect(m.close)
	row.add_child(cancel)
	var quit := UI.button("QUITTER", "dudo", true)
	quit.pressed.connect(_leave)
	row.add_child(quit)

# ---- Panneau admin (§4.5) : tirages, expulsion, résolution, fin ----

func _admin_modal() -> void:
	var m := UI.open_modal(self, minf(480.0, get_viewport().get_visible_rect().size.x - 60))
	var t := UI.pix_label("ADMIN", 14, UI.ORANGE_DK)
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	m.add_child(t)
	var playing: bool = view.get("state") == "playing" and not view.get("over", false)
	for p in UI.arr(view.get("players")):
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		m.add_child(row)
		var nm := UI.label("%s%s" % [String(p.get("name", "?")),
			" (bot)" if bool(p.get("bot", false)) else ""], 18, UI.INK, 700)
		nm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(nm)
		var seat: int = p.get("seat", -1)
		var pd: Dictionary = p.duplicate()
		# Pas de DÉS sur sa propre ligne : ses dés se fixent via le mode
		# dieu (barre dédiée), le panneau ne sert qu'aux autres joueurs.
		if playing and seat >= 0 and seat != int(view.get("your_seat", -1)):
			var dice_btn := UI.button("DÉS", "btn")
			dice_btn.custom_minimum_size = Vector2(0, 40)
			dice_btn.pressed.connect(func() -> void: _admin_dice_modal(seat, pd))
			row.add_child(dice_btn)
		var pid: String = p.get("id", "")
		# Sa propre ligne via l'id public « you » (PlayerView.id n'est plus
		# le jeton ; le serveur refuserait de toute façon l'auto-expulsion).
		if pid != String(view.get("you", Net.token)):
			var kick := UI.button("✕", "btn")
			kick.custom_minimum_size = Vector2(44, 40)
			kick.add_theme_font_size_override("font_size", 20)
			var pname := String(p.get("name", "?"))
			kick.pressed.connect(func() -> void:
				m.close()
				_admin_kick_confirm(pid, pname))
			row.add_child(kick)
	var row2 := HBoxContainer.new()
	row2.alignment = BoxContainer.ALIGNMENT_CENTER
	row2.add_theme_constant_override("separation", 12)
	m.add_child(row2)
	if playing:
		var res := UI.button("RÉSOUDRE", "primary", true)
		res.pressed.connect(func() -> void:
			Net.admin_resolve()
			m.close()
			_set_status("Résolution forcée"))
		row2.add_child(res)
	var end := UI.button("TERMINER", "dudo", true)
	end.pressed.connect(func() -> void:
		m.close()
		_admin_end_confirm())
	row2.add_child(end)

# Choix du tirage d'un joueur : une rangée de DieIcons (tap = face
# suivante, comme la barre dieu), pré-remplie avec les dés actuels
# visibles ou des 1.
func _admin_dice_modal(seat: int, p: Dictionary) -> void:
	var m := UI.open_modal(self, minf(480.0, get_viewport().get_visible_rect().size.x - 60))
	var t := UI.pix_label("TIRAGE DE %s" % String(p.get("name", "?")).to_upper(), 14, UI.ORANGE_DK)
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	m.add_child(t)
	var cc := CenterContainer.new()
	m.add_child(cc)
	var box := HBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	cc.add_child(box)
	var vals := UI.arr(p.get("dice"))
	if vals.is_empty():
		for i in int(p.get("dice_count", 1)):
			vals.append(1)
	var icons: Array = []
	for v in vals:
		var di := UI.DieIcon.new(int(v), 44)
		di.mouse_filter = Control.MOUSE_FILTER_STOP
		di.gui_input.connect(func(ev: InputEvent) -> void:
			if UI.tap(ev):
				di.value = di.value % 6 + 1
				di.queue_redraw()
				UI.punch(di, 0.12))
		icons.append(di)
		box.add_child(di)
	var ok := UI.button("CONFIRMER", "primary", true)
	ok.pressed.connect(func() -> void:
		var dice: Array = []
		for di in icons:
			dice.append(di.value)
		Net.admin_dice(seat, dice)
		m.close()
		_set_status("Tirage imposé à %s" % String(p.get("name", "?"))))
	m.add_child(ok)

# Expulser = action destructrice (élimination en jeu, bannissement en
# salle) : confirmation avant envoi (#61).
func _admin_kick_confirm(pid: String, pname: String) -> void:
	var m := UI.open_modal(self, 460)
	var t := UI.pix_label("EXPULSER ?", 14, UI.RED_DK)
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	m.add_child(t)
	var d := UI.label("Expulser « %s » de la table ?" % pname, 19, UI.INK, 600)
	d.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	d.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	m.add_child(d)
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 12)
	m.add_child(row)
	var cancel := UI.button("ANNULER", "btn", true)
	cancel.pressed.connect(m.close)
	row.add_child(cancel)
	var go := UI.button("EXPULSER", "dudo", true)
	go.pressed.connect(func() -> void:
		Net.admin_kick(pid)
		m.close()
		_set_status("Expulsion demandée"))
	row.add_child(go)

func _admin_end_confirm() -> void:
	var m := UI.open_modal(self, 460)
	var t := UI.pix_label("TERMINER ?", 14, UI.RED_DK)
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	m.add_child(t)
	var d := UI.label("Clôturer la salle pour tout le monde ?", 19, UI.INK, 600)
	d.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	m.add_child(d)
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 12)
	m.add_child(row)
	var cancel := UI.button("RESTER", "btn", true)
	cancel.pressed.connect(m.close)
	row.add_child(cancel)
	var go := UI.button("TERMINER", "dudo", true)
	go.pressed.connect(func() -> void:
		Net.admin_end()
		m.close()
		_set_status("Salle clôturée"))
	row.add_child(go)

func _set_status(t: String) -> void:
	status_gen += 1
	var gen := status_gen
	status_lbl.text = t
	status_lbl.visible = not t.is_empty()
	if t.is_empty():
		return
	UI.pop_in(status_lbl)
	get_tree().create_timer(4.0).timeout.connect(func() -> void:
		if gen == status_gen:
			status_lbl.visible = false)

# ---- Révélation : scrim laiteux, titre pop, comptage animé (specs §7) ----

# « X perd/regagne un dé » (#45) : agrandi, coloré (rouge/vert), flash
# néon en boucle jusqu'à la fermeture de la révélation.
func _verdict_flash_sub(txt: String, col: Color) -> void:
	if _verdict_flash:
		_verdict_flash.kill()
	reveal_verdict_sub.text = txt
	reveal_verdict_sub.add_theme_font_size_override("font_size", 30)
	reveal_verdict_sub.add_theme_color_override("font_color", col)
	reveal_verdict_sub.add_theme_color_override("font_outline_color", col.darkened(0.55))
	reveal_verdict_sub.add_theme_constant_override("outline_size", 8)
	reveal_verdict_sub.add_theme_color_override("font_shadow_color", Color(col, 0.5))
	reveal_verdict_sub.add_theme_constant_override("shadow_offset_y", 3)
	reveal_verdict_sub.modulate.a = 1.0
	if not UI.reduce_anim:
		_verdict_flash = reveal_verdict_sub.create_tween().set_loops()
		_verdict_flash.tween_property(reveal_verdict_sub, "modulate:a", 0.25, 0.14)
		_verdict_flash.tween_property(reveal_verdict_sub, "modulate:a", 1.0, 0.16)

# SFX de verdict synchronisé sur la fin du comptage vert (#46/#47) :
# différé tant que la révélation est affichée, immédiat sinon ; annulé
# si une nouvelle révélation est arrivée entre-temps (reveal_gen).
func _reveal_sfx(name: String) -> void:
	if not reveal_panel.visible or _reveal_done_at <= 0.0:
		_seq_sfx(name)
		return
	var d := maxf(0.0, _reveal_done_at - Time.get_unix_time_from_system())
	var gen := reveal_gen
	get_tree().create_timer(d).timeout.connect(func() -> void:
		if reveal_panel.visible and gen == reveal_gen:
			_seq_sfx(name))

func _show_reveal(e: Dictionary) -> void:
	reveal_gen += 1
	var gen := reveal_gen
	var calza: bool = e.get("calza", false)
	reveal_title.text = "CALZA !" if calza else "DUDO !"
	_seq_sfx("calza" if calza else "dudo")
	var tcol := Color("#79DC72") if calza else Color("#FF6E66")
	reveal_title.add_theme_color_override("font_color", tcol)
	reveal_title.add_theme_color_override("font_outline_color", tcol.darkened(0.5))
	reveal_title.add_theme_constant_override("outline_size", 8)
	reveal_title.add_theme_color_override("font_shadow_color", Color(tcol, 0.45))
	reveal_glow.modulate = Color(tcol, 0.26)
	# Le halo respire en boucle.
	if _glow_pulse:
		_glow_pulse.kill()
	_glow_pulse = reveal_glow.create_tween().set_loops()
	_glow_pulse.tween_property(reveal_glow, "modulate:a", 0.36, 1.2)
	_glow_pulse.tween_property(reveal_glow, "modulate:a", 0.18, 1.2)

	var b := UI.obj(e.get("bid"))
	var face := int(b.get("value", 1))
	var qty := int(b.get("quantity", 0))
	var challenger := _player_name(e.get("player", -1))
	var bidder := _player_name(e.get("bidder", -1))
	reveal_sub.text = ("%s parie que l'enchère de %s est exacte" % [challenger, bidder]) if calza \
		else ("%s conteste l'enchère de %s" % [challenger, bidder])

	for c in reveal_bid_line.get_children():
		c.queue_free()
	reveal_bid_line.add_child(UI.label(str(qty), 28, Color.WHITE, 700, true))
	reveal_bid_line.add_child(UI.label("×", 17, Color("#9AA7C6"), 800))
	reveal_bid_line.add_child(UI.DieIcon.new(face, 36))

	# Dés par joueur : colonne nom alignée à droite + dés (les concordants
	# s'illumineront un à un).
	for c in reveal_dice_box.get_children():
		c.queue_free()
	var lit: Array = []
	var dice_rows := UI.arr(e.get("dice"))
	for i in dice_rows.size():
		var row := HBoxContainer.new()
		row.alignment = BoxContainer.ALIGNMENT_CENTER
		row.add_theme_constant_override("separation", 10)
		var nm := HBoxContainer.new()
		nm.custom_minimum_size.x = 100
		nm.alignment = BoxContainer.ALIGNMENT_END
		nm.add_child(UI.player_chip(_player_name(i), i, 18))
		row.add_child(nm)
		var rvdice := HBoxContainer.new()
		rvdice.add_theme_constant_override("separation", 10)
		row.add_child(rvdice)
		var icons: Array = []
		for dv in UI.arr(dice_rows[i]):
			var di := UI.DieIcon.new(int(dv), 36)
			di.pivot_offset = Vector2(18, 18)
			var matches := int(dv) == face or (face != 1 and int(dv) == 1)
			if matches:
				lit.append(di)
			else:
				di.modulate.a = 0.35
			di.scale = Vector2.ZERO
			rvdice.add_child(di)
			icons.append(di)
		reveal_dice_box.add_child(row)
		# Entrée en cascade : chaque dé pop avec rebond, décalé par position.
		for j in icons.size():
			var pop: Tween = icons[j].create_tween()
			pop.tween_property(icons[j], "scale", Vector2.ONE, 0.35) \
				.set_delay(0.1 + i * 0.07 + j * 0.05) \
				.set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)

	var total := int(e.get("count", 0))
	reveal_count.text = "0"
	reveal_verdict.text = ""
	reveal_verdict_sub.text = ""
	reveal_verdict_sub.modulate.a = 1.0
	reveal_fill.offset_right = 0.0
	reveal_panel.modulate.a = 0.0
	reveal_panel.visible = true
	var fade := create_tween()
	fade.tween_property(reveal_panel, "modulate:a", 1.0, 0.22)

	# Titre : pop avec rebond puis wobble infini (comme la maquette).
	reveal_title.scale = Vector2(0.4, 0.4)
	reveal_title.rotation = 0.0
	reveal_title.modulate.a = 0.0
	var pop := create_tween()
	pop.set_parallel()
	pop.tween_property(reveal_title, "scale", Vector2.ONE, 0.6).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	pop.tween_property(reveal_title, "modulate:a", 1.0, 0.25)
	get_tree().create_timer(0.6).timeout.connect(func() -> void:
		if gen != reveal_gen or _wobble_tween:
			return
		_wobble_tween = reveal_title.create_tween().set_loops()
		_wobble_tween.tween_property(reveal_title, "scale", Vector2(1.04, 1.04), 1.1).set_trans(Tween.TRANS_SINE)
		_wobble_tween.parallel().tween_property(reveal_title, "rotation_degrees", -1.0, 1.1).set_trans(Tween.TRANS_SINE)
		_wobble_tween.tween_property(reveal_title, "scale", Vector2.ONE, 1.1).set_trans(Tween.TRANS_SINE)
		_wobble_tween.parallel().tween_property(reveal_title, "rotation_degrees", 0.0, 1.1).set_trans(Tween.TRANS_SINE))

	# Comptage animé : un dé s'allume toutes les 0,4 s.
	for i in lit.size():
		var ic: UI.DieIcon = lit[i]
		var n := i + 1
		get_tree().create_timer(0.5 + i * 0.4).timeout.connect(func() -> void:
			if gen != reveal_gen or not is_instance_valid(ic):
				return
			ic.glow = true
			ic.modulate.a = 1.0
			ic.queue_redraw()
			# Le dé qui s'allume fait un punch (scale 1.45 → 1 avec rebond).
			ic.scale = Vector2(1.45, 1.45)
			var it := ic.create_tween()
			it.tween_property(ic, "scale", Vector2.ONE, 0.25) \
				.set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
			reveal_count.text = str(mini(n, total))
			# Petit punch sur le compteur à chaque dé concordant.
			if not UI.reduce_anim:
				reveal_count.scale = Vector2(1.3, 1.3)
				var pt := create_tween()
				pt.tween_property(reveal_count, "scale", Vector2.ONE, 0.18))
	_reveal_done_at = Time.get_unix_time_from_system() + 0.5 + lit.size() * 0.4 + 0.3
	get_tree().create_timer(0.5 + lit.size() * 0.4 + 0.3).timeout.connect(func() -> void:
		if gen != reveal_gen:
			return
		reveal_count.text = str(total)
		# Verdict d'après le résultat (le nom du perdant arrive via die_lost).
		if calza:
			reveal_verdict.text = "L'enchère était exacte !" if total == qty else "L'enchère n'était pas exacte !"
		else:
			reveal_verdict.text = "L'enchère tenait !" if total >= qty else "L'enchère ne tenait pas !"
		reveal_verdict.modulate.a = 0.0
		var vt := create_tween()
		vt.tween_property(reveal_verdict, "modulate:a", 1.0, 0.3))

	# « Continuer » : remplissage bleu de gauche à droite sur 10 s puis fermeture.
	if reveal_tween:
		reveal_tween.kill()
	reveal_tween = create_tween()
	# Largeur fixe de la capsule (340) — le layout n'est pas encore fait
	# à cet instant, on anime vers la valeur connue.
	reveal_tween.tween_property(reveal_fill, "offset_right", 340.0, 10.0)
	reveal_tween.tween_callback(_hide_reveal)

func _hide_reveal() -> void:
	reveal_gen += 1
	_reveal_done_at = 0.0
	if _verdict_flash:
		_verdict_flash.kill()
		_verdict_flash = null
	if reveal_tween:
		reveal_tween.kill()
		reveal_tween = null
	if _wobble_tween:
		_wobble_tween.kill()
		_wobble_tween = null
	if _glow_pulse:
		_glow_pulse.kill()
		_glow_pulse = null
	reveal_panel.visible = false
	# SFX différés pendant la révélation : enchaînés après ceux en cours.
	for n in _pending_sfx:
		_seq_sfx(n)
	_pending_sfx.clear()

func _show_game_over(e: Dictionary) -> void:
	_hide_reveal()
	for c in over_box.get_children():
		c.queue_free()
	var ranking := UI.arr(e.get("ranking"))
	var i_won: bool = not ranking.is_empty() and int(ranking[0]) == int(view.get("your_seat", -2))
	var tcol := Color("#FFC94D") if i_won else Color("#E9EDF7") # or victoire / blanc-bleu
	var t := UI.label("VICTOIRE !" if i_won else "PARTIE TERMINÉE", 50, tcol, 700, true)
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	t.add_theme_color_override("font_outline_color", tcol.darkened(0.5))
	t.add_theme_constant_override("outline_size", 8)
	t.add_theme_color_override("font_shadow_color", Color(tcol, 0.4))
	t.add_theme_constant_override("shadow_offset_y", 5)
	over_box.add_child(t)
	UI.pop_in(t)
	for r in ranking.size():
		var seat: int = int(ranking[r])
		var cc := CenterContainer.new()
		var chip := UI.player_chip("%d. %s" % [r + 1, _player_name(seat)], seat, 22)
		cc.add_child(chip)
		over_box.add_child(cc)
		UI.pop_in(chip, 0.35 + r * 0.1)
	var btns := VBoxContainer.new()
	btns.custom_minimum_size.x = 380
	btns.add_theme_constant_override("separation", 12)
	over_box.add_child(btns)
	rematch_btn = UI.button("Revanche", "primary")
	rematch_btn.visible = view.get("your_seat", -1) >= 0 # joueurs seulement
	rematch_btn.pressed.connect(func() -> void: Net.rematch())
	btns.add_child(rematch_btn)
	var back_btn := UI.button("Retour au menu", "btn")
	back_btn.pressed.connect(func() -> void:
		Net.leave()
		get_tree().call_deferred("change_scene_to_file", "res://menu.tscn"))
	btns.add_child(back_btn)
	over_root.modulate.a = 0.0
	over_root.visible = true
	var fade := create_tween()
	fade.tween_property(over_root, "modulate:a", 1.0, 0.25)
	if rematch_btn.visible:
		rematch_btn.call_deferred("grab_focus")
	else:
		back_btn.call_deferred("grab_focus")

# ---- Emotes (lancer d'items) : envoi optimiste + réception ----

func _unhandled_input(event: InputEvent) -> void:
	var pos := Vector2.ZERO
	var pressed := false
	if event is InputEventScreenTouch and event.pressed:
		pos = event.position
		pressed = true
	elif event is InputEventMouseButton and event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT \
			and event.device != InputEvent.DEVICE_ID_EMULATION:
		pos = event.position
		pressed = true
	if not pressed:
		return
	var from := cam.project_ray_origin(pos)
	var to := from + cam.project_ray_normal(pos) * 10.0
	var query := PhysicsRayQueryParameters3D.create(from, to)
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	if hit.is_empty():
		return
	if hit.collider.has_meta("badge"):
		_show_seat_dice(int(hit.collider.get_meta("badge")))
		return
	if not hit.collider.has_meta("mii"):
		return
	var mii: Node3D = hit.collider.get_meta("mii")
	Net.emote(mii.get_meta("seat"), cur_item)  # le serveur diffuse aux autres
	_throw_item(mii, cur_item)                 # anim optimiste locale

# Ma main flotte au-dessus du panneau d'action, dont la hauteur varie
# (barre mode dieu, enchère en cours…). Recalée à chaque resize/visibilité.
func _place_hand() -> void:
	if not is_instance_valid(hand_cc) or not is_instance_valid(action_bar):
		return
	var clearance := 22
	if action_bar.visible:
		clearance += int(action_bar.size.y)
	hand_cc.offset_bottom = -clearance
	hand_cc.offset_top = -clearance - 56
	# Colonnes latérales (chat+mute à gauche, items à droite) et panneau
	# chat : le plus bas possible, juste au-dessus de ma main (56 px + 10
	# de marge). Ancrées bas + grow BEGIN : elles s'étendent vers le haut.
	var cols_bottom := -(clearance + 66)
	for c in [_left_col, _items_col, chat_panel]:
		if is_instance_valid(c):
			c.offset_top = cols_bottom
			c.offset_bottom = cols_bottom
	# Jauge horizontale (#22) : même bande que la main, centrée dessus.
	# Largeur FIXE (#24) — la mesure dynamique de la main variait en cours
	# de partie ; 180 px reste sous les dés centrés dans tous les cas.
	if is_instance_valid(timer_gauge):
		var center := clearance + 28.0
		timer_gauge.offset_top = -center - 11.0
		timer_gauge.offset_bottom = -center + 11.0
		timer_gauge.offset_right = 192.0

# Jauge de tour (#22) : se vide de droite à gauche, bleu clair.
func _update_timer_gauge() -> void:
	if not is_instance_valid(timer_gauge):
		return
	var on: bool = _turn_deadline > 0.0 and view.get("state") == "playing" \
		and not bool(view.get("over", false))
	timer_gauge.visible = on
	if not on:
		return
	var rem: float = _turn_deadline - Time.get_unix_time_from_system()
	var ratio: float = clampf(rem / maxf(_turn_total, 0.001), 0.0, 1.0)
	timer_fill.anchor_right = ratio
	# Moins de 5 s : pulsation rouge — la tension monte (#41).
	if rem < 5.0:
		var pulse: float = 0.5 + 0.5 * sin(sway_t * 9.0)
		timer_fill.color = UI.RED.lerp(Color("#FFAFAA"), pulse)
	else:
		timer_fill.color = UI.BLUE_HI

# Dés révélés d'un siège (mode dieu §4.5 / Dé public §1.5) : modale au
# tap sur son badge — refermée par un tap n'importe où (#20).
func _show_seat_dice(p_seat: int) -> void:
	var vals: Array = seats.get(p_seat, {}).get("dice_vals", [])
	if vals.is_empty():
		return
	var m := UI.open_modal(hud_layer, 0.0, true, 0.5) # CanvasLayer : au-dessus du HUD
	var ttl := UI.player_chip(_player_name(p_seat), p_seat, 24)
	ttl.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	m.add_child(ttl)
	var drow := HBoxContainer.new()
	drow.alignment = BoxContainer.ALIGNMENT_CENTER
	drow.add_theme_constant_override("separation", 12)
	drow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	m.add_child(drow)
	for dv in vals:
		var di := UI.DieIcon.new(int(dv), 56)
		di.mouse_filter = Control.MOUSE_FILTER_IGNORE
		drow.add_child(di)

func _on_notice(d: Dictionary) -> void:
	match d.get("kind", ""):
		"emote":
			# ne pas rejouer notre propre emote (déjà animée en optimiste)
			if d.get("from", "") != Net.last_name and ITEMS.has(d.get("text", "")):
				var seat := int(d.get("target", "-1"))
				if seat == int(view.get("your_seat", -2)):
					# Moi la cible : pas de Mii — le projectile arrive en vue
					# subjective vers la caméra ; coulissures au 1er jet reçu.
					_item_incoming(d.get("text"), int(d.get("from_seat", -1)))
				elif seats.has(seat) and seats[seat].has("mii"):
					_throw_item(seats[seat]["mii"], d.get("text"), int(d.get("from_seat", -1)))
		"chat":
			var from_name := String(d.get("from", "?"))
			var chat_txt := String(UI.chat_text(d.get("text", "")))
			_set_status("%s : %s" % [from_name, chat_txt])
			_chat_bubble(from_name, chat_txt)

# ---- HUD (charte Wii — portrait uniquement) ----

func _hud() -> void:
	var layer := CanvasLayer.new()
	hud_layer = layer
	add_child(layer)

	# Safe-area Android (#40) : encoche en haut, barre gestuelle en bas.
	# Conversion px physiques → unités canvas (stretch canvas_items/expand).
	var safe_top := 0.0
	var safe_bottom := 0.0
	var sa := DisplayServer.get_display_safe_area()
	var wsz := DisplayServer.window_get_size()
	# Android seulement : ailleurs le rect est vide ou non fiable — sans
	# cette garde le panneau saute à mi-écran.
	if OS.get_name() == "Android" and wsz.y > 0 and sa.size.y > 0 and sa.size.y <= wsz.y:
		var scl: float = get_viewport().get_visible_rect().size.y / float(wsz.y)
		safe_top = clampf(float(sa.position.y), 0.0, float(wsz.y) * 0.25) * scl
		safe_bottom = clampf(float(wsz.y - sa.end.y), 0.0, float(wsz.y) * 0.25) * scl

	# Bandeau haut : titre, badge de tour, enchère en cours.
	var top := VBoxContainer.new()
	top.set_anchors_preset(Control.PRESET_TOP_WIDE)
	top.offset_top = 12 + safe_top
	top.alignment = BoxContainer.ALIGNMENT_CENTER
	top.add_theme_constant_override("separation", 8)
	layer.add_child(top)

	title_lbl = UI.label("%s — %s" % [view.get("name", "Doodo"), view.get("code", "")], 15, UI.DIM, 800)
	title_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var tsb := UI.sb(Color(UI.PANEL, 0.66), Color(0, 0, 0, 0), 14, 0)
	tsb.content_margin_top = 4
	tsb.content_margin_bottom = 4
	title_lbl.add_theme_stylebox_override("normal", tsb)
	top.add_child(title_lbl)

	var tc := CenterContainer.new()
	top.add_child(tc)
	turn_lbl = UI.label("", 26, Color.WHITE, 700, true)
	turn_lbl.resized.connect(func() -> void: turn_lbl.pivot_offset = turn_lbl.size / 2.0)
	turn_lbl.visible = false
	tc.add_child(turn_lbl)

	var bc := CenterContainer.new()
	top.add_child(bc)
	bid_pill = UI.panel()
	bid_pill.resized.connect(func() -> void: bid_pill.pivot_offset = bid_pill.size / 2.0)
	bc.add_child(bid_pill)
	bid_row = HBoxContainer.new()
	bid_row.alignment = BoxContainer.ALIGNMENT_CENTER
	bid_row.add_theme_constant_override("separation", 8)
	bid_pill.add_child(bid_row)

	# Historique des enchères de la manche (#60) : ligne sous la pill dans
	# son propre fond translucide — les enchères précédentes, la courante
	# reste dans la pill. Caché tant qu'aucune enchère n'a d'historique.
	var hc := CenterContainer.new()
	top.add_child(hc)
	_bid_hist = PanelContainer.new()
	var hsb := UI.sb(Color(0, 0, 0, 0.35), Color(0, 0, 0, 0), 10, 0)
	hsb.content_margin_left = 12
	hsb.content_margin_right = 12
	hsb.content_margin_top = 5
	hsb.content_margin_bottom = 5
	_bid_hist.add_theme_stylebox_override("panel", hsb)
	_bid_hist.visible = false
	hc.add_child(_bid_hist)
	_bid_hist_row = HBoxContainer.new()
	_bid_hist_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_bid_hist_row.add_theme_constant_override("separation", 14)
	_bid_hist.add_child(_bid_hist_row)

	var pc := CenterContainer.new()
	top.add_child(pc)
	palifico_lbl = UI.pill("PALIFICO", Color("#FFF3D6"), UI.ORANGE_DK, 15)
	palifico_lbl.visible = false
	pc.add_child(palifico_lbl)

	# Règles perso actives (§1.5) : une pill par règle, fixes pour toute la
	# partie — construites une seule fois depuis options.game.rules.
	var rc := CenterContainer.new()
	top.add_child(rc)
	rules_row = HBoxContainer.new()
	rules_row.alignment = BoxContainer.ALIGNMENT_CENTER
	rules_row.add_theme_constant_override("separation", 6)
	rc.add_child(rules_row)

	# Toast éphémère haut-centre (chat, éliminations).
	var sc := CenterContainer.new()
	top.add_child(sc)
	status_lbl = UI.pill("", UI.PANEL, UI.INK, 18)
	status_lbl.visible = false
	sc.add_child(status_lbl)

	# Quitter : petit bouton discret en haut à droite.
	var leave_btn := UI.button("Quitter", "btn")
	leave_btn.custom_minimum_size = Vector2(0, 44)
	leave_btn.add_theme_font_size_override("font_size", 18)
	leave_btn.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	leave_btn.offset_left = -110
	leave_btn.offset_right = -12
	leave_btn.offset_top = 12 + safe_top
	leave_btn.offset_bottom = 56 + safe_top
	leave_btn.pressed.connect(func() -> void:
		# En partie : confirmation (#28) — un tap accidentel ne doit pas
		# abandonner la table.
		if view.get("state") == "playing":
			_confirm_quit()
		else:
			_leave())
	layer.add_child(leave_btn)

	# Aide « ? » (#35) : rappel des règles en cours — à gauche de Quitter.
	var help_btn := UI.button("?", "btn")
	help_btn.custom_minimum_size = Vector2(56, 44)
	help_btn.add_theme_font_size_override("font_size", 24)
	help_btn.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	help_btn.offset_left = -182
	help_btn.offset_right = -126
	help_btn.offset_top = 12 + safe_top
	help_btn.offset_bottom = 56 + safe_top
	help_btn.pressed.connect(_help_modal)
	layer.add_child(help_btn)

	# Admin (§4.5) : bouton discret à gauche de « ? », visible seulement
	# si le compte lié porte le flag admin (serveur).
	if bool(Net.account_info.get("admin", false)):
		var admin_btn := UI.button("★", "btn")
		admin_btn.custom_minimum_size = Vector2(56, 44)
		admin_btn.add_theme_font_size_override("font_size", 22)
		admin_btn.set_anchors_preset(Control.PRESET_TOP_RIGHT)
		admin_btn.offset_left = -254
		admin_btn.offset_right = -198
		admin_btn.offset_top = 12 + safe_top
		admin_btn.offset_bottom = 56 + safe_top
		admin_btn.pressed.connect(_admin_modal)
		layer.add_child(admin_btn)

	# Ma main : rangée d'icônes flottant juste au-dessus du panneau. La
	# position suit la hauteur RÉELLE du panneau (variable selon le tour,
	# le mode dieu…) — les offsets fixes la laissaient recouverte (#20).
	hand_cc = CenterContainer.new()
	hand_cc.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	layer.add_child(hand_cc)
	my_dice_box = HBoxContainer.new()
	my_dice_box.add_theme_constant_override("separation", 10)
	hand_cc.add_child(my_dice_box)

	# Sélecteur de projectile : chips verticales au bord droit, le plus bas
	# possible (juste au-dessus de ma main — bas recalé dans _place_hand).
	# L'item armé porte un anneau bleu ; le tap sur un joueur le lance.
	_items_col = VBoxContainer.new()
	_items_col.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	_items_col.offset_left = -72
	_items_col.offset_right = -12
	_items_col.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_items_col.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_items_col.add_theme_constant_override("separation", 10)
	layer.add_child(_items_col)
	for kind in ITEMS:
		var ic := UI.ItemIcon.new(kind, 54)
		ic.tooltip_text = ITEMS[kind].label
		var k: String = kind
		ic.gui_input.connect(func(ev: InputEvent) -> void:
			if UI.tap(ev):
				_set_item(k))
		item_icons[kind] = ic
		_items_col.add_child(ic)
	_set_item("tomato")

	# Jauge de tour (#22) : barre horizontale au-dessus du panneau d'action
	# (alignée sur son bord gauche), à gauche de ma main — se vide de
	# droite à gauche pendant MON tour, invisible sinon.
	timer_gauge = Panel.new()
	timer_gauge.add_theme_stylebox_override("panel", UI.sb(Color(0, 0, 0, 0.5), UI.EDGE, 8, 2))
	timer_gauge.anchor_left = 0.0
	timer_gauge.anchor_top = 1.0
	timer_gauge.anchor_right = 0.0
	timer_gauge.anchor_bottom = 1.0
	timer_gauge.offset_left = 12 # alignée sur le bord gauche du panneau
	timer_gauge.visible = false
	layer.add_child(timer_gauge)
	timer_fill = ColorRect.new()
	timer_fill.color = UI.BLUE_HI
	timer_fill.anchor_bottom = 1.0
	timer_fill.offset_left = 5
	timer_fill.offset_top = 5
	timer_fill.offset_right = -5
	timer_fill.offset_bottom = -5
	timer_gauge.add_child(timer_fill)

	# Panneau d'action en bas : hug content vers le haut, coins arrondis en
	# haut seulement — effet « bottom sheet » mobile.
	action_bar = UI.panel()
	var asb := action_bar.get_theme_stylebox("panel") as StyleBoxFlat
	asb.corner_radius_bottom_left = 0
	asb.corner_radius_bottom_right = 0
	action_bar.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	action_bar.offset_left = 12
	action_bar.offset_right = -12
	action_bar.offset_top = -14
	action_bar.offset_bottom = -14 - safe_bottom
	action_bar.grow_vertical = Control.GROW_DIRECTION_BEGIN
	action_bar.resized.connect(_place_hand)
	action_bar.visibility_changed.connect(_place_hand)
	_place_hand.call_deferred()
	layer.add_child(action_bar)

	var av := VBoxContainer.new()
	av.add_theme_constant_override("separation", 11)
	action_bar.add_child(av)

	# Barre mode dieu : « Tes dés » + dés cliquables (tap = face suivante) +
	# « OK ». Visible tant qu'aucune enchère n'est posée dans la manche —
	# le choix remplace le lancer (§4.5), pas d'enchère « répondue ».
	god_bar = HBoxContainer.new()
	god_bar.alignment = BoxContainer.ALIGNMENT_CENTER
	god_bar.add_theme_constant_override("separation", 8)
	god_bar.visible = false
	av.add_child(god_bar)
	var gl := UI.label("Tes dés —", 20, Color.WHITE, 800)
	gl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	god_bar.add_child(gl)
	god_icons_box = HBoxContainer.new()
	god_icons_box.add_theme_constant_override("separation", 6)
	god_bar.add_child(god_icons_box)
	var gok := UI.button("OK", "btn")
	gok.custom_minimum_size = Vector2(0, 44)
	gok.pressed.connect(_god_confirm)
	god_bar.add_child(gok)

	# pickcol : stepper quantité sur sa ligne (cibles tactiles ~60 px — #14),
	# sélecteur de faces agrandi en dessous : une seule ligne était trop serrée.
	var pickcol := VBoxContainer.new()
	pickcol.add_theme_constant_override("separation", 12)
	av.add_child(pickcol)

	var stepcc := CenterContainer.new()
	pickcol.add_child(stepcc)
	var step := PanelContainer.new()
	var stsb := UI.sb(UI.PANEL, UI.EDGE, 14, 2)
	stsb.content_margin_top = 6
	stsb.content_margin_bottom = 6
	step.add_theme_stylebox_override("panel", stsb)
	stepcc.add_child(step)
	var sh := HBoxContainer.new()
	sh.add_theme_constant_override("separation", 4)
	step.add_child(sh)
	var minus := _step_btn("−")
	minus.pressed.connect(func() -> void: _set_qty(-1))
	sh.add_child(minus)
	qty_lbl = UI.label("1", 38, UI.INK, 700, true)
	qty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	qty_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	qty_lbl.custom_minimum_size = Vector2(84, 76)
	sh.add_child(qty_lbl)
	var plus := _step_btn("+")
	plus.pressed.connect(func() -> void: _set_qty(1))
	sh.add_child(plus)

	var facecc := CenterContainer.new()
	pickcol.add_child(facecc)
	var face_row := HBoxContainer.new()
	face_row.alignment = BoxContainer.ALIGNMENT_CENTER
	face_row.add_theme_constant_override("separation", 10)
	facecc.add_child(face_row)
	for v in 6:
		var ic := UI.DieIcon.new(v + 1, 60)
		ic.pivot_offset = Vector2(30, 30)
		ic.mouse_filter = Control.MOUSE_FILTER_STOP
		var face := v + 1
		ic.gui_input.connect(func(ev: InputEvent) -> void:
			if UI.tap(ev):
				_set_face(face)
				var ft := ic.create_tween()
				ft.tween_property(ic, "scale", Vector2(1.28, 1.28), 0.07)
				ft.tween_property(ic, "scale", Vector2.ONE, 0.14) \
					.set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT))
		face_icons.append(ic)
		face_row.add_child(ic)

	# btnrow : trois actions à largeur égale (comme la maquette).
	var btnrow := HBoxContainer.new()
	btnrow.alignment = BoxContainer.ALIGNMENT_CENTER
	btnrow.add_theme_constant_override("separation", 9)
	av.add_child(btnrow)

	bid_btn = UI.button("Enchérir", "primary")
	bid_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bid_btn.pressed.connect(func() -> void: Net.bid(qty_val, val_face))
	btnrow.add_child(bid_btn)
	dudo_btn = UI.button("Dudo !", "dudo")
	dudo_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	dudo_btn.pressed.connect(func() -> void: Net.dudo())
	btnrow.add_child(dudo_btn)
	calza_btn = UI.button("Calza !", "calza")
	calza_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	calza_btn.pressed.connect(func() -> void: Net.calza())
	btnrow.add_child(calza_btn)

	_set_face(1)

	# Overlay de révélation « night club » : dégradé bleu nuit opaque, orbes
	# lumineux, trame de pois claire, halo coloré derrière le titre.
	reveal_panel = Control.new()
	reveal_panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	reveal_panel.visible = false
	layer.add_child(reveal_panel)

	_night_bg(reveal_panel)

	# Halo derrière le titre — teinté rouge ou vert à l'événement.
	reveal_glow = UI.orb(Color(1, 1, 1, 0.0), 420.0)
	reveal_glow.position = Vector2(-60, -230)
	reveal_panel.add_child(reveal_glow)

	var rmargin := MarginContainer.new()
	rmargin.set_anchors_preset(Control.PRESET_FULL_RECT)
	rmargin.add_theme_constant_override("margin_top", 96)
	rmargin.add_theme_constant_override("margin_left", 22)
	rmargin.add_theme_constant_override("margin_right", 22)
	reveal_panel.add_child(rmargin)

	var rv := VBoxContainer.new()
	rv.add_theme_constant_override("separation", 20)
	rmargin.add_child(rv)

	reveal_title = UI.label("DUDO !", 58, Color("#FF6E66"), 700, true)
	reveal_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	reveal_title.add_theme_constant_override("shadow_offset_x", 0)
	reveal_title.add_theme_constant_override("shadow_offset_y", 5)
	reveal_title.resized.connect(func() -> void:
		reveal_title.pivot_offset = reveal_title.size / 2.0)
	rv.add_child(reveal_title)

	reveal_sub = UI.label("", 14, Color("#9AA7C6"), 800)
	reveal_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	reveal_sub.uppercase = true
	rv.add_child(reveal_sub)

	var bidc := CenterContainer.new()
	rv.add_child(bidc)
	var bid_p := PanelContainer.new()
	var bid_sb := UI.sb(Color(1, 1, 1, 0.08), Color(1, 1, 1, 0.22), 18, 1)
	bid_sb.content_margin_left = 26
	bid_sb.content_margin_right = 26
	bid_sb.content_margin_top = 12
	bid_sb.content_margin_bottom = 12
	bid_p.add_theme_stylebox_override("panel", bid_sb)
	bidc.add_child(bid_p)
	reveal_bid_line = HBoxContainer.new()
	reveal_bid_line.alignment = BoxContainer.ALIGNMENT_CENTER
	reveal_bid_line.add_theme_constant_override("separation", 10)
	bid_p.add_child(reveal_bid_line)

	reveal_dice_box = VBoxContainer.new()
	reveal_dice_box.add_theme_constant_override("separation", 18)
	rv.add_child(reveal_dice_box)

	reveal_count = UI.label("0", 44, Color("#63D97A"), 700, true)
	reveal_count.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	reveal_count.add_theme_color_override("font_shadow_color", Color(0.24, 0.9, 0.42, 0.35))
	reveal_count.add_theme_constant_override("shadow_offset_y", 3)
	reveal_count.resized.connect(func() -> void:
		reveal_count.pivot_offset = reveal_count.size / 2.0)
	rv.add_child(reveal_count)

	reveal_verdict = UI.label("", 17, Color("#E9EDF7"), 800)
	reveal_verdict.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	rv.add_child(reveal_verdict)

	reveal_verdict_sub = UI.label("", 14, Color("#9AA7C6"), 700)
	reveal_verdict_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	rv.add_child(reveal_verdict_sub)

	# « Continuer » : capsule blanche centrée — remplissage bleu clair
	# avec liseré droit bleu, timer de 10 s déguisé.
	var wrapc := CenterContainer.new()
	rv.add_child(wrapc)
	var wrap := Control.new()
	wrap.custom_minimum_size = Vector2(340, 58)
	wrapc.add_child(wrap)
	# La capsule reste blanche dans les deux thèmes (overlay toujours nuit).
	var rbg := PanelContainer.new()
	rbg.set_anchors_preset(Control.PRESET_FULL_RECT)
	rbg.add_theme_stylebox_override("panel", UI.sb(Color("#FFFFFF"), Color("#DCE3EE"), 29, 1, 3))
	wrap.add_child(rbg)
	reveal_fill = PanelContainer.new()
	reveal_fill.anchor_bottom = 1.0
	reveal_fill.offset_right = 0.0
	reveal_fill.clip_contents = true
	var fsb := UI.sb(Color(UI.BLUE, 0.3), UI.BLUE, 29, 0)
	fsb.border_width_right = 3
	reveal_fill.add_theme_stylebox_override("panel", fsb)
	wrap.add_child(reveal_fill)
	var rbtn_lbl := UI.label("Continuer", 19, UI.BLUE, 800)
	rbtn_lbl.set_anchors_preset(Control.PRESET_FULL_RECT)
	rbtn_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	rbtn_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	wrap.add_child(rbtn_lbl)
	var rbtn := Button.new()
	rbtn.set_anchors_preset(Control.PRESET_FULL_RECT)
	var transparent := UI.sb(Color(0, 0, 0, 0), Color(0, 0, 0, 0), 29, 0)
	for st in ["normal", "hover", "pressed", "focus", "disabled"]:
		rbtn.add_theme_stylebox_override(st, transparent)
	rbtn.pressed.connect(_hide_reveal)
	wrap.add_child(rbtn)

	var hint := UI.label("La manche reprend automatiquement", 13, Color("#7E8BAE"), 700)
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	rv.add_child(hint)

	# Écran de vol Calzone (§1.5) : même ambiance « night club » que la
	# révélation — titre, chips des victimes cliquables, puis la vue
	# snapshot décide de la fermeture (steal_pending repasse à -1).
	steal_panel = Control.new()
	steal_panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	steal_panel.visible = false
	layer.add_child(steal_panel)
	_night_bg(steal_panel)
	var smargin := MarginContainer.new()
	smargin.set_anchors_preset(Control.PRESET_FULL_RECT)
	smargin.add_theme_constant_override("margin_top", 96)
	smargin.add_theme_constant_override("margin_left", 22)
	smargin.add_theme_constant_override("margin_right", 22)
	steal_panel.add_child(smargin)
	steal_box = VBoxContainer.new()
	steal_box.add_theme_constant_override("separation", 24)
	smargin.add_child(steal_box)

	# Overlay fin de partie : même ambiance « night club » que la révélation.
	over_root = Control.new()
	over_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	over_root.visible = false
	layer.add_child(over_root)
	_night_bg(over_root)
	var oc := CenterContainer.new()
	oc.set_anchors_preset(Control.PRESET_FULL_RECT)
	over_root.add_child(oc)
	over_box = VBoxContainer.new()
	over_box.add_theme_constant_override("separation", 14)
	oc.add_child(over_box)

	# Chat en partie : messages prédéfinis uniquement (§4.3) — bouton à
	# mi-hauteur à gauche (miroir des items à droite), panneau de choix
	# qui s'ouvre à sa droite. Canal unique : joueurs et spectateurs
	# peuvent tous envoyer. En dernier : au-dessus des panneaux/overlays.
	_left_col = VBoxContainer.new()
	_left_col.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_left_col.offset_left = 14
	_left_col.offset_right = 14
	# Le plus bas possible — juste au-dessus de ma main, recalé avec la
	# colonne des items dans _place_hand.
	_left_col.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_left_col.add_theme_constant_override("separation", 14)
	layer.add_child(_left_col)
	var chat_btn := UI.button("💬", "btn")
	chat_btn.custom_minimum_size = Vector2(60, 60)
	chat_btn.add_theme_font_size_override("font_size", 26)
	_left_col.add_child(chat_btn)

	chat_panel = UI.panel()
	chat_panel.visible = false
	var cv := VBoxContainer.new()
	cv.add_theme_constant_override("separation", 6)
	chat_panel.add_child(cv)
	for id in UI.CHAT_MSGS:
		var b := UI.button(UI.CHAT_MSGS[id], "btn")
		b.custom_minimum_size = Vector2(340, 46)
		b.add_theme_font_size_override("font_size", 16)
		var mid: String = id
		b.pressed.connect(func() -> void:
			Net.chat(mid)
			chat_panel.visible = false)
		cv.add_child(b)
	chat_panel.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	chat_panel.grow_horizontal = Control.GROW_DIRECTION_END
	chat_panel.grow_vertical = Control.GROW_DIRECTION_BEGIN
	chat_panel.offset_left = 86
	chat_panel.offset_right = 86
	layer.add_child(chat_panel)
	chat_btn.pressed.connect(func() -> void: chat_panel.visible = not chat_panel.visible)

	# Mute SFX en juego : debajo del botón de chat, persiste el ajuste.
	var mute_btn := UI.button("🔊" if not UI.sfx_muted else "🔇", "btn")
	mute_btn.custom_minimum_size = Vector2(60, 60)
	mute_btn.add_theme_font_size_override("font_size", 24)
	_left_col.add_child(mute_btn)
	mute_btn.pressed.connect(func() -> void:
		UI.set_audio(not UI.sfx_muted, UI.sfx_volume)
		mute_btn.text = "🔇" if UI.sfx_muted else "🔊")

# Fond « night club » commun aux overlays plein écran (révélation, fin) :
# dégradé bleu nuit opaque + orbes lumineux + trame de pois blanche.
func _night_bg(parent: Control) -> void:
	var bg_tex := TextureRect.new()
	bg_tex.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	bg_tex.stretch_mode = TextureRect.STRETCH_SCALE
	var grad := Gradient.new()
	grad.set_color(0, Color("#0E1530"))
	grad.set_color(1, Color("#1E2B52"))
	var gt := GradientTexture2D.new()
	gt.gradient = grad
	gt.width = 32
	gt.height = 256
	gt.fill = GradientTexture2D.FILL_LINEAR
	gt.fill_from = Vector2(0.5, 0.0)
	gt.fill_to = Vector2(0.5, 1.0)
	bg_tex.texture = gt
	parent.add_child(bg_tex)
	for o in [
		[Vector2(-120, 120), Color("#3FC8EC"), 0.22, 340.0],
		[Vector2(430, 560), Color("#7BC94E"), 0.18, 400.0],
		[Vector2(-60, 980), Color("#FFB45F"), 0.15, 330.0],
	]:
		var orb := UI.orb(Color(o[1], o[2]), o[3])
		orb.position = o[0]
		parent.add_child(orb)
	var d := UI.Dots.new()
	d.col = Color(1, 1, 1, 0.06)
	parent.add_child(d)

# Bulle de chat au-dessus du Mii de l'émetteur (#39) — Label3D billboard,
# visible ~2,5 s puis fondu. Rien pour soi : pas de Mii en vue subjective.
func _chat_bubble(from_name: String, text: String) -> void:
	if from_name == Net.last_name or text.is_empty():
		return
	for p in UI.arr(view.get("players")):
		var seat_no := int(p.get("seat", -1))
		if p.get("name") != from_name or not seats.has(seat_no) \
				or not seats[seat_no].has("mii"):
			continue
		var seat: Dictionary = seats[seat_no]
		if seat.has("bubble") and is_instance_valid(seat["bubble"]):
			seat["bubble"].queue_free()
		var mii: Node3D = seat["mii"]
		var lbl := Label3D.new()
		lbl.text = text
		lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		lbl.pixel_size = 0.004
		lbl.font_size = 56
		lbl.outline_size = 14
		lbl.no_depth_test = true # lisible même derrière le décor
		lbl.modulate = Color.WHITE
		lbl.outline_modulate = Color(0, 0, 0, 0.85)
		lbl.position = mii.position + Vector3(0, 2.4, 0)
		add_child(lbl)
		seat["bubble"] = lbl
		var tw := lbl.create_tween()
		tw.tween_interval(2.2)
		tw.tween_property(lbl, "transparency", 1.0, 0.5)
		tw.tween_callback(lbl.queue_free)
		return

func _process(delta: float) -> void:
	sway_t += delta
	cam.rotation.y += sin(sway_t * 0.6) * 0.00005
	cam.rotation.x += cos(sway_t * 0.45) * 0.00004
	# Shake caméra (#42) : oscillation amortie ~0,9 s — une vraie
	# secousse lisible, pas un jitter frénétique à chaque frame.
	if _shake_t >= 0.0:
		_shake_t += delta
		var env: float = _shake * exp(-4.5 * _shake_t)
		if UI.reduce_anim:
			env = 0.0 # shake d'écran coupé par l'option (#44)
		cam.h_offset = sin(_shake_t * 52.0) * env
		cam.v_offset = cos(_shake_t * 44.0) * env * 0.7
		if env < 0.001:
			_shake_t = -1.0
			cam.h_offset = 0.0
			cam.v_offset = 0.0
	_update_timer_gauge()

# ---- Scène : décor, table, caméra, tomate (identiques au proto) ----

# Palettes Mii du salon (référence — une scène peut fournir les siennes).
const SALON_SKINS: Array[Color] = [Color(0.95, 0.78, 0.6), Color(0.85, 0.62, 0.42), Color(0.98, 0.85, 0.7), Color(0.7, 0.5, 0.35), Color(0.92, 0.72, 0.55), Color(0.8, 0.6, 0.45)]
const SALON_SHIRTS: Array[Color] = [Color(0.2, 0.5, 0.85), Color(0.85, 0.3, 0.25), Color(0.2, 0.65, 0.3), Color(0.9, 0.75, 0.2), Color(0.55, 0.3, 0.7), Color(0.3, 0.7, 0.75)]
const SALON_HAIRS: Array[Color] = [Color(0.2, 0.12, 0.06), Color(0.5, 0.32, 0.15), Color(0.1, 0.1, 0.1), Color(0.75, 0.55, 0.2), Color(0.35, 0.2, 0.1), Color(0.6, 0.6, 0.65)]

var _scene: Dictionary = {} # entrée active du registry de décors

# Registry des décors 3D (specs_artistiques §3). Chaque entrée :
#   build: Callable          construit décor + table + caméra
#   char: Callable(h) -> Node3D  personnage d'un siège (défaut _char_mii)
# `salon` est le décor par défaut et le fallback : id inconnu → salon.
func _scene_registry() -> Dictionary:
	return {
		"salon": {"build": _scene_salon},
		"cimetiere": {"build": _scene_graveyard, "char": _char_skeleton},
		"foret": {"build": _scene_forest, "char": _char_adventurer},
	}

const SKEL_MODELS: Array = [
	preload("res://assets/skeletons/Skeleton_Minion.glb"),
	preload("res://assets/skeletons/Skeleton_Mage.glb"),
	preload("res://assets/skeletons/Skeleton_Rogue.glb"),
	preload("res://assets/skeletons/Skeleton_Warrior.glb"),
]
const ADV_MODELS: Array = [
	preload("res://assets/adventurers/Barbarian.glb"),
	preload("res://assets/adventurers/Knight.glb"),
	preload("res://assets/adventurers/Mage.glb"),
	preload("res://assets/adventurers/Ranger.glb"),
	preload("res://assets/adventurers/Rogue.glb"),
	preload("res://assets/adventurers/Rogue_Hooded.glb"),
]

# Mii aux palettes salon — référence ; une scène peut varier via `char`.
func _char_mii(h: int) -> Node3D:
	return Mii.build(SALON_SKINS[h % 6], SALON_SHIRTS[(h / 6) % 6],
		SALON_HAIRS[(h / 36) % 6], h % 3 == 0, h % 6, h % 4)

func _char_skeleton(h: int) -> Node3D:
	# Tilt pour le Mage (index 1) : son chapeau retombe sur le visage.
	return Kaykit.build(SKEL_MODELS, h % SKEL_MODELS.size(), h, -0.12 if h % 4 == 1 else 0.0)

func _char_adventurer(h: int) -> Node3D:
	return Kaykit.build(ADV_MODELS, h % ADV_MODELS.size(), h)

func _build_scene() -> void:
	var id := String(UI.obj(view.get("options")).get("scene", ""))
	var reg := _scene_registry()
	_scene = reg.get(id, reg["salon"])
	_scene.build.call()

func _scene_salon() -> void:
	_environment()
	_lights()
	_room()
	_table()
	_camera()

# Cimetière nuit : même table/gobelets/caméra que le salon, mais le décor est
# une toile de fond illustrée (assets/graveyard_bg.png) + sol sombre +
# quelques pierres tombales pour la parallaxe.
func _scene_graveyard() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.03, 0.05, 0.09)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.3, 0.38, 0.52)
	env.ambient_light_energy = 0.7
	env.fog_enabled = true
	env.fog_light_color = Color(0.08, 0.12, 0.18)
	env.fog_density = 0.04
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

	# Lune froide + appoint chaud au-dessus de la table pour la lisibilité.
	var moon := DirectionalLight3D.new()
	moon.rotation_degrees = Vector3(-50, -25, 0)
	moon.light_color = Color(0.6, 0.7, 0.95)
	moon.light_energy = 0.8
	moon.shadow_enabled = true
	add_child(moon)

	var key := OmniLight3D.new()
	key.position = Vector3(0, 2.5, 0.3)
	key.light_color = Color(1.0, 0.82, 0.6)
	key.light_energy = 1.1
	key.omni_range = 6.0
	key.shadow_enabled = true
	add_child(key)

	# Sol herbeux sombre.
	var ground := PlaneMesh.new()
	ground.size = Vector2(40, 40)
	add_child(_mesh(ground, Color(0.07, 0.11, 0.08), Vector3(0, -0.01, -4), 1.0))

	_backdrop("res://assets/graveyard_bg.png")

	# Pierres tombales éparses — volumes simples pour casser la planéité
	# du fond et donner de la profondeur aux squelettes.
	var stone := Color(0.28, 0.3, 0.34)
	for t in [
		[Vector3(-3.4, 0.3, -4.6), Vector3(0.5, 0.6, 0.12), 8.0],
		[Vector3(3.6, 0.35, -5.0), Vector3(0.55, 0.7, 0.12), -6.0],
		[Vector3(-2.2, 0.25, -5.8), Vector3(0.42, 0.5, 0.12), -12.0],
		[Vector3(2.4, 0.28, -6.2), Vector3(0.45, 0.56, 0.12), 10.0],
		[Vector3(-4.6, 0.32, -3.0), Vector3(0.5, 0.64, 0.12), 18.0],
		[Vector3(4.7, 0.3, -3.4), Vector3(0.48, 0.6, 0.12), -15.0],
	]:
		var grave := BoxMesh.new()
		grave.size = t[1]
		var gi := _mesh(grave, stone.darkened(randf() * 0.15), t[0], 0.95)
		gi.rotation_degrees.y = t[2]
		add_child(gi)

	# Deux troncs d'arbres morts pour fermer les côtés.
	for side in [-1.0, 1.0]:
		var trunk := CylinderMesh.new()
		trunk.top_radius = 0.1
		trunk.bottom_radius = 0.22
		trunk.height = 4.5
		var ti := _mesh(trunk, Color(0.1, 0.09, 0.1), Vector3(side * 5.2, 2.25, -6.5), 1.0)
		ti.rotation_degrees.z = side * 6.0
		add_child(ti)

	_table()
	_camera()

# Toile de fond : illustration panoramique, non éclairée, centrée derrière
# l'arc de sièges et assez large pour encaisser le léger balancement caméra.
func _backdrop(texture_path: String) -> void:
	var bg := MeshInstance3D.new()
	var bg_quad := QuadMesh.new()
	bg_quad.size = Vector2(28, 15.75) # 16:9
	var bg_mat := StandardMaterial3D.new()
	bg_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	bg_mat.albedo_texture = load(texture_path)
	bg_mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	bg_quad.material = bg_mat
	bg.mesh = bg_quad
	bg.position = Vector3(0, 6.5, -9)
	add_child(bg)

# Forêt : même table/gobelets/caméra, toile de fond clairière + rochers et
# champignons en volume, lumière « soleil à travers la canopée ».
func _scene_forest() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.04, 0.08, 0.07)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.32, 0.44, 0.36)
	env.ambient_light_energy = 0.8
	env.fog_enabled = true
	env.fog_light_color = Color(0.25, 0.4, 0.3)
	env.fog_density = 0.03
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

	# Soleil filtré par la canopée + appoint chaud au-dessus de la table.
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-55, -20, 0)
	sun.light_color = Color(0.85, 0.95, 0.8)
	sun.light_energy = 0.9
	sun.shadow_enabled = true
	add_child(sun)

	var key := OmniLight3D.new()
	key.position = Vector3(0, 2.5, 0.3)
	key.light_color = Color(1.0, 0.82, 0.6)
	key.light_energy = 1.1
	key.omni_range = 6.0
	key.shadow_enabled = true
	add_child(key)

	# Sous-bois : texture procédurale mouchetée (tons des zones d'ombre de
	# l'illustration) — un aplat uniforme jurerait avec le fond peint.
	var ground := PlaneMesh.new()
	ground.size = Vector2(40, 40)
	var gmat := StandardMaterial3D.new()
	gmat.albedo_texture = _ground_tex()
	gmat.uv1_scale = Vector3(16, 16, 16)
	gmat.roughness = 1.0
	ground.material = gmat
	var gi := MeshInstance3D.new()
	gi.mesh = ground
	gi.position = Vector3(0, -0.01, -4)
	add_child(gi)

	_backdrop("res://assets/forest_bg.png")

	# Chemin de dalles qui prolonge le sentier de l'image jusqu'à la table —
	# c'est lui qui fait la transition entre la toile et le premier plan.
	var slab := Color(0.5, 0.45, 0.36)
	for d in [
		[Vector3(0.0, 0.015, -2.6), Vector3(0.5, 0.0, 0.36), 5.0],
		[Vector3(0.15, 0.015, -3.5), Vector3(0.42, 0.0, 0.3), -12.0],
		[Vector3(-0.1, 0.015, -4.3), Vector3(0.48, 0.0, 0.33), 18.0],
		[Vector3(0.2, 0.015, -5.2), Vector3(0.38, 0.0, 0.28), -8.0],
		[Vector3(-0.15, 0.015, -6.0), Vector3(0.44, 0.0, 0.3), 22.0],
		[Vector3(0.1, 0.015, -6.9), Vector3(0.35, 0.0, 0.26), -15.0],
		[Vector3(-0.3, 0.015, 1.9), Vector3(0.55, 0.0, 0.4), 10.0],
		[Vector3(0.25, 0.015, 2.6), Vector3(0.5, 0.0, 0.36), -18.0],
		[Vector3(-0.9, 0.015, 2.1), Vector3(0.42, 0.0, 0.3), 30.0],
		[Vector3(0.9, 0.015, 2.0), Vector3(0.38, 0.0, 0.28), -25.0],
	]:
		var sl := CylinderMesh.new()
		sl.top_radius = 1.0
		sl.bottom_radius = 1.1
		sl.height = 0.06
		sl.radial_segments = 7 # arêtes irrégulières façon pierre taillée
		var si := _mesh(sl, slab.darkened(randf() * 0.15), d[0], 0.95)
		si.scale = Vector3(d[1].x, 1.0, d[1].z) # rayon x/z, hauteur fixe
		si.rotation_degrees.y = d[2]
		add_child(si)

	# Touffes d'herbe en cônes serrés le long du chemin et aux pieds des rochers.
	var tuft := Color(0.1, 0.25, 0.12)
	for g in [
		Vector3(-1.3, 0, -3.0), Vector3(1.4, 0, -3.6), Vector3(-1.5, 0, -4.9),
		Vector3(1.3, 0, -5.5), Vector3(-1.0, 0, -6.5), Vector3(1.1, 0, -7.0),
		Vector3(-3.6, 0, -3.4), Vector3(3.9, 0, -3.0), Vector3(-2.4, 0, -5.6),
		Vector3(2.5, 0, -6.4), Vector3(-1.2, 0, 1.8), Vector3(1.1, 0, 2.2),
		Vector3(-0.6, 0, 2.7), Vector3(1.6, 0, 1.6),
	]:
		var t := CylinderMesh.new()
		t.top_radius = 0.0
		t.bottom_radius = 0.07
		t.height = 0.28
		var ti := _mesh(t, tuft.darkened(randf() * 0.2), g + Vector3(0, 0.14, 0), 1.0)
		ti.rotation_degrees.z = (randf() - 0.5) * 14.0
		add_child(ti)

	# Rochers moussus épars — parallaxe devant la toile de fond.
	var rock := Color(0.3, 0.34, 0.3)
	for r in [
		[Vector3(-3.2, 0.22, -4.6), Vector3(0.7, 0.45, 0.5), 15.0],
		[Vector3(3.5, 0.18, -5.0), Vector3(0.55, 0.36, 0.45), -20.0],
		[Vector3(-2.0, 0.15, -6.0), Vector3(0.5, 0.3, 0.4), 40.0],
		[Vector3(4.5, 0.25, -3.6), Vector3(0.8, 0.5, 0.6), -10.0],
		[Vector3(-4.7, 0.2, -3.2), Vector3(0.6, 0.4, 0.5), 25.0],
	]:
		var rm := SphereMesh.new()
		rm.radius = 0.5
		rm.height = 1.0
		var ri := _mesh(rm, rock.darkened(randf() * 0.12), r[0], 1.0)
		ri.scale = r[1]
		ri.rotation_degrees.y = r[2]
		add_child(ri)

	# Champignons à l'amanite, comme sur l'illustration — pied crème + chapeau
	# rouge en demi-sphère aplatie.
	for m in [
		[Vector3(-2.6, 0, -4.2), 0.55],
		[Vector3(-2.95, 0, -4.0), 0.35],
		[Vector3(3.1, 0, -4.4), 0.5],
		[Vector3(4.2, 0, -5.6), 0.4],
		[Vector3(-4.3, 0, -4.8), 0.6],
	]:
		var pos: Vector3 = m[0]
		var sc: float = m[1]
		var stem := CylinderMesh.new()
		stem.top_radius = 0.06 * sc
		stem.bottom_radius = 0.08 * sc
		stem.height = 0.5 * sc
		add_child(_mesh(stem, Color(0.9, 0.85, 0.7), pos + Vector3(0, 0.25 * sc, 0), 0.9))
		var cap := SphereMesh.new()
		cap.radius = 0.28 * sc
		cap.height = 0.56 * sc
		cap.is_hemisphere = true
		var ci := _mesh(cap, Color(0.75, 0.15, 0.1), pos + Vector3(0, 0.45 * sc, 0), 0.6)
		ci.scale.y = 0.6
		add_child(ci)

	_table()
	_camera()

func _environment() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.05, 0.05, 0.08)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.55, 0.46, 0.36)
	env.ambient_light_energy = 1.0
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

func _lights() -> void:
	var key := OmniLight3D.new()
	key.position = Vector3(0, 2.5, 0.2)
	key.light_color = Color(1.0, 0.84, 0.62)
	key.light_energy = 1.8
	key.omni_range = 7.0
	key.shadow_enabled = true
	add_child(key)

	var fill := OmniLight3D.new()
	fill.position = Vector3(0, 1.8, -3.8)
	fill.light_color = Color(0.5, 0.6, 0.9)
	fill.light_energy = 0.4
	fill.omni_range = 6.0
	add_child(fill)

	for side in [-1.0, 1.0]:
		var sconce := OmniLight3D.new()
		sconce.position = Vector3(side * 3.5, 2.0, -4.0)
		sconce.light_color = Color(1.0, 0.8, 0.55)
		sconce.light_energy = 0.5
		sconce.omni_range = 4.0
		add_child(sconce)

func _room() -> void:
	var floor_m := PlaneMesh.new()
	floor_m.size = Vector2(12, 12)
	add_child(_mesh(floor_m, Color(0.42, 0.28, 0.16), Vector3.ZERO, 0.9))

	var ceil_m := PlaneMesh.new()
	ceil_m.size = Vector2(12, 12)
	var ceil_i := _mesh(ceil_m, Color(0.75, 0.7, 0.62), Vector3(0, 3.0, 0))
	ceil_i.rotation_degrees.x = 180
	add_child(ceil_i)

	var wall_color := Color(0.82, 0.74, 0.6)
	var walls := [
		[Vector3(0, 1.5, -4.5), Vector3(10, 3, 0.12)],
		[Vector3(0, 1.5, 4.5), Vector3(10, 3, 0.12)],
		[Vector3(-4.5, 1.5, 0), Vector3(0.12, 3, 10)],
		[Vector3(4.5, 1.5, 0), Vector3(0.12, 3, 10)],
	]
	for w in walls:
		var wm := BoxMesh.new()
		wm.size = w[1]
		add_child(_mesh(wm, wall_color, w[0]))

	var glass := QuadMesh.new()
	glass.size = Vector2(3.2, 1.6)
	add_child(_mesh(glass, Color(0.06, 0.12, 0.4), Vector3(0, 1.7, -4.42), 0.4, true))

	var frame_mat := Color(0.25, 0.15, 0.08)
	var frame_parts := [
		[Vector3(0, 2.55, -4.4), Vector3(3.4, 0.12, 0.1)],
		[Vector3(0, 0.85, -4.4), Vector3(3.4, 0.12, 0.1)],
		[Vector3(-1.65, 1.7, -4.4), Vector3(0.12, 1.8, 0.1)],
		[Vector3(1.65, 1.7, -4.4), Vector3(0.12, 1.8, 0.1)],
		[Vector3(0, 1.7, -4.4), Vector3(0.08, 1.6, 0.1)],
		[Vector3(-0.82, 1.7, -4.4), Vector3(0.08, 1.6, 0.1)],
		[Vector3(0.82, 1.7, -4.4), Vector3(0.08, 1.6, 0.1)],
	]
	for f in frame_parts:
		var fm := BoxMesh.new()
		fm.size = f[1]
		add_child(_mesh(fm, frame_mat, f[0], 0.6))

	for side in [-1.0, 1.0]:
		var sconce_m := QuadMesh.new()
		sconce_m.size = Vector2(0.25, 0.35)
		add_child(_mesh(sconce_m, Color(1.0, 0.85, 0.55), Vector3(side * 3.5, 2.0, -4.42), 0.5, true))

	var pic := BoxMesh.new()
	pic.size = Vector3(0.9, 0.7, 0.06)
	add_child(_mesh(pic, Color(0.3, 0.45, 0.35), Vector3(-4.42, 1.8, -1.0)))

	for side in [-1.0, 1.0]:
		var pot := CylinderMesh.new()
		pot.top_radius = 0.16
		pot.bottom_radius = 0.12
		pot.height = 0.35
		add_child(_mesh(pot, Color(0.55, 0.35, 0.2), Vector3(side * 3.6, 0.175, -3.6), 0.7))
		for i in 3:
			var leaf := SphereMesh.new()
			leaf.radius = 0.22
			leaf.height = 0.44
			var leaf_m := _mesh(leaf, Color(0.15, 0.4, 0.15).darkened(i * 0.06), Vector3(side * 3.6 + (i - 1) * 0.15, 0.6 + i * 0.12, -3.6), 0.9)
			leaf_m.scale = Vector3(1.0, 1.6, 0.6)
			add_child(leaf_m)

func _table() -> void:
	var top := CylinderMesh.new()
	top.top_radius = TABLE_RADIUS
	top.bottom_radius = TABLE_RADIUS
	top.height = 0.06
	top.radial_segments = 48
	add_child(_mesh(top, Color(0.12, 0.36, 0.2), Vector3(0, 0.75, 0), 0.95))

	var rim := TorusMesh.new()
	rim.inner_radius = TABLE_RADIUS - 0.04
	rim.outer_radius = TABLE_RADIUS + 0.02
	rim.rings = 48
	rim.ring_segments = 12
	add_child(_mesh(rim, Color(0.35, 0.2, 0.1), Vector3(0, 0.78, 0), 0.5))

	var leg := CylinderMesh.new()
	leg.top_radius = 0.12
	leg.bottom_radius = 0.18
	leg.height = 0.75
	# Piètement en fonte sombre — tranche avec le bois du gobelet.
	var leg_mi := _mesh(leg, Color(0.13, 0.14, 0.17), Vector3(0, 0.375, 0), 0.35)
	(leg_mi.mesh.material as StandardMaterial3D).metallic = 0.7
	add_child(leg_mi)

func _cup_mesh() -> MeshInstance3D:
	var cm := CylinderMesh.new()
	cm.top_radius = 0.08
	cm.bottom_radius = 0.105
	cm.height = 0.17
	cm.radial_segments = 24
	return _mesh(cm, Color(0.4, 0.23, 0.1), Vector3.ZERO, 0.55)

func _camera() -> void:
	cam = Camera3D.new()
	cam.fov = _scene.get("cam_fov", 70.0)
	add_child(cam)
	# Défaut reculé (z=3.9) : à 6 joueurs, les sièges d'extrémité de l'arc
	# sortaient du champ dans toutes les scènes (issue #55). cam_pos/cam_fov
	# restent surchargeables par scène via le registry.
	cam.look_at_from_position(_scene.get("cam_pos", Vector3(0, 1.66, 3.9)), Vector3(0, 0.82, -0.3))

# Herbe mouchetée procédurale — tons de sous-bois sombre, répétée en damier
# sur le plan de sol (uv1_scale) pour casser l'aplat uniforme.
func _ground_tex() -> ImageTexture:
	var img := Image.create(64, 64, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.07, 0.14, 0.09))
	for i in 60:
		var c := Vector2i(randi_range(0, 63), randi_range(0, 63))
		var col: Color = [Color(0.1, 0.2, 0.12), Color(0.05, 0.09, 0.07), Color(0.14, 0.22, 0.12), Color(0.09, 0.16, 0.08)][i % 4]
		Die._fill_circle(img, c, randi_range(3, 9), col)
	return ImageTexture.create_from_image(img)

func _make_splat_texture(col: Color) -> ImageTexture:
	var img := Image.create(64, 64, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	for i in 9:
		var c := Vector2i(32 + randi_range(-14, 14), 32 + randi_range(-14, 14))
		Die._fill_circle(img, c, randi_range(7, 16), col)
	return ImageTexture.create_from_image(img)

# Texture des volutes de puanteur : 3 serpentins vert olive, alpha plus
# fort au milieu — les extrémités s'estompent (look « fumée »).
func _make_stink_texture() -> ImageTexture:
	var img := Image.create(64, 96, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	var col := Color(0.85, 0.78, 0.15)
	for k in 3:
		var x0 := 14.0 + k * 18.0
		for y in range(4, 92):
			var x := x0 + sin(y * 0.10 + float(k) * 2.0) * 6.0
			var a := 0.9 * clampf(sin(y * PI / 96.0) * 1.5, 0.0, 1.0)
			Die._fill_circle(img, Vector2i(int(x), y), 2, Color(col, a))
	return ImageTexture.create_from_image(img)

# Puanteur au-dessus de la cible : volutes ondulantes + mouches en orbite
# (inspiration « fumier + mouches » du ticket). Parenté au wrapper du
# personnage — durée ~3 s comme le splat, sortie en fondu.
func _add_stink(mii: Node3D) -> void:
	var stink := Node3D.new()
	# Collé au sommet du crâne : le badge pseudo+dés flotte vers y≈1,67 —
	# plus haut, le miasme empiétait dessus.
	var ay: float = mii.splat_anchor().y if mii.has_method("splat_anchor") else 1.3
	stink.position = Vector3(0, ay + 0.20, 0.04)
	mii.add_child(stink)

	# Volutes : quad billboard — lisible de la caméra quel que soit le siège,
	# non éclairé pour rester visible dans la nuit du cimetière.
	var wisp := MeshInstance3D.new()
	var q := QuadMesh.new()
	q.size = Vector2(0.28, 0.32)
	var qm := StandardMaterial3D.new()
	qm.albedo_texture = stink_tex
	qm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	qm.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	qm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	q.material = qm
	wisp.mesh = q
	wisp.scale = Vector3.ONE * 0.4
	stink.add_child(wisp)
	var pop := stink.create_tween()
	pop.tween_property(wisp, "scale", Vector3.ONE, 0.35).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	# Ondulation lente : respire en hauteur, tangage léger.
	var wob := stink.create_tween().set_loops()
	wob.tween_property(wisp, "position:y", 0.05, 1.2).set_trans(Tween.TRANS_SINE)
	wob.parallel().tween_property(wisp, "rotation:z", 0.14, 1.2).set_trans(Tween.TRANS_SINE)
	wob.tween_property(wisp, "position:y", -0.04, 1.2).set_trans(Tween.TRANS_SINE)
	wob.parallel().tween_property(wisp, "rotation:z", -0.12, 1.2).set_trans(Tween.TRANS_SINE)

	# Mouches : petites sphères sombres en orbite inclinée — rayon > rayon du
	# crâne (≈0,17) pour ne pas traverser la tête, altitude basse pour rester
	# sous le badge. Le signe de la vitesse fixe le sens de rotation.
	for spec in [[0.20, 2.8, -0.03], [0.24, -3.6, 0.05]]:
		var pivot := Node3D.new()
		pivot.rotation.x = randf_range(-0.25, 0.25)
		stink.add_child(pivot)
		var fsm := SphereMesh.new()
		fsm.radius = 0.011
		fsm.height = 0.022
		pivot.add_child(_mesh(fsm, Color(0.09, 0.08, 0.05), Vector3(spec[0], spec[2], 0), 0.4))
		var ph := randf() * TAU
		var spd: float = spec[1]
		var orb := stink.create_tween().set_loops()
		orb.tween_method(func(a: float) -> void: pivot.rotation.y = ph + a,
			0.0, TAU * signf(spd), TAU / absf(spd))

	# Sortie : rétractation + fondu, puis libération.
	get_tree().create_timer(2.6).timeout.connect(func() -> void:
		if not is_instance_valid(stink):
			return
		var out := stink.create_tween()
		out.tween_property(stink, "scale", Vector3.ONE * 0.3, 0.4)
		out.parallel().tween_property(qm, "albedo_color:a", 0.0, 0.4)
		out.tween_callback(stink.queue_free))
# boules décroissantes, l'œuf un ellipsoïde — silhouettes « emoji »
# reconnaissables à cette taille.
func _item_projectile(kind: String, col: Color) -> Node3D:
	if kind == "egg":
		var sm := SphereMesh.new()
		sm.radius = 0.05
		sm.height = 0.1
		var e := _mesh(sm, col, Vector3.ZERO, 0.45)
		e.scale = Vector3(0.85, 1.15, 0.85) # ellipsoïde œuf
		return e
	if kind == "poop":
		var p := Node3D.new()
		for spec in [[0.078, 0.0], [0.058, 0.105], [0.04, 0.185], [0.017, 0.245]]:
			var sm := SphereMesh.new()
			sm.radius = spec[0]
			sm.height = spec[0] * 2.0
			p.add_child(_mesh(sm, col, Vector3(0, spec[1], 0), 0.55))
		return p
	var sm := SphereMesh.new()
	sm.radius = 0.055
	sm.height = 0.11
	return _mesh(sm, col, Vector3.ZERO, 0.5)

func _throw_item(mii: Node3D, kind: String, from_seat := -1) -> void:
	var item: Dictionary = ITEMS[kind]
	var node := _item_projectile(kind, item.color)
	add_child(node)

	# Origine : mes mains si c'est moi (ou un spectateur « dans les tribunes »),
	# sinon la main du lanceur (son Mii, légèrement vers la table).
	var p0 := Vector3(0, 1.15, 2.5)
	if from_seat >= 0 and from_seat != view.get("your_seat", -2) \
			and seats.has(from_seat) and seats[from_seat].has("mii"):
		var fm: Node3D = seats[from_seat]["mii"]
		var inward := -fm.global_position
		inward.y = 0
		p0 = fm.global_position + Vector3(0, 1.25, 0) + inward.normalized() * 0.3
	var p2: Vector3 = mii.impact_point(p0) if mii.has_method("impact_point") \
		else mii.global_position + Vector3(0, 1.32, 0.05)
	var mid := (p0 + p2) / 2.0 + Vector3(0, 0.8, 0)
	var twn := create_tween()
	twn.tween_method(_bezier_move.bind(node, p0, mid, p2), 0.0, 1.0, 0.55).set_ease(Tween.EASE_IN)
	# Rotation en vol : vrille du caca, culbute de l'œuf (spin est un Vector3
	# d'euler appliqué sur la durée de l'arc).
	var spin: Vector3 = item.get("spin", Vector3.ZERO)
	if spin != Vector3.ZERO:
		twn.parallel().tween_property(node, "rotation", spin, 0.55)
	twn.tween_callback(_item_impact.bind(mii, kind, node, p2, p0))

func _bezier_move(t: float, node: Node3D, p0: Vector3, mid: Vector3, p2: Vector3) -> void:
	node.global_position = p0.lerp(mid, t).lerp(mid.lerp(p2, t), t)

# Gerbe de particules d'impact — factorisée : _warm_fx préchauffe son
# shader à l'ouverture de la scène (le 1er impact compilait → lag).
func _impact_particles(col: Color) -> GPUParticles3D:
	var ppm := ParticleProcessMaterial.new()
	ppm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	ppm.emission_sphere_radius = 0.03
	ppm.direction = Vector3(0, 0.6, 0.6)
	ppm.spread = 70.0
	ppm.initial_velocity_min = 1.0
	ppm.initial_velocity_max = 2.4
	ppm.gravity = Vector3(0, -6, 0)
	ppm.scale_min = 0.5
	ppm.scale_max = 1.4
	var gp := GPUParticles3D.new()
	gp.process_material = ppm
	gp.amount = 28
	gp.lifetime = 0.7
	gp.one_shot = true
	gp.explosiveness = 1.0
	var dm := SphereMesh.new()
	dm.radius = 0.012
	dm.height = 0.024
	dm.material = mat(col, 0.5)
	gp.draw_pass_1 = dm
	return gp

# Quad du splat — factorisé pour _warm_fx (même variante de shader).
func _splat_quad(kind: String) -> MeshInstance3D:
	var splat := MeshInstance3D.new()
	var sq := QuadMesh.new()
	sq.size = Vector2(0.2, 0.2)
	var sqm := StandardMaterial3D.new()
	sqm.albedo_texture = splat_texs[kind]
	sqm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	sq.material = sqm
	splat.mesh = sq
	return splat

# Préchauffe les shaders/textures des effets d'impact : chaque variante est
# dessinée une frame sous la table (occluse mais rasterisée). Sans ça, le
# premier lancer compilait les variantes au moment de l'impact — lag visible.
func _warm_fx() -> void:
	var warm := Node3D.new()
	warm.position = Vector3(0, -0.55, 0)
	add_child(warm)
	var gp := _impact_particles(Color.WHITE)
	warm.add_child(gp)
	gp.emitting = true
	warm.add_child(_splat_quad("tomato"))
	# Quad teinté alpha (drips) — variante sans texture.
	var drip := MeshInstance3D.new()
	var dq := QuadMesh.new()
	dq.size = Vector2(0.028, 0.1)
	var dqm := StandardMaterial3D.new()
	dqm.albedo_color = Color.WHITE
	dqm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	dq.material = dqm
	drip.mesh = dq
	warm.add_child(drip)
	# Quad billboard non éclairé (volutes du caca) — autre variante.
	var wisp := MeshInstance3D.new()
	var wq := QuadMesh.new()
	wq.size = Vector2(0.28, 0.32)
	var wqm := StandardMaterial3D.new()
	wqm.albedo_texture = stink_tex
	wqm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	wqm.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	wqm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	wq.material = wqm
	wisp.mesh = wq
	warm.add_child(wisp)
	await get_tree().process_frame
	await get_tree().process_frame
	warm.queue_free()

func _item_impact(mii: Node3D, kind: String, node: Node3D, at: Vector3, from := Vector3.ZERO) -> void:
	node.queue_free()
	var item: Dictionary = ITEMS[kind]
	var col: Color = item.color

	var gp := _impact_particles(col)
	gp.position = at
	add_child(gp)
	gp.emitting = true
	get_tree().create_timer(1.5).timeout.connect(gp.queue_free)

	var splat := _splat_quad(kind)
	if mii.has_method("attach_splat"):
		mii.attach_splat(splat, from)
	else:
		splat.position = Vector3(0, 1.32, 0.16)
		mii.add_child(splat)
	_add_drips(splat, col, int(item.get("drips", 1)))
	get_tree().create_timer(3.0).timeout.connect(splat.queue_free)

	mii.set_face(item.face)
	mii.play_flinch()
	get_tree().create_timer(3.0).timeout.connect(func() -> void: mii.set_face(mii._face))

	# Caca : la puanteur s'attarde au-dessus de la victime.
	if item.get("stink", false):
		_add_stink(mii)

# Un item m'est lancé : vue subjective — le projectile part du lanceur et
# arrive vers la caméra en grossissant (« frappe la lentille »). L'impact
# déclenche les coulissures d'écran UNIQUEMENT au premier jet reçu de la
# manche ; les lancers suivants n'affichent que l'arrivée.
func _item_incoming(kind: String, from_seat: int) -> void:
	var item: Dictionary = ITEMS[kind]
	var node := _item_projectile(kind, item.color)
	add_child(node)
	# Origine : la main du lanceur ; spectateur/inconnu → centre du fond de table.
	var p0 := Vector3(0, 1.35, -1.5)
	if from_seat >= 0 and seats.has(from_seat) and seats[from_seat].has("mii"):
		var fm: Node3D = seats[from_seat]["mii"]
		var inward := -fm.global_position
		inward.y = 0
		p0 = fm.global_position + Vector3(0, 1.25, 0) + inward.normalized() * 0.3
	var p2 := Vector3(0, 1.75, 3.1)  # juste devant la caméra, au-dessus de l'axe
	var mid := (p0 + p2) / 2.0 + Vector3(0, 0.5, 0)
	var twn := create_tween()
	twn.tween_method(_bezier_move.bind(node, p0, mid, p2), 0.0, 1.0, 0.6).set_ease(Tween.EASE_IN)
	var spin: Vector3 = item.get("spin", Vector3.ZERO)
	if spin != Vector3.ZERO:
		twn.parallel().tween_property(node, "rotation", spin, 0.6)
	# Conserve la silhouette (ellipsoïde de l'œuf) en multipliant l'échelle.
	twn.parallel().tween_property(node, "scale", node.scale * 3.2, 0.6).set_ease(Tween.EASE_IN)
	twn.tween_callback(_incoming_impact.bind(node, item))

func _incoming_impact(node: Node3D, item: Dictionary) -> void:
	node.queue_free()
	if _drip_done or UI.reduce_anim:
		return
	_drip_done = true
	_sfx("impact")
	_screen_drips(item.get("splat", item.color))

# Coulissures : stries colorées qui glissent du haut vers le bas de l'écran,
# au-dessus du HUD — donc en passant sur ma main. ~5 s par strie, fondu sur
# le dernier tiers de la glisse.
func _screen_drips(col: Color) -> void:
	var vp := hud_layer.get_viewport().get_visible_rect().size
	var tr := TextureRect.new()
	tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tr.texture = _make_screen_splat_texture(col)
	tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tr.stretch_mode = TextureRect.STRETCH_SCALE
	var w := vp.x * 1.15
	tr.size = Vector2(w, w)
	tr.modulate.a = 1.0
	tr.position = Vector2((vp.x - w) * 0.5, -w)
	hud_layer.add_child(tr)
	# La tache claque sur l'écran, stationne en masquant les dés, puis
	# s'évacue vers le bas en fondant — ~6 s au total.
	var t := create_tween()
	t.tween_property(tr, "position:y", vp.y - w * 0.9, 0.75).set_ease(Tween.EASE_OUT)
	t.parallel().tween_property(tr, "size:y", w * 1.18, 3.6).set_ease(Tween.EASE_IN_OUT)
	t.tween_interval(2.7)
	t.tween_property(tr, "position:y", vp.y + 80.0, 2.3).set_ease(Tween.EASE_IN)
	t.parallel().tween_property(tr, "modulate:a", 0.0, 1.9)
	t.tween_callback(tr.queue_free)

# Éclaboussure écran 512×512 : grappe dense de taches en haut, satellites
# périphériques, puis des coulures fuselées terminées par une goutte.
func _make_screen_splat_texture(col: Color) -> ImageTexture:
	var img := Image.create(512, 512, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	col = Color(col, 1.0) # opaque à fond : l'écran doit être masqué
	var halo := Color(col, 0.65)
	for i in 30:
		var c := Vector2i(256 + randi_range(-105, 105), 195 + randi_range(-75, 75))
		_blot(img, c, randi_range(30, 72), halo)
	for i in 30:
		var c := Vector2i(256 + randi_range(-105, 105), 195 + randi_range(-75, 75))
		_blot(img, c, randi_range(26, 64), col)
	for i in 16:
		var a := randf() * TAU
		var c := Vector2i(256 + int(cos(a) * randf_range(125.0, 230.0)),
			195 + int(sin(a) * randf_range(85.0, 160.0)))
		_blot(img, c, randi_range(5, 17), col)
	var x := 150 + randi_range(0, 50)
	while x < 370:
		var len := randi_range(110, 290)
		var w0 := randi_range(8, 16)
		var y0 := 235 + randi_range(-25, 25)
		for yy in range(y0, y0 + len, maxi(w0 - 4, 3)):
			var r := maxi(w0 - int(float(yy - y0) / len * w0 * 0.55), 3)
			_blot(img, Vector2i(x + randi_range(-2, 2), yy), r, col)
		_blot(img, Vector2i(x, y0 + len), randi_range(9, 16), col)
		x += randi_range(48, 95)
	return ImageTexture.create_from_image(img)

func _blot(img: Image, c: Vector2i, r: int, color: Color) -> void:
	var sz := img.get_size()
	for x in range(c.x - r, c.x + r + 1):
		for y in range(c.y - r, c.y + r + 1):
			if (x - c.x) * (x - c.x) + (y - c.y) * (y - c.y) <= r * r \
					and x >= 0 and x < sz.x and y >= 0 and y < sz.y:
				img.set_pixel(x, y, color)

# Dégoulinures : fines traînées qui s'allongent depuis le bord bas du splat,
# puis une goutte se détache et dévale le visage. Enfants du splat : elles
# héritent de sa base corrigée (bone KayKit) — taille proportionnelle partout.
func _add_drips(splat: Node3D, col: Color, count: int) -> void:
	for i in count:
		var dx := randf_range(-0.05, 0.05)
		var drip := MeshInstance3D.new()
		var q := QuadMesh.new()
		q.size = Vector2(0.028, 0.1)
		var qm := StandardMaterial3D.new()
		qm.albedo_color = col
		qm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		q.material = qm
		drip.mesh = q
		drip.position = Vector3(dx, -0.1, 0.002)
		drip.scale.y = 0.05
		splat.add_child(drip)
		var t := create_tween()
		t.tween_interval(0.15 + i * 0.2)
		# La traînée grandit vers le bas : son bord haut reste collé au splat.
		t.tween_property(drip, "scale:y", 1.0, 0.6).set_ease(Tween.EASE_OUT)
		t.parallel().tween_property(drip, "position:y", -0.15, 0.6).set_ease(Tween.EASE_OUT)
		t.tween_callback(_drop_off.bind(splat, dx, col))

# La goutte détachée tombe avec une accélération façon gravité puis disparaît.
func _drop_off(splat: Node3D, dx: float, col: Color) -> void:
	if not is_instance_valid(splat):
		return
	var sm := SphereMesh.new()
	sm.radius = 0.014
	sm.height = 0.028
	var drop := _mesh(sm, col, Vector3(dx, -0.16, 0.004), 0.4)
	splat.add_child(drop)
	var t := create_tween()
	t.tween_property(drop, "position:y", -0.42, 0.45).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	# Dérive vers l'extérieur : la goutte décolle du visage (crânes ronds).
	t.parallel().tween_property(drop, "position:z", 0.03, 0.45)
	t.tween_callback(drop.queue_free)
