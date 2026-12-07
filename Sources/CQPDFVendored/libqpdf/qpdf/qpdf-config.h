/* Written by hand for Op's SwiftPM build (upstream generates it from qpdf-config.h.in with
 * CMake). Native crypto only: no OpenSSL or GnuTLS. */
#define DEFAULT_CRYPTO "native"
#define USE_CRYPTO_NATIVE 1

#define HAVE_INTTYPES_H 1
#define HAVE_STDINT_H 1

#if defined(__APPLE__) || defined(__linux__)
#define HAVE_EXTERN_LONG_TIMEZONE 1
#define HAVE_FSEEKO 1
#define HAVE_LOCALTIME_R 1
#define HAVE_RANDOM 1
#endif

#if defined(_WIN64) || defined(__LP64__)
#define SIZEOF_SIZE_T 8
#else
#define SIZEOF_SIZE_T 4
#endif
