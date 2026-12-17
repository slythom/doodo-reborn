# menu.gd — écran d'accueil + salle d'attente.
# Connexion (pseudo+jeton), création/join par code, lobby joueurs, lancement.
extends Control

var _name_edit: LineEdit
var _code_edit: LineEdit
var _status: Label
var _home: VBoxContainer
var _acct_name: Label
var _acct_sub: Label
var _acct_av: TextureRect
var _acct_q: Control
var _pending_acc: Callable = Callable() # action compte différée jusqu'au welcome
var _home_card: PanelContainer
var _lobby: VBoxContainer
var _lobby_wrap: ScrollContainer
var _lobby_card: PanelContainer
var _room_lbl: Label
var _code_lbl: Label
var _players_box: VBoxContainer
var _launch_btn: Button
var _scene_opt: OptionButton
var _leave_btn: Button
var _bot_btn: Button
var _bots_box: HFlowContainer
var _chat_log: VBoxContainer
var _chat_scroll: ScrollContainer
var _chat_edit: LineEdit
var _opt_dice: OptionButton
var _opt_maxp: OptionButton
var _opt_timer: OptionButton
var _opt_sw := {} # clé d'option booléenne -> UI.ThemeSwitch
var _rule_sw := {} # id de règle perso -> UI.ThemeSwitch
var _cursor: UI.TriCursor  # marqueur « ▸ » suivant le focus (menu arcade)
var _cur_t: Tween

# Catalogue client des règles perso : [libellé, id, infobulle] (§1.5).
const RULES := [
	["Dé public", "de_public", "Un dé de chaque joueur est révélé à tous en début de manche"],
	["Double Paco", "double_paco", "Les pacos comptent double au décompte (requiert Paco joker)"],
	["Salsa", "salsa", "Enchérir et douter hors de son tour"],
	["Calzone", "calzone", "Calza réussi : vole un dé à l'adversaire de ton choix (requiert Calza)"],
	["Pacobye", "pacobye", "Tirage 100 % pacos avec 4 ou 5 dés : élimination immédiate"],
]
var _pending := ""
var _pending_code := ""
var _opts_applied_for := "" # code de salle où les réglages sauvés sont déjà posés (#34)
# Lobby public (§3.2) : deux onglets, liste rafraîchie par polling.
var _browse: VBoxContainer
var _browse_card: PanelContainer
var _browse_rows: VBoxContainer
var _browse_status: Label
var _browse_tabs := {}
var _browse_tab := "lobby" # "lobby" (en attente) | "playing" (en cours)
var _rooms: Array = []
static var _e2e_started := false

func _ready() -> void:
	UI.load_theme()
	UI.load_audio()
	UI.load_crt()
	UI.load_anim()
	_build_ui()
	Net.connection_opened.connect(func() -> void:
		var pseudo := _name_edit.text.strip_edges()
		if pseudo.length() < 2:
			pseudo = "Joueur"
		Net.hello(pseudo))
	Net.welcome.connect(func(_t: String) -> void:
		_refresh_acct()
		# Session liée à un compte : le pseudo du compte prime — le champ
		# reflète l'identité réelle (le serveur l'impose de toute façon).
		if not Net.account_info.is_empty():
			_name_edit.text = String(Net.account_info.get("pseudo", ""))
			Net.last_name = _name_edit.text
			# Récupère aussi friends_data pour le badge AMIS (#58) : le
			# serveur ne pousse la liste qu'après mutation ou demande.
			Net.friend_list()
		match _pending:
			"create": Net.create_room()
			"join": Net.join_room(_pending_code)
			"quick": Net.quick_match()
			"browse": Net.list_rooms()
		_pending = ""
		# Action compte différée (register/login avant toute connexion) —
		# le serveur exige hello d'abord, on attend donc le welcome.
		if _pending_acc.is_valid():
			var cb := _pending_acc
			_pending_acc = Callable()
			cb.call())
	Net.room_state.connect(_on_view)
	Net.account.connect(func(i: Dictionary) -> void:
		_refresh_acct()
		# Login/register : le pseudo du compte remplace le nom invité, et
		# on peuple friends_data pour le badge AMIS (#58) — le serveur ne
		# pousse la liste qu'après mutation ou demande explicite.
		if not i.is_empty():
			_name_edit.text = String(Net.account_info.get("pseudo", ""))
			Net.last_name = _name_edit.text
			Net.friend_list())
	Net.net_error.connect(func(c: String, m: String) -> void:
		_set_status("[%s] %s" % [c, m])
		UI.toast(self, m, "err") # visible aussi en salle/sous les modales
		# §2.1 : pseudo refusé — on pré-remplit le champ avec la suggestion.
		if (c == "name_taken" or c == "pseudo_taken") and "suggestion: " in m:
			_name_edit.text = m.split("suggestion: ")[1]
		if _browse.visible:
			_browse_status.text = m
			_browse_status.add_theme_color_override("font_color", UI.RED_DK)
		# Refus serveur (ex. set_options) : pas de room_state — on resync
		# les contrôles sur l'état canonique local pour rétracter le choix.
		if _lobby.visible:
			_on_view(Net.view))
	Net.connection_closed.connect(func() -> void: _set_status("connexion perdue — reconnexion…"))
	Net.notice_msg.connect(_on_notice)
	Net.friends.connect(func(_d: Dictionary) -> void: _update_amis_badges())
	Net.room_list.connect(_on_room_list)
	if _name_edit.text == "":
		_name_edit.text = Net.last_name
	# Cible de focus initiale (manette/clavier) — pas de clavier virtuel sur mobile.
	if OS.get_name() != "Android" and OS.get_name() != "iOS":
		_name_edit.call_deferred("grab_focus")
	# Retour au menu avec connexion active (depuis la partie) : resync serveur.
	if Net.is_open():
		Net.hello()
	elif not Net.view.is_empty():
		_on_view(Net.view)
	# Mode test e2e : --e2e crée une salle + bot et lance la partie automatiquement.
	# --e2e-browse : ouvre le lobby public et rejoint la première table listée.
	# Garde : le menu peut se recharger (retour lobby) — ne pas relancer.
	if OS.get_cmdline_user_args().has("--e2e-browse") and not _e2e_started:
		_e2e_started = true
		_e2e_browse()
	elif OS.get_cmdline_user_args().has("--e2e-lobby") and not _e2e_started:
		_e2e_started = true
		_e2e_lobby()
	elif OS.get_cmdline_user_args().has("--e2e") and not _e2e_started:
		_e2e_started = true
		_e2e()

# e2e-lobby : crée une salle + plusieurs bots SANS lancer — capture/test
# visuel du lobby (chips bots en ligne, tailles de labels options).
func _e2e_lobby() -> void:
	_name_edit.text = "e2e-tester"
	_connect("create")
	await get_tree().create_timer(1.5).timeout
	for i in 4:
		Net.add_bot()
		await get_tree().create_timer(0.3).timeout

func _e2e() -> void:
	_name_edit.text = "e2e-tester"
	_connect("create")
	await get_tree().create_timer(1.5).timeout
	var scene := "cimetiere"
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--e2e-scene="):
			scene = a.get_slice("=", 1)
	Net.set_scene(scene)
	# Exerce aussi le chemin options : timer 15 s posé en salle d'attente,
	# + mode dieu quand --e2e-god est passé (exerce la barre de tirage).
	var eo: Dictionary = Net.view.get("options", {}).duplicate(true)
	eo["timer_seconds"] = 15
	if OS.get_cmdline_user_args().has("--e2e-god"):
		eo["god_mode"] = true
	if OS.get_cmdline_user_args().has("--e2e-pub"):
		eo["public"] = true
	Net.set_options(eo)
	Net.add_bot()
	await get_tree().create_timer(1.0).timeout
	Net.launch()

# e2e : ouvre le lobby public puis rejoint la première table listée —
# exerce list_rooms + join (joueur ou spectateur selon le timing).
func _e2e_browse() -> void:
	_name_edit.text = "e2e-watcher"
	_open_browse()
	await get_tree().create_timer(2.5).timeout
	for r in _rooms:
		_pending_code = String(r.get("code", ""))
		_connect("join")
		return

