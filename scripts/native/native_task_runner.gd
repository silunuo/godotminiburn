## NativeTaskRunner - 调用原生辅助命令行的统一入口
## 负责: 组装 `separate`、`transcribe` 命令并把结果交给上层界面
## 约束: 首版先走阻塞式 `OS.execute`，后面需要长任务时再改线程或独立进程
## 路径: res://scripts/native/native_task_runner.gd
class_name NativeTaskRunner
extends RefCounted

const DEFAULT_WINDOWS_CLI: String = "res://native/audio_tools_cli/bin/audio_tools_cli.exe"


# ============================================================
# 命令入口
# ============================================================

## 执行源分离命令
func separate(audio_path: String, output_dir: String, config_path: String = "", executable_path: String = "") -> Dictionary:
	return _run_command("separate", audio_path, output_dir, config_path, executable_path)


## 执行转谱命令
func transcribe(audio_path: String, output_dir: String, config_path: String = "", executable_path: String = "") -> Dictionary:
	return _run_command("transcribe", audio_path, output_dir, config_path, executable_path)


# ============================================================
# 内部辅助
# ============================================================

## 组装参数并同步执行命令
func _run_command(command: String, audio_path: String, output_dir: String, config_path: String, executable_path: String) -> Dictionary:
	var resolved_executable: String = executable_path if not executable_path.is_empty() else DEFAULT_WINDOWS_CLI
	var executable_fs_path: String = ProjectSettings.globalize_path(resolved_executable)
	if not FileAccess.file_exists(executable_fs_path):
		return {
			"ok": false,
			"exit_code": -1,
			"output": "",
			"error": "原生辅助命令不存在: %s" % resolved_executable
		}

	var output_dir_fs_path: String = output_dir
	if output_dir.begins_with("res://") or output_dir.begins_with("user://"):
		output_dir_fs_path = ProjectSettings.globalize_path(output_dir)
	DirAccess.make_dir_recursive_absolute(output_dir_fs_path)
	var output: Array = []
	var arguments: PackedStringArray = PackedStringArray([command, audio_path, output_dir_fs_path])
	if not config_path.is_empty():
		arguments.append(config_path)

	var exit_code: int = OS.execute(executable_fs_path, arguments, output, true, false)
	return {
		"ok": exit_code == 0,
		"exit_code": exit_code,
		"output": "\n".join(output),
		"error": "" if exit_code == 0 else "命令执行失败，退出码: %d" % exit_code
	}
