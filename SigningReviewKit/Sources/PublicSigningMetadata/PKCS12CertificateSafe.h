// Read compatibility for existing password-protected identities. Private to the
// C metadata reader and Feather's locally pinned Zsign adapter; never an export API.
#pragma once
#include <openssl/pkcs12.h>
#include <openssl/provider.h>
#include <openssl/err.h>
#include <openssl/evperr.h>
#include <string.h>

#if OPENSSL_VERSION_NUMBER >= 0x30500000L
static inline int ff_small_pbe(const ASN1_INTEGER *iter, const ASN1_OCTET_STRING *salt)
{
    uint64_t n = 0;
    return iter && ASN1_INTEGER_get_uint64(&n, iter) && n > 0 && n <= 250000 &&
        salt && ASN1_STRING_length(salt) > 0 && ASN1_STRING_length(salt) <= 64;
}
static inline int ff_pbe_parameters(const X509_ALGOR *alg)
{
    PBEPARAM *p = alg && alg->parameter ? (PBEPARAM *)ASN1_TYPE_unpack_sequence(ASN1_ITEM_rptr(PBEPARAM), alg->parameter) : NULL;
    int ok = p && ff_small_pbe(p->iter, p->salt);
    PBEPARAM_free(p);
    return ok;
}
static inline int ff_key_parameters(const PKCS12_SAFEBAG *bag)
{
    const X509_SIG *info = PKCS12_SAFEBAG_get0_pkcs8(bag);
    const X509_ALGOR *alg = NULL;
    if (info) X509_SIG_get0(info, &alg, NULL);
    if (!alg || !alg->algorithm || !alg->parameter) return 0;
    int nid = OBJ_obj2nid(alg->algorithm);
    if (nid == NID_pbe_WithSHA1And3_Key_TripleDES_CBC) return ff_pbe_parameters(alg);
    if (nid != NID_pbes2) return 0;
    PBE2PARAM *p = (PBE2PARAM *)ASN1_TYPE_unpack_sequence(ASN1_ITEM_rptr(PBE2PARAM), alg->parameter);
    PBKDF2PARAM *kdf = NULL;
    int ok = 0;
    if (p && p->encryption && p->encryption->algorithm && p->keyfunc && p->keyfunc->algorithm &&
        OBJ_obj2nid(p->keyfunc->algorithm) == NID_id_pbkdf2 && p->keyfunc->parameter) {
        nid = OBJ_obj2nid(p->encryption->algorithm);
        kdf = (PBKDF2PARAM *)ASN1_TYPE_unpack_sequence(ASN1_ITEM_rptr(PBKDF2PARAM), p->keyfunc->parameter);
        uint64_t length = 0;
        ok = (nid == NID_aes_128_cbc || nid == NID_aes_192_cbc || nid == NID_aes_256_cbc) &&
            kdf && kdf->salt && kdf->salt->type == V_ASN1_OCTET_STRING &&
            ff_small_pbe(kdf->iter, kdf->salt->value.octet_string) &&
            (!kdf->keylength || (ASN1_INTEGER_get_uint64(&length, kdf->keylength) && length > 0 && length <= 32));
    }
    PBKDF2PARAM_free(kdf); PBE2PARAM_free(p);
    return ok;
}
static inline int ff_default_provider_only(OSSL_PROVIDER *provider, void *ordinary)
{
    const char *name = OSSL_PROVIDER_get0_name(provider);
    if (!name || strcmp(name, "default") != 0) *(int *)ordinary = 0;
    return 1;
}
// This path is intentionally narrower than a general-purpose legacy provider.
// Only one RC2-40 encrypted certificate safe + one separately shrouded key.
static inline int ff_rc2_cert_identity(PKCS12 *pfx, const char *pass, EVP_PKEY **outKey, X509 **outLeaf)
{
    const X509_ALGOR *mac = NULL;
    const ASN1_INTEGER *iter = NULL;
    const ASN1_OCTET_STRING *salt = NULL;
    uint64_t iterations = 1;
    int size = i2d_PKCS12(pfx, NULL);
    if (!*pass || size <= 0 || size > (1 << 20) || strnlen(pass, 1025) > 1024) return 0;
    PKCS12_get0_mac(NULL, &mac, &salt, &iter, pfx);
    if (!mac || !mac->algorithm || !salt || ASN1_STRING_length(salt) > 64 ||
        (iter && !ASN1_INTEGER_get_uint64(&iterations, iter)) || !iterations || iterations > 250000) return 0;
    switch (OBJ_obj2nid(mac->algorithm)) {
        case NID_sha1: case NID_sha256: case NID_sha384: case NID_sha512: break;
        default: return 0;
    }
    // Never use a different policy in place of an explicitly configured one.
    if (OSSL_LIB_CTX_set0_default(NULL) != OSSL_LIB_CTX_get0_global_default()) return 0;
    char *props = EVP_get1_default_properties(NULL);
    int ordinary = props && !props[0];
    OPENSSL_free(props);
    if (!ordinary || !OSSL_PROVIDER_do_all(NULL, ff_default_provider_only, &ordinary) || !ordinary) return 0;

    STACK_OF(PKCS7) *safes = PKCS12_unpack_authsafes(pfx);
    PKCS7 *data = NULL;
    PKCS7_ENC_CONTENT *certSafe = NULL;
    STACK_OF(PKCS12_SAFEBAG) *keys = NULL, *certs = NULL;
    OSSL_LIB_CTX *ctx = NULL;
    OSSL_PROVIDER *def = NULL, *legacy = NULL;
    PKCS8_PRIV_KEY_INFO *plain = NULL;
    EVP_PKEY *key = NULL;
    X509 *leaf = NULL;
    int parsed = 0;
    if (sk_PKCS7_num(safes) != 2) goto end;
    for (int i = 0; i < 2; ++i) {
        PKCS7 *s = sk_PKCS7_value(safes, i);
        if (s && PKCS7_type_is_data(s)) data = s;
        else if (s && PKCS7_type_is_encrypted(s) && s->d.encrypted) certSafe = s->d.encrypted->enc_data;
    }
    if (!data || !certSafe || !certSafe->algorithm || !certSafe->algorithm->algorithm ||
        OBJ_obj2nid(certSafe->algorithm->algorithm) != NID_pbe_WithSHA1And40BitRC2_CBC ||
        !certSafe->content_type || OBJ_obj2nid(certSafe->content_type) != NID_pkcs7_data ||
        !certSafe->enc_data || !ff_pbe_parameters(certSafe->algorithm)) goto end;
    // Authenticate the ORIGINAL AuthenticatedSafe in the caller's context
    // before any legacy operation. Exactly the supplied nonempty credential.
    if (PKCS12_verify_mac(pfx, pass, -1) != 1) goto end;
    keys = PKCS12_unpack_p7data(data);
    if (sk_PKCS12_SAFEBAG_num(keys) != 1 ||
        PKCS12_SAFEBAG_get_nid(sk_PKCS12_SAFEBAG_value(keys, 0)) != NID_pkcs8ShroudedKeyBag ||
        !ff_key_parameters(sk_PKCS12_SAFEBAG_value(keys, 0))) goto end;
    // The key's protection is read by the ordinary provider policy. No key is
    // decrypted under the compatibility context, exported, or written to disk.
    plain = PKCS12_decrypt_skey(sk_PKCS12_SAFEBAG_value(keys, 0), pass, -1);
    if (!plain || !(key = EVP_PKCS82PKEY(plain))) goto end;

    ctx = OSSL_LIB_CTX_new();
    if (!ctx) goto end;
#if defined(__APPLE__)
    // Locked Apple binary has a built-in provider. Do not search the filesystem
    // or OPENSSL_MODULES for code, even on an unexpected/incomplete framework.
    if (!OSSL_PROVIDER_set_default_search_path(ctx, "/dev/null")) goto end;
#endif
    def = OSSL_PROVIDER_load(ctx, "default");
    legacy = def ? OSSL_PROVIDER_load(ctx, "legacy") : NULL;
    if (!legacy) goto end;
    certs = (STACK_OF(PKCS12_SAFEBAG) *)PKCS12_item_decrypt_d2i_ex(certSafe->algorithm,
        ASN1_ITEM_rptr(PKCS12_SAFEBAGS), pass, -1, certSafe->enc_data, 1, ctx, NULL);
    if (!certs || sk_PKCS12_SAFEBAG_num(certs) > 64) goto end;
    for (int i = 0; i < sk_PKCS12_SAFEBAG_num(certs); ++i) {
        PKCS12_SAFEBAG *b = sk_PKCS12_SAFEBAG_value(certs, i);
        if (!b || PKCS12_SAFEBAG_get_nid(b) != NID_certBag ||
            PKCS12_SAFEBAG_get_bag_nid(b) != NID_x509Certificate) goto end;
        X509 *cert = PKCS12_SAFEBAG_get1_cert(b);
        if (!cert) goto end;
        if (X509_check_private_key(cert, key) == 1) {
            if (leaf) { X509_free(cert); goto end; } // ambiguous leaf; refuse
            leaf = cert;
        } else X509_free(cert);
    }
    // An opened envelope without a matching leaf is an incomplete identity.
    if (leaf) { *outKey = key; *outLeaf = leaf; key = NULL; leaf = NULL; }
    parsed = 1;
end:
    X509_free(leaf); EVP_PKEY_free(key); PKCS8_PRIV_KEY_INFO_free(plain);
    sk_PKCS12_SAFEBAG_pop_free(certs, PKCS12_SAFEBAG_free);
    sk_PKCS12_SAFEBAG_pop_free(keys, PKCS12_SAFEBAG_free);
    sk_PKCS7_pop_free(safes, PKCS7_free);
    if (legacy) OSSL_PROVIDER_unload(legacy);
    if (def) OSSL_PROVIDER_unload(def);
    OSSL_LIB_CTX_free(ctx);
    return parsed;
}
#endif

