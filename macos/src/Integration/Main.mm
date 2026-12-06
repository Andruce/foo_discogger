#include "fb2k_sdk.h"
#import "../Core/DiscogsAPIClient.h"

#include <string>

// Implemented by the native search-window integration.
void DiscoggerCloseSearchWindows(void);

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

static const GUID discogger_tools_group_id =
    { 0x8a1d7e62, 0x4a13, 0x4d2f, { 0xa1, 0x76, 0x41, 0x5c, 0x3b, 0x9a, 0x20, 0x71 } };

static const GUID discogger_release_lookup_command_id =
    { 0x2f61d0a4, 0x71e8, 0x4e7b, { 0x96, 0x5e, 0x2a, 0x9c, 0x45, 0x11, 0x0d, 0x83 } };

static service_factory_single_t<contextmenu_group_popup_impl> g_discogger_tools_group(
    discogger_tools_group_id, contextmenu_groups::tagging, "Discogger", 0);

static NSString *StringOrFallback(id value, NSString *fallback) {
    if ([value isKindOfClass:[NSString class]] && [value length] != 0) {
        return (NSString *)value;
    }
    if ([value respondsToSelector:@selector(stringValue)]) {
        NSString *stringValue = [value stringValue];
        if (stringValue.length != 0) return stringValue;
    }
    return fallback;
}

static NSString *ReleaseWebURL(NSDictionary *release) {
    NSString *uri = StringOrFallback(release[@"uri"], @"");
    if ([uri hasPrefix:@"https://"] || [uri hasPrefix:@"http://"]) {
        return uri;
    }
    if ([uri hasPrefix:@"/"]) {
        return [@"https://www.discogs.com" stringByAppendingString:uri];
    }

    NSString *releaseID = StringOrFallback(release[@"id"], @"");
    if (releaseID.length == 0) return @"";
    return [NSString stringWithFormat:@"https://www.discogs.com/release/%@", releaseID];
}

static NSString *ReleaseSummary(NSDictionary *release) {
    NSString *title = StringOrFallback(release[@"title"], @"(untitled release)");

    NSMutableArray<NSString *> *artistNames = [NSMutableArray array];
    id artists = release[@"artists"];
    if ([artists isKindOfClass:[NSArray class]]) {
        for (id artist in (NSArray *)artists) {
            if ([artist isKindOfClass:[NSDictionary class]]) {
                NSString *name = StringOrFallback(artist[@"name"], @"");
                if (name.length != 0) [artistNames addObject:name];
            }
        }
    }

    NSString *artistText = artistNames.count
        ? [artistNames componentsJoinedByString:@", "]
        : @"Unknown artist";
    NSString *year = StringOrFallback(release[@"year"], @"Unknown");
    NSString *country = StringOrFallback(release[@"country"], @"Unknown");

    NSMutableArray<NSString *> *formatNames = [NSMutableArray array];
    id formats = release[@"formats"];
    if ([formats isKindOfClass:[NSArray class]]) {
        for (id format in (NSArray *)formats) {
            if ([format isKindOfClass:[NSDictionary class]]) {
                NSString *name = StringOrFallback(format[@"name"], @"");
                if (name.length != 0) [formatNames addObject:name];
            }
        }
    }
    NSString *formatText = formatNames.count
        ? [formatNames componentsJoinedByString:@", "]
        : @"Unknown";

    NSMutableArray<NSString *> *trackLines = [NSMutableArray array];
    id tracklist = release[@"tracklist"];
    if ([tracklist isKindOfClass:[NSArray class]]) {
        for (id track in (NSArray *)tracklist) {
            if (![track isKindOfClass:[NSDictionary class]]) continue;
            NSString *trackTitle = StringOrFallback(track[@"title"], @"");
            if (trackTitle.length == 0) continue;

            NSString *position = StringOrFallback(track[@"position"], @"");
            NSString *duration = StringOrFallback(track[@"duration"], @"");
            NSString *line = position.length
                ? [NSString stringWithFormat:@"%@. %@", position, trackTitle]
                : trackTitle;
            if (duration.length != 0) line = [line stringByAppendingFormat:@" (%@)", duration];

            if (trackLines.count < 8) {
                [trackLines addObject:line];
            }
        }
    }

    NSUInteger trackCount = [tracklist isKindOfClass:[NSArray class]] ? [(NSArray *)tracklist count] : 0;
    NSString *tracksText = trackLines.count
        ? [trackLines componentsJoinedByString:@"\n"]
        : @"No tracklist was supplied.";

    NSString *url = ReleaseWebURL(release);
    return [NSString stringWithFormat:
        @"%@\n\nArtist: %@\nYear: %@\nCountry: %@\nFormat: %@\nTracks: %lu\n\n%@%@\n\nData provided by Discogs: %@",
        title, artistText, year, country, formatText, (unsigned long)trackCount,
        tracksText,
        trackCount > trackLines.count ? @"\n(Additional tracks omitted from this preview.)" : @"",
        url.length ? url : @"Discogs release page unavailable"];
}


