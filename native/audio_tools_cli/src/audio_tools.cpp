// ============================================================================
// audio_tools.cpp - 原生音频任务实现
//
// 负责:
//   1. 环境检查、模型清单读取和 ffmpeg 调度
//   2. 启发式 stem 分离、音频解析、音符提取和 MIDI 写出
//   3. 统一生成 manifest.json 和 stdout JSON 进度
// ============================================================================

#include "audio_tools.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cctype>
#include <cstdint>
#include <cstring>
#include <cstdlib>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <iterator>
#include <map>
#include <regex>
#include <sstream>
#include <utility>

namespace audio_tools
{
namespace
{
constexpr const char *kManifestFileName = "manifest.json";
constexpr const char *kVersion = "0.3";
constexpr int kMidiTicksPerQuarter = 480;
constexpr int kTempoUsPerQuarter = 500000;
constexpr double kTicksPerSecond = 960.0;

struct TrackMidiSpec
{
    std::string name;
    std::string instrument_hint;
    int channel = 0;
    int program = 0;
    bool is_drum = false;
    std::vector<NoteEvent> notes;
};

struct RuntimeConfig
{
    std::vector<std::string> target_stems;
    std::map<std::string, std::string> stem_filters;
    std::map<std::string, std::string> instrument_hint_overrides;
    std::vector<std::string> skip_stems;
    std::string transcribe_instrument_hint;
    double melodic_min_rms = 0.015;
    double drum_min_rms = 0.02;
    double drum_min_flux = 0.015;
};

std::string path_text(const fs::path &path)
{
    return path.generic_string();
}

std::string quote_arg(const fs::path &path)
{
    return "\"" + path.string() + "\"";
}

std::string quote_arg(const std::string &value)
{
    return "\"" + value + "\"";
}

bool ensure_directory(const fs::path &path)
{
    std::error_code error;
    fs::create_directories(path, error);
    return !error;
}

std::string read_text_file(const fs::path &path)
{
    std::ifstream input(path, std::ios::binary);
    if (!input.is_open())
    {
        return {};
    }

    std::ostringstream buffer;
    buffer << input.rdbuf();
    return buffer.str();
}

std::vector<std::string> parse_string_array(const std::string &text, const std::string &key)
{
    std::vector<std::string> values;
    const std::regex block_regex("\"" + key + R"("\s*:\s*\[([^\]]*)\])");
    std::smatch block_match;
    if (!std::regex_search(text, block_match, block_regex))
    {
        return values;
    }

    const std::regex value_regex(R"("([^"]+)")");
    const std::string block_text = block_match[1].str();
    for (std::sregex_iterator iterator(block_text.begin(), block_text.end(), value_regex), end; iterator != end; ++iterator)
    {
        values.push_back((*iterator)[1].str());
    }
    return values;
}

std::map<std::string, std::string> parse_string_map(const std::string &text, const std::string &key)
{
    std::map<std::string, std::string> values;
    const std::regex block_regex("\"" + key + R"("\s*:\s*\{([^}]*)\})");
    std::smatch block_match;
    if (!std::regex_search(text, block_match, block_regex))
    {
        return values;
    }

    const std::regex pair_regex(R"("([^"]+)"\s*:\s*"([^"]*)")");
    const std::string block_text = block_match[1].str();
    for (std::sregex_iterator iterator(block_text.begin(), block_text.end(), pair_regex), end; iterator != end; ++iterator)
    {
        values[(*iterator)[1].str()] = (*iterator)[2].str();
    }
    return values;
}

double parse_number_value(const std::string &text, const std::string &key, double default_value)
{
    const std::regex number_regex("\"" + key + R"("\s*:\s*([0-9]+(?:\.[0-9]+)?))");
    std::smatch match;
    if (!std::regex_search(text, match, number_regex))
    {
        return default_value;
    }
    return std::stod(match[1].str());
}

std::string parse_string_value(const std::string &text, const std::string &key, const std::string &default_value)
{
    const std::regex string_regex("\"" + key + R"("\s*:\s*"([^"]*)")");
    std::smatch match;
    if (!std::regex_search(text, match, string_regex))
    {
        return default_value;
    }
    return match[1].str();
}

RuntimeConfig load_runtime_config(const fs::path &path)
{
    RuntimeConfig config;
    if (path.empty() || !fs::exists(path))
    {
        return config;
    }

    const std::string text = read_text_file(path);
    if (text.empty())
    {
        return config;
    }

    config.target_stems = parse_string_array(text, "target_stems");
    config.skip_stems = parse_string_array(text, "skip_stems");
    config.stem_filters = parse_string_map(text, "stem_filters");
    config.instrument_hint_overrides = parse_string_map(text, "instrument_hint_overrides");
    config.transcribe_instrument_hint = parse_string_value(text, "instrument_hint", config.transcribe_instrument_hint);
    config.melodic_min_rms = parse_number_value(text, "melodic_min_rms", config.melodic_min_rms);
    config.drum_min_rms = parse_number_value(text, "drum_min_rms", config.drum_min_rms);
    config.drum_min_flux = parse_number_value(text, "drum_min_flux", config.drum_min_flux);
    return config;
}

bool write_text_file(const fs::path &path, const std::string &text)
{
    ensure_directory(path.parent_path());
    std::ofstream output(path, std::ios::binary);
    if (!output.is_open())
    {
        return false;
    }
    output << text;
    return output.good();
}

int run_shell(const std::string &command)
{
    return std::system(command.c_str());
}

bool command_success(const std::string &command)
{
    return run_shell(command) == 0;
}

std::string null_device_redirect()
{
#ifdef _WIN32
    return ">NUL 2>&1";
#else
    return ">/dev/null 2>&1";
#endif
}

std::string json_quote(const std::string &value)
{
    return "\"" + json_escape(value) + "\"";
}

std::string make_progress_json(const std::string &stage, double progress, const std::string &message)
{
    std::ostringstream output;
    output << "{"
           << "\"type\":\"progress\","
           << "\"stage\":" << json_quote(stage) << ","
           << "\"progress\":" << std::fixed << std::setprecision(4) << progress << ","
           << "\"message\":" << json_quote(message)
           << "}";
    return output.str();
}

