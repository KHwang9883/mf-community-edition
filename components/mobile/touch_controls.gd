extends CanvasLayer

const GAME_MOVE_ACTIONS: Array[StringName] = [&"m_left", &"m_right", &"m_up", &"m_down"]
const UI_MOVE_ACTIONS: Array[StringName] = [&"ui_left", &"ui_right", &"ui_up", &"ui_down"]
const DUMMY_ACTIONS: Array[StringName] = [&"vjoy_left", &"vjoy_right", &"vjoy_up", &"vjoy_down"]

const STICK_DIGITAL_THRESHOLD := 0.25

## 摇杆八方向折算成 [左, 右, 上, 下] 四个数字方向。用常量表避免每个物理帧
## 重新构造数组。
const NO_DIGITALS: Array = [false, false, false, false]
const OCTANT_DIGITALS: Array = [
	[false, true, false, false],
	[false, true, false, true],
	[false, false, false, true],
	[true, false, false, true],
	[true, false, false, false],
	[true, false, true, false],
	[false, false, true, false],
	[false, true, true, false],
]

const OFFSET_KEYS: Array[String] = [
	"touch_off_dpad", "touch_off_jump", "touch_off_fire", "touch_off_extra", "touch_off_pause",
	"touch_off_f1", "touch_off_del", "touch_off_tab",
	"touch_off_dpad_l", "touch_off_dpad_r", "touch_off_dpad_u", "touch_off_dpad_d",
]

## Keys a soft keyboard cannot send, offered as context buttons instead of a
## permanent panel: F1 opens the console, DEL deletes a save, TAB is the
## stand-in for the gamepad's Tab (level/world select, expert item shop).
## Esc/Backspace/Enter have no touch use left (back, JUMP and FIRE cover them).
const CONTEXT_OFFSET_KEYS := {
	"f1": "touch_off_f1",
	"del": "touch_off_del",
	"tab": "touch_off_tab",
}

## Per-button offsets of the free d-pad style, in the same order as [member dpad_buttons]
const FREE_OFFSET_KEYS: Array[String] = [
	"touch_off_dpad_l", "touch_off_dpad_r", "touch_off_dpad_u", "touch_off_dpad_d",
]
const STICK_SETTING := &"touch_stick"
const DUAL_SETTING := &"touch_dual_mode"
const DPAD_FREE_SETTING := &"touch_dpad_free"

const MOVE_MODE_DPAD := 0
const MOVE_MODE_STICK := 1
const MOVE_MODE_HYBRID := 2

const ActionButton := preload("res://components/mobile/action_button.gd")

const FORCE_ACTION_PATHS: Array[String] = [
	"res://stages/cutscenes/",
	"res://stages/extra/world_u/ending_secret.tscn",
	"res://stages/extra/world_u/ending_bad.tscn",
]
const PAUSE_ONLY_PATHS: Array[String] = [
	"res://stages/extra/click_bonus_game/",
]
## 删档（a_delete）长按只在存档房间的存档管道上有效。
const SAVE_GAME_ROOM_PATH := "res://stages/save_game_room/save_game_room.tscn"
const FORCE_UI_PATHS: Array[String] = [
	"res://stages/mario_forever_flash/flash_title.tscn",
	"res://stages/extra/squario/squario_title.tscn",
	"res://stages/extra/expert_mode/advance_edition_title.tscn",
	"res://stages/extra/lost_map/lost_map_title.tscn",
]
const INTRO_PATH_PREFIX := "res://stages/intro/"
const TWEAK_PRESETS_PATH := "res://stages/intro/tweak_presets.tscn"
const HYBRID_MENU_PATHS: Array[String] = [
	"res://stages/extra/minix/minix.tscn",
	"res://stages/extra/climbing_minigame/climbing.tscn",
]

enum ViewState { MENU, STAGE, MAP, PAUSE_ONLY, HIDDEN }

signal layout_edit_changed(editing: bool)

var edit_mode := false

var _state: int = ViewState.MENU
var _insets := Rect2()
var _last_device_was_touch := true
var _last_tree_paused := false
var _last_pause_blocked := false
var _hybrid_scene := false
var _cached_menu_controllers: Array = []
var _last_embedded_menu := false
var _last_chooser_active := false
var _cached_windows: Array = []
var _last_popup_active := false
var _import_block := false
var _import_prev_paused := false
var _offsets := {}
var _default_positions := {}
var _drag_base := {}

var dpad_buttons: Array = []
var jump_btn
var fire_btn
var extra_btn
var pause_btn
var f1_btn
var del_btn
var tab_btn
var _level_select_active := false
var _extra_action := StringName()
var _item_store_available := false
var stick: VirtualJoystick
var _dpad_anchor := Vector2.ZERO
var _pause_ctrl: Node = null
## 按钮集合在 [_build_controls] 里一次建好，之后不再增减；缓存起来避免每帧
## 输入处理里重复拼数组（[_on_touch_control] 每次鼠标按下都会用到）。
var _action_buttons_cache: Array = []
var _all_buttons_cache: Array = []
## 合并同一帧内多个信号触发的刷新，避免切换场景时把整棵节点树扫好几遍。
var _refresh_queued := false
## 摇杆当前通过注入按下的方向动作，每项是动作名（未按下时为 &""）。必须记住按下
## 时用的那个名字，不能只存 bool：死亡复活、暂停等时刻会把「当前模式」从游戏
## (m_*) 翻到 UI (ui_*)，此时若按当前模式去释放，真正被按下的那个动作就永远留在
## 按下状态，复活后角色会自己朝那个方向走。
var _stick_active: Array[StringName] = [&"", &"", &"", &""]
var _stick_edit_finger := -1
var _stick_edit_mouse := false
## 上一次同步时的 UI 暂停态，用于识别菜单开合（见 [_sync_buttons]）。
var _prev_paused := false
## 是否正在吞掉由触摸模拟出来的鼠标事件（见 _swallow_emulated_mouse）。
var _mouse_from_touch_captured := false


