#include "DiscogsTrackMatcher.h"

#include <algorithm>
#include <charconv>
#include <cmath>
#include <limits>
#include <utility>

namespace discogger::model {
namespace {

struct FlatTrackReference {
    std::size_t disc_index = 0;
    std::size_t track_index = 0;
    std::size_t sequence_number = 0;
    const NormalizedTrack *track = nullptr;
};

using Assignment = std::vector<std::pair<std::size_t, std::size_t>>;

std::vector<FlatTrackReference> flatten_tracks(const TrackNormalizationResult& release) {
    std::vector<FlatTrackReference> result;
    std::size_t sequence = 0;
    for (std::size_t d = 0; d < release.discs.size(); ++d) {
        for (std::size_t t = 0; t < release.discs[d].tracks.size(); ++t) {
            result.push_back({d, t, ++sequence, &release.discs[d].tracks[t]});
        }
    }
    return result;
}

std::size_t parse_leading_number(const std::string& value) {
    std::size_t number = 0;
    const char *begin = value.data();
    const char *end = begin + value.size();
    while (begin != end && (*begin == ' ' || *begin == '\t')) ++begin;
    const auto parsed = std::from_chars(begin, end, number);
    return parsed.ec == std::errc{} && parsed.ptr != begin ? number : 0;
}

int track_duration(const NormalizedTrack& track) {
    if (track.duration_seconds >= 0) return track.duration_seconds;
    if (track.index_duration_seconds >= 0) return track.index_duration_seconds;
    return 0;
}

TrackMatchStatus match_by_duration(const std::vector<AudioTrackMetadata>& files,
                                   const std::vector<FlatTrackReference>& tracks,
                                   const TrackMatchOptions& options,
                                   Assignment& output,
                                   std::string& diagnostic) {
    if (!options.match_by_duration) return TrackMatchStatus::not_applicable;

    const bool hasAnyDuration = std::any_of(tracks.begin(), tracks.end(), [](const auto& reference) {
        return reference.track != nullptr &&
            (reference.track->duration_seconds >= 0 || reference.track->index_duration_seconds >= 0);
    });
    if (!hasAnyDuration) return TrackMatchStatus::not_applicable;

    if (files.size() != tracks.size()) {
        diagnostic = "Duration matching requires the number of selected files to equal the normalized track count.";
        return TrackMatchStatus::failure;
    }

    std::vector<bool> used(tracks.size(), false);
    Assignment assignment;
    assignment.reserve(files.size());
    double totalDelta = 0.0;

    for (std::size_t fileIndex = 0; fileIndex < files.size(); ++fileIndex) {
        const double fileDuration = files[fileIndex].duration_seconds;
        if (!std::isfinite(fileDuration) || fileDuration < 0.0) {
            diagnostic = "A selected file has no usable duration; duration matching was stopped.";
            return TrackMatchStatus::failure;
        }

        double bestAvailableDelta = std::numeric_limits<double>::max();
        double bestUsedDelta = std::numeric_limits<double>::max();
        std::size_t bestAvailable = tracks.size();

        for (std::size_t i = 0; i < tracks.size(); ++i) {
            const double delta = std::abs(fileDuration - static_cast<double>(track_duration(*tracks[i].track)));
            if (used[i]) {
                bestUsedDelta = std::min(bestUsedDelta, delta);
            } else if (delta < bestAvailableDelta) {
                bestAvailableDelta = delta;
                bestAvailable = i;
            }
        }

        if (bestAvailable == tracks.size()) {
            diagnostic = "No unused Discogs track remained for duration matching.";
            return TrackMatchStatus::failure;
        }
        if (bestUsedDelta < bestAvailableDelta) {
            diagnostic = "Two selected files have the same best duration match; automatic matching is ambiguous.";
            return TrackMatchStatus::failure;
        }

        totalDelta += bestAvailableDelta;
        const double allowedTotalDelta =
            static_cast<double>(files.size()) * options.maximum_average_duration_delta_seconds;
        if (totalDelta > allowedTotalDelta) {
            diagnostic = "The total duration difference exceeds the configured matching tolerance.";
            return TrackMatchStatus::failure;
        }

        used[bestAvailable] = true;
        assignment.emplace_back(tracks[bestAvailable].disc_index, tracks[bestAvailable].track_index);
    }

    output = std::move(assignment);
    return TrackMatchStatus::success;
}

TrackMatchStatus match_by_numbers(const std::vector<AudioTrackMetadata>& files,
                                  const std::vector<FlatTrackReference>& tracks,
                                  const TrackMatchOptions& options,
                                  Assignment& output,
                                  std::string& diagnostic) {
    if (!options.match_by_number) return TrackMatchStatus::not_applicable;

    std::size_t missing = 0;
    std::vector<bool> used(tracks.size(), false);
    Assignment assignment(files.size(), {0, 0});

    for (std::size_t fileIndex = 0; fileIndex < files.size(); ++fileIndex) {
        const std::size_t trackNumber = parse_leading_number(files[fileIndex].track_number);
        const std::size_t discNumber = parse_leading_number(files[fileIndex].disc_number);
        if (!trackNumber) {
            ++missing;
            continue;
        }

        std::size_t found = tracks.size();
        for (std::size_t i = 0; i < tracks.size(); ++i) {
            const NormalizedTrack& track = *tracks[i].track;
            const bool directMatch =
                (discNumber == 0 || discNumber == track.disc_number) &&
                (track.track_number == trackNumber || track.disc_track_number == trackNumber);
            const bool globalNumberMatch = discNumber == 0 && trackNumber == tracks[i].sequence_number;

            if (directMatch || globalNumberMatch) {
                if (used[i]) {
                    diagnostic = "The file track-number metadata maps more than one file to the same Discogs track.";
                    return TrackMatchStatus::failure;
                }
                found = i;
                break;
            }
        }

        if (found == tracks.size()) {
            ++missing;
            continue;
        }

        used[found] = true;
        assignment[fileIndex] = {tracks[found].disc_index, tracks[found].track_index};
    }

    if (missing == files.size()) return TrackMatchStatus::not_applicable;
    if (missing != 0) {
        diagnostic = "Only some selected files could be matched from DISCNUMBER/TRACKNUMBER metadata.";
        return TrackMatchStatus::failure;
    }

    output = std::move(assignment);
    return TrackMatchStatus::success;
}

void make_sequential_fallback(std::size_t fileCount,
                              const std::vector<FlatTrackReference>& tracks,
                              TrackMatchResult& result) {
    result.mappings.clear();
    result.mappings.reserve(std::min(fileCount, tracks.size()));
    for (std::size_t i = 0; i < fileCount && i < tracks.size(); ++i) {
        result.mappings.push_back({i, tracks[i].disc_index, tracks[i].track_index, true});
    }
    result.used_sequential_fallback = true;
}

bool assignments_equal(const Assignment& left, const Assignment& right) {
    return left == right;
}

} // namespace

TrackMatchResult match_tracks(const std::vector<AudioTrackMetadata>& files,
                              const TrackNormalizationResult& release,
                              const TrackMatchOptions& options) {
    TrackMatchResult result;
    const auto tracks = flatten_tracks(release);

    if (files.empty() || tracks.empty()) {
        result.status = TrackMatchStatus::failure;
        result.diagnostics.emplace_back("Track matching requires both selected files and a normalized release tracklist.");
        make_sequential_fallback(files.size(), tracks, result);
        return result;
    }

    if (files.size() != tracks.size()) {
        result.status = TrackMatchStatus::failure;
        result.diagnostics.emplace_back("The selected-file count does not equal the normalized Discogs track count.");
        make_sequential_fallback(files.size(), tracks, result);
        return result;
    }

    Assignment selectedAssignment;
    bool hasConfirmedStrategy = false;
    bool usedDuration = false;
    bool usedNumbers = false;

    Assignment durationAssignment;
    std::string diagnostic;
    const auto durationStatus = match_by_duration(files, tracks, options, durationAssignment, diagnostic);
    if (durationStatus == TrackMatchStatus::failure) {
        result.status = TrackMatchStatus::failure;
        if (!diagnostic.empty()) result.diagnostics.emplace_back(std::move(diagnostic));
        make_sequential_fallback(files.size(), tracks, result);
        return result;
    }
    if (durationStatus == TrackMatchStatus::success) {
        selectedAssignment = std::move(durationAssignment);
        hasConfirmedStrategy = true;
        usedDuration = true;
    }

    Assignment numberAssignment;
    diagnostic.clear();
    const auto numberStatus = match_by_numbers(files, tracks, options, numberAssignment, diagnostic);
    if (numberStatus == TrackMatchStatus::failure) {
        result.status = TrackMatchStatus::failure;
        if (!diagnostic.empty()) result.diagnostics.emplace_back(std::move(diagnostic));
        make_sequential_fallback(files.size(), tracks, result);
        return result;
    }
    if (numberStatus == TrackMatchStatus::success) {
        if (hasConfirmedStrategy && !assignments_equal(selectedAssignment, numberAssignment)) {
            result.status = TrackMatchStatus::failure;
            result.diagnostics.emplace_back(
                "Duration matching and DISCNUMBER/TRACKNUMBER matching disagree; manual review is required.");
            make_sequential_fallback(files.size(), tracks, result);
            return result;
        }
        selectedAssignment = std::move(numberAssignment);
        hasConfirmedStrategy = true;
        usedNumbers = true;
    }

    if (hasConfirmedStrategy) {
        result.status = TrackMatchStatus::success;
        result.method = usedDuration && usedNumbers
            ? TrackMatchMethod::duration_and_numbers
            : (usedDuration ? TrackMatchMethod::duration : TrackMatchMethod::metadata_numbers);
        result.mappings.reserve(files.size());
        for (std::size_t i = 0; i < selectedAssignment.size(); ++i) {
            result.mappings.push_back({
                i, selectedAssignment[i].first, selectedAssignment[i].second, true
            });
        }
        return result;
    }

    if (options.assume_sorted) {
        result.status = TrackMatchStatus::assumed;
        result.method = TrackMatchMethod::sequential_assumption;
        result.diagnostics.emplace_back(
            "No automatic matching rule produced a confirmed result; file order is being assumed.");
    } else {
        result.status = TrackMatchStatus::failure;
        result.diagnostics.emplace_back(
            "No automatic matching rule could confirm a track mapping; sequential order is shown for manual correction.");
    }
    make_sequential_fallback(files.size(), tracks, result);
    return result;
}

} // namespace discogger::model
