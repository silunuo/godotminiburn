// ============================================================================
// main.cpp - 原生音频辅助命令行入口
//
// 负责：
//   1. 提供 separate / transcribe 两个命令入口
//   2. 统一输出 manifest.json
//   3. 给 Godot 主程序预留稳定 CLI 协议
//
// 当前状态：
//   1. 这里只放占位实现
//   2. 后续接 Demucs / ONNX / SDL 时保持命令行参数不变
// ============================================================================

#include <filesystem>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>

namespace fs = std::filesystem;

// ================================================================
// 辅助
// ================================================================

/// <summary>
/// 生成一个简单的 manifest.json，锁住首版输出协议。
/// </summary>
static int write_manifest(const std::string &command, const std::string &audio_path, const fs::path &output_dir)
{
    fs::create_directories(output_dir);

    const fs::path manifest_path = output_dir / "manifest.json";
    std::ofstream manifest(manifest_path, std::ios::binary);
    if (!manifest.is_open())
    {
        std::cerr << "无法写入 manifest.json: " << manifest_path.string() << '\n';
        return 2;
    }

    std::ostringstream content;
    content
        << "{\n"
        << "  \"status\": \"stub\",\n"
        << "  \"command\": \"" << command << "\",\n"
        << "  \"audio_path\": \"" << audio_path << "\",\n"
        << "  \"output_dir\": \"" << output_dir.string() << "\",\n"
        << "  \"message\": \"native helper stub is alive\"\n"
        << "}\n";

    manifest << content.str();
    manifest.close();
    std::cout << "stub manifest written: " << manifest_path.string() << '\n';
    return 0;
}

// ================================================================
// 入口
// ================================================================

/// <summary>
/// 命令格式：
/// 1. audio_tools_cli separate <audio_path> <output_dir> [config_path]
/// 2. audio_tools_cli transcribe <audio_path> <output_dir> [config_path]
/// </summary>
int main(int argc, char **argv)
{
    if (argc < 4)
    {
        std::cerr
            << "参数不够。\n"
            << "用法:\n"
            << "  audio_tools_cli separate <audio_path> <output_dir> [config_path]\n"
            << "  audio_tools_cli transcribe <audio_path> <output_dir> [config_path]\n";
        return 1;
    }

    const std::string command = argv[1];
    const std::string audio_path = argv[2];
    const fs::path output_dir = argv[3];

    if (command != "separate" && command != "transcribe")
    {
        std::cerr << "未知命令: " << command << '\n';
        return 1;
    }

    // 这里先只写占位输出，后面再接真实后端。
    return write_manifest(command, audio_path, output_dir);
}
