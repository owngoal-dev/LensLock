// SPDX-License-Identifier: MIT
// Copyright (c) 2026 OwnGoal Studio
//
// The substrate-compatible hooking interface Apelin's tweak templates call.
// Written for Apelin from the published function signatures; no header is
// copied from Cydia Substrate, ElleKit or any other implementation.
//
// At run time these symbols come from whatever the bootstrap installs as the
// `mobilesubstrate` virtual package (ElleKit on current rootless and roothide
// bootstraps). The link stubs beside this header, lib/<bootstrap>/
// libsubstrate.tbd, name the install path that package provides.
#pragma once

#include <objc/runtime.h>

#ifdef __cplusplus
extern "C" {
#endif

#define APELIN_SUBSTRATE_EXPORT extern __attribute__((visibility("default")))

typedef const void *MSImageRef;

APELIN_SUBSTRATE_EXPORT void MSHookMessageEx(Class _class, SEL message, IMP hook, IMP *old);
APELIN_SUBSTRATE_EXPORT void MSHookFunction(void *symbol, void *replace, void **result);
APELIN_SUBSTRATE_EXPORT MSImageRef MSGetImageByName(const char *file);
APELIN_SUBSTRATE_EXPORT void *MSFindSymbol(MSImageRef image, const char *name);

#undef APELIN_SUBSTRATE_EXPORT

#ifdef __cplusplus
}
#endif