func _ready() -> void:
	layer = 100
	process_mode = Node.PROCESS_MODE_ALWAYS
	_load_offsets()
	_build_controls()
	Scenes.scene_changed.connect(_on_scene_signal)
	Scenes.scene_reloaded.connect(_on_scene_signal)
	Scenes.scene_ready.connect(_on_scene_signal)
	_pause_ctrl = Scenes.custom_scenes.get(&"pause")
	if _pause_ctrl == null:
		_pause_ctrl = Pause.get_node_or_null(NodePath("Pause"))
	if _pause_ctrl != null:
		if _pause_ctrl.has_signal(&"paused"):
			_pause_ctrl.connect(&"paused", _on_pause_signal)
		if _pause_ctrl.has_signal(&"unpaused"):
			_pause_ctrl.connect(&"unpaused", _on_pause_signal)
	get_window().size_changed.connect(_relayout)
	_on_scene_signal.call_deferred()


func _input(event: InputEvent) -> void:
	if _swallow_emulated_mouse(event):
		return
	if edit_mode:
		_handle_stick_edit_input(event)
	if _is_on_screen_keyboard(event):
		return

	var was_touch := false
	if event is InputEventScreenTouch || event is InputEventScreenDrag:
		was_touch = true
	elif event is InputEventJoypadButton \
			|| event is InputEventJoypadMotion \
			|| event is InputEventKey:
		was_touch = false
	else:
		return
	if edit_mode && !was_touch:
		set_layout_edit(false)
	if was_touch != _last_device_was_touch:
		_last_device_was_touch = was_touch
		_sync_buttons.call_deferred()
		# 虚拟按键与手柄之间切换时，屏幕上的按键提示也要跟着重画。
		# device_changed 只被这些提示标签监听，所以借它触发一次刷新。
		SettingsManager.device_changed.emit(SettingsManager.device_keyboard)


## Typing on the soft keyboard (the console's own input field, an Android IME) is
## still a touch interaction, so it must not be mistaken for a gamepad or keyboard
## taking over, which would hide the touch layout. Soft keyboard characters carry
## no keycode at all, which tells them apart from a real keyboard.
## 由我们自己注入的按键（TAB 按钮发的 Tab 等）带 DEVICE_ID_EMULATION 标记，
## 同样不算外接键盘，否则按下 TAB 会把整套虚拟按键隐藏掉。
func _is_on_screen_keyboard(event: InputEvent) -> bool:
	var key := event as InputEventKey
	if key == null:
		return false
	if key.device == InputEvent.DEVICE_ID_EMULATION:
		return true
	return key.keycode == KEY_NONE && key.physical_keycode == KEY_NONE


## Godot 会把每次触摸同时模拟成鼠标事件（device 为 DEVICE_ID_EMULATION），而且
## 模拟鼠标比触摸本身更早派发：虚拟按键只在 GUI 阶段消费触摸，模拟鼠标却已经先
## 走到 _input 阶段，被菜单（SettingsManager.mouse_pressed / mouse_moved）之类的
## 鼠标逻辑看到，于是按在按键上的手指会同时点亮下面那一项。
## 这里在 _input 里提前吞掉从虚拟按键上开始的模拟鼠标事件，被吞掉的只是鼠标副本，
## 按键自己仍然由随后的触摸事件驱动。根视口的输入按节点树倒序进行，本节点在其它
## 自动加载之后注册，所以这里的处理先于它们。
func _swallow_emulated_mouse(event: InputEvent) -> bool:
	if event.device != InputEvent.DEVICE_ID_EMULATION:
		return false
	if event is InputEventMouseButton:
		if event.button_index != MOUSE_BUTTON_LEFT:
			return false
		if !event.is_pressed():
			if !_mouse_from_touch_captured:
				return false
			_mouse_from_touch_captured = false
		else:
			_mouse_from_touch_captured = _on_touch_control(event.position)
			if !_mouse_from_touch_captured:
				return false
	elif event is InputEventMouseMotion:
		if !_mouse_from_touch_captured:
			return false
	else:
		return false
	get_viewport().set_input_as_handled()
	return true


## 该位置是否落在会接管触摸的虚拟按键上。摇杆由原生类自己处理，不参与这里的判断。
func _on_touch_control(pos: Vector2) -> bool:
	for btn in _all_buttons():
		if btn.visible && btn.get_global_rect().has_point(pos):
			return true
	return false


## Repositions the virtual stick while the touch layout editor is open.
## The stick swallows presses as joystick input, so its drag is handled here,
## in _input, before the GUI layer sees the event. The stick shares the
## d-pad anchor & offset ("touch_off_dpad"), matching _relayout().
func _handle_stick_edit_input(event: InputEvent) -> void:
	if !stick_enabled() || !stick.visible:
		return
	if event is InputEventScreenTouch:
		if event.pressed:
			if _stick_edit_finger == -1 \
					&& stick.get_global_rect().has_point(event.position):
				_stick_edit_finger = event.index
				_on_dpad_drag(Vector2.ZERO, null, "touch_off_dpad")
		elif event.index == _stick_edit_finger:
			_stick_edit_finger = -1
			_save_offsets()
	elif event is InputEventScreenDrag:
		if event.index == _stick_edit_finger:
			_on_dpad_drag(event.relative, null, "touch_off_dpad")
	elif event is InputEventMouseButton \
			&& event.button_index == MOUSE_BUTTON_LEFT \
			&& event.device != InputEvent.DEVICE_ID_EMULATION:
		if event.is_pressed():
			if !_stick_edit_mouse \
					&& stick.get_global_rect().has_point(event.position):
				_stick_edit_mouse = true
				_on_dpad_drag(Vector2.ZERO, null, "touch_off_dpad")
		elif _stick_edit_mouse:
			_stick_edit_mouse = false
			_save_offsets()
	elif event is InputEventMouseMotion \
			&& event.device != InputEvent.DEVICE_ID_EMULATION \
			&& _stick_edit_mouse:
		_on_dpad_drag(event.relative, null, "touch_off_dpad")


