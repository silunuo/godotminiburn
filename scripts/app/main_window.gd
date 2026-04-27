## MainWindow - Godot MIDI 桌面工具主界面
## 负责: 文件导入、轨道路由、播放控制、WAV 导出和原生辅助模块入口
## 场景结构:
##   MainWindow (Control) <- 挂此脚本
##   └── MidiSampler (Node) <- 运行时动态创建
## 路径: res://scripts/app/main_window.gd
class_name MainWindow
extends Control

const DEMO_LIBRARY_PATH: String = "res://assets/sample_packs/demo/strudel.json"

const INSTRUMENT_OPTIONS: Array[Dictionary] = [
	{ "key": "piano", "label": "钢琴" },
	{ "key": "bass", "label": "贝斯" },
	{ "key": "guitar", "label": "吉他" },
	{ "key": "keys", "label": "键盘" },
	{ "key": "drums", "label": "鼓组" },
	{ "key": "lead", "label": "主音/合成" }
]


# ============================================================
# 基础模块
# ============================================================

## MIDI 文件解析器
var _parser: MidiParser = MidiParser.new()

## 采样库导入器
var _library_importer: SampleLibraryImporter = SampleLibraryImporter.new()

## 播放时钟与调度器
var _transport: MidiTransport = MidiTransport.new()

## 采样播放器
var _sampler: MidiSampler = null

## WAV 导出器
var _wav_exporter: WavExporter = WavExporter.new()

## 原生辅助命令入口
var _native_runner: NativeTaskRunner = NativeTaskRunner.new()


# ============================================================
# 当前数据
# ============================================================

## 当前加载的 MIDI
var _current_song: MidiSongData = null

## 当前加载的采样库缓存
var _current_library: SampleLibraryCache = null

## 当前轨道路由表
var _track_routes: Array[Dictionary] = []


# ============================================================
# UI 引用
# ============================================================

## 顶部按钮
var _open_midi_button: Button
var _import_library_button: Button
var _load_demo_button: Button
var _export_wav_button: Button

## 播放控制
var _play_button: Button
var _pause_button: Button
var _stop_button: Button
var _loop_toggle: CheckBox
var _speed_slider: HSlider
var _speed_value_label: Label
var _position_slider: HSlider
var _time_label: Label

## 信息区
var _status_label: Label
var _library_info_label: Label
var _song_info_text: TextEdit
var _track_list: VBoxContainer

## 原生辅助区
var _audio_input_line: LineEdit
var _native_output_dir_line: LineEdit
var _native_exe_line: LineEdit
var _native_log_text: TextEdit

## 文件对话框
var _midi_dialog: FileDialog
var _library_dialog: FileDialog
var _export_dialog: FileDialog
var _audio_dialog: FileDialog
var _output_dir_dialog: FileDialog

## 避免时间轴滑块在同步时反复 seek
var _syncing_position_slider: bool = false


# ============================================================
# 生命周期
# ============================================================

func _ready() -> void:
	_sampler_bootstrap()
	_build_ui()
	_bind_transport()
	_load_demo_library()
	_refresh_transport_buttons()
	_set_status("先导入 MIDI，或者先检查演示音色。")


func _process(_delta: float) -> void:
	_transport.update()


# ============================================================
# 启动与界面
# ============================================================

## 先把采样播放器挂到场景里，后面的 transport 和导出都依赖它
func _sampler_bootstrap() -> void:
	_sampler = MidiSampler.new()
	_sampler.name = "MidiSampler"
	add_child(_sampler)


