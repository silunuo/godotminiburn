## MidiTransport - 管理 MIDI 播放时钟和事件调度
## 负责: 播放、暂停、停止、跳转、循环、速度和扁平事件推进
## 依赖: scripts/midi/midi_song_data.gd 与 scripts/audio/midi_sampler.gd
## 路径: res://scripts/midi/midi_transport.gd
class_name MidiTransport
extends RefCounted

signal playhead_changed(seconds: float)
signal playback_finished()


# ============================================================
# 外部依赖
# ============================================================

## 当前歌曲
var song: MidiSongData = null

## 采样播放器，由上层注入
var sampler: MidiSampler = null

## 当前轨道路由列表，元素由主界面维护
var routes: Array[Dictionary] = []


# ============================================================
# 运行时
# ============================================================

## 当前是否处于播放态
var is_playing: bool = false

## 当前播放头秒数
var playhead_seconds: float = 0.0

## 播放速度；1.0 为正常速度
var speed_scale: float = 1.0

## 是否循环播放整首歌
var loop_enabled: bool = false

## 内部事件游标，指向下一条待派发事件
var _event_index: int = 0

## 最近一次开始播放时的系统秒表
var _start_time_seconds: float = 0.0


# ============================================================
# 装载与控制
# ============================================================

## 装载歌曲和当前路由，同时重置播放头
func load_song(new_song: MidiSongData, new_routes: Array[Dictionary], new_sampler: MidiSampler) -> void:
	stop()
	song = new_song
	routes = new_routes.duplicate(true)
	sampler = new_sampler
	playhead_seconds = 0.0
	_event_index = 0
	emit_signal("playhead_changed", playhead_seconds)


## 从当前播放头开始播放
func play() -> void:
	if song == null or sampler == null:
		return
	_start_time_seconds = Time.get_ticks_usec() / 1000000.0 - (playhead_seconds / max(speed_scale, 0.01))
	is_playing = true


## 暂停播放，同时关掉当前正在响的音
func pause() -> void:
	if not is_playing:
		return
	_refresh_playhead()
	is_playing = false
	if sampler != null:
		sampler.all_notes_off()
	emit_signal("playhead_changed", playhead_seconds)


## 停止播放，并把播放头重置到开头
func stop() -> void:
	is_playing = false
	playhead_seconds = 0.0
	_event_index = 0
	if sampler != null:
		sampler.all_notes_off()
	emit_signal("playhead_changed", playhead_seconds)


## 跳转到指定秒数，并重算事件游标
func seek(seconds: float) -> void:
	if song == null:
		return
	playhead_seconds = clamp(seconds, 0.0, song.total_seconds)
	_event_index = _find_event_index(playhead_seconds)
	if is_playing:
		_start_time_seconds = Time.get_ticks_usec() / 1000000.0 - (playhead_seconds / max(speed_scale, 0.01))
	if sampler != null:
		sampler.all_notes_off()
	emit_signal("playhead_changed", playhead_seconds)


## 调整速度时先结算旧播放头，避免跳时钟
func set_speed_scale(value: float) -> void:
	speed_scale = clamp(value, 0.25, 2.0)
	if is_playing:
		_refresh_playhead()
		_start_time_seconds = Time.get_ticks_usec() / 1000000.0 - (playhead_seconds / max(speed_scale, 0.01))


# ============================================================
# 调度
# ============================================================

## 每帧推进播放头并派发到点事件
func update() -> void:
	if not is_playing or song == null:
		return
	_refresh_playhead()
	while _event_index < song.flat_events.size():
		var event: Dictionary = song.flat_events[_event_index]
		var event_seconds: float = float(event.get("seconds", 0.0))
		if event_seconds > playhead_seconds:
			break
		_dispatch_event(event)
		_event_index += 1

	if playhead_seconds >= song.total_seconds:
		if loop_enabled:
			seek(0.0)
			play()
			return
		is_playing = false
		if sampler != null:
			sampler.all_notes_off()
		emit_signal("playhead_changed", song.total_seconds)
		emit_signal("playback_finished")
	else:
		emit_signal("playhead_changed", playhead_seconds)


## 按当前系统时间刷新播放头
func _refresh_playhead() -> void:
	var now_seconds: float = Time.get_ticks_usec() / 1000000.0
	playhead_seconds = max((now_seconds - _start_time_seconds) * speed_scale, 0.0)


## 派发单条事件到采样播放器
func _dispatch_event(event: Dictionary) -> void:
	if sampler == null:
		return
	var event_type: String = str(event.get("type", ""))
	if event_type != "note_on" and event_type != "note_off":
		return

	var track_index: int = int(event.get("track_index", -1))
	if track_index < 0 or track_index >= routes.size():
		return

	var route: Dictionary = routes[track_index]
	var channel: int = int(event.get("channel", 0))
	var note: int = int(event.get("note", 0))
	var velocity: int = int(event.get("velocity", 0))
	var note_key: String = "%d:%d:%d" % [track_index, channel, note]
	var instrument_key: String = str(route.get("instrument_key", "piano"))
	var bus_name: StringName = StringName(str(route.get("bus_name", MidiSampler.MIDI_MASTER_BUS)))

	if event_type == "note_on":
		sampler.note_on(note_key, instrument_key, note, velocity, bus_name)
	else:
		sampler.note_off(note_key)


## 在扁平事件里找到给定时间对应的下一条事件下标
func _find_event_index(target_seconds: float) -> int:
	if song == null:
		return 0
	for event_index: int in range(song.flat_events.size()):
		var event: Dictionary = song.flat_events[event_index]
		if float(event.get("seconds", 0.0)) >= target_seconds:
			return event_index
	return song.flat_events.size()
