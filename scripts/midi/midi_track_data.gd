## MidiTrackData - 保存单条 MIDI 轨道的解析结果
## 负责: 轨道名、事件列表、节目号提示、鼓轨标记和统计信息
## 数据来源: scripts/midi/midi_parser.gd 解析后的内存数据
## 路径: res://scripts/midi/midi_track_data.gd
class_name MidiTrackData
extends RefCounted


# ============================================================
# 轨道元数据
# ============================================================

## 轨道在原 MIDI 文件里的顺序
var index: int = 0

## 轨道显示名；为空时由上层补默认名
var name: String = ""

## 该轨道是否主要承载鼓组事件
var is_drum_track: bool = false

## 轨道的节目号提示；没有则保持 -1
var program_hint: int = -1

## 轨道内出现过的 MIDI channel 列表
var channels: PackedInt32Array = PackedInt32Array()


# ============================================================
# 事件与统计
# ============================================================

## 轨道内全部事件，元素为 Dictionary
var events: Array[Dictionary] = []

## 音符事件数量，用来给界面做轨道概览
var note_count: int = 0

## 轨道末尾 tick
var total_ticks: int = 0

## 轨道末尾秒数
var total_seconds: float = 0.0
