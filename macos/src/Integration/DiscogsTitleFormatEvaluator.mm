#include "DiscogsTitleFormatEvaluator.h"
#include "../Core/DiscogsMultiValue.h"
#include "../Core/DiscogsCreditData.h"

#include <algorithm>
#include <cctype>
#include <optional>
#include <string_view>
#include <stdexcept>
#include <utility>

namespace {

using discogger::model::ArtistCredit;
using discogger::model::Company;
using discogger::model::Disc;
using discogger::model::Format;
using discogger::model::Label;
using discogger::model::NormalizedTrack;
using discogger::model::Release;
using discogger::model::Series;

using Values = std::vector<std::string>;

constexpr char kArrayStart = 1;
constexpr char kArraySeparator = 2;
constexpr char kArrayEnd = 3;

std::string upper_ascii(std::string_view value) {
    std::string result(value);
    std::transform(result.begin(), result.end(), result.begin(),
        [](unsigned char ch) { return static_cast<char>(std::toupper(ch)); });
    return result;
}

bool starts_with(std::string_view value, std::string_view prefix) {
    return value.size() >= prefix.size() &&
           value.compare(0, prefix.size(), prefix) == 0;
}

Values one_value(const std::string& value) {
    return value.empty() ? Values{} : Values{value};
}

Values artist_values(const std::vector<ArtistCredit>& artists, std::string_view property) {
    Values result;
    result.reserve(artists.size());
    for (const auto& artist : artists) {
        if (property == "ID") result.push_back(artist.id);
        else if (property == "NAME") result.push_back(artist.name);
        else if (property == "NAME_VARIATION") result.push_back(artist.name_variation);
        else if (property == "JOIN") result.push_back(artist.join);
        else if (property == "ROLE") result.push_back(artist.role);
        else if (property == "TRACKS") result.push_back(artist.tracks);
        else if (property == "RESOURCE_URL") result.push_back(artist.resource_url);
        else return {};
    }
    return result;
}

Values label_values(const Release& release, std::string_view property) {
    Values result;
    result.reserve(release.labels.size());
    for (const Label& label : release.labels) {
        if (property == "ID") result.push_back(label.id);
        else if (property == "NAME") result.push_back(label.name);
        else if (property == "CATALOG_NUMBER") result.push_back(label.catalog_number);
        else return {};
    }
    return result;
}

Values company_values(const Release& release, std::string_view property) {
    Values result;
    result.reserve(release.companies.size());
    for (const Company& company : release.companies) {
        if (property == "ID") result.push_back(company.id);
        else if (property == "NAME") result.push_back(company.name);
        else if (property == "CATALOG_NUMBER") result.push_back(company.catalog_number);
        else if (property == "ENTITY_TYPE_NAME") result.push_back(company.entity_type_name);
        else return {};
    }
    return result;
}

Values series_values(const Release& release, std::string_view property) {
    Values result;
    result.reserve(release.series.size());
    for (const Series& series : release.series) {
        if (property == "ID") result.push_back(series.id);
        else if (property == "NAME") result.push_back(series.name);
        else if (property == "NUMBER") result.push_back(series.catalog_number);
        else if (property == "API_URL") result.push_back(series.resource_url);
        else return {};
    }
    return result;
}

std::string encode_array(const Values& values);

Values format_values(const Release& release, std::string_view property) {
    Values result;
    result.reserve(release.formats.size());
    for (const Format& format : release.formats) {
        if (property == "NAME") result.push_back(format.name);
        else if (property == "QUANTITY") result.push_back(format.quantity);
        else if (property == "TEXT") result.push_back(format.text);
        else if (property == "DESCRIPTIONS") {
            result.push_back(encode_array(format.descriptions));
        } else return {};
    }
    return result;
}

Values credit_values(const std::vector<ArtistCredit>& entries,
                    std::string_view property) {
    const auto groups = discogger::model::group_credit_entries(entries);
    Values result;
    result.reserve(groups.size());
    for (const auto& group : groups) {
        if (property == "ROLES") result.push_back(encode_array(group.roles));
        else if (property == "SHORT_ROLES") result.push_back(encode_array(group.short_roles));
        else if (property == "ARTISTS_ID") result.push_back(encode_array(group.artist_ids));
        else if (property == "ARTISTS_NAME") result.push_back(encode_array(group.artist_names));
        else if (property == "ARTISTS_JOIN") result.push_back(encode_array(group.artist_joins));
        else return {};
    }
    return result;
}

std::optional<Values> resolve_field(
    std::string_view field,
    const Release& release,
    const discogger::model::TrackNormalizationResult& normalized,
    const Disc& disc,
    const NormalizedTrack& track) {

    if (starts_with(field, "RELEASE_")) {
        const auto name = field.substr(8);
        if (name == "ID") return one_value(release.id);
        if (name == "TITLE") return one_value(release.title);
        if (name == "COUNTRY") return one_value(release.country);
        if (name == "DATE") return one_value(release.release_date);
        if (name == "DATE_RAW") return one_value(release.released);
        if (name == "YEAR") return one_value(release.year);
        if (name == "MONTH") return one_value(release.release_month);
        if (name == "DAY") return one_value(release.release_day);
        if (name == "NOTES") return one_value(release.notes);
        if (name == "BARCODE") return one_value(release.barcode);
        if (name == "WEIGHT") return one_value(release.estimated_weight);
        if (name == "TOTAL_DISCS") return one_value(std::to_string(normalized.discs.size()));
        if (name == "TOTAL_TRACKS") return one_value(std::to_string(normalized.normalized_track_count));
        if (name == "DISCOGS_USERS_HAVE") return one_value(release.members_have);
        if (name == "DISCOGS_USERS_WANT") return one_value(release.members_want);
        if (name == "DISCOGS_AVG_RATING") return one_value(release.average_rating);
        if (name == "DISCOGS_MY_RATING") return Values{};
        if (name == "DISCOGS_RATING_VOTES") return one_value(release.rating_votes);
        if (name == "DISCOGS_STATUS") return one_value(release.discogs_status);
        if (name == "DISCOGS_DATA_QUALITY") return one_value(release.data_quality);
        if (name == "DISCOGS_SUBMITTED_BY") return one_value(release.submitted_by);
        if (name == "DISCOGS_DATE_ADDED") return one_value(release.date_added);
        if (name == "DISCOGS_DATE_CHANGED") return one_value(release.date_changed);
        if (name == "GENRES") return release.genres;
        if (name == "STYLES") return release.styles;
        if (name == "VIDEOS") return release.videos;
        if (starts_with(name, "ARTISTS_")) return artist_values(release.artists, name.substr(8));
        if (starts_with(name, "LABELS_")) return label_values(release, name.substr(7));
        if (starts_with(name, "COMPANIES_")) return company_values(release, name.substr(10));
        if (starts_with(name, "SERIES_")) return series_values(release, name.substr(7));
        if (starts_with(name, "FORMATS_")) return format_values(release, name.substr(8));
        if (starts_with(name, "CREDITS_")) return credit_values(release.extra_artists, name.substr(8));
        return std::nullopt;
    }

    if (starts_with(field, "MASTER_RELEASE_")) {
        const auto name = field.substr(15);
        if (name == "ID") return one_value(release.master_id);
        // The native model does not fetch the separate master-release record yet.
        return std::nullopt;
    }

    if (starts_with(field, "TRACK_")) {
        const auto name = field.substr(6);
        if (name == "NUMBER") return one_value(std::to_string(track.track_number));
        if (name == "DISC_TRACK_NUMBER") return one_value(std::to_string(track.disc_track_number));
        if (name == "DISCOGS_TRACK_NUMBER") return one_value(track.original_position);
        if (name == "TITLE") return one_value(track.title);
        if (name == "HEADING") return one_value(track.heading);
        if (name == "INDEXTRACK_TITLE") return one_value(track.index_title);
        if (name == "SUBTRACK_TITLE") return Values{};
        if (name == "DISCOGS_DURATION_RAW") return one_value(track.duration);
        if (name == "DISCOGS_DURATION_SECONDS") {
            return track.duration_seconds < 0 ? Values{} : one_value(std::to_string(track.duration_seconds));
        }
        if (name == "INDEXTRACK_DURATION_SECONDS") {
            return track.index_duration_seconds < 0 ? Values{} : one_value(std::to_string(track.index_duration_seconds));
        }
        if (name == "INDEXTRACK_DURATION_RAW") return Values{};
        if (starts_with(name, "CREDITS_")) return credit_values(track.extra_artists, name.substr(8));
        if (starts_with(name, "ARTISTS_")) return artist_values(track.artists, name.substr(8));
        return std::nullopt;
    }

    if (starts_with(field, "DISC_")) {
        const auto name = field.substr(5);
        if (name == "NUMBER") return one_value(std::to_string(disc.disc_number));
        if (name == "TOTAL_TRACKS") return one_value(std::to_string(disc.tracks.size()));
        if (name == "FORMAT") return one_value(disc.format);
        return std::nullopt;
    }

    if (starts_with(field, "ARTISTS_")) {
        // The Windows hook resolves track credits first and falls back to the
        // release artist list when a track has no track-specific artists.
        const auto& artists = track.artists.empty() ? release.artists : track.artists;
        return artist_values(artists, field.substr(8));
    }

    return std::nullopt;
}

std::string encode_array(const Values& values) {
    std::string result;
    result.push_back(kArrayStart);
    for (std::size_t i = 0; i < values.size(); ++i) {
        if (i != 0) result.push_back(kArraySeparator);
        result += values[i];
    }
    result.push_back(kArrayEnd);
    return result;
}

Values decode_array(std::string_view value) {
    if (value.size() < 2 || value.front() != kArrayStart || value.back() != kArrayEnd) {
        return {std::string(value)};
    }

    Values result;
    std::string current;
    std::size_t depth = 1;
    for (std::size_t i = 1; i + 1 < value.size(); ++i) {
        const char ch = value[i];
        if (ch == kArrayStart) {
            ++depth;
            current.push_back(ch);
        } else if (ch == kArrayEnd) {
            if (depth > 1) --depth;
            current.push_back(ch);
        } else if (ch == kArraySeparator && depth == 1) {
            result.push_back(std::move(current));
            current.clear();
        } else {
            current.push_back(ch);
        }
    }
    if (!current.empty() || result.empty()) result.push_back(std::move(current));
    return result;
}


bool is_encoded_array(std::string_view value);

std::size_t encoded_array_depth(std::string_view value) {
    if (!is_encoded_array(value)) return 0;
    const Values items = decode_array(value);
    std::size_t childDepth = 0;
    for (const auto& item : items) {
        childDepth = std::max(childDepth, encoded_array_depth(item));
    }
    return childDepth + 1;
}

std::string join_one_array_depth(std::string_view value) {
    if (!is_encoded_array(value)) return std::string(value);
    std::string joined, error;
    if (!discogger::format::apply_multi_value_function(
            "join", {std::string(value)}, joined, error)) {
        throw std::runtime_error(error.empty() ? "Could not join a Discogger array." : error);
    }
    return joined;
}

std::string join_all_array_depths(std::string value) {
    while (is_encoded_array(value)) {
        std::string joined = join_one_array_depth(value);
        if (joined == value) break;
        value = std::move(joined);
    }
    return value;
}

bool is_encoded_array(std::string_view value) {
    return value.size() >= 2 && value.front() == kArrayStart && value.back() == kArrayEnd;
}


class DiscogsTitleFormatHook final : public titleformat_hook {
public:
    DiscogsTitleFormatHook(
        const file_info& fileInfo,
        const std::vector<discogger::model::ExistingTagValues>& selectedFileMetadata,
        discogger::model::TagExpressionState& expressionState,
        const Release& release,
        const discogger::model::TrackNormalizationResult& normalized,
        const Disc& disc, const NormalizedTrack& track)
        : m_fileInfo(fileInfo), m_selectedFileMetadata(selectedFileMetadata),
          m_expressionState(expressionState), m_release(release),
          m_normalized(normalized), m_disc(disc), m_track(track) {}