## 代码生成主界面，减少首版手动场景接线
func _build_ui() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)

	var background: ColorRect = ColorRect.new()
	background.set_anchors_preset(Control.PRESET_FULL_RECT)
	background.color = Color(0.08, 0.11, 0.12)
	add_child(background)

	var root_margin: MarginContainer = MarginContainer.new()
	root_margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	root_margin.add_theme_constant_override("margin_left", 24)
	root_margin.add_theme_constant_override("margin_right", 24)
	root_margin.add_theme_constant_override("margin_top", 20)
	root_margin.add_theme_constant_override("margin_bottom", 20)
	add_child(root_margin)

	var root_vbox: VBoxContainer = VBoxContainer.new()
	root_vbox.add_theme_constant_override("separation", 12)
	root_margin.add_child(root_vbox)

	root_vbox.add_child(_build_header())
	root_vbox.add_child(_build_file_bar())
	root_vbox.add_child(_build_transport_bar())
	root_vbox.add_child(_build_position_bar())

	_status_label = Label.new()
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	root_vbox.add_child(_status_label)

	var split: HSplitContainer = HSplitContainer.new()
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vbox.add_child(split)

	split.add_child(_build_left_panel())
	split.add_child(_build_right_panel())

	_build_dialogs()


## 标题区
func _build_header() -> VBoxContainer:
	var box: VBoxContainer = VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)

	var title: Label = Label.new()
	title.text = "midireburn"
	title.add_theme_font_size_override("font_size", 30)
	box.add_child(title)

	var subtitle: Label = Label.new()
	subtitle.text = "MIDI 播放、采样映射、实时导出、原生辅助接口"
	subtitle.modulate = Color(0.78, 0.84, 0.86)
	box.add_child(subtitle)
	return box


## 文件导入条
func _build_file_bar() -> HBoxContainer:
	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)

	_open_midi_button = _make_button("打开 MIDI", Callable(self, "_open_midi_dialog"))
	_import_library_button = _make_button("导入采样库", Callable(self, "_open_library_dialog"))
	_load_demo_button = _make_button("载入演示音色", Callable(self, "_load_demo_library"))
	_export_wav_button = _make_button("导出 WAV", Callable(self, "_open_export_dialog"))

	row.add_child(_open_midi_button)
	row.add_child(_import_library_button)
	row.add_child(_load_demo_button)
	row.add_child(_export_wav_button)
	return row


## 播放控制条
func _build_transport_bar() -> HBoxContainer:
	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)

	_play_button = _make_button("播放", Callable(self, "_play_song"))
	_pause_button = _make_button("暂停", Callable(self, "_pause_song"))
	_stop_button = _make_button("停止", Callable(self, "_stop_song"))
	_loop_toggle = CheckBox.new()
	_loop_toggle.text = "循环"
	_loop_toggle.toggled.connect(_on_loop_toggled)

	var speed_label: Label = Label.new()
	speed_label.text = "速度"

	_speed_slider = HSlider.new()
	_speed_slider.min_value = 0.5
	_speed_slider.max_value = 1.5
	_speed_slider.step = 0.05
	_speed_slider.value = 1.0
	_speed_slider.custom_minimum_size = Vector2(180, 0)
	_speed_slider.value_changed.connect(_on_speed_changed)

	_speed_value_label = Label.new()
	_speed_value_label.text = "1.00x"

	row.add_child(_play_button)
	row.add_child(_pause_button)
	row.add_child(_stop_button)
	row.add_child(_loop_toggle)
	row.add_spacer(false)
	row.add_child(speed_label)
	row.add_child(_speed_slider)
	row.add_child(_speed_value_label)
	return row


## 时间轴与时长显示
func _build_position_bar() -> HBoxContainer:
	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)

	_position_slider = HSlider.new()
	_position_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_position_slider.min_value = 0.0
	_position_slider.max_value = 1.0
	_position_slider.step = 0.01
	_position_slider.value_changed.connect(_on_position_slider_changed)

	_time_label = Label.new()
	_time_label.text = "00:00 / 00:00"

	row.add_child(_position_slider)
	row.add_child(_time_label)
	return row


