class_name UI
extends RefCounted

# Charte « Wii » — specs_artistiques.md §7.
# Palette, styles, icônes de dés vectorielles : tout est généré en code.

# ---- Palette : neutres thémables (clair/sombre) + accents fixes ----
static var dark := true                 # thème courant (menu : switch) — sombre par défaut (#18)

static var BG := Color("#EEF2F7")       # fond d'écran
static var PANEL := Color("#FFFFFF")    # cartes, pills, boutons neutres
static var EDGE := Color("#DDE3EB")     # bordures
static var EDGE_DK := Color("#D3D9E1")  # biseau inférieur boutons
static var INK := Color("#3C4048")      # texte (jamais de noir pur)
static var DIM := Color("#8A919E")      # secondaire
static var BEVEL_NEUTRAL := Color(0.16, 0.19, 0.26, 0.35) # biseau des boutons bordés
static var SHADOW := Color(0.16, 0.19, 0.26, 0.3)         # ombre des panneaux
static var DOT_COL := Color(0.24, 0.25, 0.28, 0.07)       # trame de pois

# Accents — identiques dans les deux thèmes (saturés, lisibles sur les deux).
const BLUE := Color("#2FA8D8")          # bleu Wii — accent principal
const BLUE_HI := Color("#55C8EC")
const BLUE_DK := Color("#1E86B0")
const ORANGE := Color("#FF9D3C")        # badge tour / timer
const ORANGE_DK := Color("#DE8A2E")
const RED := Color("#F25C54")           # Dudo
const RED_DK := Color("#D94A42")
const GREEN := Color("#67BB45")         # Calza / concordances
const GREEN_DK := Color("#55A738")
const AMBER := Color("#FFC94D")
# Couleurs joueur façon Wii (P1..P6 par siège).
const PLAYER: Array[Color] = [Color("#2E8BE6"), Color("#E64A3C"), Color("#3FAF49"),
	Color("#F5C518"), Color("#8E5BB5"), Color("#F28C28")]
const PIP := Color("#232B40")           # pips des dés (faces blanches)

# Bascule clair/sombre : réécrit les neutres. Les accents ne bougent pas.
# Les contrôles déjà construits gardent leur style — le switch reconstruit
# l'écran courant (menu) ; les autres scènes lisent la palette au chargement.
static func set_dark(b: bool, persist := true) -> void:
	dark = b
	if dark:
		BG = Color("#131A29")
		PANEL = Color("#202B3E")
		EDGE = Color("#34425C")
		EDGE_DK = Color("#151D2E")
		INK = Color("#E9EEF8")
		DIM = Color("#8C97AB")
		BEVEL_NEUTRAL = Color(0.0, 0.0, 0.0, 0.5)
		SHADOW = Color(0.0, 0.0, 0.0, 0.55)
		DOT_COL = Color(1.0, 1.0, 1.0, 0.05)
	else:
		BG = Color("#EEF2F7")
		PANEL = Color("#FFFFFF")
		EDGE = Color("#DDE3EB")
		EDGE_DK = Color("#D3D9E1")
		INK = Color("#3C4048")
		DIM = Color("#8A919E")
		BEVEL_NEUTRAL = Color(0.16, 0.19, 0.26, 0.35)
		SHADOW = Color(0.16, 0.19, 0.26, 0.3)
		DOT_COL = Color(0.24, 0.25, 0.28, 0.07)
	if persist:
		var cfg := ConfigFile.new()
		cfg.set_value("display", "dark", dark)
		cfg.save("user://settings.cfg")

# Restaure le thème choisi (appelé au démarrage de chaque écran).
static func load_theme() -> void:
	var cfg := ConfigFile.new()
	if cfg.load("user://settings.cfg") == OK:
		set_dark(bool(cfg.get_value("display", "dark", dark)), false)
	else:
		# Sans cfg (première install) il faut aussi APPLIQUER le défaut —
		# sinon dark=true mais palette claire : switch sombre affiché,
		# thème clair rendu (#18).
		set_dark(dark, false)

# ---- Audio : volume + mute persistés dans user://settings.cfg ----
static var sfx_muted := false
static var sfx_volume := 0.8

static func set_audio(muted: bool, volume: float, persist := true) -> void:
	sfx_muted = muted
	sfx_volume = clampf(volume, 0.0, 1.0)
	if persist:
		var cfg := ConfigFile.new()
		cfg.load("user://settings.cfg")
		cfg.set_value("audio", "muted", sfx_muted)
		cfg.set_value("audio", "volume", sfx_volume)
		cfg.save("user://settings.cfg")

# Restaure volume/mute (appelé au démarrage de chaque écran, avec load_theme).
static func load_audio() -> void:
	var cfg := ConfigFile.new()
	if cfg.load("user://settings.cfg") == OK:
		set_audio(bool(cfg.get_value("audio", "muted", false)),
			float(cfg.get_value("audio", "volume", 0.8)), false)

# ---- Effet CRT : scanlines + vignette, persisté dans [display] (#36) ----
# ON par défaut — le look arcade est l'identité visuelle ; opt-out possible.
static var crt := true

static func set_crt(b: bool, persist := true) -> void:
	crt = b
	if persist:
		var cfg := ConfigFile.new()
		cfg.load("user://settings.cfg")
		cfg.set_value("display", "crt", crt)
		cfg.save("user://settings.cfg")

static func load_crt() -> void:
	var cfg := ConfigFile.new()
	if cfg.load("user://settings.cfg") == OK:
		set_crt(bool(cfg.get_value("display", "crt", true)), false)
	else:
		# Sans cfg : appliquer le défaut, pas seulement le flag (cf. #18).
		set_crt(crt, false)

