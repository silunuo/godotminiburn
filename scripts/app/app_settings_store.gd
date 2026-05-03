## AppSettingsStore - 持久化主界面的最近使用状态
## 负责: 保存最近 MIDI、最近采样库、导出目录、原生命令路径、任务输出目录和轨道路由缓存
## 数据来源: `user://app_state.cfg`
## 路径: res://scripts/app/app_settings_store.gd
class_name AppSettingsStore
extends RefCounted

const SAVE_PATH: String = "user://app_state.cfg"
const SECTION_MAIN: String = "main"
const KEY_RECENT_MIDI: String = "recent_midi"
const KEY_RECENT_LIBRARY: String = "recent_library"
const KEY_EXPORT_DIR: String = "export_dir"
const KEY_NATIVE_EXECUTABLE: String = "native_executable"
const KEY_NATIVE_OUTPUT_ROOT: String = "native_output_root"
const KEY_NATIVE_CONFIG_PATH: String = "native_config_path"
const KEY_LAST_AUDIO_INPUT: String = "last_audio_input"
const KEY_LAST_RESULT_DIR: String = "last_result_dir"
const KEY_ROUTE_CACHE: String = "route_cache"


# ============================================================
# 运行时
# ============================================================

## 配置缓存，避免同一帧内重复读写磁盘
var _config: ConfigFile = ConfigFile.new()

## 是否已经尝试过加载配置文件
var _loaded: bool = false


# ============================================================
# 生命周期
# ============================================================

## 首次访问前先加载配置文件；不存在时直接走空配置
func _ensure_loaded() -> void:
	if _loaded:
		return
	_loaded = true
	var load_error: Error = _config.load(SAVE_PATH)
	if load_error != OK and load_error != ERR_FILE_NOT_FOUND:
		push_warning("AppSettingsStore 读取失败: %s" % error_string(load_error))


# ============================================================
# 主状态
# ============================================================

## 最近一次打开的 MIDI 路径
func get_recent_midi() -> String:
	return str(_get_value(KEY_RECENT_MIDI, ""))


## 记录最近一次打开的 MIDI 路径
func set_recent_midi(path: String) -> void:
	_set_value(KEY_RECENT_MIDI, path)


## 最近一次导入的采样库路径
func get_recent_library() -> String:
	return str(_get_value(KEY_RECENT_LIBRARY, ""))


## 记录最近一次导入的采样库路径
func set_recent_library(path: String) -> void:
	_set_value(KEY_RECENT_LIBRARY, path)


## 最近一次导出的目录
func get_export_dir() -> String:
	return str(_get_value(KEY_EXPORT_DIR, ""))


## 记录最近一次导出的目录
func set_export_dir(path: String) -> void:
	_set_value(KEY_EXPORT_DIR, path)


## 原生命令文件路径
func get_native_executable() -> String:
	return str(_get_value(KEY_NATIVE_EXECUTABLE, ""))


## 记录原生命令文件路径
func set_native_executable(path: String) -> void:
	_set_value(KEY_NATIVE_EXECUTABLE, path)


## 原生任务输出根目录
func get_native_output_root() -> String:
	return str(_get_value(KEY_NATIVE_OUTPUT_ROOT, ""))


## 记录原生任务输出根目录
func set_native_output_root(path: String) -> void:
	_set_value(KEY_NATIVE_OUTPUT_ROOT, path)


## 原生任务配置路径
func get_native_config_path() -> String:
	return str(_get_value(KEY_NATIVE_CONFIG_PATH, ""))


## 记录原生任务配置路径
func set_native_config_path(path: String) -> void:
	_set_value(KEY_NATIVE_CONFIG_PATH, path)


## 最近一次输入的音频路径
func get_last_audio_input() -> String:
	return str(_get_value(KEY_LAST_AUDIO_INPUT, ""))


## 记录最近一次输入的音频路径
func set_last_audio_input(path: String) -> void:
	_set_value(KEY_LAST_AUDIO_INPUT, path)


## 最近一次任务结果目录
func get_last_result_dir() -> String:
	return str(_get_value(KEY_LAST_RESULT_DIR, ""))


## 记录最近一次任务结果目录
func set_last_result_dir(path: String) -> void:
	_set_value(KEY_LAST_RESULT_DIR, path)


# ============================================================
# 轨道路由缓存
# ============================================================

## 读取某个 MIDI 的轨道路由缓存；没有时返回空数组
func get_routes_for_song(song_path: String) -> Array[Dictionary]:
	_ensure_loaded()
	var route_cache: Dictionary = _read_route_cache()
	if not route_cache.has(song_path):
		return []

	var raw_routes: Variant = route_cache[song_path]
	var routes: Array[Dictionary] = []
	if typeof(raw_routes) != TYPE_ARRAY:
		return routes

	for raw_route: Variant in raw_routes:
		if typeof(raw_route) == TYPE_DICTIONARY:
			routes.append((raw_route as Dictionary).duplicate(true))
	return routes


## 保存某个 MIDI 的轨道路由缓存
func set_routes_for_song(song_path: String, routes: Array[Dictionary]) -> void:
	_ensure_loaded()
	if song_path.is_empty():
		return

	var route_cache: Dictionary = _read_route_cache()
	var copied_routes: Array[Dictionary] = []
	for route: Dictionary in routes:
		copied_routes.append(route.duplicate(true))
	route_cache[song_path] = copied_routes

	_config.set_value(SECTION_MAIN, KEY_ROUTE_CACHE, route_cache)
	_save()


## 删除某个 MIDI 的轨道路由缓存
func clear_routes_for_song(song_path: String) -> void:
	_ensure_loaded()
	var route_cache: Dictionary = _read_route_cache()
	if not route_cache.erase(song_path):
		return
	_config.set_value(SECTION_MAIN, KEY_ROUTE_CACHE, route_cache)
	_save()


# ============================================================
# 内部辅助
# ============================================================

## 统一读取配置项
func _get_value(key: String, default_value: Variant) -> Variant:
	_ensure_loaded()
	return _config.get_value(SECTION_MAIN, key, default_value)


## 统一写入配置项并立刻落盘
func _set_value(key: String, value: Variant) -> void:
	_ensure_loaded()
	_config.set_value(SECTION_MAIN, key, value)
	_save()


## 读取整个轨道路由字典
func _read_route_cache() -> Dictionary:
	var cache: Variant = _config.get_value(SECTION_MAIN, KEY_ROUTE_CACHE, {})
	if typeof(cache) == TYPE_DICTIONARY:
		return (cache as Dictionary).duplicate(true)
	return {}


## 保存配置文件
func _save() -> void:
	var save_error: Error = _config.save(SAVE_PATH)
	if save_error != OK:
		push_warning("AppSettingsStore 保存失败: %s" % error_string(save_error))