// The caller enforces the exact end of the original input and validates the
// returned pair. Preserve the ordinary parser's errors when no match is found.
static inline int ff_parse_identity(PKCS12 *pfx, const char *pass, EVP_PKEY **key, X509 **leaf)
{
    if (!pfx || !pass || !key || !leaf || !PKCS12_mac_present(pfx)) return 0;
    ERR_clear_error(); // discard unrelated format probes (e.g. PEM before PFX in Zsign)
    if (PKCS12_parse(pfx, pass, key, leaf, NULL) == 1) return 1;
#if OPENSSL_VERSION_NUMBER >= 0x30500000L
    unsigned long first = ERR_peek_error(), last = ERR_peek_last_error();
    int why = ERR_GET_REASON(first);
    if (ERR_GET_LIB(first) != ERR_LIB_EVP || (why != ERR_R_UNSUPPORTED && why != ERR_R_FETCH_FAILED &&
        why != EVP_R_UNSUPPORTED_CIPHER && why != EVP_R_UNSUPPORTED_ALGORITHM)) return 0;
    if (ERR_GET_LIB(last) == ERR_LIB_PKCS12 && ERR_GET_REASON(last) == PKCS12_R_MAC_VERIFY_FAILURE) return 0;
    int marked = ERR_set_mark();
    int parsed = ff_rc2_cert_identity(pfx, pass, key, leaf);
    if (parsed || !marked) ERR_clear_error(); else ERR_pop_to_mark();
    return parsed;
#else
    return 0;
#endif
}
