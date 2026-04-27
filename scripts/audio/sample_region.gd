## SampleRegion - 描述一个可触发的采样区间
## 负责: 音高区间、力度区间、根音、样本来源、鼓组互斥组
## 数据来源: Strudel 风格清单导入后的缓存资源
## 路径: res://scripts/audio/sample_region.gd
class_name SampleRegion
extends Resource


# ============================================================
# 基本信息
# ============================================================

## 该区间所属的乐器键
@export var instrument_key: String = ""

## 区间显示名，便于调试或检查缓存
@export var display_name: String = ""

## 实际样本路径；支持绝对路径、`res://`、`user://` 或 `builtin://`
@export var sample_path: String = ""

## 生成器名，仅在 `sample_path` 为空或 `builtin://` 时生效
@export var generator_id: String = ""

## 该区间是否用于鼓组
@export var is_drum_region: bool = false


# ============================================================
# 命中规则
# ============================================================

## MIDI 音高下界，包含端点
@export var note_min: int = 0

## MIDI 音高上界，包含端点
@export var note_max: int = 127

## 力度下界，包含端点
@export var velocity_min: int = 1

## 力度上界，包含端点
@export var velocity_max: int = 127

## 基准根音，用来计算 `pitch_scale`
@export var root_note: int = 60


# ============================================================
# 播放参数
# ============================================================

## 区间固定增益（dB）
@export var gain_db: float = 0.0

## 区间固定声像，范围建议 -1 到 1
@export var pan: float = 0.0

## 鼓组互斥组，同一组的新音会切掉旧音
@export var cut_group: String = ""


# ============================================================
# 查询
# ============================================================

## 判断当前区间能否命中目标音符和力度
func matches(note: int, velocity: int) -> bool:
	return (
		note >= note_min
		and note <= note_max
		and velocity >= velocity_min
		and velocity <= velocity_max
	)