ModelInfo pick_model(const std::vector<ModelInfo> &models, const std::string &task, const std::string &fallback_name)
{
    for (const ModelInfo &model : models)
    {
        if (model.task == task && model.enabled)
        {
            return model;
        }
    }
    for (const ModelInfo &model : models)
    {
        if (model.task == task)
        {
            return model;
        }
    }

    ModelInfo fallback;
    fallback.name = fallback_name;
    fallback.task = task;
    fallback.runtime = "builtin-heuristic";
    return fallback;
}

std::string model_to_json(const ModelInfo &model)
{
    std::error_code error;
    const bool model_exists = !model.resolved_path.empty() && fs::exists(model.resolved_path, error);
    std::ostringstream output;
    output << "{"
           << "\"name\":" << json_quote(model.name) << ","
           << "\"task\":" << json_quote(model.task) << ","
           << "\"relative_path\":" << json_quote(model.relative_path) << ","
           << "\"resolved_path\":" << json_quote(path_text(model.resolved_path)) << ","
           << "\"runtime\":" << json_quote(model.runtime) << ","
           << "\"expected_sample_rate\":" << model.expected_sample_rate << ","
           << "\"enabled\":" << (model.enabled ? "true" : "false") << ","
           << "\"exists\":" << (model_exists ? "true" : "false")
           << "}";
    return output.str();
}

std::string models_to_json(const std::vector<ModelInfo> &models)
{
    std::ostringstream output;
    output << "[";
    for (std::size_t index = 0; index < models.size(); ++index)
    {
        if (index > 0)
        {
            output << ",";
        }
        output << model_to_json(models[index]);
    }
    output << "]";
    return output.str();
}

std::uint16_t read_u16_le(const char *data)
{
    return static_cast<std::uint16_t>(
        static_cast<std::uint8_t>(data[0]) |
        (static_cast<std::uint16_t>(static_cast<std::uint8_t>(data[1])) << 8));
}

std::uint32_t read_u32_le(const char *data)
{
    return static_cast<std::uint32_t>(
        static_cast<std::uint8_t>(data[0]) |
        (static_cast<std::uint32_t>(static_cast<std::uint8_t>(data[1])) << 8) |
        (static_cast<std::uint32_t>(static_cast<std::uint8_t>(data[2])) << 16) |
        (static_cast<std::uint32_t>(static_cast<std::uint8_t>(data[3])) << 24));
}

WavData read_wav_file(const fs::path &path)
{
    WavData wav;
    std::ifstream input(path, std::ios::binary);
    if (!input.is_open())
    {
        return wav;
    }

    std::vector<char> bytes((std::istreambuf_iterator<char>(input)), std::istreambuf_iterator<char>());
    if (bytes.size() < 44 || std::string(bytes.data(), 4) != "RIFF" || std::string(bytes.data() + 8, 4) != "WAVE")
    {
        return wav;
    }

    std::uint16_t audio_format = 0;
    std::uint16_t bits_per_sample = 0;
    std::size_t data_offset = 0;
    std::uint32_t data_size = 0;
    std::size_t offset = 12;

    while (offset + 8 <= bytes.size())
    {
        const std::string chunk_id(bytes.data() + offset, 4);
        const std::uint32_t chunk_size = read_u32_le(bytes.data() + offset + 4);
        offset += 8;
        if (offset + chunk_size > bytes.size())
        {
            break;
        }

        if (chunk_id == "fmt ")
        {
            audio_format = read_u16_le(bytes.data() + offset);
            wav.channels = static_cast<int>(read_u16_le(bytes.data() + offset + 2));
            wav.sample_rate = static_cast<int>(read_u32_le(bytes.data() + offset + 4));
            bits_per_sample = read_u16_le(bytes.data() + offset + 14);
        }
        else if (chunk_id == "data")
        {
            data_offset = offset;
            data_size = chunk_size;
            break;
        }

        offset += chunk_size + (chunk_size % 2);
    }

    if (data_offset == 0 || wav.channels <= 0 || wav.sample_rate <= 0)
    {
        return {};
    }

    const std::size_t sample_count = (bits_per_sample == 16) ? (data_size / 2) : (data_size / 4);
    wav.samples.reserve(sample_count);

    if (audio_format == 1 && bits_per_sample == 16)
    {
        for (std::size_t index = 0; index < sample_count; ++index)
        {
            const std::int16_t value = static_cast<std::int16_t>(read_u16_le(bytes.data() + data_offset + index * 2));
            wav.samples.push_back(static_cast<float>(value) / 32768.0f);
        }
    }
    else if (audio_format == 3 && bits_per_sample == 32)
    {
        for (std::size_t index = 0; index < sample_count; ++index)
        {
            float value = 0.0f;
            std::memcpy(&value, bytes.data() + data_offset + index * 4, sizeof(float));
            wav.samples.push_back(value);
        }
    }
    else
    {
        return {};
    }

    const double frame_count = static_cast<double>(wav.samples.size()) / static_cast<double>(wav.channels);
    wav.duration_seconds = frame_count / static_cast<double>(wav.sample_rate);
    return wav;
}

std::vector<float> to_mono_samples(const WavData &wav)
{
    if (wav.channels <= 1)
    {
        return wav.samples;
    }

    std::vector<float> mono;
    mono.reserve(wav.samples.size() / static_cast<std::size_t>(wav.channels));
    for (std::size_t frame = 0; frame + static_cast<std::size_t>(wav.channels) <= wav.samples.size(); frame += static_cast<std::size_t>(wav.channels))
    {
        float sum = 0.0f;
        for (int channel = 0; channel < wav.channels; ++channel)
        {
            sum += wav.samples[frame + static_cast<std::size_t>(channel)];
        }
        mono.push_back(sum / static_cast<float>(wav.channels));
    }
    return mono;
}

double frame_rms(const std::vector<float> &samples, int start, int count)
{
    if (start < 0 || count <= 0 || start >= static_cast<int>(samples.size()))
    {
        return 0.0;
    }

    const int end = std::min(start + count, static_cast<int>(samples.size()));
    double sum = 0.0;
    for (int index = start; index < end; ++index)
    {
        const double value = samples[static_cast<std::size_t>(index)];
        sum += value * value;
    }
    const int actual_count = std::max(end - start, 1);
    return std::sqrt(sum / static_cast<double>(actual_count));
}