func _physics_process(_delta: float) -> void:
	var paused := get_tree().paused
	var blocked := _pause_open_blocked()
	var embedded := _hybrid_scene && _embedded_menu_active()
	var chooser := _chooser_active()
	var popup := _popup_active()
	if paused != _last_tree_paused \
			|| blocked != _last_pause_blocked \
			|| embedded != _last_embedded_menu \
			|| chooser != _last_chooser_active \
			|| popup != _last_popup_active:
		_last_tree_paused = paused
		_last_pause_blocked = blocked
		_last_embedded_menu = embedded
		_last_chooser_active = chooser
		_last_popup_active = popup
		_refresh_state()
	# EXTRA 在存档房间的重置面板里等同于 Tab。这个状态只在按键按下那一刻读取，
	# 不参与按键显隐，所以不能因为它去重排按键（显隐变化会打断正在进行的按压）。
	_level_select_active = _compute_level_select_active()
	_process_stick_digital()


func refresh_popup_cache() -> void:
	_cached_windows = MobileCompat.collect_windows(get_tree().root)
	_last_popup_active = _popup_active()


func begin_import_block() -> void:
	if _import_block:
		return
	_import_block = true
	_import_prev_paused = get_tree().paused
	get_tree().paused = true
	_refresh_state()


func end_import_block() -> void:
	if !_import_block:
		return
	_import_block = false
	get_tree().paused = _import_prev_paused
	_refresh_state()


func import_block_active() -> bool:
	return _import_block


func _popup_active() -> bool:
	for w in _cached_windows:
		if is_instance_valid(w) && w.visible:
			return true
	return false


func _chooser_active() -> bool:
	var cs := Scenes.current_scene
	if cs == null || !cs.scene_file_path.begins_with(INTRO_PATH_PREFIX):
		return false
	for child in cs.get_children():
		if child.scene_file_path == TWEAK_PRESETS_PATH:
			return true
	return false


func _pause_open_blocked() -> bool:
	return _pause_ctrl != null && _pause_ctrl.open_blocked


func _pause_menu_opened() -> bool:
	return _pause_ctrl != null && _pause_ctrl.opened


## 菜单是否接管了输入：暂停、暂停被阻塞的提示（消息块等）、内嵌菜单。
func _ui_paused() -> bool:
	return (
		get_tree().paused
		|| (_pause_open_blocked() && !_in_skin_test_room())
		|| (_hybrid_scene && _embedded_menu_active())
	)


## 屏幕上正在接受输入的菜单控制器（含暂停菜单与它的子菜单）。
## [param exclude_pause] 为 true 时跳过暂停菜单自己那一棵子树。
func _focused_menu_controllers(exclude_pause := false) -> Array:
	var out: Array = []
	var stack: Array[Node] = [get_tree().root]
	while !stack.is_empty():
		var node: Node = stack.pop_back()
		for child in node.get_children():
			stack.append(child)
		if node is MenuItemsController && node.focused && node.is_visible_in_tree() \
				&& !(exclude_pause && Pause.is_ancestor_of(node)):
			out.append(node)
	return out


## 屏幕上是否有正在接受输入的菜单。A 在 UI 模式下会同时按下 ui_accept 和
## m_jump，而 m_jump 只该在没有任何菜单时给消息块之类的提示用；有菜单时只发
## ui_accept，否则同一个按键会同时被两层菜单收到。
func _focused_menu_controller() -> bool:
	return !_focused_menu_controllers().is_empty()


func _in_skin_test_room() -> bool:
	var cs := Scenes.current_scene
	return cs != null && cs.get(&"_skin_test_level") == true


func _embedded_menu_active() -> bool:
	for c in _cached_menu_controllers:
		if is_instance_valid(c) && c.focused && c.is_visible_in_tree():
			return true
	return false


func _build_controls() -> void:
	for i in GAME_MOVE_ACTIONS.size():
		var btn := ActionButton.new([GAME_MOVE_ACTIONS[i]], "", 18)
		btn.rounded_square = true
		match i:
			0: btn.arrow_direction = Vector2.LEFT
			1: btn.arrow_direction = Vector2.RIGHT
			2: btn.arrow_direction = Vector2.UP
			3: btn.arrow_direction = Vector2.DOWN
		dpad_buttons.append(btn)
		add_child(btn)

	jump_btn = ActionButton.new([&"m_jump"], "JUMP")
	fire_btn = ActionButton.new([&"m_run", &"m_attack"], "RUN")
	extra_btn = ActionButton.new([&"ui_select"], "EXTRA")
	extra_btn.touch_pressed.connect(_on_extra_pressed)
	extra_btn.touch_released.connect(_on_extra_released)
	pause_btn = ActionButton.new([], "| |")
	pause_btn.touch_pressed.connect(press_pause)

	# 上下文按键：只在用得到的地方出现（存档房间 / 控制设置界面），可拖动摆放。
	f1_btn = ActionButton.new([&"a_console"], "F1")
	f1_btn.rounded_square = true
	del_btn = ActionButton.new([&"a_delete"], "DEL")
	del_btn.rounded_square = true
	# 按钮自身的 a_tab 动作负责游戏逻辑（选关、专家道具店、minecraft 换栏）；
	# 下面注入的 Tab 键事件带 DEVICE_ID_EMULATION 标记，不会匹配 a_tab 绑定
	# （避免双触发），但能被只认 InputEventKey 的地方收到（如按键设置绑定）。
	tab_btn = ActionButton.new([&"a_tab"], "TAB")
	tab_btn.rounded_square = true
	tab_btn.touch_pressed.connect(_on_tab_pressed)
	tab_btn.touch_released.connect(_on_tab_released)

	stick = VirtualJoystick.new()
	stick.joystick_mode = VirtualJoystick.JOYSTICK_FIXED
	stick.visibility_mode = VirtualJoystick.VISIBILITY_ALWAYS
	stick.deadzone_ratio = 0.15
	stick.action_left = DUMMY_ACTIONS[0]
	stick.action_right = DUMMY_ACTIONS[1]
	stick.action_up = DUMMY_ACTIONS[2]
	stick.action_down = DUMMY_ACTIONS[3]
	add_child(stick)
	for action in DUMMY_ACTIONS:
		if !InputMap.has_action(action):
			InputMap.add_action(action)

	jump_btn.drag_moved.connect(_on_drag.bind(jump_btn, "touch_off_jump"))
	fire_btn.drag_moved.connect(_on_drag.bind(fire_btn, "touch_off_fire"))
	extra_btn.drag_moved.connect(_on_drag.bind(extra_btn, "touch_off_extra"))
	pause_btn.drag_moved.connect(_on_drag.bind(pause_btn, "touch_off_pause"))
	f1_btn.drag_moved.connect(_on_drag.bind(f1_btn, CONTEXT_OFFSET_KEYS.f1))
	del_btn.drag_moved.connect(_on_drag.bind(del_btn, CONTEXT_OFFSET_KEYS.del))
	tab_btn.drag_moved.connect(_on_drag.bind(tab_btn, CONTEXT_OFFSET_KEYS.tab))
	for i in dpad_buttons.size():
		dpad_buttons[i].drag_moved.connect(
			_on_dpad_drag.bind(dpad_buttons[i], "touch_off_dpad")
		)

	for btn in _action_buttons():
		btn.drag_finished.connect(_save_offsets)
	for btn in dpad_buttons:
		btn.drag_finished.connect(_save_offsets)

	for btn in _action_buttons():
		add_child(btn)


