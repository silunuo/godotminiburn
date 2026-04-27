## MidiSongData - 保存整首 MIDI 的解析结果
## 负责: 头信息、tempo map、轨道集合、扁平事件和总时长
## 数据来源: scripts/midi/midi_parser.gd 解析后的内存数据
## 路径: res://scripts/midi/midi_song_data.gd
class_name MidiSongData
extends RefCounted


# ============================================================
# 文件信息
# ============================================================

## 来源文件路径；支持 `res://`、`user://` 或绝对路径
var source_path: String = ""

## MIDI format type，常见值为 0 或 1
var format_type: int = 1

## 每四分音符的 tick 数
var ticks_per_quarter: int = 480


# ============================================================
# 解析结果
# ============================================================

## 轨道集合，顺序与文件一致
var tracks: Array[MidiTrackData] = []

## 速度事件列表，元素形态为 `{ tick, tempo_us_per_quarter }`
var tempo_events: Array[Dictionary] = []

## 扁平化后的全部事件，按时间排序
var flat_events: Array[Dictionary] = []

## 全曲最大 tick
var total_ticks: int = 0

## 全曲总秒数
var total_seconds: float = 0.0


# ============================================================
# 查询
# ============================================================

## 返回当前歌曲是否已经有可播放的音符事件
func has_note_events() -> bool:
	for event: Dictionary in flat_events:
		if event.get("type", "") == "note_on":
			return true
	return false
