#include "DiscogsTrackMatcher.h"

#include <cassert>
#include <iostream>
#include <string>
#include <vector>
#include <utility>

using namespace discogger::model;

static NormalizedTrack make_normalized_track(std::size_t globalNumber,
                                             std::size_t localNumber,
                                             int duration,
                                             std::size_t discNumber = 1) {
    NormalizedTrack track;
    track.track_number = globalNumber;
    track.disc_track_number = localNumber;
    track.disc_number = discNumber;
    track.duration_seconds = duration;
    return track;
}

static TrackNormalizationResult two_disc_release() {
    TrackNormalizationResult release;
    Disc first;
    first.disc_number = 1;
    first.tracks.push_back(make_normalized_track(1, 1, 180));
    first.tracks.push_back(make_normalized_track(2, 2, 220));
    Disc second;
    second.disc_number = 2;
    second.tracks.push_back(make_normalized_track(3, 1, 300, 2));
    second.tracks.push_back(make_normalized_track(4, 2, 360, 2));
    release.discs.push_back(std::move(first));
    release.discs.push_back(std::move(second));
    release.normalized_track_count = 4;
    return release;
}

static void test_disc_and_track_number_matching() {
    const auto release = two_disc_release();
    std::vector<AudioTrackMetadata> files = {
        {"2/2", "1/2", -1},
        {"1/2", "2/2", -1},
        {"2/2", "2/2", -1},
        {"1/2", "1/2", -1}
    };
    TrackMatchOptions options;
    options.match_by_duration = false;
    TrackMatchResult result = match_tracks(files, release, options);
    assert(result.status == TrackMatchStatus::success);
    assert(result.method == TrackMatchMethod::metadata_numbers);
    assert(result.mappings.size() == 4);
    assert(result.mappings[0].disc_index == 1 && result.mappings[0].track_index == 0);
    assert(result.mappings[1].disc_index == 0 && result.mappings[1].track_index == 1);
    assert(result.mappings[2].disc_index == 1 && result.mappings[2].track_index == 1);
    assert(result.mappings[3].disc_index == 0 && result.mappings[3].track_index == 0);
    assert(!result.used_sequential_fallback);
}

static void test_duration_matching() {
    TrackNormalizationResult release;
    Disc disc;
    disc.disc_number = 1;
    disc.tracks.push_back(make_normalized_track(1, 1, 180));
    disc.tracks.push_back(make_normalized_track(2, 2, 220));
    disc.tracks.push_back(make_normalized_track(3, 3, 300));
    release.discs.push_back(std::move(disc));
    release.normalized_track_count = 3;

    std::vector<AudioTrackMetadata> files = {
        {"", "", 300.0},
        {"", "", 181.0},
        {"", "", 219.0}
    };
    TrackMatchOptions options;
    options.match_by_number = false;
    TrackMatchResult result = match_tracks(files, release, options);
    assert(result.status == TrackMatchStatus::success);
    assert(result.method == TrackMatchMethod::duration);
    assert(result.mappings[0].track_index == 2);
    assert(result.mappings[1].track_index == 0);
    assert(result.mappings[2].track_index == 1);
}

static void test_conflicting_heuristics_require_manual_review() {
    TrackNormalizationResult release;
    Disc disc;
    disc.disc_number = 1;
    disc.tracks.push_back(make_normalized_track(1, 1, 180));
    disc.tracks.push_back(make_normalized_track(2, 2, 220));
    release.discs.push_back(std::move(disc));
    release.normalized_track_count = 2;

    std::vector<AudioTrackMetadata> files = {
        {"1", "1", 220.0},
        {"1", "2", 180.0}
    };
    TrackMatchOptions options;
    TrackMatchResult result = match_tracks(files, release, options);
    assert(result.status == TrackMatchStatus::failure);
    assert(result.used_sequential_fallback);
    assert(!result.diagnostics.empty());
    assert(result.mappings[0].track_index == 0);
    assert(result.mappings[1].track_index == 1);
}

static void test_sorted_assumption_is_not_confirmed() {
    TrackNormalizationResult release;
    Disc disc;
    disc.disc_number = 1;
    disc.tracks.push_back(make_normalized_track(1, 1, -1));
    disc.tracks.push_back(make_normalized_track(2, 2, -1));
    release.discs.push_back(std::move(disc));
    release.normalized_track_count = 2;

    std::vector<AudioTrackMetadata> files = {{"", "", -1}, {"", "", -1}};
    TrackMatchOptions options;
    options.assume_sorted = true;
    TrackMatchResult result = match_tracks(files, release, options);
    assert(result.status == TrackMatchStatus::assumed);
    assert(result.method == TrackMatchMethod::sequential_assumption);
    assert(result.used_sequential_fallback);
    assert(result.mappings.size() == 2);
}

int main() {
    test_disc_and_track_number_matching();
    test_duration_matching();
    test_conflicting_heuristics_require_manual_review();
    test_sorted_assumption_is_not_confirmed();
    std::cout << "Discogs track matcher tests passed.\n";
    return 0;
}