func _build_ui() -> void:
	var bg := ColorRect.new()
	bg.color = UI.BG
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)
	add_child(UI.Dots.new())
	# Taches pastel douces — écho aux orbes de l'écran de révélation.
	for o in [
		[Vector2(430, -70), Color("#6FC6EA"), 0.15, 380.0],
		[Vector2(-170, 760), Color("#8ED36B"), 0.13, 420.0],
		[Vector2(370, 1100), Color("#FFB45F"), 0.11, 320.0],
	]:
		var orb := UI.orb(Color(o[1], o[2]), o[3])
		orb.position = o[0]
		add_child(orb)

	# Attract mode (#38) : dés qui flottent en fond, derrière la carte —
	# désactivé si l'option « réduire les animations » est ON (#44).
	var attract := Control.new()
	attract.set_anchors_preset(Control.PRESET_FULL_RECT)
	attract.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(attract)
	for i in (0 if UI.reduce_anim else 7):
		var d := UI.DieIcon.new(randi_range(1, 6), 46)
		d.modulate = Color(1, 1, 1, 0.4)
		d.pivot_offset = Vector2(23, 23)
		d.position = Vector2(randf_range(0, 640), randf_range(0, 1200))
		d.rotation_degrees = randf_range(0, 360)
		attract.add_child(d)
		var bob := d.create_tween().set_loops()
		bob.tween_property(d, "position:y", d.position.y - 30, randf_range(1.6, 3.0)) \
			.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
		bob.tween_property(d, "position:y", d.position.y + 30, randf_range(1.6, 3.0)) \
			.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
		var spin := d.create_tween().set_loops()
		spin.tween_property(d, "rotation_degrees", d.rotation_degrees + 360.0, randf_range(9.0, 16.0))

	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	_home = VBoxContainer.new()
	_home.custom_minimum_size.x = _card_w()
	_home.add_theme_constant_override("separation", 20)
	center.add_child(_home)

	# Logo : DOODO en pixel font, ombre dure (borne d'arcade), encadré de
	# deux dés pixel inclinés.
	var logo := HBoxContainer.new()
	logo.alignment = BoxContainer.ALIGNMENT_CENTER
	logo.add_theme_constant_override("separation", 20)
	_home.add_child(logo)
	var d1 := UI.DieIcon.new(3, 48)
	d1.rotation_degrees = -9
	logo.add_child(d1)
	var title := UI.pix_label("DOODO", 64, UI.BLUE)
	title.add_theme_color_override("font_shadow_color", UI.BLUE_DK)
	title.add_theme_constant_override("shadow_offset_x", 4)
	title.add_theme_constant_override("shadow_offset_y", 5)
	title.add_theme_constant_override("shadow_outline_size", 0)
	title.resized.connect(func() -> void: title.pivot_offset = title.size / 2.0)
	logo.add_child(title)
	var d2 := UI.DieIcon.new(5, 48)
	d2.rotation_degrees = 9
	logo.add_child(d2)
	# Le titre flotte doucement (wobble infini, écran d'accueil Wii).
	# Bindé à title : le tween meurt avec le nœud (rebuild du thème).
	# Coupé par l'option « réduire les animations » (#44).
	if not UI.reduce_anim:
		var wob := title.create_tween().set_loops()
		wob.tween_property(title, "scale", Vector2(1.04, 1.04), 1.4).set_trans(Tween.TRANS_SINE)
		wob.parallel().tween_property(title, "rotation_degrees", -1.2, 1.4).set_trans(Tween.TRANS_SINE)
		wob.tween_property(title, "scale", Vector2.ONE, 1.4).set_trans(Tween.TRANS_SINE)
		wob.parallel().tween_property(title, "rotation_degrees", 0.0, 1.4).set_trans(Tween.TRANS_SINE)
		# Flicker néon (#38) : micro-coupures d'alpha toutes les ~3 s.
		var fl := title.create_tween().set_loops()
		fl.tween_interval(2.7)
		fl.tween_property(title, "modulate:a", 0.45, 0.05)
		fl.tween_property(title, "modulate:a", 1.0, 0.08)
		fl.tween_property(title, "modulate:a", 0.7, 0.04)
		fl.tween_property(title, "modulate:a", 1.0, 0.07)

	var subc := CenterContainer.new()
	var tag := UI.pill("PERUDO EN LIGNE", Color("#D9F1FB"), UI.BLUE_DK, 13)
	tag.add_theme_font_override("font", UI.font_pix())
	subc.add_child(tag)
	_home.add_child(subc)

	# Carte centrale : formulaire dans un panneau blanc à ombre portée.
	_home_card = UI.panel()
	var csb := _home_card.get_theme_stylebox("panel") as StyleBoxFlat
	csb.content_margin_left = 30
	csb.content_margin_right = 30
	csb.content_margin_top = 28
	csb.content_margin_bottom = 28
	_home.add_child(_home_card)
	var cv := VBoxContainer.new()
	cv.add_theme_constant_override("separation", 14)
	_home_card.add_child(cv)

	# Plaque joueur en tête de carte : avatar + identité + accès au compte.
	# L'ancien lien texte « Compte » en bas d'écran passait inaperçu ; pour
	# un invité la plaque fait aussi office d'appel à créer un compte (#59).
	var plate := PanelContainer.new()
	var psb := UI.sb(UI.BG, UI.EDGE, 14, 1)
	psb.content_margin_top = 12
	psb.content_margin_bottom = 12
	plate.add_theme_stylebox_override("panel", psb)
	cv.add_child(plate)
	var prow := HBoxContainer.new()
	prow.add_theme_constant_override("separation", 14)
	plate.add_child(prow)
	var aspot := CenterContainer.new()
	aspot.custom_minimum_size = Vector2(48, 48)
	aspot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	prow.add_child(aspot)
	_acct_av = UI.avatar_rect(48)
	aspot.add_child(_acct_av)
	_acct_q = UI.CircleBadge.new("?", UI.DIM, 48)
	aspot.add_child(_acct_q)
	var ptxt := VBoxContainer.new()
	ptxt.add_theme_constant_override("separation", 2)
	ptxt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ptxt.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	prow.add_child(ptxt)
	_acct_name = UI.label("", 21, UI.INK, 800)
	ptxt.add_child(_acct_name)
	_acct_sub = UI.label("", 14, UI.DIM, 600)
	ptxt.add_child(_acct_sub)
	var chev := UI.label("›", 26, UI.DIM, 800)
	chev.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	prow.add_child(chev)
	for c in [aspot, _acct_av, _acct_q, ptxt, _acct_name, _acct_sub, chev]:
		c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	plate.gui_input.connect(func(ev: InputEvent) -> void:
		if UI.tap(ev):
			_account_modal())
	_refresh_acct()

	_name_edit = _line_edit("Ton pseudo", 16)
	_name_edit.alignment = HORIZONTAL_ALIGNMENT_CENTER
	cv.add_child(_name_edit)

	var create_btn := UI.button("CRÉER UNE TABLE", "primary", true)
	create_btn.pressed.connect(func() -> void: _connect("create"))
	cv.add_child(create_btn)

	var quick_btn := UI.button("PARTIE RAPIDE", "btn", true)
	quick_btn.pressed.connect(func() -> void: _connect("quick"))
	cv.add_child(quick_btn)

	var browse_btn := UI.button("VOIR LE LOBBY", "btn", true)
	browse_btn.pressed.connect(_open_browse)
	cv.add_child(browse_btn)

	# Séparateur « — ou — ».
	var seprow := HBoxContainer.new()
	seprow.alignment = BoxContainer.ALIGNMENT_CENTER
	seprow.add_theme_constant_override("separation", 12)
	cv.add_child(seprow)
	for i in 2:
		var ln := HSeparator.new()
		ln.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		ln.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		ln.add_theme_stylebox_override("separator", UI.sb(UI.EDGE_DK, UI.EDGE_DK, 1, 0))
		seprow.add_child(ln)
		if i == 0:
			seprow.add_child(UI.label("ou", 17, UI.DIM, 800))

	var join_row := HBoxContainer.new()
	join_row.add_theme_constant_override("separation", 12)
	cv.add_child(join_row)

	_code_edit = _line_edit("CODE", 6)
	_code_edit.custom_minimum_size.x = 200
	_code_edit.alignment = HORIZONTAL_ALIGNMENT_CENTER
	# Le code de salle en pixel font : lettres ASCII, rendu « écran de borne ».
	_code_edit.add_theme_font_override("font", UI.font_pix())
	_code_edit.add_theme_font_size_override("font_size", 24)
	join_row.add_child(_code_edit)

	var join_btn := UI.button("REJOINDRE", "btn", true)
	join_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	join_btn.pressed.connect(func() -> void:
		_pending_code = _code_edit.text.strip_edges().to_upper()
		_connect("join"))
	join_row.add_child(join_btn)

	# Accroche clignotante façon borne (« INSERT COIN » détourné).
	var insc := CenterContainer.new()
	var ins := UI.pix_label("- INSERT DÉ -", 16, UI.AMBER)
	insc.add_child(ins)
	_home.add_child(insc)
	UI.blink(ins)

	# « Comment jouer ? » (#49) : règles de base du Perudo, indépendantes
	# des options de table.
	var htc := CenterContainer.new()
	var ht := UI.label("Comment jouer ?", 17, UI.BLUE, 700)
	ht.mouse_filter = Control.MOUSE_FILTER_STOP
	htc.add_child(ht)
	_home.add_child(htc)
	ht.gui_input.connect(func(ev: InputEvent) -> void:
		if UI.tap(ev):
			_howto_modal())

	_status = UI.label("", 20, UI.RED_DK)
	_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_home.add_child(_status)

	# Version visible en bas de l'écran d'accueil : permet de distinguer
	# les builds beta installés à la main (sideload) d'un coup d'œil.
	var vc := CenterContainer.new()
	vc.add_child(UI.label("v" + ProjectSettings.get_setting("application/config/version", "?"), 15, UI.DIM))
	_home.add_child(vc)

	# Switch thème clair/sombre en bas de la carte.
	var theme_row := HBoxContainer.new()
	theme_row.add_theme_constant_override("separation", 10)
	cv.add_child(theme_row)
	var tl := UI.label("Mode sombre", 20, UI.INK, 700)
	tl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	theme_row.add_child(tl)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	theme_row.add_child(spacer)
	var sw := UI.ThemeSwitch.new(UI.dark)
	sw.toggled.connect(func(on: bool) -> void:
		UI.set_dark(on)
		_rebuild())
	theme_row.add_child(sw)

	# Effet CRT : scanlines + vignette rétro (#36), persisté comme le thème.
	var crt_row := HBoxContainer.new()
	crt_row.add_theme_constant_override("separation", 10)
	cv.add_child(crt_row)
	var cl := UI.label("Effet CRT", 20, UI.INK, 700)
	cl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	crt_row.add_child(cl)
	var crt_spacer := Control.new()
	crt_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	crt_row.add_child(crt_spacer)
	var crt_sw := UI.ThemeSwitch.new(UI.crt, false, true) # affiche ON/OFF, pas l'icône lune
	crt_sw.toggled.connect(func(on: bool) -> void:
		UI.set_crt(on)
		_rebuild())
	crt_row.add_child(crt_sw)

	# Réduire les animations (#44) : coupe pops/punchs/shakes — switch ON
	# = animations réduites, persiste comme le thème.
	var anim_row := HBoxContainer.new()
	anim_row.add_theme_constant_override("separation", 10)
	cv.add_child(anim_row)
	var arl := UI.label("Réduire les animations", 20, UI.INK, 700)
	arl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	anim_row.add_child(arl)
	var anim_spacer := Control.new()
	anim_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	anim_row.add_child(anim_spacer)
	var anim_sw := UI.ThemeSwitch.new(UI.reduce_anim, false, true)
	anim_sw.toggled.connect(func(on: bool) -> void:
		UI.set_anim(on)
		_rebuild())
	anim_row.add_child(anim_sw)

	# Audio : volume + mute des SFX, persistés (§4.3).
	var audio_row := HBoxContainer.new()
	audio_row.add_theme_constant_override("separation", 10)
	cv.add_child(audio_row)
	var al := UI.label("Son", 20, UI.INK, 700)
	al.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	audio_row.add_child(al)
	var audio_spacer := Control.new()
	audio_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	audio_row.add_child(audio_spacer)
	var vol_slider := HSlider.new()
	vol_slider.min_value = 0
	vol_slider.max_value = 100
	vol_slider.step = 5
	vol_slider.value = UI.sfx_volume * 100
	vol_slider.custom_minimum_size = Vector2(110, 40)
	vol_slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	audio_row.add_child(vol_slider)
	var audio_sw := UI.ThemeSwitch.new(not UI.sfx_muted, false, true)
	audio_row.add_child(audio_sw)
	var apply_audio := func() -> void:
		UI.set_audio(not audio_sw.on, vol_slider.value / 100.0)
	audio_sw.toggled.connect(func(_on: bool) -> void: apply_audio.call())
	vol_slider.drag_ended.connect(func(_changed: bool) -> void: apply_audio.call())

	# Serveur : URL du backend (beta — tunnel/prod). Vide = localhost.
	var srv_row := HBoxContainer.new()
	srv_row.add_theme_constant_override("separation", 10)
	cv.add_child(srv_row)
	var srv_lbl := UI.label("Serveur", 17, UI.DIM, 700)
	srv_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	srv_row.add_child(srv_lbl)
	var srv_edit := _line_edit(Net.DEFAULT_URL, 80)
	srv_edit.add_theme_font_size_override("font_size", 20)
	srv_edit.custom_minimum_size.y = 56
	srv_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	srv_edit.text = Net.server
	var apply_srv := func() -> void:
		Net.set_server(srv_edit.text)
		# Réaffiche la valeur canonique (ex. « hote.fr » saisi tel quel).
		srv_edit.text = Net.server
	srv_edit.text_submitted.connect(func(_t: String) -> void: apply_srv.call())
	srv_edit.focus_exited.connect(func() -> void: apply_srv.call())
	srv_row.add_child(srv_edit)

	UI.pop_in(_home_card)

	# --- Salle d'attente : carte blanche avec le code en grand ---
	# Ancrée en haut, PAS centrée : quand la liste des bots grandit, la carte
	# pousse vers le bas — « Ajouter un bot » reste fixe sous le doigt.
	# Scrollable (options #54 + bots + chat dépassaient le bas de l'écran).
	_lobby_wrap = ScrollContainer.new()
	_lobby_wrap.set_anchors_preset(Control.PRESET_FULL_RECT)
	_lobby_wrap.offset_top = 120
	_lobby_wrap.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	# FULL_RECT + MOUSE_FILTER_STOP : invisible = obligatoire, sinon il
	# intercepte toutes les touches de l'écran d'accueil en dessous.
	_lobby_wrap.visible = false
	add_child(_lobby_wrap)

	_lobby = VBoxContainer.new()
	_lobby.visible = false
	_lobby.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_lobby.add_theme_constant_override("separation", 18)
	_lobby_wrap.add_child(_lobby)

	_lobby_card = UI.panel()
	_lobby_card.custom_minimum_size.x = _card_w()
	_lobby_card.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	var lsb := _lobby_card.get_theme_stylebox("panel") as StyleBoxFlat
	lsb.content_margin_left = 30
	lsb.content_margin_right = 30
	lsb.content_margin_top = 28
	lsb.content_margin_bottom = 28
	_lobby.add_child(_lobby_card)
	var lv := VBoxContainer.new()
	lv.add_theme_constant_override("separation", 12)
	_lobby_card.add_child(lv)

	_room_lbl = UI.label("", 17, UI.DIM, 800)
	_room_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lv.add_child(_room_lbl)

	_code_lbl = UI.pix_label("", 34, UI.BLUE)
	_code_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lv.add_child(_code_lbl)

	var invite := UI.label("Partage ce code pour inviter des amis", 14, UI.DIM, 700)
	invite.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lv.add_child(invite)

	_players_box = VBoxContainer.new()
	_players_box.add_theme_constant_override("separation", 8)
	lv.add_child(_players_box)

	# Décor 3D de la table : choisi par le créateur en salle d'attente,
	# figé au lancement (specs §1.3/§4.1). Id stocké en metadata d'item.
	# Pas de libellé « Décor » : le curseur ▸ le masquait au focus (#65)
	# et les choix (Salon/Cimetière/Forêt) se comprennent seuls.
	_scene_opt = UI.option_button()
	lv.add_child(_scene_opt)
	var opt_popup := _scene_opt.get_popup()
	for s in [["salon", "Salon"], ["cimetiere", "Cimetière — squelettes"], ["foret", "Forêt — aventuriers"]]:
		_scene_opt.add_item(s[1])
		var i := _scene_opt.item_count - 1
		_scene_opt.set_item_metadata(i, s[0])
		# Pastille radio : la sélection reste repérable à la réouverture,
		# pas seulement par la couleur du bouton.
		opt_popup.set_item_as_radio_checkable(i, true)
		opt_popup.set_item_icon_modulate(i, UI.INK)
	_scene_opt.item_selected.connect(func(i: int) -> void:
		Net.set_scene(String(_scene_opt.get_item_metadata(i))))

	# Options de la table (§1.3/§4.1) : modifiables par l'hôte jusqu'au
	# lancement, lecture seule pour les invités. Chaque changement renvoie
	# l'intégralité des options — le serveur diffuse l'état canonique.
	var opts_hdr := UI.pix_label("OPTIONS", 10, UI.DIM)
	opts_hdr.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lv.add_child(opts_hdr)
	_opt_dice = _opt_row(lv, "Dés de départ", [["3", 3], ["4", 4], ["5", 5]])
	_opt_dice.item_selected.connect(func(i: int) -> void:
		_patch_opt("dice_per_player", int(_opt_dice.get_item_metadata(i))))
	_opt_maxp = _opt_row(lv, "Joueurs max", [["2", 2], ["3", 3], ["4", 4], ["5", 5], ["6", 6]])
	_opt_maxp.item_selected.connect(func(i: int) -> void:
		_patch_opt("max_players", int(_opt_maxp.get_item_metadata(i))))
	_opt_timer = _opt_row(lv, "Timer", [["15 s", 15], ["30 s", 30], ["60 s", 60], ["Aucun", 0]])
	_opt_timer.item_selected.connect(func(i: int) -> void:
		_patch_opt("timer_seconds", int(_opt_timer.get_item_metadata(i))))
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 16)
	lv.add_child(grid)
	for t in [["Paco joker", "paco_joker"], ["Calza", "calza_enabled"],
			["Palifico", "palifico_enabled"], ["Bot si déco", "bot_replacement"],
			["Spectateurs", "spectators"], ["Mode dieu", "god_mode"],
			["Publique", "public"]]:
		var key: String = t[1]
		var tgl := _toggle_cell(grid, t[0])
		tgl.toggled.connect(func(on: bool) -> void: _patch_opt(key, on))
		_opt_sw[key] = tgl

	# Règles perso (§1.5, v0.8) : ids dans options.game.rules. Les
	# dépendances (Double Paco → Paco joker, Calzone → Calza) sont gérées
	# par _patch_opt/_patch_rule en un seul set_options atomique.
	var rules_hdr := UI.pix_label("REGLES PERSO", 10, UI.DIM)
	rules_hdr.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lv.add_child(rules_hdr)
	var rgrid := GridContainer.new()
	rgrid.columns = 2
	rgrid.add_theme_constant_override("h_separation", 16)
	lv.add_child(rgrid)
	for t in RULES:
		var id: String = t[1]
		var tgl := _toggle_cell(rgrid, t[0], t[2])
		tgl.tooltip_text = t[2]
		tgl.toggled.connect(func(on: bool) -> void: _patch_rule(id, on))
		_rule_sw[id] = tgl

	_bot_btn = UI.button("+ BOT", "btn", true)
	_bot_btn.pressed.connect(func() -> void: Net.add_bot())
	lv.add_child(_bot_btn)

	# Liste des bots ajoutés : sous le bouton qui les crée (ticket #4),
	# en ligne avec retour à la ligne (issue #53) — h_separation large
	# pour garder la croix de chaque bot facile à taper.
	_bots_box = HFlowContainer.new()
	_bots_box.alignment = FlowContainer.ALIGNMENT_CENTER
	_bots_box.add_theme_constant_override("h_separation", 18)
	_bots_box.add_theme_constant_override("v_separation", 10)
	lv.add_child(_bots_box)

	# Chat de salle d'attente : texte libre tant que la partie n'est pas
	# lancée (§4.3) — en jeu, seuls les messages prédéfinis passent.
	var chat_hdr := UI.pix_label("CHAT", 10, UI.DIM)
	chat_hdr.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lv.add_child(chat_hdr)
	_chat_scroll = ScrollContainer.new()
	_chat_scroll.custom_minimum_size.y = 130
	_chat_scroll.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	lv.add_child(_chat_scroll)
	_chat_log = VBoxContainer.new()
	_chat_log.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_chat_log.add_theme_constant_override("separation", 4)
	_chat_scroll.add_child(_chat_log)
	var chat_row := HBoxContainer.new()
	chat_row.add_theme_constant_override("separation", 8)
	lv.add_child(chat_row)
	_chat_edit = _line_edit("Message…", 200)
	_chat_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chat_row.add_child(_chat_edit)
	var chat_send := UI.button("OK", "btn", true)
	chat_row.add_child(chat_send)
	var send_chat := func() -> void:
		var t := _chat_edit.text.strip_edges()
		if t != "":
			Net.chat(t)
			_chat_edit.clear()
	chat_send.pressed.connect(send_chat)
	_chat_edit.text_submitted.connect(func(_t: String) -> void: send_chat.call())

	_launch_btn = UI.button("LANCER LA PARTIE", "primary", true)
	_launch_btn.pressed.connect(func() -> void: Net.launch())
	lv.add_child(_launch_btn)

	var inv_btn := UI.button("INVITER", "btn", true)
	inv_btn.pressed.connect(_invite_modal)
	lv.add_child(inv_btn)

	var fr_btn := UI.button("AMIS", "btn", true)
	fr_btn.pressed.connect(_friends_modal)
	lv.add_child(fr_btn)
	_amis_badge(fr_btn)

	_leave_btn = UI.button("QUITTER", "dudo", true)
	_leave_btn.custom_minimum_size.y = 44
	_leave_btn.add_theme_font_size_override("font_size", 18)
	_leave_btn.pressed.connect(_confirm_leave_lobby)
	lv.add_child(_leave_btn)

	# Marge basse de scroll : QUITTER ne colle pas au bord de l'écran.
	var lobby_pad := Control.new()
	lobby_pad.custom_minimum_size.y = 24
	lobby_pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_lobby.add_child(lobby_pad)

	# --- Lobby public (§3.2) : deux onglets + liste des tables publiques ---
	var browse_wrap := HBoxContainer.new()
	browse_wrap.set_anchors_preset(Control.PRESET_TOP_WIDE)
	browse_wrap.alignment = BoxContainer.ALIGNMENT_CENTER
	browse_wrap.offset_top = 120
	add_child(browse_wrap)

	_browse = VBoxContainer.new()
	_browse.visible = false
	_browse.custom_minimum_size.x = _card_w()
	_browse.add_theme_constant_override("separation", 14)
	browse_wrap.add_child(_browse)

	_browse_card = UI.panel()
	var bsb := _browse_card.get_theme_stylebox("panel") as StyleBoxFlat
	bsb.content_margin_left = 26
	bsb.content_margin_right = 26
	bsb.content_margin_top = 24
	bsb.content_margin_bottom = 24
	_browse.add_child(_browse_card)
	var bv := VBoxContainer.new()
	bv.add_theme_constant_override("separation", 12)
	_browse_card.add_child(bv)

	var btitle := UI.pix_label("TABLES PUBLIQUES", 16, UI.BLUE)
	btitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	bv.add_child(btitle)

	# Onglets « En attente » / « En cours » (§3.2).
	var tabs := HBoxContainer.new()
	tabs.alignment = BoxContainer.ALIGNMENT_CENTER
	tabs.add_theme_constant_override("separation", 8)
	bv.add_child(tabs)
	for t in [["lobby", "En attente"], ["playing", "En cours"]]:
		var tb := UI.button(t[1].to_upper(), "btn", true)
		tb.custom_minimum_size = Vector2(0, 46)
		tb.toggle_mode = true
		var tid: String = t[0]
		tb.pressed.connect(func() -> void: _browse_select(tid))
		_browse_tabs[tid] = tb
		tabs.add_child(tb)

	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(0, 380)
	bv.add_child(scroll)
	_browse_rows = VBoxContainer.new()
	_browse_rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_browse_rows.add_theme_constant_override("separation", 8)
	scroll.add_child(_browse_rows)

	_browse_status = UI.label("", 16, UI.DIM)
	_browse_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	bv.add_child(_browse_status)

	var back_btn := UI.button("RETOUR", "btn", true)
	back_btn.pressed.connect(func() -> void:
		_browse.visible = false
		_home.visible = true)
	bv.add_child(back_btn)

	# --- Finitions borne d'arcade : curseur de sélection + scanlines ---
	_cursor = UI.TriCursor.new()
	_cursor.visible = false
	add_child(_cursor)
	if not get_viewport().gui_focus_changed.is_connected(_move_cursor):
		get_viewport().gui_focus_changed.connect(_move_cursor)
	UI.apply_crt(self) # balayage CRT + vignette — au-dessus, désactivable (#36)

