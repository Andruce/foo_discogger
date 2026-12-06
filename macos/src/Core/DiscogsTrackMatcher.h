#pragma once

#include "DiscogsTrackNormalizer.h"

#include <cstddef>
#include <string>
#include <vector>

namespace discogger::model {

struct AudioTrackMetadata {
    std::string disc_number;
    std::string track_number;
    double duration_seconds = -1.0;
};

enum class TrackMatchStatus {
    not_applicable,
    success,
    failure,
    assumed
};

enum class TrackMatchMethod {
    none,
    duration,
    metadata_numbers,
    duration_and_numbers,
    sequential_assumption
};

struct TrackMapping {
    std::size_t file_index = 0;
    std::size_t disc_index = 0;
    std::size_t track_index = 0;
    bool enabled = false;
};

struct TrackMatchOptions {
    bool match_by_duration = true;
    bool match_by_number = true;
    bool assume_sorted = false;
    double maximum_average_duration_delta_seconds = 5.0;
};

struct TrackMatchResult {
    TrackMatchStatus status = TrackMatchStatus::failure;
    TrackMatchMethod method = TrackMatchMethod::none;
    bool used_sequential_fallback = false;
    std::vector<TrackMapping> mappings;
    std::vector<std::string> diagnostics;

    bool is_confirmed() const noexcept {
        return status == TrackMatchStatus::success;
    }
};

TrackMatchResult match_tracks(const std::vector<AudioTrackMetadata>& files,
                              const TrackNormalizationResult& release,
                              const TrackMatchOptions& options = {});

} // namespace discogger::model
