#pragma once
#include <stddef.h>
#include <stdint.h>
// All returned buffers contain only public information; release with pm_free.
// No network, keychain insertion, signing or certificate trust evaluation.
typedef struct { char *subject, *issuer, *serial, *sha256, *notBefore, *notAfter; } PMCertificate;
int pm_identity(const uint8_t *p, size_t n, const char *password, PMCertificate *out);
int pm_certificate(const uint8_t *p, size_t n, PMCertificate *out);
int pm_profile_content(const uint8_t *p, size_t n, uint8_t **bytes, size_t *len);
void pm_free(void *p);
void pm_clear_certificate(PMCertificate *c);
// Read-only format hint (<=1 MiB): 1 X509, 2 SubjectPublicKeyInfo, 3 PKCS12, 0 unknown.
// No password, private-key decoding, trust decision or output bytes.
int pm_public_container_kind(const uint8_t *p, size_t n);
// Stable binding of the exact public CMS envelope. Not a trust or revocation check.
int pm_profile_digest(const uint8_t *p, size_t n, uint8_t out[32]);