double zero_crossing_rate(const std::vector<float> &samples, int start, int count)
{
    if (start < 0 || count <= 1 || start + 1 >= static_cast<int>(samples.size()))
    {
        return 0.0;
    }

    const int end = std::min(start + count, static_cast<int>(samples.size()));
    int crossings = 0;
    for (int index = start + 1; index < end; ++index)
    {
        const float previous = samples[static_cast<std::size_t>(index - 1)];
        const float current = samples[static_cast<std::size_t>(index)];
        if ((previous >= 0.0f && current < 0.0f) || (previous < 0.0f && current >= 0.0f))
        {
            ++crossings;
        }
    }
    return static_cast<double>(crossings) / static_cast<double>(std::max(end - start, 1));
}
} // namespace

std::string json_escape(const std::string &value)
{
    std::ostringstream output;
    for (const char character : value)
    {
        switch (character)
        {
        case '\\':
            output << "\\\\";
            break;
        case '"':
            output << "\\\"";
            break;
        case '\n':
            output << "\\n";
            break;
        case '\r':
            output << "\\r";
            break;
        case '\t':
            output << "\\t";
            break;
        default:
            output << character;
            break;
        }
    }
    return output.str();
}

void emit_progress(const std::string &stage, double progress, const std::string &message)
{
    std::cout << make_progress_json(stage, progress, message) << std::endl;
}

fs::path locate_model_registry(const fs::path &executable_path)
{
    const fs::path executable_dir = executable_path.parent_path();
    const std::array<fs::path, 4> candidates = {
        executable_dir / ".." / "models" / "model_registry.json",
        executable_dir / "models" / "model_registry.json",
        fs::current_path() / "native" / "audio_tools_cli" / "models" / "model_registry.json",
        fs::current_path() / "models" / "model_registry.json"};

    for (const fs::path &candidate : candidates)
    {
        if (fs::exists(candidate))
        {
            return fs::weakly_canonical(candidate);
        }
    }
    return executable_dir / ".." / "models" / "model_registry.json";
}

std::vector<ModelInfo> load_model_registry(const fs::path &registry_path)
{
    std::vector<ModelInfo> models;
    const std::string text = read_text_file(registry_path);
    if (text.empty())
    {
        return models;
    }

    const std::regex object_regex(
        R"(\{[^{}]*"name"\s*:\s*"([^"]+)"[^{}]*"task"\s*:\s*"([^"]+)"[^{}]*"relative_path"\s*:\s*"([^"]+)"[^{}]*"runtime"\s*:\s*"([^"]+)"[^{}]*"expected_sample_rate"\s*:\s*([0-9]+)[^{}]*"enabled"\s*:\s*(true|false)[^{}]*\})");

    for (std::sregex_iterator iterator(text.begin(), text.end(), object_regex), end; iterator != end; ++iterator)
    {
        ModelInfo model;
        model.name = (*iterator)[1].str();
        model.task = (*iterator)[2].str();
        model.relative_path = (*iterator)[3].str();
        model.runtime = (*iterator)[4].str();
        model.expected_sample_rate = std::stoi((*iterator)[5].str());
        model.enabled = (*iterator)[6].str() == "true";
        model.resolved_path = registry_path.parent_path() / model.relative_path;
        models.push_back(model);
    }
    return models;
}

bool check_ffmpeg()
{
    const std::string command = "ffmpeg -version " + null_device_redirect();
    return command_success(command);
}

