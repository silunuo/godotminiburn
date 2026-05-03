## MidiLoader - 统一封装 MIDI 加载入口
## 负责: 优先尝试 `godot-midi` 插件，失败后回退到项目内置解析器，并返回统一的 `MidiSongData`
## 约束: 插件适配走保守探测，探测不到关键信息时直接回退，避免把坏数据塞进播放器
## 路径: res://scripts/midi/midi_loader.gd
class_name MidiLoader
extends RefCounted

const PRIMARY_PLUGIN_DIR: String = "res://addons/godot-midi"
const SECONDARY_PLUGIN_DIR: String = "res://addons/godot_midi"
const MIDI_RESOURCE_CLASS: String = "MidiResource"


# ============================================================
# 外部依赖
# ============================================================

## 项目内置 MIDI 解析器
var _fallback_parser: MidiParser = MidiParser.new()


# ============================================================
# 运行时
# ============================================================

## 最近一次实际用到的后端名
var last_backend: String = "builtin"

## 最近一次回退原因，方便界面给出提示
var last_fallback_reason: String = ""


# ============================================================
# 加载
# ============================================================

## 加载一个 MIDI 文件，优先试插件，失败再回退
func load_song(path: String) -> MidiSongData:
	last_backend = "builtin"
	last_fallback_reason = ""

	if _has_plugin_candidate():
		var plugin_song: MidiSongData = _load_with_plugin(path)
		if plugin_song != null:
			last_backend = "godot-midi"
			return plugin_song

	var builtin_song: MidiSongData = _fallback_parser.parse_file(path)
	if builtin_song == null and last_fallback_reason.is_empty():
		last_fallback_reason = "内置解析器也没读出来"
	return builtin_song


## 当前工程里是否找到了插件目录
func has_plugin_candidate() -> bool:
	return _has_plugin_candidate()


## 给界面显示的后端标签
func get_backend_label() -> String:
	if last_backend == "godot-midi":
		return "godot-midi"
	if last_fallback_reason.is_empty():
		return "内置解析器"
	return "内置解析器（插件回退）"


# ============================================================
# 插件适配
# ============================================================

## 检查常见插件目录是否存在
func _has_plugin_candidate() -> bool:
	var primary_path: String = ProjectSettings.globalize_path(PRIMARY_PLUGIN_DIR)
	if DirAccess.dir_exists_absolute(primary_path):
		return true
	var secondary_path: String = ProjectSettings.globalize_path(SECONDARY_PLUGIN_DIR)
	return DirAccess.dir_exists_absolute(secondary_path)


## 尝试把插件资源转成项目自己的 `MidiSongData`
func _load_with_plugin(path: String) -> MidiSongData:
	var imported_resource: Resource = _try_load_imported_plugin_resource(path)
	if imported_resource != null:
		var imported_song: MidiSongData = _convert_plugin_resource(imported_resource, path)
		if imported_song != null and imported_song.has_note_events():
			return imported_song

	if not ClassDB.class_exists(MIDI_RESOURCE_CLASS):
		last_fallback_reason = "插件目录在，但 MidiResource 没注册"
		return null

	var midi_resource: Object = ClassDB.instantiate(MIDI_RESOURCE_CLASS)
	if midi_resource == null:
		last_fallback_reason = "插件 MidiResource 实例化失败"
		return null

	var load_error: Variant = null
	if midi_resource.has_method("load_file"):
		load_error = midi_resource.call("load_file", path)
	elif midi_resource.has_method("load_midi"):
		load_error = midi_resource.call("load_midi", path)
	else:
		last_fallback_reason = "插件资源没有 load_file 或 load_midi"
		return null

	if int(load_error) != OK:
		last_fallback_reason = "插件读取 MIDI 失败: %s" % error_string(int(load_error))
		return null

	var converted_song: MidiSongData = _convert_plugin_resource(midi_resource, path)
	if converted_song == null or not converted_song.has_note_events():
		if last_fallback_reason.is_empty():
			last_fallback_reason = "插件数据转轨道失败"
		return null
	return converted_song


