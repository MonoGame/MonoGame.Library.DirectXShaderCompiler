// MonoGame - Copyright (C) MonoGame Foundation, Inc

// This wraps <d3d12shader.h> for linking the static dxcompiler library.

#ifndef D3D12SHADER_STATIC_H
#define D3D12SHADER_STATIC_H

#include "dxcapi_static.h"

#ifdef _WIN32
#include <d3d12shader.h>
#else
#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wnon-virtual-dtor"
#endif
#define interface struct
#include "d3d12shader.h"
#undef interface
#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic pop
#endif
#endif

#endif // D3D12SHADER_STATIC_H
