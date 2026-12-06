#pragma once

#import <Foundation/Foundation.h>

#include "DiscogsReleaseModel.h"

#include <string>

namespace discogger::model {

// Converts a validated Discogs release JSON object (as produced by
// NSJSONSerialization) into platform-independent domain data.
// Returns false with a diagnostic if the payload is not a dictionary.
bool parse_release(NSDictionary *payload, Release& output, std::string& error);

// Shared formatting helpers used by native UI previews.
NSString *release_web_url(const Release& release);
NSString *release_summary(const Release& release, NSUInteger maximum_track_lines = 10);

} // namespace discogger::model
