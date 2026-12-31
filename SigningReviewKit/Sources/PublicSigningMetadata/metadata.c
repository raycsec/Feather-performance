#include "PublicSigningMetadata.h"
#include <openssl/cms.h>
#include <openssl/evp.h>
#include <openssl/pkcs12.h>
#include <openssl/err.h>
#include <openssl/evperr.h>
#include <openssl/x509.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <time.h>
#define MAX_FILE (16u * 1024 * 1024)

void pm_free(void *p) { free(p); }
void pm_clear_certificate(PMCertificate *c) {
    if (!c) return;
    free(c->subject); free(c->issuer); free(c->serial); free(c->sha256); free(c->notBefore); free(c->notAfter);
    memset(c, 0, sizeof(*c));
}
static char *dn(const X509_NAME *name) {
    BIO *b = BIO_new(BIO_s_mem()); char *text = NULL, *ret = NULL;
    if (b && name && X509_NAME_print_ex(b, name, 0, XN_FLAG_RFC2253) >= 0) {
        long n = BIO_get_mem_data(b, &text);
        if (n >= 0 && n <= 8192 && (ret = calloc((size_t)n + 1, 1)) && n) memcpy(ret, text, (size_t)n);
    }
    BIO_free(b); return ret;
}
static char *hex(const unsigned char *p, size_t n) {
    if (!p || !n || n > 256) return NULL;
    static const char digits[] = "0123456789ABCDEF"; char *s = malloc(2*n+1);
    if (!s) return NULL;
    for (size_t i = 0; i < n; ++i) { s[2*i] = digits[p[i] >> 4]; s[2*i+1] = digits[p[i] & 15]; }
    s[2*n] = 0; return s;
}
static char *date(const ASN1_TIME *in) {
    struct tm t = {0}; char buf[32];
    if (!in || !ASN1_TIME_to_tm(in, &t) || snprintf(buf, sizeof(buf), "%04d-%02d-%02dT%02d:%02d:%02dZ",
        t.tm_year+1900, t.tm_mon+1, t.tm_mday, t.tm_hour,t.tm_min,t.tm_sec) != 20) return NULL;
    return strdup(buf);
}
static int metadata(X509 *x, PMCertificate *out) {
    unsigned char d[EVP_MAX_MD_SIZE]; unsigned int n = 0;
    const ASN1_INTEGER *serial = X509_get0_serialNumber(x);
    if (!serial || X509_digest(x, EVP_sha256(), d, &n) != 1 || n != 32) return 0;
    out->subject = dn(X509_get_subject_name(x)); out->issuer = dn(X509_get_issuer_name(x));
    out->serial = hex(ASN1_STRING_get0_data(serial), ASN1_STRING_length(serial));
    out->sha256 = hex(d,n);
    out->notBefore = date(X509_get0_notBefore(x)); out->notAfter = date(X509_get0_notAfter(x));
    if (out->subject && out->issuer && out->serial && out->sha256 && out->notBefore && out->notAfter) return 1;
    pm_clear_certificate(out); return 0;
}
int pm_inspect_identity(const uint8_t *p, size_t n, const char *password, PMCertificate *out) {
    if (!out || !p || !password || !n || n > MAX_FILE) return PM_ID_INVALID;
    memset(out, 0, sizeof(*out));
    // OpenSSL queues are local to this thread. Never log their contents or let
    // an error from a different operation become the explanation here.
    ERR_clear_error();
    const unsigned char *pos = p;
    PKCS12 *bag = d2i_PKCS12(NULL,&pos,(long)n);
    EVP_PKEY *key = NULL; X509 *x = NULL; int status=PM_ID_INVALID;
    if (bag && pos == p+n && !PKCS12_mac_present(bag)) {
        // This is the password-integrity import route. A certificate/key pair
        // alone cannot replace authentication of the original safe contents.
        status=PM_ID_INTEGRITY_REQUIRED;
    } else if (bag && pos == p+n) {
        // PKCS12_parse verifies the MAC with the supplied credential while
        // decoding the original BER authSafe octets. No normalization, provider
        // changes, alternate parser, sidecar authorization or stripped MAC.
        if (PKCS12_parse(bag,password,&key,&x,NULL) != 1) {
            int unsupported=0, mac=0; unsigned long err;
            while ((err=ERR_get_error()) != 0) {
                int reason=ERR_GET_REASON(err);
                unsupported |= reason==ERR_R_UNSUPPORTED || reason==ERR_R_FETCH_FAILED ||
                    (ERR_GET_LIB(err)==ERR_LIB_EVP && (reason==EVP_R_UNSUPPORTED_ALGORITHM ||
                     reason==EVP_R_UNKNOWN_PBE_ALGORITHM || reason==EVP_R_UNSUPPORTED_CIPHER ||
                     reason==EVP_R_UNSUPPORTED_KEY_DERIVATION_FUNCTION)) ||
                    (ERR_GET_LIB(err)==ERR_LIB_PKCS12 && (reason==PKCS12_R_UNKNOWN_DIGEST_ALGORITHM ||
                     reason==PKCS12_R_UNSUPPORTED_PKCS12_MODE));
                mac |= ERR_GET_LIB(err)==ERR_LIB_PKCS12 && reason==PKCS12_R_MAC_VERIFY_FAILURE;
            }
            status=unsupported ? PM_ID_UNSUPPORTED : mac ? PM_ID_PASSWORD_OR_INTEGRITY : PM_ID_INVALID;
            // Give the narrower integrity diagnosis only if this reader is
            // actually unable to verify PBMAC1. A different unsupported inner
            // cipher must not be mislabeled merely because PBMAC1 is present.
            if (unsupported) {
                const X509_ALGOR *integrity=NULL;const ASN1_OBJECT *oid=NULL;
                PKCS12_get0_mac(NULL,&integrity,NULL,NULL,bag);
                if (integrity) X509_ALGOR_get0(&oid,NULL,NULL,integrity);
                // PBMAC1 support was added to upstream OpenSSL in 3.4. Newer
                // versions may still report a policy rejection; keep the more
                // general 'unavailable' category rather than infer its stage.
#if OPENSSL_VERSION_NUMBER < 0x30400000L
                if (oid && OBJ_obj2nid(oid)==NID_pbmac1) status=PM_ID_PBMAC1_UNAVAILABLE;
#else
                (void)oid;
#endif
            }
        } else if (!key || !x || X509_check_private_key(x,key)!=1) status=PM_ID_INCOMPLETE;
        else status=metadata(x,out) ? PM_ID_OK : PM_ID_METADATA;
    }
    EVP_PKEY_free(key); X509_free(x); PKCS12_free(bag); ERR_clear_error();
    return status;
}
int pm_identity(const uint8_t *p, size_t n, const char *password, PMCertificate *out) {
    return pm_inspect_identity(p,n,password,out)==PM_ID_OK;
}
int pm_certificate_digest(const uint8_t *p, size_t n, uint8_t out[32]) {
    if (!p || !n || n>256*1024 || !out) return 0;
    const unsigned char *pos=p; unsigned int written=0;
    X509 *x=d2i_X509(NULL,&pos,(long)n);
    int ok=x && pos==p+n && X509_digest(x,EVP_sha256(),out,&written)==1 && written==32;
    X509_free(x);return ok;
}
int pm_certificate(const uint8_t *p, size_t n, PMCertificate *out) {
    if (!out || !p || !n || n > 256*1024) return 0;
    memset(out,0,sizeof(*out)); const unsigned char *pos = p;
    X509 *x = d2i_X509(NULL,&pos,(long)n); int ok = x && pos == p+n && metadata(x,out);
    X509_free(x); return ok;
}
int pm_profile_content(const uint8_t *p,size_t n,uint8_t **bytes,size_t *len) {
    if (!bytes || !len) return 0;
    *bytes = NULL; *len = 0;
    if (!p || !n || n > MAX_FILE) return 0;
    const unsigned char *pos = p; CMS_ContentInfo *cms = d2i_CMS_ContentInfo(NULL,&pos,(long)n);
    if (cms && pos == p+n && OBJ_obj2nid(CMS_get0_type(cms)) == NID_pkcs7_signed &&
        OBJ_obj2nid(CMS_get0_eContentType(cms)) == NID_pkcs7_data &&
        sk_CMS_SignerInfo_num(CMS_get0_SignerInfos(cms)) > 0) {
        ASN1_OCTET_STRING **body = CMS_get0_content(cms);
        int size = body && *body ? ASN1_STRING_length(*body) : 0;
        if (size > 0 && (size_t)size <= MAX_FILE && (*bytes = malloc((size_t)size))) {
            memcpy(*bytes, ASN1_STRING_get0_data(*body),(size_t)size); *len=(size_t)size;
        }
    }
    CMS_ContentInfo_free(cms); return *bytes != NULL;
}