# --- settings accessors ---

func touch_enabled() -> bool:
	return SettingsManager.get_custom_setting("touch_enabled", true)


func always_show() -> bool:
	return SettingsManager.get_custom_setting("touch_always_show", false)


func haptics_enabled() -> bool:
	return SettingsManager.get_custom_setting("touch_haptics", true)


func set_haptics_enabled(enabled: bool) -> void:
	SettingsManager.set_custom_setting("touch_haptics", enabled)
	SettingsManager.save_settings()
	if enabled:
		play_press_haptic()


func play_press_haptic(light_tick: bool = false) -> void:
	if haptics_enabled():
		MobileCompat.play_touch_haptic(light_tick)


func release_haptics_enabled() -> bool:
	return SettingsManager.get_custom_setting("touch_release_haptics", false)


func set_release_haptics_enabled(enabled: bool) -> void:
	SettingsManager.set_custom_setting("touch_release_haptics", enabled)
	SettingsManager.save_settings()


func play_release_haptic() -> void:
	if release_haptics_enabled():
		MobileCompat.play_touch_haptic(true)


func set_always_show(enabled: bool) -> void:
	SettingsManager.set_custom_setting("touch_always_show", enabled)
	SettingsManager.save_settings()
	_sync_buttons()
	SettingsManager.device_changed.emit(SettingsManager.device_keyboard)


## 当前是否正显示着虚拟按键。按键提示渲染用它决定显示屏幕按键还是手柄图标：
## 只要虚拟按键在，就按屏幕按键显示，即使同时接着物理手柄。
func is_virtual_buttons_active() -> bool:
	return (
		MobileCompat.is_touch_device()
		&& touch_enabled()
		&& (_last_device_was_touch || edit_mode || always_show())
	)


func ui_scale() -> float:
	return clampf(SettingsManager.get_custom_setting("touch_scale", 1.0), 0.5, 2.5)


func ui_opacity() -> float:
	return clampf(SettingsManager.get_custom_setting("touch_opacity", 0.6), 0.1, 1.0)


func apply_settings() -> void:
	_relayout()


func stick_enabled() -> bool:
	return SettingsManager.get_custom_setting(STICK_SETTING, false)


func use_dual_mode() -> bool:
	return stick_enabled() && SettingsManager.get_custom_setting(DUAL_SETTING, false)


## 分离方向键的开关（与当前移动方式无关，界面显示与记忆都用这个值）。
func dpad_free_setting() -> bool:
	return SettingsManager.get_custom_setting(DPAD_FREE_SETTING, false)


## 分离方向键样式：四个方向键仍是 d-pad 的外观，但每个都能在布局编辑器里
## 单独摆放。d-pad 与 HYBRID 模式共用同一套方向和位置，所以这里不再按移动
## 方式区分：关掉后按键回到默认样式，之前拖动记忆的偏移仍保留在设置里，再次
## 开启时照旧使用。
func dpad_free() -> bool:
	return dpad_free_setting()


func set_dpad_free(on: bool) -> void:
	if dpad_free_setting() == on:
		return
	SettingsManager.set_custom_setting(DPAD_FREE_SETTING, on)
	SettingsManager.save_settings()
	_refresh_state()


func move_mode() -> int:
	if !stick_enabled():
		return MOVE_MODE_DPAD
	return MOVE_MODE_HYBRID if use_dual_mode() else MOVE_MODE_STICK


func set_move_mode(mode: int) -> void:
	SettingsManager.set_custom_setting(
		STICK_SETTING, mode == MOVE_MODE_STICK || mode == MOVE_MODE_HYBRID
	)
	SettingsManager.set_custom_setting(DUAL_SETTING, mode == MOVE_MODE_HYBRID)
	SettingsManager.save_settings()
	_refresh_state()


func _current_ui_mode() -> bool:
	return _state == ViewState.MENU || _ui_paused()


func _release_stick() -> void:
	for a in DUMMY_ACTIONS:
		if Input.is_action_pressed(a):
			Input.action_release(a)
	for i in 4:
		_release_stick_dir(i)


## 释放一个方向：按当初真正注入的那个动作名释放（见 [member _stick_active]）。
func _release_stick_dir(i: int) -> void:
	var action: StringName = _stick_active[i]
	if action == &"":
		return
	MobileCompat.inject_action(action, false)
	_stick_active[i] = &""


func _stick_analog() -> Vector2:
	return Vector2(
		Input.get_action_strength(DUMMY_ACTIONS[1]) - Input.get_action_strength(DUMMY_ACTIONS[0]),
		Input.get_action_strength(DUMMY_ACTIONS[3]) - Input.get_action_strength(DUMMY_ACTIONS[2])
	)


func _snap_octant(vec: Vector2) -> int:
	if vec.length_squared() < STICK_DIGITAL_THRESHOLD * STICK_DIGITAL_THRESHOLD:
		return -1
	var ang := atan2(vec.y, vec.x)
	var idx := int(round(ang / (PI / 4.0)))
	return ((idx % 8) + 8) % 8


func _digitals_for_octant(idx: int) -> Array:
	return OCTANT_DIGITALS[idx] if idx >= 0 else NO_DIGITALS


