## MainWindow - Godot MIDI 桌面工具主界面
## 负责: 文件导入、轨道路由、播放控制、WAV 导出、原生任务面板和结果导入
## 场景结构:
##   MainWindow (Control) <- 挂此脚本
##   ├── MidiSampler (Node) <- 运行时动态创建
##   ├── PreviewPlayer (AudioStreamPlayer) <- 试听 stem 用
##   └── NativeTaskService (Node) <- 原生任务轮询服务
## 路径: res://scripts/app/main_window.gd
class_name MainWindow
extends Control

const DEMO_LIBRARY_PATH: String = "res://assets/sample_packs/demo/strudel.json"

const DEFAULT_INSTRUMENT_OPTIONS: Array[Dictionary] = [
	{ "key": "piano", "label": "钢琴" },
	{ "key": "bass", "label": "贝斯" },
	{ "key": "guitar", "label": "吉他" },
	{ "key": "keys", "label": "键盘" },
	{ "key": "drums", "label": "鼓组" },
	{ "key": "lead", "label": "主音" }
]

const STEM_HINT_TO_INSTRUMENT: Dictionary = {
	"drums": "drums",
	"drum": "drums",
	"percussion": "drums",
	"bass": "bass",
	"guitar": "guitar",
	"keys": "keys",
	"keyboard": "keys",
	"piano": "piano",
	"vocals": "lead",
	"vocal": "lead",
	"voice": "lead",
	"lead": "lead",
	"other": "piano"
}


# ============================================================
# 服务层
# ============================================================

## 最近使用状态存档
var _settings_store: AppSettingsStore = AppSettingsStore.new()

## MIDI 适配加载器，优先试插件，失败再走内置解析
var _midi_loader: MidiLoader = MidiLoader.new()

## 采样库导入器
var _library_importer: SampleLibraryImporter = SampleLibraryImporter.new()

## 结果清单服务，专门整理原生任务回来的 manifest
var _result_manifest_service: ResultManifestService = ResultManifestService.new()

## 播放时钟与调度器
var _transport: MidiTransport = MidiTransport.new()

## WAV 导出器
var _wav_exporter: WavExporter = WavExporter.new()

## 原生命令构建器
var _native_runner: NativeTaskRunner = NativeTaskRunner.new()

## 原生任务轮询服务
var _task_service: NativeTaskService = null

## 采样播放器
var _sampler: MidiSampler = null

## 结果 stem 试听播放器
var _preview_player: AudioStreamPlayer = null


# ============================================================
# 当前数据
# ============================================================

## 当前加载的 MIDI
var _current_song: MidiSongData = null

## 当前采样库缓存
var _current_library: SampleLibraryCache = null

## 当前轨道路由表
var _track_routes: Array[Dictionary] = []

## 最近一次任务结果 manifest
var _last_result_manifest: Dictionary = {}

## 最近一次任务结果里的 stem 列表
var _last_result_stems: Array[Dictionary] = []

## 最近一次任务结果里的 MIDI 轨列表
var _last_result_tracks: Array[Dictionary] = []

## 最近一次结果对应的 manifest 路径
var _last_result_manifest_path: String = ""

## 当前正在跑的任务 ID
var _active_task_id: String = ""

## 当前正在跑的任务输出目录
var _active_task_output_dir: String = ""

## 最近一次结果输出目录
var _last_result_output_dir: String = ""

## 避免时间轴滑块同步时反复 seek
var _syncing_position_slider: bool = false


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
var _backend_label: Label
var _library_info_label: Label
var _song_info_text: TextEdit
var _track_list: VBoxContainer

## 任务区
var _audio_input_line: LineEdit
var _native_output_dir_line: LineEdit
var _native_exe_line: LineEdit
var _native_config_line: LineEdit
var _config_preset_row: HBoxContainer
var _task_status_label: Label
var _task_progress_bar: ProgressBar
var _native_log_text: TextEdit

## 结果区
var _result_summary_label: Label
var _result_apply_button: Button
var _result_preview_button: Button
var _result_open_dir_button: Button
var _result_open_manifest_button: Button
var _result_load_button: Button
var _result_list: VBoxContainer

## 文件对话框
var _midi_dialog: FileDialog
var _library_dialog: FileDialog
var _export_dialog: FileDialog
var _audio_dialog: FileDialog
var _output_dir_dialog: FileDialog
var _exe_dialog: FileDialog
var _config_dialog: FileDialog
var _result_manifest_dialog: FileDialog


# ============================================================
# 生命周期
# ============================================================

func _ready() -> void:
	_bootstrap_runtime_nodes()
	_build_ui()
	_bind_transport()
	_bind_task_service()
	_restore_saved_state()
	_refresh_transport_buttons()
	_rebuild_result_rows()
	_set_status("先导入 MIDI，或者先跑音频任务。")


func _process(_delta: float) -> void:
	_transport.update()


# ============================================================
# 启动
# ============================================================

## 先把运行时节点挂到场景里，后面的播放和任务都靠这些节点跑
func _bootstrap_runtime_nodes() -> void:
	_sampler = MidiSampler.new()
	_sampler.name = "MidiSampler"
	add_child(_sampler)

	_preview_player = AudioStreamPlayer.new()
	_preview_player.name = "PreviewPlayer"
	add_child(_preview_player)

	_task_service = NativeTaskService.new()
	_task_service.name = "NativeTaskService"
	_task_service.runner = _native_runner
	add_child(_task_service)


