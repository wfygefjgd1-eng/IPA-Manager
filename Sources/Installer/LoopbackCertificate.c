#include "LoopbackCertificate.h"
#include <openssl/pkcs12.h>
#include <openssl/x509v3.h>

static int extension(X509 *cert, int nid, const char *value) {
    X509_EXTENSION *ext = X509V3_EXT_conf_nid(NULL, NULL, nid, value);
    if (!ext) return 0;
    int result = X509_add_ext(cert, ext, -1);
    X509_EXTENSION_free(ext);
    return result;
}

static int issue(X509 *cert, EVP_PKEY *key, X509 *issuer, EVP_PKEY *signer, int ca, int local) {
    X509_NAME *name = X509_get_subject_name(cert);
    const char *cn = local ? (ca ? "IPA GaN Local Test CA" : "ipa-gan-install.local") :
        ca ? "IPA GaN DNS Test CA" : "ipa-gan.backloop.dev";
    if (!X509_set_version(cert, 2) ||
        !ASN1_INTEGER_set(X509_get_serialNumber(cert), ca ? 1 : 2) ||
        !X509_gmtime_adj(X509_getm_notBefore(cert), -300) ||
        !X509_gmtime_adj(X509_getm_notAfter(cert), (ca ? 31L : 30L) * 86400) ||
        !X509_set_pubkey(cert, key) ||
        !X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_ASC, (const unsigned char *)cn, -1, -1, 0) ||
        !X509_set_issuer_name(cert, X509_get_subject_name(issuer)) ||
        !extension(cert, NID_basic_constraints, ca ? "critical,CA:TRUE,pathlen:0" : "critical,CA:FALSE") ||
        !extension(cert, NID_key_usage, ca ? "critical,keyCertSign,cRLSign" : "critical,digitalSignature,keyEncipherment"))
        return 0;
    if (!ca && (!extension(cert, NID_ext_key_usage, "serverAuth") ||
                !extension(cert, NID_subject_alt_name, local ? "DNS:ipa-gan-install.local,DNS:localhost,IP:127.0.0.1,IP:::1" : "DNS:ipa-gan.backloop.dev,DNS:localhost,IP:127.0.0.1,IP:::1"))) return 0;
    return X509_sign(cert, signer, EVP_sha256()) > 0;
}

int gan_create_tls(int local, const char *password, uint8_t *root, int rootSize, int *rootLen,
                   uint8_t *identity, int identitySize, int *identityLen) {
    int ok = 0;
    EVP_PKEY *caKey = EVP_RSA_gen(2048);
    EVP_PKEY *key = EVP_RSA_gen(2048);
    X509 *ca = X509_new(), *leaf = X509_new();
    PKCS12 *p12 = NULL;
    if (!caKey || !key || !ca || !leaf || !issue(ca, caKey, ca, caKey, 1, local) ||
        !issue(leaf, key, ca, caKey, 0, local)) goto done;
    // PKCS#12 compatibility with Security.framework. Only the leaf key is packaged.
    int pbe = NID_pbe_WithSHA1And3_Key_TripleDES_CBC;
    p12 = PKCS12_create(password, "IPA GaN Loopback TLS", key, leaf, NULL, pbe, pbe, 2048, 2048, 0);
    if (!p12 || !PKCS12_set_mac(p12, password, -1, NULL, 0, 2048, EVP_sha1())) goto done;
    *rootLen = i2d_X509(ca, NULL);
    *identityLen = i2d_PKCS12(p12, NULL);
    if (*rootLen <= 0 || *identityLen <= 0 || *rootLen > rootSize || *identityLen > identitySize) goto done;
    ok = i2d_X509(ca, &root) == *rootLen && i2d_PKCS12(p12, &identity) == *identityLen;
done:
    PKCS12_free(p12);
    EVP_PKEY_free(caKey);
    EVP_PKEY_free(key);
    X509_free(ca);
    X509_free(leaf);
    return ok;
}
