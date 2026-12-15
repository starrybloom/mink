#include "mink_ffi.h"

/*
 * The C ABI is implemented in Rust (libmink_backend.a). This translation unit
 * exists so the CMinkFFI Clang target produces an object file for Xcode builds;
 * it also makes the compiler check that mink_ffi.h is self-contained.
 */
