#include "DiscogsTagWriter.h"

#include <algorithm>
#include <map>
#include <utility>

namespace {

using discogger::model::ExistingTagValues;
using discogger::model::TagWriteAction;
using discogger::model::TagWriteMutation;

struct FileWriteGroup {
    metadb_handle_ptr handle;
    std::vector<TagWriteMutation> mutations;
};

std::vector<std::string> read_tag_values(
    const file_info& info,
    const std::string& tagName) {
    std::vector<std::string> values;
    const t_size count = info.meta_get_count_by_name(tagName.c_str());
    values.reserve(count);
    for (t_size index = 0; index < count; ++index) {
        const char* value = info.meta_get(tagName.c_str(), index);
        if (value != nullptr) values.emplace_back(value);
    }
    return values;
}

class DiscogsTagWriteFilter : public file_info_filter {
public:
    explicit DiscogsTagWriteFilter(std::vector<FileWriteGroup> groups)
        : m_groups(std::move(groups)) {}

    bool apply_filter(
        metadb_handle_ptr location,
        t_filestats /*stats*/,
        file_info& info) override {
        const auto group = std::find_if(m_groups.begin(), m_groups.end(),
            [&location](const FileWriteGroup& candidate) {
                return candidate.handle == location;
            });
        if (group == m_groups.end()) return false;

        // Validate every operation for this file before changing any metadata.
        // A stale update or newly occupied Add destination aborts this file's
        // entire group rather than leaving it half-tagged.
        ExistingTagValues currentMetadata;
        for (const auto& mutation : group->mutations) {
            currentMetadata[mutation.tag_name] = read_tag_values(info, mutation.tag_name);
            std::string validationError;
            if (!discogger::model::validate_tag_write_precondition(
                    mutation, currentMetadata, validationError)) {
                const std::string message =
                    "Discogger refused to write '" + mutation.tag_name + "' in " +
                    location->get_path() + ": " + validationError;
                pfc::throw_exception_with_message<foobar2000_io::exception_io_data>(message.c_str());
            }
        }

        // All preconditions hold against the fresh on-disk file_info snapshot.
        // meta_set establishes the first value; meta_add preserves the order and
        // multiplicity of the remaining proposed values.
        for (const auto& mutation : group->mutations) {
            info.meta_remove_field(mutation.tag_name.c_str());
            const t_size metaIndex = info.meta_set(
                mutation.tag_name.c_str(), mutation.proposed_values.front().c_str());
            for (std::size_t valueIndex = 1;
                 valueIndex < mutation.proposed_values.size(); ++valueIndex) {
                info.meta_add_value(metaIndex,
                                    mutation.proposed_values[valueIndex].c_str());
            }
        }

        return !group->mutations.empty();
    }

private:
    // Immutable after construction; apply_filter may run on foobar2000's worker thread.
    std::vector<FileWriteGroup> m_groups;
};

} // namespace

bool submit_discogs_tag_write_plan(
    const discogger::model::TagWritePlan& plan,
    const std::vector<metadb_handle_ptr>& selectedFiles,
    fb2k::hwnd_t parentWindow,
    std::string& error) {
    error.clear();
    if (plan.empty()) {
        error = "There are no Add or Update operations to write.";
        return false;
    }

    std::map<std::size_t, FileWriteGroup> groupsByIndex;
    for (const auto& mutation : plan) {
        if (mutation.file_index >= selectedFiles.size() ||
            !selectedFiles[mutation.file_index].is_valid()) {
            error = "A write operation refers to a missing selected file.";
            return false;
        }
        if (mutation.tag_name.empty() || mutation.proposed_values.empty()) {
            error = "A write operation is incomplete.";
            return false;
        }
        if (std::any_of(mutation.proposed_values.begin(), mutation.proposed_values.end(),
            [](const std::string& value) { return value.empty(); })) {
            error = "A write operation contains an empty value.";
            return false;
        }

        auto& group = groupsByIndex[mutation.file_index];
        if (!group.handle.is_valid()) group.handle = selectedFiles[mutation.file_index];
        group.mutations.push_back(mutation);
    }

    std::vector<FileWriteGroup> groups;
    groups.reserve(groupsByIndex.size());
    for (auto& entry : groupsByIndex) {
        groups.emplace_back(std::move(entry.second));
    }
    std::sort(groups.begin(), groups.end(),
        [](const FileWriteGroup& left, const FileWriteGroup& right) {
            return left.handle < right.handle;
        });

    metadb_handle_list handles;
    for (std::size_t index = 0; index < groups.size(); ++index) {
        if (index > 0 && groups[index - 1].handle == groups[index].handle) {
            error = "The selection contains the same file more than once; refusing an ambiguous write.";
            return false;
        }
        handles.add_item(groups[index].handle);
    }

    if (handles.get_count() == 0) {
        error = "The write plan does not contain a valid selected file.";
        return false;
    }

    // update_info_async must be started from the main thread. Its filter performs
    // the actual per-file validation and alteration on foobar2000's tag writer.
    service_ptr_t<file_info_filter> filter =
        fb2k::service_new<DiscogsTagWriteFilter>(std::move(groups));
    metadb_io_v2::get()->update_info_async(
        handles,
        filter,
        parentWindow,
        metadb_io_v2::op_flag_delay_ui,
        nullptr);

    return true;
}
