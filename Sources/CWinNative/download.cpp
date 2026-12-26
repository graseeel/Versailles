// What a download needs besides Windows' own curl.exe and tar.exe: running them unseen, and the file's SHA-256.

#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "versailles_win_native.h"

#include <windows.h>
#include <bcrypt.h>

#include <memory>
#include <string>
#include <vector>

namespace {

std::wstring wide(const char* utf8) {
    if (!utf8) return {};
    int count = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, nullptr, 0);
    std::wstring text(count > 0 ? count - 1 : 0, L'\0');
    if (count > 1) MultiByteToWideChar(CP_UTF8, 0, utf8, -1, text.data(), count);
    return text;
}

struct Tool {
    HANDLE job = nullptr;
    HANDLE process = nullptr;
    ~Tool() {
        if (process) CloseHandle(process);
        if (job) CloseHandle(job); // ends the program if it still runs
    }
};

} // namespace

void* versailles_win_tool_start(const char* program_utf8, const char* arguments_utf8, const char* folder_utf8) {
    wchar_t system[MAX_PATH]{};
    if (!GetSystemDirectoryW(system, MAX_PATH)) return nullptr;
    const std::wstring program = std::wstring(system) + L"\\" + wide(program_utf8), folder = wide(folder_utf8);
    std::wstring line = L"\"" + program + L"\" " + wide(arguments_utf8);

    auto tool = std::make_unique<Tool>();
    tool->job = CreateJobObjectW(nullptr, nullptr);
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    if (!tool->job || !SetInformationJobObject(tool->job, JobObjectExtendedLimitInformation, &limits, sizeof(limits))) return nullptr;

    STARTUPINFOW startup{};
    startup.cb = sizeof(startup);
    PROCESS_INFORMATION started{};
    if (!CreateProcessW(program.c_str(), line.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW | CREATE_SUSPENDED, nullptr,
                        folder.c_str(), &startup, &started)) return nullptr;
    tool->process = started.hProcess;
    const bool held = AssignProcessToJobObject(tool->job, started.hProcess) != 0;
    if (held) ResumeThread(started.hThread);
    else TerminateProcess(started.hProcess, 1);
    CloseHandle(started.hThread);
    return held ? tool.release() : nullptr;
}

int versailles_win_tool_wait(void* handle, int wait_ms) {
    auto* tool = static_cast<Tool*>(handle);
    if (!tool || WaitForSingleObject(tool->process, static_cast<DWORD>(wait_ms)) != WAIT_OBJECT_0) return -1;
    DWORD code = 1;
    GetExitCodeProcess(tool->process, &code);
    return static_cast<int>(code & 0x7fffffff);
}

void versailles_win_tool_end(void* handle) {
    delete static_cast<Tool*>(handle);
}

int versailles_win_sha256(const char* path_utf8, char hex[65]) {
    HANDLE file = CreateFileW(wide(path_utf8).c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, nullptr);
    if (file == INVALID_HANDLE_VALUE) return 0;
    BCRYPT_HASH_HANDLE hash = nullptr;
    bool ok = BCRYPT_SUCCESS(BCryptCreateHash(BCRYPT_SHA256_ALG_HANDLE, &hash, nullptr, 0, nullptr, 0, 0));
    std::vector<UCHAR> buffer(1 << 20);
    for (DWORD read = 0; ok;) {
        ok = ReadFile(file, buffer.data(), static_cast<DWORD>(buffer.size()), &read, nullptr) != 0;
        if (!ok || read == 0) break;
        ok = BCRYPT_SUCCESS(BCryptHashData(hash, buffer.data(), read, 0));
    }
    UCHAR digest[32]{};
    ok = ok && BCRYPT_SUCCESS(BCryptFinishHash(hash, digest, sizeof(digest), 0));
    if (hash) BCryptDestroyHash(hash);
    CloseHandle(file);
    if (!ok) return 0;
    for (int i = 0; i < 32; ++i) {
        hex[i * 2] = "0123456789abcdef"[digest[i] >> 4];
        hex[i * 2 + 1] = "0123456789abcdef"[digest[i] & 15];
    }
    hex[64] = 0;
    return 1;
}

int versailles_win_sha256_bytes(const uint8_t* data, size_t size, char hex[65]) {
    if (!hex || (size > 0 && !data)) return 0;
    BCRYPT_HASH_HANDLE hash = nullptr;
    bool ok = BCRYPT_SUCCESS(BCryptCreateHash(BCRYPT_SHA256_ALG_HANDLE, &hash, nullptr, 0, nullptr, 0, 0));
    if (ok && size > 0) {
        ok = BCRYPT_SUCCESS(BCryptHashData(hash, const_cast<PUCHAR>(data), static_cast<ULONG>(size), 0));
    }
    UCHAR digest[32]{};
    ok = ok && BCRYPT_SUCCESS(BCryptFinishHash(hash, digest, sizeof(digest), 0));
    if (hash) BCryptDestroyHash(hash);
    if (!ok) return 0;
    for (int i = 0; i < 32; ++i) {
        hex[i * 2] = "0123456789abcdef"[digest[i] >> 4];
        hex[i * 2 + 1] = "0123456789abcdef"[digest[i] & 15];
    }
    hex[64] = 0;
    return 1;
}
