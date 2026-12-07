#include "DiscogsCreditData.h"

#include <algorithm>
#include <cctype>
#include <utility>

namespace discogger::model {
namespace {

std::string trim(std::string value) {
    auto whitespace = [](unsigned char ch) { return std::isspace(ch) != 0; };
    const auto first = std::find_if_not(value.begin(), value.end(), whitespace);
    const auto last = std::find_if_not(value.rbegin(), value.rend(), whitespace).base();
    if (first >= last) return {};
    return std::string(first, last);
}

std::vector<std::string> split_roles(std::string_view rawRoles) {
    std::vector<std::string> roles;
    std::string current;
    unsigned bracketDepth = 0;
    for (char ch : rawRoles) {
        if (ch == '[') ++bracketDepth;
        if (ch == ']' && bracketDepth != 0) --bracketDepth;
        if (ch == ',' && bracketDepth == 0) {
            std::string role = trim(std::move(current));
            if (!role.empty()) roles.emplace_back(std::move(role));
            current.clear();
        } else {
            current.push_back(ch);
        }
    }
    std::string role = trim(std::move(current));
    if (!role.empty()) roles.emplace_back(std::move(role));
    return roles;
}

std::string short_role(const std::string& fullRole) {
    const std::size_t qualifier = fullRole.find('[');
    return trim(fullRole.substr(0, qualifier));
}

} // namespace

std::vector<CreditGroup> group_credit_entries(
    const std::vector<ArtistCredit>& extraArtists) {
    std::vector<CreditGroup> groups;
    for (const ArtistCredit& artist : extraArtists) {
        if (artist.role.empty()) {
            if (groups.empty()) continue;
        } else if (groups.empty() || groups.back().raw_roles != artist.role) {
            CreditGroup group;
            group.raw_roles = artist.role;
            group.roles = split_roles(artist.role);
            group.short_roles.reserve(group.roles.size());
            for (const auto& role : group.roles) {
                group.short_roles.push_back(short_role(role));
            }
            groups.emplace_back(std::move(group));
        }

        CreditGroup& group = groups.back();
        group.artist_ids.push_back(artist.id);
        group.artist_names.push_back(artist.name);
        group.artist_joins.push_back(artist.join);
    }
    return groups;
}

} // namespace discogger::model
