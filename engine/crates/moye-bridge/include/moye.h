#ifndef MOYE_H
#define MOYE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

uint32_t moye_abi_version(void);
/* Borrow exactly length UTF-8 bytes for this call. The returned UTF-8 JSON
   is NUL-terminated and owned by Rust. Release it once with moye_free. */
char *moye_request(const uint8_t *data, size_t length);
void moye_free(char *response);

#ifdef __cplusplus
}
#endif
#endif
