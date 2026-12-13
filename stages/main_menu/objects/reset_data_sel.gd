extends MenuSelection

const SAVE_CONFIG_EXT := "thss"
const SAVE_PROFILE_EXT := "ths"
const SAVE_PROFILES_DIR := "saves"
const PICKER_DIR_CANDIDATES: PackedStringArray = [
	"/storage/emulated/0/Download",
	"/storage/emulated/0",
]

@onready var window: Window = $Window
@onready var valu: Label = $Value
@onready var confirmation_dialog: ConfirmationDialog = $ConfirmationDialog
@onready var import_confirmation: ConfirmationDialog = $ImportConfirmation
@onready var v_box_container: VBoxContainer = $Window/Control/VBoxContainer/VBoxContainer

var _timer: float
var stored_reset_type: String
var ctrl_buttons: Array[Button]
var _file_dialog: FileDialog
var _pending_import_dir: String
var _pending_import_zip: Dictionary[String, PackedByteArray]
## Focus returning to the game window is ignored until this tick: closing the confirmation dialog
## hands the focus to the game window for a moment, which is not the player leaving.
var _ignore_game_focus_until_msec: int = 0
var _game_focus_time: float = 0.0
const GAME_FOCUS_CLOSE_DELAY := 0.15


func _ready() -> void:
	valu.modulate.a = 0.0
	_template = valu.text
	_update_text()
	SettingsManager.settings_saved.connect(_update_text)
	window.hide()
	window.visibility_changed.connect(_on_window_visibility_changed)
	confirmation_dialog.visibility_changed.connect(_on_confirmation_visibility_changed)
	import_confirmation.visibility_changed.connect(_on_confirmation_visibility_changed)
	for i in v_box_container.get_children():
		if !i is Button || !i.visible: continue
		if i is CheckBox: continue
		ctrl_buttons.append(i)
		Thunder._connect(i.pressed, _on_reset_btn_pressed.bind(i.name, i.text))

func _on_reset_btn_pressed(what: String, text: String) -> void:
	if !what: return
	if what == "ImportSave":
		_open_import_dialog()
		return
	if what == "ExportSave":
		_open_export_dialog()
		return
	stored_reset_type = what
	confirmation_dialog.dialog_text = "Really %s?" % [text]
	if what in ["Tweaks", "Settings"]:
		confirmation_dialog.dialog_text += "\nThe game will be restarted."
	_show_confirmation()


func _show_confirmation(dialog: ConfirmationDialog = confirmation_dialog, font_base: int = 0) -> void:
	dialog.show()
	_apply_window_scaling(dialog)
	if font_base > 0:
		_scale_dialog_font(dialog, font_base)
	if !MobileCompat.android:
		dialog.reset_size()
	dialog.move_to_center()
	dialog.grab_focus()


## Android 上窗口已由 MobileCompat 按屏幕尺寸缩放，避免再叠加一次 DPI 缩放。
func _apply_window_scaling(dialog: Window) -> void:
	if MobileCompat.android:
		MobileCompat.scale_popup_window(dialog)
		return
	var win_scale = SettingsManager.get_ui_scale(dialog)
	SettingsManager.scale_window(dialog, win_scale)


## 覆盖弹窗默认字号，[param base_size] 为未缩放时的逻辑字号。
func _scale_dialog_font(dialog: Window, base_size: int) -> void:
	var font_size := base_size
	if MobileCompat.android:
		font_size = int(base_size * MobileCompat.popup_scale())
	var dialog_theme := dialog.theme
	if dialog_theme == null:
		dialog_theme = Theme.new()
	dialog_theme.default_font_size = font_size
	dialog.theme = dialog_theme


func _open_import_dialog() -> void:
	var dialog := _create_file_dialog(FileDialog.FILE_MODE_OPEN_ANY, "Import save data")
	dialog.add_filter("*.zip", "ZIP save archive")
	dialog.dir_selected.connect(_on_import_source_selected)
	dialog.file_selected.connect(_on_import_source_selected)
	dialog.popup_centered()


