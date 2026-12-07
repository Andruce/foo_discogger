#pragma once

#include "DiscogsReleaseModel.h"

#include <string>
#include <string_view>
#include <vector>

namespace discogger::model {

struct CreditGroup {
    std::string raw_roles;
    std::vector<std::string> roles;
    std::vector<std::string> short_roles;
    std::vector<std::string> artist_ids;
    std::vector<std::string> artist_names;
    std::vector<std::string> artist_joins;
};

// Reproduces Discogger's grouping of adjacent extra-artist entries by raw role.
// Artists without a role are attached to the preceding role group, as in the
// original Windows parser; leading role-less artists are ignored.
std::vector<CreditGroup> group_credit_entries(
    const std::vector<ArtistCredit>& extra_artists);

} // namespace discogger::model
