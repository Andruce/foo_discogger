#include "DiscogsTrackNormalizer.h"
#include <cassert>
#include <iostream>
#include <string>
#include <utility>

using namespace discogger::model;

static Track make_track(std::string position, std::string title, std::string duration = {}) {
    Track track;
    track.type = "track";
    track.position = std::move(position);
    track.title = std::move(title);
    track.duration = std::move(duration);
    if (track.duration == "3:15") track.duration_seconds = 195;
    if (track.duration == "1:05") track.duration_seconds = 65;
    if (track.duration == "4:02") track.duration_seconds = 242;
    return track;
}

static void test_explicit_multi_disc_positions() {
    Release release;
    release.formats.push_back({"CD", "2", "", {}});
    release.tracklist.push_back(make_track("CD1-01", "First", "3:15"));
    release.tracklist.push_back(make_track("CD1-02", "Second"));
    release.tracklist.push_back(make_track("CD2-01", "Third"));
    TrackNormalizationResult result;
    std::string error;
    assert(normalize_tracklist(release, result, error));
    assert(error.empty());
    assert(result.discs.size() == 2);
    assert(result.discs[0].tracks.size() == 2);
    assert(result.discs[1].tracks.size() == 1);
    assert(result.discs[0].format == "CD");
    assert(result.discs[0].tracks[0].canonical_position == "1-1");
    assert(result.discs[1].tracks[0].canonical_position == "2-1");
    assert(result.discs[0].tracks[0].duration_seconds == 195);
}

static void test_vinyl_sides() {
    Release release;
    release.formats.push_back({"Vinyl", "2", "", {}});
    release.tracklist.push_back(make_track("A1", "Side A track 1"));
    release.tracklist.push_back(make_track("B1", "Side B track 1"));
    release.tracklist.push_back(make_track("C1", "Side C track 1"));
    release.tracklist.push_back(make_track("D2", "Side D track 2"));
    TrackNormalizationResult result;
    std::string error;
    assert(normalize_tracklist(release, result, error));
    assert(result.discs.size() == 2);
    assert(result.discs[0].tracks.size() == 2);
    assert(result.discs[1].tracks.size() == 2);
    assert(result.discs[0].tracks[0].canonical_position == "A1");
    assert(result.discs[0].tracks[1].canonical_position == "B1");
    assert(result.discs[1].tracks[0].canonical_position == "C1");
    assert(result.discs[1].tracks[1].canonical_position == "D2");
    assert(result.discs[1].format == "Vinyl");
}

static void test_headings_and_index_entries() {
    Release release;
    release.artists.push_back({"42", "Release Artist"});
    Track heading;
    heading.type = "heading";
    heading.title = "Suite";
    Track index;
    index.type = "index";
    index.title = "Movement I";
    index.duration = "4:02";
    index.duration_seconds = 242;
    index.sub_tracks.push_back(make_track("1", "Opening", "1:05"));
    index.sub_tracks.push_back(make_track("2", "Continuation"));
    release.tracklist.push_back(heading);
    release.tracklist.push_back(index);
    release.tracklist.push_back(make_track("3", "Finale"));
    TrackNormalizationResult result;
    std::string error;
    assert(normalize_tracklist(release, result, error));
    assert(result.normalized_track_count == 3);
    assert(result.discs.size() == 1);
    const auto& tracks = result.discs[0].tracks;
    assert(tracks[0].heading == "Suite");
    assert(tracks[0].index_title == "Movement I");
    assert(tracks[0].index_duration_seconds == 242);
    assert(tracks[0].artists.size() == 1);
    assert(tracks[1].index_title == "Movement I");
    assert(tracks[2].index_title.empty());
    assert(tracks[2].heading == "Suite");
}

static void test_suffix_and_sequential_fallback() {
    Release release;
    release.tracklist.push_back(make_track("1a", "Hidden track"));
    release.tracklist.push_back(make_track("II", "Roman-numbered entry"));
    release.tracklist.push_back(make_track("3", "Third"));
    TrackNormalizationResult result;
    std::string error;
    assert(normalize_tracklist(release, result, error));
    assert(result.normalized_track_count == 3);
    assert(result.discs[0].tracks[0].hidden_suffix == "a");
    assert(result.discs[0].tracks[0].canonical_position == "1a");
    assert(!result.warnings.empty());
    assert(result.discs[0].tracks[1].canonical_position == "2");
}

int main() {
    test_explicit_multi_disc_positions();
    test_vinyl_sides();
    test_headings_and_index_entries();
    test_suffix_and_sequential_fallback();
    std::cout << "Discogs track normalizer tests passed.\n";
    return 0;
}
