## GeneratedSampleFactory - 生成项目内置的演示采样
## 负责: 在没有外部 WAV 的情况下提供钢琴、贝斯、吉他、键盘和鼓组占位音色
## 约束: 这里只做最小可听结果，目标是跑通采样库链路，不追求拟真
## 路径: res://scripts/audio/generated_sample_factory.gd
class_name GeneratedSampleFactory
extends RefCounted

const MIX_RATE: int = 44100


# ============================================================
# 公开接口
# ============================================================

## 根据生成器名和根音生成 `AudioStreamWAV`
static func create_stream(generator_id: String, root_note: int = 60) -> AudioStreamWAV:
	var stream: AudioStreamWAV = AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = MIX_RATE
	stream.stereo = false
	stream.loop_mode = AudioStreamWAV.LOOP_DISABLED
	stream.data = _generate_pcm_16(generator_id, root_note)
	return stream


# ============================================================
# 波形生成
# ============================================================

## 生成 16-bit PCM 单声道数据
static func _generate_pcm_16(generator_id: String, root_note: int) -> PackedByteArray:
	var duration: float = 1.8
	if generator_id == "kick":
		duration = 0.45
	elif generator_id == "snare":
		duration = 0.35
	elif generator_id == "hat_closed":
		duration = 0.18
	elif generator_id == "hat_open":
		duration = 0.5

	var sample_count: int = int(MIX_RATE * duration)
	var pcm: PackedByteArray = PackedByteArray()
	pcm.resize(sample_count * 2)
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = hash("%s_%d" % [generator_id, root_note])
	var frequency: float = 440.0 * pow(2.0, float(root_note - 69) / 12.0)

	for sample_index: int in range(sample_count):
		var t: float = float(sample_index) / float(MIX_RATE)
		var envelope: float = exp(-3.2 * t)
		var value: float = 0.0

		match generator_id:
			"bass_sine":
				value = sin(TAU * frequency * 0.5 * t) * 0.8
				value += sin(TAU * frequency * t) * 0.25
				envelope = exp(-2.6 * t)
			"keys_square":
				value = _signf(sin(TAU * frequency * t)) * 0.45
				value += sin(TAU * frequency * 2.0 * t) * 0.15
				envelope = exp(-2.8 * t)
			"guitar_pluck":
				value = sin(TAU * frequency * t) * 0.55
				value += sin(TAU * frequency * 2.0 * t) * 0.22
				value += sin(TAU * frequency * 3.0 * t) * 0.1
				envelope = exp(-4.8 * t) * (1.0 - clamp(t / duration, 0.0, 1.0))
			"kick":
				var kick_freq: float = lerpf(120.0, 45.0, clamp(t / duration, 0.0, 1.0))
				value = sin(TAU * kick_freq * t) * exp(-7.5 * t)
			"snare":
				value = rng.randf_range(-1.0, 1.0) * exp(-9.0 * t)
				value += sin(TAU * 180.0 * t) * 0.2 * exp(-8.0 * t)
			"hat_closed":
				value = rng.randf_range(-1.0, 1.0) * exp(-18.0 * t)
			"hat_open":
				value = rng.randf_range(-1.0, 1.0) * exp(-8.0 * t)
			_:
				value = sin(TAU * frequency * t) * 0.7
				value += sin(TAU * frequency * 2.0 * t) * 0.16

		value *= envelope
		value = clamp(value, -1.0, 1.0)
		var quantized: int = int(round(value * 32767.0))
		if quantized < 0:
			quantized += 65536

		# AudioStreamWAV.data 需要小端字节序的 PCM 数据
		pcm[sample_index * 2] = quantized & 0xFF
		pcm[sample_index * 2 + 1] = (quantized >> 8) & 0xFF

	return pcm


## 兼容没有内置浮点 sign 的场景
static func _signf(value: float) -> float:
	if value > 0.0:
		return 1.0
	if value < 0.0:
		return -1.0
	return 0.0
