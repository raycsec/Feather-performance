// No global redirection in production: a test wrapper captures stdout only
// for this standalone synthetic process to verify ordinary concurrent callers.
#include "log.h"
#include "openssl.h"
#include <openssl/err.h>
#include <cassert>
#include <thread>
int main(){
    ZLog::SetLogLever(ZLog::E_DEBUG);
    assert(ZLog::IsDebug() && !ZLog::IsPrivate());
    {
        ZLog::PrivateScope outer(true);
        { ZLog::PrivateScope inner(false); assert(ZLog::IsPrivate() && !ZLog::IsDebug()); }
        ZLog::PrintV("private-synthetic-subject %s","hidden");
#if OPENSSL_VERSION_NUMBER >= 0x30000000L
        ERR_raise_data(ERR_LIB_USER,1,"%s","private-error-fixture");
#else
        ERR_put_error(ERR_LIB_USER,0,1,__FILE__,__LINE__);
#endif
        assert(ERR_peek_error()!=0 && !ZSignAsset::CMSError() && ERR_peek_error()==0);
        std::thread other([]{ assert(!ZLog::IsPrivate() && ZLog::IsDebug()); ZLog::Print("other-visible\n"); });
        other.join();
    }
    assert(!ZLog::IsPrivate() && ZLog::IsDebug());
    ZLog::Print("restored-visible\n");
}