## 读取最近使用状态，尽量把上次现场还原回来
func _restore_saved_state() -> void:
	_native_output_dir_line.text = _settings_store.get_native_output_root()
	if _native_output_dir_line.text.is_empty():
		_native_output_dir_line.text = _native_runner.default_output_root()

	_native_exe_line.text = _settings_store.get_native_executable()
	if _native_exe_line.text.is_empty():
		_native_exe_line.text = _native_runner.resolve_executable_path()

	_native_config_line.text = _settings_store.get_native_config_path()
	if _native_config_line.text.is_empty():
		var default_config_path: String = _native_runner.default_config_dir().path_join("pipeline_default.json")
		if FileAccess.file_exists(default_config_path):
			_native_config_line.text = default_config_path
	_audio_input_line.text = _settings_store.get_last_audio_input()
	_last_result_output_dir = _settings_store.get_last_result_dir()

	var library_path: String = _settings_store.get_recent_library()
	var library_loaded: bool = false
	if not library_path.is_empty() and FileAccess.file_exists(library_path):
		library_loaded = _import_library(library_path)
	if not library_loaded:
		_load_demo_library()

	var midi_path: String = _settings_store.get_recent_midi()
	if not midi_path.is_empty() and FileAccess.file_exists(midi_path):
		_load_song_from_path(midi_path)

	_update_backend_label()
	_restore_last_result_manifest()


## 如果上次任务目录里还有 manifest，就直接挂回结果面板，回来接着看
func _restore_last_result_manifest() -> void:
	if _last_result_output_dir.is_empty():
		return

	var manifest: Dictionary = _native_runner.read_manifest(_last_result_output_dir)
	if manifest.is_empty():
		return
	_apply_result_manifest(manifest, _last_result_output_dir, _native_runner.resolve_manifest_path(_last_result_output_dir))


# ============================================================
# 界面
# ============================================================

## 代码生成主界面，省掉首版场景手工接线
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
	subtitle.text = "MIDI 播放、采样映射、实时导出、离线音频转多轨 MIDI"
	subtitle.modulate = Color(0.78, 0.84, 0.86)
	box.add_child(subtitle)
	return box


## 文件操作栏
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


## 播放控制栏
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


## 时间轴和时长显示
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


## 左侧信息和轨道路由区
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

	_backend_label = Label.new()
	_backend_label.text = "MIDI 后端：内置解析器"
	box.add_child(_backend_label)

	_song_info_text = TextEdit.new()
	_song_info_text.editable = false
	_song_info_text.custom_minimum_size = Vector2(0, 190)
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


## 右侧任务和结果区
func _build_right_panel() -> PanelContainer:
	var panel: PanelContainer = PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.size_flags_vertical = Control.SIZE_EXPAND_FILL

	var box: VBoxContainer = VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	panel.add_child(box)

	var title: Label = Label.new()
	title.text = "任务面板"
	box.add_child(title)

	var note: Label = Label.new()
	note.text = "这里负责 doctor、分离、转谱和整条 pipeline。任务完成后会把结果清单挂到下面。"
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(note)

	_audio_input_line = _make_line_edit("")
	_audio_input_line.placeholder_text = "输入音频路径"
	_native_output_dir_line = _make_line_edit(_native_runner.default_output_root())
	_native_exe_line = _make_line_edit(_native_runner.resolve_executable_path())
	_native_config_line = _make_line_edit("")
	_native_config_line.placeholder_text = "可选配置文件路径"

	box.add_child(_labeled_field("音频文件", _audio_input_line, "选择音频", Callable(self, "_open_audio_dialog")))
	box.add_child(_labeled_field("输出目录", _native_output_dir_line, "选择目录", Callable(self, "_open_output_dir_dialog")))
	box.add_child(_labeled_field("辅助命令", _native_exe_line, "选择 EXE", Callable(self, "_open_exe_dialog")))
	box.add_child(_labeled_field("任务配置", _native_config_line, "选择配置", Callable(self, "_open_config_dialog")))
	box.add_child(_build_config_preset_box())

	var command_row: HBoxContainer = HBoxContainer.new()
	command_row.add_theme_constant_override("separation", 10)
	command_row.add_child(_make_button("Doctor", Callable(self, "_run_doctor")))
	command_row.add_child(_make_button("Separate", Callable(self, "_run_separate")))
	command_row.add_child(_make_button("Transcribe", Callable(self, "_run_transcribe")))
	command_row.add_child(_make_button("Pipeline", Callable(self, "_run_pipeline")))
	box.add_child(command_row)

	_task_status_label = Label.new()
	_task_status_label.text = "任务状态：空闲"
	box.add_child(_task_status_label)

	_task_progress_bar = ProgressBar.new()
	_task_progress_bar.min_value = 0.0
	_task_progress_bar.max_value = 100.0
	_task_progress_bar.value = 0.0
	box.add_child(_task_progress_bar)

	_native_log_text = TextEdit.new()
	_native_log_text.editable = false
	_native_log_text.custom_minimum_size = Vector2(0, 160)
	box.add_child(_native_log_text)

	var result_title: Label = Label.new()
	result_title.text = "结果导入"
	box.add_child(result_title)

	_result_summary_label = Label.new()
	_result_summary_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_result_summary_label.text = "还没有任务结果"
	box.add_child(_result_summary_label)

	var result_action_row: HBoxContainer = HBoxContainer.new()
	result_action_row.add_theme_constant_override("separation", 10)
	_result_load_button = _make_button("载入结果", Callable(self, "_open_result_manifest_dialog"))
	_result_apply_button = _make_button("导入合并 MIDI", Callable(self, "_apply_result_merged_midi"))
	_result_preview_button = _make_button("试听总混", Callable(self, "_preview_result_merged_midi"))
	_result_open_dir_button = _make_button("打开结果目录", Callable(self, "_open_last_result_dir"))
	_result_open_manifest_button = _make_button("打开 manifest", Callable(self, "_open_last_result_manifest"))
	result_action_row.add_child(_result_load_button)
	result_action_row.add_child(_result_apply_button)
	result_action_row.add_child(_result_preview_button)
	result_action_row.add_child(_result_open_dir_button)
	result_action_row.add_child(_result_open_manifest_button)
	box.add_child(result_action_row)

	var result_scroll: ScrollContainer = ScrollContainer.new()
	result_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	result_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(result_scroll)

	_result_list = VBoxContainer.new()
	_result_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_result_list.add_theme_constant_override("separation", 8)
	result_scroll.add_child(_result_list)
	return panel


