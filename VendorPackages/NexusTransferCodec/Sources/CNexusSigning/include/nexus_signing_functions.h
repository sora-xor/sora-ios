// The functions of nexus_signing.h as the codec calls them. Xcode links a package before the app's own
// build phases run, so the package cannot link the library: the app does, and hands the functions over.
#ifndef NEXUS_SIGNING_FUNCTIONS_H
#define NEXUS_SIGNING_FUNCTIONS_H
#include "nexus_signing.h"
#ifdef __cplusplus
extern "C" {
#endif
struct nexus_signing_functions {
    int32_t (*public_key)(uint8_t, const uint8_t *, size_t, uint8_t *, size_t, size_t *);
    int32_t (*sign)(uint8_t, const uint8_t *, size_t, const uint8_t *, size_t, uint8_t *, size_t, size_t *);
    int32_t (*check_key)(uint8_t, const uint8_t *, size_t);
    int32_t (*verify)(uint8_t, const uint8_t *, size_t, const uint8_t *, size_t, const uint8_t *, size_t);
};
// Called once, before main. The table must live as long as the process.
void nexus_signing_register(const struct nexus_signing_functions *functions);
// The registered table, or NULL.
const struct nexus_signing_functions *nexus_signing_registered(void);
#ifdef __cplusplus
}
#endif
#endif
