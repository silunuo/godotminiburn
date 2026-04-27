## WavExporter - 用 AudioEffectRecord 做实时 WAV 导出
## 负责: 挂录音效果、跑一遍 transport、补尾音并把结果保存到磁盘
## 约束: 首版只做实时导出，导出期间会独占当前 transport
## 路径: res://scripts/export/wav_exporter.gd
class_name WavExporter
extends RefCounted

const EXPORT_TAIL_SECONDS: float = 1.2


# ============================================================
# 导出
# ============================================================

## 用现有 transport 做总混音导出；返回形态 `{ ok, path, error }`
func export_with_transport(transport: MidiTransport, output_path: String) -> Dictionary:
	if transport == null or transport.song == null or transport.sampler == null:
		return _fail("没有可导出的歌曲")

	var record_effect: AudioEffectRecord = _ensure_record_effect()
	if record_effect == null:
		return _fail("无法创建 AudioEffectRecord")

	record_effect.set_recording_active(true)
	transport.stop()
	transport.seek(0.0)
	transport.play()

	await transport.playback_finished
	var scene_tree: SceneTree = Engine.get_main_loop() as SceneTree
	await scene_tree.create_timer(EXPORT_TAIL_SECONDS).timeout

	transport.pause()
	record_effect.set_recording_active(false)
	var recording: AudioStreamWAV = record_effect.get_recording()
	if recording == null:
		return _fail("录音结果为空")

	var save_error: Error = recording.save_to_wav(output_path)
	if save_error != OK:
		return _fail("WAV 保存失败: %s" % error_string(save_error))

	return {
		"ok": true,
		"path": output_path,
		"error": ""
	}


# ============================================================
# 录音效果
# ============================================================

## 确保 Master 总线上有一个录音效果
func _ensure_record_effect() -> AudioEffectRecord:
	var bus_index: int = AudioServer.get_bus_index(&"Master")
	for effect_index: int in range(AudioServer.get_bus_effect_count(bus_index)):
		var existing: AudioEffect = AudioServer.get_bus_effect(bus_index, effect_index)
		if existing is AudioEffectRecord:
			return existing as AudioEffectRecord

	var created: AudioEffectRecord = AudioEffectRecord.new()
	created.format = AudioStreamWAV.FORMAT_16_BITS
	AudioServer.add_bus_effect(bus_index, created)
	return created


## 统一失败返回结构
func _fail(message: String) -> Dictionary:
	return {
		"ok": false,
		"path": "",
		"error": message
	}