# ---- Réduire les animations (#44) : accessibilité + batterie ----
# Coupe les tweens décoratifs (pop/punch/blink/shake) — les retours
# fonctionnels (compteurs, remplissages) restent.
static var reduce_anim := false

static func set_anim(reduced: bool, persist := true) -> void:
	reduce_anim = reduced
	if persist:
		var cfg := ConfigFile.new()
		cfg.load("user://settings.cfg")
		cfg.set_value("display", "anim_reduced", reduce_anim)
		cfg.save("user://settings.cfg")

static func load_anim() -> void:
	var cfg := ConfigFile.new()
	if cfg.load("user://settings.cfg") == OK:
		set_anim(bool(cfg.get_value("display", "anim_reduced", false)), false)
	else:
		set_anim(reduce_anim, false)

const CRT_SHADER := """
shader_type canvas_item;
void fragment() {
	// Scanlines horizontales + vignette douce — look borne d'arcade.
	float scan = 0.07 * (0.5 + 0.5 * sin(UV.y * 750.0));
	vec2 d = UV - vec2(0.5);
	float vig = smoothstep(0.30, 0.75, dot(d, d) * 2.0);
	COLOR = vec4(0.0, 0.0, 0.0, scan + vig * 0.30);
}
"""

# Quad plein écran au-dessus de tout (layer 10), transparent aux taps.
# Idempotent : le rebuild de scène recrée le layer proprement.
static func apply_crt(root: Node) -> void:
	var old := root.get_node_or_null("CRTLayer")
	if old:
		old.queue_free()
	if not crt:
		return
	var layer := CanvasLayer.new()
	layer.name = "CRTLayer"
	layer.layer = 10
	root.add_child(layer)
	var r := ColorRect.new()
	r.set_anchors_preset(Control.PRESET_FULL_RECT)
	r.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var mat := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = CRT_SHADER
	mat.shader = sh
	r.material = mat
	layer.add_child(r)

static func sfx_db() -> float:
	return linear_to_db(maxf(sfx_volume, 0.001))

const FONT_UI := "res://assets/fonts/Nunito.ttf"
const FONT_DISP := "res://assets/fonts/Fredoka.ttf"
const FONT_PIX := "res://assets/fonts/PressStart2P.ttf" # titres arcade (OFL)
static var _f_ui: Font
static var _f_disp: Font
static var _f_pix: Font

static func font() -> Font:
	if _f_ui == null:
		_f_ui = load(FONT_UI)
	return _f_ui

static func font_disp() -> Font:
	if _f_disp == null:
		_f_disp = load(FONT_DISP)
	return _f_disp

# Police pixel « borne d'arcade » — titres, logo, tags. ASCII/Latin-1
# seulement : réserver aux chaînes sans glyphes exotiques.
static func font_pix() -> Font:
	if _f_pix == null:
		_f_pix = load(FONT_PIX)
	return _f_pix

# FontVariation à un poids donné : l'axe wght de la fonte variable n'est
# pas honoré par le TextServer (variation_opentype sans effet, #66) —
# on simule via embolden : 400→0, 600→0.5, 800→1.0, 900→1.25.
static func font_w(wght: int, disp := false) -> FontVariation:
	var fv := FontVariation.new()
	fv.base_font = font_disp() if disp else font()
	fv.variation_embolden = maxf(0.0, float(wght - 400) / 400.0)
	return fv

# StyleBox « soft plastic » : fond plat, bordure claire, biseau inférieur dur
# (ombre nette décalée, pas un glow).
static func sb(bg: Color, border: Color = EDGE, radius := 18, bw := 1, bevel := 0.0) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.border_color = border
	s.set_border_width_all(bw)
	s.set_corner_radius_all(radius)
	s.content_margin_left = 16
	s.content_margin_right = 16
	s.content_margin_top = 8
	s.content_margin_bottom = 8
	if bevel > 0:
		# Biseau inférieur : teinte sombre de la variante si la bordure n'est
		# pas dessinée (bw=0), sinon gris foncé translucide — jamais blanc.
		s.shadow_color = border if bw == 0 else BEVEL_NEUTRAL
		s.shadow_size = 1
		s.shadow_offset = Vector2(0, bevel)
	return s

# StyleBox « borne d'arcade » : bordure épaisse + ombre DURE décalée vers le
# bas (shadow_size=1 → réplique nette, pas de flou). Le volume d'un sprite,
# pas le biseau « soft plastic » — c'est la signature retro du menu.
static func px(bg: Color, border: Color, radius := 8, bw := 3, shadow := 6.0) -> StyleBoxFlat:
	var s := sb(bg, border, radius, bw)
	if shadow > 0:
		s.shadow_color = SHADOW
		s.shadow_size = 1
		s.shadow_offset = Vector2(0, shadow)
	return s

static func _btn_colors(b: Button, c: Color) -> void:
	b.add_theme_color_override("font_color", c)
	b.add_theme_color_override("font_hover_color", c)
	b.add_theme_color_override("font_pressed_color", c.darkened(0.15))
	b.add_theme_color_override("font_disabled_color", Color(c, 0.5))

