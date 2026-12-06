#include "fb2k_sdk.h"

// Retain the existing component identity/version. This is a native bundle,
// not a renamed Windows DLL.
DECLARE_COMPONENT_VERSION(
    "Discogger",
    "1.0.22.3",
    "Discogs metadata and tagging component for foobar2000.\n"
    "Native macOS / Apple Silicon port in progress.\n"
    "Original Windows implementation and attribution remain in the repository."
);

VALIDATE_COMPONENT_FILENAME("foo_discogger.component");

namespace {
class discogger_mac_initquit : public initquit {
public:
    void on_init() override {
        console::info("Discogger macOS port scaffold loaded (functionality not yet ported).");
    }

    void on_quit() override {
        console::info("Discogger macOS port scaffold unloaded.");
    }
};

static initquit_factory_t<discogger_mac_initquit> g_discogger_mac_initquit;
} // namespace
