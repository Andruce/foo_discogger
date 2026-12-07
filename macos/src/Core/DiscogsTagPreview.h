#pragma once

#include "DiscogsTrackMatcher.h"

#include <cstddef>
#include <functional>
#include <map>
#include <string>
#include <vector>

namespace discogger::model {

using ExistingTagValues = std::map<std::string, std::vector<std::string>>;
using TagExpressionState = std::map<std::string, std::string>;

enum class TagPreviewAction { add, update, keep_existing, unchanged };

struct TagPreviewRow {
    std::size_t file_index = 0;
    std::string tag_name;
    std::vector<std::string> existing_values;
    std::vector<std::string> proposed_values;
    TagPreviewAction action = TagPreviewAction::unchanged;
};

// format_expression is evaluated by the platform integration when source_field is
// empty. The portable preview engine receives results through TagExpressionEvaluator.
struct TagMappingDefinition {
    std::string tag_name;
    std::string source_field;
    std::string format_expression;
    bool enable_write = true;
    bool enable_update = false;
    bool builtin = true;
};

std::vector<TagMappingDefinition> default_tag_mappings();

// The platform integration supplies an evaluator backed by foobar2000's
// Title Formatting compiler. The portable preview engine remains independent
// of the host SDK and can still run without an evaluator in unit tests.
using TagExpressionEvaluator = std::function<bool(
    const std::string& expression,
    std::size_t file_index,
    TagExpressionState& state,
    std::vector<std::string>& values,
    std::string& error)>;

bool build_tag_preview(
    const Release& release,
    const TrackNormalizationResult& normalized,
    const std::vector<TrackMapping>& mappings,
    const std::vector<ExistingTagValues>& existing_by_file,
    const std::vector<TagMappingDefinition>& tag_mappings,
    std::vector<TagPreviewRow>& output,
    std::string& error,
    const TagExpressionEvaluator& expression_evaluator = {});

bool build_default_tag_preview(
    const Release& release,
    const TrackNormalizationResult& normalized,
    const std::vector<TrackMapping>& mappings,
    const std::vector<ExistingTagValues>& existing_by_file,
    std::vector<TagPreviewRow>& output,
    std::string& error);

} // namespace discogger::model
