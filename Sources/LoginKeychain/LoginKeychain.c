#include "LoginKeychain.h"

// The file-based login keychain can present its own access dialog even when
// LAContext disallows interaction. Its UI policy is scoped to this client.
// Keep the legacy API here until all supported installs use data protection.
// The caller serializes these reads. Never change item permissions or unlock a keychain.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
CFDataRef DaybreakCopyPassword(CFDictionaryRef query, OSStatus *status) {
    Boolean allowed = false;
    *status = SecKeychainGetUserInteractionAllowed(&allowed);
    if (*status != errSecSuccess) return NULL;
    if (allowed) {
        *status = SecKeychainSetUserInteractionAllowed(false);
        if (*status != errSecSuccess) return NULL;
    }
    CFTypeRef result = NULL;
    *status = SecItemCopyMatching(query, &result);
    if (allowed) {
        OSStatus restored = SecKeychainSetUserInteractionAllowed(true);
        if (restored != errSecSuccess) *status = restored;
    }
    if (result && (*status != errSecSuccess || CFGetTypeID(result) != CFDataGetTypeID())) {
        CFRelease(result);
        return NULL;
    }
    return (CFDataRef)result;
}
#pragma clang diagnostic pop