## 配置预设按钮区，常用 JSON 放这里点一下就能切过去
func _build_config_preset_box() -> VBoxContainer:
	var box: VBoxContainer = VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)

	var label: Label = Label.new()
	label.text = "配置预设"
	box.add_child(label)

	_config_preset_row = HBoxContainer.new()
	_config_preset_row.add_theme_constant_override("separation", 8)
	box.add_child(_config_preset_row)

	_rebuild_config_preset_buttons()
	return box


## 文件对话框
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
		_settings_store.set_last_audio_input(path)
	)
	add_child(_audio_dialog)

	_output_dir_dialog = FileDialog.new()
	_output_dir_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_output_dir_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
	_output_dir_dialog.title = "选择输出目录"
	_output_dir_dialog.dir_selected.connect(func(path: String) -> void:
		_native_output_dir_line.text = path
		_settings_store.set_native_output_root(path)
	)
	add_child(_output_dir_dialog)

	_exe_dialog = FileDialog.new()
	_exe_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_exe_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_exe_dialog.title = "选择原生命令文件"
	_exe_dialog.filters = PackedStringArray(["*.exe ; 可执行文件"])
	_exe_dialog.file_selected.connect(func(path: String) -> void:
		_native_exe_line.text = path
		_settings_store.set_native_executable(path)
	)
	add_child(_exe_dialog)

	_config_dialog = FileDialog.new()
	_config_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_config_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_config_dialog.title = "选择任务配置文件"
	_config_dialog.filters = PackedStringArray(["*.json ; JSON 文件"])
	_config_dialog.file_selected.connect(func(path: String) -> void:
		_native_config_line.text = path
		_settings_store.set_native_config_path(path)
	)
	add_child(_config_dialog)

	_result_manifest_dialog = FileDialog.new()
	_result_manifest_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_result_manifest_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_result_manifest_dialog.title = "选择结果 manifest"
	_result_manifest_dialog.filters = PackedStringArray(["manifest.json ; 任务结果", "*.json ; JSON 文件"])
	_result_manifest_dialog.file_selected.connect(_on_result_manifest_selected)
	add_child(_result_manifest_dialog)


# ============================================================
# 文件操作
# ============================================================

## 打开 MIDI 对话框
func _open_midi_dialog() -> void:
	_midi_dialog.popup_centered_ratio(0.8)


## 打开采样库对话框
func _open_library_dialog() -> void:
	_library_dialog.popup_centered_ratio(0.8)


## 打开导出对话框
func _open_export_dialog() -> void:
	if _current_song == null:
		_set_status("还没有 MIDI，先别导出。")
		return
	var export_dir: String = _settings_store.get_export_dir()
	if not export_dir.is_empty():
		_export_dialog.current_dir = export_dir
	_export_dialog.current_file = "%s.wav" % _current_song.source_path.get_file().get_basename()
	_export_dialog.popup_centered_ratio(0.8)


## 打开音频选择器
func _open_audio_dialog() -> void:
	_audio_dialog.popup_centered_ratio(0.8)


## 打开输出目录选择器
func _open_output_dir_dialog() -> void:
	_output_dir_dialog.popup_centered_ratio(0.8)


## 打开原生命令选择器
func _open_exe_dialog() -> void:
	_exe_dialog.popup_centered_ratio(0.8)


## 打开配置文件选择器
func _open_config_dialog() -> void:
	var config_path: String = _native_config_line.text.strip_edges()
	if not config_path.is_empty() and FileAccess.file_exists(config_path):
		_config_dialog.current_dir = config_path.get_base_dir()
	else:
		var config_dir: String = _native_runner.default_config_dir()
		if DirAccess.dir_exists_absolute(config_dir):
			_config_dialog.current_dir = config_dir
	_config_dialog.popup_centered_ratio(0.8)


## 刷新配置预设按钮，让新加进目录的 JSON 也能立刻点到
func _rebuild_config_preset_buttons() -> void:
	if _config_preset_row == null:
		return

	for child: Node in _config_preset_row.get_children():
		child.queue_free()

	var config_items: Array[Dictionary] = _native_runner.list_default_configs()
	if config_items.is_empty():
		var empty_label: Label = Label.new()
		empty_label.text = "没有预设"
		_config_preset_row.add_child(empty_label)
		return

	for config_info: Dictionary in config_items:
		var config_path: String = str(config_info.get("path", ""))
		var config_label: String = str(config_info.get("label", config_path.get_file().get_basename()))
		_config_preset_row.add_child(
			_make_button(config_label, Callable(self, "_apply_config_preset").bind(config_path))
		)
	_config_preset_row.add_child(_make_button("清空", Callable(self, "_clear_config_preset")))


## 直接套用一个预设配置文件
func _apply_config_preset(path: String) -> void:
	_native_config_line.text = path
	_settings_store.set_native_config_path(path)


## 把任务配置清空，回到命令默认值
func _clear_config_preset() -> void:
	_native_config_line.text = ""
	_settings_store.set_native_config_path("")


