## MidiSampler - 把 MIDI 音符事件转成采样播放
## 负责: 维护 polyphonic player、样本缓存、总线创建、音符开关和鼓组 cut group
## 场景结构:
##   MainWindow (Control)
##   └── MidiSampler (Node) <- 运行时动态挂入
## 路径: res://scripts/audio/midi_sampler.gd
class_name MidiSampler
extends Node

const POLYPHONY: int = 256
const MIDI_MASTER_BUS: StringName = &"MidiMaster"


# ============================================================
# 资源与播放状态
# ============================================================

## 当前加载的采样缓存
var library_cache: SampleLibraryCache = null

## 已缓存的 AudioStream；key 为路径或生成器标识
var _stream_cache: Dictionary = {}

## 当前活动音符 { note_key: { stream_id, cut_group_key } }
var _active_notes: Dictionary = {}

## 当前活动 cut group { group_key: PackedInt32Array(stream_id...) }
var _cut_groups: Dictionary = {}

## 运行时 polyphonic stream
var _polyphonic_stream: AudioStreamPolyphonic = null

## 内部播放器节点
var _player: AudioStreamPlayer = null

## Polyphonic 播放实例
var _playback: AudioStreamPlaybackPolyphonic = null


# ============================================================
# 生命周期
# ============================================================

func _ready() -> void:
	_ensure_player()


# ============================================================
# 采样库与总线
# ============================================================

## 设置当前采样缓存，并清掉旧流缓存
func set_library(cache: SampleLibraryCache) -> void:
	library_cache = cache
	_stream_cache.clear()
	all_notes_off()


## 根据轨道路由补齐总线
func ensure_route_buses(routes: Array[Dictionary]) -> void:
	_ensure_bus(MIDI_MASTER_BUS, &"Master")
	for route: Dictionary in routes:
		var bus_name: StringName = StringName(str(route.get("bus_name", "")))
		if str(bus_name).is_empty():
			continue
		_ensure_bus(bus_name, MIDI_MASTER_BUS)


# ============================================================
# 音符事件
# ============================================================

## 触发一个音符
func note_on(note_key: String, instrument_key: String, note: int, velocity: int, bus_name: StringName) -> void:
	if library_cache == null:
		return

	_ensure_player()
	if _playback == null:
		return

	var instrument: SampleInstrument = library_cache.get_instrument(instrument_key)
	if instrument == null:
		instrument = library_cache.get_instrument("piano")
	if instrument == null:
		return

	var region: SampleRegion = instrument.pick_region(note, velocity)
	if region == null:
		return

	if _active_notes.has(note_key):
		note_off(note_key)

	var cut_group_key: String = ""
	if not region.cut_group.is_empty():
		cut_group_key = "%s:%s:%s" % [instrument_key, bus_name, region.cut_group]
		_cut_group(cut_group_key)

	var stream: AudioStream = _resolve_stream(region)
	if stream == null:
		return

	var pitch_scale: float = pow(2.0, float(note - region.root_note) / 12.0)
	var velocity_gain_db: float = linear_to_db(max(float(velocity) / 127.0, 0.01))
	var volume_db: float = region.gain_db + velocity_gain_db
	var stream_id: int = _playback.play_stream(
		stream,
		0.0,
		volume_db,
		pitch_scale,
		AudioServer.PLAYBACK_TYPE_DEFAULT,
		bus_name
	)
	if stream_id == AudioStreamPlaybackPolyphonic.INVALID_ID:
		return

	_active_notes[note_key] = {
		"stream_id": stream_id,
		"cut_group_key": cut_group_key
	}

	if not cut_group_key.is_empty():
		var group_streams: PackedInt32Array = _cut_groups.get(cut_group_key, PackedInt32Array())
		group_streams.append(stream_id)
		_cut_groups[cut_group_key] = group_streams


