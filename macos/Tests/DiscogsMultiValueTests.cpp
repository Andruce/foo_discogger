#include "DiscogsMultiValue.h"

#include <cassert>
#include <initializer_list>
#include <iostream>
#include <string>
#include <vector>

using discogger::format::apply_multi_value_function;
using discogger::format::kArrayEnd;
using discogger::format::kArraySeparator;
using discogger::format::kArrayStart;

static std::string array(std::initializer_list<std::string> values) {
    std::string result(1, kArrayStart);
    bool first = true;
    for (const auto& value : values) {
        if (!first) result.push_back(kArraySeparator);
        result += value;
        first = false;
    }
    result.push_back(kArrayEnd);
    return result;
}

static std::string run(const std::string& function, const std::vector<std::string>& params) {
    std::string result, error;
    if (!apply_multi_value_function(function, params, result, error)) {
        std::cerr << "Multi-value function failed: $" << function
                  << " (" << params.size() << " parameter(s)): " << error << "\\n";
        for (std::size_t i = 0; i < params.size(); ++i) {
            std::cerr << "  parameter[" << i << "] size=" << params[i].size() << "\\n";
        }
        assert(false && "Multi-value function failed; see diagnostic above.");
    }
    assert(error.empty());
    return result;
}

int main() {
    const std::string artists = array({" Alice ", "Bob  ", " Carol"});
    assert(run("multi_trim", {artists}) == array({"Alice", "Bob", "Carol"}));

    assert(run("zip", {array({"A", "", "C"}), array({"1", "2", "3"})}) ==
           array({"A1", "", "C3"}));
    assert(run("zip2", {array({"A", "", "C"}), array({"1", "2", "3"})}) ==
           array({"A1", "2", "C3"}));

    assert(run("join", {array({"A", "B"})}) == "A, B");
    const std::string grouped = array({array({"A", "B"}), array({"C", "D"})});
    assert(run("join", {grouped, ", "}) == array({"A, B", "C, D"}));
    assert(run("joinnames", {array({"Alice", "Bob"}), array({"and"})}) == "Alice and Bob");
    assert(run("joinnames", {grouped, array({"&"})}) == array({"A & B", "C & D"}));
    assert(run("multi_wrap", {array({"A", "B"}), "["}) == array({"[A[", "[B["}));

    assert(run("join", {array({"A", "B"})}) == "A, B");
    assert(run("join", {array({"A", "B"}), ";"}) == "A;B");
    assert(run("joinnames", {array({"Alice", "Bob", "Carol"}), array({",", "&"})}) ==
           "Alice,Bob & Carol");
    const std::string nestedJoinInput = array({array({"A", "B"}), array({"C", "D"})});
    assert(run("join", {nestedJoinInput, array({";", ":"})}) ==
           array({"A;B", "C:D"}));

    assert(run("unique", {array({"A", "B", "A", "C", "B"})}) == array({"A", "B", "C"}));
    assert(run("unique", {array({array({"A"}), array({"A"}), array({"B"})})}) ==
           array({array({"A"}), array({"B"})}));
    assert(run("first", {array({"first", "second"})}) == "first");
    assert(run("last", {array({"first", "second"})}) == "second");
    assert(run("element", {array({"zero", "one", "two"}), "1"}) == "one");
    assert(run("element", {array({"zero", "one"}), "9"}) == "");
    assert(run("length", {array({"zero", "one", "two"})}) == "3");
    assert(run("length", {"scalar"}) == "0");

    assert(run("multi_if", {array({"1", "", "0"}), "yes", "no"}) ==
           array({"yes", "no", "no"}));
    assert(run("multi_if2", {array({"keep", "", "0"}), "fallback"}) ==
           array({"keep", "fallback", "fallback"}));
    assert(run("multi_greater", {array({"2", "1", "0"}), "1"}) ==
           array({"1", "", ""}));
    assert(run("sextend", {array({"A", "B"}), array({"C"})}) ==
           array({"A", "B", "C"}));
    assert(run("sextend", {array({array({"A"}), array({"B"})}),
                            array({array({"C"})})}) ==
           array({array({"A"}), array({"B"}), array({"C"})}));

    assert(run("split", {"CD;LP;12-inch", ";"}) == array({"CD", "LP", "12-inch"}));
    assert(run("array", {"A", array({"B", "C"}), "D"}) ==
           array({"A", array({"B", "C"}), "D"}));
    assert(run("arrayn", {"track", "3"}) == array({"track", "track", "track"}));
    assert(run("arrayn", {array({"A", "B"})}) == array({array({"A", "B"})}));
    assert(run("flatten", {"single"}) == "single");

    assert(run("multi_replace", {artists, " ", "_"}) ==
           array({"_Alice_", "Bob__", "_Carol"}));
    assert(run("multi_replace_exp", {array({"Track 01", "Track 02"}), "[0-9]+", "x"}) ==
           array({"Track x", "Track x"}));
    assert(run("multi_search_exp", {array({"CD 1", "LP"}), "^[A-Z]+ [0-9]+$"}) ==
           array({"1", ""}));
    assert(run("multi_strcmp", {array({"yes", "no"}), "yes"}) == array({"1", ""}));
    assert(run("multi_istrcmp", {array({"JAZZ", "rock"}), "jazz"}) == array({"1", ""}));
    assert(run("multi_strstr", {array({"Jazz-Rock", "Ambient"}), "Rock"}) == array({"1", ""}));
    assert(run("multi_len", {array({"Jazz", "Ambient"})}) == array({"4", "7"}));
    assert(run("multi_pad", {array({"1", "22"}), "3"}) == array({"1  ", "22 "}));
    assert(run("multi_pad_right", {array({"1", "22"}), "3", "0"}) == array({"001", "022"}));

    assert(run("any", {array({"", "0", "1"})}) == "1");
    assert(run("all", {array({"1", "yes"})}) == "1");
    assert(run("count", {array({"", "0", "1", "yes"})}) == "2");
    assert(run("sum", {array({"1.25", "2.75", ""})}) == "4");

    assert(run("multi_add", {array({"1", "2"}), "3"}) == array({"4", "5"}));
    assert(run("multi_sub", {array({"5", "3"}), "2"}) == array({"3", "1"}));
    assert(run("multi_mul", {array({"2", "4"}), "3"}) == array({"6", "12"}));
    assert(run("multi_div", {array({"6", "8"}), "2"}) == array({"3", "4"}));
    assert(run("multi_divd", {array({"5", "0"}), "2"}) == array({"2.5", "0"}));
    assert(run("multi_mod", {array({"5", "8"}), "3"}) == array({"2", "2"}));
    assert(run("multi_min", {array({"5", "1"}), "3"}) == array({"3", "1"}));
    assert(run("multi_max", {array({"5", "1"}), "3"}) == array({"5", "3"}));
    assert(run("multi_min", {array({"05", "2.50"}), "4"}) == array({"4", "2.50"}));
    assert(run("multi_max", {array({"05", "2.50"}), "4"}) == array({"05", "4"}));
    assert(run("multi_round", {array({"1.234", "-1.234"}), "2"}) ==
           array({"1.23", "-1.24"}));

    assert(run("multi_longest", {array({"a", "long"}), "wide"}) ==
           array({"wide", "long"}));
    assert(run("multi_cut", {array({"abcd", "xy"}), "2"}) == array({"ab", "xy"}));
    assert(run("multi_left", {array({"abcd", "xy"}), "2"}) == array({"ab", "xy"}));
    assert(run("multi_right", {array({"abcd", "xy"}), "2"}) == array({"cd", "xy"}));
    assert(run("multi_greater", {array({"3", "1"}), "2"}) == array({"1", ""}));
    assert(run("multi_longer", {array({"a", "long"}), "wide"}) == array({"1", ""}));

    assert(run("multi_if", {array({"1", "", "0"}), "yes", "no"}) ==
           array({"yes", "no", "no"}));
    assert(run("multi_if2", {array({"", "keep"}), "fallback"}) ==
           array({"fallback", "keep"}));
    assert(run("multi_or", {array({"", "left"}), "right"}) ==
           array({"right", "left"}));
    assert(run("multi_and", {array({"1", "1"}), array({"yes", ""})}) ==
           array({"1", ""}));
    assert(run("multi_not", {array({"", "0", "yes"})}) ==
           array({"1", "1", ""}));

    assert(run("contains", {array({"A", "B"}), "B"}) == "1");
    assert(run("contains", {array({"A", "B"}), array({"B", "C"})}) ==
           array({"1", ""}));
    assert(run("filter", {array({"A", "B", "A", "C"}), array({"A", "C"})}) ==
           array({"B"}));
    assert(run("extend", {array({"A", "B"}), array({"C", "D"})}) ==
           array({"A", "B", "C", "D"}));
    assert(run("append", {array({"A", "B"}), "C"}) == array({"A", "B", "C"}));
    assert(run("append", {"A", "B", "C"}) == array({"A", "B", "C"}));

    const std::string nestedAppendInput = array({array({"A"}), array({"B"})});
    assert(run("extend", {nestedAppendInput, array({array({"C"}), array({"D"})})}) ==
           array({array({"A", "C"}), array({"B", "D"})}));
    assert(run("append", {nestedAppendInput, "X"}) ==
           array({array({"A", "X"}), array({"B", "X"})}));
    assert(run("append", {nestedAppendInput, array({"X", "Y"})}) ==
           array({array({"A", "X"}), array({"B", "Y"})}));
    assert(run("sappend", {nestedAppendInput, array({"C"})}) ==
           array({array({"A"}), array({"B"}), array({"C"})}));

    const std::string deeplyNested = array({array({"A", array({"B"})}), "C"});
    assert(run("flatten", {deeplyNested}) == array({"A", "B", "C"}));

    std::string error, result;
    assert(!apply_multi_value_function("zip", {array({"A"}), array({"B", "C"})}, result, error));
    assert(!error.empty());
    assert(!apply_multi_value_function("multi_replace", {"text", "x"}, result, error));
    assert(!error.empty());
    assert(!apply_multi_value_function("multi_div", {"5", "0"}, result, error));
    assert(!error.empty());
    assert(!apply_multi_value_function("sum", {array({"1", "not-a-number"})}, result, error));
    assert(!error.empty());
    assert(!apply_multi_value_function("multi_greater", {"2.5", "2"}, result, error));
    assert(!error.empty());

    std::cout << "Discogs multi-value function tests passed.\n";
    return 0;
}
