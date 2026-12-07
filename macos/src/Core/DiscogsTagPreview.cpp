#include "DiscogsTagPreview.h"

#include <algorithm>
#include <cctype>
#include <iomanip>
#include <set>
#include <sstream>
#include <utility>

namespace discogger::model {
namespace {

std::vector<TagMappingDefinition> make_default_fields() {
    return {
        {"ARTIST", "ARTIST", "$joinnames(%<ARTISTS_NAME>%,%<ARTISTS_JOIN>%)", true, false, true},
        {"TITLE", "TITLE", "%TRACK_TITLE%", true, false, true},
        {"ALBUM", "ALBUM", "%RELEASE_TITLE%", true, false, true},
        {"DATE", "DATE", "%RELEASE_YEAR%", true, false, true},
        {"GENRE", "GENRE", "%<RELEASE_GENRES>%", true, false, true},
        {"ALBUM ARTIST", "ALBUM ARTIST", "$joinnames(%<RELEASE_ARTISTS_NAME>%,%<RELEASE_ARTISTS_JOIN>%)", true, false, true},
        {"TRACKNUMBER", "TRACKNUMBER", "$num(%TRACK_DISC_TRACK_NUMBER%,2)", true, false, true},
        {"TOTALTRACKS", "TOTALTRACKS", "%RELEASE_TOTAL_TRACKS%", true, false, true},
        {"DISCNUMBER", "DISCNUMBER", "%DISC_NUMBER%", true, false, true},
        {"TOTALDISCS", "TOTALDISCS", "%RELEASE_TOTAL_DISCS%", true, false, true},
        {"STYLE", "STYLE", "%<RELEASE_STYLES>%", true, false, true},
        {"DISCOGS_LABEL", "DISCOGS_LABEL", "$unique(%<RELEASE_LABELS_NAME>%)", true, false, true},
        {"DISCOGS_CATALOG", "DISCOGS_CATALOG", "%<RELEASE_LABELS_CATALOG_NUMBER>%", true, false, true},
        {"DISCOGS_COUNTRY", "DISCOGS_COUNTRY", "%RELEASE_COUNTRY%", true, false, true},
        {"DISCOGS_RELEASE_ID", "DISCOGS_RELEASE_ID", "%RELEASE_ID%", true, false, true},
        {"DISCOGS_MASTER_RELEASE_ID", "DISCOGS_MASTER_RELEASE_ID", "%MASTER_RELEASE_ID%", true, false, true},
        {"DISCOGS_ARTIST_ID", "DISCOGS_ARTIST_ID", "%<ARTISTS_ID>%", true, false, true},
        {"DISCOGS_LABEL_ID", "DISCOGS_LABEL_ID", "$unique(%<RELEASE_LABELS_ID>%)", true, false, true},
        {"DISCOGS_RELEASED", "DISCOGS_RELEASED", "%RELEASE_DATE_RAW%", true, false, true},
        {"DISCOGS_RELEASE_YEAR", "DISCOGS_RELEASE_YEAR", "%RELEASE_YEAR%", true, false, true},
        {"DISCOGS_RELEASE_MONTH", "DISCOGS_RELEASE_MONTH", "%RELEASE_MONTH%", true, false, true},
        {"DISCOGS_RATING", "DISCOGS_RATING", "%RELEASE_DISCOGS_AVG_RATING%", true, true, true},
        {"DISCOGS_VOTES", "DISCOGS_VOTES", "%RELEASE_DISCOGS_RATING_VOTES%", true, true, true}
    };
}

void append_unique(std::vector<std::string>& output, const std::string& value) {
    if (!value.empty() && std::find(output.begin(), output.end(), value) == output.end()) {
        output.emplace_back(value);
    }
}

std::vector<std::string> artist_names(const std::vector<ArtistCredit>& artists) {
    std::string joined;
    const ArtistCredit *previous = nullptr;
    for (const auto& artist : artists) {
        if (artist.name.empty()) continue;
        if (!joined.empty() && previous != nullptr) {
            joined += previous->join.empty() ? ", " : previous->join;
        }
        joined += artist.name;
        previous = &artist;
    }
    return joined.empty() ? std::vector<std::string>{}
                          : std::vector<std::string>{std::move(joined)};
}

std::vector<std::string> artist_ids(const std::vector<ArtistCredit>& artists) {
    std::vector<std::string> values;
    for (const auto& artist : artists) append_unique(values, artist.id);
    return values;
}

std::vector<std::string> label_names(const Release& release) {
    std::vector<std::string> values;
    for (const auto& label : release.labels) append_unique(values, label.name);
    return values;
}

std::vector<std::string> label_catalog_numbers(const Release& release) {
    std::vector<std::string> values;
    for (const auto& label : release.labels) append_unique(values, label.catalog_number);
    return values;
}

std::vector<std::string> label_ids(const Release& release) {
    std::vector<std::string> values;
    for (const auto& label : release.labels) append_unique(values, label.id);
    return values;
}

std::string number_string(std::size_t value) {
    return std::to_string(value);
}

std::string padded_number(std::size_t value) {
    std::ostringstream output;
    output << std::setw(2) << std::setfill('0') << value;
    return output.str();
}

std::vector<std::string> proposed_values(
    const TagMappingDefinition& spec,
    const Release& release,
    const Disc& disc,
    const NormalizedTrack& track,
    const TrackNormalizationResult& normalized) {
    const std::string field = spec.source_field;

    if (field == "ARTIST") return artist_names(track.artists);
    if (field == "TITLE") return track.title.empty()
        ? std::vector<std::string>{} : std::vector<std::string>{track.title};
    if (field == "ALBUM") return release.title.empty()
        ? std::vector<std::string>{} : std::vector<std::string>{release.title};
    if (field == "DATE" || field == "DISCOGS_RELEASE_YEAR")
        return release.year.empty() ? std::vector<std::string>{}
                                    : std::vector<std::string>{release.year};
    if (field == "GENRE") return release.genres;
    if (field == "ALBUM ARTIST") return artist_names(release.artists);
    if (field == "TRACKNUMBER") return {padded_number(track.disc_track_number)};
    if (field == "TOTALTRACKS") return {number_string(normalized.normalized_track_count)};
    if (field == "DISCNUMBER") return {number_string(disc.disc_number)};
    if (field == "TOTALDISCS") return {number_string(normalized.discs.size())};
    if (field == "STYLE") return release.styles;
    if (field == "DISCOGS_LABEL") return label_names(release);
    if (field == "DISCOGS_CATALOG") return label_catalog_numbers(release);
    if (field == "DISCOGS_COUNTRY") return release.country.empty()
        ? std::vector<std::string>{} : std::vector<std::string>{release.country};
    if (field == "DISCOGS_RELEASE_ID") return release.id.empty()
        ? std::vector<std::string>{} : std::vector<std::string>{release.id};
    if (field == "DISCOGS_MASTER_RELEASE_ID") return release.master_id.empty()
        ? std::vector<std::string>{} : std::vector<std::string>{release.master_id};
    if (field == "DISCOGS_ARTIST_ID") return artist_ids(track.artists);
    if (field == "DISCOGS_LABEL_ID") return label_ids(release);
    if (field == "DISCOGS_RELEASED") return release.released.empty()
        ? std::vector<std::string>{} : std::vector<std::string>{release.released};
    if (field == "DISCOGS_RELEASE_MONTH") return release.release_month.empty()
        ? std::vector<std::string>{} : std::vector<std::string>{release.release_month};
    if (field == "DISCOGS_RATING") return release.average_rating.empty()
        ? std::vector<std::string>{} : std::vector<std::string>{release.average_rating};
    if (field == "DISCOGS_VOTES") return release.rating_votes.empty()
        ? std::vector<std::string>{} : std::vector<std::string>{release.rating_votes};

    return {};
}

const std::vector<std::string>& existing_values_for(
    const ExistingTagValues& existing,
    const std::string& tagName) {
    static const std::vector<std::string> empty;
    const auto found = existing.find(tagName);
    if (found != existing.end()) return found->second;

    std::string normalizedName = tagName;
    std::transform(normalizedName.begin(), normalizedName.end(), normalizedName.begin(),
        [](unsigned char ch) { return static_cast<char>(std::toupper(ch)); });
    for (const auto& entry : existing) {
        std::string candidate = entry.first;
        std::transform(candidate.begin(), candidate.end(), candidate.begin(),
            [](unsigned char ch) { return static_cast<char>(std::toupper(ch)); });
        if (candidate == normalizedName) return entry.second;
    }
    return empty;
}

bool values_equal(const std::vector<std::string>& left,
                  const std::vector<std::string>& right) {
    return left == right;
}

std::string normalized_tag_key(std::string value) {
    std::transform(value.begin(), value.end(), value.begin(),
        [](unsigned char ch) { return static_cast<char>(std::tolower(ch)); });
    return value;
}

bool contains_only_nonblank_values(const std::vector<std::string>& values) {
    if (values.empty()) return false;
    for (const auto& value : values) {
        const bool nonblank = std::any_of(value.begin(), value.end(),
            [](unsigned char ch) { return std::isspace(ch) == 0; });
        if (!nonblank) return false;
    }
    return true;
}

bool is_discogs_id_tag(std::string tagName) {
    std::transform(tagName.begin(), tagName.end(), tagName.begin(),
        [](unsigned char ch) { return static_cast<char>(std::toupper(ch)); });
    return tagName == "DISCOGS_RELEASE_ID" ||
           tagName == "DISCOGS_MASTER_RELEASE_ID" ||
           tagName == "DISCOGS_ARTIST_ID" ||
           tagName == "DISCOGS_LABEL_ID";
}

bool contains_only_decimal_ids(const std::vector<std::string>& values) {
    if (values.empty()) return false;
    return std::all_of(values.begin(), values.end(), [](const std::string& value) {
        return !value.empty() &&
            std::all_of(value.begin(), value.end(),
                [](unsigned char ch) { return ch >= '0' && ch <= '9'; });
    });
}

} // namespace

std::vector<TagMappingDefinition> default_tag_mappings() {
    return make_default_fields();
}

bool build_tag_preview(
    const Release& release,
    const TrackNormalizationResult& normalized,
    const std::vector<TrackMapping>& mappings,
    const std::vector<ExistingTagValues>& existing_by_file,
    const std::vector<TagMappingDefinition>& tag_mappings,
    std::vector<TagPreviewRow>& output,
    std::string& error,
    const TagExpressionEvaluator& expression_evaluator) {
    output.clear();

    if (mappings.empty() || existing_by_file.empty() || mappings.size() != existing_by_file.size()) {
        error = "The tag preview requires one confirmed mapping and one metadata snapshot per selected file.";
        return false;
    }

    std::vector<bool> mappedFiles(existing_by_file.size(), false);
    std::set<std::pair<std::size_t, std::size_t>> mappedTracks;
    std::vector<const TrackMapping *> orderedMappings(existing_by_file.size(), nullptr);

    for (const auto& mapping : mappings) {
        if (!mapping.enabled || mapping.file_index >= existing_by_file.size() ||
            mapping.disc_index >= normalized.discs.size() ||
            mapping.track_index >= normalized.discs[mapping.disc_index].tracks.size()) {
            error = "The confirmed mapping contains an unassigned or invalid file/track reference.";
            return false;
        }

        if (mappedFiles[mapping.file_index]) {
            error = "The confirmed mapping assigns more than one Discogs track to the same selected file.";
            return false;
        }
        if (!mappedTracks.emplace(mapping.disc_index, mapping.track_index).second) {
            error = "The confirmed mapping assigns the same Discogs track to more than one selected file.";
            return false;
        }

        mappedFiles[mapping.file_index] = true;
        orderedMappings[mapping.file_index] = &mapping;
    }

    if (std::find(mappedFiles.begin(), mappedFiles.end(), false) != mappedFiles.end()) {
        error = "Every selected file must have a unique Discogs track assignment before tag preview.";
        return false;
    }

    std::vector<TagPreviewRow> rows;
    std::vector<TagExpressionState> expressionStates(existing_by_file.size());
    for (std::size_t fileIndex = 0; fileIndex < orderedMappings.size(); ++fileIndex) {
        const auto& mapping = *orderedMappings[fileIndex];
        const auto& disc = normalized.discs[mapping.disc_index];
        const auto& track = disc.tracks[mapping.track_index];
        const auto& existing = existing_by_file[fileIndex];

        for (const auto& spec : tag_mappings) {
            if (spec.tag_name.empty() || (!spec.enable_write && !spec.enable_update)) continue;

            auto proposed = proposed_values(spec, release, disc, track, normalized);
            const auto& oldValues = existing_values_for(existing, spec.tag_name);

            // A custom expression is evaluated only when no portable source field
            // has been selected. The host integration supplies foobar2000's real
            // Title Formatting compiler; portable tests can omit that callback.
            const bool hasCustomExpression = spec.source_field.empty() &&
                                             !spec.format_expression.empty();
            const bool expressionPending = hasCustomExpression && !expression_evaluator;
            if (hasCustomExpression && expression_evaluator) {
                std::string expressionError;
                if (!expression_evaluator(spec.format_expression, fileIndex,
                                          expressionStates[fileIndex], proposed, expressionError)) {
                    error = "Could not evaluate mapping '" + spec.tag_name + "'";
                    if (!expressionError.empty()) error += ": " + expressionError;
                    output.clear();
                    return false;
                }
            }
            if (proposed.empty() && oldValues.empty() && !expressionPending) continue;

            TagPreviewRow row;
            row.file_index = fileIndex;
            row.tag_name = spec.tag_name;
            row.existing_values = oldValues;
            row.proposed_values = std::move(proposed);

            if (row.proposed_values.empty()) {
                // The legacy writer does not clear existing fields just because a
                // formatting expression returned an empty value.
                row.action = TagPreviewAction::keep_existing;
            } else if (row.existing_values.empty()) {
                row.action = spec.enable_write
                    ? TagPreviewAction::add
                    : TagPreviewAction::keep_existing;
            } else if (values_equal(row.existing_values, row.proposed_values)) {
                row.action = TagPreviewAction::unchanged;
            } else if (spec.enable_update) {
                row.action = TagPreviewAction::update;
            } else {
                row.action = TagPreviewAction::keep_existing;
            }

            rows.emplace_back(std::move(row));
        }
    }

    output = std::move(rows);
    error.clear();
    return true;
}

bool build_default_tag_preview(
    const Release& release,
    const TrackNormalizationResult& normalized,
    const std::vector<TrackMapping>& mappings,
    const std::vector<ExistingTagValues>& existing_by_file,
    std::vector<TagPreviewRow>& output,
    std::string& error) {
    return build_tag_preview(release, normalized, mappings, existing_by_file,
                             default_tag_mappings(), output, error);
}

bool build_tag_write_plan(
    const std::vector<TagPreviewRow>& preview_rows,
    std::size_t selected_file_count,
    TagWritePlan& output,
    std::string& error) {
    output.clear();
    std::set<std::pair<std::size_t, std::string>> seenTargets;
    TagWritePlan plan;
    plan.reserve(preview_rows.size());

    for (const auto& row : preview_rows) {
        if (row.file_index >= selected_file_count) {
            error = "A tag preview row refers to a file outside the current selection.";
            return false;
        }
        if (row.tag_name.empty()) {
            error = "A tag preview row has an empty destination field name.";
            return false;
        }

        if (row.action == TagPreviewAction::keep_existing ||
            row.action == TagPreviewAction::unchanged) {
            continue;
        }

        if (!contains_only_nonblank_values(row.proposed_values)) {
            error = "A proposed tag value is empty; empty proposals are never written.";
            return false;
        }
        if (is_discogs_id_tag(row.tag_name) &&
            !contains_only_decimal_ids(row.proposed_values)) {
            error = "Discogs ID fields must contain decimal digits only.";
            return false;
        }

        TagWriteMutation mutation;
        mutation.file_index = row.file_index;
        mutation.tag_name = row.tag_name;
        mutation.expected_existing_values = row.existing_values;
        mutation.proposed_values = row.proposed_values;

        if (row.action == TagPreviewAction::add) {
            if (!row.existing_values.empty()) {
                error = "An Add operation has existing values; rebuild the preview before writing.";
                return false;
            }
            mutation.action = TagWriteAction::add;
        } else if (row.action == TagPreviewAction::update) {
            if (row.existing_values.empty()) {
                error = "An Update operation has no existing values; rebuild the preview before writing.";
                return false;
            }
            if (values_equal(row.existing_values, row.proposed_values)) {
                error = "An Update operation contains identical old and proposed values.";
                return false;
            }
            mutation.action = TagWriteAction::replace;
        } else {
            error = "The tag preview contains an unsupported write action.";
            return false;
        }

        const auto key = std::make_pair(row.file_index, normalized_tag_key(row.tag_name));
        if (!seenTargets.insert(key).second) {
            error = "The preview contains multiple write operations for the same tag on one file.";
            return false;
        }
        plan.emplace_back(std::move(mutation));
    }

    output = std::move(plan);
    error.clear();
    return true;
}

bool validate_tag_write_precondition(
    const TagWriteMutation& mutation,
    const ExistingTagValues& current_metadata,
    std::string& error) {
    if (mutation.tag_name.empty() ||
        !contains_only_nonblank_values(mutation.proposed_values)) {
        error = "The tag write operation is incomplete or contains an empty proposal.";
        return false;
    }
    if (is_discogs_id_tag(mutation.tag_name) &&
        !contains_only_decimal_ids(mutation.proposed_values)) {
        error = "Discogs ID fields must contain decimal digits only.";
        return false;
    }

    const auto& currentValues = existing_values_for(current_metadata, mutation.tag_name);
    if (mutation.action == TagWriteAction::add) {
        if (!mutation.expected_existing_values.empty()) {
            error = "The Add operation contains an unexpected old-value snapshot.";
            return false;
        }
        if (!currentValues.empty()) {
            error = "The destination tag has appeared since preview; refusing to overwrite it.";
            return false;
        }
    } else if (mutation.action == TagWriteAction::replace) {
        if (mutation.expected_existing_values.empty() ||
            currentValues != mutation.expected_existing_values) {
            error = "The existing tag values changed since preview; refusing to overwrite them.";
            return false;
        }
        if (values_equal(mutation.expected_existing_values, mutation.proposed_values)) {
            error = "The proposed replacement is identical to the existing tag values.";
            return false;
        }
    } else {
        error = "The tag write operation has an unsupported action.";
        return false;
    }

    error.clear();
    return true;
}

} // namespace discogger::model
