// utf8.h - The strings of the C interface are UTF-8; Windows speaks UTF-16.
#pragma once

#include <windows.h>

#include <string>

inline std::wstring wideFromUtf8(const char* text) {
    if (!text || !*text) return {};
    int needed = MultiByteToWideChar(CP_UTF8, 0, text, -1, nullptr, 0);
    if (needed <= 0) return {};
    std::wstring out(static_cast<size_t>(needed), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, text, -1, out.data(), needed);
    out.resize(static_cast<size_t>(needed - 1));
    return out;
}

inline std::wstring wideFromUtf8(const std::string& text) {
    return wideFromUtf8(text.c_str());
}

inline std::string utf8FromWide(const std::wstring& text) {
    if (text.empty()) return {};
    int needed = WideCharToMultiByte(CP_UTF8, 0, text.c_str(), -1, nullptr, 0, nullptr, nullptr);
    if (needed <= 0) return {};
    std::string out(static_cast<size_t>(needed), '\0');
    WideCharToMultiByte(CP_UTF8, 0, text.c_str(), -1, out.data(), needed, nullptr, nullptr);
    out.resize(static_cast<size_t>(needed - 1));
    return out;
}
