#pragma once

#include "DiscogsTrackMatcher.h"

#include <cstddef>
#include <map>
#include <string>
#include <vector>

namespace discogger::model {

using ExistingTagValues = std::map<std::string, std::vector<std::string>>;

enum class TagPreviewAction {
    add,
    update,
    keep_existing,
    unchanged
};

struct TagPreviewRow {
    std::size_t file_index = 0;
    std::string tag_name;
    std::vector<std::string> existing_values;
    std::vector<std::string> proposed_values;
    TagPreviewAction action = TagPreviewAction::unchanged;
};

// Builds a read-only preview for the common fields enabled by Discogger's
// built-in Windows default mapping. Most fields are add-only; rating/votes
// retain the original update-enabled behavior. Custom Title Formatting
// expressions and user-defined mapping preferences are not interpreted here.
bool build_default_tag_preview(
    const Release& release,
    const TrackNormalizationResult& normalized,
    const std::vector<TrackMapping>& mappings,
    const std::vector<ExistingTagValues>& existing_by_file,
    std::vector<TagPreviewRow>& output,
    std::string& error);

} // namespace discogger::model
