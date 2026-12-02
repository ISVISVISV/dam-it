class_name GameHUD
extends CanvasLayer

var _root: Control
var _tool_panels: Dictionary = {}
var _tool_labels: Dictionary = {}
var _hint_label: Label
var _storm_badge: PanelContainer
var _pause_overlay: PanelContainer
var _ui_visible := true


func _ready() -> void:
	_build_ui()
	set_active_tool(1)
	set_storm_active(false)
	set_mouse_captured(true)


func _build_ui() -> void:
	_root = Control.new()
	_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_root)

	# 1) Tiny soft crosshair dot in center of screen
	var dot := ColorRect.new()
	dot.color = Color(1.0, 0.98, 0.90, 0.85)
	dot.set_anchors_preset(Control.PRESET_CENTER)
	dot.offset_left = -2.5
	dot.offset_top = -2.5
	dot.offset_right = 2.5
	dot.offset_bottom = 2.5
	dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(dot)

	# 2) Subtle bottom-center tool bar + context hint
	var bottom_box := VBoxContainer.new()
	bottom_box.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	bottom_box.grow_horizontal = Control.GROW_DIRECTION_BOTH
	bottom_box.grow_vertical = Control.GROW_DIRECTION_BEGIN
	bottom_box.offset_bottom = -20
	bottom_box.offset_top = -98
	bottom_box.alignment = BoxContainer.ALIGNMENT_CENTER
	bottom_box.add_theme_constant_override("separation", 8)
	bottom_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(bottom_box)

	_hint_label = Label.new()
	_hint_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hint_label.add_theme_font_size_override("font_size", 14)
	_hint_label.add_theme_color_override("font_color", Color(0.98, 0.96, 0.90, 0.92))
	_hint_label.add_theme_color_override("font_shadow_color", Color(0.08, 0.08, 0.06, 0.65))
	_hint_label.add_theme_constant_override("shadow_offset_x", 1)
	_hint_label.add_theme_constant_override("shadow_offset_y", 1)
	bottom_box.add_child(_hint_label)

	var pill_row := HBoxContainer.new()
	pill_row.alignment = BoxContainer.ALIGNMENT_CENTER
	pill_row.add_theme_constant_override("separation", 10)
	pill_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bottom_box.add_child(pill_row)

	var tools := [
		{"id": 1, "text": "[1] Keien"},
		{"id": 2, "text": "[2] Kiezels"},
		{"id": 3, "text": "[3] Rivierklei"},
	]
	for t in tools:
		var panel := PanelContainer.new()
		panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var lbl := Label.new()
		lbl.text = t["text"]
		lbl.add_theme_font_size_override("font_size", 15)
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		panel.add_child(lbl)
		pill_row.add_child(panel)
		_tool_panels[t["id"]] = panel
		_tool_labels[t["id"]] = lbl

	# 3) Top-right discreet shortcut whisper & storm badge
	var top_right := VBoxContainer.new()
	top_right.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	top_right.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	top_right.offset_right = -18
	top_right.offset_top = 14
	top_right.offset_left = -360
	top_right.add_theme_constant_override("separation", 8)
	top_right.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(top_right)

	var keys_lbl := Label.new()
	keys_lbl.text = "[R] Stortbui  ·  [U] UI  ·  [F9] Reset  ·  [Esc] Muis"
	keys_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	keys_lbl.add_theme_font_size_override("font_size", 13)
	keys_lbl.add_theme_color_override("font_color", Color(0.98, 0.96, 0.90, 0.78))
	keys_lbl.add_theme_color_override("font_shadow_color", Color(0.08, 0.08, 0.06, 0.6))
	keys_lbl.add_theme_constant_override("shadow_offset_x", 1)
	keys_lbl.add_theme_constant_override("shadow_offset_y", 1)
	top_right.add_child(keys_lbl)

	_storm_badge = PanelContainer.new()
	_storm_badge.size_flags_horizontal = Control.SIZE_SHRINK_END
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.16, 0.28, 0.40, 0.84)
	sb.border_color = Color(0.68, 0.86, 0.96, 0.85)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(12)
	sb.content_margin_left = 12
	sb.content_margin_right = 12
	sb.content_margin_top = 5
	sb.content_margin_bottom = 5
	_storm_badge.add_theme_stylebox_override("panel", sb)
	var storm_lbl := Label.new()
	storm_lbl.text = "STORTBUI · HOOGWATER ACTIEF"
	storm_lbl.add_theme_font_size_override("font_size", 13)
	storm_lbl.add_theme_color_override("font_color", Color(0.92, 0.97, 1.0))
	_storm_badge.add_child(storm_lbl)
	top_right.add_child(_storm_badge)

	# 4) Gentle prompt when mouse cursor is unlocked
	_pause_overlay = PanelContainer.new()
	_pause_overlay.set_anchors_preset(Control.PRESET_CENTER)
	_pause_overlay.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_pause_overlay.grow_vertical = Control.GROW_DIRECTION_BOTH
	_pause_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var pb := StyleBoxFlat.new()
	pb.bg_color = Color(0.11, 0.10, 0.09, 0.76)
	pb.border_color = Color(0.95, 0.84, 0.58, 0.65)
	pb.set_border_width_all(1)
	pb.set_corner_radius_all(14)
	pb.content_margin_left = 22
	pb.content_margin_right = 22
	pb.content_margin_top = 12
	pb.content_margin_bottom = 12
	_pause_overlay.add_theme_stylebox_override("panel", pb)
	var plbl := Label.new()
	plbl.text = "Klik in het scherm om verder te bouwen"
	plbl.add_theme_font_size_override("font_size", 16)
	plbl.add_theme_color_override("font_color", Color(0.98, 0.95, 0.88))
	_pause_overlay.add_child(plbl)
	_root.add_child(_pause_overlay)


func set_active_tool(tool_id: int) -> void:
	for id: int in _tool_panels.keys():
		var panel: PanelContainer = _tool_panels[id]
		var lbl: Label = _tool_labels[id]
		var active: bool = (id == tool_id)
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(0.94, 0.84, 0.58, 0.92) if active else Color(0.12, 0.11, 0.10, 0.62)
		sb.border_color = Color(1.0, 0.95, 0.78, 0.95) if active else Color(0.92, 0.88, 0.78, 0.28)
		sb.set_border_width_all(1)
		sb.set_corner_radius_all(14)
		sb.content_margin_left = 14
		sb.content_margin_right = 14
		sb.content_margin_top = 6
		sb.content_margin_bottom = 6
		panel.add_theme_stylebox_override("panel", sb)
		lbl.add_theme_color_override("font_color", Color(0.14, 0.11, 0.08) if active else Color(0.95, 0.92, 0.86, 0.88))

	match tool_id:
		1:
			_hint_label.text = "LMB kei oppakken / plaatsen  ·  Scroll draaien  ·  Shift+Scroll kantelen"
		2:
			_hint_label.text = "LMB kiezels storten (kieren dichten)  ·  RMB geultje graven  ·  Scroll grootte"
		3:
			_hint_label.text = "LMB stevige rivierklei smeren  ·  RMB graven  ·  Scroll grootte"


func set_storm_active(active: bool) -> void:
	if _storm_badge != null:
		_storm_badge.visible = active


func set_mouse_captured(captured: bool) -> void:
	if _pause_overlay != null:
		_pause_overlay.visible = not captured


func toggle_ui() -> void:
	_ui_visible = not _ui_visible
	if _root != null:
		_root.visible = _ui_visible
