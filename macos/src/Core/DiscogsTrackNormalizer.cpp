#include "DiscogsTrackNormalizer.h"

#include <algorithm>
#include <cctype>
#include <charconv>
#include <map>
#include <regex>
#include <utility>

namespace discogger::model {
namespace {
struct ParsedPosition {
    enum class Kind { sequential, explicit_disc_track, vinyl_side, numeric_with_suffix };
    Kind kind = Kind::sequential;
    std::size_t disc_number = 0;
    std::size_t track_number = 0;
    std::string side;
    std::string suffix;
    bool recognized = false;
};
std::string trim(std::string value) {
    const auto first = std::find_if_not(value.begin(), value.end(), [](unsigned char c) {
        return std::isspace(c) != 0;
    });
    const auto last = std::find_if_not(value.rbegin(), value.rend(), [](unsigned char c) {
        return std::isspace(c) != 0;
    }).base();
    return first >= last ? std::string{} : std::string(first, last);
}
std::string upper(std::string value) {
    std::transform(value.begin(), value.end(), value.begin(), [](unsigned char c) {
        return static_cast<char>(std::toupper(c));
    });
    return value;
}
std::string lower(std::string value) {
    std::transform(value.begin(), value.end(), value.begin(), [](unsigned char c) {
        return static_cast<char>(std::tolower(c));
    });
    return value;
}
bool starts_ci(const std::string& value, const std::string& prefix) {
    return !prefix.empty() && value.size() >= prefix.size() &&
           upper(value.substr(0, prefix.size())) == upper(prefix);
}
void strip_format_prefix(std::string& position, const std::vector<Format>& formats) {
    for (const auto& format : formats) {
        std::vector<std::string> prefixes;
        if (!format.name.empty()) prefixes.push_back(format.name);
        for (const auto& description : format.descriptions)
            if (!description.empty()) prefixes.push_back(description);
        for (const auto& prefix : prefixes) {
            if (!starts_ci(position, prefix) || position.size() == prefix.size()) continue;
            const unsigned char next = static_cast<unsigned char>(position[prefix.size()]);
            if (!std::isdigit(next) && !std::isspace(next) && next != '-' && next != '.' && next != ':') continue;
            position.erase(0, prefix.size());
            while (!position.empty()) {
                const char c = position.front();
                if (std::isspace(static_cast<unsigned char>(c)) || c == '-' || c == '.' || c == ':')
                    position.erase(position.begin());
                else break;
            }
            return;
        }
    }
}
std::size_t positive_number(const std::string& value) {
    if (value.empty()) return 0;
    std::size_t result = 0;
    const char *begin = value.data(), *end = begin + value.size();
    const auto parsed = std::from_chars(begin, end, result);
    return parsed.ec == std::errc{} && parsed.ptr == end ? result : 0;
}
ParsedPosition parse_position(std::string raw, const std::vector<Format>& formats,
                              std::size_t current_disc) {
    ParsedPosition result;
    std::string position = trim(std::move(raw));
    if (position.empty()) return result;
    strip_format_prefix(position, formats);
    position = trim(std::move(position));
    static const std::regex disc_track(R"(^([0-9]+)\s*[-.]\s*([0-9]+)([a-z]?)$)", std::regex::icase);
    static const std::regex side_track(R"(^([a-z])\s*([0-9]+)([a-z]?)$)", std::regex::icase);
    static const std::regex numeric_track(R"(^([0-9]+)([a-z]?)$)", std::regex::icase);
    std::smatch match;
    if (std::regex_match(position, match, disc_track)) {
        const auto disc = positive_number(match[1].str());
        const auto track = positive_number(match[2].str());
        if (disc && track) {
            result.kind = ParsedPosition::Kind::explicit_disc_track;
            result.disc_number = disc;
            result.track_number = track;
            result.suffix = lower(match[3].str());
            result.recognized = true;
            return result;
        }
    }
    if (std::regex_match(position, match, side_track)) {
        const std::string side = upper(match[1].str());
        const auto track = positive_number(match[2].str());
        if (side.size() == 1 && side[0] >= 'A' && side[0] <= 'Z' && track) {
            result.kind = ParsedPosition::Kind::vinyl_side;
            result.disc_number = static_cast<std::size_t>(side[0] - 'A') / 2 + 1;
            result.track_number = track;
            result.side = side;
            result.suffix = lower(match[3].str());
            result.recognized = true;
            return result;
        }
    }
    if (std::regex_match(position, match, numeric_track)) {
        const auto track = positive_number(match[1].str());
        if (track) {
            result.kind = match[2].str().empty()
                ? ParsedPosition::Kind::sequential
                : ParsedPosition::Kind::numeric_with_suffix;
            result.disc_number = current_disc ? current_disc : 1;
            result.track_number = track;
            result.suffix = lower(match[2].str());
            result.recognized = true;
        }
    }
    return result;
}
std::size_t quantity_for_format(const Format& format) {
    if (format.name == "Box Set" || format.name == "All Media") return 0;
    if (format.name == "File") return 1;
    const auto quantity = positive_number(format.quantity);
    return quantity ? quantity : 1;
}
std::string format_for_disc(const std::vector<Format>& formats, std::size_t disc_number) {
    std::size_t first = 1;
    for (const auto& format : formats) {
        const auto quantity = quantity_for_format(format);
        if (!quantity) continue;
        const auto last = first + quantity - 1;
        if (disc_number >= first && disc_number <= last) return format.name;
        first = last + 1;
    }
    return {};
}
struct FlatTrack {
    const Track *track;
    std::string heading;
    std::string index_title;
    int index_duration = -1;
};
void flatten(const std::vector<Track>& source, std::vector<FlatTrack>& output,
             std::string heading, std::string index_title, int index_duration,
             std::size_t depth = 0) {
    if (depth > 16) return;
    for (const auto& item : source) {
        if (item.type == "heading") {
            heading = item.title;
            index_title.clear();
            index_duration = -1;
        } else if (item.type == "index") {
            flatten(item.sub_tracks, output, heading, item.title, item.duration_seconds, depth + 1);
        } else if (item.is_track()) {
            output.push_back({&item, heading, index_title, index_duration});
            if (!item.sub_tracks.empty())
                flatten(item.sub_tracks, output, heading, item.title, item.duration_seconds, depth + 1);
        } else if (!item.sub_tracks.empty()) {
            flatten(item.sub_tracks, output, heading, index_title, index_duration, depth + 1);
        }
    }
}
std::string make_canonical(std::size_t disc, const ParsedPosition& parsed, std::size_t fallback) {
    const auto number = parsed.recognized && parsed.track_number ? parsed.track_number : fallback;
    if (parsed.kind == ParsedPosition::Kind::vinyl_side && !parsed.side.empty())
        return parsed.side + std::to_string(number) + parsed.suffix;
    if (parsed.kind == ParsedPosition::Kind::explicit_disc_track)
        return std::to_string(disc) + "-" + std::to_string(number) + parsed.suffix;
    return std::to_string(number) + parsed.suffix;
}
} // namespace

bool normalize_tracklist(const Release& release, TrackNormalizationResult& output,
                         std::string& error, const TrackNormalizationOptions& options) {
    TrackNormalizationResult result;
    std::vector<FlatTrack> flat;
    flatten(release.tracklist, flat, {}, {}, -1);
    if (flat.empty()) {
        error = "The selected Discogs release does not contain any playable track entries.";
        return false;
    }
    result.source_track_count = flat.size();
    std::map<std::size_t, Disc> discs;
    std::map<std::size_t, std::size_t> disc_counters;
    std::size_t current_disc = 1, overall = 0;
    bool warned = false;

    for (const auto& entry : flat) {
        if (entry.track == nullptr) continue;
        const Track& source = *entry.track;
        const auto parsed = parse_position(source.position, release.formats, current_disc);
        std::size_t disc_number = current_disc;
        std::size_t position_number = 0;
        if (parsed.recognized) {
            if (parsed.kind == ParsedPosition::Kind::explicit_disc_track ||
                parsed.kind == ParsedPosition::Kind::vinyl_side)
                disc_number = parsed.disc_number;
            position_number = parsed.track_number;
        } else {
            if (!options.use_sequential_fallback) {
                error = "Could not interpret Discogs track position: " + source.position;
                return false;
            }
            if (!warned) {
                result.warnings.emplace_back(
                    "Some track positions were not recognized and were placed sequentially on the current disc.");
                warned = true;
            }
        }
        if (!disc_number) disc_number = 1;
        current_disc = disc_number;

        Disc& disc = discs[disc_number];
        disc.disc_number = disc_number;
        if (disc.format.empty()) disc.format = format_for_disc(release.formats, disc_number);

        const std::size_t local_number = ++disc_counters[disc_number];
        ++overall;
        NormalizedTrack track;
        track.track_number = overall;
        track.disc_track_number = local_number;
        track.position_track_number = position_number;
        track.disc_number = disc_number;
        track.original_position = source.position;
        track.canonical_position = make_canonical(disc_number, parsed, local_number);
        track.hidden_suffix = parsed.suffix;
        track.vinyl_side = parsed.side;
        track.title = source.title;
        track.duration = source.duration;
        track.duration_seconds = source.duration_seconds;
        track.index_duration_seconds = entry.index_duration;
        track.heading = entry.heading;
        track.index_title = entry.index_title;
        track.artists = source.artists.empty() ? release.artists : source.artists;
        track.extra_artists = source.extra_artists;
        disc.tracks.emplace_back(std::move(track));
    }
    if (!overall) {
        error = "No playable tracks remained after normalizing the Discogs tracklist.";
        return false;
    }

    const std::size_t last_disc = discs.rbegin()->first;
    result.discs.reserve(last_disc);
    for (std::size_t number = 1; number <= last_disc; ++number) {
        const auto found = discs.find(number);
        if (found != discs.end()) result.discs.emplace_back(std::move(found->second));
        else {
            Disc empty;
            empty.disc_number = number;
            empty.format = format_for_disc(release.formats, number);
            result.discs.emplace_back(std::move(empty));
        }
    }
    result.normalized_track_count = overall;
    output = std::move(result);
    error.clear();
    return true;
}
} // namespace discogger::model
