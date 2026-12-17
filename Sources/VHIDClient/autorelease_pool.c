// Replaces vendor PQRSOSXAutoreleasePoolImpl.m (which needs -fno-objc-arc,
// something SwiftPM cannot set per file) with the runtime's own pool calls.
#include "pqrs/osx/autorelease_pool/impl/impl.h"

extern void *objc_autoreleasePoolPush(void);
extern void objc_autoreleasePoolPop(void *token);

void *pqrs_osx_autorelease_pool_push(void) { return objc_autoreleasePoolPush(); }
void pqrs_osx_autorelease_pool_pop(void *token) { objc_autoreleasePoolPop(token); }
