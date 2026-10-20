/*  Password hashing with scrypt, from the OpenSSL already linked here.
 *
 *  The stored format used to be one pass of SHA1 over nonce, uid and
 *  password, which is what snac2 does.  A stolen basedir gave away every
 *  password at the speed a graphics card can hash, which is very fast.
 *  scrypt costs memory as well as time, so the same card no longer helps
 *  much, and the cost parameters travel with each stored hash.
 *
 *  This side does the arithmetic and nothing else: it takes bytes, it
 *  returns bytes, and it never sees a file or a format.
 *
 *  SPDX-License-Identifier: EUPL-1.2
 */

#include <openssl/evp.h>
#include <string.h>

/*  N must be a power of two.  At N=16384, r=8, p=1 one hash costs about
 *  16 MB and a few milliseconds, which is the usual starting point and
 *  still comfortable on a small server: a login is rare, and the point
 *  is that a million guesses are not.
 */
int stabbypossum_scrypt_hash(const char *password, size_t password_length,
                          const unsigned char *salt, size_t salt_length,
                          unsigned long long cost, unsigned long long block,
                          unsigned long long parallel, unsigned char *out,
                          size_t out_length) {
  if (password == NULL || salt == NULL || out == NULL) {
    return 0;
  }

  /*  The memory limit has to cover 128 * r * N, or OpenSSL refuses.  The
   *  caller chooses the parameters, so the room is computed from them
   *  rather than fixed here, with a ceiling so a bad stored value cannot
   *  ask for the whole machine.
   */
  unsigned long long needed = 128ULL * block * cost;
  if (needed > (1ULL << 30)) {
    return 0;
  }

  if (EVP_PBE_scrypt(password, password_length, salt, salt_length, cost,
                     block, parallel, needed + (1ULL << 20), out,
                     out_length) != 1) {
    return 0;
  }

  return 1;
}