## 打开结果 manifest 选择器，方便把历史任务结果重新挂回界面
func _open_result_manifest_dialog() -> void:
	if not _last_result_output_dir.is_empty() and DirAccess.dir_exists_absolute(_last_result_output_dir):
		_result_manifest_dialog.current_dir = _last_result_output_dir
	else:
		var output_root: String = _native_output_dir_line.text.strip_edges()
		if output_root.is_empty():
			output_root = _native_runner.default_output_root()
		if DirAccess.dir_exists_absolute(output_root):
			_result_manifest_dialog.current_dir = output_root
	_result_manifest_dialog.current_file = "manifest.json"
	_result_manifest_dialog.popup_centered_ratio(0.8)


## MIDI 文件选中后加载
func _on_midi_file_selected(path: String) -> void:
	_load_song_from_path(path)


## 采样库清单选中后导入
func _on_library_file_selected(path: String) -> void:
	_import_library(path)


## 导出路径选中后开始导出
func _on_export_file_selected(path: String) -> void:
	var final_path: String = path
	if final_path.get_extension().to_lower() != "wav":
		final_path += ".wav"
	_export_current_song(final_path)


## 载入 MIDI 并刷新整个播放层
func _load_song_from_path(path: String) -> bool:
	var song: MidiSongData = _midi_loader.load_song(path)
	_update_backend_label()
	if song == null:
		_set_status("MIDI 解析失败：%s" % path)
		return false
	if not song.has_note_events():
		_set_status("这个 MIDI 没有可播放的音符事件。")
		return false

	_current_song = song
	_track_routes = _build_initial_routes(song)
	_sampler.ensure_route_buses(_track_routes)
	_transport.load_song(song, _track_routes, _sampler)
	_apply_route_audio_state()
	_rebuild_track_rows()
	_refresh_song_info()
	_refresh_transport_buttons()
	_settings_store.set_recent_midi(path)
	_set_status("已加载 MIDI：%s" % path.get_file())
	return true


## 导入采样库并刷新路由下拉框
func _import_library(path: String) -> bool:
	var result: Dictionary = _library_importer.import_manifest(path)
	if not bool(result.get("ok", false)):
		_set_status(str(result.get("error", "采样库导入失败")))
		return false

	_current_library = result.get("cache", null)
	_sampler.set_library(_current_library)
	_library_info_label.text = "采样库：%s\n缓存：%s" % [
		_current_library.library_name,
		str(result.get("cache_path", ""))
	]
	_settings_store.set_recent_library(path)
	_normalize_route_instruments()
	_rebuild_track_rows()
	_apply_route_audio_state()
	_refresh_transport_buttons()
	_set_status("采样库已导入：%s" % _current_library.library_name)
	return true


## 载入项目自带演示采样库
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
		_set_status("先导入采样库，或者先载入演示音色。")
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


## transport 回调播放头变化后同步滑块和时间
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

## 先按默认规则建路由，再尝试套回上次缓存
func _build_initial_routes(song: MidiSongData) -> Array[Dictionary]:
	var routes: Array[Dictionary] = _build_default_routes(song)
	var cached_routes: Array[Dictionary] = _settings_store.get_routes_for_song(song.source_path)
	if cached_routes.size() == routes.size():
		for route_index: int in range(routes.size()):
			var cached_route: Dictionary = cached_routes[route_index]
			routes[route_index]["instrument_key"] = _resolve_instrument_key_from_hint(
				str(cached_route.get("instrument_key", routes[route_index]["instrument_key"]))
			)
			routes[route_index]["volume_db"] = float(cached_route.get("volume_db", 0.0))
			routes[route_index]["mute"] = bool(cached_route.get("mute", false))
			routes[route_index]["solo"] = bool(cached_route.get("solo", false))
	return routes


## 根据 MIDI 轨道内容生成默认映射
func _build_default_routes(song: MidiSongData) -> Array[Dictionary]:
	var routes: Array[Dictionary] = []
	for track_index: int in range(song.tracks.size()):
		var track: MidiTrackData = song.tracks[track_index]
		routes.append({
			"track_index": track_index,
			"track_name": track.name,
			"instrument_key": _resolve_instrument_key_from_hint(_infer_instrument_key(track)),
			"bus_name": "MIDI_%02d_%s" % [track_index + 1, _sanitize_name(track.name)],
			"volume_db": 0.0,
			"mute": false,
			"solo": false,
			"note_count": track.note_count
		})
	return routes


## 导入新采样库后，把现有乐器键压到当前可用范围里
func _normalize_route_instruments() -> void:
	for route_index: int in range(_track_routes.size()):
		_track_routes[route_index]["instrument_key"] = _resolve_instrument_key_from_hint(
			str(_track_routes[route_index].get("instrument_key", "piano"))
		)
	_persist_current_routes()


## 轨道行重建
func _rebuild_track_rows() -> void:
	for child: Node in _track_list.get_children():
		child.queue_free()

	if _current_song == null:
		return

	var instrument_options: Array[Dictionary] = _get_instrument_options()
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
		name_label.custom_minimum_size = Vector2(180, 0)
		row.add_child(name_label)

		var info_label: Label = Label.new()
		info_label.text = "音符 %d" % track.note_count
		info_label.custom_minimum_size = Vector2(70, 0)
		row.add_child(info_label)

		var instrument_option: OptionButton = OptionButton.new()
		instrument_option.custom_minimum_size = Vector2(150, 0)
		var selected_index: int = 0
		for option_index: int in range(instrument_options.size()):
			var option: Dictionary = instrument_options[option_index]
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
		volume_slider.custom_minimum_size = Vector2(120, 0)
		volume_slider.value_changed.connect(Callable(self, "_on_track_volume_changed").bind(track_index))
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
	_persist_current_routes()
	_set_status("轨道 %02d 已切到 %s。" % [track_index + 1, option.get_item_text(selected)])