    bool process_field(titleformat_text_out* output, const char* name,
                       t_size nameLength, bool& found) override {
        if (name == nullptr || nameLength == 0) {
            found = false;
            return false;
        }

        std::string_view field(name, nameLength);
        std::size_t depth = 0;
        while (field.size() >= 2 && field.front() == '<' && field.back() == '>') {
            field.remove_prefix(1);
            field.remove_suffix(1);
            ++depth;
        }

        const auto resolved = resolve_field(upper_ascii(field), m_release, m_normalized, m_disc, m_track);
        if (!resolved.has_value()) {
            found = false;
            return false;
        }

        std::string value;
        if (depth == 0) {
            value = join_all_array_depths(encode_array(*resolved));
        } else if (depth == 1) {
            Values oneLevel = *resolved;
            for (auto& item : oneLevel) {
                if (is_encoded_array(item)) item = join_all_array_depths(std::move(item));
            }
            value = encode_array(oneLevel);
        } else {
            Values nested = *resolved;
            for (auto& item : nested) {
                const std::size_t requiredChildDepth = depth - 1;
                while (encoded_array_depth(item) > requiredChildDepth) {
                    const std::string reduced = join_one_array_depth(item);
                    if (reduced == item) break;
                    item = reduced;
                }
                while (encoded_array_depth(item) < requiredChildDepth) {
                    item = encode_array({item});
                }
            }
            value = encode_array(nested);
        }

        output->write(titleformat_inputtypes::unknown, value.data(), value.size());
        found = !value.empty();
        return true;
    }