## 停掉一个音符
func note_off(note_key: String) -> void:
	if _playback == null or not _active_notes.has(note_key):
		return

	var note_state: Dictionary = _active_notes[note_key]
	var stream_id: int = int(note_state.get("stream_id", AudioStreamPlaybackPolyphonic.INVALID_ID))
	if stream_id != AudioStreamPlaybackPolyphonic.INVALID_ID:
		_playback.stop_stream(stream_id)

	var cut_group_key: String = str(note_state.get("cut_group_key", ""))
	if not cut_group_key.is_empty() and _cut_groups.has(cut_group_key):
		var group_streams: PackedInt32Array = _cut_groups[cut_group_key]
		var remaining: PackedInt32Array = PackedInt32Array()
		for candidate: int in group_streams:
			if candidate != stream_id:
				remaining.append(candidate)
		if remaining.is_empty():
			_cut_groups.erase(cut_group_key)
		else:
			_cut_groups[cut_group_key] = remaining

	_active_notes.erase(note_key)


## 停掉全部音符，常用于暂停、跳转或导出结束
func all_notes_off() -> void:
	if _playback != null:
		for note_key: Variant in _active_notes.keys():
			var note_state: Dictionary = _active_notes[note_key]
			var stream_id: int = int(note_state.get("stream_id", AudioStreamPlaybackPolyphonic.INVALID_ID))
			if stream_id != AudioStreamPlaybackPolyphonic.INVALID_ID:
				_playback.stop_stream(stream_id)
	_active_notes.clear()
	_cut_groups.clear()


# ============================================================
# 内部辅助
# ============================================================

## 确保播放器和 polyphonic playback 可用
func _ensure_player() -> void:
	if _player != null and _playback != null:
		return

	if _player == null:
		_player = AudioStreamPlayer.new()
		_player.name = "PolyphonicPlayer"
		add_child(_player)

	if _polyphonic_stream == null:
		_polyphonic_stream = AudioStreamPolyphonic.new()
		_polyphonic_stream.polyphony = POLYPHONY
		_player.stream = _polyphonic_stream
		_player.bus = MIDI_MASTER_BUS

	if not _player.playing:
		_player.play()

	_playback = _player.get_stream_playback() as AudioStreamPlaybackPolyphonic


## 加载真实采样或生成演示采样
func _resolve_stream(region: SampleRegion) -> AudioStream:
	var stream_key: String = region.sample_path
	if stream_key.is_empty():
		stream_key = "builtin://%s:%d" % [region.generator_id, region.root_note]

	if _stream_cache.has(stream_key):
		return _stream_cache[stream_key]

	var stream: AudioStream = null
	if region.sample_path.begins_with("builtin://") or (region.sample_path.is_empty() and not region.generator_id.is_empty()):
		var generator_name: String = region.generator_id
		if generator_name.is_empty():
			generator_name = region.sample_path.trim_prefix("builtin://")
		stream = GeneratedSampleFactory.create_stream(generator_name, region.root_note)
	elif region.sample_path.get_extension().to_lower() == "wav":
		stream = AudioStreamWAV.load_from_file(ProjectSettings.globalize_path(region.sample_path))
	else:
		stream = load(region.sample_path)

	if stream != null:
		_stream_cache[stream_key] = stream
	return stream


## 命中 cut group 时先停掉旧流
func _cut_group(group_key: String) -> void:
	if _playback == null or not _cut_groups.has(group_key):
		return

	var group_streams: PackedInt32Array = _cut_groups[group_key]
	for stream_id: int in group_streams:
		_playback.stop_stream(stream_id)
	_cut_groups.erase(group_key)


## 补齐一个总线；已经存在时只修正 send 目标
func _ensure_bus(bus_name: StringName, send_bus: StringName) -> void:
	var bus_index: int = AudioServer.get_bus_index(bus_name)
	if bus_index == -1:
		AudioServer.add_bus(AudioServer.get_bus_count())
		bus_index = AudioServer.get_bus_count() - 1
		AudioServer.set_bus_name(bus_index, bus_name)
	AudioServer.set_bus_send(bus_index, send_bus)
