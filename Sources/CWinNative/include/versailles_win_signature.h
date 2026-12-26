// versailles_win_signature.h - Whether a program file carries a valid Authenticode signature whose signer is
// Microsoft. The safety gate trusts a program of the Windows folder only with this as well: a copy that merely sits
// there, unsigned, is not the system's own.

#ifndef VERSAILLES_WIN_SIGNATURE_H
#define VERSAILLES_WIN_SIGNATURE_H

#ifdef __cplusplus
extern "C" {
#endif

// 1 when the file at `path_utf8` has a signature Windows verifies and the signing certificate is Microsoft's,
// 0 otherwise (no signature, a broken one, another signer, no file).
int versailles_win_is_microsoft_signed(const char* path_utf8);

#ifdef __cplusplus
}
#endif

#endif // VERSAILLES_WIN_SIGNATURE_H