    bool process_function(titleformat_text_out* output, const char* name,
                          t_size nameLength, titleformat_hook_function_params* parameters,
                          bool& found) override {
        if (name == nullptr || parameters == nullptr) {
            found = false;
            return false;
        }

        const std::string function = upper_ascii(std::string_view(name, nameLength));
        const t_size count = parameters->get_param_count();
        Values params;
        params.reserve(count);
        for (t_size i = 0; i < count; ++i) {
            const char* value = nullptr;
            t_size length = 0;
            parameters->get_param(i, value, length);
            params.emplace_back(value != nullptr ? std::string(value, length) : std::string{});
        }

        std::string result;
        bool handled = true;

        if (function == "PPUT" || function == "PPUTS") {
            if (count != 2) {
                found = false;
                return false;
            }
            m_expressionState[params[0]] = params[1];
            if (function == "PPUT") result = params[1];
        } else if (function == "PGET") {
            if (count != 1) {
                found = false;
                return false;
            }
            const auto stored = m_expressionState.find(params[0]);
            if (stored == m_expressionState.end()) {
                throw std::runtime_error("Invalid $pget, unknown: " + params[0]);
            }
            result = stored->second;
        } else if (function == "MULTI_META" || function == "MULTI_META_FILES") {
            if (count != 1) {
                found = false;
                return false;
            }
            const std::string& fieldName = params[0];
            if (function == "MULTI_META") {
                Values metadata;
                const t_size metadataCount = m_fileInfo.meta_get_count_by_name(fieldName.c_str());
                metadata.reserve(metadataCount);
                for (t_size i = 0; i < metadataCount; ++i) {
                    const char* value = m_fileInfo.meta_get(fieldName.c_str(), i);
                    metadata.emplace_back(value != nullptr ? value : "");
                }
                result = encode_array(metadata);
            } else {
                Values perFile;
                perFile.reserve(m_selectedFileMetadata.size());
                const std::string normalizedFieldName = upper_ascii(fieldName);
                for (const auto& metadataByName : m_selectedFileMetadata) {
                    const std::vector<std::string>* valuesForField = nullptr;
                    const auto exact = metadataByName.find(fieldName);
                    if (exact != metadataByName.end()) {
                        valuesForField = &exact->second;
                    } else {
                        for (const auto& [name, values] : metadataByName) {
                            if (upper_ascii(name) == normalizedFieldName) {
                                valuesForField = &values;
                                break;
                            }
                        }
                    }
                    perFile.push_back(encode_array(
                        valuesForField != nullptr ? *valuesForField : Values{}));
                }
                result = encode_array(perFile);
            }
        } else {
            std::string functionError;
            handled = discogger::format::apply_multi_value_function(
                function, params, result, functionError);
            if (!handled && !functionError.empty()) {
                throw std::runtime_error(functionError);
            }
        }

        if (!handled) {
            found = false;
            return false;
        }

        output->write(titleformat_inputtypes::unknown, result.data(), result.size());
        found = !result.empty();
        return true;
    }

private:
    const file_info& m_fileInfo;
    const std::vector<discogger::model::ExistingTagValues>& m_selectedFileMetadata;
    discogger::model::TagExpressionState& m_expressionState;
    const Release& m_release;
    const discogger::model::TrackNormalizationResult& m_normalized;
    const Disc& m_disc;
    const NormalizedTrack& m_track;
};

} // namespace

