## NativeTaskRunner - 调用原生辅助命令行的统一入口
## 负责: 组装 `doctor`、`separate`、`transcribe`、`pipeline` 命令，并统一管理输出目录和 manifest
## 约束: 既保留阻塞式接口，也提供管道启动入口，方便上层界面拿实时进度
## 路径: res://scripts/native/native_task_runner.gd
class_name NativeTaskRunner
extends RefCounted

const DEFAULT_WINDOWS_CLI: String = "res://native/audio_tools_cli/bin/audio_tools_cli.exe"
const DEFAULT_OUTPUT_ROOT: String = "user://native_jobs"
const MANIFEST_FILE_NAME: String = "manifest.json"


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


## 解析原生命令路径，支持 `res://`、`user://` 和绝对路径
func resolve_executable_path(executable_path: String = "") -> String:
	var target_path: String = executable_path.strip_edges()
	if target_path.is_empty():
		target_path = DEFAULT_WINDOWS_CLI
	if target_path.begins_with("res://") or target_path.begins_with("user://"):
		return ProjectSettings.globalize_path(target_path)
	return target_path


## 读取任务输出目录里的 manifest
func read_manifest(output_dir: String) -> Dictionary:
	var resolved_output_dir: String = output_dir
	if resolved_output_dir.begins_with("res://") or resolved_output_dir.begins_with("user://"):
		resolved_output_dir = ProjectSettings.globalize_path(resolved_output_dir)

	var manifest_path: String = resolved_output_dir.path_join(MANIFEST_FILE_NAME)
	if not FileAccess.file_exists(manifest_path):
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
	if resolved_config_path.begins_with("res://") or resolved_config_path.begins_with("user://"):
		resolved_config_path = ProjectSettings.globalize_path(resolved_config_path)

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