# Bouton par variante : primary (bleu), btn (blanc), dudo (rouge),
# calza (vert). pix=true → libellé en pixel font (menus arcade —
# réservé aux chaînes courtes, la police est très large).
static func button(text: String, kind := "btn", pix := false) -> Button:
	var b := Button.new()
	b.text = text
	if pix:
		b.add_theme_font_override("font", font_pix())
		b.add_theme_font_size_override("font_size", 15)
	else:
		b.add_theme_font_override("font", font_w(800))
		b.add_theme_font_size_override("font_size", 28)
	var n: StyleBoxFlat
	match kind:
		"primary":
			n = px(BLUE, BLUE_DK)
			_btn_colors(b, Color.WHITE)
			b.add_theme_color_override("font_disabled_color", Color(1, 1, 1, 0.85))
			b.add_theme_stylebox_override("hover", px(BLUE_HI, BLUE_DK))
			b.add_theme_stylebox_override("pressed", px(BLUE_DK, BLUE_DK, 8, 3, 1))
		"dudo":
			n = px(RED, RED_DK)
			_btn_colors(b, Color.WHITE)
			b.add_theme_color_override("font_disabled_color", Color(1, 1, 1, 0.85))
			b.add_theme_stylebox_override("hover", px(RED.lightened(0.08), RED_DK))
			b.add_theme_stylebox_override("pressed", px(RED_DK, RED_DK, 8, 3, 1))
		"calza":
			n = px(GREEN, GREEN_DK)
			_btn_colors(b, Color.WHITE)
			b.add_theme_color_override("font_disabled_color", Color(1, 1, 1, 0.85))
			b.add_theme_stylebox_override("hover", px(GREEN.lightened(0.08), GREEN_DK))
			b.add_theme_stylebox_override("pressed", px(GREEN_DK, GREEN_DK, 8, 3, 1))
		_: # btn neutre (blanc en clair, ardoise en sombre)
			n = px(PANEL, EDGE)
			_btn_colors(b, INK)
			b.add_theme_stylebox_override("hover", px(PANEL, BLUE))
			b.add_theme_stylebox_override("pressed", px(EDGE, EDGE, 8, 3, 1))
	b.add_theme_stylebox_override("normal", n)
	var dis := px(Color(n.bg_color, 0.5), n.border_color, 8, n.get_border_width_min())
	b.add_theme_stylebox_override("disabled", dis)
	b.custom_minimum_size = Vector2(0, 60)
	# Focus visible pour la navigation clavier/manette : même style que hover.
	var hov: StyleBox = b.get_theme_stylebox("hover")
	if hov != null:
		b.add_theme_stylebox_override("focus", hov)
	_squish(b)
	return b

# Liste déroulante Wii : enrobage du bouton neutre, encres dans tous les
# états (sinon survol = texte blanc du thème Godot sur fond blanc) et popup
# retématisé — c'est une fenêtre à part, il n'hérite de rien du contrôle :
# sans ça les items restent au style par défaut (petits, sombres).
static func option_button() -> OptionButton:
	var o := OptionButton.new()
	o.custom_minimum_size = Vector2(0, 56) # même gabarit tactile que les boutons
	o.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	o.clip_text = true
	o.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	o.add_theme_font_override("font", font_w(700))
	o.add_theme_font_size_override("font_size", 26) # ≥ 26 px : lisible sur TV
	for c in ["font_color", "font_hover_color", "font_pressed_color",
			"font_hover_pressed_color", "font_focus_color"]:
		o.add_theme_color_override(c, INK)
	o.add_theme_color_override("font_disabled_color", Color(INK, 0.5))
	o.add_theme_stylebox_override("normal", px(PANEL, EDGE, 8, 3, 5))
	o.add_theme_stylebox_override("disabled", px(PANEL, EDGE, 8, 3, 5))
	for s in ["hover", "pressed"]:
		o.add_theme_stylebox_override(s, px(PANEL, BLUE, 8, 3, 5))
	# Focus manette : anneau plus épais, fond transparent — le stylebox focus
	# se dessine PAR-DESSUS l'état, un fond opaque masquerait le survol.
	o.add_theme_stylebox_override("focus", sb(Color(0, 0, 0, 0), BLUE, 8, 3))
	# Flèche du thème par défaut : pensée pour fond sombre → teinte encre,
	# et reculée du bord droit (#65).
	for c in ["icon_normal_color", "icon_hover_color", "icon_pressed_color",
			"icon_hover_pressed_color", "icon_focus_color"]:
		o.add_theme_color_override(c, INK)
	o.add_theme_constant_override("arrow_margin", 16)
	o.add_theme_color_override("icon_disabled_color", Color(INK, 0.5))
	# Items du menu déroulant : gros texte, hauteur tactile, survol bleu clair.
	var p := o.get_popup()
	p.add_theme_font_override("font", font_w(700))
	p.add_theme_font_size_override("font_size", 26)
	p.add_theme_color_override("font_color", INK)
	p.add_theme_color_override("font_hover_color", INK)
	p.add_theme_color_override("font_disabled_color", DIM)
	var ps := px(PANEL, EDGE, 8, 3, 6)
	p.add_theme_stylebox_override("panel", ps)
	# Survol d'item : fond assorti au thème — en sombre, un bleu nuit
	# (le texte INK y est clair) sinon le bug #8 : clair sur clair.
	var hover_bg := Color("#2B4A66") if dark else Color("#D9F1FB")
	p.add_theme_stylebox_override("hover", sb(hover_bg, BLUE, 4, 2))
	p.add_theme_constant_override("vseparation", 10)
	return o

# Réaction tactile : le bouton s'écrase à l'appui puis rebondit.
static func _squish(b: Button) -> void:
	if reduce_anim:
		return
	b.pivot_offset = b.size / 2.0
	b.resized.connect(func() -> void: b.pivot_offset = b.size / 2.0)
	b.button_down.connect(func() -> void:
		var t := b.create_tween()
		t.tween_property(b, "scale", Vector2(0.94, 0.94), 0.07))
	b.button_up.connect(func() -> void:
		var t := b.create_tween()
		t.tween_property(b, "scale", Vector2.ONE, 0.14).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT))

