// Whether a file is signed by Microsoft: Windows verifies the signature, and the signing certificate (the one the
// signature's issuer and serial number name, among the certificates embedded in the file) is Microsoft's. A chain
// certificate that merely mentions Microsoft does not count.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <softpub.h>
#include <wincrypt.h>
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
        && (wanted.cbData == 0 || memcmp(wanted.pbData, given.pbData, wanted.cbData) == 0);
}

bool issuerMatches(const CERT_NAME_BLOB& wanted, const CERT_NAME_BLOB& given) {
    return wanted.cbData == given.cbData
        && (wanted.cbData == 0 || memcmp(wanted.pbData, given.pbData, wanted.cbData) == 0);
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

// The certificate the embedded signature was made with: the one whose issuer and serial number the signer info names.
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

} // namespace

int versailles_win_is_microsoft_signed(const char* path_utf8) {
    if (!path_utf8) return 0;
    std::wstring path = widen(path_utf8);
    if (path.empty()) return 0;

    WINTRUST_FILE_INFO fileInfo{};
    fileInfo.cbStruct = sizeof(fileInfo);
    fileInfo.pcwszFilePath = path.c_str();
    WINTRUST_DATA data{};
    data.cbStruct = sizeof(data);
    data.dwUIChoice = WTD_UI_NONE;
    data.fdwRevocationChecks = WTD_REVOKE_NONE;
    data.dwUnionChoice = WTD_CHOICE_FILE;
    data.pFile = &fileInfo;
    data.dwStateAction = WTD_STATEACTION_VERIFY;
    GUID policy = WINTRUST_ACTION_GENERIC_VERIFY_V2;
    LONG verdict = WinVerifyTrust(nullptr, &policy, &data);
    data.dwStateAction = WTD_STATEACTION_CLOSE;
    WinVerifyTrust(nullptr, &policy, &data);
    if (verdict != ERROR_SUCCESS) return 0;

    HCERTSTORE store = nullptr;
    HCRYPTMSG message = nullptr;
    if (!CryptQueryObject(CERT_QUERY_OBJECT_FILE, path.c_str(),
                           CERT_QUERY_CONTENT_FLAG_PKCS7_SIGNED_EMBED, CERT_QUERY_FORMAT_FLAG_BINARY, 0,
                           nullptr, nullptr, nullptr, &store, &message, nullptr)) {
        return 0;
    }
    PCCERT_CONTEXT signer = signerCertificate(message);
    bool microsoft = signer && subjectIsMicrosoft(signer);
    if (signer) CertFreeCertificateContext(signer);
    if (message) CryptMsgClose(message);
    if (store) CertCloseStore(store, 0);
    return microsoft ? 1 : 0;
}
