## NativeTaskRunner - 调用原生辅助命令行的统一入口
## 负责: 组装 `doctor`、`separate`、`transcribe`、`pipeline` 命令，并统一管理输出目录和 manifest
## 约束: 既保留阻塞式接口，也提供管道启动入口，方便上层界面拿实时进度
## 路径: res://scripts/native/native_task_runner.gd
class_name NativeTaskRunner
extends RefCounted

const DEFAULT_WINDOWS_CLI: String = "res://native/audio_tools_cli/bin/audio_tools_cli.exe"
const DEFAULT_OUTPUT_ROOT: String = "user://native_jobs"
const MANIFEST_FILE_NAME: String = "manifest.json"
const DEFAULT_CONFIG_DIR: String = "res://native/audio_tools_cli/configs"


# ============================================================
# 命令入口
# ============================================================

## 执行环境诊断命令
func doctor(output_root: String = "", executable_path: String = "") -> Dictionary:
	return _run_command("doctor", "", output_root, "", executable_path)


## 执行源分离命令
func separate(audio_path: String, output_root: String, config_path: String = "", executable_path: String = "") -> Dictionary:
	return _run_command("separate", audio_path, output_root, config_path, executable_path)


## 执行转谱命令
func transcribe(audio_path: String, output_root: String, config_path: String = "", executable_path: String = "") -> Dictionary:
	return _run_command("transcribe", audio_path, output_root, config_path, executable_path)


## 执行整条分离加转谱流水线
func pipeline(audio_path: String, output_root: String, config_path: String = "", executable_path: String = "") -> Dictionary:
	return _run_command("pipeline", audio_path, output_root, config_path, executable_path)


## 异步启动一个任务，给任务服务拿管道和 PID
func start_process(
	command: String,
	audio_path: String,
	output_root: String,
	config_path: String = "",
	executable_path: String = ""
) -> Dictionary:
	var request: Dictionary = build_request(command, audio_path, output_root, config_path, executable_path)
	if not bool(request.get("ok", false)):
		return request

	var process: Dictionary = OS.execute_with_pipe(
		str(request.get("executable_path", "")),
		request.get("arguments", PackedStringArray()),
		false
	)
	if process.is_empty():
		return {
			"ok": false,
			"error": "原生命令启动失败: %s" % str(request.get("executable_path", "")),
			"output_dir": str(request.get("output_dir", "")),
			"manifest_path": str(request.get("manifest_path", ""))
		}

	process["ok"] = true
	process["error"] = ""
	process["output_dir"] = request.get("output_dir", "")
	process["manifest_path"] = request.get("manifest_path", "")
	process["arguments"] = request.get("arguments", PackedStringArray())
	process["executable_path"] = request.get("executable_path", "")
	return process


## 默认任务根目录
func default_output_root() -> String:
	return ProjectSettings.globalize_path(DEFAULT_OUTPUT_ROOT)


## 默认配置目录
func default_config_dir() -> String:
	return ProjectSettings.globalize_path(DEFAULT_CONFIG_DIR)


## 枚举默认配置目录里的 JSON，给界面做预设按钮
func list_default_configs() -> Array[Dictionary]:
	var configs: Array[Dictionary] = []
	var config_dir: String = default_config_dir()
	if not DirAccess.dir_exists_absolute(config_dir):
		return configs

	var dir: DirAccess = DirAccess.open(config_dir)
	if dir == null:
		return configs

	dir.list_dir_begin()
	while true:
		var file_name: String = dir.get_next()
		if file_name.is_empty():
			break
		if dir.current_is_dir():
			continue
		if file_name.get_extension().to_lower() != "json":
			continue

		var full_path: String = config_dir.path_join(file_name)
		configs.append({
			"path": full_path,
			"label": _read_config_label(full_path),
			"file_name": file_name
		})
	dir.list_dir_end()

	configs.sort_custom(func(left: Dictionary, right: Dictionary) -> bool:
		return str(left.get("label", "")) < str(right.get("label", ""))
	)
	return configs


## 解析原生命令路径，支持 `res://`、`user://` 和绝对路径
func resolve_executable_path(executable_path: String = "") -> String:
	var target_path: String = executable_path.strip_edges()
	if target_path.is_empty():
		target_path = DEFAULT_WINDOWS_CLI
	return normalize_path(target_path)


## 统一把 `res://`、`user://` 和绝对路径压成文件系统路径
func normalize_path(path: String) -> String:
	var target_path: String = path.strip_edges()
	if target_path.begins_with("res://") or target_path.begins_with("user://"):
		return ProjectSettings.globalize_path(target_path)
	return target_path


## 打开目录或文件，方便界面跳到任务结果
func open_in_shell(path: String) -> Error:
	var target_path: String = normalize_path(path)
	if target_path.is_empty():
		return ERR_INVALID_PARAMETER
	return OS.shell_show_in_file_manager(target_path, true)


## 读取任务输出目录里的 manifest
func read_manifest(output_dir: String) -> Dictionary:
	var manifest_path: String = resolve_manifest_path(output_dir)
	return read_manifest_file(manifest_path)


## 直接读取某个 manifest 文件；给历史结果回读和手动导入共用
func read_manifest_file(path: String) -> Dictionary:
	var manifest_path: String = normalize_path(path)
	if manifest_path.is_empty() or not FileAccess.file_exists(manifest_path):
		return {}

	var manifest_text: String = FileAccess.get_file_as_string(manifest_path)
	if manifest_text.is_empty():
		return {}

	var json: JSON = JSON.new()
	if json.parse(manifest_text) != OK or typeof(json.data) != TYPE_DICTIONARY:
		return {
			"status": "error",
			"error": "manifest.json parse failed",
			"manifest_path": manifest_path
		}
	return json.data as Dictionary