func _process_stick_digital() -> void:
	if !stick_enabled() || edit_mode || !stick.visible:
		_release_stick()
		return
	var want := _digitals_for_octant(_snap_octant(_stick_analog()))
	var real := UI_MOVE_ACTIONS if _current_ui_mode() else GAME_MOVE_ACTIONS
	var direction_engaged := false
	for i in 4:
		# 目标动作按当前模式取，但释放永远针对 [member _stick_active] 里记下的
		# 那个名字，模式翻转（复活、暂停）时才不会漏掉按下过的动作。
		var target: StringName = real[i] if want[i] else &""
		if target == _stick_active[i]:
			continue
		if _stick_active[i] != &"":
			MobileCompat.inject_action(_stick_active[i], false)
		if target != &"":
			direction_engaged = direction_engaged || _stick_active[i] == &""
			MobileCompat.inject_action(target, true)
		_stick_active[i] = target
	if direction_engaged:
		play_press_haptic(true)


func set_layout_edit(on: bool) -> void:
	if edit_mode == on:
		return
	edit_mode = on
	_stick_edit_finger = -1
	_stick_edit_mouse = false
	if on:
		for btn in _all_buttons():
			btn.force_release()
		_release_stick()
	_last_device_was_touch = true
	layout_edit_changed.emit(on)
	_refresh_state()


func reset_layout() -> void:
	for key in OFFSET_KEYS:
		SettingsManager.set_custom_setting(key, null)
	SettingsManager.save_settings()
	_load_offsets()
	_relayout()


## 方向键之外的所有按键：动作键 + 上下文键（F1/DEL/TAB）。
## 第一次调用（[_build_controls] 结束时）建立缓存，之后直接复用。
func _action_buttons() -> Array:
	if _action_buttons_cache.is_empty():
		_action_buttons_cache = [
			jump_btn, fire_btn, extra_btn, pause_btn, f1_btn, del_btn, tab_btn
		]
	return _action_buttons_cache


func _all_buttons() -> Array:
	if _all_buttons_cache.is_empty():
		var out := []
		out.append_array(dpad_buttons)
		out.append_array(_action_buttons())
		_all_buttons_cache = out
	return _all_buttons_cache


# --- offsets ---

func _load_offsets() -> void:
	for key in OFFSET_KEYS:
		var raw: Variant = SettingsManager.get_custom_setting(key, null)
		if raw is Array && raw.size() == 2 \
				&& raw[0] is float && raw[1] is float:
			_offsets[key] = Vector2(raw[0], raw[1])
		else:
			_offsets[key] = Vector2.ZERO


func _on_dpad_drag(delta: Vector2, btn, key: String) -> void:
	if dpad_free() && btn != null && dpad_buttons.has(btn):
		_on_free_dpad_drag(delta, btn)
		return
	if !_drag_base.has(key):
		_drag_base[key] = {pos = _dpad_anchor, off = _offsets[key]}
	_dpad_anchor += delta
	_clamp_anchor()
	var md := _min_dim()
	_offsets[key] = _drag_base[key].off + (_dpad_anchor - _drag_base[key].pos) / md
	_relayout()


## In the free d-pad style every direction button carries its own offset, so a
## drag moves that button alone instead of the whole pad.
func _on_free_dpad_drag(delta: Vector2, btn) -> void:
	var key := FREE_OFFSET_KEYS[dpad_buttons.find(btn)]
	if !_drag_base.has(key):
		_drag_base[key] = {pos = btn.position, off = _offsets[key]}
	btn.position += delta
	_snap_to_axes(btn, dpad_buttons)
	_clamp_node(btn, btn.size.x)
	_offsets[key] = _drag_base[key].off + (btn.position - _drag_base[key].pos) / _min_dim()
	_relayout()


## Snaps a dragged button to the center axes of [param others], so their centers
## can be aligned horizontally or vertically in the layout editor. Direction and
## action buttons deliberately ignore each other, so the two groups can only be
## aligned within themselves.
func _snap_to_axes(btn, others: Array) -> void:
	var threshold := maxf(12.0, _min_dim() * 0.02)
	for other in others:
		if other == btn || !is_instance_valid(other):
			continue
		var o_center: Vector2 = other.position + other.size * 0.5
		var center: Vector2 = btn.position + btn.size * 0.5
		if absf(center.x - o_center.x) < threshold:
			btn.position.x = o_center.x - btn.size.x * 0.5
		if absf(center.y - o_center.y) < threshold:
			btn.position.y = o_center.y - btn.size.y * 0.5


func _clamp_anchor() -> void:
	var win := DisplayServer.window_get_size()
	var ds := ds_size()
	_dpad_anchor.x = clampf(_dpad_anchor.x, ds * 1.0, win.x - ds * 1.0)
	_dpad_anchor.y = clampf(_dpad_anchor.y, ds * 1.0, win.y - ds * 1.0)


func _on_drag(delta: Vector2, btn, key: String) -> void:
	if !_drag_base.has(key):
		_drag_base[key] = {pos = btn.position, off = _offsets[key]}
	btn.position += delta
	_snap_to_axes(btn, [jump_btn, fire_btn, extra_btn])
	_clamp_node(btn, btn.size.x)
	var md := _min_dim()
	_offsets[key] = _drag_base[key].off + (btn.position - _drag_base[key].pos) / md


func _save_offsets() -> void:
	_drag_base.clear()
	for key in OFFSET_KEYS:
		var off: Vector2 = _offsets[key]
		SettingsManager.set_custom_setting(key, [off.x, off.y])
	SettingsManager.save_settings()


func _min_dim() -> float:
	var win := DisplayServer.window_get_size()
	return maxf(minf(win.x, win.y), 1.0)


func _clamp_node(node, size_hint: float) -> void:
	var win := DisplayServer.window_get_size()
	node.position.x = clampf(node.position.x, -size_hint * 0.4, win.x - size_hint * 0.6)
	node.position.y = clampf(node.position.y, -size_hint * 0.4, win.y - size_hint * 0.6)


func ds_size() -> float:
	return _min_dim() * ui_scale() * 0.125


# --- layout & visibility ---