namespace
{
std::string infer_instrument_hint(const std::string &stem_name)
{
    std::string lowered = stem_name;
    std::transform(lowered.begin(), lowered.end(), lowered.begin(), [](unsigned char character)
                   { return static_cast<char>(std::tolower(character)); });

    if (lowered.find("drum") != std::string::npos || lowered.find("perc") != std::string::npos)
    {
        return "drums";
    }
    if (lowered.find("bass") != std::string::npos)
    {
        return "bass";
    }
    if (lowered.find("guitar") != std::string::npos)
    {
        return "guitar";
    }
    if (lowered.find("vocal") != std::string::npos || lowered.find("voice") != std::string::npos)
    {
        return "lead";
    }
    if (lowered.find("key") != std::string::npos || lowered.find("piano") != std::string::npos)
    {
        return "keys";
    }
    return "piano";
}

std::string default_filter_for_stem(const std::string &stem_name)
{
    const std::string instrument_hint = infer_instrument_hint(stem_name);
    if (instrument_hint == "drums")
    {
        return "highpass=f=120,lowpass=f=8000";
    }
    if (instrument_hint == "bass")
    {
        return "lowpass=f=220";
    }
    if (instrument_hint == "lead")
    {
        return "highpass=f=300,lowpass=f=3500";
    }
    if (stem_name == "other")
    {
        return "highpass=f=220,lowpass=f=5000";
    }
    return "highpass=f=220,lowpass=f=5000";
}

int program_for_hint(const std::string &instrument_hint)
{
    if (instrument_hint == "bass")
    {
        return 33;
    }
    if (instrument_hint == "guitar")
    {
        return 24;
    }
    if (instrument_hint == "keys")
    {
        return 16;
    }
    if (instrument_hint == "lead")
    {
        return 80;
    }
    return 0;
}

bool run_ffmpeg_convert(const fs::path &input_path, const fs::path &output_path, int sample_rate, int channels)
{
    ensure_directory(output_path.parent_path());
    std::ostringstream command;
    command << "ffmpeg -y -i " << quote_arg(input_path)
            << " -vn -ac " << channels
            << " -ar " << sample_rate
            << " " << quote_arg(output_path.string())
            << " " << null_device_redirect();
    return command_success(command.str());
}

bool run_ffmpeg_filter(const fs::path &input_path, const fs::path &output_path, const std::string &filter)
{
    ensure_directory(output_path.parent_path());
    std::ostringstream command;
    command << "ffmpeg -y -i " << quote_arg(input_path)
            << " -vn -af " << quote_arg(filter)
            << " -ac 2 -ar 44100 "
            << quote_arg(output_path.string())
            << " " << null_device_redirect();
    return command_success(command.str());
}

double estimate_frequency_autocorr(const std::vector<float> &samples, int start, int count, int sample_rate)
{
    if (count < 256 || start < 0 || start + count >= static_cast<int>(samples.size()))
    {
        return 0.0;
    }

    const int min_lag = std::max(sample_rate / 1200, 8);
    const int max_lag = std::min(sample_rate / 50, count / 2);
    if (max_lag <= min_lag)
    {
        return 0.0;
    }

    double best_score = 0.0;
    int best_lag = 0;
    for (int lag = min_lag; lag <= max_lag; ++lag)
    {
        double score = 0.0;
        for (int index = 0; index < count - lag; ++index)
        {
            score += static_cast<double>(samples[static_cast<std::size_t>(start + index)]) *
                     static_cast<double>(samples[static_cast<std::size_t>(start + index + lag)]);
        }
        if (score > best_score)
        {
            best_score = score;
            best_lag = lag;
        }
    }

    if (best_lag <= 0 || best_score <= 0.0)
    {
        return 0.0;
    }
    return static_cast<double>(sample_rate) / static_cast<double>(best_lag);
}

int frequency_to_midi(double frequency)
{
    if (frequency <= 0.0)
    {
        return 0;
    }
    const double midi = 69.0 + 12.0 * (std::log(frequency / 440.0) / std::log(2.0));
    return static_cast<int>(std::lround(midi));
}

std::vector<NoteEvent> transcribe_melodic(const WavData &wav, const std::string &stem_name, double min_rms)
{
    std::vector<NoteEvent> notes;
    const std::vector<float> mono = to_mono_samples(wav);
    if (mono.empty() || wav.sample_rate <= 0)
    {
        return notes;
    }

    const int frame_size = 2048;
    const int hop_size = 512;
    const double min_note_seconds = 0.08;
    const std::string instrument_hint = infer_instrument_hint(stem_name);

    bool has_active_note = false;
    int active_note = 60;
    int active_velocity = 96;
    double active_start = 0.0;

    for (int start = 0; start + frame_size < static_cast<int>(mono.size()); start += hop_size)
    {
        const double time_seconds = static_cast<double>(start) / static_cast<double>(wav.sample_rate);
        const double rms = frame_rms(mono, start, frame_size);
        if (rms < min_rms)
        {
            if (has_active_note)
            {
                const double duration = time_seconds - active_start;
                if (duration >= min_note_seconds)
                {
                    notes.push_back({active_start, duration, active_note, active_velocity, 0, stem_name});
                }
                has_active_note = false;
            }
            continue;
        }

        const double frequency = estimate_frequency_autocorr(mono, start, frame_size, wav.sample_rate);
        const int midi_note = frequency_to_midi(frequency);
        if (frequency <= 0.0 || midi_note < 24 || midi_note > 108)
        {
            continue;
        }

        const int velocity = std::clamp(static_cast<int>(std::lround(rms * 320.0)), 40, 127);
        if (!has_active_note)
        {
            has_active_note = true;
            active_note = midi_note;
            active_velocity = velocity;
            active_start = time_seconds;
            continue;
        }

        if (std::abs(midi_note - active_note) <= 1)
        {
            active_velocity = std::max(active_velocity, velocity);
            continue;
        }

        const double duration = time_seconds - active_start;
        if (duration >= min_note_seconds)
        {
            notes.push_back({active_start, duration, active_note, active_velocity, 0, stem_name});
        }
        active_note = midi_note;
        active_velocity = velocity;
        active_start = time_seconds;
    }

    if (has_active_note)
    {
        const double end_seconds = wav.duration_seconds;
        const double duration = end_seconds - active_start;
        if (duration >= min_note_seconds)
        {
            notes.push_back({active_start, duration, active_note, active_velocity, 0, stem_name});
        }
    }

    return notes;
}

std::vector<NoteEvent> transcribe_drums(const WavData &wav, const std::string &stem_name, double min_rms, double min_flux)
{
    std::vector<NoteEvent> notes;
    const std::vector<float> mono = to_mono_samples(wav);
    if (mono.empty() || wav.sample_rate <= 0)
    {
        return notes;
    }

    const int frame_size = 1024;
    const int hop_size = 256;
    double previous_rms = 0.0;
    double last_onset_seconds = -1.0;

    for (int start = 0; start + frame_size < static_cast<int>(mono.size()); start += hop_size)
    {
        const double time_seconds = static_cast<double>(start) / static_cast<double>(wav.sample_rate);
        const double rms = frame_rms(mono, start, frame_size);
        const double flux = rms - previous_rms;
        previous_rms = rms;

        if (rms < min_rms || flux < min_flux)
        {
            continue;
        }
        if (last_onset_seconds >= 0.0 && time_seconds - last_onset_seconds < 0.09)
        {
            continue;
        }

        const double zcr = zero_crossing_rate(mono, start, frame_size);
        int midi_note = 38;
        if (zcr < 0.08)
        {
            midi_note = 36;
        }
        else if (zcr > 0.20)
        {
            midi_note = 42;
        }

        const int velocity = std::clamp(static_cast<int>(std::lround(rms * 400.0)), 45, 127);
        notes.push_back({time_seconds, 0.08, midi_note, velocity, 9, stem_name});
        last_onset_seconds = time_seconds;
    }

    return notes;
}

bool write_note_csv(const fs::path &path, const std::vector<NoteEvent> &notes, const std::string &instrument_hint)
{
    ensure_directory(path.parent_path());
    std::ofstream output(path, std::ios::binary);
    if (!output.is_open())
    {
        return false;
    }

    output << "start_seconds,duration_seconds,midi_note,velocity,channel,stem_name,instrument_hint\n";
    for (const NoteEvent &note : notes)
    {
        output << std::fixed << std::setprecision(5)
               << note.start_seconds << ','
               << note.duration_seconds << ','
               << note.midi_note << ','
               << note.velocity << ','
               << note.channel << ','
               << note.stem_name << ','
               << instrument_hint << '\n';
    }
    return true;
}

void append_be16(std::vector<std::uint8_t> &bytes, std::uint16_t value)
{
    bytes.push_back(static_cast<std::uint8_t>((value >> 8) & 0xFF));
    bytes.push_back(static_cast<std::uint8_t>(value & 0xFF));
}

void append_be32(std::vector<std::uint8_t> &bytes, std::uint32_t value)
{
    bytes.push_back(static_cast<std::uint8_t>((value >> 24) & 0xFF));
    bytes.push_back(static_cast<std::uint8_t>((value >> 16) & 0xFF));
    bytes.push_back(static_cast<std::uint8_t>((value >> 8) & 0xFF));
    bytes.push_back(static_cast<std::uint8_t>(value & 0xFF));
}

void append_var_len(std::vector<std::uint8_t> &bytes, std::uint32_t value)
{
    std::uint8_t buffer[5] = {};
    int count = 0;
    buffer[count++] = static_cast<std::uint8_t>(value & 0x7F);
    while ((value >>= 7) > 0)
    {
        buffer[count++] = static_cast<std::uint8_t>((value & 0x7F) | 0x80);
    }
    for (int index = count - 1; index >= 0; --index)
    {
        bytes.push_back(buffer[index]);
    }
}

std::vector<std::uint8_t> build_tempo_track()
{
    std::vector<std::uint8_t> track;
    append_var_len(track, 0);
    track.push_back(0xFF);
    track.push_back(0x51);
    track.push_back(0x03);
    track.push_back(static_cast<std::uint8_t>((kTempoUsPerQuarter >> 16) & 0xFF));
    track.push_back(static_cast<std::uint8_t>((kTempoUsPerQuarter >> 8) & 0xFF));
    track.push_back(static_cast<std::uint8_t>(kTempoUsPerQuarter & 0xFF));
    append_var_len(track, 0);
    track.push_back(0xFF);
    track.push_back(0x2F);
    track.push_back(0x00);
    return track;
}

std::vector<std::uint8_t> build_note_track(const TrackMidiSpec &spec)
{
    struct MidiEvent
    {
        int tick = 0;
        bool note_on = true;
        int note = 60;
        int velocity = 96;
        int channel = 0;
    };

    std::vector<std::uint8_t> track;
    append_var_len(track, 0);
    track.push_back(0xFF);
    track.push_back(0x03);
    track.push_back(static_cast<std::uint8_t>(std::min<std::size_t>(spec.name.size(), 255)));
    track.insert(track.end(), spec.name.begin(), spec.name.begin() + std::min<std::size_t>(spec.name.size(), 255));

    if (!spec.is_drum)
    {
        append_var_len(track, 0);
        track.push_back(static_cast<std::uint8_t>(0xC0 | (spec.channel & 0x0F)));
        track.push_back(static_cast<std::uint8_t>(spec.program & 0x7F));
    }

    std::vector<MidiEvent> midi_events;
    midi_events.reserve(spec.notes.size() * 2);
    for (const NoteEvent &note : spec.notes)
    {
        const int note_on_tick = std::max(static_cast<int>(std::lround(note.start_seconds * kTicksPerSecond)), 0);
        const int duration_tick = std::max(static_cast<int>(std::lround(note.duration_seconds * kTicksPerSecond)), 24);
        const int note_off_tick = note_on_tick + duration_tick;
        midi_events.push_back({note_on_tick, true, note.midi_note, note.velocity, note.channel});
        midi_events.push_back({note_off_tick, false, note.midi_note, 0, note.channel});
    }

    std::sort(midi_events.begin(), midi_events.end(), [](const MidiEvent &left, const MidiEvent &right)
              {
                  if (left.tick != right.tick)
                  {
                      return left.tick < right.tick;
                  }
                  if (left.note_on != right.note_on)
                  {
                      return !left.note_on && right.note_on;
                  }
                  return left.note < right.note;
              });

    int previous_tick = 0;
    for (const MidiEvent &event : midi_events)
    {
        append_var_len(track, static_cast<std::uint32_t>(std::max(event.tick - previous_tick, 0)));
        previous_tick = event.tick;
        track.push_back(static_cast<std::uint8_t>((event.note_on ? 0x90 : 0x80) | (event.channel & 0x0F)));
        track.push_back(static_cast<std::uint8_t>(std::clamp(event.note, 0, 127)));
        track.push_back(static_cast<std::uint8_t>(std::clamp(event.velocity, 0, 127)));
    }

    append_var_len(track, 0);
    track.push_back(0xFF);
    track.push_back(0x2F);
    track.push_back(0x00);
    return track;
}

bool write_multi_track_midi(const fs::path &path, const std::vector<TrackMidiSpec> &tracks)
{
    ensure_directory(path.parent_path());
    std::ofstream output(path, std::ios::binary);
    if (!output.is_open())
    {
        return false;
    }

    std::vector<std::vector<std::uint8_t>> track_chunks;
    track_chunks.push_back(build_tempo_track());
    for (const TrackMidiSpec &track : tracks)
    {
        track_chunks.push_back(build_note_track(track));
    }

    output.write("MThd", 4);
    const std::array<std::uint8_t, 6> header_length = {0x00, 0x00, 0x00, 0x06};
    output.write(reinterpret_cast<const char *>(header_length.data()), static_cast<std::streamsize>(header_length.size()));
    const std::uint8_t format_bytes[2] = {0x00, 0x01};
    output.write(reinterpret_cast<const char *>(format_bytes), 2);
    const std::uint16_t track_count = static_cast<std::uint16_t>(track_chunks.size());
    const std::uint8_t track_count_bytes[2] = {
        static_cast<std::uint8_t>((track_count >> 8) & 0xFF),
        static_cast<std::uint8_t>(track_count & 0xFF)};
    output.write(reinterpret_cast<const char *>(track_count_bytes), 2);
    const std::uint8_t division_bytes[2] = {
        static_cast<std::uint8_t>((kMidiTicksPerQuarter >> 8) & 0xFF),
        static_cast<std::uint8_t>(kMidiTicksPerQuarter & 0xFF)};
    output.write(reinterpret_cast<const char *>(division_bytes), 2);

    for (const std::vector<std::uint8_t> &track_chunk : track_chunks)
    {
        output.write("MTrk", 4);
        const std::uint32_t track_size = static_cast<std::uint32_t>(track_chunk.size());
        const std::uint8_t size_bytes[4] = {
            static_cast<std::uint8_t>((track_size >> 24) & 0xFF),
            static_cast<std::uint8_t>((track_size >> 16) & 0xFF),
            static_cast<std::uint8_t>((track_size >> 8) & 0xFF),
            static_cast<std::uint8_t>(track_size & 0xFF)};
        output.write(reinterpret_cast<const char *>(size_bytes), 4);
        output.write(reinterpret_cast<const char *>(track_chunk.data()), static_cast<std::streamsize>(track_chunk.size()));
    }

    return output.good();
}

StemInfo make_stem_info(const std::string &name, const fs::path &path)
{
    const WavData wav = read_wav_file(path);
    StemInfo stem;
    stem.name = name;
    stem.audio_path = path;
    stem.sample_rate = wav.sample_rate;
    stem.channels = wav.channels;
    stem.duration_seconds = wav.duration_seconds;
    return stem;
}

TrackInfo transcribe_file_to_outputs(const fs::path &input_audio_path, const fs::path &output_dir, const RuntimeConfig &config)
{
    TrackInfo track;
    track.stem_name = input_audio_path.stem().string();
    track.instrument_hint = infer_instrument_hint(track.stem_name);
    if (!config.transcribe_instrument_hint.empty())
    {
        track.instrument_hint = config.transcribe_instrument_hint;
    }
    if (config.instrument_hint_overrides.count(track.stem_name) > 0)
    {
        track.instrument_hint = config.instrument_hint_overrides.at(track.stem_name);
    }

    const fs::path prepared_dir = output_dir / "prepared";
    const fs::path prepared_wav = prepared_dir / "analysis_22050.wav";
    if (!run_ffmpeg_convert(input_audio_path, prepared_wav, 22050, 1))
    {
        return {};
    }

    const WavData wav = read_wav_file(prepared_wav);
    if (wav.samples.empty())
    {
        return {};
    }

    if (track.instrument_hint == "drums")
    {
        track.notes = transcribe_drums(wav, track.stem_name, config.drum_min_rms, config.drum_min_flux);
    }
    else
    {
        track.notes = transcribe_melodic(wav, track.stem_name, config.melodic_min_rms);
    }

    track.note_count = static_cast<int>(track.notes.size());
    const fs::path tracks_dir = output_dir / "tracks";
    track.csv_path = tracks_dir / (track.stem_name + ".csv");
    track.midi_path = tracks_dir / (track.stem_name + ".mid");
    if (!write_note_csv(track.csv_path, track.notes, track.instrument_hint))
    {
        return {};
    }

    TrackMidiSpec midi_track;
    midi_track.name = track.stem_name;
    midi_track.instrument_hint = track.instrument_hint;
    midi_track.channel = (track.instrument_hint == "drums") ? 9 : 0;
    midi_track.program = program_for_hint(track.instrument_hint);
    midi_track.is_drum = track.instrument_hint == "drums";
    midi_track.notes = track.notes;
    if (!write_multi_track_midi(track.midi_path, {midi_track}))
    {
        return {};
    }

    return track;
}

std::string stems_to_json(const std::vector<StemInfo> &stems)
{
    std::ostringstream output;
    output << "[";
    for (std::size_t index = 0; index < stems.size(); ++index)
    {
        const StemInfo &stem = stems[index];
        if (index > 0)
        {
            output << ",";
        }
        output << "{"
               << "\"name\":" << json_quote(stem.name) << ","
               << "\"audio_path\":" << json_quote(path_text(stem.audio_path)) << ","
               << "\"sample_rate\":" << stem.sample_rate << ","
               << "\"channels\":" << stem.channels << ","
               << "\"duration_seconds\":" << std::fixed << std::setprecision(5) << stem.duration_seconds
               << "}";
    }
    output << "]";
    return output.str();
}

std::string tracks_to_json(const std::vector<TrackInfo> &tracks)
{
    std::ostringstream output;
    output << "[";
    for (std::size_t index = 0; index < tracks.size(); ++index)
    {
        const TrackInfo &track = tracks[index];
        if (index > 0)
        {
            output << ",";
        }
        output << "{"
               << "\"stem_name\":" << json_quote(track.stem_name) << ","
               << "\"midi_path\":" << json_quote(path_text(track.midi_path)) << ","
               << "\"csv_path\":" << json_quote(path_text(track.csv_path)) << ","
               << "\"instrument_hint\":" << json_quote(track.instrument_hint) << ","
               << "\"note_count\":" << track.note_count
               << "}";
    }
    output << "]";
    return output.str();
}

std::string logs_to_json(const std::vector<std::string> &logs)
{
    std::ostringstream output;
    output << "[";
    for (std::size_t index = 0; index < logs.size(); ++index)
    {
        if (index > 0)
        {
            output << ",";
        }
        output << json_quote(logs[index]);
    }
    output << "]";
    return output.str();
}

bool write_error_manifest(const CommandContext &context, const std::string &error_message, const std::vector<std::string> &logs)
{
    ensure_directory(context.output_dir);
    std::ostringstream output;
    output << "{\n"
           << "  \"version\": " << json_quote(kVersion) << ",\n"
           << "  \"status\": \"error\",\n"
           << "  \"command\": " << json_quote(context.command) << ",\n"
           << "  \"input_audio\": " << json_quote(path_text(context.input_audio_path)) << ",\n"
           << "  \"output_dir\": " << json_quote(path_text(context.output_dir)) << ",\n"
           << "  \"config_path\": " << json_quote(path_text(context.config_path)) << ",\n"
           << "  \"error\": " << json_quote(error_message) << ",\n"
           << "  \"logs\": " << logs_to_json(logs) << "\n"
           << "}\n";
    return write_text_file(context.output_dir / kManifestFileName, output.str());
}

bool write_separate_manifest(const CommandContext &context, const ModelInfo &model, const std::vector<StemInfo> &stems, const std::vector<std::string> &logs)
{
    std::ostringstream output;
    output << "{\n"
           << "  \"version\": " << json_quote(kVersion) << ",\n"
           << "  \"status\": \"ok\",\n"
           << "  \"command\": \"separate\",\n"
           << "  \"input_audio\": " << json_quote(path_text(context.input_audio_path)) << ",\n"
           << "  \"output_dir\": " << json_quote(path_text(context.output_dir)) << ",\n"
           << "  \"config_path\": " << json_quote(path_text(context.config_path)) << ",\n"
           << "  \"model\": " << model_to_json(model) << ",\n"
           << "  \"stems\": " << stems_to_json(stems) << ",\n"
           << "  \"logs\": " << logs_to_json(logs) << "\n"
           << "}\n";
    return write_text_file(context.output_dir / kManifestFileName, output.str());
}

bool write_transcribe_manifest(const CommandContext &context, const ModelInfo &model, const std::vector<TrackInfo> &tracks, const fs::path &merged_midi_path, const std::vector<std::string> &logs)
{
    std::ostringstream output;
    output << "{\n"
           << "  \"version\": " << json_quote(kVersion) << ",\n"
           << "  \"status\": \"ok\",\n"
           << "  \"command\": \"transcribe\",\n"
           << "  \"input_audio\": " << json_quote(path_text(context.input_audio_path)) << ",\n"
           << "  \"output_dir\": " << json_quote(path_text(context.output_dir)) << ",\n"
           << "  \"config_path\": " << json_quote(path_text(context.config_path)) << ",\n"
           << "  \"model\": " << model_to_json(model) << ",\n"
           << "  \"tracks\": " << tracks_to_json(tracks) << ",\n"
           << "  \"merged_midi_path\": " << json_quote(path_text(merged_midi_path)) << ",\n"
           << "  \"logs\": " << logs_to_json(logs) << "\n"
           << "}\n";
    return write_text_file(context.output_dir / kManifestFileName, output.str());
}

bool write_pipeline_manifest(
    const CommandContext &context,
    const ModelInfo &separate_model,
    const ModelInfo &transcribe_model,
    const std::vector<StemInfo> &stems,
    const std::vector<TrackInfo> &tracks,
    const fs::path &merged_midi_path,
    const std::vector<std::string> &logs)
{
    std::ostringstream output;
    output << "{\n"
           << "  \"version\": " << json_quote(kVersion) << ",\n"
           << "  \"status\": \"ok\",\n"
           << "  \"command\": \"pipeline\",\n"
           << "  \"input_audio\": " << json_quote(path_text(context.input_audio_path)) << ",\n"
           << "  \"output_dir\": " << json_quote(path_text(context.output_dir)) << ",\n"
           << "  \"config_path\": " << json_quote(path_text(context.config_path)) << ",\n"
           << "  \"model\": {\n"
           << "    \"separate\": " << model_to_json(separate_model) << ",\n"
           << "    \"transcribe\": " << model_to_json(transcribe_model) << "\n"
           << "  },\n"
           << "  \"stems\": " << stems_to_json(stems) << ",\n"
           << "  \"tracks\": " << tracks_to_json(tracks) << ",\n"
           << "  \"merged_midi_path\": " << json_quote(path_text(merged_midi_path)) << ",\n"
           << "  \"separation\": {\n"
            << "    \"model\": " << model_to_json(separate_model) << ",\n"
           << "    \"output_dir\": " << json_quote(path_text(context.output_dir / "separation")) << ",\n"
           << "    \"stems\": " << stems_to_json(stems) << "\n"
           << "  },\n"
           << "  \"transcription\": {\n"
            << "    \"model\": " << model_to_json(transcribe_model) << ",\n"
           << "    \"output_dir\": " << json_quote(path_text(context.output_dir / "transcription")) << ",\n"
           << "    \"tracks\": " << tracks_to_json(tracks) << ",\n"
           << "    \"merged_midi_path\": " << json_quote(path_text(merged_midi_path)) << "\n"
           << "  },\n"
           << "  \"logs\": " << logs_to_json(logs) << "\n"
           << "}\n";
    return write_text_file(context.output_dir / kManifestFileName, output.str());
}

} // namespace