## 左侧信息与轨道路由区
func _build_left_panel() -> PanelContainer:
	var panel: PanelContainer = PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.size_flags_vertical = Control.SIZE_EXPAND_FILL

	var box: VBoxContainer = VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	panel.add_child(box)

	_library_info_label = Label.new()
	_library_info_label.text = "采样库：未加载"
	box.add_child(_library_info_label)

	_song_info_text = TextEdit.new()
	_song_info_text.editable = false
	_song_info_text.custom_minimum_size = Vector2(0, 170)
	_song_info_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(_song_info_text)

	var track_title: Label = Label.new()
	track_title.text = "轨道路由"
	box.add_child(track_title)

	var scroll: ScrollContainer = ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(scroll)

	_track_list = VBoxContainer.new()
	_track_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_track_list.add_theme_constant_override("separation", 8)
	scroll.add_child(_track_list)
	return panel


## 右侧原生辅助接口区
func _build_right_panel() -> PanelContainer:
	var panel: PanelContainer = PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.size_flags_vertical = Control.SIZE_EXPAND_FILL

	var box: VBoxContainer = VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	panel.add_child(box)

	var title: Label = Label.new()
	title.text = "实验接口"
	box.add_child(title)

	var note: Label = Label.new()
	note.text = "这里先接原生辅助命令。当前 C++ 可执行文件还是占位实现。"
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(note)

	_audio_input_line = _make_line_edit("")
	_audio_input_line.placeholder_text = "输入音频路径"
	_native_output_dir_line = _make_line_edit(ProjectSettings.globalize_path("user://native_jobs"))
	_native_exe_line = _make_line_edit(ProjectSettings.globalize_path(NativeTaskRunner.DEFAULT_WINDOWS_CLI))

	box.add_child(_labeled_field("音频文件", _audio_input_line, "选择音频", Callable(self, "_open_audio_dialog")))
	box.add_child(_labeled_field("输出目录", _native_output_dir_line, "选择目录", Callable(self, "_open_output_dir_dialog")))
	box.add_child(_labeled_field("辅助命令", _native_exe_line, "", Callable()))

	var command_row: HBoxContainer = HBoxContainer.new()
	command_row.add_theme_constant_override("separation", 10)
	command_row.add_child(_make_button("分离", Callable(self, "_run_separate")))
	command_row.add_child(_make_button("转谱", Callable(self, "_run_transcribe")))
	box.add_child(command_row)

	_native_log_text = TextEdit.new()
	_native_log_text.editable = false
	_native_log_text.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_native_log_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(_native_log_text)

	return panel


## 构建文件对话框
func _build_dialogs() -> void:
	_midi_dialog = FileDialog.new()
	_midi_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_midi_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_midi_dialog.title = "选择 MIDI 文件"
	_midi_dialog.filters = PackedStringArray(["*.mid ; MIDI 文件", "*.midi ; MIDI 文件"])
	_midi_dialog.file_selected.connect(_on_midi_file_selected)
	add_child(_midi_dialog)

	_library_dialog = FileDialog.new()
	_library_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_library_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_library_dialog.title = "选择采样库清单"
	_library_dialog.filters = PackedStringArray(["*.json ; JSON 文件"])
	_library_dialog.file_selected.connect(_on_library_file_selected)
	add_child(_library_dialog)

	_export_dialog = FileDialog.new()
	_export_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_export_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	_export_dialog.title = "导出 WAV"
	_export_dialog.filters = PackedStringArray(["*.wav ; WAV 文件"])
	_export_dialog.file_selected.connect(_on_export_file_selected)
	add_child(_export_dialog)

	_audio_dialog = FileDialog.new()
	_audio_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_audio_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_audio_dialog.title = "选择音频文件"
	_audio_dialog.filters = PackedStringArray([
		"*.wav ; WAV 文件",
		"*.mp3 ; MP3 文件",
		"*.ogg ; OGG 文件",
		"*.flac ; FLAC 文件"
	])
	_audio_dialog.file_selected.connect(func(path: String) -> void:
		_audio_input_line.text = path
	)
	add_child(_audio_dialog)

	_output_dir_dialog = FileDialog.new()
	_output_dir_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_output_dir_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
	_output_dir_dialog.title = "选择输出目录"
	_output_dir_dialog.dir_selected.connect(func(path: String) -> void:
		_native_output_dir_line.text = path
	)
	add_child(_output_dir_dialog)