func _compute_insets() -> void:
	var win := Vector2(DisplayServer.window_get_size())
	var sa := DisplayServer.get_display_safe_area()
	var left := maxf(sa.position.x, 0.0)
	var top := maxf(sa.position.y, 0.0)
	var right := maxf(win.x - sa.position.x - sa.size.x, 0.0)
	var bottom := maxf(win.y - sa.position.y - sa.size.y, 0.0)
	_insets = Rect2(left, top, right, bottom)


func _relayout() -> void:
	_compute_insets()
	var s := ui_scale()
	var opacity := ui_opacity()
	var win := DisplayServer.window_get_size()
	var unit := minf(win.x, win.y) * s
	var l := _insets.position.x + unit * 0.03
	var t := _insets.position.y + unit * 0.03
	var r := _insets.size.x + unit * 0.03
	var b := _insets.size.y + unit * 0.04

	var ds := unit * 0.125
	var gap := unit * 0.014
	_default_positions.dpad = Vector2(l + ds * 1.55, win.y - b - ds * 1.55)
	_dpad_anchor = _default_positions.dpad + _offsets.touch_off_dpad * minf(win.x, win.y)
	var offsets := [
		Vector2(-(ds + gap), 0),
		Vector2(ds + gap, 0),
		Vector2(0, -(ds + gap)),
		Vector2(0, ds + gap),
	]
	var free := dpad_free()
	for i in dpad_buttons.size():
		dpad_buttons[i].size = Vector2.ONE * ds
		var pos: Vector2 = _dpad_anchor + offsets[i] - Vector2.ONE * ds * 0.5
		if free:
			pos += _offsets[FREE_OFFSET_KEYS[i]] * minf(win.x, win.y)
		dpad_buttons[i].position = pos
		dpad_buttons[i].font_size = int(ds * 0.26)
		dpad_buttons[i].queue_redraw()

	var stick_size := ds * 2.6
	stick.joystick_size = stick_size
	stick.tip_size = ds * 1.1
	stick.size = Vector2.ONE * stick_size
	stick.position = _dpad_anchor - Vector2.ONE * stick_size * 0.5

	var az := unit * 0.155
	_default_positions[jump_btn] = Vector2(win.x - r - az, win.y - b - az)
	jump_btn.size = Vector2.ONE * az
	jump_btn.position = _default_positions[jump_btn] + _offsets.touch_off_jump * minf(win.x, win.y)
	jump_btn.font_size = int(az * 0.24)

	_default_positions[fire_btn] = Vector2(win.x - r - az - az * 1.12, win.y - b - az)
	fire_btn.size = Vector2.ONE * az
	fire_btn.position = _default_positions[fire_btn] + _offsets.touch_off_fire * minf(win.x, win.y)
	fire_btn.font_size = int(az * 0.22)

	var ez := unit * 0.13
	_default_positions[extra_btn] = Vector2(
		win.x - r - az * 0.5 - ez * 0.5, win.y - b - az - ez * 1.18
	)
	extra_btn.size = Vector2.ONE * ez
	extra_btn.position = _default_positions[extra_btn] + _offsets.touch_off_extra * minf(win.x, win.y)
	extra_btn.font_size = int(ez * 0.22)

	var pz := maxf(unit * 0.075, 48.0)
	_default_positions[pause_btn] = Vector2(win.x - r - pz, t)
	pause_btn.size = Vector2.ONE * pz
	pause_btn.position = _default_positions[pause_btn] + _offsets.touch_off_pause * minf(win.x, win.y)
	pause_btn.font_size = int(pz * 0.34)

	# 上下文按键排在左上角（原键盘按钮的位置），各自带独立偏移，可在布局编辑器里拖动。
	# 顺序即默认位置：TAB 在左、DEL 在右。
	var ctx_gap := gap
	var ctx_x := l
	for key in ["f1", "tab", "del"]:
		var btn = _context_button(key)
		_default_positions[btn] = Vector2(ctx_x, t)
		btn.size = Vector2.ONE * pz
		btn.position = _default_positions[btn] + _offsets[CONTEXT_OFFSET_KEYS[key]] * minf(win.x, win.y)
		btn.font_size = int(pz * 0.28)
		ctx_x += pz + ctx_gap

	for entry in _action_buttons():
		entry.queue_redraw()

	for ctrl in _action_buttons():
		ctrl.modulate.a = 1.0 if edit_mode else opacity
	for btn in dpad_buttons:
		btn.modulate.a = 1.0 if edit_mode else opacity


func press_pause(silent: bool = false) -> void:
	var cs := Scenes.current_scene
	var stage_like := cs != null && (cs is Stage2D || cs is Map2D)
	if !stage_like && _state != ViewState.PAUSE_ONLY:
		return
	if _hybrid_scene && _embedded_menu_active():
		return
	if _pause_ctrl == null || _pause_ctrl.open_blocked:
		return
	if &"game_over" in Scenes.custom_scenes \
			&& Scenes.custom_scenes.game_over.opened:
		return
	_pause_ctrl.toggle(false, silent)


## 切到后台时自动打开暂停菜单（仅移动端调用）。任意场景都会触发，但以下情况除外：
## 布局编辑模式、已经暂停（含打开中的暂停菜单）、启动 splash 以及首次进入主菜单
## 前的设置界面（都在 intro 场景里），此时打开菜单反而会打断当前流程。
## 静默打开，不播放暂停音效。
func autopause_on_background() -> void:
	if edit_mode:
		return
	# 有弹窗（Manage Data、文件选择器等）时说明玩家正在处理弹窗，切后台不应再
	# 叠一层暂停菜单。
	if _popup_active():
		return
	if get_tree().paused:
		return
	var cs := Scenes.current_scene
	if cs == null || cs.scene_file_path.begins_with(INTRO_PATH_PREFIX):
		return
	if _pause_ctrl == null || _pause_ctrl.opened:
		return
	_pause_ctrl.toggle(false, true)


# --- extra button ---

## Tab is what a gamepad presses to select a level/world and to open the expert
## item shop. Touch stands in for it with EXTRA:
## - in the save room's level/world select, EXTRA always means Tab;
## - in expert levels, holding the d-pad up while pressing EXTRA stands in for
##   Tab, which also keeps the item-use branch in antiafk_lakitu from firing;
## - otherwise the button keeps its usual "use the stocked item" job.
func _on_extra_pressed() -> void:
	if _level_select_active || _expert_shop_combo():
		_extra_action = &"a_tab"
	else:
		_extra_action = &"m_extra"
	Input.action_press(_extra_action)
	MobileCompat.inject_action(_extra_action, true)


