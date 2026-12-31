#include "nexus_signing_functions.h"

static const struct nexus_signing_functions *registered;

void nexus_signing_register(const struct nexus_signing_functions *functions) { registered = functions; }

const struct nexus_signing_functions *nexus_signing_registered(void) { return registered; }