# Ligne « libellé + liste déroulante » des options de table — valeurs en
# metadata d'item, comme le sélecteur de décor.
func _opt_row(parent: Control, label_text: String, items: Array) -> OptionButton:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	parent.add_child(row)
	var l := UI.label(label_text, 21, UI.INK, 700)
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(l)
	var o := UI.option_button()
	o.custom_minimum_size.x = 160
	var pop := o.get_popup()
	for it in items:
		o.add_item(it[0])
		var i := o.item_count - 1
		o.set_item_metadata(i, it[1])
		pop.set_item_as_radio_checkable(i, true)
		pop.set_item_icon_modulate(i, UI.INK)
	row.add_child(o)
	return o

# Cellule « libellé [+ badge i] + interrupteur » des options booléennes.
# info non vide → badge « i » ouvrant la modale de description (issue #7).
func _toggle_cell(parent: Control, label_text: String, info := "") -> UI.ThemeSwitch:
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 10)
	parent.add_child(row)
	var l := UI.label(label_text, 21, UI.INK, 700)
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(l)
	if info != "":
		var ib := UI.info_btn()
		ib.custom_minimum_size.y = 36
		ib.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		var title := label_text
		var desc := info
		ib.pressed.connect(func() -> void: _info_modal(title, desc))
		row.add_child(ib)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(spacer)
	var sw := UI.ThemeSwitch.new(false, false)
	row.add_child(sw)
	return sw

