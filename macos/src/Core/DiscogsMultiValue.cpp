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

bool parse_integer(std::string_view text, long long& value) {
    try {
        if (text.empty()) {
            value = 0;
            return true;
        }
        std::size_t used = 0;
        const long long parsed = std::stoll(std::string(text), &used);
        if (used != text.size()) return false;
        value = parsed;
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
    // Mirrors the original Windows PRINTDOUBLE helper's default stream precision.
    std::ostringstream stream;
    stream << value;
    return stream.str();
}

std::size_t value_depth(const Value& value) {
    if (!value.array) return 0;
    std::size_t childDepth = 0;
    for (const auto& item : value.items) {
        childDepth = std::max(childDepth, value_depth(item));
    }
    return childDepth + 1;
}

bool is_flat_array(const Value& value) {
    return value.array && std::none_of(value.items.begin(), value.items.end(),
        [](const Value& item) { return item.array; });
}

Value flatten_value(const Value& input) {
    if (!input.array) return input;
    Value result;
    result.array = true;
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

std::string join_values(const std::vector<std::string>& values,
                        const std::vector<std::string>& delimiters,
                        std::string_view fallback, bool names) {
    std::string result;
    bool first = true;
    for (std::size_t i = 0; i < values.size(); ++i) {
        if (values[i].empty()) continue;
        if (!first) {
            std::string delimiter(fallback);
            if (!delimiters.empty()) {
                const std::size_t delimiterIndex = names ? i - 1 : (delimiters.size() % i);
                delimiter = delimiters[delimiterIndex % delimiters.size()];
            }
            if (names && delimiter != ",") result += " ";
            result += delimiter;
            if (names && delimiter != ",") result += " ";
        }
        result += values[i];
        first = false;
    }
    return result;
}

bool join_bottom_arrays(Value& value, const Value& delimiterValue,
                        bool names, std::string& error) {
    if (!value.array) return true;
    const bool hasNestedArray = std::any_of(value.items.begin(), value.items.end(),
        [](const Value& item) { return item.array; });
    if (hasNestedArray) {
        // One delimiter is broadcast to every nested group; multiple delimiters
        // are paired with groups by their outer index.
        if (delimiterValue.array && delimiterValue.items.size() != 1 &&
            delimiterValue.items.size() != value.items.size()) {
            error = "Join delimiter array width must be one or match the outer array width.";
            return false;
        }
        for (std::size_t i = 0; i < value.items.size(); ++i) {
            if (!value.items[i].array) continue;
            const Value& nestedDelimiter = delimiterValue.array
                ? delimiterValue.items[delimiterValue.items.size() == 1 ? 0 : i]
                : delimiterValue;
            if (!join_bottom_arrays(value.items[i], nestedDelimiter, names, error)) return false;
        }
        return true;
    }

    std::vector<std::string> values;
    values.reserve(value.items.size());
    for (const auto& item : value.items) values.push_back(item.scalar);

    std::vector<std::string> delimiters;
    if (delimiterValue.array) {
        for (const auto& item : delimiterValue.items) {
            if (item.array) {
                error = "Join delimiters must be a one-dimensional array.";
                return false;
            }
            delimiters.push_back(item.scalar);
        }
    } else if (!delimiterValue.scalar.empty()) {
        delimiters.push_back(delimiterValue.scalar);
    }

    value.array = false;
    value.items.clear();
    value.scalar = join_values(values, delimiters, ", ", names);
    return true;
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

bool extend_deepest_arrays(Value& target, const Value& source, std::string& error) {
    if (!target.array) return true;
    const bool hasNestedArrays = std::any_of(target.items.begin(), target.items.end(),
        [](const Value& item) { return item.array; });
    if (!hasNestedArrays) {
        if (!source.array || std::any_of(source.items.begin(), source.items.end(),
            [](const Value& item) { return item.array; })) {
            error = "$extend requires matching nested array shapes.";
            return false;
        }
        target.items.insert(target.items.end(), source.items.begin(), source.items.end());
        return true;
    }
    if (!source.array || source.items.size() != target.items.size()) {
        error = "$extend requires matching nested array shapes.";
        return false;
    }
    for (std::size_t i = 0; i < target.items.size(); ++i) {
        if (!target.items[i].array) continue;
        if (!extend_deepest_arrays(target.items[i], source.items[i], error)) return false;
    }
    return true;
}

bool append_deepest_items(Value& target, const Value& source, std::string& error) {
    if (!target.array) return true;
    const bool hasNestedArrays = std::any_of(target.items.begin(), target.items.end(),
        [](const Value& item) { return item.array; });
    if (!hasNestedArrays) {
        if (source.array) {
            error = "$append requires scalar values at the destination array depth.";
            return false;
        }
        target.items.push_back(source);
        return true;
    }
    if (source.array && source.items.size() != target.items.size()) {
        error = "$append source width does not match the nested target array.";
        return false;
    }
    for (std::size_t i = 0; i < target.items.size(); ++i) {
        if (!target.items[i].array) continue;
        const Value& nestedSource = source.array ? source.items[i] : source;
        if (!append_deepest_items(target.items[i], nestedSource, error)) return false;
    }
    return true;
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

        if (function == "join" || function == "joinnames") {
            const std::size_t expectedMinimum = function == "joinnames" ? 2 : 1;
            if (!check_count(function, params.size(), expectedMinimum, 2, error)) return false;
            Value value = params[0];
            const Value delimiter = params.size() == 2 ? params[1] : Value{false, ", ", {}};
            if (!join_bottom_arrays(value, delimiter, function == "joinnames", error)) return false;
            result = serialize(value);
            return true;
        }

        if (function == "unique" || function == "first" ||
            function == "last" || function == "element" || function == "length") {
            const std::size_t expected = function == "element" ? 2 : 1;
            if (!check_count(function, params.size(), expected, expected, error)) return false;
            Value value = params[0];
            if (function == "unique") {
                if (value.array) {
                    std::vector<Value> uniqueItems;
                    std::vector<std::string> seen;
                    for (const auto& item : value.items) {
                        const std::string encoded = serialize(item);
                        if (std::find(seen.begin(), seen.end(), encoded) == seen.end()) {
                            seen.push_back(encoded);
                            uniqueItems.push_back(item);
                        }
                    }
                    value.items = std::move(uniqueItems);
                }
            } else if (function == "first" || function == "last") {
                if (value.array && !value.items.empty()) {
                    value = function == "first" ? value.items.front() : value.items.back();
                } else if (value.array) {
                    value = Value{};
                }
            } else if (function == "element") {
                std::size_t index = 0;
                if (params[1].array || !parse_size(params[1].scalar, index)) {
                    error = "$element requires a non-negative integer index.";
                    return false;
                }
                if (value.array && index < value.items.size()) value = value.items[index];
                else value = Value{};
            } else {
                value = Value{false, std::to_string(value.array ? value.items.size() : 0), {}};
            }
            result = serialize(value);
            return true;
        }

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
                Value array;
                array.array = true;
                array.items.push_back(std::move(params[0]));
                result = serialize(array);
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

        if (function == "multi_if") {
            if (!check_count(function, params.size(), 3, 3, error)) return false;
            Value value = params[0];
            if (!map_triple(value, params[1], params[2],
                [](const std::string& condition, const std::string& yes, const std::string& no) {
                    return truthy(condition) ? yes : no;
                }, error)) return false;
            result = serialize(value);
            return true;
        }

        if (function == "multi_if2") {
            if (!check_count(function, params.size(), 2, 2, error)) return false;
            Value value = params[0];
            if (!map_pair(value, params[1],
                [](const std::string& condition, const std::string& no) {
                    return truthy(condition) ? condition : no;
                }, error)) return false;
            result = serialize(value);
            return true;
        }

        if (function == "multi_greater") {
            if (!check_count(function, params.size(), 2, 2, error)) return false;
            Value value = params[0];
            bool validNumbers = true;
            if (!map_pair(value, params[1],
                [&validNumbers](const std::string& left, const std::string& right) {
                    long long a = 0, b = 0;
                    if (!parse_integer(left, a) || !parse_integer(right, b)) {
                        validNumbers = false;
                        return std::string{};
                    }
                    return a > b ? std::string("1") : std::string{};
                }, error)) return false;
            if (!validNumbers) {
                error = "$multi_greater requires numeric values.";
                return false;
            }
            result = serialize(value);
            return true;
        }

        if (function == "sextend") {
            if (!check_count(function, params.size(), 2, std::numeric_limits<std::size_t>::max(), error)) return false;
            Value value = params[0];
            auto depthOf = [](const auto& self, const Value& node) -> std::size_t {
                if (!node.array) return 0;
                std::size_t depth = 0;
                for (const auto& item : node.items) depth = std::max(depth, self(self, item));
                return depth + 1;
            };
            for (std::size_t i = 1; i < params.size(); ++i) {
                if (depthOf(depthOf, value) != depthOf(depthOf, params[i])) {
                    error = "$sextend requires arrays at matching depth.";
                    return false;
                }
                if (value.array) {
                    value.items.insert(value.items.end(), params[i].items.begin(), params[i].items.end());
                }
            }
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

        if (function == "multi_add" || function == "multi_sub" ||
            function == "multi_mul" || function == "multi_div" ||
            function == "multi_divd" || function == "multi_mod" ||
            function == "multi_min" || function == "multi_max") {
            if (!check_count(function, params.size(), 2, std::numeric_limits<std::size_t>::max(), error)) return false;
            Value value = params[0];
            for (std::size_t i = 1; i < params.size(); ++i) {
                if (!map_pair(value, params[i], [function](const std::string& leftText,
                    const std::string& rightText) {
                    if (function == "multi_div") {
                        long long left = 0, right = 0;
                        if (!parse_integer(leftText, left) || !parse_integer(rightText, right)) {
                            throw std::invalid_argument("An integer multi-value operand is invalid.");
                        }
                        if (right == 0) throw std::invalid_argument("$multi_div cannot divide by zero.");
                        return std::to_string(left / right);
                    }
                    double left = 0, right = 0;
                    if (!parse_number(leftText, left) || !parse_number(rightText, right)) {
                        throw std::invalid_argument("A numeric multi-value operand is invalid.");
                    }
                    if (function == "multi_add") return number_string(left + right);
                    if (function == "multi_sub") return number_string(left - right);
                    if (function == "multi_mul") return number_string(left * right);
                    if (function == "multi_divd") {
                        if (left == 0) return std::string("0");
                        return number_string(right == 0 ? left : left / right);
                    }
                    if (function == "multi_mod") {
                        if (right == 0) throw std::invalid_argument("$multi_mod cannot divide by zero.");
                        return number_string(std::fmod(left, right));
                    }
                    if (function == "multi_min") return left <= right ? leftText : number_string(right);
                    return left >= right ? leftText : number_string(right);
                }, error)) return false;
            }
            result = serialize(value);
            return true;
        }

        if (function == "multi_longest") {
            if (!check_count(function, params.size(), 2, std::numeric_limits<std::size_t>::max(), error)) return false;
            Value value = params[0];
            for (std::size_t i = 1; i < params.size(); ++i) {
                if (!map_pair(value, params[i], [](const std::string& left, const std::string& right) {
                    return left.size() < right.size() ? right : left;
                }, error)) return false;
            }
            result = serialize(value);
            return true;
        }

        if (function == "multi_cut" || function == "multi_left" ||
            function == "multi_right" || function == "multi_longer") {
            if (!check_count(function, params.size(), 2, 2, error)) return false;
            Value value = params[0];
            if (!map_pair(value, params[1], [function](const std::string& text,
                const std::string& argument) {
                if (function == "multi_longer") {
                    // Preserve the Windows implementation's comparison direction:
                    // it yields true when the left value is shorter than the argument.
                    return text.size() < argument.size() ? std::string("1") : std::string{};
                }
                std::size_t requested = 0;
                if (!parse_size(argument, requested)) {
                    throw std::invalid_argument("$" + function + " requires a non-negative integer length.");
                }
                if (function == "multi_cut") {
                    return requested < text.size() ? text.substr(0, requested) : text;
                }
                if (function == "multi_left") {
                    return requested < text.size() ? text.substr(0, requested) : text;
                }
                return requested < text.size() ? text.substr(text.size() - requested) : text;
            }, error)) return false;
            result = serialize(value);
            return true;
        }

        if (function == "multi_round") {
            if (!check_count(function, params.size(), 2, 2, error)) return false;
            Value value = params[0];
            if (!map_pair(value, params[1], [](const std::string& text,
                const std::string& digitsText) {
                double number = 0;
                long long digits = 0;
                if (!parse_number(text, number) || !parse_integer(digitsText, digits)) {
                    throw std::invalid_argument("$multi_round requires a numeric value and integer precision.");
                }
                if (number == 0) return text;
                if (digits < -12 || digits > 12) {
                    throw std::invalid_argument("$multi_round precision must be between -12 and 12.");
                }
                const double factor = std::pow(10.0, static_cast<double>(digits));
                const double scaled = number * factor;
                const double rounded = std::floor(scaled + (number > 0 ? 0.5 : -0.5)) / factor;
                return number_string(rounded);
            }, error)) return false;
            result = serialize(value);
            return true;
        }

        if (function == "multi_or" || function == "multi_and") {
            if (!check_count(function, params.size(), 2, std::numeric_limits<std::size_t>::max(), error)) return false;
            Value value = params[0];
            for (std::size_t i = 1; i < params.size(); ++i) {
                if (!map_pair(value, params[i], [function](const std::string& left, const std::string& right) {
                    if (function == "multi_or") {
                        if (truthy(left)) return left;
                        return truthy(right) ? right : std::string{};
                    }
                    return truthy(left) && truthy(right) ? std::string("1") : std::string{};
                }, error)) return false;
            }
            result = serialize(value);
            return true;
        }

        if (function == "multi_not") {
            if (!check_count(function, params.size(), 1, 1, error)) return false;
            Value value = params[0];
            map_leaves(value, [](const std::string& text) {
                return truthy(text) ? std::string{} : std::string("1");
            });
            result = serialize(value);
            return true;
        }

        if (function == "contains") {
            if (!check_count(function, params.size(), 2, 2, error)) return false;
            if (!is_flat_array(params[0]) ||
                (params[1].array && !is_flat_array(params[1]))) {
                error = "$contains requires flat array values.";
                return false;
            }
            const Value& source = params[0];
            auto containsValue = [&source](const Value& query) {
                return std::any_of(source.items.begin(), source.items.end(),
                    [&query](const Value& item) { return item.scalar == query.scalar; });
            };
            if (params[1].array) {
                Value matches;
                matches.array = true;
                for (const auto& query : params[1].items) {
                    matches.items.push_back(Value{false, containsValue(query) ? "1" : "", {}});
                }
                result = serialize(matches);
            } else {
                result = containsValue(params[1]) ? "1" : "";
            }
            return true;
        }

        if (function == "filter") {
            if (!check_count(function, params.size(), 2, 2, error)) return false;
            if (!is_flat_array(params[0]) ||
                (params[1].array && !is_flat_array(params[1]))) {
                error = "$filter requires flat array values.";
                return false;
            }
            Value filtered;
            filtered.array = true;
            for (const auto& item : params[0].items) {
                const bool remove = params[1].array
                    ? std::any_of(params[1].items.begin(), params[1].items.end(),
                        [&item](const Value& needle) { return item.scalar == needle.scalar; })
                    : item.scalar == params[1].scalar;
                if (!remove) filtered.items.push_back(item);
            }
            result = serialize(filtered);
            return true;
        }

        if (function == "extend" || function == "sextend") {
            if (!check_count(function, params.size(), 2,
                             std::numeric_limits<std::size_t>::max(), error)) return false;
            Value value = params[0];
            if (!value.array) {
                error = "$" + function + " requires an array as its first parameter.";
                return false;
            }
            for (std::size_t i = 1; i < params.size(); ++i) {
                const Value& source = params[i];
                if (!source.array || value_depth(source) != value_depth(value)) {
                    error = "$" + function + " requires arrays of matching depth.";
                    return false;
                }
                if (function == "extend") {
                    if (!extend_deepest_arrays(value, source, error)) return false;
                } else {
                    value.items.insert(value.items.end(), source.items.begin(), source.items.end());
                }
            }
            result = serialize(value);
            return true;
        }

        if (function == "append" || function == "sappend") {
            if (!check_count(function, params.size(), 2,
                             std::numeric_limits<std::size_t>::max(), error)) return false;
            Value value = params[0];
            if (!value.array) {
                Value wrapped;
                wrapped.array = true;
                wrapped.items.push_back(std::move(value));
                value = std::move(wrapped);
            }
            const std::size_t depth = value_depth(value);
            for (std::size_t i = 1; i < params.size(); ++i) {
                const Value& source = params[i];
                if (function == "append") {
                    if (!append_deepest_items(value, source, error)) return false;
                } else {
                    if (value_depth(source) + 1 != depth) {
                        error = "$sappend requires an appended value one array level shallower than its target.";
                        return false;
                    }
                    value.items.push_back(source);
                }
            }
            result = serialize(value);
            return true;
        }

        if (function == "any" || function == "all" || function == "count" || function == "sum") {
            if (!check_count(function, params.size(), 1, 1, error)) return false;
            Value value = params[0];
            bool invalidNumericValue = false;
            reduce_bottom_arrays(value, [function, &invalidNumericValue](Value& array) {
                bool anyNonEmpty = false;
                std::size_t trueCount = 0;
                double total = 0;
                bool allTruthy = true;
                for (const auto& item : array.items) {
                    if (item.array) continue;
                    if (item.scalar.empty()) continue;
                    anyNonEmpty = true;
                    if (truthy(item.scalar)) ++trueCount;
                    allTruthy = allTruthy && truthy(item.scalar);
                    double numeric = 0;
                    if (!parse_number(item.scalar, numeric)) {
                        invalidNumericValue = true;
                        continue;
                    }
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
            if (function == "sum" && invalidNumericValue) {
                error = "$sum requires numeric array values.";
                return false;
            }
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