static const GUID discogger_connect_command_id =
    { 0x1e8a2f0b, 0x7f4a, 0x4c19, { 0xb2, 0x8f, 0x64, 0x3c, 0x90, 0x11, 0x8a, 0x52 } };

static void ShowDiscoggerError(NSString *title, NSError *error) {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = title;
    alert.informativeText = error.localizedDescription ?: @"An unexpected error occurred.";
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
}

class discogger_connect_command : public contextmenu_item_simple {
public:
    GUID get_parent() override { return discogger_tools_group_id; }
    unsigned get_num_items() override { return 1; }

    void get_item_name(unsigned p_index, pfc::string_base& p_out) override {
        if (p_index == 0) p_out = "Connect Discogs account...";
    }

    GUID get_item_guid(unsigned p_index) override {
        static const GUID null_guid = {};
        return p_index == 0 ? discogger_connect_command_id : null_guid;
    }

    bool get_item_description(unsigned p_index, pfc::string_base& p_out) override {
        if (p_index != 0) return false;
        p_out = "Authorize Discogger with your Discogs account using OAuth 1.0a.";
        return true;
    }

    void context_command(unsigned p_index, metadb_handle_list_cref, const GUID&) override {
        if (p_index != 0) return;

        NSAlert *credentialsAlert = [[NSAlert alloc] init];
        credentialsAlert.messageText = @"Connect your Discogs account";
        credentialsAlert.informativeText =
            @"Create an application in Discogs Settings → Developers, then enter its Consumer Key and Consumer Secret. These values and your OAuth tokens are stored in your macOS Keychain.";
        [credentialsAlert addButtonWithTitle:@"Authorize"];
        [credentialsAlert addButtonWithTitle:@"Cancel"];

        NSView *fields = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 340, 62)];
        NSTextField *consumerKeyField = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 36, 340, 24)];
        consumerKeyField.placeholderString = @"Discogs Consumer Key";
        NSSecureTextField *consumerSecretField = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0, 4, 340, 24)];
        consumerSecretField.placeholderString = @"Discogs Consumer Secret";
        [fields addSubview:consumerKeyField];
        [fields addSubview:consumerSecretField];
        credentialsAlert.accessoryView = fields;

        if ([credentialsAlert runModal] != NSAlertFirstButtonReturn) return;

        NSString *consumerKey = [consumerKeyField.stringValue copy];
        NSString *consumerSecret = [consumerSecretField.stringValue copy];
        [DiscogsAPIClient beginAuthorizationWithConsumerKey:consumerKey
                                             consumerSecret:consumerSecret
                                                 completion:^(NSString *authorizationURL, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (error != nil) {
                    ShowDiscoggerError(@"Could not start Discogs authorization", error);
                    return;
                }

                NSURL *authorizeURL = authorizationURL.length ? [NSURL URLWithString:authorizationURL] : nil;
                if (authorizeURL == nil || ![[NSWorkspace sharedWorkspace] openURL:authorizeURL]) {
                    ShowDiscoggerError(@"Could not open Discogs authorization",
                        [NSError errorWithDomain:@"com.andruce.foo-discogger"
                                             code:1
                                         userInfo:@{NSLocalizedDescriptionKey:
                                             @"Could not open the Discogs authorization URL. Check your default browser and try again."}]);
                    return;
                }

                NSAlert *verifierAlert = [[NSAlert alloc] init];
                verifierAlert.messageText = @"Approve Discogger on Discogs";
                verifierAlert.informativeText =
                    @"Sign in to Discogs in your browser and approve the application. Copy the OAuth verifier (PIN) shown after approval and paste it below.";
                [verifierAlert addButtonWithTitle:@"Complete authorization"];
                [verifierAlert addButtonWithTitle:@"Cancel"];

                NSTextField *verifierField = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 300, 24)];
                verifierField.placeholderString = @"OAuth verifier";
                verifierAlert.accessoryView = verifierField;
                if ([verifierAlert runModal] != NSAlertFirstButtonReturn) return;

                NSString *verifier = [verifierField.stringValue copy];
                [DiscogsAPIClient completeAuthorizationWithVerifier:verifier
                                                          completion:^(NSDictionary *identity, NSError *finishError) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (finishError != nil) {
                            ShowDiscoggerError(@"Discogs authorization failed", finishError);
                            return;
                        }

                        NSString *username = StringOrFallback(identity[@"username"], @"Discogs user");
                        NSAlert *successAlert = [[NSAlert alloc] init];
                        successAlert.messageText = @"Discogs account connected";
                        successAlert.informativeText = [NSString stringWithFormat:
                            @"OAuth 1.0a authorization succeeded for %@. Credentials are stored in your macOS Keychain.",
                            username];
                        [successAlert addButtonWithTitle:@"OK"];
                        [successAlert runModal];
                    });
                }];
            });
        }];
    }
};