# Modale de description d'une règle (issue #7) : scrim assombri + panneau
# arcade centré, titre pixel + texte — tap sur le fond ou OK pour fermer.
func _info_modal(title: String, desc: String) -> void:
	var m := UI.open_modal(self, 420)
	var t := UI.pix_label(title.to_upper(), 13, UI.BLUE)
	m.add_child(t)
	var d := UI.label(desc, 19, UI.INK, 600)
	d.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	m.add_child(d)
	var ok := UI.button("OK", "primary", true)
	ok.pressed.connect(m.close)
	m.add_child(ok)

# Modale de confirmation Oui/Non (quitter la salle #65, déconnexion
# #66) — même gabarit que le scrim d'abandon de partie (main.gd #28) :
# fond = annuler.
func _confirm(title: String, msg: String, on_yes: Callable) -> void:
	var m := UI.open_modal(self, 420)
	var t := UI.pix_label(title, 14, UI.RED_DK)
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	m.add_child(t)
	var d := UI.label(msg, 19, UI.INK, 600)
	d.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	m.add_child(d)
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 12)
	m.add_child(row)
	var no := UI.button("NON", "btn", true)
	no.pressed.connect(m.close)
	row.add_child(no)
	var yes := UI.button("OUI", "dudo", true)
	yes.pressed.connect(func() -> void:
		m.close()
		on_yes.call())
	row.add_child(yes)

func _confirm_leave_lobby() -> void:
	_confirm("QUITTER ?", "Quitter la salle ?", _leave_lobby)

# Suppression définitive du compte (exigence Play Store : suppression
# accessible dans l'app + via /delete-account sur le web). Le mot de
# passe est exigé : un jeton volé ne suffit pas à détruire le compte.
func _delete_account_modal() -> void:
	var m := UI.open_modal(self, 420)
	var t := UI.pix_label("SUPPRIMER ?", 14, UI.RED_DK)
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	m.add_child(t)
	var d := UI.label("Compte, stats, amis et historique seront effacés. Définitif.", 16, UI.INK, 600)
	d.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	d.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	m.add_child(d)
	var pw := _line_edit("Mot de passe", 60)
	pw.secret = true
	m.add_child(pw)
	var status := UI.label("", 15, UI.RED_DK)
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 12)
	m.add_child(row)
	var no := UI.button("NON", "btn", true)
	no.pressed.connect(m.close)
	row.add_child(no)
	var yes := UI.button("SUPPRIMER", "dudo", true)
	yes.pressed.connect(func() -> void:
		_acc_send(func() -> void: Net.acc_delete_account(pw.text), status))
	row.add_child(yes)
	m.add_child(status)
	# bad_credentials → status ; compte vide poussé au succès → fermeture.
	var err_cb := func(_c: String, msg: String) -> void: status.text = msg
	var acc_cb := func(_i: Dictionary) -> void: m.close()
	Net.net_error.connect(err_cb)
	Net.account.connect(acc_cb)
	m.tree_exited.connect(func() -> void:
		Net.net_error.disconnect(err_cb)
		Net.account.disconnect(acc_cb))

func _leave_lobby() -> void:
	Net.leave()
	_lobby.visible = false
	_lobby_wrap.visible = false
	_home.visible = true

# Règles de base du Perudo pour l'accueil (#49) — statiques : pas de
# prise en compte des options de table ici (voir « ? » en jeu pour ça).
func _howto_modal() -> void:
	_info_modal("Comment jouer ?", "• Chacun lance 5 dés cachés sous son gobelet.\n" \
		+ "• À ton tour, enchéris : « 7 × 4 » = au moins 7 dés de face 4 sous tous les gobelets. Chaque enchère doit monter.\n" \
		+ "• Ou doute : « Dudo » = tu mens. Tous les dés sont révélés — enchère exagérée, l'enchérisseur perd un dé ; exacte ou plus, c'est toi.\n" \
		+ "• « Calza » = c'est exact : enchère juste, tu regagnes un dé ; ratée, tu en perds un.\n" \
		+ "• Le paco (face 1) est joker : il compte pour n'importe quelle face.\n" \
		+ "• À 0 dé tu es éliminé. Le dernier avec des dés gagne la table.")

# Plaque joueur (tête de carte accueil) : invité → appel à créer un
# compte ; connecté → avatar + pseudo du compte. Rafraîchie sur
# welcome/account/logout.
func _refresh_acct() -> void:
	if not is_instance_valid(_acct_name):
		return
	if Net.account_info.is_empty():
		_acct_name.text = "Compte"
		_acct_sub.text = "Réserve ton pseudo et garde tes stats"
		_acct_sub.add_theme_color_override("font_color", UI.ORANGE_DK)
		_acct_av.visible = false
		_acct_q.visible = true
	else:
		_acct_name.text = str(Net.account_info.get("pseudo", "?"))
		_acct_sub.text = str(Net.account_info.get("email", ""))
		_acct_sub.add_theme_color_override("font_color", UI.DIM)
		_acct_q.visible = false
		if Net.account_info.get("avatar", false):
			_fetch_avatar(_acct_av, String(Net.account_info.get("avatar_key", "")))

# Tuile de stat (modale compte) : gros chiffre + légende discrète sur
# fond carte. Retourne le Label de valeur à remplir.
func _stat_tile(parent: Control, caption: String) -> Label:
	var t := PanelContainer.new()
	var tsb := UI.sb(UI.BG, UI.EDGE, 12, 1)
	tsb.content_margin_top = 10
	tsb.content_margin_bottom = 8
	t.add_theme_stylebox_override("panel", tsb)
	t.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(t)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 0)
	t.add_child(v)
	var val := UI.label("—", 26, UI.INK, 800)
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(val)
	var cap := UI.label(caption, 13, Color("#D4A017"), 900)
	cap.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(cap)
	return val