int run_doctor(const CommandContext &context)
{
    ensure_directory(context.output_dir);
    emit_progress("doctor", 0.10, "开始环境检查");

    const std::vector<ModelInfo> models = load_model_registry(context.model_registry_path);
    const bool ffmpeg_ok = check_ffmpeg();
    std::vector<std::string> logs;
    logs.push_back("registry=" + path_text(context.model_registry_path));
    logs.push_back(std::string("ffmpeg=") + (ffmpeg_ok ? "ok" : "missing"));
    logs.push_back("models=" + std::to_string(models.size()));
    logs.push_back("config=" + path_text(context.config_path));

    std::ostringstream output;
    output << "{\n"
           << "  \"version\": " << json_quote(kVersion) << ",\n"
           << "  \"status\": " << json_quote(ffmpeg_ok ? "ok" : "error") << ",\n"
           << "  \"command\": \"doctor\",\n"
           << "  \"input_audio\": \"\",\n"
           << "  \"output_dir\": " << json_quote(path_text(context.output_dir)) << ",\n"
           << "  \"config_path\": " << json_quote(path_text(context.config_path)) << ",\n"
           << "  \"registry_path\": " << json_quote(path_text(context.model_registry_path)) << ",\n"
           << "  \"ffmpeg_available\": " << (ffmpeg_ok ? "true" : "false") << ",\n"
           << "  \"models\": " << models_to_json(models) << ",\n"
           << "  \"logs\": " << logs_to_json(logs) << "\n"
           << "}\n";
    write_text_file(context.output_dir / kManifestFileName, output.str());
    emit_progress("doctor", 1.0, "环境检查完成");
    return ffmpeg_ok ? 0 : 2;
}

