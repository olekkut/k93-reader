#ifndef K93_CA_BUNDLE_H
#define K93_CA_BUNDLE_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Embedded Mozilla Root CA bundle generated from /etc/ssl/certs/ca-certificates.crt.
 * Each entry in k93_mozilla_ca_certs is a NUL-terminated PEM certificate string so
 * callers can parse cert-by-cert with mbedtls_x509_crt_parse and safely skip any
 * certificate using an algorithm disabled in the embedded TLS build.
 */
extern const char * const k93_mozilla_ca_certs[];
extern const size_t k93_mozilla_ca_cert_count;

#ifdef __cplusplus
}
#endif

#endif /* K93_CA_BUNDLE_H */
