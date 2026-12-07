#include "DiscogsTagPreview.h"

#include <cassert>
#include <iostream>
#include <string>
#include <vector>

using namespace discogger::model;

static const TagPreviewRow *find_row(const std::vector<TagPreviewRow>& rows,
                                     std::size_t fileIndex,
                                     const std::string& name) {
    for (const auto& row : rows) {
        if (row.file_index == fileIndex && row.tag_name == name) return &row;
    }
    return nullptr;
}

int main() {
    Release release;
    release.id = "123456";
    release.master_id = "123";
    release.title = "A Release";
    release.year = "2024";
    release.released = "2024-05-10";
    release.release_month = "05";
    release.country = "UK";
    release.average_rating = "4.5";
    release.rating_votes = "12";
    release.genres = {"Electronic"};
    release.styles = {"Ambient", "Downtempo"};
    release.artists = {ArtistCredit{"7", "Release Artist", "", "", "", "", ""}};
    release.labels = {
        Label{"80", "Example Label", "CAT-001"},
        Label{"81", "Other Label", "CAT-002"}
    };

    TrackNormalizationResult normalized;
    normalized.normalized_track_count = 2;
    normalized.discs.resize(1);
    normalized.discs[0].disc_number = 1;
    normalized.discs[0].tracks = {
        NormalizedTrack{
            .track_number = 1,
            .disc_track_number = 1,
            .disc_number = 1,
            .title = "First",
            .duration_seconds = 180,
            .artists = {ArtistCredit{"7", "Track Artist", "", "", "", "", ""}}
        },
        NormalizedTrack{
            .track_number = 2,
            .disc_track_number = 2,
            .disc_number = 1,
            .title = "Correct Discogs Title",
            .duration_seconds = 210,
            .artists = {ArtistCredit{"8", "Guest Artist", "", "", "", "", ""}}
        }
    };

    // File 0 deliberately maps to the second Discogs track. File 1 maps to the first.
    const std::vector<TrackMapping> mappings = {
        TrackMapping{0, 0, 1, true},
        TrackMapping{1, 0, 0, true}
    };

    ExistingTagValues file0{
        {"TITLE", {"Incorrect local spelling"}},
        {"ALBUM", {"An older album value"}},
        {"DISCOGS_RATING", {"3.0"}}
    };
    ExistingTagValues file1{
        {"TITLE", {"First"}},
        {"ARTIST", {"Track Artist"}},
        {"TRACKNUMBER", {"01"}}
    };

    std::vector<TagPreviewRow> rows;
    std::string error;
    assert(build_default_tag_preview(release, normalized, mappings,
                                     {file0, file1}, rows, error));

    const auto *title0 = find_row(rows, 0, "TITLE");
    assert(title0 != nullptr);
    assert(title0->proposed_values.size() == 1);
    assert(title0->proposed_values[0] == "Correct Discogs Title");
    assert(title0->action == TagPreviewAction::keep_existing); // TITLE is add-only by default.

    const auto builtInMappings = default_tag_mappings();
    assert(!builtInMappings.empty());
    assert(builtInMappings.front().tag_name == "ARTIST");
    assert(builtInMappings.front().format_expression ==
           "$joinnames(%<ARTISTS_NAME>%,%<ARTISTS_JOIN>%)");
    bool hasOriginalTitleExpression = false;
    for (const auto& definition : builtInMappings) {
        if (definition.tag_name == "TITLE") {
            hasOriginalTitleExpression = definition.format_expression == "%TRACK_TITLE%";
        }
    }
    assert(hasOriginalTitleExpression);

    // A user mapping that enables updates for TITLE must change preview policy.
    auto editableMappings = default_tag_mappings();
    bool foundTitleMapping = false;
    for (auto& definition : editableMappings) {
        if (definition.tag_name == "TITLE") {
            definition.enable_update = true;
            foundTitleMapping = true;
            break;
        }
    }
    assert(foundTitleMapping);
    std::vector<TagPreviewRow> editableRows;
    assert(build_tag_preview(release, normalized, mappings, {file0, file1},
                             editableMappings, editableRows, error));
    const auto *editableTitle0 = find_row(editableRows, 0, "TITLE");
    assert(editableTitle0 != nullptr);
    assert(editableTitle0->action == TagPreviewAction::update);

    // Disabled mappings are omitted from the preview altogether.
    for (auto& definition : editableMappings) {
        if (definition.tag_name == "TITLE") {
            definition.enable_write = false;
            definition.enable_update = false;
        }
    }
    assert(build_tag_preview(release, normalized, mappings, {file0, file1},
                             editableMappings, editableRows, error));
    assert(find_row(editableRows, 0, "TITLE") == nullptr);

    // Custom expressions remain visible as pending rows, but are not evaluated.
    auto expressionMappings = default_tag_mappings();
    expressionMappings.push_back({"CUSTOM_EXPRESSION", "", "%title% - custom", true, false, false});
    std::vector<TagPreviewRow> expressionRows;
    assert(build_tag_preview(release, normalized, {mappings[0]}, {ExistingTagValues{}},
                             expressionMappings, expressionRows, error));
    const auto *pendingExpression = find_row(expressionRows, 0, "CUSTOM_EXPRESSION");
    assert(pendingExpression != nullptr);
    assert(pendingExpression->proposed_values.empty());
    assert(pendingExpression->action == TagPreviewAction::keep_existing);

    // The host evaluator supplies the actual Title Formatting result per file.
    std::vector<std::size_t> evaluatedFiles;
    std::vector<TagPreviewRow> evaluatedRows;
    const TagExpressionEvaluator evaluator =
        [&](const std::string& expression, std::size_t fileIndex,
            TagExpressionState& state, std::vector<std::string>& values,
            std::string& evaluationError) {
            assert(expression == "%title% - custom");
            evaluatedFiles.push_back(fileIndex);
            state["seen"] = std::to_string(fileIndex);
            values = fileIndex == 0
                ? std::vector<std::string>{"Second", "custom"}
                : std::vector<std::string>{"First - custom"};
            evaluationError.clear();
            return true;
        };
    assert(build_tag_preview(release, normalized, mappings, {file0, file1},
                             expressionMappings, evaluatedRows, error, evaluator));
    const auto *evaluatedExpression = find_row(evaluatedRows, 0, "CUSTOM_EXPRESSION");
    assert(evaluatedExpression != nullptr);
    const std::vector<std::string> expectedMultiValues{"Second", "custom"};
    assert(evaluatedExpression->proposed_values == expectedMultiValues);
    assert(evaluatedExpression->action == TagPreviewAction::add);
    assert(evaluatedFiles == std::vector<std::size_t>({0, 1}));

    // Per-file Title Formatting state survives across mapping expressions,
    // but values belonging to another selected file remain isolated.
    const std::vector<TagMappingDefinition> stateMappings{
        {"STATE_SET", "", "store", true, false, false},
        {"STATE_GET", "", "retrieve", true, false, false}
    };
    std::vector<TagPreviewRow> stateRows;
    const TagExpressionEvaluator stateEvaluator =
        [](const std::string& expression, std::size_t fileIndex,
           TagExpressionState& state, std::vector<std::string>& values,
           std::string& evaluationError) {
            if (expression == "store") {
                state["file-index"] = std::to_string(fileIndex);
                values = {"stored"};
            } else {
                const auto found = state.find("file-index");
                assert(found != state.end());
                values = {found->second};
            }
            evaluationError.clear();
            return true;
        };
    assert(build_tag_preview(release, normalized, mappings, {file0, file1},
                             stateMappings, stateRows, error, stateEvaluator));
    assert(find_row(stateRows, 0, "STATE_GET")->proposed_values ==
           std::vector<std::string>{"0"});
    assert(find_row(stateRows, 1, "STATE_GET")->proposed_values ==
           std::vector<std::string>{"1"});

    std::vector<TagPreviewRow> failedExpressionRows;
    const TagExpressionEvaluator failingEvaluator =
        [](const std::string&, std::size_t, TagExpressionState&,
           std::vector<std::string>&, std::string& evaluationError) {
            evaluationError = "invalid Title Formatting expression";
            return false;
        };
    assert(!build_tag_preview(release, normalized, {mappings[0]}, {ExistingTagValues{}},
                              expressionMappings, failedExpressionRows, error, failingEvaluator));
    assert(error.find("CUSTOM_EXPRESSION") != std::string::npos);
    assert(error.find("invalid Title Formatting expression") != std::string::npos);

    // A renamed destination can still be populated from its selected Discogs source field.
    auto renamedMappings = default_tag_mappings();
    for (auto& definition : renamedMappings) {
        if (definition.tag_name == "TITLE") definition.tag_name = "TRACK_TITLE";
    }
    ExistingTagValues renamedFile0{{"TRACK_TITLE", {"Local title"}}};
    std::vector<TagPreviewRow> renamedRows;
    assert(build_tag_preview(release, normalized, {mappings[0]}, {renamedFile0},
                             renamedMappings, renamedRows, error));
    const auto *renamedTitle = find_row(renamedRows, 0, "TRACK_TITLE");
    assert(renamedTitle != nullptr);
    assert(renamedTitle->proposed_values[0] == "Correct Discogs Title");
    assert(renamedTitle->action == TagPreviewAction::keep_existing);

    const auto *album0 = find_row(rows, 0, "ALBUM");
    assert(album0 != nullptr && album0->action == TagPreviewAction::keep_existing);

    const auto *rating0 = find_row(rows, 0, "DISCOGS_RATING");
    assert(rating0 != nullptr && rating0->action == TagPreviewAction::update);
    assert(rating0->proposed_values[0] == "4.5");

    // Update-only mappings do not create a missing field.
    auto updateOnlyMappings = default_tag_mappings();
    for (auto& definition : updateOnlyMappings) {
        if (definition.tag_name == "TITLE") {
            definition.enable_write = false;
            definition.enable_update = true;
        }
    }
    std::vector<TagPreviewRow> updateOnlyRows;
    assert(build_tag_preview(release, normalized, {mappings[0]}, {ExistingTagValues{}},
                             updateOnlyMappings, updateOnlyRows, error));
    const auto *updateOnlyTitle = find_row(updateOnlyRows, 0, "TITLE");
    assert(updateOnlyTitle != nullptr);
    assert(updateOnlyTitle->existing_values.empty());
    assert(updateOnlyTitle->proposed_values.size() == 1);
    assert(updateOnlyTitle->action == TagPreviewAction::keep_existing);

    const auto *title1 = find_row(rows, 1, "TITLE");
    assert(title1 != nullptr && title1->action == TagPreviewAction::unchanged);
    const auto *trackNumber0 = find_row(rows, 0, "TRACKNUMBER");
    assert(trackNumber0 != nullptr && trackNumber0->proposed_values[0] == "02");
    const auto *trackNumber1 = find_row(rows, 1, "TRACKNUMBER");
    assert(trackNumber1 != nullptr && trackNumber1->proposed_values[0] == "01");

    const auto *artist0 = find_row(rows, 0, "ARTIST");
    assert(artist0 != nullptr && artist0->proposed_values[0] == "Guest Artist");
    const auto *albumArtist0 = find_row(rows, 0, "ALBUM ARTIST");
    assert(albumArtist0 != nullptr && albumArtist0->proposed_values[0] == "Release Artist");

    // The write plan contains only explicit Add/Update rows. It preserves
    // multi-value ordering and carries the exact old-value snapshot.
    std::vector<TagPreviewRow> writePreviewRows{
        TagPreviewRow{0, "CUSTOM_MULTI", {}, {"first", "second"}, TagPreviewAction::add},
        TagPreviewRow{0, "DISCOGS_RATING", {"3.0"}, {"4.5"}, TagPreviewAction::update},
        TagPreviewRow{0, "TITLE", {"local title"}, {"Discogs title"}, TagPreviewAction::keep_existing},
        TagPreviewRow{1, "DATE", {"2022"}, {"2022"}, TagPreviewAction::unchanged}
    };
    TagWritePlan writePlan;
    assert(build_tag_write_plan(writePreviewRows, 2, writePlan, error));
    assert(writePlan.size() == 2);
    assert(writePlan[0].action == TagWriteAction::add);
    assert(writePlan[0].tag_name == "CUSTOM_MULTI");
    assert(writePlan[0].expected_existing_values.empty());
    assert(writePlan[0].proposed_values == std::vector<std::string>({"first", "second"}));
    assert(writePlan[1].action == TagWriteAction::replace);
    assert(writePlan[1].expected_existing_values == std::vector<std::string>{"3.0"});
    assert(writePlan[1].proposed_values == std::vector<std::string>{"4.5"});

    ExistingTagValues freshBeforeWrite{
        {"DISCOGS_RATING", {"3.0"}}
    };
    assert(validate_tag_write_precondition(writePlan[0], freshBeforeWrite, error));
    assert(validate_tag_write_precondition(writePlan[1], freshBeforeWrite, error));

    ExistingTagValues addBecameOccupied{
        {"custom_multi", {"someone else's value"}},
        {"DISCOGS_RATING", {"3.0"}}
    };
    assert(!validate_tag_write_precondition(writePlan[0], addBecameOccupied, error));
    assert(error.find("appeared since preview") != std::string::npos);

    ExistingTagValues updateBecameStale{
        {"CUSTOM_MULTI", {}},
        {"discogs_rating", {"3.5"}}
    };
    assert(!validate_tag_write_precondition(writePlan[1], updateBecameStale, error));
    assert(error.find("changed since preview") != std::string::npos);

    // Unsafe preview shapes are rejected rather than silently flattened,
    // cleared, duplicated, or used to overwrite a newly populated field.
    std::vector<TagPreviewRow> invalidWriteRows{
        TagPreviewRow{0, "ADD_WITH_OLD_VALUE", {"old"}, {"new"}, TagPreviewAction::add}
    };
    assert(!build_tag_write_plan(invalidWriteRows, 1, writePlan, error));
    assert(!error.empty());

    invalidWriteRows = {
        TagPreviewRow{0, "UPDATE_WITHOUT_OLD_VALUE", {}, {"new"}, TagPreviewAction::update}
    };
    assert(!build_tag_write_plan(invalidWriteRows, 1, writePlan, error));
    assert(!error.empty());

    invalidWriteRows = {
        TagPreviewRow{0, "EMPTY_PROPOSAL", {}, {""}, TagPreviewAction::add}
    };
    assert(!build_tag_write_plan(invalidWriteRows, 1, writePlan, error));
    assert(error.find("empty") != std::string::npos);

    invalidWriteRows = {
        TagPreviewRow{0, "DUPLICATE", {}, {"one"}, TagPreviewAction::add},
        TagPreviewRow{0, "duplicate", {}, {"two"}, TagPreviewAction::add}
    };
    assert(!build_tag_write_plan(invalidWriteRows, 1, writePlan, error));
    assert(error.find("multiple write operations") != std::string::npos);

    invalidWriteRows = {
        TagPreviewRow{1, "OUT_OF_RANGE", {}, {"new"}, TagPreviewAction::add}
    };
    assert(!build_tag_write_plan(invalidWriteRows, 1, writePlan, error));
    assert(error.find("outside the current selection") != std::string::npos);

    invalidWriteRows = {
        TagPreviewRow{0, "DISCOGS_ARTIST_ID", {}, {"artist-123"}, TagPreviewAction::add}
    };
    assert(!build_tag_write_plan(invalidWriteRows, 1, writePlan, error));
    assert(error.find("decimal digits only") != std::string::npos);

    invalidWriteRows = {
        TagPreviewRow{0, "DISCOGS_LABEL_ID", {}, {"12345", "67890"}, TagPreviewAction::add}
    };
    assert(build_tag_write_plan(invalidWriteRows, 1, writePlan, error));
    assert(writePlan.size() == 1);
    assert(writePlan[0].proposed_values == std::vector<std::string>({"12345", "67890"}));

    TagWriteMutation invalidIdMutation{
        0, "DISCOGS_ARTIST_ID", TagWriteAction::add, {}, {"artist-123"}
    };
    assert(!validate_tag_write_precondition(invalidIdMutation, {}, error));
    assert(error.find("decimal digits only") != std::string::npos);

    // Duplicate target assignments must never yield a tag preview.
    const std::vector<TrackMapping> duplicateMappings = {
        TrackMapping{0, 0, 0, true},
        TrackMapping{1, 0, 0, true}
    };
    assert(!build_default_tag_preview(release, normalized, duplicateMappings,
                                      {file0, file1}, rows, error));
    assert(!error.empty());

    std::cout << "DiscogsTagPreviewTests passed\n";
    return 0;
}