# ============================================================
# 文件操作
# ============================================================

## 打开 MIDI 文件对话框
func _open_midi_dialog() -> void:
	_midi_dialog.popup_centered_ratio(0.8)


## 打开采样库对话框
func _open_library_dialog() -> void:
	_library_dialog.popup_centered_ratio(0.8)


## 打开导出路径对话框
func _open_export_dialog() -> void:
	if _current_song == null:
		_set_status("还没有 MIDI，先别导出。")
		return
	_export_dialog.current_file = "%s.wav" % _current_song.source_path.get_file().get_basename()
	_export_dialog.popup_centered_ratio(0.8)


## 打开实验接口里的音频选择器
func _open_audio_dialog() -> void:
	_audio_dialog.popup_centered_ratio(0.8)


## 打开实验接口里的输出目录选择器
func _open_output_dir_dialog() -> void:
	_output_dir_dialog.popup_centered_ratio(0.8)


## MIDI 文件选中后解析并刷新界面
func _on_midi_file_selected(path: String) -> void:
	var song: MidiSongData = _parser.parse_file(path)
	if song == null:
		_set_status("MIDI 解析失败：%s" % path)
		return
	if not song.has_note_events():
		_set_status("这个 MIDI 没有可播放的音符事件。")
		return

	_current_song = song
	_track_routes = _build_default_routes(song)
	_sampler.ensure_route_buses(_track_routes)
	_transport.load_song(song, _track_routes, _sampler)
	_apply_route_audio_state()
	_rebuild_track_rows()
	_refresh_song_info()
	_refresh_transport_buttons()
	_set_status("已加载 MIDI：%s" % path.get_file())


## 采样清单选中后导入缓存
func _on_library_file_selected(path: String) -> void:
	_import_library(path)


## 导出路径选中后开始实时导出
func _on_export_file_selected(path: String) -> void:
	var final_path: String = path
	if final_path.get_extension().to_lower() != "wav":
		final_path += ".wav"
	_export_current_song(final_path)


## 导入演示清单或用户清单
func _import_library(path: String) -> void:
	var result: Dictionary = _library_importer.import_manifest(path)
	if not result.get("ok", false):
		_set_status(str(result.get("error", "采样库导入失败")))
		return

	_current_library = result.get("cache", null)
	_sampler.set_library(_current_library)
	_library_info_label.text = "采样库：%s\n缓存：%s" % [
		_current_library.library_name,
		str(result.get("cache_path", ""))
	]
	_set_status("采样库已导入：%s" % _current_library.library_name)


## 载入项目自带的演示清单
func _load_demo_library() -> void:
	_import_library(DEMO_LIBRARY_PATH)


# ============================================================
# 播放控制
# ============================================================

## 开始播放
func _play_song() -> void:
	if _current_song == null:
		_set_status("先打开一个 MIDI 文件。")
		return
	if _current_library == null:
		_set_status("先导入采样库或先载入演示音色。")
		return
	_transport.play()
	_refresh_transport_buttons()
	_set_status("开始播放。")


## 暂停播放
func _pause_song() -> void:
	_transport.pause()
	_refresh_transport_buttons()
	_set_status("已暂停。")


## 停止播放
func _stop_song() -> void:
	_transport.stop()
	_refresh_transport_buttons()
	_set_status("已停止。")


## 循环开关
func _on_loop_toggled(enabled: bool) -> void:
	_transport.loop_enabled = enabled


## 速度调节
func _on_speed_changed(value: float) -> void:
	_transport.set_speed_scale(value)
	_speed_value_label.text = "%.2fx" % value


## 时间轴拖动时直接 seek
func _on_position_slider_changed(value: float) -> void:
	if _syncing_position_slider or _current_song == null:
		return
	_transport.seek(value)
	_update_time_label(value)


## transport 发回播放头变化后同步滑块和时间
func _on_playhead_changed(seconds: float) -> void:
	_syncing_position_slider = true
	_position_slider.value = seconds
	_syncing_position_slider = false
	_update_time_label(seconds)