bool evaluate_discogs_title_format_expression(
    const std::string& expression,
    metadb_handle_ptr file,
    const discogger::model::Release& release,
    const discogger::model::TrackNormalizationResult& normalized,
    const discogger::model::Disc& disc,
    const discogger::model::NormalizedTrack& track,
    const std::vector<discogger::model::ExistingTagValues>& selectedFileMetadata,
    discogger::model::TagExpressionState& expressionState,
    std::vector<std::string>& values,
    std::string& error) {
    values.clear();
    error.clear();

    if (expression.empty()) {
        error = "The mapping expression is empty.";
        return false;
    }
    if (file == nullptr) {
        error = "The selected audio file is no longer available.";
        return false;
    }

    try {
        service_ptr_t<titleformat_object> compiled;
        if (!static_api_ptr_t<titleformat_compiler>()->compile(compiled, expression.c_str())) {
            error = "Invalid Title Formatting syntax.";
            return false;
        }

        file_info_impl fileInfo;
        file->get_info(fileInfo);

        DiscogsTitleFormatHook hook(
            fileInfo, selectedFileMetadata, expressionState,
            release, normalized, disc, track);
        pfc::string8 formatted;
        compiled->run_hook(file->get_location(), &fileInfo, &hook, formatted, nullptr);

        if (formatted.get_length() != 0) {
            const std::string formattedValue(formatted.get_ptr(), formatted.get_length());
            if (is_encoded_array(formattedValue)) {
                values = decode_array(formattedValue);
            } else {
                values.push_back(formattedValue);
            }
        }
        return true;
    } catch (const std::exception& exception) {
        error = exception.what();
        return false;
    } catch (...) {
        error = "Title Formatting evaluation failed.";
        return false;
    }
}
