// versailles_win_update.h - What an update asks of Windows: the signature, the power, the network, the last input.

#ifndef VERSAILLES_WIN_UPDATE_H
#define VERSAILLES_WIN_UPDATE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// ECDSA P-256: public_xy is 64 bytes (X then Y), signature is the 64 raw bytes. 1 = the signature is of this message.
int versailles_win_ecdsa_p256_verify(const uint8_t* public_xy, const uint8_t* message, size_t message_count,
                                    const uint8_t* signature);
// 1 when the computer is plugged in, or has enough battery and is not in battery saver.
int versailles_win_power_enough(void);
// 1 when this network is paid by the amount, or Windows asked to spare it.
int versailles_win_network_metered(void);
// Seconds since the last key or click of the person. A large number when it cannot be told.
double versailles_win_seconds_since_input(void);

#ifdef __cplusplus
}
#endif

#endif