## 尽量从插件资源里抽出通用字段；抽不出来就直接回退
func _convert_plugin_resource(midi_resource: Object, source_path: String) -> MidiSongData:
	var tracks_variant: Variant = _pick_value(midi_resource, ["tracks", "midi_tracks"])
	if typeof(tracks_variant) != TYPE_ARRAY:
		last_fallback_reason = "插件资源里没有可读的 tracks"
		return null

	var song: MidiSongData = MidiSongData.new()
	song.source_path = source_path
	song.format_type = int(_pick_value(midi_resource, ["format_type", "format"], 1))
	song.ticks_per_quarter = int(_pick_value(midi_resource, ["ticks_per_quarter", "ticks_per_beat", "ppqn"], 480))
	song.tempo_events = []
	song.flat_events = []
	song.tracks = []

	var global_tempos: Array[Dictionary] = []
	var track_array: Array = tracks_variant
	for track_index: int in range(track_array.size()):
		var raw_track: Variant = track_array[track_index]
		if typeof(raw_track) != TYPE_DICTIONARY and not (raw_track is Object):
			continue

		var midi_track: MidiTrackData = MidiTrackData.new()
		midi_track.index = track_index
		midi_track.name = _extract_track_name(raw_track, track_index)
		midi_track.program_hint = int(_pick_value(raw_track, ["program_hint", "program"], -1))

		var raw_events: Variant = _pick_value(raw_track, ["events", "messages"])
		if typeof(raw_events) != TYPE_ARRAY:
			continue

		var events: Array = raw_events
		var running_tick: int = 0
		var track_channels: Dictionary = {}
		for raw_event: Variant in events:
			if typeof(raw_event) != TYPE_DICTIONARY and not (raw_event is Object):
				continue

			var event_tick: int = _extract_event_tick(raw_event, running_tick)
			running_tick = event_tick
			midi_track.total_ticks = max(midi_track.total_ticks, event_tick)
			song.total_ticks = max(song.total_ticks, event_tick)

			var channel: int = int(_pick_value(raw_event, ["channel"], 0))
			track_channels[channel] = true

			var event_type: String = _extract_event_type(raw_event)
			if event_type == "tempo":
				var tempo_event: Dictionary = {
					"tick": event_tick,
					"tempo_us_per_quarter": int(_pick_value(raw_event, ["tempo", "tempo_us_per_quarter", "microseconds_per_quarter"], 500000))
				}
				global_tempos.append(tempo_event)
				midi_track.events.append({
					"type": "tempo",
					"tick": event_tick,
					"tempo_us_per_quarter": tempo_event["tempo_us_per_quarter"]
				})
				continue

			if event_type == "program_change":
				midi_track.program_hint = int(_pick_value(raw_event, ["program", "value"], midi_track.program_hint))
				midi_track.events.append({
					"type": "program_change",
					"tick": event_tick,
					"channel": channel,
					"program": midi_track.program_hint
				})
				continue

			if event_type != "note_on" and event_type != "note_off":
				continue

			var note: int = int(_pick_value(raw_event, ["note", "key", "pitch"], 0))
			var velocity: int = int(_pick_value(raw_event, ["velocity", "vel", "value"], 0))
			if event_type == "note_on" and velocity <= 0:
				event_type = "note_off"

			var normalized_event: Dictionary = {
				"type": event_type,
				"tick": event_tick,
				"channel": channel,
				"note": note,
				"velocity": velocity,
				"track_index": track_index
			}
			midi_track.events.append(normalized_event)
			song.flat_events.append(normalized_event.duplicate(true))
			if event_type == "note_on":
				midi_track.note_count += 1
			if channel == 9:
				midi_track.is_drum_track = true
		var channel_array: PackedInt32Array = PackedInt32Array()
		for channel_key: Variant in track_channels.keys():
			channel_array.append(int(channel_key))
		midi_track.channels = channel_array
		song.tracks.append(midi_track)

	if song.tracks.is_empty() or song.flat_events.is_empty():
		last_fallback_reason = "插件资源里没有可用的 note 事件"
		return null

	if global_tempos.is_empty():
		var resource_tempo: int = _coerce_tempo_us_per_quarter(_pick_value(midi_resource, ["tempo"], 0))
		if resource_tempo > 0:
			global_tempos.append({ "tick": 0, "tempo_us_per_quarter": resource_tempo })
	if global_tempos.is_empty():
		global_tempos.append({ "tick": 0, "tempo_us_per_quarter": 500000 })
	else:
		global_tempos.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return int(a.get("tick", 0)) < int(b.get("tick", 0))
		)
	song.tempo_events = global_tempos
	song.flat_events.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a.get("tick", 0)) < int(b.get("tick", 0))
	)

	var tempo_index: int = 0
	var current_tempo: int = int(song.tempo_events[0].get("tempo_us_per_quarter", 500000))
	var current_tick: int = 0
	var current_seconds: float = 0.0

	for event_index: int in range(song.flat_events.size()):
		var flat_event: Dictionary = song.flat_events[event_index]
		var target_tick: int = int(flat_event.get("tick", 0))
		while tempo_index + 1 < song.tempo_events.size():
			var next_tempo: Dictionary = song.tempo_events[tempo_index + 1]
			var next_tempo_tick: int = int(next_tempo.get("tick", 0))
			if next_tempo_tick > target_tick:
				break
			current_seconds += _ticks_to_seconds(next_tempo_tick - current_tick, current_tempo, song.ticks_per_quarter)
			current_tick = next_tempo_tick
			tempo_index += 1
			current_tempo = int(next_tempo.get("tempo_us_per_quarter", current_tempo))

		current_seconds += _ticks_to_seconds(target_tick - current_tick, current_tempo, song.ticks_per_quarter)
		current_tick = target_tick
		flat_event["seconds"] = current_seconds
		song.flat_events[event_index] = flat_event
		var target_track: MidiTrackData = song.tracks[int(flat_event.get("track_index", 0))]
		target_track.total_seconds = max(target_track.total_seconds, current_seconds)

	song.total_seconds = 0.0
	for track: MidiTrackData in song.tracks:
		song.total_seconds = max(song.total_seconds, track.total_seconds)
	return song


