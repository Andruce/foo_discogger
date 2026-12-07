#pragma once

#include <string>
#include <string_view>
#include <vector>

namespace discogger::format {

// Discogger's original encoded-array delimiters. Keeping this wire format allows
// the native Title Formatting hook to exchange multi-values with the same syntax.
inline constexpr char kArrayStart = 1;
inline constexpr char kArraySeparator = 2;
inline constexpr char kArrayEnd = 3;

// Evaluates a Discogger-specific multi-value function. Parameters and result use
// the encoded-array representation used by the original Windows component.
// Returns false for unknown functions or invalid parameter shapes.
bool apply_multi_value_function(
    std::string_view function,
    const std::vector<std::string>& parameters,
    std::string& result,
    std::string& error);

} // namespace discogger::format