func _on_extra_released() -> void:
	if _extra_action == &"":
		return
	Input.action_release(_extra_action)
	MobileCompat.inject_action(_extra_action, false)
	_extra_action = &""


func _expert_shop_combo() -> bool:
	return _item_store_available && Input.is_action_pressed(&"m_up")


# --- TAB button ---

## TAB 按钮除了发 a_tab 动作（按钮自带的），还要再发一次真正的 Tab 按键事件：
## 控制台的命令/参数补全走的是 [code]ui_focus_next[/code]（Godot 默认绑定在 Tab 上），
## 而且 console.gd 只在 InputEventKey 上处理（见 _handle_command_input），
## 纯 InputEventAction 到不了那里。
func _on_tab_pressed() -> void:
	_inject_tab_key(true)


func _on_tab_released() -> void:
	_inject_tab_key(false)


func _inject_tab_key(pressed: bool) -> void:
	var event := InputEventKey.new()
	event.keycode = KEY_TAB
	event.physical_keycode = KEY_TAB
	# 标记为模拟事件，避免 _input 把它当成外接键盘而隐藏虚拟按键。
	event.device = InputEvent.DEVICE_ID_EMULATION
	event.pressed = pressed
	Input.parse_input_event(event)


# --- context buttons (F1 / DEL / TAB) ---

func _context_button(key: String):
	match key:
		"f1":
			return f1_btn
		"del":
			return del_btn
	return tab_btn


## 存档房间的重置面板是否正在显示（玩家站到管道上）——选关/选世界与删档提示
## 都在这块面板里，EXTRA 在这时等同于 Tab。
func _compute_level_select_active() -> bool:
	for node in get_tree().get_nodes_in_group(&"level_select_ui"):
		if node.has_method(&"is_level_select_shown") && node.is_level_select_shown():
			return true
	return false


## 当前是否在存档房间：删档长按（a_delete）只有这里的存档管道会响应。
func _in_save_game_room() -> bool:
	var cs := Scenes.current_scene
	return cs != null && cs.scene_file_path == SAVE_GAME_ROOM_PATH


func _on_scene_signal(_to: Node = null) -> void:
	_queue_refresh()


## 同一帧里 `scene_changed / scene_reloaded / scene_ready` 可能一起触发，
## 合并成一次刷新，避免重复做整树扫描和重排。
func _queue_refresh() -> void:
	if _refresh_queued:
		return
	_refresh_queued = true
	_refresh_state.call_deferred()


func _on_pause_signal() -> void:
	# 暂停信号是在 get_tree().paused 真正变更之前发出的，等下一帧再清会让 A 键
	# 的 m_jump 漏进刚恢复的游戏（表现为按 A 关闭菜单后立刻跳一下），所以这里
	# 立刻释放所有按住的动作。
	if _pause_ctrl != null && !_pause_ctrl.opened:
		# 关闭暂停菜单时，触摸 A 注入的确认事件还在输入缓冲里：它可能晚一两帧
		# 才分发，那时树已经解除暂停，下层菜单（主菜单等）会把同一次按下当成
		# 一次新的确认，于是同一次按键同时触发两层菜单。先在仍然暂停的时候把
		# 缓冲冲掉（下层菜单此时不会处理），再收起下层菜单的焦点等残留脉冲过去。
		Input.flush_buffered_events()
		_suppress_lower_menu_focus()
	for btn in _all_buttons():
		btn.force_release()
	_release_stick()
	_queue_refresh()


## 暂时取消暂停菜单之外那些正在接受输入的菜单的焦点，等延迟的确认脉冲过去
## 后再恢复。释放按住的动作只能清掉按键状态，清不掉“这一帧按下”的脉冲，所以
## 必须让下层菜单在这两帧里不处理确认。
func _suppress_lower_menu_focus() -> void:
	var restore := _focused_menu_controllers(true)
	if restore.is_empty():
		return
	for ctrl in restore:
		ctrl.focused = false
	for i in 2:
		await get_tree().physics_frame
	for ctrl in restore:
		if is_instance_valid(ctrl) && ctrl.is_visible_in_tree():
			ctrl.focused = true


func _refresh_state() -> void:
	_refresh_queued = false
	_state = _classify_scene()
	_cache_menu_controllers()
	_item_store_available = _scan_item_store()
	_cached_windows = MobileCompat.collect_windows(get_tree().root)
	_relayout()
	_sync_buttons()


## Whether the current level carries the expert mode item store, which is what
## makes the up + EXTRA combo meaningful.
func _scan_item_store() -> bool:
	var cs := Scenes.current_scene
	if cs == null:
		return false
	var stack: Array[Node] = [cs]
	while !stack.is_empty():
		var node: Node = stack.pop_back()
		if node.get(&"item_store_enabled") == true:
			return true
		for child in node.get_children():
			stack.append(child)
	return false


func _cache_menu_controllers() -> void:
	_hybrid_scene = false
	_cached_menu_controllers.clear()
	var cs := Scenes.current_scene
	if cs == null:
		return
	for p in HYBRID_MENU_PATHS:
		if cs.scene_file_path == p:
			_hybrid_scene = true
			break
	if !_hybrid_scene:
		return
	var stack: Array[Node] = [cs]
	while !stack.is_empty():
		var node: Node = stack.pop_back()
		for child in node.get_children():
			stack.append(child)
		if node is MenuItemsController:
			_cached_menu_controllers.append(node)


func _classify_scene() -> int:
	var cs := Scenes.current_scene
	if cs == null:
		return ViewState.MENU
	var path := cs.scene_file_path
	if path.begins_with(INTRO_PATH_PREFIX):
		if _chooser_active():
			return ViewState.MENU
		return ViewState.HIDDEN
	for p in PAUSE_ONLY_PATHS:
		if path.begins_with(p):
			return ViewState.PAUSE_ONLY
	for p in FORCE_UI_PATHS:
		if path == p:
			return ViewState.MENU
	for p in FORCE_ACTION_PATHS:
		if path.begins_with(p):
			return ViewState.STAGE
	if cs is Stage2D:
		return ViewState.STAGE
	if cs is Map2D:
		return ViewState.MAP
	return ViewState.MENU


