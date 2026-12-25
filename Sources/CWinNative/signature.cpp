// Whether a file is signed by Microsoft: Windows verifies the signature, and the signing certificate (the one the
// signature's issuer and serial number name) is Microsoft's. A chain certificate that merely mentions Microsoft
// does not count. Many programs of Windows carry no signature in the file at all — theirs is in a catalog of the
// system, by the hash of the file — so when the file itself does not verify, the catalog that names its hash is
// verified instead (WTD_CHOICE_CATALOG, all member fields set), and its signer must be Microsoft's too.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <wincrypt.h>
#include <softpub.h>
#include <mscat.h>
#include <wintrust.h>

#include "versailles_win_signature.h"

// Older SDKs call this flag CERT_QUERY_CONTENT_FLAG_PKCS7_SIGNED_EMBED.
#ifndef CERT_QUERY_CONTENT_FLAG_PKCS7_SIGNED_EMBEDDED
#define CERT_QUERY_CONTENT_FLAG_PKCS7_SIGNED_EMBEDDED CERT_QUERY_CONTENT_FLAG_PKCS7_SIGNED_EMBED
#endif

#include <string>
#include <vector>

namespace {

std::wstring widen(const char* utf8) {
    int needed = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, nullptr, 0);
    if (needed <= 1) return {};
    std::wstring wide(static_cast<size_t>(needed - 1), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide.data(), needed);
    return wide;
}

bool serialMatches(const CRYPT_INTEGER_BLOB& wanted, const CRYPT_INTEGER_BLOB& given) {
    return wanted.cbData == given.cbData
        && (wanted.cbData == 0 || memcmp(wanted.pbData, given.pbData, given.cbData) == 0);
}

bool issuerMatches(const CERT_NAME_BLOB& wanted, const CERT_NAME_BLOB& given) {
    return wanted.cbData == given.cbData
        && (wanted.cbData == 0 || memcmp(wanted.pbData, given.pbData, given.cbData) == 0);
}

bool subjectIsMicrosoft(PCCERT_CONTEXT cert) {
    wchar_t buffer[512];
    DWORD length = CertGetNameStringW(cert, CERT_NAME_SIMPLE_DISPLAY_TYPE, 0, nullptr, buffer,
                                      static_cast<DWORD>(sizeof(buffer) / sizeof(buffer[0])));
    if (length == 0) return false;
    std::wstring subject(buffer, length > 0 ? length - 1 : 0);
    for (auto& ch : subject) ch = static_cast<wchar_t>(towlower(ch));
    return subject.find(L"microsoft") != std::wstring::npos;
}

// The certificate the signature was made with: the one whose issuer and serial number the signer info names.
PCCERT_CONTEXT signerCertificate(HCRYPTMSG message) {
    DWORD size = 0;
    if (!CryptMsgGetParam(message, CMSG_SIGNER_INFO_PARAM, 0, nullptr, &size) || size == 0) return nullptr;
    std::vector<BYTE> encoded(size);
    if (!CryptMsgGetParam(message, CMSG_SIGNER_INFO_PARAM, 0, encoded.data(), &size)) return nullptr;
    auto* info = reinterpret_cast<PCMSG_SIGNER_INFO>(encoded.data());

    DWORD count = 0;
    size = sizeof(count);
    if (!CryptMsgGetParam(message, CMSG_CERT_COUNT_PARAM, 0, &count, &size)) return nullptr;
    for (DWORD index = 0; index < count; ++index) {
        DWORD certSize = 0;
        if (!CryptMsgGetParam(message, CMSG_CERT_PARAM, index, nullptr, &certSize)) continue;
        std::vector<BYTE> certEncoded(certSize);
        if (!CryptMsgGetParam(message, CMSG_CERT_PARAM, index, certEncoded.data(), &certSize)) continue;
        PCCERT_CONTEXT cert = CertCreateCertificateContext(X509_ASN_ENCODING | PKCS_7_ASN_ENCODING,
                                                           certEncoded.data(), certSize);
        if (!cert) continue;
        if (issuerMatches(info->Issuer, cert->pCertInfo->Issuer)
            && serialMatches(info->SerialNumber, cert->pCertInfo->SerialNumber)) {
            return cert;
        }
        CertFreeCertificateContext(cert);
    }
    return nullptr;
}

LONG verifyTrust(DWORD choice, void* info, DWORD provFlags = 0) {
    WINTRUST_DATA data{};
    data.cbStruct = sizeof(data);
    data.dwUIChoice = WTD_UI_NONE;
    data.fdwRevocationChecks = WTD_REVOKE_NONE;
    data.dwUnionChoice = choice;
    if (choice == WTD_CHOICE_FILE) data.pFile = static_cast<WINTRUST_FILE_INFO*>(info);
    else data.pCatalog = static_cast<WINTRUST_CATALOG_INFO*>(info);
    data.dwProvFlags = provFlags;
    data.dwStateAction = WTD_STATEACTION_VERIFY;
    GUID policy = WINTRUST_ACTION_GENERIC_VERIFY_V2;
    LONG verdict = WinVerifyTrust(nullptr, &policy, &data);
    data.dwStateAction = WTD_STATEACTION_CLOSE;
    WinVerifyTrust(nullptr, &policy, &data);
    return verdict;
}

