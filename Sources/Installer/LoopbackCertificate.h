#pragma once
#include <stdint.h>
// Return a public DER root and an encrypted leaf identity. The CA key never leaves this call.
int gan_create_tls(int local, const char *password, uint8_t *root, int rootSize, int *rootLen,
                   uint8_t *identity, int identitySize, int *identityLen);
