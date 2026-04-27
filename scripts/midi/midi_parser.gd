## MidiParser - 解析标准 MIDI 文件并生成可播放事件
## 负责: 读取 MThd/MTrk、处理变长数值、tempo map、轨道事件和秒级时间轴
## 约束: 首版聚焦 format 0/1、常见通道消息和关键 meta 事件
## 路径: res://scripts/midi/midi_parser.gd
class_name MidiParser
extends RefCounted


# ============================================================
# 读取器
# ============================================================

class ByteReader:
	var data: PackedByteArray
	var offset: int = 0

	func _init(source: PackedByteArray) -> void:
		data = source

	func remaining() -> int:
		return max(data.size() - offset, 0)

	func read_u8() -> int:
		if offset >= data.size():
			return -1
		var value: int = data[offset]
		offset += 1
		return value

	func read_u16_be() -> int:
		return (read_u8() << 8) | read_u8()

	func read_u32_be() -> int:
		return (read_u8() << 24) | (read_u8() << 16) | (read_u8() << 8) | read_u8()

	func read_bytes(count: int) -> PackedByteArray:
		var out: PackedByteArray = PackedByteArray()
		if count <= 0:
			return out
		out.resize(count)
		for index: int in range(count):
			out[index] = read_u8()
		return out

	func read_ascii(count: int) -> String:
		return read_bytes(count).get_string_from_ascii()

	func read_var_len() -> int:
		var value: int = 0
		while true:
			var byte_value: int = read_u8()
			if byte_value < 0:
				return value
			value = (value << 7) | (byte_value & 0x7F)
			if (byte_value & 0x80) == 0:
				break
		return value


# ============================================================
# 公开接口
# ============================================================

## 从文件路径解析 MIDI；失败时返回 `null`
func parse_file(path: String) -> MidiSongData:
	if not FileAccess.file_exists(path):
		push_error("MidiParser: 找不到 MIDI 文件: %s" % path)
		return null

	var bytes: PackedByteArray = FileAccess.get_file_as_bytes(path)
	if bytes.is_empty():
		push_error("MidiParser: MIDI 文件为空: %s" % path)
		return null

	var song: MidiSongData = parse_bytes(bytes)
	if song != null:
		song.source_path = path
	return song


## 从原始字节解析 MIDI；失败时返回 `null`
func parse_bytes(bytes: PackedByteArray) -> MidiSongData:
	var reader: ByteReader = ByteReader.new(bytes)
	var chunk_type: String = reader.read_ascii(4)
	if chunk_type != "MThd":
		push_error("MidiParser: 头块不是 MThd")
		return null

	var header_length: int = reader.read_u32_be()
	if header_length < 6:
		push_error("MidiParser: 头块长度非法")
		return null

	var song: MidiSongData = MidiSongData.new()
	song.format_type = reader.read_u16_be()
	var track_count: int = reader.read_u16_be()
	var division: int = reader.read_u16_be()
	if division & 0x8000:
		push_error("MidiParser: 首版不支持 SMPTE time division")
		return null
	song.ticks_per_quarter = division

	if header_length > 6:
		reader.offset += header_length - 6

	for track_index: int in range(track_count):
		var track: MidiTrackData = _parse_track(reader, track_index)
		if track == null:
			push_error("MidiParser: 第 %d 条轨道解析失败" % track_index)
			return null
		song.tracks.append(track)
		song.total_ticks = max(song.total_ticks, track.total_ticks)
		for event: Dictionary in track.events:
			if event.get("type", "") == "set_tempo":
				song.tempo_events.append(event)
			song.flat_events.append(event)

	if song.tempo_events.is_empty() or song.tempo_events[0].get("tick", -1) != 0:
		song.tempo_events.push_front({
			"type": "set_tempo",
			"tick": 0,
			"tempo_us_per_quarter": 500000,
			"track_index": 0
		})

	song.tempo_events.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a.get("tick", 0)) < int(b.get("tick", 0))
	)

	song.flat_events.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var tick_a: int = int(a.get("tick", 0))
		var tick_b: int = int(b.get("tick", 0))
		if tick_a == tick_b:
			return int(a.get("sort_order", 0)) < int(b.get("sort_order", 0))
		return tick_a < tick_b
	)

	for event: Dictionary in song.flat_events:
		event["seconds"] = _tick_to_seconds(
			int(event.get("tick", 0)),
			song.tempo_events,
			song.ticks_per_quarter
		)
		song.total_seconds = max(song.total_seconds, float(event.get("seconds", 0.0)))

	for track: MidiTrackData in song.tracks:
		for event: Dictionary in track.events:
			event["seconds"] = _tick_to_seconds(
				int(event.get("tick", 0)),
				song.tempo_events,
				song.ticks_per_quarter
			)
			track.total_seconds = max(track.total_seconds, float(event.get("seconds", 0.0)))

	return song


