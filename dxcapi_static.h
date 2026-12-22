// MonoGame - Copyright (C) MonoGame Foundation, Inc

// This wraps <dxcapi.h> for linking the static dxcompiler library.

#ifndef DXCAPI_STATIC_H
#define DXCAPI_STATIC_H

#ifndef DXC_API_IMPORT
#define DXC_API_IMPORT
#endif

#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <unknwn.h>
#endif

#include "dxcapi.h"

extern "C" void DxcStaticShutdown();

#endif // DXCAPI_STATIC_H