func _open_export_dialog() -> void:
	var dialog := _create_file_dialog(FileDialog.FILE_MODE_OPEN_DIR, "Export save data")
	dialog.dir_selected.connect(_on_export_dir_selected)
	dialog.popup_centered()


func _create_file_dialog(mode: FileDialog.FileMode, title: String) -> FileDialog:
	_close_file_dialog()
	var dialog := FileDialog.new()
	dialog.access = FileDialog.ACCESS_FILESYSTEM
	dialog.file_mode = mode
	dialog.title = title
	dialog.current_dir = _pick_start_dir()
	dialog.size = Vector2i(
		maxi(int(get_window().size.x * 0.8), 520),
		maxi(int(get_window().size.y * 0.7), 380)
	)
	dialog.canceled.connect(_on_file_dialog_canceled)
	dialog.visibility_changed.connect(_on_confirmation_visibility_changed)
	add_child(dialog)
	MobileCompat.scale_popup_window(dialog)
	TouchControls.refresh_popup_cache()
	_file_dialog = dialog
	return dialog


func _pick_start_dir() -> String:
	for candidate in PICKER_DIR_CANDIDATES:
		if DirAccess.dir_exists_absolute(candidate):
			return candidate
	return OS.get_user_data_dir()


func _close_file_dialog() -> void:
	if is_instance_valid(_file_dialog):
		_file_dialog.hide()
		_file_dialog.queue_free()
		_file_dialog = null
		TouchControls.refresh_popup_cache()


func _on_file_dialog_canceled() -> void:
	_close_file_dialog()
	window.grab_focus.call_deferred()


func _on_import_source_selected(path: String) -> void:
	_close_file_dialog()
	if DirAccess.dir_exists_absolute(path):
		_pending_import_dir = path
	else:
		_pending_import_zip = _read_save_zip(path)
		if _pending_import_zip.is_empty():
			SecretsManager.notify_error("Unsupported file: ZIP must contain a valid, complete save.")
			window.grab_focus.call_deferred()
			return
	import_confirmation.dialog_text = (
		"Import save data?\n\n"
		+ "All current save data will be overwritten.\nThis cannot be undone."
	)
	_show_confirmation(import_confirmation, 12)


func _on_import_confirmation_confirmed() -> void:
	var src_dir := _pending_import_dir
	_pending_import_dir = ""
	window.grab_focus.call_deferred()
	if !_pending_import_zip.is_empty():
		var files := _pending_import_zip
		_pending_import_zip = {}
		_import_zip_files(files)
	elif !src_dir.is_empty():
		_import_save_data(src_dir)


func _on_import_confirmation_canceled() -> void:
	_pending_import_dir = ""
	_pending_import_zip.clear()
	window.grab_focus()


func _on_export_dir_selected(dir: String) -> void:
	_close_file_dialog()
	_export_save_data(dir.path_join("MFCE Saves"))
	window.grab_focus.call_deferred()


func _list_save_files(dir_path: String, extension: String) -> PackedStringArray:
	var files := PackedStringArray()
	if !DirAccess.dir_exists_absolute(dir_path):
		return files
	for file_name in DirAccess.get_files_at(dir_path):
		if file_name.get_extension() == extension:
			files.append(file_name)
	return files


