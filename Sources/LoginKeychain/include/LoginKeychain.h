#pragma once
#include <Security/Security.h>

/// Read an existing login keychain password without showing authorization UI.
/// The caller must handle interaction-required errors with an explicit user action.
CFDataRef _Nullable RocketCopyPassword(CFDictionaryRef _Nonnull query, OSStatus * _Nonnull status)
    CF_RETURNS_RETAINED;