int run_separate(const CommandContext &context)
{
    ensure_directory(context.output_dir);
    std::vector<std::string> logs;
    const RuntimeConfig config = load_runtime_config(context.config_path);

    if (!fs::exists(context.input_audio_path))
    {
        write_error_manifest(context, "输入音频不存在", logs);
        return 2;
    }
    if (!check_ffmpeg())
    {
        logs.push_back("ffmpeg missing");
        write_error_manifest(context, "没找到 ffmpeg", logs);
        return 3;
    }

    const std::vector<ModelInfo> models = load_model_registry(context.model_registry_path);
    const ModelInfo model = pick_model(models, "separate", "heuristic_separate_small");
    logs.push_back("config=" + path_text(context.config_path));
    emit_progress("separate", 0.05, "开始预处理");

    const fs::path prepared_dir = context.output_dir / "work";
    const fs::path prepared_wav = prepared_dir / "input_44100.wav";
    if (!run_ffmpeg_convert(context.input_audio_path, prepared_wav, 44100, 2))
    {
        logs.push_back("prepare failed");
        write_error_manifest(context, "音频预处理失败", logs);
        return 4;
    }

    const fs::path stems_dir = context.output_dir / "stems";
    std::vector<std::string> requested_stems = config.target_stems;
    if (requested_stems.empty())
    {
        requested_stems = {"drums", "bass", "other", "vocals"};
    }

    std::vector<std::pair<std::string, std::string>> stem_filters;
    stem_filters.reserve(requested_stems.size());
    for (const std::string &stem_name : requested_stems)
    {
        stem_filters.emplace_back(stem_name, default_filter_for_stem(stem_name));
    }

    for (auto &item : stem_filters)
    {
        if (config.stem_filters.count(item.first) > 0)
        {
            item.second = config.stem_filters.at(item.first);
        }
    }

    std::vector<StemInfo> stems;
    for (std::size_t index = 0; index < stem_filters.size(); ++index)
    {
        const auto &item = stem_filters[index];
        if (std::find(config.skip_stems.begin(), config.skip_stems.end(), item.first) != config.skip_stems.end())
        {
            logs.push_back("skip_stem=" + item.first);
            continue;
        }
        emit_progress("separate", 0.20 + 0.18 * static_cast<double>(index), "生成 " + item.first);
        const fs::path stem_path = stems_dir / (item.first + ".wav");
        if (!run_ffmpeg_filter(prepared_wav, stem_path, item.second))
        {
            logs.push_back("filter failed: " + item.first);
            write_error_manifest(context, "生成 stem 失败: " + item.first, logs);
            return 5;
        }
        stems.push_back(make_stem_info(item.first, stem_path));
    }

    logs.push_back("stem_count=" + std::to_string(stems.size()));
    write_separate_manifest(context, model, stems, logs);
    emit_progress("separate", 1.0, "分离完成");
    return 0;
}