func _read_save_zip(path: String) -> Dictionary[String, PackedByteArray]:
	var reader := ZIPReader.new()
	if path.get_extension().to_lower() != "zip" || reader.open(path) != OK:
		return {}

	# Accept an export at the archive root or inside one enclosing folder.
	var entries := reader.get_files()
	var roots: Dictionary[String, bool] = {}
	for entry in entries:
		if entry.get_extension() != SAVE_PROFILE_EXT || entry.get_base_dir().get_file() != SAVE_PROFILES_DIR:
			continue
		if entry.get_file().begins_with("debug"):
			continue
		var root := entry.get_base_dir().get_base_dir()
		if root.is_empty() || (root.is_valid_filename() && root != "." && root != ".."):
			roots[root] = true
	if roots.size() != 1:
		return {}

	var root: String = roots.keys()[0]
	var prefix := "" if root.is_empty() else root + "/"
	var profiles_dir := SAVE_PROFILES_DIR + "/"
	var files: Dictionary[String, PackedByteArray] = {}
	var seen: Dictionary[String, bool] = {}
	for entry in entries:
		if !entry.begins_with(prefix):
			continue
		var relative := entry.trim_prefix(prefix)
		var filename := relative.get_file()
		var is_profile := relative == profiles_dir + filename && filename.get_extension() == SAVE_PROFILE_EXT
		var is_config := relative == filename && filename.get_extension() == SAVE_CONFIG_EXT
		if !is_profile && !is_config:
			continue
		if !filename.is_valid_filename() || filename.get_basename().is_empty() || seen.has(relative.to_lower()):
			return {}
		var bytes := reader.read_file(entry)
		var data: Variant = JSON.parse_string(bytes.get_string_from_utf8())
		if !(data is Dictionary):
			return {}
		if is_profile && !(
			data.get("completed_levels", []) is Array
			&& data.get("completed_worlds", []) is Array
			&& data.get("next_level", "") is String
			&& data.get("world_numbers", "") is String
		):
			return {}
		seen[relative.to_lower()] = true
		files[relative] = bytes
	return files


func _import_zip_files(files: Dictionary[String, PackedByteArray]) -> void:
	var root := OS.get_user_data_dir()
	var saves_dir := root.path_join(SAVE_PROFILES_DIR)
	var has_configs := false
	if DirAccess.make_dir_recursive_absolute(saves_dir) != OK:
		SecretsManager.notify_error("Cannot create folder: %s" % saves_dir)
		return
	for relative in files:
		var file := FileAccess.open(root.path_join(relative), FileAccess.WRITE)
		if file == null || !file.store_buffer(files[relative]):
			SecretsManager.notify_error("Import failed: %s" % relative)
			return
		has_configs = has_configs || relative.get_extension() == SAVE_CONFIG_EXT

	var old_files := _list_save_files(saves_dir, SAVE_PROFILE_EXT)
	for index in old_files.size():
		old_files[index] = SAVE_PROFILES_DIR.path_join(old_files[index])
	if has_configs:
		old_files.append_array(_list_save_files(root, SAVE_CONFIG_EXT))
	var imported_paths := PackedStringArray(files.keys())
	if OS.get_name() == "Windows" || OS.get_name() == "macOS":
		for index in imported_paths.size():
			imported_paths[index] = imported_paths[index].to_lower()
	for relative in old_files:
		var imported_path := relative
		if OS.get_name() == "Windows" || OS.get_name() == "macOS":
			imported_path = relative.to_lower()
		if !imported_paths.has(imported_path) && DirAccess.remove_absolute(root.path_join(relative)) != OK:
			SecretsManager.notify_error("Import failed: %s" % relative)
			return
	_finish_import()


func _export_save_data(dest_dir: String) -> void:
	# Make sure the profile currently in memory is up to date on disk first.
	ProfileManager.save_current_profile()

	var dir_err := DirAccess.make_dir_recursive_absolute(dest_dir)
	if dir_err != OK:
		SecretsManager.notify_error("Cannot create folder: %s" % dest_dir)
		return

	var root := OS.get_user_data_dir()
	var errors: Array[String] = []
	var exported := _sync_save_files(root, dest_dir, SAVE_CONFIG_EXT, errors)
	exported += _sync_save_files(
		root.path_join(SAVE_PROFILES_DIR),
		dest_dir.path_join(SAVE_PROFILES_DIR),
		SAVE_PROFILE_EXT,
		errors
	)

	if !errors.is_empty():
		SecretsManager.notify_error("Export failed: %s" % ", ".join(PackedStringArray(errors)))
	elif exported == 0:
		SecretsManager.notify_error("No save data to export")
	else:
		print("[Save Data] Exported %d file(s) to %s" % [exported, dest_dir])
		SecretsManager.notify("Exported %d save file(s)" % exported)