# Entrée animée : pop avec rebond (scale + fade), décalable par `delay`.
static func pop_in(c: Control, delay := 0.0) -> void:
	c.pivot_offset = c.size / 2.0
	c.resized.connect(func() -> void: c.pivot_offset = c.size / 2.0, CONNECT_ONE_SHOT)
	if reduce_anim:
		return
	c.scale = Vector2(0.55, 0.55)
	c.modulate.a = 0.0
	var t := c.create_tween().set_parallel()
	t.tween_property(c, "scale", Vector2.ONE, 0.42).set_delay(delay) \
		.set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	t.tween_property(c, "modulate:a", 1.0, 0.22).set_delay(delay)

# Punch bref : grossit puis revient (feedback de changement de valeur).
static func punch(c: Control, power := 0.18) -> void:
	c.pivot_offset = c.size / 2.0
	c.resized.connect(func() -> void: c.pivot_offset = c.size / 2.0, CONNECT_ONE_SHOT)
	if reduce_anim:
		return
	var t := c.create_tween()
	t.tween_property(c, "scale", Vector2.ONE * (1.0 + power), 0.08)
	t.tween_property(c, "scale", Vector2.ONE, 0.16).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)

# Pill de label (badges, chips joueur, toasts) — bordure marquée façon
# sprite : radius réduit + liseré de la teinte assombrie du fond.
static func pill(text: String, bg: Color, fg: Color, size := 20, wght := 800) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", font_w(wght))
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", fg)
	l.add_theme_stylebox_override("normal", sb(bg, bg.darkened(0.25), 8, 2))
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return l

# Toast éphémère haut-centre pour les confirmations silencieuses (envoi
# d'une demande d'ami, action admin…) — "ok" vert, "err" rouge, "info"
# neutre. Auto-destruction ; ignorer les taps (simple retour visuel).
static func toast(parent: Node, text: String, kind := "ok") -> void:
	var bg := GREEN_DK
	var fg := Color.WHITE
	match kind:
		"err":
			bg = RED_DK
		"info":
			bg = PANEL
			fg = INK
	var cc := CenterContainer.new()
	cc.set_anchors_preset(Control.PRESET_TOP_WIDE)
	cc.offset_top = 70
	cc.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var p := pill(text, bg, fg, 18)
	cc.add_child(p)
	parent.add_child(cc)
	var tw := p.create_tween()
	if reduce_anim:
		tw.tween_interval(2.2)
	else:
		p.modulate.a = 0
		tw.tween_property(p, "modulate:a", 1.0, 0.15)
		tw.tween_interval(1.8)
		tw.tween_property(p, "modulate:a", 0.0, 0.4)
	tw.tween_callback(cc.queue_free)

# Chip joueur à la couleur Wii de son siège (pseudo blanc).
static func player_chip(name: String, seat: int, size := 18) -> Label:
	return pill(name, PLAYER[seat % PLAYER.size()] if seat >= 0 else DIM, Color.WHITE, size)

# TextureRect avatar carré : invisible tant que Net.load_avatar n'a pas
# livré l'image — les invités/bots n'occupent aucun espace.
static func avatar_rect(px := 32) -> TextureRect:
	var t := TextureRect.new()
	t.custom_minimum_size = Vector2(px, px)
	t.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	t.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	t.visible = false
	return t

# Badge « i » d'information : petit cercle bleu cliquable (les tooltips ne
# fonctionnent pas au tactile — la description s'affiche en modale).
static func info_btn() -> Button:
	var b := Button.new()
	b.text = "i"
	b.add_theme_font_override("font", font_w(800, true)) # Fredoka — « i » rond
	b.add_theme_font_size_override("font_size", 18)
	b.custom_minimum_size = Vector2(36, 36)
	for c in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
		b.add_theme_color_override(c, Color.WHITE)
	# Marges symétriques réduites : le stylebox standard (16/16/8/8) poussait
	# la largeur intrinsèque au-delà de la hauteur → badge ovale (#17). Ici
	# la taille intrinsèque reste sous 36×36 : le bouton est un vrai rond.
	var circ := func(bg: Color, border: Color, bw: int) -> StyleBoxFlat:
		var s := sb(bg, border, 18, bw)
		s.content_margin_left = 10
		s.content_margin_right = 10
		s.content_margin_top = 4
		s.content_margin_bottom = 4
		return s
	b.add_theme_stylebox_override("normal", circ.call(BLUE, BLUE_DK, 2))
	b.add_theme_stylebox_override("hover", circ.call(BLUE_HI, BLUE_DK, 2))
	b.add_theme_stylebox_override("pressed", circ.call(BLUE_DK, BLUE_DK, 2))
	b.add_theme_stylebox_override("focus", circ.call(BLUE, BLUE_DK, 3))
	_squish(b)
	return b

# Vrai tap utilisateur : ScreenTouch direct, ou clic souris physique.
# Sur mobile, emulate_mouse_from_touch livre chaque tap en double — le
# touch PUIS un MouseButton émulé (device=DEVICE_ID_EMULATION). Sans ce
# filtre les handlers touch+mouse déclenchaient deux fois : switch qui
# « ne bascule pas », dé qui saute deux faces, émote envoyé x2 (#13).
static func tap(ev: InputEvent) -> bool:
	if ev is InputEventScreenTouch:
		return ev.pressed
	return ev is InputEventMouseButton and ev.pressed \
		and ev.button_index == MOUSE_BUTTON_LEFT \
		and ev.device != InputEvent.DEVICE_ID_EMULATION

# Label pixel (titres/logo arcade) — Press Start 2P, chaînes ASCII.
static func pix_label(text: String, size := 32, color: Color = INK) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", font_pix())
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	return l

# disp=true → Fredoka (titres/badges/chiffres), sinon Nunito.
static func label(text: String, size := 22, color: Color = INK, wght := 600, disp := false) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", font_w(wght, disp))
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	return l