## transport 播完后刷新按钮状态
func _on_playback_finished() -> void:
	_refresh_transport_buttons()
	_set_status("播放结束。")


# ============================================================
# 轨道路由
# ============================================================

## 根据 MIDI 轨道内容生成首版默认映射
func _build_default_routes(song: MidiSongData) -> Array[Dictionary]:
	var routes: Array[Dictionary] = []
	for track_index: int in range(song.tracks.size()):
		var track: MidiTrackData = song.tracks[track_index]
		var route: Dictionary = {
			"track_index": track_index,
			"track_name": track.name,
			"instrument_key": _infer_instrument_key(track),
			"bus_name": "MIDI_%02d_%s" % [track_index + 1, _sanitize_name(track.name)],
			"volume_db": 0.0,
			"mute": false,
			"solo": false,
			"note_count": track.note_count
		}
		routes.append(route)
	return routes


## 按轨道重建控制行
func _rebuild_track_rows() -> void:
	for child: Node in _track_list.get_children():
		child.queue_free()

	if _current_song == null:
		return

	for route: Dictionary in _track_routes:
		var track_index: int = int(route.get("track_index", 0))
		var track: MidiTrackData = _current_song.tracks[track_index]

		var panel: PanelContainer = PanelContainer.new()
		_track_list.add_child(panel)

		var row: HBoxContainer = HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		panel.add_child(row)

		var name_label: Label = Label.new()
		name_label.text = "%02d  %s" % [track_index + 1, track.name]
		name_label.custom_minimum_size = Vector2(220, 0)
		row.add_child(name_label)

		var info_label: Label = Label.new()
		info_label.text = "音符 %d" % track.note_count
		info_label.custom_minimum_size = Vector2(70, 0)
		row.add_child(info_label)

		var instrument_option: OptionButton = OptionButton.new()
		instrument_option.custom_minimum_size = Vector2(140, 0)
		var selected_index: int = 0
		for option_index: int in range(INSTRUMENT_OPTIONS.size()):
			var option: Dictionary = INSTRUMENT_OPTIONS[option_index]
			instrument_option.add_item(str(option.get("label", "")))
			instrument_option.set_item_metadata(option_index, str(option.get("key", "")))
			if str(option.get("key", "")) == str(route.get("instrument_key", "")):
				selected_index = option_index
		instrument_option.select(selected_index)
		instrument_option.item_selected.connect(
			Callable(self, "_on_track_instrument_selected").bind(track_index, instrument_option)
		)
		row.add_child(instrument_option)

		var volume_slider: HSlider = HSlider.new()
		volume_slider.min_value = -24.0
		volume_slider.max_value = 6.0
		volume_slider.step = 0.5
		volume_slider.value = float(route.get("volume_db", 0.0))
		volume_slider.custom_minimum_size = Vector2(130, 0)
		volume_slider.value_changed.connect(
			Callable(self, "_on_track_volume_changed").bind(track_index)
		)
		row.add_child(volume_slider)

		var mute_box: CheckBox = CheckBox.new()
		mute_box.text = "静音"
		mute_box.button_pressed = bool(route.get("mute", false))
		mute_box.toggled.connect(Callable(self, "_on_track_mute_toggled").bind(track_index))
		row.add_child(mute_box)

		var solo_box: CheckBox = CheckBox.new()
		solo_box.text = "独奏"
		solo_box.button_pressed = bool(route.get("solo", false))
		solo_box.toggled.connect(Callable(self, "_on_track_solo_toggled").bind(track_index))
		row.add_child(solo_box)


## 乐器映射变更
func _on_track_instrument_selected(selected: int, track_index: int, option: OptionButton) -> void:
	_track_routes[track_index]["instrument_key"] = str(option.get_item_metadata(selected))
	_sync_transport_routes()
	_set_status("轨道 %02d 已切到 %s。" % [track_index + 1, str(option.get_item_text(selected))])


## 音量变更
func _on_track_volume_changed(value: float, track_index: int) -> void:
	_track_routes[track_index]["volume_db"] = value
	_apply_route_audio_state()