int run_transcribe(const CommandContext &context)
{
    ensure_directory(context.output_dir);
    std::vector<std::string> logs;
    const RuntimeConfig config = load_runtime_config(context.config_path);

    if (!fs::exists(context.input_audio_path))
    {
        write_error_manifest(context, "输入音频不存在", logs);
        return 2;
    }
    if (!check_ffmpeg())
    {
        logs.push_back("ffmpeg missing");
        write_error_manifest(context, "没找到 ffmpeg", logs);
        return 3;
    }

    const std::vector<ModelInfo> models = load_model_registry(context.model_registry_path);
    const ModelInfo model = pick_model(models, "transcribe", "heuristic_transcribe_small");
    logs.push_back("config=" + path_text(context.config_path));
    emit_progress("transcribe", 0.10, "开始转谱");

    TrackInfo track = transcribe_file_to_outputs(context.input_audio_path, context.output_dir, config);
    if (track.midi_path.empty())
    {
        logs.push_back("transcribe returned empty");
        write_error_manifest(context, "转谱失败", logs);
        return 4;
    }

    const fs::path merged_midi_path = context.output_dir / "merged.mid";
    TrackMidiSpec merged_track;
    merged_track.name = track.stem_name;
    merged_track.instrument_hint = track.instrument_hint;
    merged_track.channel = (track.instrument_hint == "drums") ? 9 : 0;
    merged_track.program = program_for_hint(track.instrument_hint);
    merged_track.is_drum = track.instrument_hint == "drums";
    merged_track.notes = track.notes;
    if (!write_multi_track_midi(merged_midi_path, {merged_track}))
    {
        logs.push_back("write merged midi failed");
        write_error_manifest(context, "合并 MIDI 写出失败", logs);
        return 5;
    }

    write_transcribe_manifest(context, model, {track}, merged_midi_path, logs);
    emit_progress("transcribe", 1.0, "转谱完成");
    return 0;
}