# Panneau « écran de borne » : bordure épaisse + ombre dure décalée.
static func panel() -> PanelContainer:
	var p := PanelContainer.new()
	p.add_theme_stylebox_override("panel", px(PANEL, EDGE, 10, 3, 7))
	return p

# VBox de contenu d'une modale — close() détruit tout le scrim.
class Modal:
	extends VBoxContainer
	var scrim: ColorRect
	var panel: PanelContainer
	func close() -> void:
		scrim.queue_free()

# Scrim modale plein écran : fond assombri + panneau centré + VBox.
# Le tap sur le fond ferme. Renvoie la VBox — m.close() ferme proprement.
# passthrough : le contenu est purement visuel, les taps le traversent.
static func open_modal(parent: Node, min_w := 0.0, passthrough := false,
		dim := 0.45, sep := 16) -> Modal:
	var scrim := ColorRect.new()
	scrim.color = Color(0, 0, 0, dim)
	scrim.set_anchors_preset(Control.PRESET_FULL_RECT)
	parent.add_child(scrim)
	var cc := CenterContainer.new()
	cc.set_anchors_preset(Control.PRESET_FULL_RECT)
	cc.mouse_filter = Control.MOUSE_FILTER_IGNORE # laisse passer le tap-fond
	scrim.add_child(cc)
	var p := panel()
	if min_w > 0.0:
		p.custom_minimum_size.x = min_w
	cc.add_child(p)
	var m := Modal.new()
	m.scrim = scrim
	m.panel = p
	m.add_theme_constant_override("separation", sep)
	p.add_child(m)
	if passthrough:
		p.mouse_filter = Control.MOUSE_FILTER_IGNORE
		m.mouse_filter = Control.MOUSE_FILTER_IGNORE
	scrim.gui_input.connect(func(ev: InputEvent) -> void:
		if tap(ev):
			m.close())
	pop_in(p)
	return m

# Catalogue d'avatars prédéfinis (§2.5 / UGC Play Store — miroir du map
# protocol.Avatars côté serveur) : PNG dans assets/avatars/{id}.png.
const AVATARS := [
	"paco", "knight", "mage", "barbarian", "rogue", "rogue_hooded", "ranger",
	"skel_minion", "skel_mage", "skel_rogue", "skel_warrior",
]

# Messages prédéfinis du chat en partie (§4.3) — le serveur whitelist les
# ids en jeu ; le texte libre n'est possible qu'en salle d'attente.
const CHAT_MSGS := {
	"oblige": "T'es pas obligé de me croire, mais...", "moment": "Non mais à aucun moment !", "hein": "Hein ?", "redit": "On redit pas !", "pelloche": "Pelloche il a encore 8 pacos", "cafe": "Un ptit café ?"
}

# Traduit un id prédéfini en libellé d'affichage — le texte libre passe tel quel.
static func chat_text(id_or_text: String) -> String:
	return CHAT_MSGS.get(id_or_text, id_or_text)

# JSON : une clé présente à null ne prend PAS le défaut de Dictionary.get,
# et « x or [] » renvoie un bool en GDScript — d'où ces gardes.
static func arr(v: Variant) -> Array:
	return v if v is Array else []

static func obj(v: Variant) -> Dictionary:
	return v if v is Dictionary else {}

# Orbe pastel : disque blanc à dégradé radial, teinté via modulate
# (permet de changer la couleur à l'exécution — ex. halo du titre Dudo/Calza).
static func orb(col: Color, radius := 300.0) -> TextureRect:
	var g := Gradient.new()
	g.set_color(0, Color.WHITE)
	g.set_color(1, Color(1, 1, 1, 0.0))
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.width = int(radius * 2)
	gt.height = int(radius * 2)
	gt.fill = GradientTexture2D.FILL_RADIAL
	gt.fill_from = Vector2(0.5, 0.5)
	gt.fill_to = Vector2(1.0, 0.5)
	var tr := TextureRect.new()
	tr.texture = gt
	tr.modulate = col
	tr.custom_minimum_size = Vector2(radius * 2, radius * 2)
	tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return tr

# ---- Dots : trame de pois discrets façon fond Wii ----
class Dots:
	extends Control
	var spacing := 34.0
	var radius := 2.2
	var col: Color

	func _init() -> void:
		col = UI.DOT_COL
		set_anchors_preset(Control.PRESET_FULL_RECT)
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var sz := size
		for x in range(0, int(sz.x) + int(spacing), int(spacing)):
			for y in range(0, int(sz.y) + int(spacing), int(spacing)):
				draw_circle(Vector2(x, y), radius, col)

# ---- CircleBadge : pastille circulaire colorée + chiffre blanc ----
# (compte de dés par joueur — couleur du siège, façon badge Wii)
class CircleBadge:
	extends Control
	var text := ""
	var col := UI.BLUE
	var side := 40.0
	var accent := false # liseré ambre : un tap révèle les dés du siège (#20)
	var disc := false   # joueur déconnecté : grisé + barre « hors-ligne » (#27)

	func _init(t := "", c := UI.BLUE, s := 40.0) -> void:
		text = t
		col = c
		side = s
		custom_minimum_size = Vector2(s, s)
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func set_text(t: String) -> void:
		text = t
		queue_redraw()

	func _draw() -> void:
		var r := side / 2.0
		var c := Vector2(r, r)
		draw_circle(c, r, col.lerp(UI.DIM, 0.72) if disc else col)
		draw_arc(c, r - 2.0, 0.0, TAU, 40, UI.AMBER if accent else (UI.DIM if disc else Color.WHITE), 3.0, true)
		var f := UI.font_w(700, true)
		var fs := int(side * 0.52)
		var ts := f.get_string_size(text, HORIZONTAL_ALIGNMENT_CENTER, -1, fs)
		draw_string(f, Vector2(r - ts.x / 2.0, r + ts.y * 0.36), text,
			HORIZONTAL_ALIGNMENT_LEFT, -1, fs,
			Color(1, 1, 1, 0.55) if disc else Color.WHITE)
		if disc:
			# Barre diagonale façon « hors-ligne » (pas de glyphe exotique).
			draw_line(c + Vector2(-r * 0.6, r * 0.6), c + Vector2(r * 0.6, -r * 0.6),
				Color(0.16, 0.18, 0.22, 0.85), 4.0, true)

