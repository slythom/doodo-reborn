extends SceneTree

# Rendu des portraits d'avatar (catalogue prédéfini, §UGC Play Store) :
# chaque personnage KayKit est photographié tête+épaules en 256×256 RGBA
# → assets/avatars/{id}.png, chargé localement par Net.load_avatar.
# Usage : godot --headless -s tools/render_avatars.gd

const SIZE := 256
const OUT_DIR := "res://assets/avatars/"

var MODELS := {
	"knight": "res://assets/adventurers/Knight.glb",
	"mage": "res://assets/adventurers/Mage.glb",
	"barbarian": "res://assets/adventurers/Barbarian.glb",
	"rogue": "res://assets/adventurers/Rogue.glb",
	"rogue_hooded": "res://assets/adventurers/Rogue_Hooded.glb",
	"ranger": "res://assets/adventurers/Ranger.glb",
	"skel_minion": "res://assets/skeletons/Skeleton_Minion.glb",
	"skel_mage": "res://assets/skeletons/Skeleton_Mage.glb",
	"skel_rogue": "res://assets/skeletons/Skeleton_Rogue.glb",
	"skel_warrior": "res://assets/skeletons/Skeleton_Warrior.glb",
}

func _initialize() -> void:
	_render_all.call_deferred()

# AABB union des meshes, transforms accumulés (même logique que kaykit.gd).
static func _measure(n: Node, t: Transform3D, aabb: AABB) -> AABB:
	var n3 := n as Node3D
	if n3:
		t = t * n3.transform
		var mi := n as MeshInstance3D
		if mi:
			aabb = aabb.merge(t * mi.get_aabb())
	for c in n.get_children():
		aabb = _measure(c, t, aabb)
	return aabb

func _render_all() -> void:
	var vp := SubViewport.new()
	vp.size = Vector2i(SIZE, SIZE)
	vp.transparent_bg = true
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(vp)

	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0, 0, 0, 0)
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color(0.95, 0.9, 0.85)
	e.ambient_light_energy = 0.7
	var wenv := WorldEnvironment.new()
	wenv.environment = e
	vp.add_child(wenv)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-30, -25, 0)
	sun.light_energy = 1.1
	vp.add_child(sun)

	var cam := Camera3D.new()
	cam.fov = 40
	vp.add_child(cam)
	cam.current = true
	await process_frame
	await process_frame

	for id in MODELS:
		var inst: Node3D = load(MODELS[id]).instantiate()
		vp.add_child(inst)
		await process_frame
		var aabb := _measure(inst, Transform3D.IDENTITY, AABB())
		var h := aabb.size.y
		# Cadrage tête + épaules : on vise le quart supérieur du corps.
		var center := Vector3(aabb.get_center().x, aabb.end.y - h * 0.24, aabb.end.z * 0.4)
		var half := h * 0.30
		var dist := half / tan(deg_to_rad(cam.fov * 0.5))
		cam.position = center + Vector3(0, h * 0.02, dist)
		cam.look_at(center, Vector3.UP)
		await process_frame
		await RenderingServer.frame_post_draw
		var img := vp.get_texture().get_image()
		var err := img.save_png(ProjectSettings.globalize_path(OUT_DIR + id + ".png"))
		print(id, " -> ", err, " aabb=", aabb)
		inst.queue_free()
		await process_frame
	quit()