## 音量变更
func _on_track_volume_changed(value: float, track_index: int) -> void:
	_track_routes[track_index]["volume_db"] = value
	_apply_route_audio_state()
	_persist_current_routes()


## 静音开关
func _on_track_mute_toggled(enabled: bool, track_index: int) -> void:
	_track_routes[track_index]["mute"] = enabled
	_apply_route_audio_state()
	_persist_current_routes()


## 独奏开关
func _on_track_solo_toggled(enabled: bool, track_index: int) -> void:
	_track_routes[track_index]["solo"] = enabled
	_apply_route_audio_state()
	_persist_current_routes()


## 把路由同步回 transport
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

	if _current_song != null:
		_transport.routes = _track_routes.duplicate(true)


## 把当前路由写回设置缓存
func _persist_current_routes() -> void:
	if _current_song == null:
		return
	_settings_store.set_routes_for_song(_current_song.source_path, _track_routes)


# ============================================================
# 导出和原生任务
# ============================================================

## 运行实时导出
func _export_current_song(output_path: String) -> void:
	if _current_song == null:
		_set_status("还没有 MIDI。")
		return
	if _current_library == null:
		_set_status("还没有采样库。")
		return

	_settings_store.set_export_dir(output_path.get_base_dir())
	_set_status("开始实时导出 WAV，导出期间会把整首歌跑一遍。")
	var result: Dictionary = await _wav_exporter.export_with_transport(_transport, output_path)
	if bool(result.get("ok", false)):
		_set_status("WAV 导出完成：%s" % str(result.get("path", "")))
	else:
		_set_status(str(result.get("error", "WAV 导出失败")))
	_refresh_transport_buttons()


## 手动挑一个 manifest，把历史结果重新读进结果面板
func _on_result_manifest_selected(path: String) -> void:
	_load_result_manifest_from_path(path)


## 跑 doctor
func _run_doctor() -> void:
	_run_native_command("doctor")


## 跑分离
func _run_separate() -> void:
	_run_native_command("separate")


## 跑转谱
func _run_transcribe() -> void:
	_run_native_command("transcribe")


## 跑整条 pipeline
func _run_pipeline() -> void:
	_run_native_command("pipeline")


## 统一启动原生任务
func _run_native_command(command: String, audio_override: String = "") -> void:
	var audio_path: String = audio_override.strip_edges()
	if audio_path.is_empty():
		audio_path = _audio_input_line.text.strip_edges()

	if command != "doctor" and audio_path.is_empty():
		_append_native_log("先填音频文件路径。")
		return

	var output_root: String = _native_output_dir_line.text.strip_edges()
	if output_root.is_empty():
		output_root = _native_runner.default_output_root()
		_native_output_dir_line.text = output_root

	var executable_path: String = _native_exe_line.text.strip_edges()
	var config_path: String = _native_config_line.text.strip_edges()
	if not audio_path.is_empty():
		_settings_store.set_last_audio_input(audio_path)
	_settings_store.set_native_output_root(output_root)
	_settings_store.set_native_executable(executable_path)
	_settings_store.set_native_config_path(config_path)

	var result: Dictionary = _task_service.start_command(
		command,
		audio_path,
		output_root,
		config_path,
		executable_path
	)
	if not bool(result.get("ok", false)):
		_set_task_status("启动失败：%s" % str(result.get("error", "")))
		return

	_active_task_id = str(result.get("task_id", ""))
	_active_task_output_dir = str(result.get("output_dir", ""))
	_task_progress_bar.value = 0.0
	_set_task_status("任务已启动：%s" % command)
	_append_native_log("[%s] output=%s config=%s" % [
		command,
		_active_task_output_dir,
		config_path if not config_path.is_empty() else "(none)"
	])


## 从某个 stem 继续跑转谱
func _run_transcribe_for_stem(audio_path: String) -> void:
	_audio_input_line.text = audio_path
	_run_native_command("transcribe", audio_path)


# ============================================================
# 任务结果
# ============================================================

## 读一个现成的 manifest 文件，用来恢复历史任务结果
func _load_result_manifest_from_path(path: String) -> void:
	var manifest: Dictionary = _native_runner.read_manifest_file(path)
	if manifest.is_empty():
		_set_status("结果 manifest 读取失败。")
		return
	_apply_result_manifest(manifest, path.get_base_dir(), path)
	_set_status("已载入历史任务结果。")


## 统一写入当前结果状态；任务完成、任务失败和手动回读都走这一条
func _apply_result_manifest(
	manifest: Dictionary,
	fallback_output_dir: String = "",
	manifest_source_path: String = ""
) -> void:
	_last_result_manifest = manifest.duplicate(true)
	_last_result_output_dir = _resolve_result_output_dir(_last_result_manifest, fallback_output_dir)
	_last_result_manifest_path = manifest_source_path.strip_edges()
	if _last_result_manifest_path.is_empty() and not _last_result_output_dir.is_empty():
		_last_result_manifest_path = _native_runner.resolve_manifest_path(_last_result_output_dir)
	_settings_store.set_last_result_dir(_last_result_output_dir)
	_last_result_stems = _collect_manifest_stems(_last_result_manifest)
	_last_result_tracks = _collect_manifest_tracks(_last_result_manifest)

	var input_audio_path: String = str(_last_result_manifest.get("input_audio", ""))
	if not input_audio_path.is_empty():
		_audio_input_line.text = input_audio_path
		_settings_store.set_last_audio_input(input_audio_path)

	var config_path: String = str(_last_result_manifest.get("config_path", ""))
	if not config_path.is_empty():
		_native_config_line.text = config_path
		_settings_store.set_native_config_path(config_path)
	_rebuild_result_rows()


