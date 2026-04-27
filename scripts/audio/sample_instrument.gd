## SampleInstrument - 描述一把乐器或一套鼓组
## 负责: 乐器键、显示名、鼓组标记和区间选择
## 数据来源: scripts/audio/sample_library_importer.gd 生成的缓存资源
## 路径: res://scripts/audio/sample_instrument.gd
class_name SampleInstrument
extends Resource


# ============================================================
# 元数据
# ============================================================

## 乐器键，用作轨道映射和缓存查找
@export var key: String = ""

## 乐器显示名
@export var display_name: String = ""

## 当前乐器是否为鼓组
@export var is_drum_kit: bool = false


# ============================================================
# 区间集合
# ============================================================

## 当前乐器的全部采样区间
@export var regions: Array[SampleRegion] = []


# ============================================================
# 查询
# ============================================================

## 根据音高和力度挑一个最合适的区间
func pick_region(note: int, velocity: int) -> SampleRegion:
	var fallback: SampleRegion = null
	for region: SampleRegion in regions:
		if fallback == null:
			fallback = region
		if region.matches(note, velocity):
			return region
	return fallback