# Modale Compte (v1, §2.2) : invité → inscription (= conversion, les
# stats du jeton suivent) ou login ; connecté → récap + déconnexion.
func _account_modal() -> void:
	var m := UI.open_modal(self, 560)
	m.add_child(UI.pix_label("COMPTE", 13, UI.BLUE))
	var status := UI.label("", 16, UI.RED_DK)
	if not Net.account_info.is_empty():
		# En-tête : avatar + identité + badge de niveau (pill colorée).
		var head := HBoxContainer.new()
		head.alignment = BoxContainer.ALIGNMENT_CENTER
		head.add_theme_constant_override("separation", 16)
		m.add_child(head)
		var av := UI.avatar_rect(88)
		head.add_child(av)
		var hid := VBoxContainer.new()
		hid.add_theme_constant_override("separation", 4)
		hid.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		head.add_child(hid)
		hid.add_child(UI.label(str(Net.account_info.get("pseudo", "?")), 26, UI.INK, 800))
		hid.add_child(UI.label(str(Net.account_info.get("email", "")), 14, UI.DIM, 600))
		var badge := UI.pill("…", UI.DIM, Color.WHITE, 14, 900)
		badge.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		hid.add_child(badge)
		# Tuiles : gros chiffre + légende, remplies à l'arrivée du profil.
		var grid := HBoxContainer.new()
		grid.add_theme_constant_override("separation", 10)
		m.add_child(grid)
		var t_elo := _stat_tile(grid, "ELO")
		var t_games := _stat_tile(grid, "PARTIES")
		var t_calza := _stat_tile(grid, "CALZAS")
		var t_dice := _stat_tile(grid, "DÉS PERDUS")
		# Podiums : barre empilée #1 or / #2 argent / #3 bronze / reste.
		var pod := VBoxContainer.new()
		pod.add_theme_constant_override("separation", 6)
		m.add_child(pod)
		pod.add_child(UI.pix_label("PODIUMS", 10, UI.DIM))
		var bar := UI.PodiumBar.new(18)
		pod.add_child(bar)
		var legend := HBoxContainer.new()
		legend.alignment = BoxContainer.ALIGNMENT_CENTER
		legend.add_theme_constant_override("separation", 14)
		pod.add_child(legend)
		var pod_cols := [Color("#D4A017"), Color("#9BA7B4"), Color("#B47B45"), UI.BG]
		var pod_names := ["1er", "2e", "3e", "reste"]
		var leg: Array = []
		for i in 4:
			# « reste » = fond des tuiles dans la barre ; sa légende reste
			# en DIM sinon elle serait invisible (fond sur fond).
			var lc: Color = pod_cols[i] if i < 3 else UI.DIM
			var ll := UI.label("%s —" % pod_names[i], 14, lc, 900)
			leg.append(ll)
			legend.add_child(ll)
		var prof_cb := func(info: Dictionary) -> void:
			var s: Dictionary = info.get("stats", {})
			var g: int = s.get("games", 0)
			var w: int = s.get("wins", 0)
			var b := _wr_badge(g, w)
			badge.text = b.label
			badge.add_theme_stylebox_override("normal",
				UI.sb(b.color, b.color.darkened(0.25), 8, 2))
			t_elo.text = str(s.get("elo", 1000))
			t_games.text = str(g)
			t_calza.text = str(s.get("calzas", 0))
			t_dice.text = str(s.get("dice_lost", 0))
			var places: Array = s.get("places", [])
			var pl := func(i: int) -> float:
				return float(int(places[i]) if i < places.size() else 0) / maxi(g, 1)
			var reste := 0
			for i in range(3, places.size()):
				reste += int(places[i])
			var shares := [pl.call(0), pl.call(1), pl.call(2), reste / float(maxi(g, 1))]
			bar.set_shares(shares, pod_cols)
			for i in 4:
				leg[i].text = "%s %.0f%%" % [pod_names[i], 100.0 * shares[i]]
			var acct: Dictionary = info.get("account", {})
			if acct.get("avatar", false):
				Net.account_info["avatar"] = true
				Net.account_info["id"] = int(acct.get("id", 0))
				Net.account_info["avatar_key"] = String(acct.get("avatar_key", ""))
				_fetch_avatar(av, String(acct.get("avatar_key", "")))
		Net.profile.connect(prof_cb)
		m.tree_exited.connect(func() -> void: Net.profile.disconnect(prof_cb))
		_acc_send(func() -> void: Net.acc_profile(), status)
		if Net.account_info.get("avatar", false):
			_fetch_avatar(av, String(Net.account_info.get("avatar_key", "")))
		var fr_btn := UI.button("AMIS", "btn", true)
		fr_btn.pressed.connect(_friends_modal)
		m.add_child(fr_btn)
		_amis_badge(fr_btn)
		var av_btn := UI.button("CHANGER D'AVATAR", "btn", true)
		av_btn.pressed.connect(func() -> void:
			_pick_avatar(status, func() -> void:
				Net.account_info["avatar"] = true
				_fetch_avatar(av, String(Net.account_info.get("avatar_key", "")))))
		m.add_child(av_btn)
		var out := UI.button("SE DÉCONNECTER", "dudo", true)
		out.pressed.connect(func() -> void:
			_confirm("SE DÉCONNECTER ?", "Se déconnecter ?", func() -> void:
				# _acc_send avant m.close() : status vit dans l'arbre de m
				# (libéré au close) — la requête part d'abord.
				_acc_send(func() -> void: Net.acc_logout(), status)
				m.close()))
		m.add_child(out)
		var del := UI.button("SUPPRIMER LE COMPTE", "btn", true)
		del.pressed.connect(_delete_account_modal)
		m.add_child(del)
	else:
		var d := UI.label("Un compte réserve ton pseudo et garde tes stats. " \
			+ "T'inscrire rattache tes parties d'invité au compte.", 17, UI.DIM, 600)
		d.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		m.add_child(d)
		var pe := _line_edit("Pseudo (ou email pour se connecter)", 60)
		pe.text = _name_edit.text
		var ee := _line_edit("Email (inscription)", 60)
		var pw := _line_edit("Mot de passe (8 min)", 60)
		pw.secret = true
		m.add_child(pe)
		m.add_child(ee)
		m.add_child(pw)
		var reg := UI.button("S'INSCRIRE", "primary", true)
		reg.pressed.connect(func() -> void:
			_acc_send(func() -> void:
				Net.acc_register(pe.text.strip_edges(), ee.text.strip_edges(), pw.text), status))
		m.add_child(reg)
		var log := UI.button("SE CONNECTER", "btn", true)
		log.pressed.connect(func() -> void:
			_acc_send(func() -> void:
				Net.acc_login(pe.text.strip_edges(), pw.text), status))
		m.add_child(log)
	m.add_child(status)
	# Erreurs propres à la modale (bad_credentials, pseudo_taken…) +
	# fermeture auto au succès (account reçu).
	var err_cb := func(_c: String, msg: String) -> void: status.text = msg
	var acc_cb := func(_i: Dictionary) -> void: m.close()
	Net.net_error.connect(err_cb)
	Net.account.connect(acc_cb)
	m.tree_exited.connect(func() -> void:
		Net.net_error.disconnect(err_cb)
		Net.account.disconnect(acc_cb))

# Modale d'invitation : lien /join/CODE servi par le serveur, copié ou
# partagé via la feuille de partage Android (ACTION_SEND). Niveau 2 =
# Android App Links (ouverture directe dans l'app) — voir ROADMAP.
func _invite_modal() -> void:
	var m := UI.open_modal(self, 480)
	m.add_child(UI.pix_label("INVITER DES JOUEURS", 13, UI.BLUE))
	var link := "%s/join/%s" % [Net.http_base(), _code_lbl.text]
	var msg := "Rejoins ma partie Doodo ! Salle %s → %s" % [_code_lbl.text, link]
	var l := UI.label(link, 18, UI.BLUE, 620)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	m.add_child(l)
	var status := UI.label("", 16, UI.DIM)
	var share := UI.button("PARTAGER (WhatsApp, SMS…)", "primary", true)
	share.pressed.connect(func() -> void: _share_text(msg, status))
	m.add_child(share)
	var copy := UI.button("COPIER LE LIEN", "btn", true)
	copy.pressed.connect(func() -> void:
		DisplayServer.clipboard_set(link)
		status.text = "lien copié")
	m.add_child(copy)
	m.add_child(status)

# Modale Amis (§2.3) : recherche par pseudo + demandes (entrantes,
# sortantes) + liste des amis avec présence/stats — et bouton INVITER
# par ami en ligne quand on est soi-même en salle (§3.1).
func _friends_modal() -> void:
	var m := UI.open_modal(self, 560)
	m.add_child(UI.pix_label("AMIS", 13, UI.BLUE))
	var status := UI.label("", 15, UI.DIM)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	m.add_child(box)
	var search_row := HBoxContainer.new()
	search_row.add_theme_constant_override("separation", 8)
	search_row.alignment = BoxContainer.ALIGNMENT_CENTER
	var se := _line_edit("Pseudo à ajouter…", 20)
	se.custom_minimum_size.x = 280
	search_row.add_child(se)
	var add := UI.button("AJOUTER", "btn", true)
	add.pressed.connect(func() -> void:
		var p := se.text.strip_edges()
		if p != "":
			se.clear()
			Net.friend_add(p)
			UI.toast(self, "Demande envoyée à « %s »" % p))
	search_row.add_child(add)
	m.add_child(search_row)
	m.add_child(status)
	var rebuild := func(data: Dictionary) -> void:
		for c in box.get_children():
			c.queue_free()
		var in_room := _lobby.visible
		for r in UI.arr(data.get("requests_in")):
			var rid := int(r.get("id", 0))
			var row := _friend_row()
			row.add_child(UI.label(String(r.get("pseudo", "?")) + " veut être ton ami", 17, UI.BLUE))
			var ok := UI.button("ACCEPTER", "primary", true)
			ok.pressed.connect(func() -> void:
				Net.friend_accept(rid)
				UI.toast(self, "Ami ajouté !"))
			row.add_child(ok)
			var no := _x_btn(func() -> void:
				Net.friend_remove(rid)
				UI.toast(self, "Demande refusée", "err"))
			row.add_child(no)
			box.add_child(row)
		for f in UI.arr(data.get("friends")):
			var fid := int(f.get("id", 0))
			var pres := String(f.get("presence", "offline"))
			var row := _friend_row()
			if f.get("avatar", false):
				var av := UI.avatar_rect(34)
				row.add_child(av)
				Net.load_avatar(String(f.get("avatar_key", "")), av)
			var name_l := UI.label(String(f.get("pseudo", "?")), 19,
				UI.GREEN if pres != "offline" else UI.DIM)
			row.add_child(name_l)
			var b := _wr_badge(int(f.get("games", 0)), int(f.get("wins", 0)))
			var det := UI.label("%s · %s · ELO %d" % [
				b.label, _presence_text(f), int(f.get("elo", 1000))], 14, b.color)
			det.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
			row.add_child(det)
			if in_room and pres != "offline":
				var inv := UI.button("INVITER", "btn", true)
				inv.pressed.connect(func() -> void:
					Net.friend_invite(fid)
					UI.toast(self, "Invitation envoyée"))
				row.add_child(inv)
			row.add_child(_x_btn(func() -> void:
				Net.friend_remove(fid)
				UI.toast(self, "Ami supprimé", "err")))
			box.add_child(row)
		for r in UI.arr(data.get("requests_out")):
			var rid := int(r.get("id", 0))
			var row := _friend_row()
			row.add_child(UI.label(String(r.get("pseudo", "?")) + " — demande envoyée", 15, UI.DIM))
			row.add_child(_x_btn(func() -> void:
				Net.friend_remove(rid)
				UI.toast(self, "Demande annulée", "info")))
			box.add_child(row)
		if box.get_child_count() == 0:
			box.add_child(UI.label("Pas encore d'amis — ajoute par pseudo !", 16, UI.DIM))
	var cb := func(data: Dictionary) -> void: rebuild.call(data)
	Net.friends.connect(cb)
	m.tree_exited.connect(func() -> void: Net.friends.disconnect(cb))
	_acc_send(func() -> void: Net.friend_list(), status)

