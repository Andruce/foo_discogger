#import "DiscogsReleaseParser.h"
#include "DiscogsTrackNormalizer.h"

#include <algorithm>
#include <charconv>
#include <cctype>
#include <limits>

namespace discogger::model {
namespace {

std::string utf8_string(NSString *value) {
    if (value == nil) return {};
    const char *bytes = value.UTF8String;
    return bytes != nullptr ? std::string(bytes) : std::string{};
}

std::string string_value(id value) {
    if (value == nil || value == [NSNull null]) return {};
    if ([value isKindOfClass:[NSString class]]) {
        return utf8_string((NSString *)value);
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        return utf8_string([(NSNumber *)value stringValue]);
    }
    return {};
}

NSDictionary *dictionary_value(id value) {
    return [value isKindOfClass:[NSDictionary class]] ? (NSDictionary *)value : nil;
}

NSArray *array_value(id value) {
    return [value isKindOfClass:[NSArray class]] ? (NSArray *)value : nil;
}

int integer_value(id value) {
    if (![value respondsToSelector:@selector(integerValue)]) return 0;
    long long number = [value longLongValue];
    if (number < 0 || number > std::numeric_limits<int>::max()) return 0;
    return static_cast<int>(number);
}

std::vector<std::string> string_array(id value) {
    std::vector<std::string> result;
    NSArray *array = array_value(value);
    if (array == nil) return result;

    result.reserve(array.count);
    for (id item in array) {
        std::string text = string_value(item);
        if (!text.empty()) result.emplace_back(std::move(text));
    }
    return result;
}

std::vector<ArtistCredit> artist_array(id value) {
    std::vector<ArtistCredit> result;
    NSArray *array = array_value(value);
    if (array == nil) return result;

    result.reserve(array.count);
    for (id item in array) {
        NSDictionary *object = dictionary_value(item);
        if (object == nil) continue;

        ArtistCredit artist;
        artist.id = string_value(object[@"id"]);
        artist.name = string_value(object[@"name"]);
        artist.name_variation = string_value(object[@"anv"]);
        artist.join = string_value(object[@"join"]);
        artist.role = string_value(object[@"role"]);
        artist.tracks = string_value(object[@"tracks"]);
        artist.resource_url = string_value(object[@"resource_url"]);
        if (!artist.id.empty() || !artist.name.empty() || !artist.role.empty()) {
            result.emplace_back(std::move(artist));
        }
    }
    return result;
}

int duration_seconds(const std::string& duration) {
    // Discogs normally supplies M:SS. Also accept H:MM:SS for completeness.
    if (duration.empty()) return -1;

    std::vector<int> parts;
    std::size_t start = 0;
    while (start <= duration.size()) {
        const std::size_t separator = duration.find(':', start);
        const std::size_t end = separator == std::string::npos ? duration.size() : separator;
        if (end == start) return -1;

        int value = 0;
        const char *first = duration.data() + start;
        const char *last = duration.data() + end;
        auto parsed = std::from_chars(first, last, value);
        if (parsed.ec != std::errc{} || parsed.ptr != last || value < 0) return -1;
        parts.emplace_back(value);

        if (separator == std::string::npos) break;
        start = separator + 1;
    }

    if (parts.size() == 2) {
        if (parts[1] >= 60) return -1;
        return parts[0] * 60 + parts[1];
    }
    if (parts.size() == 3) {
        if (parts[1] >= 60 || parts[2] >= 60) return -1;
        return parts[0] * 3600 + parts[1] * 60 + parts[2];
    }
    return -1;
}

bool parse_track(id value, Track& output, unsigned depth) {
    NSDictionary *object = dictionary_value(value);
    if (object == nil || depth > 16) return false;

    output.type = string_value(object[@"type_"]);
    if (output.type.empty()) output.type = string_value(object[@"type"]);
    output.position = string_value(object[@"position"]);
    output.title = string_value(object[@"title"]);
    if (output.type.empty() && !output.title.empty()) output.type = "track";
    output.duration = string_value(object[@"duration"]);
    output.duration_seconds = duration_seconds(output.duration);
    output.artists = artist_array(object[@"artists"]);
    output.extra_artists = artist_array(object[@"extraartists"]);

    NSArray *subTracks = array_value(object[@"sub_tracks"]);
    if (subTracks != nil) {
        output.sub_tracks.reserve(subTracks.count);
        for (id subTrackValue in subTracks) {
            Track subTrack;
            if (parse_track(subTrackValue, subTrack, depth + 1)) {
                output.sub_tracks.emplace_back(std::move(subTrack));
            }
        }
    }
    return true;
}

NSString *ns_string(const std::string& value) {
    if (value.empty()) return @"";
    return [[NSString alloc] initWithBytes:value.data()
                                   length:value.size()
                                 encoding:NSUTF8StringEncoding] ?: @"";
}

std::string joined_artist_names(const std::vector<ArtistCredit>& artists) {
    std::string result;
    for (const auto& artist : artists) {
        if (artist.name.empty()) continue;
        if (!result.empty()) result += ", ";
        result += artist.name;
    }
    return result;
}

void append_track_lines(const std::vector<Track>& tracks,
                        std::vector<std::string>& lines,
                        NSUInteger maximum,
                        unsigned depth = 0) {
    if (depth > 16 || lines.size() >= maximum) return;
    for (const auto& track : tracks) {
        if (lines.size() >= maximum) return;
        if (!track.title.empty()) {
            std::string line;
            if (!track.position.empty()) line = track.position + ". ";
            line += track.title;
            if (!track.duration.empty()) line += " (" + track.duration + ")";
            if (depth != 0) line.insert(0, std::min<std::size_t>(depth, 6) * 2, ' ');
            lines.emplace_back(std::move(line));
        }
        if (!track.sub_tracks.empty()) {
            append_track_lines(track.sub_tracks, lines, maximum, depth + 1);
        }
    }
}

std::string joined_strings(const std::vector<std::string>& values) {
    std::string result;
    for (const auto& value : values) {
        if (value.empty()) continue;
        if (!result.empty()) result += ", ";
        result += value;
    }
    return result;
}

std::string joined_format_names(const std::vector<Format>& formats) {
    std::string result;
    for (const auto& format : formats) {
        if (format.name.empty()) continue;
        if (!result.empty()) result += ", ";
        if (!format.quantity.empty()) result += format.quantity + " × ";
        result += format.name;
        if (!format.text.empty()) result += " (" + format.text + ")";
        if (!format.descriptions.empty()) {
            result += " [";
            result += joined_strings(format.descriptions);
            result += "]";
        }
    }
    return result;
}

} // namespace

std::size_t Release::track_count() const noexcept {
    std::size_t count = 0;
    const auto countTracks = [&count](const auto& self, const std::vector<Track>& tracks) -> void {
        for (const auto& track : tracks) {
            if (track.is_track()) ++count;
            if (!track.sub_tracks.empty()) self(self, track.sub_tracks);
        }
    };
    countTracks(countTracks, tracklist);
    return count;
}

bool Release::has_track_durations() const noexcept {
    const auto hasDurations = [](const auto& self, const std::vector<Track>& tracks) -> bool {
        for (const auto& track : tracks) {
            if (track.is_track() && track.duration_seconds >= 0) return true;
            if (self(self, track.sub_tracks)) return true;
        }
        return false;
    };
    return hasDurations(hasDurations, tracklist);
}

bool parse_release(NSDictionary *payload, Release& output, std::string& error) {
    NSDictionary *object = dictionary_value(payload);
    if (object == nil) {
        error = "The Discogs release response is not a JSON object.";
        return false;
    }

    Release release;
    release.id = string_value(object[@"id"]);
    release.title = string_value(object[@"title"]);
    release.year = string_value(object[@"year"]);
    release.released = string_value(object[@"released"]);
    release.release_date = release.released;
    release.release_month.clear();
    release.release_day.clear();
    if (release.year.empty() && release.released.size() >= 4) {
        release.year = release.released.substr(0, 4);
    }
    if (release.released.size() >= 7 && release.released[4] == '-' && release.released.substr(5, 2) != "00") {
        release.release_month = release.released.substr(5, 2);
    }
    if (release.released.size() >= 10 && release.released[7] == '-' && release.released.substr(8, 2) != "00") {
        release.release_day = release.released.substr(8, 2);
    }
    release.country = string_value(object[@"country"]);
    release.notes = string_value(object[@"notes"]);
    release.data_quality = string_value(object[@"data_quality"]);
    release.uri = string_value(object[@"uri"]);
    release.resource_url = string_value(object[@"resource_url"]);
    release.master_id = string_value(object[@"master_id"]);
    release.artists_sort = string_value(object[@"artists_sort"]);
    release.estimated_weight = string_value(object[@"estimated_weight"]);
    release.format_quantity = string_value(object[@"format_quantity"]);
    release.date_added = string_value(object[@"date_added"]);
    release.date_changed = string_value(object[@"date_changed"]);

    NSDictionary *community = dictionary_value(object[@"community"]);
    if (community != nil) {
        release.discogs_status = string_value(community[@"status"]);
        release.members_have = string_value(community[@"have"]);
        release.members_want = string_value(community[@"want"]);
        release.data_quality = string_value(community[@"data_quality"]);
        NSDictionary *rating = dictionary_value(community[@"rating"]);
        if (rating != nil) {
            release.average_rating = string_value(rating[@"average"]);
            release.rating_votes = string_value(rating[@"count"]);
        }
        NSDictionary *submitter = dictionary_value(community[@"submitter"]);
        if (submitter != nil) release.submitted_by = string_value(submitter[@"username"]);
    }

    release.genres = string_array(object[@"genres"]);
    release.styles = string_array(object[@"styles"]);
    release.artists = artist_array(object[@"artists"]);
    release.extra_artists = artist_array(object[@"extraartists"]);

    if (NSArray *labels = array_value(object[@"labels"])) {
        release.labels.reserve(labels.count);
        for (id value in labels) {
            NSDictionary *labelObject = dictionary_value(value);
            if (labelObject == nil) continue;
            Label label;
            label.id = string_value(labelObject[@"id"]);
            label.name = string_value(labelObject[@"name"]);
            label.catalog_number = string_value(labelObject[@"catno"]);
            release.labels.emplace_back(std::move(label));
        }
    }

    if (NSArray *companies = array_value(object[@"companies"])) {
        release.companies.reserve(companies.count);
        for (id value in companies) {
            NSDictionary *companyObject = dictionary_value(value);
            if (companyObject == nil) continue;
            Company company;
            company.id = string_value(companyObject[@"id"]);
            company.name = string_value(companyObject[@"name"]);
            company.catalog_number = string_value(companyObject[@"catno"]);
            company.entity_type_name = string_value(companyObject[@"entity_type_name"]);
            release.companies.emplace_back(std::move(company));
        }
    }

    if (NSArray *series = array_value(object[@"series"])) {
        release.series.reserve(series.count);
        for (id value in series) {
            NSDictionary *seriesObject = dictionary_value(value);
            if (seriesObject == nil) continue;
            Series item;
            item.id = string_value(seriesObject[@"id"]);
            item.name = string_value(seriesObject[@"name"]);
            item.resource_url = string_value(seriesObject[@"resource_url"]);
            item.catalog_number = string_value(seriesObject[@"catno"]);
            release.series.emplace_back(std::move(item));
        }
    }

    if (NSArray *formats = array_value(object[@"formats"])) {
        release.formats.reserve(formats.count);
        for (id value in formats) {
            NSDictionary *formatObject = dictionary_value(value);
            if (formatObject == nil) continue;
            Format format;
            format.name = string_value(formatObject[@"name"]);
            format.quantity = string_value(formatObject[@"qty"]);
            format.text = string_value(formatObject[@"text"]);
            format.descriptions = string_array(formatObject[@"descriptions"]);
            release.formats.emplace_back(std::move(format));
        }
    }

    if (NSArray *identifiers = array_value(object[@"identifiers"])) {
        release.identifiers.reserve(identifiers.count);
        for (id value in identifiers) {
            NSDictionary *identifierObject = dictionary_value(value);
            if (identifierObject == nil) continue;
            Identifier identifier;
            identifier.type = string_value(identifierObject[@"type"]);
            identifier.value = string_value(identifierObject[@"value"]);
            identifier.description = string_value(identifierObject[@"description"]);
            if (release.barcode.empty() &&
                [ns_string(identifier.type) caseInsensitiveCompare:@"Barcode"] == NSOrderedSame) {
                release.barcode = identifier.value;
            }
            release.identifiers.emplace_back(std::move(identifier));
        }
    }

    if (NSArray *videos = array_value(object[@"videos"])) {
        release.videos.reserve(videos.count);
        for (id value in videos) {
            NSDictionary *videoObject = dictionary_value(value);
            if (videoObject == nil) continue;
            std::string uri = string_value(videoObject[@"uri"]);
            if (!uri.empty()) release.videos.emplace_back(std::move(uri));
        }
    }

    if (NSArray *images = array_value(object[@"images"])) {
        release.images.reserve(images.count);
        for (id value in images) {
            NSDictionary *imageObject = dictionary_value(value);
            if (imageObject == nil) continue;
            Image image;
            image.type = string_value(imageObject[@"type"]);
            image.resource_url = string_value(imageObject[@"resource_url"]);
            image.uri = string_value(imageObject[@"uri"]);
            image.thumbnail_uri = string_value(imageObject[@"uri150"]);
            image.width = integer_value(imageObject[@"width"]);
            image.height = integer_value(imageObject[@"height"]);
            release.images.emplace_back(std::move(image));
        }
    }

    if (NSArray *tracklist = array_value(object[@"tracklist"])) {
        release.tracklist.reserve(tracklist.count);
        for (id value in tracklist) {
            Track track;
            if (parse_track(value, track, 0)) {
                release.tracklist.emplace_back(std::move(track));
            }
        }
    }

    output = std::move(release);
    error.clear();
    return true;
}

NSString *release_web_url(const Release& release) {
    if (release.uri.rfind("https://", 0) == 0 || release.uri.rfind("http://", 0) == 0) {
        return ns_string(release.uri);
    }
    if (!release.uri.empty() && release.uri.front() == '/') {
        return [@"https://www.discogs.com" stringByAppendingString:ns_string(release.uri)];
    }
    if (!release.id.empty()) {
        return [NSString stringWithFormat:@"https://www.discogs.com/release/%@", ns_string(release.id)];
    }
    return @"";
}

NSString *release_summary(const Release& release, NSUInteger maximum_track_lines) {
    const std::string artistNames = joined_artist_names(release.artists);
    const std::string formatNames = joined_format_names(release.formats);
    const std::string labelNames = [&release]() {
        std::vector<std::string> values;
        for (const auto& label : release.labels) if (!label.name.empty()) values.emplace_back(label.name);
        return joined_strings(values);
    }();
    const std::string catalogNumbers = [&release]() {
        std::vector<std::string> values;
        for (const auto& label : release.labels) {
            if (!label.catalog_number.empty() &&
                std::find(values.begin(), values.end(), label.catalog_number) == values.end()) {
                values.emplace_back(label.catalog_number);
            }
        }
        return joined_strings(values);
    }();

    std::vector<std::string> trackLines;
    std::size_t shownTrackCount = 0;
    TrackNormalizationResult normalized;
    std::string normalizationError;
    if (normalize_tracklist(release, normalized, normalizationError)) {
        for (const auto& disc : normalized.discs) {
            if (disc.tracks.empty() || shownTrackCount >= maximum_track_lines) continue;

            std::string discHeading = "Disc " + std::to_string(disc.disc_number);
            if (!disc.format.empty()) discHeading += " (" + disc.format + ")";
            trackLines.emplace_back(std::move(discHeading));

            std::string lastHeading;
            for (const auto& track : disc.tracks) {
                if (shownTrackCount >= maximum_track_lines) break;

                if (!track.heading.empty() && track.heading != lastHeading) {
                    trackLines.emplace_back("  [" + track.heading + "]");
                    lastHeading = track.heading;
                }

                std::string line = "  " + track.canonical_position + ". ";
                if (!track.index_title.empty()) line += track.index_title + " — ";
                line += track.title;
                if (!track.duration.empty()) line += " (" + track.duration + ")";
                trackLines.emplace_back(std::move(line));
                ++shownTrackCount;
            }
        }
    } else {
        append_track_lines(release.tracklist, trackLines, maximum_track_lines);
        shownTrackCount = trackLines.size();
    }

    NSMutableArray<NSString *> *summary = [NSMutableArray array];
    [summary addObject:[NSString stringWithFormat:@"%@\nArtist: %@",
                        ns_string(release.title.empty() ? "(untitled release)" : release.title),
                        ns_string(artistNames.empty() ? "Unknown artist" : artistNames)]];
    const std::string date = release.released.empty() ? release.year : release.released;
    [summary addObject:[NSString stringWithFormat:@"Released: %@\nCountry: %@",
                        ns_string(date.empty() ? "Unknown" : date),
                        ns_string(release.country.empty() ? "Unknown" : release.country)]];

    if (!formatNames.empty()) [summary addObject:[NSString stringWithFormat:@"Format: %@", ns_string(formatNames)]];
    if (!labelNames.empty()) [summary addObject:[NSString stringWithFormat:@"Label: %@", ns_string(labelNames)]];
    if (!catalogNumbers.empty()) [summary addObject:[NSString stringWithFormat:@"Catalog No.: %@", ns_string(catalogNumbers)]];
    if (!release.genres.empty()) [summary addObject:[NSString stringWithFormat:@"Genre: %@", ns_string(joined_strings(release.genres))]];
    if (!release.styles.empty()) [summary addObject:[NSString stringWithFormat:@"Style: %@", ns_string(joined_strings(release.styles))]];

    [summary addObject:[NSString stringWithFormat:@"Tracks: %lu", (unsigned long)release.track_count()]];
    if (!trackLines.empty()) {
        NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithCapacity:trackLines.size()];
        for (const auto& line : trackLines) [lines addObject:ns_string(line)];
        [summary addObject:[lines componentsJoinedByString:@"\n"]];
        if (release.track_count() > shownTrackCount) {
            [summary addObject:@"(Additional tracklist entries omitted from this preview.)"];
        }
    }
    [summary addObject:@"Data provided by Discogs."];
    return [summary componentsJoinedByString:@"\n\n"];
}

} // namespace discogger::model
