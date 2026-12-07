#include "DiscogsCreditData.h"

#include <cassert>
#include <iostream>

using namespace discogger::model;

int main() {
    std::vector<ArtistCredit> credits;

    ArtistCredit leadingUnassigned;
    leadingUnassigned.name = "Unassigned";
    credits.push_back(leadingUnassigned);

    ArtistCredit writer;
    writer.id = "101";
    writer.name = "Alice";
    writer.role = "Written-By [lyrics], Arranged By";
    credits.push_back(writer);

    ArtistCredit coWriter;
    coWriter.id = "102";
    coWriter.name = "Bob";
    coWriter.role = writer.role;
    coWriter.join = " & ";
    credits.push_back(coWriter);

    ArtistCredit inheritedRole;
    inheritedRole.id = "103";
    inheritedRole.name = "Carol";
    credits.push_back(inheritedRole);

    ArtistCredit producer;
    producer.id = "104";
    producer.name = "Dana";
    producer.role = "Producer";
    credits.push_back(producer);

    const auto groups = group_credit_entries(credits);
    assert(groups.size() == 2);

    assert(groups[0].raw_roles == "Written-By [lyrics], Arranged By");
    assert((groups[0].roles == std::vector<std::string>{
        "Written-By [lyrics]", "Arranged By"}));
    assert((groups[0].short_roles == std::vector<std::string>{
        "Written-By", "Arranged By"}));
    assert((groups[0].artist_ids == std::vector<std::string>{"101", "102", "103"}));
    assert((groups[0].artist_names == std::vector<std::string>{"Alice", "Bob", "Carol"}));
    assert((groups[0].artist_joins == std::vector<std::string>{"", " & ", ""}));

    assert(groups[1].raw_roles == "Producer");
    assert((groups[1].roles == std::vector<std::string>{"Producer"}));
    assert((groups[1].short_roles == std::vector<std::string>{"Producer"}));
    assert((groups[1].artist_names == std::vector<std::string>{"Dana"}));

    std::cout << "Discogs credit grouping tests passed.\n";
    return 0;
}
