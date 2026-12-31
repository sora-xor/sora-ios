// Public keys and signatures for every signing algorithm of Iroha. Every function returns 0 on success.
#ifndef NEXUS_SIGNING_H
#define NEXUS_SIGNING_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
int32_t nexus_signing_public_key(uint8_t tag, const uint8_t *seed, size_t seed_len,
                                 uint8_t *out, size_t capacity, size_t *written);
int32_t nexus_signing_sign(uint8_t tag, const uint8_t *seed, size_t seed_len, const uint8_t *message,
                           size_t message_len, uint8_t *out, size_t capacity, size_t *written);
int32_t nexus_signing_check_key(uint8_t tag, const uint8_t *key, size_t key_len);
int32_t nexus_signing_verify(uint8_t tag, const uint8_t *key, size_t key_len, const uint8_t *message,
                             size_t message_len, const uint8_t *signature, size_t signature_len);
#ifdef __cplusplus
}
#endif
#endif