## 导入最近一次结果里的合并 MIDI
func _apply_result_merged_midi() -> void:
	var merged_midi_path: String = _get_merged_midi_path(_last_result_manifest)
	if merged_midi_path.is_empty():
		_set_status("结果里没有合并 MIDI。")
		return
	if _load_song_from_path(merged_midi_path):
		_apply_manifest_route_hints(_last_result_manifest)
		_set_status("已导入结果里的合并 MIDI。")


## 导入结果并直接开始试听
func _preview_result_merged_midi() -> void:
	var merged_midi_path: String = _get_merged_midi_path(_last_result_manifest)
	if merged_midi_path.is_empty():
		_set_status("结果里没有合并 MIDI。")
		return
	if _load_song_from_path(merged_midi_path):
		_apply_manifest_route_hints(_last_result_manifest)
		_play_song()


## 打开最近一次结果目录
func _open_last_result_dir() -> void:
	if _last_result_output_dir.is_empty():
		_set_status("还没有结果目录。")
		return
	_open_path_in_shell(_last_result_output_dir, "结果目录")


## 打开最近一次结果对应的 manifest 文件
func _open_last_result_manifest() -> void:
	if _last_result_manifest_path.is_empty():
		_set_status("还没有 manifest。")
		return
	_open_path_in_shell(_last_result_manifest_path, "manifest")


## 打开某个结果文件或目录
func _open_path_in_shell(path: String, label: String = "路径") -> void:
	if path.is_empty():
		_set_status("%s 为空。" % label)
		return
	var open_error: Error = _native_runner.open_in_shell(path)
	if open_error != OK:
		_set_status("%s 打开失败。" % label)


## 试听某个分离 stem
func _preview_stem_audio(path: String) -> void:
	if not FileAccess.file_exists(path):
		_set_status("stem 音频不存在：%s" % path)
		return
	if path.get_extension().to_lower() != "wav":
		_set_status("首版试听先只支持 WAV。")
		return

	var stream: AudioStreamWAV = AudioStreamWAV.load_from_file(path)
	if stream == null:
		_set_status("stem 音频载入失败。")
		return

	_preview_player.stop()
	_preview_player.stream = stream
	_preview_player.play()
	_set_status("开始试听 stem：%s" % path.get_file())


## 导入某条结果 MIDI
func _import_result_track_midi(path: String, instrument_hint: String) -> void:
	if _load_song_from_path(path):
		for route_index: int in range(_track_routes.size()):
			_track_routes[route_index]["instrument_key"] = _resolve_instrument_key_from_hint(instrument_hint)
		_rebuild_track_rows()
		_sync_transport_routes()
		_persist_current_routes()
		_set_status("已导入结果轨 MIDI。")


## 重建结果列表
func _rebuild_result_rows() -> void:
	for child: Node in _result_list.get_children():
		child.queue_free()

	var merged_midi_path: String = _get_merged_midi_path(_last_result_manifest)
	_result_apply_button.disabled = merged_midi_path.is_empty()
	_result_preview_button.disabled = merged_midi_path.is_empty()
	_result_open_dir_button.disabled = _last_result_output_dir.is_empty()
	_result_open_manifest_button.disabled = _last_result_manifest_path.is_empty()

	if _last_result_manifest.is_empty():
		_result_open_manifest_button.disabled = true
		_result_summary_label.text = "还没有任务结果"
		return

	_result_summary_label.text = _result_manifest_service.build_summary(
		_last_result_manifest,
		_last_result_output_dir,
		_last_result_stems,
		_last_result_tracks
	)

	var doctor_rows: Array[Dictionary] = _result_manifest_service.collect_doctor_rows(_last_result_manifest)
	if not doctor_rows.is_empty():
		var doctor_title: Label = Label.new()
		doctor_title.text = "诊断结果"
		_result_list.add_child(doctor_title)
		for doctor_info: Dictionary in doctor_rows:
			_result_list.add_child(_build_doctor_row(doctor_info))

	if not _last_result_stems.is_empty():
		var stem_title: Label = Label.new()
		stem_title.text = "Stem 列表"
		_result_list.add_child(stem_title)
		for stem_info: Dictionary in _last_result_stems:
			_result_list.add_child(_build_stem_row(stem_info))

	if not _last_result_tracks.is_empty():
		var track_title: Label = Label.new()
		track_title.text = "MIDI 轨列表"
		_result_list.add_child(track_title)
		for track_info: Dictionary in _last_result_tracks:
			_result_list.add_child(_build_result_track_row(track_info))


## 构建 stem 行
func _build_stem_row(stem_info: Dictionary) -> PanelContainer:
	var panel: PanelContainer = PanelContainer.new()
	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	panel.add_child(row)

	var name_label: Label = Label.new()
	name_label.custom_minimum_size = Vector2(120, 0)
	name_label.text = "%s | %s Hz | %s ch" % [
		str(stem_info.get("name", "stem")),
		str(stem_info.get("sample_rate", "")),
		str(stem_info.get("channels", ""))
	]
	row.add_child(name_label)

	var path: String = str(stem_info.get("audio_path", ""))
	row.add_child(_make_button("试听", Callable(self, "_preview_stem_audio").bind(path)))
	row.add_child(_make_button("转谱这个 stem", Callable(self, "_run_transcribe_for_stem").bind(path)))
	row.add_child(_make_button("打开文件", Callable(self, "_open_path_in_shell").bind(path, "stem 文件")))
	return panel


