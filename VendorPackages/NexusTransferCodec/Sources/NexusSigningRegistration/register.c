// Compiled into each program that links libnexus_signing.a: both apps, and the package's tests.
#include "../CNexusSigning/include/nexus_signing_functions.h"

static const struct nexus_signing_functions functions = {
    nexus_signing_public_key, nexus_signing_sign, nexus_signing_check_key, nexus_signing_verify,
};

__attribute__((constructor)) static void register_functions(void) { nexus_signing_register(&functions); }