func _import_save_data(src_dir: String) -> void:
	var root := OS.get_user_data_dir()
	var src_saves := src_dir.path_join(SAVE_PROFILES_DIR)
	var dst_saves := root.path_join(SAVE_PROFILES_DIR)
	if _list_save_files(src_dir, SAVE_CONFIG_EXT).is_empty() \
			&& _list_save_files(src_saves, SAVE_PROFILE_EXT).is_empty():
		SecretsManager.notify_error("No save data found in the selected folder")
		return

	# Only the categories present in the imported folder are replaced.
	var errors: Array[String] = []
	var imported := _sync_save_files(src_dir, root, SAVE_CONFIG_EXT, errors)
	imported += _sync_save_files(src_saves, dst_saves, SAVE_PROFILE_EXT, errors)

	if !errors.is_empty():
		SecretsManager.notify_error("Import failed: %s" % ", ".join(PackedStringArray(errors)))
		return

	print("[Save Data] Imported %d file(s) from %s" % [imported, src_dir])
	_finish_import()


func _finish_import() -> void:
	SecretsManager.notify("Save data imported. Restarting...")
	await get_tree().create_timer(1.0).timeout
	SettingsManager.restart_application.call_deferred(false)


## Copies every [param extension] file from [param src_dir] into [param dst_dir],
## removing files of the same extension that no longer exist in the source.
func _sync_save_files(
	src_dir: String, dst_dir: String, extension: String, errors: Array[String]
) -> int:
	var src_files := _list_save_files(src_dir, extension)
	if src_files.is_empty():
		return 0
	if DirAccess.make_dir_recursive_absolute(dst_dir) != OK:
		errors.append(dst_dir)
		return 0
	for file_name in _list_save_files(dst_dir, extension):
		if !src_files.has(file_name):
			DirAccess.remove_absolute(dst_dir.path_join(file_name))
	var copied := 0
	for file_name in src_files:
		if _copy_save_file(src_dir.path_join(file_name), dst_dir.path_join(file_name), errors):
			copied += 1
	return copied


func _copy_save_file(from_path: String, to_path: String, errors: Array[String]) -> bool:
	var err := DirAccess.copy_absolute(from_path, to_path)
	if err != OK:
		errors.append(from_path.get_file())
		return false
	return true

func _handle_select(mouse_input: bool = false) -> void:
	super(mouse_input)

	# Keys pressed in the window (Escape / Enter) are global input: the menu must ignore them while it is open.
	_set_menu_focused(false)
	# A minimized window would otherwise stay minimized in the taskbar when shown again.
	window.mode = Window.MODE_WINDOWED
	window.show()
	_apply_window_scaling(window)
	window.move_to_center()
	window.grab_focus()

func _physics_process(delta: float) -> void:
	super(delta)
	_watch_game_focus(delta)
	if window.visible || !focused:
		valu.modulate.a = 0
		return
	
	_timer += delta * 10
	valu.modulate.a = min((cos(_timer) / 2.5) + 0.6, 1.0)
	valu.remove_theme_color_override(&"font_color")
	_update_text()

var _template: String
func _update_text() -> void:
	var _events: Array[InputEvent] = InputMap.action_get_events(&"ui_accept")
	var _event: String = "enter"
	var _temp: String
	for i in _events:
		if i is InputEventKey:
			_temp = i.as_text().get_slice(' (', 0)
			#if SettingsManager.device_keyboard:
			_event = _temp
			break
		#elif i is InputEventJoypadButton:
		#	_temp = "Joy " + str(i.button_index)
		if _temp: _event = _temp
	
	valu.text = _template % [_event]