## 构建结果 MIDI 行
func _build_result_track_row(track_info: Dictionary) -> PanelContainer:
	var panel: PanelContainer = PanelContainer.new()
	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	panel.add_child(row)

	var name_label: Label = Label.new()
	name_label.custom_minimum_size = Vector2(220, 0)
	name_label.text = "%s | hint=%s | note=%s" % [
		str(track_info.get("stem_name", "track")),
		str(track_info.get("instrument_hint", "")),
		str(track_info.get("note_count", 0))
	]
	row.add_child(name_label)

	var midi_path: String = str(track_info.get("midi_path", ""))
	var csv_path: String = str(track_info.get("csv_path", ""))
	var hint: String = str(track_info.get("instrument_hint", "piano"))
	row.add_child(_make_button("导入 MIDI", Callable(self, "_import_result_track_midi").bind(midi_path, hint)))
	row.add_child(_make_button("打开 MIDI", Callable(self, "_open_path_in_shell").bind(midi_path, "MIDI 文件")))
	if not csv_path.is_empty():
		row.add_child(_make_button("打开 CSV", Callable(self, "_open_path_in_shell").bind(csv_path, "CSV 文件")))
	return panel


## 构建 doctor 行，方便直接看后端状态和模型落点
func _build_doctor_row(doctor_info: Dictionary) -> PanelContainer:
	var panel: PanelContainer = PanelContainer.new()
	var row: HBoxContainer = HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	panel.add_child(row)

	var name_label: Label = Label.new()
	name_label.custom_minimum_size = Vector2(120, 0)
	name_label.text = "%s | %s" % [
		str(doctor_info.get("label", "item")),
		str(doctor_info.get("detail", ""))
	]
	row.add_child(name_label)

	var path: String = str(doctor_info.get("path", ""))
	if not path.is_empty():
		row.add_child(_make_button("打开", Callable(self, "_open_path_in_shell").bind(path, "诊断路径")))
	return panel


## 把结果里的乐器提示写回当前路由
func _apply_manifest_route_hints(manifest: Dictionary) -> void:
	var result_tracks: Array[Dictionary] = _collect_manifest_tracks(manifest)
	if _current_song == null or result_tracks.is_empty():
		return

	for track_index: int in range(min(_track_routes.size(), result_tracks.size())):
		var track_info: Dictionary = result_tracks[track_index]
		var instrument_hint: String = str(track_info.get("instrument_hint", track_info.get("stem_name", "")))
		_track_routes[track_index]["instrument_key"] = _resolve_instrument_key_from_hint(instrument_hint)

	_rebuild_track_rows()
	_sync_transport_routes()
	_persist_current_routes()


# ============================================================
# 信息刷新
# ============================================================

## 绑定 transport 信号
func _bind_transport() -> void:
	_transport.playhead_changed.connect(_on_playhead_changed)
	_transport.playback_finished.connect(_on_playback_finished)


## 绑定任务服务信号
func _bind_task_service() -> void:
	_task_service.task_started.connect(_on_task_started)
	_task_service.task_progress.connect(_on_task_progress)
	_task_service.task_finished.connect(_on_task_finished)
	_task_service.task_failed.connect(_on_task_failed)


## 刷新按钮状态
func _refresh_transport_buttons() -> void:
	var has_song: bool = _current_song != null
	var has_library: bool = _current_library != null
	_play_button.disabled = not has_song
	_pause_button.disabled = not has_song or not _transport.is_playing
	_stop_button.disabled = not has_song
	_export_wav_button.disabled = not has_song or not has_library
	_position_slider.editable = has_song
	_position_slider.max_value = _current_song.total_seconds if has_song else 1.0
	if not has_song:
		_update_time_label(0.0)


## 刷新曲目信息
func _refresh_song_info() -> void:
	if _current_song == null:
		_song_info_text.text = ""
		return

	var lines: PackedStringArray = PackedStringArray()
	lines.append("文件：%s" % _current_song.source_path)
	lines.append("后端：%s" % _midi_loader.get_backend_label())
	if not _midi_loader.last_fallback_reason.is_empty():
		lines.append("回退：%s" % _midi_loader.last_fallback_reason)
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


## 刷新 MIDI 后端标签
func _update_backend_label() -> void:
	var text: String = "MIDI 后端：%s" % _midi_loader.get_backend_label()
	if _midi_loader.has_plugin_candidate():
		text += " | 已检测到插件目录"
	_backend_label.text = text


## 更新状态栏
func _set_status(message: String) -> void:
	_status_label.text = "状态：%s" % message


## 更新任务状态栏
func _set_task_status(message: String) -> void:
	_task_status_label.text = "任务状态：%s" % message


## 追加原生日志
func _append_native_log(message: String) -> void:
	if _native_log_text.text.is_empty():
		_native_log_text.text = message
	else:
		_native_log_text.text += "\n" + message
	_native_log_text.scroll_vertical = _native_log_text.get_line_count()


## 更新时间标签
func _update_time_label(current_seconds: float) -> void:
	var total_seconds: float = _current_song.total_seconds if _current_song != null else 0.0
	_time_label.text = "%s / %s" % [
		_format_seconds(current_seconds),
		_format_seconds(total_seconds)
	]


# ============================================================
# 任务回调
# ============================================================

## 任务启动回调
func _on_task_started(task_id: String, task_info: Dictionary) -> void:
	_active_task_id = task_id
	_active_task_output_dir = str(task_info.get("output_dir", ""))
	_task_progress_bar.value = 0.0
	_set_task_status("运行中：%s" % str(task_info.get("command", "")))
	_append_native_log("[start] %s" % JSON.stringify(task_info))