## 静音开关
func _on_track_mute_toggled(enabled: bool, track_index: int) -> void:
	_track_routes[track_index]["mute"] = enabled
	_apply_route_audio_state()


## 独奏开关
func _on_track_solo_toggled(enabled: bool, track_index: int) -> void:
	_track_routes[track_index]["solo"] = enabled
	_apply_route_audio_state()


## 把路由同步回 transport 并刷新总线状态
func _sync_transport_routes() -> void:
	_transport.routes = _track_routes.duplicate(true)
	_apply_route_audio_state()


## 根据静音和独奏状态写回 AudioServer
func _apply_route_audio_state() -> void:
	_sampler.ensure_route_buses(_track_routes)
	var has_solo: bool = false
	for route: Dictionary in _track_routes:
		if bool(route.get("solo", false)):
			has_solo = true
			break

	for route: Dictionary in _track_routes:
		var bus_name: StringName = StringName(str(route.get("bus_name", "")))
		var bus_index: int = AudioServer.get_bus_index(bus_name)
		if bus_index == -1:
			continue
		AudioServer.set_bus_volume_db(bus_index, float(route.get("volume_db", 0.0)))
		var muted: bool = bool(route.get("mute", false))
		if has_solo and not bool(route.get("solo", false)):
			muted = true
		AudioServer.set_bus_mute(bus_index, muted)

	_sync_transport_routes_if_needed()


## 避免 transport 还没装歌时频繁复制路由
func _sync_transport_routes_if_needed() -> void:
	if _current_song != null:
		_transport.routes = _track_routes.duplicate(true)


# ============================================================
# 导出与实验接口
# ============================================================

## 运行实时导出
func _export_current_song(output_path: String) -> void:
	if _current_song == null:
		_set_status("还没有 MIDI。")
		return
	if _current_library == null:
		_set_status("还没有采样库。")
		return
	_set_status("开始实时导出 WAV，导出期间会顺着整首歌跑一遍。")
	var result: Dictionary = await _wav_exporter.export_with_transport(_transport, output_path)
	if result.get("ok", false):
		_set_status("WAV 导出完成：%s" % str(result.get("path", "")))
	else:
		_set_status(str(result.get("error", "WAV 导出失败")))
	_refresh_transport_buttons()


## 运行源分离占位命令
func _run_separate() -> void:
	_run_native_command("separate")


## 运行转谱占位命令
func _run_transcribe() -> void:
	_run_native_command("transcribe")


## 统一执行原生命令
func _run_native_command(command: String) -> void:
	var audio_path: String = _audio_input_line.text.strip_edges()
	if audio_path.is_empty():
		_append_native_log("先填音频文件路径。")
		return

	var output_dir: String = _native_output_dir_line.text.strip_edges()
	if output_dir.is_empty():
		output_dir = ProjectSettings.globalize_path("user://native_jobs")
		_native_output_dir_line.text = output_dir

	var executable_path: String = _native_exe_line.text.strip_edges()
	var result: Dictionary = {}
	if command == "separate":
		result = _native_runner.separate(audio_path, output_dir, "", executable_path)
	else:
		result = _native_runner.transcribe(audio_path, output_dir, "", executable_path)

	_append_native_log("[%s] exit=%s\n%s" % [
		command,
		str(result.get("exit_code", -1)),
		str(result.get("output", result.get("error", "")))
	])


# ============================================================
# 信息刷新
# ============================================================

## 连接 transport 信号
func _bind_transport() -> void:
	_transport.playhead_changed.connect(_on_playhead_changed)
	_transport.playback_finished.connect(_on_playback_finished)


## 刷新按钮可用态
func _refresh_transport_buttons() -> void:
	var has_song: bool = _current_song != null
	_play_button.disabled = not has_song
	_pause_button.disabled = not has_song or not _transport.is_playing
	_stop_button.disabled = not has_song
	_export_wav_button.disabled = not has_song
	_position_slider.editable = has_song
	_position_slider.max_value = _current_song.total_seconds if has_song else 1.0
	if not has_song:
		_update_time_label(0.0)