# Barre de podiums empilée (modale compte) : segments proportionnels aux
# places (#1 or, #2 argent, #3 bronze, reste neutre), coins arrondis aux
# extrémités, piste EDGE visible si le total fait moins de 100 %.
class PodiumBar:
	extends Control
	var shares: Array = []
	var cols: Array = []
	var h := 18.0

	func _init(ph := 18.0) -> void:
		h = ph
		custom_minimum_size = Vector2(0, ph)
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func set_shares(s: Array, c: Array) -> void:
		shares = s
		cols = c
		queue_redraw()

	func _draw() -> void:
		var r := int(h / 2.0)
		var track := StyleBoxFlat.new()
		track.bg_color = UI.EDGE
		track.set_corner_radius_all(r)
		draw_style_box(track, Rect2(Vector2.ZERO, Vector2(size.x, h)))
		var x := 0.0
		for i in shares.size():
			var w: float = float(shares[i]) * size.x
			if w <= 0.0 or i >= cols.size():
				continue
			var seg := StyleBoxFlat.new()
			seg.bg_color = cols[i]
			if x <= 0.0:
				seg.corner_radius_top_left = r
				seg.corner_radius_bottom_left = r
			if x + w >= size.x - 0.5:
				seg.corner_radius_top_right = r
				seg.corner_radius_bottom_right = r
			draw_style_box(seg, Rect2(x, 0, w, h))
			x += w

# ---- DieIcon : face de dé blanche + pips encres ----
class DieIcon:
	extends Control
	var value := 1
	var size_px := 44
	var die_bg := Color("#FFFFFF")
	var pip := UI.PIP
	var glow := false  # surbrillance : face verte, pips blancs (dé concordant)
	var sel := false   # anneau bleu (sélecteur de face)
	var _parrot: Texture2D

	func _init(v := 1, s := 44) -> void:
		value = v
		size_px = s
		custom_minimum_size = Vector2(s, s)
		# Le perroquet reste pixel-art net à toutes les tailles.
		texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		# load() paresseux, pas preload() : sur clone frais le PNG n'est
		# pas encore importé quand le script compile (CI cassée).
		if v == 1:
			_parrot = load("res://assets/paco_parrot.png")

	func _draw() -> void:
		var r := Rect2(Vector2.ZERO, Vector2(size_px, size_px))
		if sel:
			draw_rect(r.grow(4), UI.BLUE, false, 3.0, true)
		var face_col := die_bg
		var pip_col := pip
		var edge_col := UI.EDGE
		if glow:
			face_col = UI.GREEN
			pip_col = Color.WHITE
			edge_col = UI.GREEN_DK
		var sbx := StyleBoxFlat.new()
		sbx.bg_color = face_col
		sbx.border_color = edge_col
		sbx.set_border_width_all(2)
		sbx.set_corner_radius_all(int(size_px * 0.14))
		sbx.shadow_color = edge_col.darkened(0.2)
		sbx.shadow_size = 1
		sbx.shadow_offset = Vector2(0, 3)
		sbx.draw(get_canvas_item(), r)
		# Volume « plastique » : reflet frais en haut, ombre douce en bas.
		var face_r := int(size_px * 0.14)
		var sheen := StyleBoxFlat.new()
		sheen.bg_color = Color(1, 1, 1, 0.30) if glow else Color(0.84, 0.92, 0.97, 0.5)
		sheen.corner_radius_top_left = face_r
		sheen.corner_radius_top_right = face_r
		sheen.draw(get_canvas_item(), Rect2(1.5, 1.5, size_px - 3, size_px * 0.32))
		var shade := StyleBoxFlat.new()
		shade.bg_color = Color(0.02, 0.08, 0.05, 0.14) if glow else Color(0.15, 0.25, 0.45, 0.08)
		shade.corner_radius_bottom_left = face_r
		shade.corner_radius_bottom_right = face_r
		shade.draw(get_canvas_item(), Rect2(1.5, size_px * 0.60, size_px - 3, size_px * 0.40 - 1.5))
		# Face 1 = paco : un perroquet en couleurs remplace le pip (#50).
		if value == 1:
			# _init ne le charge que si construit avec v==1 — un cycle
			# tardif vers la face 1 (picker dieu/admin) doit le recharger.
			if _parrot == null:
				_parrot = load("res://assets/paco_parrot.png")
			var m := size_px * 0.15
			draw_texture_rect(_parrot, Rect2(m, m, size_px - m * 2.0, size_px - m * 2.0), false)
			return
		# Pips carrés : la signature pixel de la direction « borne d'arcade ».
		var pip_s := size_px * 0.15
		var q := size_px / 4.0
		var pos := {
			1: [Vector2(2, 2) * q],
			2: [Vector2(1, 1) * q, Vector2(3, 3) * q],
			3: [Vector2(1, 1) * q, Vector2(2, 2) * q, Vector2(3, 3) * q],
			4: [Vector2(1, 1) * q, Vector2(3, 1) * q, Vector2(1, 3) * q, Vector2(3, 3) * q],
			5: [Vector2(1, 1) * q, Vector2(3, 1) * q, Vector2(2, 2) * q, Vector2(1, 3) * q, Vector2(3, 3) * q],
			6: [Vector2(1, 1) * q, Vector2(3, 1) * q, Vector2(1, 2) * q, Vector2(3, 2) * q, Vector2(1, 3) * q, Vector2(3, 3) * q],
		}
		for p in pos.get(clampi(value, 1, 6), pos[1]):
			draw_rect(Rect2(p - Vector2(pip_s / 2.0, pip_s / 2.0),
				Vector2(pip_s, pip_s)), pip_col)