func _on_checkbox_toggled(toggled_on: bool) -> void:
	for i in ctrl_buttons:
		i.disabled = !toggled_on


## The game window kept the focus (the player went back to the game): close the reset window
## (and a pending confirmation) so the menu gets the control back instead of staying blocked
## behind the game. Short focus blips (closing the confirmation dialog) are ignored:
## the game window must stay focused for a while while no reset window has the focus.
func _watch_game_focus(delta: float) -> void:
	if !window.visible:
		_game_focus_time = 0.0
		return
	var root: Window = get_tree().root
	var reset_has_focus: bool = window.has_focus() || confirmation_dialog.has_focus() || confirmation_dialog.visible
	reset_has_focus = reset_has_focus || import_confirmation.visible \
		|| (is_instance_valid(_file_dialog) && _file_dialog.visible)
	if reset_has_focus || !root.has_focus() || Time.get_ticks_msec() < _ignore_game_focus_until_msec:
		_game_focus_time = 0.0
		return
	_game_focus_time += delta
	if _game_focus_time < GAME_FOCUS_CLOSE_DELAY:
		return
	_game_focus_time = 0.0
	confirmation_dialog.hide()
	stored_reset_type = ""
	window.hide()


func _on_confirmation_visibility_changed() -> void:
	_ignore_game_focus_until_msec = Time.get_ticks_msec() + 500


func _on_close_btn_pressed() -> void:
	window.hide()
	Thunder.get_tree().root.grab_focus()


func _on_confirmation_dialog_confirmed() -> void:
	window.grab_focus.call_deferred()
	var path: String
	match stored_reset_type:
		"SavePipes":
			for i in ProfileManager.profiles.keys():
				ProfileManager.delete_profile(i)
			ProfileManager.profiles = {}
			SecretsManager.notify("All save profiles deleted")
		"Achievements":
			path = "user://achievements.thss"
			var err := MobileCompat.remove_user_file(path)
			if err != OK:
				SecretsManager.notify_error("File does not exist")
			else:
				SecretsManager.secrets = {}
				SettingsManager.set_tweak("console_enabled", false)
				if Console.is_visible():
					Console.hide()
				SecretsManager.notify("Achievements have been reset")
		"Tweaks":
			path = "user://tweaks.thss"
			var err := MobileCompat.remove_user_file(path)
			if err != OK:
				SecretsManager.notify_error("File does not exist")
			else:
				await get_tree().physics_frame
				SettingsManager.restart_application.call_deferred(false)
		"Settings":
			path = "user://settings.thss"
			var err := MobileCompat.remove_user_file(path)
			if err != OK:
				SecretsManager.notify_error("File does not exist")
			else:
				await get_tree().physics_frame
				SettingsManager.restart_application.call_deferred(false)
		"Minix":
			path = "user://minigames.thss"
			var err := MobileCompat.remove_user_file(path)
			if err != OK:
				SecretsManager.notify_error("File does not exist")
			else:
				SecretsManager.notify("Minix scores have been reset")
		
	stored_reset_type = ""


func _on_confirmation_dialog_canceled() -> void:
	confirmation_dialog.hide()
	window.grab_focus()
	stored_reset_type = ""
	# The OS may hand the focus to the game window first: take it back a few times.
	for delay in [0.05, 0.2]:
		await get_tree().create_timer(delay, true, false, true).timeout
		if window.visible && is_inside_tree():
			window.grab_focus()


func _set_menu_focused(value: bool) -> void:
	var menu: Node = get_parent()
	if is_instance_valid(menu) && "focused" in menu:
		menu.focused = value


## The menu gets the input back only after the key that closed the window has been released for a few frames,
## otherwise the same Escape / Enter press would also act on the tweaks screen.
func _on_window_visibility_changed() -> void:
	if window.visible:
		return
	for i in 3:
		await get_tree().physics_frame
	if !window.visible && is_inside_tree():
		_set_menu_focused(true)
