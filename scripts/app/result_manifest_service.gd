## ResultManifestService - 统一整理原生任务 manifest
## 负责: 把 `doctor` / `separate` / `transcribe` / `pipeline` 的 manifest 压成界面能直接消费的数据
## 数据来源: 原生辅助命令写出的 `manifest.json`
## 路径: res://scripts/app/result_manifest_service.gd
class_name ResultManifestService
extends RefCounted


# ============================================================
# 对外接口
# ============================================================

## 从 manifest 里抽 stem 数组；优先读顶层，顶层没有再读 `separation`
func collect_stems(manifest: Dictionary) -> Array[Dictionary]:
	var stems: Array[Dictionary] = []
	var raw_stems: Variant = manifest.get("stems", [])
	if typeof(raw_stems) == TYPE_ARRAY:
		for stem: Variant in raw_stems:
			if typeof(stem) == TYPE_DICTIONARY:
				stems.append((stem as Dictionary).duplicate(true))

	if stems.is_empty() and manifest.has("separation"):
		var separation_block: Dictionary = manifest.get("separation", {})
		raw_stems = separation_block.get("stems", [])
		if typeof(raw_stems) == TYPE_ARRAY:
			for stem: Variant in raw_stems:
				if typeof(stem) == TYPE_DICTIONARY:
					stems.append((stem as Dictionary).duplicate(true))
	return stems


## 从 manifest 里抽转谱轨道；优先读顶层，顶层没有再读 `transcription`
func collect_tracks(manifest: Dictionary) -> Array[Dictionary]:
	var tracks: Array[Dictionary] = []
	var raw_tracks: Variant = manifest.get("tracks", [])
	if typeof(raw_tracks) == TYPE_ARRAY:
		for track: Variant in raw_tracks:
			if typeof(track) == TYPE_DICTIONARY:
				tracks.append((track as Dictionary).duplicate(true))

	if tracks.is_empty() and manifest.has("transcription"):
		var transcription_block: Dictionary = manifest.get("transcription", {})
		raw_tracks = transcription_block.get("tracks", [])
		if typeof(raw_tracks) == TYPE_ARRAY:
			for track: Variant in raw_tracks:
				if typeof(track) == TYPE_DICTIONARY:
					tracks.append((track as Dictionary).duplicate(true))
	return tracks


## 取结果输出目录；先读顶层，再读嵌套块，最后回退到外部传进来的目录
func resolve_output_dir(manifest: Dictionary, fallback_output_dir: String = "") -> String:
	var output_dir: String = str(manifest.get("output_dir", ""))
	if not output_dir.is_empty():
		return output_dir
	if manifest.has("separation"):
		var separation_block: Dictionary = manifest.get("separation", {})
		output_dir = str(separation_block.get("output_dir", ""))
		if not output_dir.is_empty():
			return output_dir
	if manifest.has("transcription"):
		var transcription_block: Dictionary = manifest.get("transcription", {})
		output_dir = str(transcription_block.get("output_dir", ""))
		if not output_dir.is_empty():
			return output_dir
	return fallback_output_dir


## 取合并 MIDI 路径；顶层没有时再看 `transcription`
func get_merged_midi_path(manifest: Dictionary) -> String:
	var merged_path: String = str(manifest.get("merged_midi_path", ""))
	if not merged_path.is_empty():
		return merged_path
	if manifest.has("transcription"):
		return str((manifest.get("transcription", {}) as Dictionary).get("merged_midi_path", ""))
	return ""


## 生成结果摘要，主界面只管直接显示
func build_summary(
	manifest: Dictionary,
	output_dir: String,
	stems: Array[Dictionary],
	tracks: Array[Dictionary]
) -> String:
	if manifest.is_empty():
		return "还没有任务结果"

	var lines: PackedStringArray = PackedStringArray()
	lines.append(
		"命令：%s | 状态：%s | stem：%d | MIDI 轨：%d" % [
			str(manifest.get("command", "")),
			str(manifest.get("status", "")),
			stems.size(),
			tracks.size()
		]
	)
	lines.append("目录：%s" % (output_dir if not output_dir.is_empty() else "(empty)"))

	var config_path: String = str(manifest.get("config_path", ""))
	if not config_path.is_empty():
		lines.append("配置：%s" % config_path)

	if str(manifest.get("command", "")) == "doctor":
		lines.append("ffmpeg：%s" % ("ok" if bool(manifest.get("ffmpeg_available", false)) else "missing"))
		var raw_models: Variant = manifest.get("models", [])
		if typeof(raw_models) == TYPE_ARRAY:
			lines.append("模型：%d 条" % (raw_models as Array).size())

	return "\n".join(lines)


## 把 doctor 结果压成简单列表，主界面拿来生成行
func collect_doctor_rows(manifest: Dictionary) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	if str(manifest.get("command", "")) != "doctor":
		return rows

	rows.append({
		"label": "ffmpeg",
		"detail": "ok" if bool(manifest.get("ffmpeg_available", false)) else "missing"
	})

	var registry_path: String = str(manifest.get("registry_path", ""))
	if not registry_path.is_empty():
		rows.append({
			"label": "model_registry",
			"detail": registry_path,
			"path": registry_path
		})

	var raw_models: Variant = manifest.get("models", [])
	if typeof(raw_models) != TYPE_ARRAY:
		return rows

	for raw_model: Variant in raw_models:
		if typeof(raw_model) != TYPE_DICTIONARY:
			continue
		var model_info: Dictionary = raw_model as Dictionary
		var detail: String = "%s | %s | runtime=%s | enabled=%s | file=%s" % [
			str(model_info.get("task", "")),
			str(model_info.get("name", "")),
			str(model_info.get("runtime", "")),
			"yes" if bool(model_info.get("enabled", false)) else "no",
			"ok" if bool(model_info.get("exists", false)) else "missing"
		]
		rows.append({
			"label": "model",
			"detail": detail,
			"path": str(model_info.get("resolved_path", ""))
		})
	return rows
