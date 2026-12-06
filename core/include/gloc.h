#ifndef GLOC_H
#define GLOC_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Connect through the loopback tunnel. `pairing` is the pairing file content,
/// `ip` is the tunnel address (LocalDevVPN uses "10.7.0.1").
/// Returns 0 on success, negative on error (see gloc_last_error).
int32_t gloc_connect(const uint8_t *pairing, size_t pairing_len, const char *ip);

/// Simulate a location. Keeps the connection open so it stays simulated.
int32_t gloc_set(double lat, double lon);

/// Return to the real location.
int32_t gloc_clear(void);

/// Close the connection (also ends the simulation).
void gloc_disconnect(void);

/// 1 if connected, else 0.
int32_t gloc_is_connected(void);

/// Last error message. Never null.
const char *gloc_last_error(void);

#ifdef __cplusplus
}
#endif

#endif