# ---- ItemIcon : chip de projectile pour le sélecteur d'objets à lancer ----
# Glyphes dessinés : les fonts embarquées n'ont pas d'emoji et une fallback
# système serait fragile à l'export — tout est vectoriel, comme DieIcon.
class ItemIcon:
	extends Control
	var item := "tomato"
	var size_px := 54
	var sel := false   # anneau bleu (item armé)

	func _init(i := "tomato", s := 54) -> void:
		item = i
		size_px = s
		custom_minimum_size = Vector2(s, s)

	func _draw() -> void:
		var r := Rect2(Vector2.ZERO, Vector2(size_px, size_px))
		if sel:
			draw_rect(r.grow(4), UI.BLUE, false, 3.0, true)
		var sbx := StyleBoxFlat.new()
		sbx.bg_color = Color.WHITE
		sbx.border_color = UI.EDGE
		sbx.set_border_width_all(1)
		sbx.set_corner_radius_all(int(size_px * 0.28))
		sbx.shadow_color = UI.SHADOW
		sbx.shadow_size = 3
		sbx.shadow_offset = Vector2(0, 2)
		sbx.draw(get_canvas_item(), r)
		match item:
			"poop":
				_draw_poop()
			"egg":
				_draw_egg()
			_:
				_draw_tomato()

	# Tomate : corps rouge + calice vert en étoile + pédoncule.
	func _draw_tomato() -> void:
		var s := size_px
		draw_circle(Vector2(s * 0.5, s * 0.58), s * 0.27, Color("#E4452F"))
		var cx := Vector2(s * 0.5, s * 0.40)
		var star := PackedVector2Array()
		for i in 10:
			var a := -PI / 2.0 + i * PI / 5.0
			var rad := s * (0.14 if i % 2 == 0 else 0.05)
			star.append(cx + Vector2.from_angle(a) * rad)
		draw_colored_polygon(star, UI.GREEN_DK)
		draw_line(cx + Vector2(0, -s * 0.06), cx + Vector2(s * 0.03, -s * 0.14),
			Color("#4E7A2A"), 2.5, true)

	# Caca : tas spiralé façon soft-serve — strates en ellipses décalées avec
	# lèvre ombrée et reflet haut-gauche, vrille recourbée. Plus réaliste que
	# l'empilement plat de cercles de la première version.
	func _ellipse(center: Vector2, r: float, squash: float, col: Color) -> void:
		draw_set_transform(center, 0.0, Vector2(1.0, squash))
		draw_circle(Vector2.ZERO, r, col)
		draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)

	func _draw_poop() -> void:
		var s := size_px
		var c := Color("#7A4E2D")
		var dk := Color("#53381F")
		var hi := Color("#A3744A")
		# Ombre au sol.
		_ellipse(Vector2(s * 0.5, s * 0.82), s * 0.26, 0.30, Color(0, 0, 0, 0.18))
		# Strates : silhouette foncée (lèvre dessous), corps, reflet.
		for L in [
			[0.50, 0.72, 0.27, 0.52],
			[0.48, 0.59, 0.215, 0.50],
			[0.51, 0.465, 0.165, 0.48],
			[0.50, 0.355, 0.115, 0.46],
		]:
			var p := Vector2(L[0], L[1]) * s
			var r: float = L[2] * s
			_ellipse(p + Vector2(0, r * 0.10), r, L[3], dk)
			_ellipse(p, r * 0.94, L[3] * 0.82, c)
			_ellipse(p + Vector2(-r * 0.30, -r * 0.25), r * 0.42, 0.40, hi)
		# Vrille : boucles décroissantes recourbées à gauche, bout brillant.
		for tip in [[0.53, 0.27, 0.055, c], [0.50, 0.215, 0.042, c],
				[0.455, 0.185, 0.030, c], [0.435, 0.175, 0.016, hi]]:
			draw_circle(Vector2(tip[0], tip[1]) * s, tip[2] * s, tip[3])

	# Œuf pourri : coquille crème (haut plus pointu) + fêlure verdâtre.
	func _draw_egg() -> void:
		var s := size_px
		var cx := s * 0.5
		var shell := PackedVector2Array()
		for i in 28:
			var a := i * TAU / 28.0
			var ry := s * (0.20 if sin(a) < 0 else 0.30) # plus effilé en haut
			shell.append(Vector2(cx + cos(a) * s * 0.23, s * 0.56 + sin(a) * ry))
		draw_colored_polygon(shell, Color("#DED9B8"))
		draw_polyline(shell, Color("#B7B090"), 2.0, true)
		# Fêlure en zigzag au milieu.
		var crack := PackedVector2Array()
		for i in 5:
			crack.append(Vector2(cx - s * 0.14 + i * s * 0.07,
				s * 0.56 + (s * 0.05 if i % 2 else -s * 0.03)))
		draw_polyline(crack, Color("#6D7A3C"), 2.5, true)