# Badge de notification (#58) : pastille rouge comptant les demandes
# d'ami entrantes, posée en haut à droite des boutons AMIS (salle
# d'attente + modale compte). Alimentée par le push `friends`.
var _amis_badges: Array[Label] = []

func _amis_badge(btn: Button) -> void:
	var b := UI.pill("0", UI.RED_DK, Color.WHITE, 13)
	b.custom_minimum_size = Vector2(22, 22)
	b.mouse_filter = Control.MOUSE_FILTER_IGNORE
	b.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	b.offset_left = -26
	b.offset_right = -4
	b.offset_top = -10
	b.offset_bottom = 12
	b.visible = false
	btn.add_child(b)
	_amis_badges.append(b)
	_update_amis_badges()

func _update_amis_badges() -> void:
	var n := UI.arr(Net.friends_data.get("requests_in")).size()
	for i in range(_amis_badges.size() - 1, -1, -1):
		var b := _amis_badges[i]
		if not is_instance_valid(b):
			_amis_badges.remove_at(i)
			continue
		b.visible = n > 0
		b.text = str(n)

func _friend_row() -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	return row

func _x_btn(on_press: Callable) -> Button:
	var x := UI.button("✕", "dudo")
	x.custom_minimum_size = Vector2(40, 40)
	x.add_theme_font_size_override("font_size", 16)
	x.pressed.connect(on_press)
	return x

func _presence_text(f: Dictionary) -> String:
	match String(f.get("presence", "offline")):
		"online":
			return "en ligne"
		"lobby":
			return "en salle %s" % f.get("room", "")
		"playing":
			return "en partie %s" % f.get("room", "")
	return "hors ligne"

# Popup « X veut être ton ami » — la demande en attente reste visible
# dans AMIS si la popup est ignorée.
func _friend_request_popup(from: String, fid: int) -> void:
	var m := UI.open_modal(self, 480)
	m.add_child(UI.pix_label("DEMANDE D'AMI", 13, UI.BLUE))
	var d := UI.label("%s veut être ton ami !" % from, 20, UI.INK, 600)
	d.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	d.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	m.add_child(d)
	var ok := UI.button("ACCEPTER", "primary", true)
	ok.pressed.connect(func() -> void:
		m.close()
		Net.friend_accept(fid)
		UI.toast(self, "Ami ajouté !"))
	m.add_child(ok)
	var no := UI.button("REFUSER", "btn", true)
	no.pressed.connect(func() -> void:
		m.close()
		Net.friend_remove(fid)
		UI.toast(self, "Demande refusée", "err"))
	m.add_child(no)

# Popup « X t'invite à sa table » — REJOINDRE passe par le flux normal
# (_pending_code + _connect("join")) comme le bouton de l'accueil.
func _invite_popup(from: String, code: String) -> void:
	var m := UI.open_modal(self, 480)
	m.add_child(UI.pix_label("INVITATION !", 13, UI.ORANGE))
	var d := UI.label("%s t'invite à sa table %s !" % [from, code], 20, UI.INK, 600)
	d.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	d.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	m.add_child(d)
	var join := UI.button("REJOINDRE", "primary", true)
	join.pressed.connect(func() -> void:
		m.close()
		_pending_code = code
		_connect("join"))
	m.add_child(join)
	var no := UI.button("IGNORER", "btn", true)
	no.pressed.connect(m.close)
	m.add_child(no)

# Tap sur la chip d'un joueur humain en salle → proposition d'ajout ami.
func _ask_friend_add(pseudo: String) -> void:
	var m := UI.open_modal(self, 420)
	m.add_child(UI.pix_label("AMI", 13, UI.BLUE))
	m.add_child(UI.label("Ajouter « %s » en ami ?" % pseudo, 20, UI.INK))
	var ok := UI.button("ENVOYER LA DEMANDE", "primary", true)
	ok.pressed.connect(func() -> void:
		m.close()
		Net.friend_add(pseudo)
		UI.toast(self, "Demande envoyée à « %s »" % pseudo))
	m.add_child(ok)
	var no := UI.button("ANNULER", "btn", true)
	no.pressed.connect(m.close)
	m.add_child(no)

# Feuille de partage Android via JavaClassWrapper — aucun plugin requis.
# Repli presse-papiers hors Android ou si l'intent échoue.
func _share_text(text: String, status: Label) -> void:
	if OS.get_name() == "Android":
		var rt = Engine.get_singleton("AndroidRuntime")
		var activity = rt.getActivity() if rt else null
		var Intent = JavaClassWrapper.wrap("android.content.Intent")
		var send = Intent.Intent() if Intent else null # constructeur = méthode du nom de la classe
		if activity != null and send != null:
			send.setAction(Intent.ACTION_SEND)
			send.setType("text/plain")
			send.putExtra(Intent.EXTRA_TEXT, text)
			var chooser = Intent.createChooser(send, "Inviter des joueurs")
			var run = rt.createRunnableFromGodotCallable(func():
				activity.startActivity(chooser))
			activity.runOnUiThread(run)
			return
	DisplayServer.clipboard_set(text)
	status.text = "partage indisponible — message copié"

# Envoie une action compte : direct si la socket est ouverte (hello part
# au connection_opened — l'ordre sur la socket garantit la session), sinon
# on connecte d'abord et on diffère l'action jusqu'au welcome.
func _acc_send(action: Callable, status: Label) -> void:
	if Net.is_open():
		action.call()
		return
	status.text = "connexion…"
	_pending_acc = action
	Net.connect_server()

# Badge de statut selon le win rate — paliers dégressifs, le premier
# atteint gagne (§2.5).
func _wr_badge(games: int, wins: int) -> Dictionary:
	if games <= 0:
		return {"label": "NOUVEAU", "color": UI.DIM}
	var wr := 100.0 * wins / games
	for t in [
		[90.0, "TRICHEUR ÉHONTÉ", UI.RED],
		[80.0, "GOBELET D'OR", Color("#D4A017")],
		[70.0, "ELITE", Color("#8E5BB5")],
		[60.0, "CHAUD PATATE", UI.ORANGE],
		[50.0, "ARCHI PROPRE", UI.GREEN],
		[40.0, "BIEN !", UI.BLUE],
		[30.0, "OK", UI.BLUE_DK],
		[20.0, "PAS OUF", UI.DIM],
	]:
		if wr >= t[0]:
			return {"label": t[1], "color": t[2]}
	return {"label": "NOOB", "color": UI.DIM}

# _fetch_avatar : GET /avatars/{avatar_key}.png → texture (cache-bust
# ?t= pour voir le nouvel avatar après upload).
func _fetch_avatar(tr: TextureRect, avatar_key: String) -> void:
	if avatar_key == "":
		return
	var req := HTTPRequest.new()
	add_child(req)
	req.request_completed.connect(func(_r: int, code: int, _h: PackedStringArray, body: PackedByteArray) -> void:
		req.queue_free()
		if code == 200 and is_instance_valid(tr):
			var img := Image.new()
			if img.load_png_from_buffer(body) == OK:
				tr.texture = ImageTexture.create_from_image(img)
				tr.visible = true)
	req.request("%s/avatars/%s.png?t=%d" % [Net.http_base(), avatar_key,
		int(Time.get_unix_time_from_system())])

# _pick_avatar : sélecteur natif (SAF sur Android) puis upload.
func _pick_avatar(status: Label, done: Callable) -> void:
	if not DisplayServer.has_feature(DisplayServer.FEATURE_NATIVE_DIALOG_FILE):
		status.text = "sélecteur de fichier indisponible"
		return
	DisplayServer.file_dialog_show("Choisir un avatar", "", "", false,
		DisplayServer.FILE_DIALOG_MODE_OPEN_FILE,
		PackedStringArray(["*.png,*.jpg,*.jpeg,*.webp ; Images"]),
		func(ok: bool, paths: PackedStringArray, _i: int) -> void:
			if ok and not paths.is_empty():
				_upload_avatar(paths[0], status, done))

