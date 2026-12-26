// What an update asks of Windows itself: a signature, the power, the cost of the network, the last input.

#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "versailles_win_native.h"

#include <windows.h>
#include <bcrypt.h>
#include <netlistmgr.h>

#include <cstring>
#include <vector>

#pragma comment(lib, "bcrypt.lib")
#pragma comment(lib, "ole32.lib")

namespace {

bool sha256Of(const uint8_t* data, size_t count, UCHAR digest[32]) {
    if (count && !data) return false;
    BCRYPT_HASH_HANDLE hash = nullptr;
    bool ok = BCRYPT_SUCCESS(BCryptCreateHash(BCRYPT_SHA256_ALG_HANDLE, &hash, nullptr, 0, nullptr, 0, 0));
    if (ok && count) ok = BCRYPT_SUCCESS(BCryptHashData(hash, const_cast<PUCHAR>(data), static_cast<ULONG>(count), 0));
    ok = ok && BCRYPT_SUCCESS(BCryptFinishHash(hash, digest, 32, 0));
    if (hash) BCryptDestroyHash(hash);
    return ok;
}

} // namespace

int versailles_win_ecdsa_p256_verify(const uint8_t* public_xy, const uint8_t* message, size_t message_count,
                                    const uint8_t* signature) {
    if (!public_xy || !signature) return 0;
    UCHAR digest[32]{};
    if (!sha256Of(message, message_count, digest)) return 0;

    BCRYPT_ALG_HANDLE algorithm = nullptr;
    BCRYPT_KEY_HANDLE key = nullptr;
    int ok = 0;
    if (!BCRYPT_SUCCESS(BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_ECDSA_P256_ALGORITHM, nullptr, 0))) return 0;

    std::vector<UCHAR> blob(sizeof(BCRYPT_ECCKEY_BLOB) + 64);
    auto* header = reinterpret_cast<BCRYPT_ECCKEY_BLOB*>(blob.data());
    header->dwMagic = BCRYPT_ECDSA_PUBLIC_P256_MAGIC;
    header->cbKey = 32;
    memcpy(blob.data() + sizeof(BCRYPT_ECCKEY_BLOB), public_xy, 64);

    if (BCRYPT_SUCCESS(BCryptImportKeyPair(algorithm, nullptr, BCRYPT_ECCPUBLIC_BLOB, &key, blob.data(),
                                           static_cast<ULONG>(blob.size()), 0))) {
        ok = BCRYPT_SUCCESS(BCryptVerifySignature(key, nullptr, digest, 32, const_cast<PUCHAR>(signature), 64, 0)) ? 1 : 0;
    }
    if (key) BCryptDestroyKey(key);
    BCryptCloseAlgorithmProvider(algorithm, 0);
    return ok;
}

int versailles_win_power_enough(void) {
    SYSTEM_POWER_STATUS status{};
    if (!GetSystemPowerStatus(&status)) return 1;
    if (status.SystemStatusFlag) return 0;
    if (status.ACLineStatus == 1) return 1;
    if (status.BatteryLifePercent == 255) return 1;
    return status.BatteryLifePercent >= 20 ? 1 : 0;
}

int versailles_win_network_metered(void) {
    INetworkCostManager* cost = nullptr;
    DWORD value = NLM_CONNECTION_COST_UNKNOWN;
    HRESULT started = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    HRESULT found = CoCreateInstance(CLSID_NetworkListManager, nullptr, CLSCTX_ALL, IID_INetworkCostManager,
                                     reinterpret_cast<void**>(&cost));
    if (SUCCEEDED(found) && cost) {
        cost->GetCost(&value, nullptr);
        cost->Release();
    }
    if (started == S_OK) CoUninitialize();
    return (value & (NLM_CONNECTION_COST_FIXED | NLM_CONNECTION_COST_VARIABLE | NLM_CONNECTION_COST_OVERDATALIMIT
                     | NLM_CONNECTION_COST_CONGESTED | NLM_CONNECTION_COST_ROAMING))
        ? 1
        : 0;
}

double versailles_win_seconds_since_input(void) {
    LASTINPUTINFO info{};
    info.cbSize = sizeof(info);
    if (!GetLastInputInfo(&info)) return 1e9;
    return (GetTickCount() - info.dwTime) / 1000.0;
}