# ---- ThemeSwitch : interrupteur (pill + knob animé) ----
# icons=true : icône soleil/lune dessinée (usage clair/sombre) ;
# labels=true : texte "ON"/"OFF" dans le rail ;
# sinon : interrupteur générique (options de table).
# editable=false : affichage lecture seule, l'input est ignoré.
class ThemeSwitch:
	extends Control
	signal toggled(on: bool)

	var on := false
	var icons := true
	var labels := false
	var editable := true
	var _kx := 0.0 # position du knob : 0 = gauche (off), 1 = droite (on)
	const W := 88.0
	const H := 42.0

	func _init(initial := false, with_icons := true, with_labels := false) -> void:
		on = initial
		icons = with_icons
		labels = with_labels
		_kx = 1.0 if on else 0.0
		custom_minimum_size = Vector2(W, H)
		mouse_filter = Control.MOUSE_FILTER_STOP
		focus_mode = Control.FOCUS_ALL

	func set_on(v: bool) -> void:
		if on == v:
			return
		on = v
		toggled.emit(on)
		var t := create_tween()
		t.tween_method(_set_knob, _kx, 1.0 if on else 0.0, 0.22) \
			.set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)

	# Synchronisation depuis l'état serveur : repositionne sans émettre
	# `toggled` (sinon chaque room_state renverrait un set_options).
	func set_on_quiet(v: bool) -> void:
		if on == v:
			return
		on = v
		_kx = 1.0 if on else 0.0
		queue_redraw()

	func _set_knob(x: float) -> void:
		_kx = x
		queue_redraw()

	func _gui_input(ev: InputEvent) -> void:
		if not editable:
			return
		var tap: bool = UI.tap(ev) or ev.is_action_pressed("ui_accept")
		if tap:
			accept_event()
			set_on(not on)

	func _notification(what: int) -> void:
		if what == NOTIFICATION_FOCUS_ENTER or what == NOTIFICATION_FOCUS_EXIT:
			queue_redraw()

	func _draw() -> void:
		# Rail : gris-bleu clair quand actif, ardoise nuit quand inactif —
		# profil carré-biseauté (radius faible + bordure), façon sprite.
		var tr_col := Color("#C7D3E2") if on else Color("#26324A")
		var track := UI.px(tr_col, tr_col.darkened(0.35), 6, 2, 0)
		track.draw(get_canvas_item(), Rect2(Vector2.ZERO, Vector2(W, H)))
		if has_focus():
			var fr := UI.sb(Color(0, 0, 0, 0), UI.BLUE, 6, 3)
			fr.draw(get_canvas_item(), Rect2(Vector2.ZERO, Vector2(W, H)).grow(3))
		# Knob carré glissant, avec icône optionnelle.
		var kr := H / 2.0 - 6.0
		var kc := Vector2(lerpf(kr + 6.0, W - kr - 6.0, _kx), H / 2.0)
		var krect := Rect2(kc - Vector2(kr, kr), Vector2(kr * 2, kr * 2))
		var knob := UI.sb(Color.WHITE, UI.EDGE_DK, 5, 2)
		knob.shadow_color = Color(0, 0, 0, 0.2)
		knob.shadow_size = 1
		knob.shadow_offset = Vector2(0, 2)
		knob.draw(get_canvas_item(), krect)
		if labels:
			var f := UI.font()
			var txt := "ON" if on else "OFF"
			var tw: float = f.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 18).x
			var tx := 12.0 if on else W - 12.0 - tw
			var col := Color("#26324A") if on else Color("#C7D3E2")
			draw_string(f, Vector2(tx, H / 2.0 + 6.5), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 18, col)
			return
		if not icons:
			return
		if on:
			# Croissant : disque ardoise + disque blanc décalé.
			draw_circle(kc, kr * 0.5, Color("#4A5B80"))
			draw_circle(kc + Vector2(kr * 0.22, -kr * 0.14), kr * 0.4, Color.WHITE)
		else:
			# Soleil : disque orange + 8 rayons.
			var sc := Color("#FF9D3C")
			draw_circle(kc, kr * 0.38, sc)
			for i in 8:
				var dir := Vector2.from_angle(i * PI / 4.0)
				draw_line(kc + dir * kr * 0.55, kc + dir * kr * 0.8, sc, 2.5, true)

# ---- Scanlines : balayage CRT discret en overlay plein écran ----
# Lignes horizontales fines à très faible opacité — l'effet borne d'arcade
# sans gêner la lisibilité. À ajouter EN DERNIER (au-dessus de tout).
class Scanlines:
	extends Control
	var step := 5.0
	var col: Color

	func _init() -> void:
		col = Color(0, 0, 0, 0.045) if UI.dark else Color(0, 0, 0, 0.035)
		set_anchors_preset(Control.PRESET_FULL_RECT)
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var y := 0.0
		while y < size.y:
			draw_line(Vector2(0, y), Vector2(size.x, y), col, 1.0)
			y += step

# Clignotement « borne » : le contrôle pulse en alpha, en boucle. Bindé au
# nœud — le tween meurt avec lui (rebuilds de thème).
static func blink(c: Control, period := 0.55, lo := 0.15) -> void:
	if reduce_anim:
		return
	var t := c.create_tween().set_loops()
	t.tween_property(c, "modulate:a", lo, period).set_trans(Tween.TRANS_SINE)
	t.tween_property(c, "modulate:a", 1.0, period).set_trans(Tween.TRANS_SINE)

# ---- TriCursor : marqueur de sélection « ▸ » des menus arcade ----
# Suit le focus entre les contrôles (connecter gui_focus_changed).
class TriCursor:
	extends Control
	var col := UI.AMBER

	func _init() -> void:
		custom_minimum_size = Vector2(26, 26)
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var s := size
		var pts := PackedVector2Array([Vector2(0, 0), Vector2(s.x, s.y / 2.0),
			Vector2(0, s.y)])
		# Ombre dure décalée, même langage que les boutons.
		var sh := PackedVector2Array()
		for p in pts:
			sh.append(p + Vector2(0, 2))
		draw_colored_polygon(sh, Color(0, 0, 0, 0.25))
		draw_colored_polygon(pts, col)