# _upload_avatar : lit le fichier, recadre en carré 128×128 PNG et POST
# sur /avatar (Bearer = jeton de session — l'auth côté serveur).
func _upload_avatar(path: String, status: Label, done: Callable) -> void:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		status.text = "lecture impossible : " + error_string(FileAccess.get_open_error())
		return
	var data := f.get_buffer(f.get_length())
	var img := Image.new()
	var err := ERR_UNAVAILABLE
	if data.size() >= 8 and data.slice(0, 8) == PackedByteArray([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]):
		err = img.load_png_from_buffer(data)
	elif data.size() >= 3 and data[0] == 0xFF and data[1] == 0xD8:
		err = img.load_jpg_from_buffer(data)
	elif data.size() >= 4 and data.slice(0, 4).get_string_from_ascii() == "RIFF":
		err = img.load_webp_from_buffer(data)
	if err != OK:
		status.text = "image non reconnue (png, jpg, webp)"
		return
	var side := mini(img.get_width(), img.get_height())
	img = img.get_region(Rect2i((img.get_width() - side) / 2, (img.get_height() - side) / 2, side, side))
	img.resize(128, 128, Image.INTERPOLATE_BILINEAR)
	var req := HTTPRequest.new()
	add_child(req)
	req.request_completed.connect(func(_r: int, code: int, _h: PackedStringArray, _b: PackedByteArray) -> void:
		req.queue_free()
		if code == 204:
			status.text = "avatar enregistré"
			done.call()
		else:
			status.text = "envoi refusé (%d)" % code)
	req.request_raw(Net.http_base() + "/avatar",
		PackedStringArray(["Authorization: Bearer " + Net.token]),
		HTTPClient.METHOD_POST, img.save_png_to_buffer())

# Envoie les options complètes avec un champ modifié — les clés du moteur
# (§1.3) vivent sous options.game.
func _patch_opt(key: String, value: Variant) -> void:
	var o: Dictionary = UI.obj(Net.view.get("options")).duplicate(true)
	var g: Dictionary = UI.obj(o.get("game"))
	if ["dice_per_player", "paco_joker", "calza_enabled", "palifico_enabled"].has(key):
		g[key] = value
		o["game"] = g
	else:
		o[key] = value
	# Publique ⇒ mode dieu désactivé (§4.5) : bascule atomique en un seul
	# set_options — le switch passe off et se verrouille tant que publique.
	if key == "public" and value == true:
		o["god_mode"] = false
	# Dépendances règles perso (§1.5) : couper l'option mère retire les
	# règles qui l'exigent — le serveur refuserait le patch sinon.
	if key == "paco_joker" and value == false:
		UI.arr(g.get("rules")).erase("double_paco")
		o["game"] = g
	if key == "calza_enabled" and value == false:
		UI.arr(g.get("rules")).erase("calzone")
		o["game"] = g
	Net.set_options(o)
	_save_table_opts(o)

# Bascule une règle perso : maj de options.game.rules + activation des
# options mères requises, le tout en un seul set_options atomique (§1.5).
func _patch_rule(id: String, on: bool) -> void:
	var o: Dictionary = UI.obj(Net.view.get("options")).duplicate(true)
	var g: Dictionary = UI.obj(o.get("game"))
	var rl: Array = UI.arr(g.get("rules"))
	if on and not rl.has(id):
		rl.append(id)
	elif not on:
		rl.erase(id)
	match id:
		"double_paco":
			if on:
				g["paco_joker"] = true
		"calzone":
			if on:
				g["calza_enabled"] = true
	g["rules"] = rl
	o["game"] = g
	Net.set_options(o)
	_save_table_opts(o)

# Réglages de table persistés (#34) : la dernière config de l'hôte revient
# à la prochaine salle créée — section [table] de user://settings.cfg.
func _save_table_opts(o: Dictionary) -> void:
	var cfg := ConfigFile.new()
	cfg.load("user://settings.cfg")
	cfg.set_value("table", "options", o)
	cfg.save("user://settings.cfg")

# Réapplique la config sauvée — appelé une fois à l'entrée d'une salle
# qu'on héberge (le décor passe par set_scene, ignoré par set_options).
func _apply_saved_opts(v: Dictionary) -> void:
	var cfg := ConfigFile.new()
	if cfg.load("user://settings.cfg") != OK:
		return
	var saved: Dictionary = UI.obj(cfg.get_value("table", "options", {}))
	if saved.is_empty():
		return
	var o: Dictionary = UI.obj(v.get("options")).duplicate(true)
	for k in ["timer_seconds", "max_players", "bot_replacement",
			"spectators", "god_mode"]:
		if saved.has(k):
			o[k] = saved[k]
	var sg := UI.obj(saved.get("game"))
	var g: Dictionary = UI.obj(o.get("game")).duplicate(true)
	for k in ["dice_per_player", "paco_joker", "calza_enabled",
			"palifico_enabled", "rules"]:
		if sg.has(k):
			g[k] = sg[k]
	o["game"] = g
	Net.set_options(o)
	var sc := String(saved.get("scene", ""))
	if sc != "":
		Net.set_scene(sc)

# Aligne une liste sur la valeur serveur sans émettre de signal.
func _sync_opt(o: OptionButton, meta_val: Variant) -> void:
	var pop := o.get_popup()
	for i in o.item_count:
		var cur: bool = o.get_item_metadata(i) == meta_val
		pop.set_item_checked(i, cur)
		if cur:
			o.select(i)

# Largeur des cartes de menu : quasi plein écran sur mobile (canvas
# étroit) mais plafonnée pour rester une « carte » sur desktop (#11).
func _card_w() -> float:
	return clampf(get_viewport_rect().size.x - 40.0, 500.0, 660.0)

# Champ de saisie « écran de borne » : bordure épaisse + ombre dure,
# focus bleu — même signature que les boutons.
func _line_edit(placeholder: String, maxlen: int) -> LineEdit:
	var e := LineEdit.new()
	e.placeholder_text = placeholder
	e.max_length = maxlen
	e.custom_minimum_size.y = 64
	e.add_theme_font_override("font", UI.font_w(700))
	e.add_theme_font_size_override("font_size", 30)
	e.add_theme_color_override("font_color", UI.INK)
	e.add_theme_color_override("font_placeholder_color", UI.DIM)
	e.add_theme_color_override("caret_color", UI.BLUE)
	e.add_theme_stylebox_override("normal", UI.px(UI.PANEL, UI.EDGE, 8, 3, 5))
	e.add_theme_stylebox_override("focus", UI.px(UI.PANEL, UI.BLUE, 8, 3, 5))
	return e

# Reconstruit l'écran après bascule de thème (les styles sont cuits à la
# construction — on recrée tout en préservant les saisies et le lobby).
func _rebuild() -> void:
	var typed := _name_edit.text
	var code := _code_edit.text
	for c in get_children():
		c.queue_free()
	_build_ui()
	_name_edit.text = typed
	_code_edit.text = code
	if Net.view.get("state") == "lobby":
		_on_view(Net.view)

# Curseur de menu arcade : glisse vers le contrôle qui prend le focus
# (clavier/manette) — signal viewport, ça couvre aussi les contrôles
# créés après coup (lignes du lobby public…).
func _move_cursor(c: Control) -> void:
	if not _cursor_target_ok(c):
		_cursor.visible = false
		return
	var gp := c.get_global_rect()
	var tgt := gp.position + Vector2(-34, gp.size.y / 2.0 - 13)
	if not _cursor.visible:
		_cursor.position = tgt # placement instantané au premier focus
	_cursor.visible = true
	if _cur_t:
		_cur_t.kill()
	_cur_t = _cursor.create_tween() # lié au curseur : meurt avec lui (rebuild)
	_cur_t.tween_property(_cursor, "position", tgt, 0.12) \
		.set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)

# Le curseur ne suit que les vrais widgets interactifs — pas les popups
# d'OptionButton, panels ou ScrollContainer qui peuvent prendre le
# focus et plaçaient le triangle entre les lignes (#12).
func _cursor_target_ok(c: Control) -> bool:
	return is_instance_valid(c) and c.is_visible_in_tree() \
		and (c is BaseButton or c is LineEdit or c is Range \
			or c is UI.ThemeSwitch)

func _process(_d: float) -> void:
	# gui_focus_changed ne tire que sur PRISE de focus : quand le
	# contrôle focusé est caché ou libéré (retour accueil, rebuild),
	# le focus est relâché sans signal et le curseur restait figé à
	# sa dernière position (#12). On le masque dès que plus rien de
	# valide n'a le focus.
	if _cursor != null and _cursor.visible and \
			not _cursor_target_ok(get_viewport().gui_get_focus_owner()):
		_cursor.visible = false

func _set_status(t: String, col := UI.RED_DK) -> void:
	_status.text = t
	_status.add_theme_color_override("font_color", col)

func _connect(pending: String) -> void:
	_pending = pending
	_set_status("connexion…", UI.DIM)
	Net.connect_server()
	if Net.is_open():
		Net.hello(_name_edit.text.strip_edges())

# --- Lobby public (§3.2) : les listes ne sont pas poussées par le serveur,
# elles se rafraîchissent par polling tant que l'écran est affiché. ---

func _open_browse() -> void:
	_home.visible = false
	_browse.visible = true
	UI.pop_in(_browse_card)
	_browse_select(_browse_tab)
	_connect("browse")
	_browse_tick()

func _browse_tick() -> void:
	if not _browse.visible:
		return
	if Net.is_open():
		Net.list_rooms()
	get_tree().create_timer(3.0).timeout.connect(_browse_tick)

func _browse_select(tab: String) -> void:
	_browse_tab = tab
	for tid in _browse_tabs:
		_browse_tabs[tid].button_pressed = (tid == tab)
	_browse_render()

func _on_room_list(rooms: Array) -> void:
	if not _browse.visible:
		return
	_rooms = rooms
	_browse_render()

func _browse_render() -> void:
	for c in _browse_rows.get_children():
		c.queue_free()
	var n := 0
	for r in _rooms:
		if r.get("state") != _browse_tab:
			continue
		n += 1
		_browse_rows.add_child(_browse_row(r))
	_browse_status.text = "" if n > 0 else (
		"Aucune table en attente" if _browse_tab == "lobby" else "Aucune partie en cours")
	_browse_status.add_theme_color_override("font_color", UI.DIM)