## 把目录或文件路径压成 manifest.json 路径，方便界面少做判断
func resolve_manifest_path(path: String) -> String:
	var resolved_path: String = normalize_path(path)
	if resolved_path.is_empty():
		return ""
	if resolved_path.get_file().to_lower() == MANIFEST_FILE_NAME:
		return resolved_path
	return resolved_path.path_join(MANIFEST_FILE_NAME)


## 组装一条完整任务请求，给阻塞和异步接口共用
func build_request(
	command: String,
	audio_path: String,
	output_root: String,
	config_path: String = "",
	executable_path: String = ""
) -> Dictionary:
	var resolved_executable: String = resolve_executable_path(executable_path)
	if resolved_executable.is_empty() or not FileAccess.file_exists(resolved_executable):
		return {
			"ok": false,
			"error": "native executable missing: %s" % (executable_path if not executable_path.is_empty() else DEFAULT_WINDOWS_CLI)
		}

	if command != "doctor" and audio_path.strip_edges().is_empty():
		return {
			"ok": false,
			"error": "command %s needs an audio path" % command
		}

	var output_dir: String = build_output_dir(command, audio_path, output_root)
	DirAccess.make_dir_recursive_absolute(output_dir)

	var resolved_config_path: String = config_path.strip_edges()
	resolved_config_path = normalize_path(resolved_config_path)
	if not resolved_config_path.is_empty() and not FileAccess.file_exists(resolved_config_path):
		return {
			"ok": false,
			"error": "config file missing: %s" % resolved_config_path
		}

	return {
		"ok": true,
		"error": "",
		"command": command,
		"audio_path": audio_path,
		"output_dir": output_dir,
		"manifest_path": output_dir.path_join(MANIFEST_FILE_NAME),
		"executable_path": resolved_executable,
		"arguments": build_arguments(command, audio_path, output_dir, resolved_config_path)
	}


## 根据命令和输入文件生成独立输出目录
func build_output_dir(command: String, audio_path: String, output_root: String = "") -> String:
	var root_dir: String = output_root.strip_edges()
	if root_dir.is_empty():
		root_dir = default_output_root()
	elif root_dir.begins_with("res://") or root_dir.begins_with("user://"):
		root_dir = ProjectSettings.globalize_path(root_dir)

	var source_name: String = command if audio_path.is_empty() else audio_path.get_file().get_basename()
	var job_dir_name: String = "%s_%s_%s" % [
		command,
		_timestamp_string(),
		_slugify(source_name)
	]
	return root_dir.path_join(job_dir_name)


## 统一生成命令参数列表
func build_arguments(command: String, audio_path: String, output_dir: String, config_path: String = "") -> PackedStringArray:
	var arguments: PackedStringArray = PackedStringArray([command])
	if command == "doctor":
		arguments.append(output_dir)
	else:
		arguments.append(audio_path)
		arguments.append(output_dir)
	if not config_path.is_empty():
		arguments.append(config_path)
	return arguments


# ============================================================
# 内部辅助
# ============================================================

## 组装参数并同步执行命令
func _run_command(command: String, audio_path: String, output_root: String, config_path: String, executable_path: String) -> Dictionary:
	var request: Dictionary = build_request(command, audio_path, output_root, config_path, executable_path)
	if not bool(request.get("ok", false)):
		return {
			"ok": false,
			"exit_code": -1,
			"output": "",
			"manifest": {},
			"output_dir": "",
			"error": str(request.get("error", "build request failed"))
		}

	var output: Array = []
	var exit_code: int = OS.execute(
		str(request.get("executable_path", "")),
		request.get("arguments", PackedStringArray()),
		output,
		true,
		false
	)
	var manifest: Dictionary = read_manifest(str(request.get("output_dir", "")))
	return {
		"ok": exit_code == 0,
		"exit_code": exit_code,
		"output": "\n".join(output),
		"manifest": manifest,
		"output_dir": str(request.get("output_dir", "")),
		"error": "" if exit_code == 0 else "command failed, exit code: %d" % exit_code
	}


## 生成当前任务目录时间戳
func _timestamp_string() -> String:
	var time_dict: Dictionary = Time.get_datetime_dict_from_system()
	return "%04d%02d%02d_%02d%02d%02d" % [
		int(time_dict.get("year", 1970)),
		int(time_dict.get("month", 1)),
		int(time_dict.get("day", 1)),
		int(time_dict.get("hour", 0)),
		int(time_dict.get("minute", 0)),
		int(time_dict.get("second", 0))
	]


## 把输入文件名压成稳定目录名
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
	return out if not out.is_empty() else "task"


## 预设按钮优先显示 JSON 里的 `name`，没有就退回文件名
func _read_config_label(path: String) -> String:
	var label: String = path.get_file().get_basename()
	if not FileAccess.file_exists(path):
		return label

	var json_text: String = FileAccess.get_file_as_string(path)
	if json_text.is_empty():
		return label

	var json: JSON = JSON.new()
	if json.parse(json_text) != OK or typeof(json.data) != TYPE_DICTIONARY:
		return label

	var config_data: Dictionary = json.data as Dictionary
	var config_name: String = str(config_data.get("name", ""))
	return config_name if not config_name.is_empty() else label