func _sync_buttons() -> void:
	var active := is_virtual_buttons_active()
	var paused := _ui_paused()
	# 菜单开合时清掉所有按住的动作。A 键在游戏语境下同时注入 m_jump，菜单确认
	# 关闭后这个 m_jump 会泄漏进刚恢复的游戏（变成一次跳跃），所以这里清掉。
	# 只在 paused 变化时清：加载/复活是场景重载，paused 不变，按住的输入仍会
	# 缓冲到下一个场景。
	if paused != _prev_paused:
		for btn in _all_buttons():
			btn.force_release()
		_release_stick()
	_prev_paused = paused
	if _state == ViewState.HIDDEN || _popup_active() || _import_block:
		for btn in _all_buttons():
			btn.force_release()
			btn.visible = false
		_release_stick()
		stick.visible = false
		stick.mouse_filter = Control.MOUSE_FILTER_IGNORE
		return
	var ui_mode := _state == ViewState.MENU || paused
	var use_stick := stick_enabled()
	var dual := use_dual_mode()

	for i in dpad_buttons.size():
		var target: Array = [] if edit_mode else [move_action_for(ui_mode, i)]
		var dpad_active := false
		if !use_stick || (dual && ui_mode):
			dpad_active = active && _state != ViewState.PAUSE_ONLY
		dpad_buttons[i].visible = dpad_active
		dpad_buttons[i].input_locked = edit_mode
		if dpad_buttons[i].actions != target:
			dpad_buttons[i].set_actions(target)

	if dual:
		stick.visible = active && _state != ViewState.PAUSE_ONLY && !ui_mode
	else:
		stick.visible = active && _state != ViewState.PAUSE_ONLY && use_stick
	var stick_consumes_input := (
		stick.visible
		&& _state != ViewState.PAUSE_ONLY
		&& !(dual && ui_mode)
	)
	if edit_mode:
		# Disable the built-in stick handling so presses can be used
		# for repositioning in the layout editor instead.
		stick.mouse_filter = Control.MOUSE_FILTER_IGNORE
	else:
		stick.mouse_filter = (
			Control.MOUSE_FILTER_STOP if stick_consumes_input
			else Control.MOUSE_FILTER_IGNORE
		)
	stick.modulate.a = 1.0 if edit_mode else ui_opacity()

	jump_btn.input_locked = edit_mode
	if edit_mode:
		jump_btn.set_actions([])
		jump_btn.set_label("JUMP")
	else:
		# UI 模式下 A 还要发 m_jump：paused 的提示（消息块等）只认 m_jump，
		# 不认 ui_accept。但只要屏幕上有菜单在接收输入，A 就只能发 ui_accept，
		# 否则同一个按键会同时被上下两层菜单收到，两个菜单一起触发。
		var jump_actions: Array = [&"m_jump", &"ui_accept"]
		if ui_mode && (_pause_menu_opened() || _focused_menu_controller()):
			jump_actions = [&"ui_accept"]
		jump_btn.set_actions(jump_actions)
		jump_btn.set_label("A" if ui_mode && active else "JUMP")
	var actions_visible := (
		active
		&& (edit_mode || ui_mode || _state != ViewState.MENU)
		&& _state != ViewState.PAUSE_ONLY
	)
	jump_btn.visible = actions_visible

	fire_btn.visible = actions_visible
	fire_btn.input_locked = edit_mode
	if edit_mode:
		fire_btn.set_actions([])
		fire_btn.set_label("FIRE")
	elif ui_mode && active:
		fire_btn.set_actions([&"ui_cancel"])
		fire_btn.set_label("B")
	else:
		var fire_actions: Array = [&"m_run", &"m_attack"]
		if !_in_skin_test_room():
			fire_actions.append(&"ui_cancel")
		fire_btn.set_actions(fire_actions)
		fire_btn.set_label("FIRE")

	extra_btn.visible = actions_visible
	extra_btn.input_locked = edit_mode
	var extra_actions: Array = [] if edit_mode else [&"ui_select"]
	if extra_btn.actions != extra_actions:
		extra_btn.set_actions(extra_actions)

	pause_btn.visible = active && (
		edit_mode
		|| _state == ViewState.STAGE
		|| _state == ViewState.MAP
		|| _state == ViewState.PAUSE_ONLY
	)
	pause_btn.input_locked = edit_mode
	if edit_mode:
		pause_btn.set_actions([])

	# 上下文按键与暂停键同进同出：不做按位置的显隐，否则按键突然出现/消失会在
	# 玩家正按着别的按键时打断输入。编辑模式下全部显示，方便拖动摆放。
	tab_btn.visible = pause_btn.visible
	tab_btn.input_locked = edit_mode
	# DEL 只在存档房间有用（pipe_save / pipe_save_with_selector 的删档长按），
	# 摆在别的地方只会误导玩家。编辑模式例外，方便预先摆放。
	del_btn.visible = pause_btn.visible && (edit_mode || _in_save_game_room())
	del_btn.input_locked = edit_mode
	# F1 只在 TWEAKS 的 "enable cheat commands (f1 key)" 开启时显示——控制台
	# 本身也以这个开关为前提（console.gd），没开时按 F1 毫无反应，摆出来只是误导。
	# 布局编辑模式例外，否则开关没开时永远无法预先摆放它。
	f1_btn.visible = pause_btn.visible && (
		edit_mode || SettingsManager.get_tweak("console_enabled", false)
	)
	f1_btn.input_locked = edit_mode

	# 按住期间被隐藏的按键永远收不到抬手事件，会一直停在"按下"状态、之后不再
	# 响应（如上一轮 TAB 注入按键把整层隐藏的问题）。隐藏时补一次释放。
	for btn in _all_buttons():
		if !btn.visible && btn.is_down():
			btn.force_release()


func move_action_for(ui_mode: bool, index: int) -> StringName:
	return (UI_MOVE_ACTIONS if ui_mode else GAME_MOVE_ACTIONS)[index]