# Ligne « Table de X — n/6 joueurs · dés · timer » + Rejoindre/Regarder.
func _browse_row(r: Dictionary) -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	var info := VBoxContainer.new()
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(info)
	info.add_child(UI.label(r.get("name", "Table"), 18, UI.INK, 800))
	var opts := UI.obj(r.get("options"))
	var gopts := UI.obj(opts.get("game"))
	var timer_txt := "sans timer" if int(opts.get("timer_seconds", 0)) == 0 \
		else "%d s" % int(opts.get("timer_seconds"))
	var det := "%d/%d joueurs · %d dés · %s" % [
		int(r.get("players", 0)), int(r.get("max_players", 6)),
		int(gopts.get("dice_per_player", 5)), timer_txt]
	info.add_child(UI.label(det, 14, UI.DIM, 700))
	var playing: bool = r.get("state") == "playing"
	var jb := UI.button("REGARDER" if playing else "REJOINDRE", "btn", true)
	jb.custom_minimum_size = Vector2(130, 52)
	jb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var code := String(r.get("code", ""))
	jb.pressed.connect(func() -> void:
		_pending_code = code
		_connect("join"))
	row.add_child(jb)
	return row

func _on_view(v: Dictionary) -> void:
	if v.get("state") == "playing":
		_home.visible = false
		_lobby.visible = false
		_lobby_wrap.visible = false
		_browse.visible = false
		get_tree().call_deferred("change_scene_to_file", "res://main.tscn")
		return
	if v.get("state") != "lobby":
		return
	_home.visible = false
	_browse.visible = false
	var entering := not _lobby.visible
	_lobby.visible = true
	_lobby_wrap.visible = true
	UI.pop_in(_lobby_card)
	if entering:
		for c in _chat_log.get_children():
			c.queue_free()
	_room_lbl.text = v.get("name", "Table")
	_code_lbl.text = v.get("code", "?")
	for c in _players_box.get_children():
		c.queue_free()
	for c in _bots_box.get_children():
		c.queue_free()
	# Identité via l'id membre public « you » (audit : PlayerView.id n'est
	# plus le jeton). Repli sur le jeton pour les serveurs antérieurs.
	var self_id: String = v.get("you", Net.token)
	var is_host: bool = v.get("host", "") == self_id
	# Réglages persistés (#34) : une fois par salle, sinon la boucle
	# room_state → set_options → room_state serait infinie.
	if entering and is_host and _opts_applied_for != v.get("code", ""):
		_opts_applied_for = String(v.get("code", ""))
		_apply_saved_opts(v)
	var idx := 0
	for p in UI.arr(v.get("players")):
		var txt: String = p.get("name", "?")
		var is_bot: bool = p.get("bot", false)
		if is_bot:
			txt += "  (bot)"
		if not p.get("connected", true):
			txt += "  (déco)"
		var chip := UI.player_chip(txt, int(p.get("seat", idx)), 20)
		# Les bots listés sous le bouton « Ajouter un bot » : l'hôte peut les
		# retirer via la croix accolée à la chip (issue #5, remove_bot serveur).
		if is_bot:
			var brow := HBoxContainer.new()
			brow.alignment = BoxContainer.ALIGNMENT_CENTER
			brow.add_theme_constant_override("separation", 8)
			brow.add_child(chip)
			# La croix n'a de sens qu'avec l'id membre du bot (absent des vues
			# servies par un serveur antérieur à PlayerView.id).
			var bot_id := String(p.get("id", ""))
			if is_host and bot_id != "":
				var x := UI.button("✕", "dudo")
				x.custom_minimum_size = Vector2(40, 40)
				x.add_theme_font_size_override("font_size", 16)
				x.pressed.connect(func() -> void: Net.remove_bot(bot_id))
				brow.add_child(x)
			_bots_box.add_child(brow)
		else:
			# Tap sur un joueur humain (pas soi) → ajout ami (§2.3). Soi =
			# id membre == jeton ; les serveurs sans PlayerView.id comparent
			# le pseudo affiché.
			var pid := String(p.get("id", ""))
			var is_self: bool = pid == self_id or \
				(pid == "" and p.get("name") == _name_edit.text)
			if not is_self:
				var pname := String(p.get("name", ""))
				chip.mouse_filter = Control.MOUSE_FILTER_STOP
				chip.gui_input.connect(func(ev: InputEvent) -> void:
					if UI.tap(ev):
						_ask_friend_add(pname))
			var cc := CenterContainer.new()
			var acc := int(p.get("account", 0))
			if acc > 0:
				# Compte : avatar + badge de statut autour de la chip (§2.3).
				var row := HBoxContainer.new()
				row.add_theme_constant_override("separation", 8)
				row.alignment = BoxContainer.ALIGNMENT_CENTER
				if p.get("avatar", false):
					var av := UI.avatar_rect(34)
					row.add_child(av)
					Net.load_avatar(String(p.get("avatar_key", "")), av)
				row.add_child(chip)
				var b := _wr_badge(int(p.get("games", 0)), int(p.get("wins", 0)))
				var bl := UI.label(b.label, 13, b.color)
				bl.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
				row.add_child(bl)
				cc.add_child(row)
			else:
				cc.add_child(chip)
			_players_box.add_child(cc)
		UI.pop_in(chip, idx * 0.08)
		idx += 1
	_launch_btn.visible = is_host
	# Ajout de bot réservé à l'hôte côté serveur (ErrNotHost sinon).
	_bot_btn.visible = is_host
	_scene_opt.disabled = not is_host
	var scene_id := String(UI.obj(v.get("options")).get("scene", "salon"))
	var opt_popup := _scene_opt.get_popup()
	for i in _scene_opt.item_count:
		var cur := String(_scene_opt.get_item_metadata(i)) == scene_id
		opt_popup.set_item_checked(i, cur)
		if cur:
			_scene_opt.select(i)
	# Options de la table : sync depuis l'état serveur (canonique) —
	# éditable par l'hôte, lecture seule pour les invités.
	var opts := UI.obj(v.get("options"))
	var gopts := UI.obj(opts.get("game"))
	for o in [_opt_dice, _opt_maxp, _opt_timer]:
		o.disabled = not is_host
	_sync_opt(_opt_dice, int(gopts.get("dice_per_player", 5)))
	_sync_opt(_opt_maxp, int(opts.get("max_players", 6)))
	_sync_opt(_opt_timer, int(opts.get("timer_seconds", 30)))
	var groups := {"paco_joker": gopts, "calza_enabled": gopts,
		"palifico_enabled": gopts, "bot_replacement": opts, "spectators": opts,
		"god_mode": opts, "public": opts}
	var public_on := bool(opts.get("public", false))
	var is_creator := bool(v.get("creator", false))
	for k in _opt_sw:
		var sw: UI.ThemeSwitch = _opt_sw[k]
		# Le statut du mode dieu n'est visible que pour le créateur (§4.5) :
		# la ligne entière (label + switch) est cachée aux autres membres.
		sw.get_parent().visible = k != "god_mode" or is_creator
		var def: bool = not ["god_mode", "public"].has(k) # ces deux options sont off par défaut
		# Le mode dieu est toujours affiché off tant que la table est publique.
		var on: bool = bool(groups[k].get(k, def)) and not (k == "god_mode" and public_on)
		sw.set_on_quiet(on)
		# Mode dieu verrouillé sur une table publique (§4.5).
		var editable: bool = is_host and not (k == "god_mode" and public_on)
		sw.editable = editable
		sw.focus_mode = Control.FOCUS_ALL if editable else Control.FOCUS_NONE
		sw.mouse_filter = Control.MOUSE_FILTER_STOP if editable else Control.MOUSE_FILTER_IGNORE
		sw.modulate.a = 1.0 if editable else 0.55
	# Règles perso : sync depuis options.game.rules (état serveur
	# canonique) — éditables par l'hôte uniquement.
	var active := UI.arr(gopts.get("rules"))
	for k in _rule_sw:
		var sw: UI.ThemeSwitch = _rule_sw[k]
		sw.set_on_quiet(active.has(k))
		sw.editable = is_host
		sw.focus_mode = Control.FOCUS_ALL if is_host else Control.FOCUS_NONE
		sw.mouse_filter = Control.MOUSE_FILTER_STOP if is_host else Control.MOUSE_FILTER_IGNORE
		sw.modulate.a = 1.0 if is_host else 0.55
	# Focus à l'ouverture du lobby seulement : le refaire à chaque room_state
	# volerait le focus pendant la navigation manette.
	if entering:
		var first: Control = _scene_opt if is_host else _leave_btn
		first.call_deferred("grab_focus")

func _on_notice(d: Dictionary) -> void:
	match d.get("kind", ""):
		"kicked":
			_set_status("Tu as été expulsé de la table")
			_lobby.visible = false
			_lobby_wrap.visible = false
			_browse.visible = false
			_home.visible = true
		"room_closed":
			_set_status("La salle a été fermée")
			_lobby.visible = false
			_lobby_wrap.visible = false
			_browse.visible = false
			_home.visible = true
		"chat":
			var from_name := String(d.get("from", "?"))
			var chat_txt := String(UI.chat_text(d.get("text", "")))
			_set_status("%s : %s" % [from_name, chat_txt], UI.BLUE_DK)
			_chat_append(from_name, chat_txt)
		"friend_request":
			_friend_request_popup(String(d.get("from", "?")), int(d.get("friend", 0)))
		"friend_accepted":
			_set_status("%s est désormais ton ami !" % d.get("from", "?"), UI.GREEN)
		"friend_invite":
			_invite_popup(d.get("from", "?"), d.get("code", ""))
		"info":
			_set_status(d.get("text", ""), UI.DIM)

func _chat_append(from_name: String, text: String) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	var l := UI.label("%s : %s" % [from_name, text], 20, UI.INK)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(l)
	# Signalement UGC (Play Store) : ⚑ sur les messages des autres —
	# confirmation puis le serveur enregistre pour revue manuelle.
	var me := String(Net.account_info.get("pseudo", Net.last_name))
	if from_name != me:
		var flag := UI.button("⚑", "btn")
		flag.add_theme_font_size_override("font_size", 15)
		flag.custom_minimum_size.x = 32
		flag.pressed.connect(func() -> void:
			_confirm("SIGNALER ?", "Signaler « %s » de %s ?" % [text, from_name],
				func() -> void: Net.report(from_name, text)))
		row.add_child(flag)
	_chat_log.add_child(row)
	while _chat_log.get_child_count() > 30:
		_chat_log.get_child(0).queue_free()
	# Scrolle en bas après que le conteneur a refait sa mise en page.
	_chat_scroll.scroll_vertical = _chat_scroll.get_v_scroll_bar().max_value
