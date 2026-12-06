#pragma once

#include <cstddef>
#include <string>
#include <vector>

namespace discogger::model {

struct ArtistCredit {
    std::string id;
    std::string name;
    std::string name_variation;
    std::string join;
    std::string role;
    std::string tracks;
    std::string resource_url;
};

struct Label {
    std::string id;
    std::string name;
    std::string catalog_number;
};

struct Company {
    std::string id;
    std::string name;
    std::string catalog_number;
    std::string entity_type_name;
};

struct Series {
    std::string id;
    std::string name;
    std::string resource_url;
    std::string catalog_number;
};

struct Format {
    std::string name;
    std::string quantity;
    std::string text;
    std::vector<std::string> descriptions;
};

struct Identifier {
    std::string type;
    std::string value;
    std::string description;
};

struct Image {
    std::string type;
    std::string resource_url;
    std::string uri;
    std::string thumbnail_uri;
    int width = 0;
    int height = 0;
};

struct Track {
    // Discogs uses "track", "heading", and "index" for tracklist entries.
    // Keep the original value so new API entry types do not get discarded.
    std::string type;
    std::string position;
    std::string title;
    std::string duration;
    int duration_seconds = -1;
    std::vector<ArtistCredit> artists;
    std::vector<ArtistCredit> extra_artists;
    std::vector<Track> sub_tracks;

    bool is_track() const noexcept { return type == "track"; }
};

struct Release {
    std::string id;
    std::string title;
    std::string year;
    std::string released;
    std::string release_date;
    std::string release_month;
    std::string release_day;
    std::string country;
    std::string notes;
    std::string data_quality;
    std::string uri;
    std::string resource_url;
    std::string master_id;
    std::string artists_sort;
    std::string barcode;
    std::string estimated_weight;
    std::string format_quantity;
    std::string discogs_status;
    std::string members_have;
    std::string members_want;
    std::string average_rating;
    std::string rating_votes;
    std::string submitted_by;
    std::string date_added;
    std::string date_changed;

    std::vector<std::string> genres;
    std::vector<std::string> styles;
    std::vector<ArtistCredit> artists;
    std::vector<ArtistCredit> extra_artists;
    std::vector<Label> labels;
    std::vector<Company> companies;
    std::vector<Series> series;
    std::vector<Format> formats;
    std::vector<Identifier> identifiers;
    std::vector<Image> images;
    std::vector<std::string> videos;
    std::vector<Track> tracklist;

    std::size_t disc_count() const noexcept;
    std::size_t track_count() const noexcept;
    bool has_track_durations() const noexcept;
};

} // namespace discogger::model
