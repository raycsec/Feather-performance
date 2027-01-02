#pragma once
#include <stddef.h>
#include <stdint.h>
// All returned buffers contain only public information; release with pm_free.
// No network, keychain insertion, signing or certificate trust evaluation.
typedef struct { char *subject, *issuer, *serial, *sha256, *notBefore, *notAfter; } PMCertificate;
enum {
    PM_ID_OK=1, PM_ID_INVALID=-1, PM_ID_PASSWORD_OR_INTEGRITY=-2,
    PM_ID_UNSUPPORTED=-3, PM_ID_INCOMPLETE=-4, PM_ID_METADATA=-5,
    PM_ID_INTEGRITY_REQUIRED=-6, PM_ID_PBMAC1_UNAVAILABLE=-7
};
// Optional, public format metadata on a refused operation. These are *declared*
// OIDs, not inferred causes. No digest, account name, error strings or secret.
enum { PM_STAGE_UNKNOWN=0, PM_STAGE_INTEGRITY_UNAVAILABLE=1, PM_STAGE_AUTHENTICATED_CONTENT=2 };
enum { PM_DECL_HMAC_SHA1=1, PM_DECL_HMAC_SHA256=2, PM_DECL_HMAC_SHA384=4, PM_DECL_HMAC_SHA512=8,
       PM_DECL_PBMAC1=16, PM_DECL_PBES2=32, PM_DECL_PBKDF2=64, PM_DECL_AES128=128,
       PM_DECL_AES192=256, PM_DECL_AES256=512, PM_DECL_PBE_RC2_40=1024, PM_DECL_PBE_RC2_128=2048,
       PM_DECL_PBE_3DES=4096, PM_DECL_PBE_2DES=8192 };
typedef struct { int stage; uint32_t declared; } PMProtectionIssue;
int pm_inspect_identity_detail(const uint8_t *p, size_t n, const char *password, PMCertificate *out, PMProtectionIssue *issue);
// Exactly one caller-supplied credential; never changes caller-wide providers, retries passwords or evaluates trust.
int pm_inspect_identity(const uint8_t *p, size_t n, const char *password, PMCertificate *out);
int pm_certificate_digest(const uint8_t *p, size_t n, uint8_t out[32]);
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
