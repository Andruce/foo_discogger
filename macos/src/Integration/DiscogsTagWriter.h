#pragma once

#include "fb2k_sdk.h"
#include "../Core/DiscogsTagPreview.h"

#include <string>
#include <vector>

// Submits an already reviewed plan to foobar2000's asynchronous file tag writer.
// The filter re-reads and validates each file's old values immediately before
// applying any mutation to that file.
bool submit_discogs_tag_write_plan(
    const discogger::model::TagWritePlan& plan,
    const std::vector<metadb_handle_ptr>& selectedFiles,
    fb2k::hwnd_t parentWindow,
    std::string& error);
