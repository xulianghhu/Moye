#ifndef MOYE_H
#define MOYE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

uint32_t moye_abi_version(void);
#if defined(__APPLE__) && defined(__ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__)
/* Borrow the immutable PDF bytes. Positive page count, -1 for a Moye edition,
   -2 for oversized input, 0 for restricted or invalid input. */
int32_t moye_scan_pdf_pages(const uint8_t *data, size_t length);
#endif
/* Borrow exactly length UTF-8 bytes for this call. The returned UTF-8 JSON
   is NUL-terminated and owned by Rust. Release it once with moye_free. */
char *moye_request(const uint8_t *data, size_t length);
void moye_free(char *response);

#ifdef __cplusplus
}
#endif
#endif