// Whether the PKCS7 at `path` (embedded in a program, or a catalog file itself) was signed by Microsoft.
bool signerIsMicrosoft(const std::wstring& path, bool embedded) {
    HCERTSTORE store = nullptr;
    HCRYPTMSG message = nullptr;
    DWORD flags = embedded ? CERT_QUERY_CONTENT_FLAG_PKCS7_SIGNED_EMBED : CERT_QUERY_CONTENT_FLAG_PKCS7_SIGNED;
    if (!CryptQueryObject(CERT_QUERY_OBJECT_FILE, path.c_str(), flags, CERT_QUERY_FORMAT_FLAG_BINARY, 0,
                           nullptr, nullptr, nullptr, &store, &message, nullptr)
        && !CryptQueryObject(CERT_QUERY_OBJECT_FILE, path.c_str(), CERT_QUERY_CONTENT_FLAG_ALL,
                              CERT_QUERY_FORMAT_FLAG_BINARY, 0, nullptr, nullptr, nullptr,
                              &store, &message, nullptr)) {
        return false;
    }
    PCCERT_CONTEXT signer = signerCertificate(message);
    bool microsoft = signer && subjectIsMicrosoft(signer);
    if (signer) CertFreeCertificateContext(signer);
    if (message) CryptMsgClose(message);
    if (store) CertCloseStore(store, 0);
    return microsoft;
}

std::wstring hexUppercase(const std::vector<BYTE>& bytes) {
    static constexpr wchar_t digits[] = L"0123456789ABCDEF";
    std::wstring tag;
    tag.reserve(bytes.size() * 2);
    for (BYTE byte : bytes) {
        tag.push_back(digits[byte >> 4]);
        tag.push_back(digits[byte & 15]);
    }
    return tag;
}

// The catalog of the system that names this file by its hash verifies, and its signer is Microsoft. False when
// there is no such catalog, when it does not verify, or when another hand signed it.
bool signedByMicrosoftViaCatalog(const std::wstring& path, HANDLE file) {
    bool microsoft = false;
    for (int attempt = 0; attempt < 3 && !microsoft; ++attempt) {
        HCATADMIN admin = nullptr;
        bool acquired = attempt == 0
            ? CryptCATAdminAcquireContext2(&admin, nullptr, L"SHA256", nullptr, 0)
            : attempt == 1
                ? CryptCATAdminAcquireContext2(&admin, nullptr, L"SHA1", nullptr, 0)
                : CryptCATAdminAcquireContext(&admin, nullptr, 0);
        if (!acquired) continue;
        SetFilePointer(file, 0, nullptr, FILE_BEGIN);
        DWORD hashLength = 0;
        CryptCATAdminCalcHashFromFileHandle2(admin, file, &hashLength, nullptr, 0);
        std::vector<BYTE> hash(hashLength);
        SetFilePointer(file, 0, nullptr, FILE_BEGIN);
        bool hashed = hashLength > 0
            && CryptCATAdminCalcHashFromFileHandle2(admin, file, &hashLength, hash.data(), 0);
        if (!hashed) {
            CryptCATAdminReleaseContext(admin, 0);
            continue;
        }
        std::wstring tag = hexUppercase(hash);
        // Each enumeration frees the previous handle; releasing here again would free it twice. Release
        // only the handle still held when the loop stops early.
        HCATINFO catalog = nullptr;
        for (int catalogs = 0; catalogs < 4 && !microsoft; ++catalogs) {
            catalog = CryptCATAdminEnumCatalogFromHash(admin, hash.data(), hashLength, 0,
                                                        catalog ? &catalog : nullptr);
            if (!catalog) break;
            CATALOG_INFO info{};
            info.cbStruct = sizeof(info);
            if (CryptCATCatalogInfoFromContext(catalog, &info, 0)) {
                WINTRUST_CATALOG_INFO trust{};
                trust.cbStruct = sizeof(trust);
                trust.pcwszCatalogFilePath = info.wszCatalogFile;
                trust.pcwszMemberTag = tag.c_str();
                trust.pcwszMemberFilePath = path.c_str();
                trust.hMemberFile = file;
                trust.pbCalculatedFileHash = hash.data();
                trust.cbCalculatedFileHash = hashLength;
                trust.hCatAdmin = admin;
                DWORD flags = WTD_CACHE_ONLY_URL_RETRIEVAL | WTD_REVOCATION_CHECK_CHAIN_EXCLUDE_ROOT
                    | WTD_USE_DEFAULT_OSVER_CHECK;
                microsoft = verifyTrust(WTD_CHOICE_CATALOG, &trust, flags) == ERROR_SUCCESS
                    && signerIsMicrosoft(info.wszCatalogFile, false);
            }
        }
        if (catalog) CryptCATAdminReleaseCatalogContext(admin, catalog, 0);
        CryptCATAdminReleaseContext(admin, 0);
    }
    return microsoft;
}

} // namespace

int versailles_win_is_microsoft_signed(const char* path_utf8) {
    if (!path_utf8) return 0;
    std::wstring path = widen(path_utf8);
    if (path.empty()) return 0;

    WINTRUST_FILE_INFO fileInfo{};
    fileInfo.cbStruct = sizeof(fileInfo);
    fileInfo.pcwszFilePath = path.c_str();
    if (verifyTrust(WTD_CHOICE_FILE, &fileInfo) == ERROR_SUCCESS) {
        return signerIsMicrosoft(path, true) ? 1 : 0;
    }
    // No signature in the file itself: the system's catalog may carry this program (notepad.exe, calc.exe, cmd.exe
    // and many more of the System32 are signed that way).
    HANDLE file = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING,
                              FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) return 0;
    bool microsoft = signedByMicrosoftViaCatalog(path, file);
    CloseHandle(file);
    return microsoft ? 1 : 0;
}
