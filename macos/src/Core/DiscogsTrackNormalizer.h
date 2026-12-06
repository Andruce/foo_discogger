#pragma once

#include "DiscogsReleaseModel.h"
#include <cstddef>
#include <string>
#include <vector>

namespace discogger::model {
struct NormalizedTrack {
    std::size_t track_number = 0;
    std::size_t disc_track_number = 0;
    std::size_t position_track_number = 0;
    std::size_t disc_number = 1;
    std::string original_position, canonical_position, hidden_suffix, vinyl_side;
    std::string title, duration, heading, index_title;
    int duration_seconds = -1;
    int index_duration_seconds = -1;
    std::vector<ArtistCredit> artists, extra_artists;
};
struct Disc {
    std::size_t disc_number = 1;
    std::string format;
    std::vector<NormalizedTrack> tracks;
};
struct TrackNormalizationResult {
    std::vector<Disc> discs;
    std::vector<std::string> warnings;
    std::size_t source_track_count = 0;
    std::size_t normalized_track_count = 0;
};
struct TrackNormalizationOptions {
    bool use_sequential_fallback = true;
};
bool normalize_tracklist(const Release& release,
                         TrackNormalizationResult& output,
                         std::string& error,
                         const TrackNormalizationOptions& options = {});
} // namespace discogger::model
