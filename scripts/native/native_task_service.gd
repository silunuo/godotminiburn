## NativeTaskService - 用异步管道轮询原生命令
## 负责: 启动 doctor / separate / transcribe / pipeline，读取 stdout JSON 进度，回收 manifest
## 场景关系:
##   MainWindow (Control)
##   └── NativeTaskService (Node) <- 运行时动态挂入
## 路径: res://scripts/native/native_task_service.gd
class_name NativeTaskService
extends Node

signal task_started(task_id: String, task_info: Dictionary)
signal task_progress(task_id: String, payload: Dictionary)
signal task_finished(task_id: String, manifest: Dictionary)
signal task_failed(task_id: String, message: String, manifest: Dictionary)

const POLL_INTERVAL_SECONDS: float = 0.05


# ============================================================
# 外部依赖
# ============================================================

## 统一的命令构建器
var runner: NativeTaskRunner = NativeTaskRunner.new()


# ============================================================
# 运行时
# ============================================================

## 当前活动任务，首版先只跑一个，省掉任务互抢和多路日志排序
var _active_task: Dictionary = {}

## 上一次轮询时间，避免每帧都去读管道
var _last_poll_time: float = 0.0


# ============================================================
# 生命周期
# ============================================================

func _ready() -> void:
	set_process(true)


func _process(_delta: float) -> void:
	if _active_task.is_empty():
		return

	var now_seconds: float = Time.get_ticks_usec() / 1000000.0
	if now_seconds - _last_poll_time < POLL_INTERVAL_SECONDS:
		return
	_last_poll_time = now_seconds
	_poll_active_task()


# ============================================================
# 任务入口
# ============================================================

## 启动一个异步原生任务；成功时返回 `{ ok, task_id, output_dir }`
func start_command(
	command: String,
	audio_path: String = "",
	output_root: String = "",
	config_path: String = "",
	executable_path: String = ""
) -> Dictionary:
	if not _active_task.is_empty():
		return {
			"ok": false,
			"task_id": "",
			"output_dir": "",
			"error": "当前还有任务在跑，先等它结束"
		}

	var process_result: Dictionary = runner.start_process(
		command,
		audio_path,
		output_root,
		config_path,
		executable_path
	)
	if not bool(process_result.get("ok", false)):
		return process_result

	var task_id: String = "%s_%d" % [command, Time.get_unix_time_from_system()]
	_active_task = {
		"task_id": task_id,
		"command": command,
		"audio_path": audio_path,
		"output_dir": str(process_result.get("output_dir", "")),
		"pid": int(process_result.get("pid", -1)),
		"stdio": process_result.get("stdio", null),
		"stderr": process_result.get("stderr", null),
		"stdout_buffer": "",
		"stderr_buffer": "",
		"manifest_path": str(process_result.get("manifest_path", "")),
		"started_at": Time.get_unix_time_from_system()
	}

	emit_signal("task_started", task_id, {
		"command": command,
		"audio_path": audio_path,
		"output_dir": _active_task["output_dir"]
	})
	return {
		"ok": true,
		"task_id": task_id,
		"output_dir": _active_task["output_dir"],
		"error": ""
	}


## 当前是否有任务还没结束
func has_active_task() -> bool:
	return not _active_task.is_empty()


# ============================================================
# 轮询
# ============================================================

## 轮询 stdout、stderr 和进程状态
func _poll_active_task() -> void:
	_poll_stream("stdio", "stdout")
	_poll_stream("stderr", "stderr")

	var pid: int = int(_active_task.get("pid", -1))
	if pid < 0:
		_finish_failure("任务 PID 无效", {})
		return

	if OS.is_process_running(pid):
		return

	# 进程结束后再补读一遍剩余内容，避免最后几行没被界面拿到。
	_poll_stream("stdio", "stdout")
	_poll_stream("stderr", "stderr")

	var exit_code: int = OS.get_process_exit_code(pid)
	var manifest: Dictionary = runner.read_manifest(str(_active_task.get("output_dir", "")))
	if exit_code == 0 and manifest.is_empty():
		_finish_failure("任务退出了，但没找到 manifest.json", {})
		return
	if exit_code == 0 and str(manifest.get("status", "ok")) != "error":
		var finished_task_id: String = str(_active_task.get("task_id", ""))
		_active_task = {}
		emit_signal("task_finished", finished_task_id, manifest)
		return

	var error_message: String = "原生任务失败，退出码: %d" % exit_code
	if manifest.has("error"):
		error_message = str(manifest.get("error", error_message))
	_finish_failure(error_message, manifest)


## 把 stdout/stderr 里的新增文本切成完整行
func _poll_stream(task_stream_key: String, payload_stream_key: String) -> void:
	var stream: FileAccess = _active_task.get(task_stream_key, null) as FileAccess
	if stream == null:
		return

	var available_bytes: int = stream.get_length()
	if available_bytes <= 0:
		return

	var chunk: String = stream.get_buffer(available_bytes).get_string_from_utf8()
	if chunk.is_empty():
		return

	var buffer_key: String = "%s_buffer" % payload_stream_key
	var buffer_text: String = str(_active_task.get(buffer_key, "")) + chunk
	var lines: PackedStringArray = buffer_text.split("\n", false)
	var has_trailing_newline: bool = buffer_text.ends_with("\n")
	var consume_count: int = lines.size()
	if not has_trailing_newline:
		consume_count -= 1

	for line_index: int in range(max(consume_count, 0)):
		var line: String = lines[line_index].strip_edges()
		if line.is_empty():
			continue
		if payload_stream_key == "stdout":
			_emit_progress_from_line(line)
		else:
			emit_signal("task_progress", str(_active_task.get("task_id", "")), {
				"type": "stderr",
				"message": line
			})

	if has_trailing_newline:
		_active_task[buffer_key] = ""
	else:
		_active_task[buffer_key] = lines[lines.size() - 1] if not lines.is_empty() else ""


## stdout 约定是 JSON 行；解析失败时按普通日志抛给界面
func _emit_progress_from_line(line: String) -> void:
	var json: JSON = JSON.new()
	var parse_error: Error = json.parse(line)
	if parse_error == OK and typeof(json.data) == TYPE_DICTIONARY:
		emit_signal("task_progress", str(_active_task.get("task_id", "")), json.data as Dictionary)
		return

	emit_signal("task_progress", str(_active_task.get("task_id", "")), {
		"type": "stdout",
		"message": line
	})


## 统一结束失败任务
func _finish_failure(message: String, manifest: Dictionary) -> void:
	var failed_task_id: String = str(_active_task.get("task_id", ""))
	_active_task = {}
	emit_signal("task_failed", failed_task_id, message, manifest)
