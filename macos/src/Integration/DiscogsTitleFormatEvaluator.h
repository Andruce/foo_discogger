#pragma once

#include "../Core/DiscogsReleaseModel.h"
#include "../Core/DiscogsTrackNormalizer.h"
#include "../Core/DiscogsTagPreview.h"
#include "../fb2k_sdk.h"

#include <string>
#include <vector>

// Evaluates one user-supplied mapping expression with foobar2000's native
// Title Formatting compiler and a Discogger-specific field/function hook.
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
    std::string& error);
