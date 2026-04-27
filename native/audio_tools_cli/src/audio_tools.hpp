// ============================================================================
// audio_tools.hpp - 原生音频任务工具头文件
//
// 负责:
//   1. 定义 doctor / separate / transcribe / pipeline 的统一输入输出结构
//   2. 暴露模型清单、音频分析和 MIDI 写出的命令入口
//   3. 把 main.cpp 和具体实现解耦，后面接 ONNX 或 SDL 时好扩展
// ============================================================================

#pragma once

#include <filesystem>
#include <string>
#include <vector>

namespace audio_tools
{
namespace fs = std::filesystem;

struct ModelInfo
{
    std::string name;
    std::string task;
    std::string relative_path;
    std::string runtime;
    int expected_sample_rate = 0;
    bool enabled = false;
    fs::path resolved_path;
};

struct StemInfo
{
    std::string name;
    fs::path audio_path;
    int sample_rate = 0;
    int channels = 0;
    double duration_seconds = 0.0;
};

struct NoteEvent
{
    double start_seconds = 0.0;
    double duration_seconds = 0.0;
    int midi_note = 60;
    int velocity = 96;
    int channel = 0;
    std::string stem_name;
};

struct TrackInfo
{
    std::string stem_name;
    fs::path midi_path;
    fs::path csv_path;
    std::string instrument_hint;
    int note_count = 0;
    std::vector<NoteEvent> notes;
};

struct WavData
{
    int sample_rate = 0;
    int channels = 0;
    std::vector<float> samples;
    double duration_seconds = 0.0;
};

struct CommandContext
{
    std::string command;
    fs::path input_audio_path;
    fs::path output_dir;
    fs::path config_path;
    fs::path executable_path;
    fs::path executable_dir;
    fs::path model_registry_path;
};

std::string json_escape(const std::string &value);
void emit_progress(const std::string &stage, double progress, const std::string &message);
fs::path locate_model_registry(const fs::path &executable_path);
std::vector<ModelInfo> load_model_registry(const fs::path &registry_path);
bool check_ffmpeg();

int run_doctor(const CommandContext &context);
int run_separate(const CommandContext &context);
int run_transcribe(const CommandContext &context);
int run_pipeline(const CommandContext &context);
} // namespace audio_tools