## 任务进度回调
func _on_task_progress(task_id: String, payload: Dictionary) -> void:
	if task_id != _active_task_id:
		return

	if payload.has("progress"):
		_task_progress_bar.value = clamp(float(payload.get("progress", 0.0)) * 100.0, 0.0, 100.0)

	var stage: String = str(payload.get("stage", payload.get("type", "")))
	var message: String = str(payload.get("message", payload.get("detail", "")))
	if not stage.is_empty() or not message.is_empty():
		var status_text: String = ("%s %s" % [stage, message]).strip_edges()
		_set_task_status(status_text)
		_append_native_log("[progress] %s" % JSON.stringify(payload))


## 任务完成回调
func _on_task_finished(task_id: String, manifest: Dictionary) -> void:
	if task_id != _active_task_id:
		return

	_active_task_id = ""
	var fallback_output_dir: String = _active_task_output_dir
	_active_task_output_dir = ""
	_task_progress_bar.value = 100.0
	_set_task_status("已完成")
	_apply_result_manifest(manifest, fallback_output_dir)
	_append_native_log("[finish] %s" % JSON.stringify(manifest))

	var merged_midi_path: String = _get_merged_midi_path(manifest)
	if not merged_midi_path.is_empty() and FileAccess.file_exists(merged_midi_path):
		if _load_song_from_path(merged_midi_path):
			_apply_manifest_route_hints(manifest)
			_set_status("任务完成，已自动导入合并 MIDI。")
			return
	_set_status("任务完成。")


## 任务失败回调
func _on_task_failed(task_id: String, message: String, manifest: Dictionary) -> void:
	if task_id != _active_task_id:
		return

	_active_task_id = ""
	var fallback_output_dir: String = _active_task_output_dir
	_active_task_output_dir = ""
	_set_task_status("失败：%s" % message)
	_apply_result_manifest(manifest, fallback_output_dir)
	_append_native_log("[fail] %s" % message)
	if not manifest.is_empty():
		_append_native_log("[manifest] %s" % JSON.stringify(manifest))
	_set_status("原生任务失败：%s" % message)


# ============================================================
# 规则和辅助
# ============================================================

## 当前可选乐器列表，优先放采样库，再补默认兜底
func _get_instrument_options() -> Array[Dictionary]:
	var options: Array[Dictionary] = []
	var seen: Dictionary = {}
	if _current_library != null:
		for option: Dictionary in _current_library.build_instrument_options():
			var key: String = str(option.get("key", ""))
			if key.is_empty() or seen.has(key):
				continue
			seen[key] = true
			options.append(option)
	for option: Dictionary in DEFAULT_INSTRUMENT_OPTIONS:
		var key: String = str(option.get("key", ""))
		if seen.has(key):
			continue
		seen[key] = true
		options.append(option)
	return options


## 根据轨道名、鼓轨标记和程序号推默认乐器
func _infer_instrument_key(track: MidiTrackData) -> String:
	var track_name: String = track.name.to_lower()
	for hint: String in STEM_HINT_TO_INSTRUMENT.keys():
		if track_name.contains(hint):
			return str(STEM_HINT_TO_INSTRUMENT[hint])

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


## 把各种 hint 压到当前采样库能接的乐器键上
func _resolve_instrument_key_from_hint(hint: String) -> String:
	var lowered_hint: String = hint.to_lower().strip_edges()
	if lowered_hint.is_empty():
		lowered_hint = "piano"

	var candidate_keys: Array[String] = []
	if STEM_HINT_TO_INSTRUMENT.has(lowered_hint):
		candidate_keys.append(str(STEM_HINT_TO_INSTRUMENT[lowered_hint]))
	candidate_keys.append(lowered_hint)

	match lowered_hint:
		"voice", "vocal", "vocals":
			candidate_keys.append("lead")
			candidate_keys.append("piano")
		"other":
			candidate_keys.append("piano")
			candidate_keys.append("keys")
			candidate_keys.append("guitar")
		"keyboard", "keys", "organ", "synth":
			candidate_keys.append("keys")
			candidate_keys.append("piano")
			candidate_keys.append("lead")
		"guitar":
			candidate_keys.append("guitar")
			candidate_keys.append("keys")
			candidate_keys.append("piano")
		"bass":
			candidate_keys.append("bass")
			candidate_keys.append("piano")
		"drum", "drums", "percussion":
			candidate_keys.append("drums")

	for default_option: Dictionary in DEFAULT_INSTRUMENT_OPTIONS:
		candidate_keys.append(str(default_option.get("key", "")))

	var unique_candidates: Dictionary = {}
	for candidate: String in candidate_keys:
		if candidate.is_empty() or unique_candidates.has(candidate):
			continue
		unique_candidates[candidate] = true
		if _current_library == null:
			return candidate
		if _current_library.has_instrument(candidate):
			return candidate

	return "piano"


## 从 manifest 里抽 stem 数组
func _collect_manifest_stems(manifest: Dictionary) -> Array[Dictionary]:
	return _result_manifest_service.collect_stems(manifest)


## 从 manifest 里抽转谱轨数组
func _collect_manifest_tracks(manifest: Dictionary) -> Array[Dictionary]:
	return _result_manifest_service.collect_tracks(manifest)


## 取结果输出目录，先读 manifest，没有时退回任务启动目录
func _resolve_result_output_dir(manifest: Dictionary, fallback_output_dir: String = "") -> String:
	return _result_manifest_service.resolve_output_dir(manifest, fallback_output_dir)


## 取合并 MIDI 路径
func _get_merged_midi_path(manifest: Dictionary) -> String:
	return _result_manifest_service.get_merged_midi_path(manifest)


## 生成可读但稳定的总线名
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