# ============================================================
# 轨道解析
# ============================================================

## 解析单条 MTrk 块
func _parse_track(reader: ByteReader, track_index: int) -> MidiTrackData:
	var chunk_type: String = reader.read_ascii(4)
	if chunk_type != "MTrk":
		push_error("MidiParser: 轨道块不是 MTrk")
		return null

	var chunk_length: int = reader.read_u32_be()
	var chunk_data: PackedByteArray = reader.read_bytes(chunk_length)
	var track_reader: ByteReader = ByteReader.new(chunk_data)
	var track: MidiTrackData = MidiTrackData.new()
	var running_status: int = -1
	var absolute_tick: int = 0
	var channel_usage: Dictionary = {}

	track.index = track_index
	track.name = "Track %02d" % (track_index + 1)

	while track_reader.remaining() > 0:
		var delta_tick: int = track_reader.read_var_len()
		absolute_tick += delta_tick
		track.total_ticks = max(track.total_ticks, absolute_tick)

		var first_byte: int = track_reader.read_u8()
		if first_byte < 0:
			break

		var status: int = first_byte
		var data1: int = -1
		if (first_byte & 0x80) == 0:
			if running_status == -1:
				push_error("MidiParser: 运行状态丢失")
				return null
			status = running_status
			data1 = first_byte
		elif status < 0xF0:
			running_status = status

		if status == 0xFF:
			var meta_type: int = track_reader.read_u8()
			var meta_length: int = track_reader.read_var_len()
			var meta_data: PackedByteArray = track_reader.read_bytes(meta_length)
			_handle_meta_event(track, absolute_tick, meta_type, meta_data, track_index)
			continue

		if status == 0xF0 or status == 0xF7:
			var sysex_length: int = track_reader.read_var_len()
			track_reader.read_bytes(sysex_length)
			continue

		var event_type: int = status >> 4
		var channel: int = status & 0x0F
		channel_usage[channel] = true
		if channel == 9:
			track.is_drum_track = true

		match event_type:
			0x8:
				var note_off_note: int = data1 if data1 >= 0 else track_reader.read_u8()
				var note_off_velocity: int = track_reader.read_u8()
				track.events.append({
					"type": "note_off",
					"tick": absolute_tick,
					"track_index": track_index,
					"channel": channel,
					"note": note_off_note,
					"velocity": note_off_velocity,
					"sort_order": 30
				})
			0x9:
				var note_on_note: int = data1 if data1 >= 0 else track_reader.read_u8()
				var note_on_velocity: int = track_reader.read_u8()
				if note_on_velocity == 0:
					track.events.append({
						"type": "note_off",
						"tick": absolute_tick,
						"track_index": track_index,
						"channel": channel,
						"note": note_on_note,
						"velocity": 0,
						"sort_order": 30
					})
				else:
					track.note_count += 1
					track.events.append({
						"type": "note_on",
						"tick": absolute_tick,
						"track_index": track_index,
						"channel": channel,
						"note": note_on_note,
						"velocity": note_on_velocity,
						"sort_order": 40
					})
			0xA:
				var key_pressure_note: int = data1 if data1 >= 0 else track_reader.read_u8()
				var key_pressure_value: int = track_reader.read_u8()
				track.events.append({
					"type": "poly_aftertouch",
					"tick": absolute_tick,
					"track_index": track_index,
					"channel": channel,
					"note": key_pressure_note,
					"value": key_pressure_value,
					"sort_order": 20
				})
			0xB:
				var controller: int = data1 if data1 >= 0 else track_reader.read_u8()
				var controller_value: int = track_reader.read_u8()
				track.events.append({
					"type": "control_change",
					"tick": absolute_tick,
					"track_index": track_index,
					"channel": channel,
					"controller": controller,
					"value": controller_value,
					"sort_order": 10
				})
			0xC:
				var program: int = data1 if data1 >= 0 else track_reader.read_u8()
				if track.program_hint == -1 and channel != 9:
					track.program_hint = program
				track.events.append({
					"type": "program_change",
					"tick": absolute_tick,
					"track_index": track_index,
					"channel": channel,
					"program": program,
					"sort_order": 5
				})
			0xD:
				var pressure_value: int = data1 if data1 >= 0 else track_reader.read_u8()
				track.events.append({
					"type": "channel_aftertouch",
					"tick": absolute_tick,
					"track_index": track_index,
					"channel": channel,
					"value": pressure_value,
					"sort_order": 10
				})
			0xE:
				var bend_lsb: int = data1 if data1 >= 0 else track_reader.read_u8()
				var bend_msb: int = track_reader.read_u8()
				track.events.append({
					"type": "pitch_bend",
					"tick": absolute_tick,
					"track_index": track_index,
					"channel": channel,
					"value": ((bend_msb << 7) | bend_lsb) - 8192,
					"sort_order": 10
				})
			_:
				push_error("MidiParser: 遇到未知通道消息 %02X" % status)
				return null

	var channels: Array[int] = []
	for channel_key: Variant in channel_usage.keys():
		channels.append(int(channel_key))
	channels.sort()
	track.channels = PackedInt32Array(channels)

	if track.is_drum_track:
		track.program_hint = 0

	return track


