#pragma once

#include "core/exception.hpp"
#include "core/types.hpp"

#include "fc/exception/exception.hpp"

#include <exception>
#include <functional>
#include <stdexcept>
#include <string>

//#define WAX_EXCEPTION_LOGGING
#ifdef WAX_EXCEPTION_LOGGING
  #define WAX_EXCEPTION_ILOG( FORMAT, ...) ilog( FORMAT, __VA_ARGS__ )
  #define WAX_EXCEPTION_WLOG( FORMAT, ...) wlog( FORMAT, __VA_ARGS__ )
#else
  #define WAX_EXCEPTION_ILOG( FORMAT, ...) /* nothing */
  #define WAX_EXCEPTION_WLOG( FORMAT, ...) /* nothing */
#endif /// WAX_EXCEPTION_LOGGING

namespace cpp
{
/** Returns the category ("protocol" or "chain") of the assertion identified by its `assert_hash`,
    or an empty string when wax does not recognize the assertion.
*/
std::string get_assertion_category( uint64_t assertion_code );

uint64_t throw_recognized_wax_assertion( fc::assert_exception& e );

/** Classifies the current exception and re-throws it as a type safely handled by Python/WASM runtimes; in the wasm
    build passes it to JS by `throw_current_exception_to_js`.
    Defined in utils.cpp to avoid duplicating exception handling code across template instantiations.
*/
[[noreturn]] void safe_exception_handler();

#ifdef __EMSCRIPTEN__
/** Throws a JS Error with the message of the current C++ exception and its type name in `cppExceptionName`, in place
    of letting the C++ exception reach JS (which needs emscripten's exception helpers to read it and never frees it).
    The C++ exception is freed while the JS Error leaves the catch block.
*/
[[noreturn]] void throw_current_exception_to_js();
#endif

/** Allows to wrap given function call into exception handler which at most throw std::exception (safely handled by Python/WASM runtimes)
*/
template <typename ProcessorFn, typename... Args>
static decltype(auto) safe_exception_wrapper(ProcessorFn fn, Args&&... args)
{
  try
  {
    return fn(std::forward<Args>(args)...);
  }
  catch (...)
  {
    safe_exception_handler();
  }
}

} /// namespace cpp