static service_factory_single_t<discogger_connect_command> g_discogger_connect_command;

class discogger_release_lookup_command : public contextmenu_item_simple {
public:
    GUID get_parent() override {
        return discogger_tools_group_id;
    }

    unsigned get_num_items() override {
        return 1;
    }

    void get_item_name(unsigned p_index, pfc::string_base& p_out) override {
        if (p_index == 0) p_out = "Look up Discogs release ID...";
    }

    GUID get_item_guid(unsigned p_index) override {
        static const GUID null_guid = {};
        return p_index == 0 ? discogger_release_lookup_command_id : null_guid;
    }

    bool get_item_description(unsigned p_index, pfc::string_base& p_out) override {
        if (p_index != 0) return false;
        p_out = "Fetch OAuth-authenticated release metadata from the Discogs database API.";
        return true;
    }

    void context_command(unsigned p_index, metadb_handle_list_cref, const GUID&) override {
        if (p_index != 0) return;

        NSAlert *prompt = [[NSAlert alloc] init];
        prompt.messageText = @"Look up a Discogs release";
        prompt.informativeText = @"Enter a numeric Discogs release ID. Connect your Discogs account first using Tagging → Discogger → Connect Discogs account...";
        [prompt addButtonWithTitle:@"Fetch release"];
        [prompt addButtonWithTitle:@"Cancel"];

        NSTextField *releaseIDField = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
        releaseIDField.stringValue = @"1";
        prompt.accessoryView = releaseIDField;

        if ([prompt runModal] != NSAlertFirstButtonReturn) return;

        NSString *releaseID = [releaseIDField.stringValue copy];
        if (releaseID.length == 0) return;

        [DiscogsAPIClient fetchReleaseWithID:releaseID
                                  completion:^(NSDictionary *release,
                                               NSHTTPURLResponse *response,
                                               NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (error != nil) {
                    NSAlert *errorAlert = [[NSAlert alloc] init];
                    errorAlert.alertStyle = NSAlertStyleWarning;
                    errorAlert.messageText = @"Discogs lookup failed";
                    errorAlert.informativeText = error.localizedDescription;

                    if (response != nil) {
                        NSString *remaining = @"";
                        for (id key in response.allHeaderFields) {
                            if ([[key description] caseInsensitiveCompare:@"X-Discogs-Ratelimit-Remaining"] == NSOrderedSame) {
                                remaining = [response.allHeaderFields[key] description];
                                break;
                            }
                        }
                        if (remaining.length != 0) {
                            errorAlert.informativeText = [errorAlert.informativeText stringByAppendingFormat:
                                @"\n\nDiscogs requests remaining in this rate-limit window: %@", remaining];
                        }
                    }

                    [errorAlert addButtonWithTitle:@"OK"];
                    [errorAlert runModal];
                    return;
                }

                NSString *remaining = @"not supplied";
                NSString *limit = @"not supplied";
                for (id key in response.allHeaderFields) {
                    if ([[key description] caseInsensitiveCompare:@"X-Discogs-Ratelimit-Remaining"] == NSOrderedSame) {
                        remaining = [response.allHeaderFields[key] description];
                    } else if ([[key description] caseInsensitiveCompare:@"X-Discogs-Ratelimit"] == NSOrderedSame) {
                        limit = [response.allHeaderFields[key] description];
                    }
                }

                NSAlert *resultAlert = [[NSAlert alloc] init];
                resultAlert.messageText = @"Discogs release retrieved";
                resultAlert.informativeText = [NSString stringWithFormat:@"%@\n\nAPI rate limit: %@ requests; remaining: %@",
                                               ReleaseSummary(release), limit, remaining];
                [resultAlert addButtonWithTitle:@"Open on Discogs"];
                [resultAlert addButtonWithTitle:@"Close"];

                if ([resultAlert runModal] == NSAlertFirstButtonReturn) {
                    NSString *webURL = ReleaseWebURL(release);
                    NSURL *url = webURL.length ? [NSURL URLWithString:webURL] : nil;
                    if (url != nil) [[NSWorkspace sharedWorkspace] openURL:url];
                }
            });
        }];
    }
};

static service_factory_single_t<discogger_release_lookup_command> g_discogger_release_lookup_command;

class discogger_mac_initquit : public initquit {
public:
    void on_init() override {
        console::info("Discogger macOS component initialized.");
        console::info("Connect, search, and release lookup commands are available under Tagging > Discogger.");
    }

    void on_quit() override {
        // Close native windows while this component's Objective-C++ code is
        // still loaded; do not leave AppKit delegates pointing into an unloading bundle.
        DiscoggerCloseSearchWindows();
        console::info("Discogger macOS component unloaded.");
    }
};

static initquit_factory_t<discogger_mac_initquit> g_discogger_mac_initquit;

} // namespace
