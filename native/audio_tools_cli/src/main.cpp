// ============================================================================
// main.cpp - 原生音频辅助命令行入口
//
// 负责:
//   1. 解析 doctor / separate / transcribe / pipeline 四个命令
//   2. 统一构建命令上下文，交给 audio_tools.cpp 处理
//   3. 保持 Godot 侧参数协议稳定
// ============================================================================

#include "audio_tools.hpp"

#include <iostream>

namespace fs = std::filesystem;

static void print_usage()
{
    std::cerr
        << "用法:\n"
        << "  audio_tools_cli doctor <output_dir>\n"
        << "  audio_tools_cli separate <audio_path> <output_dir> [config_path]\n"
        << "  audio_tools_cli transcribe <audio_path> <output_dir> [config_path]\n"
        << "  audio_tools_cli pipeline <audio_path> <output_dir> [config_path]\n";
}

int main(int argc, char **argv)
{
    if (argc < 3)
    {
        print_usage();
        return 1;
    }

    const std::string command = argv[1];
    audio_tools::CommandContext context;
    context.command = command;
    context.executable_path = fs::absolute(argv[0]);
    context.executable_dir = context.executable_path.parent_path();
    context.model_registry_path = audio_tools::locate_model_registry(context.executable_path);

    if (command == "doctor")
    {
        context.output_dir = fs::absolute(argv[2]);
        return audio_tools::run_doctor(context);
    }

    if (argc < 4)
    {
        print_usage();
        return 1;
    }

    context.input_audio_path = fs::absolute(argv[2]);
    context.output_dir = fs::absolute(argv[3]);
    if (argc >= 5)
    {
        context.config_path = fs::absolute(argv[4]);
    }

    if (command == "separate")
    {
        return audio_tools::run_separate(context);
    }
    if (command == "transcribe")
    {
        return audio_tools::run_transcribe(context);
    }
    if (command == "pipeline")
    {
        return audio_tools::run_pipeline(context);
    }

    std::cerr << "未知命令: " << command << '\n';
    print_usage();
    return 1;
}