## 刷新曲目信息文本
func _refresh_song_info() -> void:
	if _current_song == null:
		_song_info_text.text = ""
		return

	var lines: PackedStringArray = PackedStringArray()
	lines.append("文件：%s" % _current_song.source_path)
	lines.append("格式：%d" % _current_song.format_type)
	lines.append("轨道数：%d" % _current_song.tracks.size())
	lines.append("TPQ：%d" % _current_song.ticks_per_quarter)
	lines.append("总时长：%s" % _format_seconds(_current_song.total_seconds))
	lines.append("")
	for track: MidiTrackData in _current_song.tracks:
		lines.append(
			"%02d  %s | 音符 %d | %s | 程序 %d" % [
				track.index + 1,
				track.name,
				track.note_count,
				"鼓轨" if track.is_drum_track else "旋律轨",
				track.program_hint
			]
		)
	_song_info_text.text = "\n".join(lines)
	_update_time_label(_transport.playhead_seconds)


## 更新状态栏
func _set_status(message: String) -> void:
	_status_label.text = "状态：%s" % message


## 追加实验接口日志
func _append_native_log(message: String) -> void:
	if _native_log_text.text.is_empty():
		_native_log_text.text = message
	else:
		_native_log_text.text += "\n\n" + message
	_native_log_text.scroll_vertical = _native_log_text.get_line_count()


## 更新时间标签
func _update_time_label(current_seconds: float) -> void:
	var total_seconds: float = _current_song.total_seconds if _current_song != null else 0.0
	_time_label.text = "%s / %s" % [
		_format_seconds(current_seconds),
		_format_seconds(total_seconds)
	]


# ============================================================
# 规则与辅助
# ============================================================

## 根据节目号和鼓轨信息推一个默认乐器
func _infer_instrument_key(track: MidiTrackData) -> String:
	if track.is_drum_track:
		return "drums"

	var program: int = track.program_hint
	if program >= 32 and program <= 39:
		return "bass"
	if program >= 24 and program <= 31:
		return "guitar"
	if program >= 16 and program <= 23:
		return "keys"
	if program >= 80 and program <= 103:
		return "lead"
	return "piano"


## 生成可读但稳的总线名
func _sanitize_name(value: String) -> String:
	var out: String = ""
	for index: int in range(value.length()):
		var code_point: int = value.unicode_at(index)
		var is_ascii_letter: bool = (code_point >= 65 and code_point <= 90) or (code_point >= 97 and code_point <= 122)
		var is_digit: bool = code_point >= 48 and code_point <= 57
		if is_ascii_letter or is_digit:
			out += char(code_point)
		else:
			out += "_"
	while out.contains("__"):
		out = out.replace("__", "_")
	out = out.trim_prefix("_").trim_suffix("_")
	if out.is_empty():
		out = "track"
	return out.left(16)


## 秒数格式化成 `mm:ss`
func _format_seconds(seconds: float) -> String:
	var total: int = max(int(round(seconds)), 0)
	var minutes: int = total / 60
	var remaining: int = total % 60
	return "%02d:%02d" % [minutes, remaining]


## 创建通用按钮
func _make_button(text_value: String, callback: Callable) -> Button:
	var button: Button = Button.new()
	button.text = text_value
	if callback.is_valid():
		button.pressed.connect(callback)
	return button


## 创建通用输入框
func _make_line_edit(default_text: String) -> LineEdit:
	var line_edit: LineEdit = LineEdit.new()
	line_edit.text = default_text
	line_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return line_edit


## 生成一行带标题和可选按钮的字段
func _labeled_field(title: String, field: LineEdit, button_text: String, callback: Callable) -> VBoxContainer:
	var box: VBoxContainer = VBoxContainer.new()
	var label: Label = Label.new()
	label.text = title
	box.add_child(label)

	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	row.add_child(field)
	if not button_text.is_empty() and callback.is_valid():
		row.add_child(_make_button(button_text, callback))
	box.add_child(row)
	return box