## 先试着直接吃 Godot 导入后的 MidiResource
func _try_load_imported_plugin_resource(path: String) -> Resource:
	var resource_path: String = path
	if not resource_path.begins_with("res://"):
		resource_path = _try_convert_to_res_path(path)
	if resource_path.is_empty():
		return null

	if ResourceLoader.exists(resource_path):
		var loaded: Resource = load(resource_path)
		if loaded != null and loaded.is_class(MIDI_RESOURCE_CLASS):
			return loaded
	if ResourceLoader.exists(resource_path + ".res"):
		var imported_loaded: Resource = load(resource_path + ".res")
		if imported_loaded != null and imported_loaded.is_class(MIDI_RESOURCE_CLASS):
			return imported_loaded
	return null


# ============================================================
# 内部辅助
# ============================================================

## 从对象或字典里按候选字段取值
func _pick_value(source: Variant, keys: Array[String], default_value: Variant = null) -> Variant:
	for key: String in keys:
		if typeof(source) == TYPE_DICTIONARY and (source as Dictionary).has(key):
			return (source as Dictionary)[key]
		if source is Object:
			var object_source: Object = source
			if object_source.has_method("get"):
				var candidate: Variant = object_source.get(key)
				if candidate != null:
					return candidate
	return default_value


## 兼容插件轨道名可能写在 meta 事件里
func _extract_track_name(raw_track: Variant, track_index: int) -> String:
	var direct_name: String = str(_pick_value(raw_track, ["name", "track_name"], ""))
	if not direct_name.is_empty():
		return direct_name

	var raw_events: Variant = _pick_value(raw_track, ["events", "messages"], [])
	if typeof(raw_events) == TYPE_ARRAY:
		for raw_event: Variant in raw_events:
			var event_category: String = str(_pick_value(raw_event, ["type", "message_type"], "")).to_lower()
			var subtype: String = str(_pick_value(raw_event, ["subtype"], "")).to_lower()
			if not event_category.contains("meta") and not subtype.contains("track"):
				continue
			if subtype.contains("track") and subtype.contains("name"):
				var event_name: String = str(_pick_value(raw_event, ["data", "text", "name"], ""))
				if not event_name.is_empty():
					return event_name
	return "Track %02d" % [track_index + 1]


## tempo 字段可能是 BPM，也可能已经是微秒
func _coerce_tempo_us_per_quarter(raw_tempo: Variant) -> int:
	var tempo_value: int = int(raw_tempo)
	if tempo_value <= 0:
		return 0
	if tempo_value < 2000:
		return int(round(60000000.0 / float(max(tempo_value, 1))))
	return tempo_value


## 提取事件类型，兼容字符串和常见数字写法
func _extract_event_type(raw_event: Variant) -> String:
	var subtype: Variant = _pick_value(raw_event, ["subtype", "type", "message_type"], "")
	if typeof(subtype) == TYPE_STRING:
		var text: String = str(subtype).to_lower()
		if text.contains("note_on") or text == "noteon":
			return "note_on"
		if text.contains("note_off") or text == "noteoff":
			return "note_off"
		if text.contains("tempo"):
			return "tempo"
		if text.contains("program"):
			return "program_change"
		if text.contains("meta"):
			return "meta"
		return text

	var numeric_subtype: int = int(subtype)
	if numeric_subtype == 0x90:
		return "note_on"
	if numeric_subtype == 0x80:
		return "note_off"
	if numeric_subtype == 0x51:
		return "tempo"
	if numeric_subtype == 0xC0:
		return "program_change"
	return ""


## 优先读绝对 tick，没有时再用 delta 累加
func _extract_event_tick(raw_event: Variant, running_tick: int) -> int:
	var absolute_tick: Variant = _pick_value(raw_event, ["tick", "absolute_tick", "time", "timestamp"], null)
	if absolute_tick != null:
		return max(int(absolute_tick), 0)
	var delta_tick: int = int(_pick_value(raw_event, ["delta", "delta_ticks", "delta_time"], 0))
	return max(running_tick + delta_tick, 0)


## 尝试把绝对路径转回项目内的 `res://`
func _try_convert_to_res_path(path: String) -> String:
	var project_root: String = ProjectSettings.globalize_path("res://")
	var normalized_project_root: String = project_root.replace("\\", "/").trim_suffix("/")
	var normalized_path: String = path.replace("\\", "/")
	if not normalized_path.begins_with(normalized_project_root):
		return ""
	var relative_path: String = normalized_path.trim_prefix(normalized_project_root)
	if relative_path.begins_with("/"):
		relative_path = relative_path.trim_prefix("/")
	return "res://%s" % relative_path


## 把 tick 差值转成秒
func _ticks_to_seconds(delta_ticks: int, tempo_us_per_quarter: int, ticks_per_quarter: int) -> float:
	if delta_ticks <= 0 or ticks_per_quarter <= 0:
		return 0.0
	return (float(delta_ticks) * float(tempo_us_per_quarter)) / (1000000.0 * float(ticks_per_quarter))
