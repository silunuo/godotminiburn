## SampleLibraryCache - 保存导入后的采样库缓存
## 负责: 记录库名、来源路径、导入时间和乐器列表
## 设计约束: 首版缓存放在 `user://sample_cache`，避免写回 `res://`
## 路径: res://scripts/audio/sample_library_cache.gd
class_name SampleLibraryCache
extends Resource


# ============================================================
# 库信息
# ============================================================

## 采样库显示名
@export var library_name: String = ""

## 原始清单路径
@export var manifest_path: String = ""

## 缓存导入时间，方便检查是否需要重建
@export var imported_at_iso8601: String = ""


# ============================================================
# 乐器集合
# ============================================================

## 可用乐器列表
@export var instruments: Array[SampleInstrument] = []


# ============================================================
# 查询
# ============================================================

## 按乐器键查缓存；找不到时返回 `null`
func get_instrument(key: String) -> SampleInstrument:
	for instrument: SampleInstrument in instruments:
		if instrument.key == key:
			return instrument
	return null


## 当前缓存里是否存在指定乐器键
func has_instrument(key: String) -> bool:
	return get_instrument(key) != null


## 给界面下拉框用的乐器选项 `{ key, label, is_drum_kit }`
func build_instrument_options() -> Array[Dictionary]:
	var options: Array[Dictionary] = []
	for instrument: SampleInstrument in instruments:
		options.append({
			"key": instrument.key,
			"label": instrument.display_name if not instrument.display_name.is_empty() else instrument.key,
			"is_drum_kit": instrument.is_drum_kit
		})
	return options