## 处理关键 meta 事件
func _handle_meta_event(
	track: MidiTrackData,
	absolute_tick: int,
	meta_type: int,
	meta_data: PackedByteArray,
	track_index: int
) -> void:
	match meta_type:
		0x03:
			var track_name: String = meta_data.get_string_from_utf8()
			if not track_name.is_empty():
				track.name = track_name
		0x2F:
			track.events.append({
				"type": "end_of_track",
				"tick": absolute_tick,
				"track_index": track_index,
				"sort_order": 100
			})
		0x51:
			if meta_data.size() >= 3:
				track.events.append({
					"type": "set_tempo",
					"tick": absolute_tick,
					"track_index": track_index,
					"tempo_us_per_quarter": (meta_data[0] << 16) | (meta_data[1] << 8) | meta_data[2],
					"sort_order": 0
				})
		0x58:
			if meta_data.size() >= 2:
				track.events.append({
					"type": "time_signature",
					"tick": absolute_tick,
					"track_index": track_index,
					"numerator": meta_data[0],
					"denominator": int(pow(2.0, meta_data[1])),
					"sort_order": 1
				})
		_:
			pass


# ============================================================
# 时间换算
# ============================================================

## 按 tempo map 把 tick 换成秒
func _tick_to_seconds(tick: int, tempo_events: Array[Dictionary], ticks_per_quarter: int) -> float:
	var seconds: float = 0.0
	var previous_tick: int = 0
	var current_tempo: int = 500000

	for event: Dictionary in tempo_events:
		var tempo_tick: int = int(event.get("tick", 0))
		if tempo_tick > tick:
			break

		var delta_tick: int = max(tempo_tick - previous_tick, 0)
		seconds += (float(delta_tick) * float(current_tempo)) / float(ticks_per_quarter) / 1000000.0
		previous_tick = tempo_tick
		current_tempo = int(event.get("tempo_us_per_quarter", current_tempo))

	var remaining_tick: int = max(tick - previous_tick, 0)
	seconds += (float(remaining_tick) * float(current_tempo)) / float(ticks_per_quarter) / 1000000.0
	return seconds
