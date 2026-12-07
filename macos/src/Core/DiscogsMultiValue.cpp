#include "DiscogsMultiValue.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <iomanip>
#include <limits>
#include <regex>
#include <sstream>
#include <stdexcept>
#include <utility>

namespace discogger::format {
namespace {

struct Value {
    bool array = false;
    std::string scalar;
    std::vector<Value> items;
};

Value parse_value(std::string_view input, std::size_t& position) {
    Value result;
    if (position < input.size() && input[position] == kArrayStart) {
        result.array = true;
        ++position;
        if (position < input.size() && input[position] == kArrayEnd) {
            ++position;
            return result;
        }
        while (position < input.size()) {
            result.items.emplace_back(parse_value(input, position));
            if (position >= input.size()) {
                throw std::invalid_argument("Unterminated encoded array.");
            }
            if (input[position] == kArraySeparator) {
                ++position;
                continue;
            }
            if (input[position] == kArrayEnd) {
                ++position;
                return result;
            }
            throw std::invalid_argument("Malformed encoded array.");
        }
        throw std::invalid_argument("Unterminated encoded array.");
    }

    const std::size_t begin = position;
    while (position < input.size() &&
           input[position] != kArraySeparator &&
           input[position] != kArrayEnd) {
        ++position;
    }
    result.scalar.assign(input.substr(begin, position - begin));
    return result;
}

Value parse_root(std::string_view input) {
    if (input.empty()) return {};
    std::size_t position = 0;
    Value result = parse_value(input, position);
    if (position != input.size()) {
        throw std::invalid_argument("Trailing data after encoded value.");
    }
    return result;
}

std::string serialize(const Value& value) {
    if (!value.array) return value.scalar;
    std::string result;
    result.push_back(kArrayStart);
    for (std::size_t i = 0; i < value.items.size(); ++i) {
        if (i != 0) result.push_back(kArraySeparator);
        result += serialize(value.items[i]);
    }
    result.push_back(kArrayEnd);
    return result;
}

std::string lower_ascii(std::string_view value) {
    std::string result(value);
    std::transform(result.begin(), result.end(), result.begin(),
        [](unsigned char ch) { return static_cast<char>(std::tolower(ch)); });
    return result;
}

bool truthy(std::string_view value) {
    return !value.empty() && value != "0";
}

template <typename Unary>
void map_leaves(Value& value, Unary operation) {
    if (!value.array) {
        value.scalar = operation(value.scalar);
        return;
    }
    for (auto& item : value.items) map_leaves(item, operation);
}

template <typename Binary>
bool map_pair(Value& left, const Value& right, Binary operation, std::string& error) {
    if (left.array) {
        if (right.array && right.items.size() != left.items.size()) {
            error = "Array parameter width does not match the value being transformed.";
            return false;
        }
        for (std::size_t i = 0; i < left.items.size(); ++i) {
            const Value& rightItem = right.array ? right.items[i] : right;
            if (!map_pair(left.items[i], rightItem, operation, error)) return false;
        }
        return true;
    }
    if (right.array) {
        error = "An array parameter cannot be applied to a scalar value.";
        return false;
    }
    left.scalar = operation(left.scalar, right.scalar);
    return true;
}

template <typename Ternary>
bool map_triple(Value& first, const Value& second, const Value& third,
                Ternary operation, std::string& error) {
    if (first.array) {
        if ((second.array && second.items.size() != first.items.size()) ||
            (third.array && third.items.size() != first.items.size())) {
            error = "Array parameter width does not match the value being transformed.";
            return false;
        }
        for (std::size_t i = 0; i < first.items.size(); ++i) {
            const Value& b = second.array ? second.items[i] : second;
            const Value& c = third.array ? third.items[i] : third;
            if (!map_triple(first.items[i], b, c, operation, error)) return false;
        }
        return true;
    }
    if (second.array || third.array) {
        error = "An array parameter cannot be applied to a scalar value.";
        return false;
    }
    first.scalar = operation(first.scalar, second.scalar, third.scalar);
    return true;
}

bool parse_size(std::string_view text, std::size_t& value) {
    try {
        if (text.empty() || text.front() == '-') return false;
        std::size_t used = 0;
        const auto parsed = std::stoull(std::string(text), &used);
        if (used != text.size() || parsed > 1000000ULL) return false;
        value = static_cast<std::size_t>(parsed);
        return true;
    } catch (...) {
        return false;
    }
}

bool parse_number(std::string_view text, double& value) {
    try {
        if (text.empty()) {
            value = 0;
            return true;
        }
        std::size_t used = 0;
        value = std::stod(std::string(text), &used);
        return used != 0;
    } catch (...) {
        return false;
    }
}

std::string number_string(double value) {
    if (!std::isfinite(value)) return "0";
    std::ostringstream stream;
    stream << std::setprecision(15) << value;
    return stream.str();
}

Value flatten_value(const Value& input) {
    Value result;
    result.array = true;
    if (!input.array) {
        result.items.push_back(input);
        return result;
    }
    for (const auto& item : input.items) {
        if (item.array) {
            Value nested = flatten_value(item);
            result.items.insert(result.items.end(), nested.items.begin(), nested.items.end());
        } else {
            result.items.push_back(item);
        }
    }
    return result;
}

template <typename Reducer>
void reduce_bottom_arrays(Value& value, Reducer reducer) {
    if (!value.array) return;
    const bool containsNestedArray = std::any_of(value.items.begin(), value.items.end(),
        [](const Value& item) { return item.array; });
    if (containsNestedArray) {
        for (auto& item : value.items) reduce_bottom_arrays(item, reducer);
    } else {
        reducer(value);
    }
}

std::string trim_string(std::string value) {
    auto isSpace = [](unsigned char ch) { return std::isspace(ch) != 0; };
    auto first = std::find_if_not(value.begin(), value.end(), isSpace);
    auto last = std::find_if_not(value.rbegin(), value.rend(), isSpace).base();
    if (first >= last) return {};
    return std::string(first, last);
}

bool check_count(std::string_view function, std::size_t actual,
                 std::size_t minimum, std::size_t maximum,
                 std::string& error) {
    if (actual >= minimum && actual <= maximum) return true;
    error = "Wrong parameter count for $" + std::string(function) + ".";
    return false;
}

} // namespace

bool apply_multi_value_function(
    std::string_view functionName,
    const std::vector<std::string>& parameters,
    std::string& result,
    std::string& error) {
    result.clear();
    error.clear();
    const std::string function = lower_ascii(functionName);

    try {
        std::vector<Value> params;
        params.reserve(parameters.size());
        for (const auto& parameter : parameters) params.emplace_back(parse_root(parameter));

        if (function == "flatten") {
            if (!check_count(function, params.size(), 1, 1, error)) return false;
            result = serialize(flatten_value(params[0]));
            return true;
        }

        if (function == "array") {
            if (!check_count(function, params.size(), 1, std::numeric_limits<std::size_t>::max(), error)) return false;
            Value array;
            array.array = true;
            array.items = std::move(params);
            result = serialize(array);
            return true;
        }

        if (function == "arrayn") {
            if (!check_count(function, params.size(), 1, 2, error)) return false;
            if (params.size() == 1) {
                if (params[0].array) result = serialize(params[0]);
                else {
                    Value array;
                    array.array = true;
                    array.items.push_back(std::move(params[0]));
                    result = serialize(array);
                }
                return true;
            }
            std::size_t width = 0;
            if (params[1].array || !parse_size(params[1].scalar, width)) {
                error = "$arrayn requires a non-negative integer width.";
                return false;
            }
            Value array;
            array.array = true;
            array.items.assign(width, params[0]);
            result = serialize(array);
            return true;
        }

        if (function == "split") {
            if (!check_count(function, params.size(), 1, 2, error)) return false;
            if (params[0].array || (params.size() == 2 && params[1].array)) {
                error = "$split requires scalar text and delimiter parameters.";
                return false;
            }
            const std::string delimiter = params.size() == 2 ? params[1].scalar : ", ";
            Value array;
            array.array = true;
            if (delimiter.empty()) {
                array.items.push_back(params[0]);
            } else {
                const std::string& source = params[0].scalar;
                std::size_t start = 0;
                while (true) {
                    const std::size_t found = source.find(delimiter, start);
                    if (found == std::string::npos) {
                        array.items.push_back(Value{false, source.substr(start), {}});
                        break;
                    }
                    array.items.push_back(Value{false, source.substr(start, found - start), {}});
                    start = found + delimiter.size();
                }
            }
            result = serialize(array);
            return true;
        }

        if (function == "zip" || function == "zip2") {
            if (!check_count(function, params.size(), 1, std::numeric_limits<std::size_t>::max(), error)) return false;
            Value value = params[0];
            for (std::size_t i = 1; i < params.size(); ++i) {
                const bool includeEmpty = function == "zip2";
                if (!map_pair(value, params[i], [includeEmpty](const std::string& left, const std::string& right) {
                    if (!includeEmpty && (left.empty() || right.empty())) return left;
                    return left + right;
                }, error)) return false;
            }
            result = serialize(value);
            return true;
        }

        if (function == "multi_wrap") {
            if (!check_count(function, params.size(), 2, 2, error)) return false;
            Value value = params[0];
            if (!map_pair(value, params[1], [](const std::string& text, const std::string& wrapper) {
                return wrapper + text + wrapper;
            }, error)) return false;
            result = serialize(value);
            return true;
        }

        if (function == "multi_trim" || function == "multi_len") {
            if (!check_count(function, params.size(), 1, 1, error)) return false;
            Value value = params[0];
            if (function == "multi_trim") {
                map_leaves(value, trim_string);
            } else {
                map_leaves(value, [](const std::string& text) { return std::to_string(text.size()); });
            }
            result = serialize(value);
            return true;
        }

        if (function == "multi_replace" || function == "multi_replace_exp") {
            if (!check_count(function, params.size(), 3, 3, error)) return false;
            Value value = params[0];
            if (function == "multi_replace") {
                if (!map_triple(value, params[1], params[2],
                    [](const std::string& text, const std::string& needle, const std::string& replacement) {
                        if (needle.empty()) return text;
                        std::string output = text;
                        std::size_t position = 0;
                        while ((position = output.find(needle, position)) != std::string::npos) {
                            output.replace(position, needle.size(), replacement);
                            position += replacement.size();
                        }
                        return output;
                    }, error)) return false;
            } else {
                if (!map_triple(value, params[1], params[2],
                    [](const std::string& text, const std::string& pattern, const std::string& replacement) {
                        return std::regex_replace(text, std::regex(pattern), replacement);
                    }, error)) return false;
            }
            result = serialize(value);
            return true;
        }

        if (function == "multi_search_exp" || function == "multi_strcmp" ||
            function == "multi_istrcmp" || function == "multi_strstr") {
            if (!check_count(function, params.size(), 2, 2, error)) return false;
            Value value = params[0];
            if (!map_pair(value, params[1], [function](const std::string& text, const std::string& needle) {
                bool matched = false;
                if (function == "multi_search_exp") {
                    matched = std::regex_search(text, std::regex(needle));
                } else if (function == "multi_strcmp") {
                    matched = text == needle;
                } else if (function == "multi_istrcmp") {
                    matched = lower_ascii(text) == lower_ascii(needle);
                } else {
                    matched = text.find(needle) != std::string::npos;
                }
                return matched ? std::string("1") : std::string{};
            }, error)) return false;
            result = serialize(value);
            return true;
        }

        if (function == "multi_pad" || function == "multi_pad_right") {
            if (!check_count(function, params.size(), 2, 3, error)) return false;
            if (params[1].array || (params.size() == 3 && params[2].array)) {
                error = "Padding width and character parameters must be scalar or correspond to the input array.";
                return false;
            }
            Value value = params[0];
            const Value padCharacter = params.size() == 3 ? params[2] : Value{false, " ", {}};
            if (!map_triple(value, params[1], padCharacter,
                [right = function == "multi_pad_right"](const std::string& text,
                    const std::string& widthText, const std::string& padText) {
                    std::size_t width = 0;
                    if (!parse_size(widthText, width) || padText.empty()) return text;
                    if (text.size() >= width) return text;
                    const std::string padding(width - text.size(), padText.front());
                    return right ? padding + text : text + padding;
                }, error)) return false;
            result = serialize(value);
            return true;
        }

        if (function == "any" || function == "all" || function == "count" || function == "sum") {
            if (!check_count(function, params.size(), 1, 1, error)) return false;
            Value value = params[0];
            reduce_bottom_arrays(value, [function](Value& array) {
                bool anyNonEmpty = false;
                std::size_t trueCount = 0;
                double total = 0;
                bool allTruthy = true;
                for (const auto& item : array.items) {
                    if (item.array) continue;
                    if (!item.scalar.empty()) anyNonEmpty = true;
                    if (truthy(item.scalar)) ++trueCount;
                    allTruthy = allTruthy && truthy(item.scalar);
                    double numeric = 0;
                    if (!parse_number(item.scalar, numeric)) numeric = 0;
                    total += numeric;
                }
                if (function == "any") {
                    array = Value{false, trueCount ? "1" : "", {}};
                } else if (function == "all") {
                    array = Value{false, allTruthy ? "1" : "", {}};
                } else if (function == "count") {
                    if (anyNonEmpty) array = Value{false, trueCount ? std::to_string(trueCount) : "", {}};
                } else if (anyNonEmpty) {
                    array = Value{false, number_string(total), {}};
                }
            });
            result = serialize(value);
            return true;
        }

        return false;
    } catch (const std::regex_error& exception) {
        error = std::string("Invalid regular expression: ") + exception.what();
        return false;
    } catch (const std::exception& exception) {
        error = exception.what();
        return false;
    } catch (...) {
        error = "Multi-value function evaluation failed.";
        return false;
    }
}

} // namespace discogger::format
