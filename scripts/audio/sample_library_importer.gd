## SampleLibraryImporter - 导入 Strudel 风格采样清单并写成本地缓存
## 负责: 读取 JSON、解析乐器区间、支持 `builtin://` 扩展并落地 `user://sample_cache`
## 限制: 首版主要支持 WAV 采样和项目内置生成器
## 路径: res://scripts/audio/sample_library_importer.gd
class_name SampleLibraryImporter
extends RefCounted

const CACHE_DIR: String = "user://sample_cache"


# ============================================================
# 公开接口
# ============================================================

## 导入采样库清单；返回形态 `{ ok, cache, cache_path, error }`
func import_manifest(manifest_path: String) -> Dictionary:
	if not FileAccess.file_exists(manifest_path):
		return _fail("找不到采样清单: %s" % manifest_path)

	var file_text: String = FileAccess.get_file_as_string(manifest_path)
	if file_text.is_empty():
		return _fail("采样清单为空: %s" % manifest_path)

	var json: JSON = JSON.new()
	var parse_error: Error = json.parse(file_text)
	if parse_error != OK:
		return _fail("采样清单 JSON 解析失败: %s" % json.get_error_message())

	var root: Variant = json.data
	if typeof(root) != TYPE_DICTIONARY:
		return _fail("采样清单根节点必须是 Dictionary")

	var root_dict: Dictionary = root
	var cache: SampleLibraryCache = SampleLibraryCache.new()
	var library_name: String = str(root_dict.get("name", "Imported Sample Library"))
	var base_path: String = str(root_dict.get("_base", ""))
	var manifest_base_dir: String = manifest_path.get_base_dir()

	cache.library_name = library_name
	cache.manifest_path = manifest_path
	cache.imported_at_iso8601 = Time.get_datetime_string_from_system()

	var instruments_block: Dictionary = root_dict.get("instruments", {})
	if typeof(instruments_block) != TYPE_DICTIONARY:
		return _fail("采样清单的 instruments 字段必须是 Dictionary")

	for instrument_key: Variant in instruments_block.keys():
		var entry: Variant = instruments_block[instrument_key]
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		var instrument: SampleInstrument = _parse_instrument(
			str(instrument_key),
			entry,
			base_path,
			manifest_base_dir
		)
		if instrument != null:
			cache.instruments.append(instrument)

	if cache.instruments.is_empty():
		return _fail("采样清单里没有可用乐器")

	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(CACHE_DIR))
	var cache_name: String = "%s.tres" % _slugify(library_name)
	var cache_path: String = "%s/%s" % [CACHE_DIR, cache_name]
	var save_error: Error = ResourceSaver.save(cache, cache_path)
	if save_error != OK:
		return _fail("缓存保存失败: %s" % error_string(save_error))

	return {
		"ok": true,
		"cache": cache,
		"cache_path": cache_path,
		"error": ""
	}


# ============================================================
# 乐器解析
# ============================================================

## 解析单个乐器条目
func _parse_instrument(
	instrument_key: String,
	entry: Dictionary,
	base_path: String,
	manifest_base_dir: String
) -> SampleInstrument:
	var instrument: SampleInstrument = SampleInstrument.new()
	instrument.key = instrument_key
	instrument.display_name = str(entry.get("display_name", instrument_key.capitalize()))
	instrument.is_drum_kit = bool(entry.get("is_drum_kit", instrument_key == "drums"))

	var regions_data: Array = []
	if entry.has("regions"):
		regions_data = entry.get("regions", [])
	elif entry.has("samples"):
		regions_data = entry.get("samples", [])

	for raw_region: Variant in regions_data:
		var region_dict: Dictionary = {}
		if typeof(raw_region) == TYPE_DICTIONARY:
			region_dict = raw_region
		elif typeof(raw_region) == TYPE_STRING:
			region_dict = { "sample": raw_region }
		else:
			continue

		var region: SampleRegion = SampleRegion.new()
		region.instrument_key = instrument_key
		region.display_name = str(region_dict.get("display_name", instrument.display_name))
		region.sample_path = _resolve_sample_path(
			str(region_dict.get("sample", "")),
			str(region_dict.get("generator", "")),
			base_path,
			manifest_base_dir
		)
		region.generator_id = str(region_dict.get("generator", ""))
		region.is_drum_region = bool(region_dict.get("is_drum_region", instrument.is_drum_kit))
		region.root_note = int(region_dict.get("root_note", 60))
		region.gain_db = float(region_dict.get("gain_db", 0.0))
		region.pan = float(region_dict.get("pan", 0.0))
		region.cut_group = str(region_dict.get("cut_group", ""))

		var note_range: Array = region_dict.get("note_range", [0, 127])
		if note_range.size() >= 2:
			region.note_min = int(note_range[0])
			region.note_max = int(note_range[1])

		var velocity_range: Array = region_dict.get("velocity_range", [1, 127])
		if velocity_range.size() >= 2:
			region.velocity_min = int(velocity_range[0])
			region.velocity_max = int(velocity_range[1])

		instrument.regions.append(region)

	return instrument


## 解析样本路径；`builtin://` 和 `generator` 由播放器侧兜底
func _resolve_sample_path(
	sample_path: String,
	generator_id: String,
	base_path: String,
	manifest_base_dir: String
) -> String:
	if sample_path.begins_with("builtin://"):
		return sample_path
	if sample_path.is_absolute_path():
		return sample_path
	if sample_path.begins_with("res://") or sample_path.begins_with("user://"):
		return sample_path
	if sample_path.is_empty() and not generator_id.is_empty():
		return "builtin://%s" % generator_id

	var normalized_base: String = base_path
	if not normalized_base.is_empty():
		if normalized_base.is_absolute_path() or normalized_base.begins_with("res://") or normalized_base.begins_with("user://"):
			return normalized_base.path_join(sample_path)
		return manifest_base_dir.path_join(normalized_base).path_join(sample_path)
	return manifest_base_dir.path_join(sample_path)


# ============================================================
# 辅助
# ============================================================

## 生成缓存文件名，尽量让 Windows 路径稳定
func _slugify(value: String) -> String:
	var out: String = ""
	var lowered: String = value.to_lower()
	for index: int in range(lowered.length()):
		var code_point: int = lowered.unicode_at(index)
		var is_ascii_letter: bool = code_point >= 97 and code_point <= 122
		var is_digit: bool = code_point >= 48 and code_point <= 57
		if is_ascii_letter or is_digit:
			out += char(code_point)
		else:
			out += "_"
	while out.contains("__"):
		out = out.replace("__", "_")
	out = out.trim_prefix("_").trim_suffix("_")
	return out if not out.is_empty() else "sample_library"


## 统一失败返回结构
func _fail(message: String) -> Dictionary:
	return {
		"ok": false,
		"cache": null,
		"cache_path": "",
		"error": message
	}