#include <openssl/pem.h>
static int space_byte(unsigned char c) { return c==' ' || c=='\t' || c=='\r' || c=='\n'; }
static int der_kind(const uint8_t *p, size_t n, int hint) {
    const unsigned char *end=p+n,*pos=p; int ok;
    if (!hint || hint==1) {
        X509 *x=d2i_X509(NULL,&pos,(long)n); ok=x && pos==end; X509_free(x); if (ok) return 1;
    }
    if (!hint || hint==2) {
        pos=p; EVP_PKEY *pub=d2i_PUBKEY(NULL,&pos,(long)n); ok=pub && pos==end; EVP_PKEY_free(pub); if (ok) return 2;
    }
    if (!hint) {
        pos=p; PKCS12 *bag=d2i_PKCS12(NULL,&pos,(long)n);
        STACK_OF(PKCS7) *safes = bag && pos==end ? PKCS12_unpack_authsafes(bag) : NULL;
        ok=safes && sk_PKCS7_num(safes)>0; sk_PKCS7_pop_free(safes,PKCS7_free); PKCS12_free(bag);
        if (ok) return 3;
    }
    return 0;
}
int pm_public_container_kind(const uint8_t *p, size_t n) {
    if (!p || !n || n>(1u<<20)) return 0;
    if (*p==0x30) return der_kind(p,n,0);
    while (n && space_byte(*p)) { ++p; --n; }
    const char *cert="-----BEGIN CERTIFICATE-----", *pub="-----BEGIN PUBLIC KEY-----";
    if (!(n>=strlen(cert) && !memcmp(p,cert,strlen(cert))) && !(n>=strlen(pub) && !memcmp(p,pub,strlen(pub)))) return 0;
    BIO *in=BIO_new_mem_buf(p,(int)n); char *name=NULL,*header=NULL; unsigned char *body=NULL; long len=0;
    int kind=0;
    if (in && PEM_read_bio(in,&name,&header,&body,&len)==1 && name && header && !*header && body && len>0) {
        char *tail=NULL; long rest=BIO_get_mem_data(in,&tail);
        int clean=rest>=0; for (long i=0;i<rest;++i) if (!space_byte((unsigned char)tail[i])) clean=0;
        int hint=!strcmp(name,"CERTIFICATE") ? 1 : !strcmp(name,"PUBLIC KEY") ? 2 : 0;
        if (clean && hint) kind=der_kind(body,(size_t)len,hint);
    }
    OPENSSL_free(name); OPENSSL_free(header); OPENSSL_free(body); BIO_free(in); return kind;
}

int pm_profile_digest(const uint8_t *p, size_t n, uint8_t out[32]) {
    unsigned int k=0;
    return p && out && n && n<=MAX_FILE && EVP_Digest(p,n,out,&k,EVP_sha256(),NULL)==1 && k==32;
}