int run_pipeline(const CommandContext &context)
{
    ensure_directory(context.output_dir);
    std::vector<std::string> logs;
    const RuntimeConfig config = load_runtime_config(context.config_path);

    if (!fs::exists(context.input_audio_path))
    {
        write_error_manifest(context, "输入音频不存在", logs);
        return 2;
    }
    if (!check_ffmpeg())
    {
        logs.push_back("ffmpeg missing");
        write_error_manifest(context, "没找到 ffmpeg", logs);
        return 3;
    }

    const std::vector<ModelInfo> models = load_model_registry(context.model_registry_path);
    const ModelInfo separate_model = pick_model(models, "separate", "heuristic_separate_small");
    const ModelInfo transcribe_model = pick_model(models, "transcribe", "heuristic_transcribe_small");
    logs.push_back("config=" + path_text(context.config_path));

    emit_progress("pipeline", 0.05, "开始分离");
    const CommandContext separate_context = {"separate", context.input_audio_path, context.output_dir / "separation", context.config_path, context.executable_path, context.executable_dir, context.model_registry_path};
    if (run_separate(separate_context) != 0)
    {
        logs.push_back("pipeline separate failed");
        write_error_manifest(context, "pipeline 分离失败", logs);
        return 4;
    }

    const fs::path stems_dir = separate_context.output_dir / "stems";
    std::vector<std::string> stem_names = config.target_stems;
    if (stem_names.empty())
    {
        stem_names = {"drums", "bass", "other", "vocals"};
    }
    std::vector<StemInfo> stems;
    for (const std::string &name : stem_names)
    {
        const fs::path stem_path = stems_dir / (name + ".wav");
        if (fs::exists(stem_path))
        {
            stems.push_back(make_stem_info(name, stem_path));
        }
    }

    if (stems.empty())
    {
        logs.push_back("no stems after separate");
        write_error_manifest(context, "pipeline 没生成 stem", logs);
        return 5;
    }

    emit_progress("pipeline", 0.50, "开始逐 stem 转谱");
    std::vector<TrackInfo> tracks;
    std::vector<TrackMidiSpec> midi_tracks;
    for (std::size_t index = 0; index < stems.size(); ++index)
    {
        const StemInfo &stem = stems[index];
        emit_progress("pipeline", 0.55 + 0.10 * static_cast<double>(index), "转谱 " + stem.name);
        const TrackInfo track = transcribe_file_to_outputs(stem.audio_path, context.output_dir / "transcription" / stem.name, config);
        if (track.midi_path.empty())
        {
            logs.push_back("transcribe failed: " + stem.name);
            write_error_manifest(context, "pipeline 转谱失败: " + stem.name, logs);
            return 6;
        }
        tracks.push_back(track);

        TrackMidiSpec midi_track;
        midi_track.name = track.stem_name;
        midi_track.instrument_hint = track.instrument_hint;
        midi_track.channel = (track.instrument_hint == "drums") ? 9 : static_cast<int>(index % 8);
        if (midi_track.channel == 9)
        {
            midi_track.channel = static_cast<int>((index + 1) % 8);
        }
        midi_track.program = program_for_hint(track.instrument_hint);
        midi_track.is_drum = track.instrument_hint == "drums";
        midi_track.notes = track.notes;
        midi_tracks.push_back(midi_track);
    }

    const fs::path merged_midi_path = context.output_dir / "merged.mid";
    if (!write_multi_track_midi(merged_midi_path, midi_tracks))
    {
        logs.push_back("write merged midi failed");
        write_error_manifest(context, "pipeline 合并 MIDI 写出失败", logs);
        return 7;
    }

    logs.push_back("stem_count=" + std::to_string(stems.size()));
    logs.push_back("track_count=" + std::to_string(tracks.size()));
    write_pipeline_manifest(context, separate_model, transcribe_model, stems, tracks, merged_midi_path, logs);
    emit_progress("pipeline", 1.0, "pipeline finished");
    return 0;
}

} // namespace audio_tools
