#include "fb2k_sdk.h"

#import "../Core/DiscogsAPIClient.h"
#import "../Core/DiscogsReleaseParser.h"
#import "../Core/DiscogsTrackNormalizer.h"
#import "../Core/DiscogsTrackMatcher.h"
#import "../Core/DiscogsTagPreview.h"
#import "DiscogsTitleFormatEvaluator.h"
#import "DiscogsTagWriter.h"
#import <Security/Security.h>

#include <algorithm>
#include <cmath>
#include <map>
#include <set>
#include <string>
#include <utility>
#include <vector>


// This is the same context-menu group GUID used by Main.mm.
static const GUID discogger_tools_group_id =
    { 0x8a1d7e62, 0x4a13, 0x4d2f, { 0xa1, 0x76, 0x41, 0x5c, 0x3b, 0x9a, 0x20, 0x71 } };

static const GUID discogger_database_search_command_id =
    { 0x74b86e13, 0x39ac, 0x4c7e, { 0x90, 0x25, 0x6d, 0xb0, 0xa4, 0x52, 0xf7, 0x1c } };

static const GUID discogger_tag_mapping_command_id =
    { 0x9d3b7a21, 0x8e4c, 0x4f16, { 0xb2, 0x5d, 0x31, 0x67, 0xa8, 0x4f, 0x20, 0xc3 } };

static NSString * const kSearchKeychainService = @"com.andruce.foo-discogger.discogs";
static NSString * const kSearchConsumerKeyAccount = @"consumer-key";
static NSString * const kSearchConsumerSecretAccount = @"consumer-secret";
static NSString * const kSearchAccessTokenAccount = @"access-token";
static NSString * const kSearchAccessTokenSecretAccount = @"access-token-secret";
static NSString * const kSearchUserAgent =
    @"foo_discogger/1.0.22.3 (foobar2000 macOS; Apple Silicon)";

typedef void (^DiscogsSearchCompletion)(
    NSDictionary * _Nullable payload,
    NSHTTPURLResponse * _Nullable response,
    NSError * _Nullable error
);

// Kept as a category so the search feature uses the same public client entry
// point as release lookup without changing the already-tested OAuth code path.
@interface DiscogsAPIClient (DatabaseSearch)
+ (void)searchReleasesWithArtist:(NSString *)artist
                    releaseTitle:(NSString *)releaseTitle
                            page:(NSInteger)page
                         perPage:(NSInteger)perPage
                      completion:(DiscogsSearchCompletion)completion;
@end

static NSError *SearchError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"com.andruce.foo-discogger.database-search"
                               code:code
                           userInfo:@{ NSLocalizedDescriptionKey:
                               message ?: @"Discogs database search failed." }];
}

static NSString *SearchOAuthEncode(NSString *value) {
    NSMutableCharacterSet *allowed = [[NSCharacterSet alphanumericCharacterSet] mutableCopy];
    [allowed addCharactersInString:@"-._~"];
    return [value stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}

static NSString *SearchOAuthNonce(void) {
    uint8_t bytes[32];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(bytes), bytes) != errSecSuccess) {
        return [[NSUUID UUID] UUIDString].lowercaseString;
    }

    NSMutableString *nonce = [NSMutableString stringWithCapacity:sizeof(bytes) * 2];
    for (NSUInteger i = 0; i < sizeof(bytes); ++i) {
        [nonce appendFormat:@"%02x", bytes[i]];
    }
    return nonce;
}

static NSString *SearchOAuthHeader(NSString *consumerKey,
                                   NSString *consumerSecret,
                                   NSString *accessToken,
                                   NSString *accessSecret) {
    NSString *timestamp = [NSString stringWithFormat:@"%.0f", floor(NSDate.date.timeIntervalSince1970)];
    NSString *signature = [NSString stringWithFormat:@"%@&%@",
                           SearchOAuthEncode(consumerSecret),
                           SearchOAuthEncode(accessSecret ?: @"")];

    NSArray<NSString *> *parameters = @[
        [NSString stringWithFormat:@"oauth_consumer_key=\"%@\"", SearchOAuthEncode(consumerKey)],
        [NSString stringWithFormat:@"oauth_nonce=\"%@\"", SearchOAuthEncode(SearchOAuthNonce())],
        [NSString stringWithFormat:@"oauth_signature=\"%@\"", SearchOAuthEncode(signature)],
        @"oauth_signature_method=\"PLAINTEXT\"",
        [NSString stringWithFormat:@"oauth_timestamp=\"%@\"", timestamp],
        @"oauth_version=\"1.0\"",
        [NSString stringWithFormat:@"oauth_token=\"%@\"", SearchOAuthEncode(accessToken)]
    ];
    return [NSString stringWithFormat:@"OAuth %@", [parameters componentsJoinedByString:@", "]];
}

static NSString *SearchLoadKeychainValue(NSString *account, NSError **error) {
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kSearchKeychainService,
        (__bridge id)kSecAttrAccount: account,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne
    };

    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status == errSecItemNotFound) return nil;
    if (status != errSecSuccess) {
        NSString *detail = (__bridge_transfer NSString *)SecCopyErrorMessageString(status, NULL);
        if (error) *error = SearchError((NSInteger)status,
            [NSString stringWithFormat:@"Could not read Discogs credentials from Keychain: %@",
             detail ?: [NSString stringWithFormat:@"Security error %d", (int)status]]);
        return nil;
    }

    NSData *data = CFBridgingRelease(result);
    NSString *value = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (value == nil && error) {
        *error = SearchError(1, @"A stored Discogs credential could not be decoded.");
    }
    return value;
}

static NSString *SearchAPIErrorMessage(NSData *data, NSInteger statusCode) {
    if (data.length != 0) {
        id body = [NSJSONSerialization JSONObjectWithData:data
                                                   options:NSJSONReadingFragmentsAllowed
                                                     error:nil];
        if ([body isKindOfClass:[NSDictionary class]]) {
            id message = body[@"message"];
            if ([message isKindOfClass:[NSString class]] && [message length] != 0) {
                return [NSString stringWithFormat:@"Discogs API request failed: %@", message];
            }
        }
    }

    switch (statusCode) {
        case 401: return @"Discogs rejected the credentials or OAuth signature (HTTP 401).";
        case 403: return @"Discogs denied access to database search (HTTP 403).";
        case 429: return @"Discogs rate limit reached (HTTP 429). Wait before searching again.";
        default: return [NSString stringWithFormat:@"Discogs returned HTTP %ld.", (long)statusCode];
    }
}

@implementation DiscogsAPIClient (DatabaseSearch)

+ (void)searchReleasesWithArtist:(NSString *)artist
                    releaseTitle:(NSString *)releaseTitle
                            page:(NSInteger)page
                         perPage:(NSInteger)perPage
                      completion:(DiscogsSearchCompletion)completion {
    NSString *cleanArtist = [artist stringByTrimmingCharactersInSet:
                             NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *cleanTitle = [releaseTitle stringByTrimmingCharactersInSet:
                            NSCharacterSet.whitespaceAndNewlineCharacterSet];

    if (cleanArtist.length == 0 && cleanTitle.length == 0) {
        completion(nil, nil, SearchError(2, @"Enter an artist, a release title, or both."));
        return;
    }

    page = MAX((NSInteger)1, page);
    perPage = MIN((NSInteger)100, MAX((NSInteger)1, perPage));

    NSError *keychainError = nil;
    NSString *consumerKey = SearchLoadKeychainValue(kSearchConsumerKeyAccount, &keychainError);
    NSString *consumerSecret = SearchLoadKeychainValue(kSearchConsumerSecretAccount, &keychainError);
    NSString *accessToken = SearchLoadKeychainValue(kSearchAccessTokenAccount, &keychainError);
    NSString *accessSecret = SearchLoadKeychainValue(kSearchAccessTokenSecretAccount, &keychainError);

    if (keychainError != nil) {
        completion(nil, nil, keychainError);
        return;
    }
    if (consumerKey.length == 0 || consumerSecret.length == 0 ||
        accessToken.length == 0 || accessSecret.length == 0) {
        completion(nil, nil, SearchError(3,
            @"Connect your Discogs account first using Tagging → Discogger → Connect Discogs account..."));
        return;
    }

    NSURLComponents *components =
        [NSURLComponents componentsWithString:@"https://api.discogs.com/database/search"];
    NSMutableArray<NSURLQueryItem *> *queryItems = [NSMutableArray arrayWithObjects:
        [NSURLQueryItem queryItemWithName:@"type" value:@"release"],
        [NSURLQueryItem queryItemWithName:@"page" value:[NSString stringWithFormat:@"%ld", (long)page]],
        [NSURLQueryItem queryItemWithName:@"per_page" value:[NSString stringWithFormat:@"%ld", (long)perPage]],
        nil
    ];
    if (cleanArtist.length != 0) {
        [queryItems addObject:[NSURLQueryItem queryItemWithName:@"artist" value:cleanArtist]];
    }
    if (cleanTitle.length != 0) {
        [queryItems addObject:[NSURLQueryItem queryItemWithName:@"release_title" value:cleanTitle]];
    }
    components.queryItems = queryItems;

    NSURL *url = components.URL;
    if (url == nil) {
        completion(nil, nil, SearchError(4, @"Could not construct the Discogs search URL."));
        return;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url
                                                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                       timeoutInterval:30.0];
    request.HTTPMethod = @"GET";
    [request setValue:kSearchUserAgent forHTTPHeaderField:@"User-Agent"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [request setValue:SearchOAuthHeader(consumerKey, consumerSecret, accessToken, accessSecret)
   forHTTPHeaderField:@"Authorization"];

    NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    configuration.URLCache = nil;
    configuration.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration];
    NSURLSessionDataTask *task = [session dataTaskWithRequest:request
                                           completionHandler:^(NSData *data,
                                                               NSURLResponse *response,
                                                               NSError *transportError) {
        NSHTTPURLResponse *httpResponse =
            [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;

        if (transportError != nil) {
            completion(nil, httpResponse, SearchError(transportError.code,
                [NSString stringWithFormat:@"Network error contacting Discogs: %@",
                 transportError.localizedDescription]));
        } else if (httpResponse == nil) {
            completion(nil, nil, SearchError(5, @"Discogs returned no HTTP response."));
        } else if (httpResponse.statusCode < 200 || httpResponse.statusCode >= 300) {
            completion(nil, httpResponse,
                       SearchError(httpResponse.statusCode,
                                   SearchAPIErrorMessage(data, httpResponse.statusCode)));
        } else {
            NSError *jsonError = nil;
            id payload = [NSJSONSerialization JSONObjectWithData:data ?: [NSData data]
                                                          options:0
                                                            error:&jsonError];
            if (jsonError != nil || ![payload isKindOfClass:[NSDictionary class]]) {
                completion(nil, httpResponse, SearchError(6,
                    jsonError.localizedDescription ?: @"Discogs search response was not a JSON object."));
            } else {
                NSDictionary *dictionary = (NSDictionary *)payload;
                if (![dictionary[@"results"] isKindOfClass:[NSArray class]] ||
                    ![dictionary[@"pagination"] isKindOfClass:[NSDictionary class]]) {
                    completion(nil, httpResponse, SearchError(7,
                        @"Discogs returned an unexpected database-search response."));
                } else {
                    completion(dictionary, httpResponse, nil);
                }
            }
        }
        [session finishTasksAndInvalidate];
    }];
    [task resume];
}

@end

static NSString *SearchString(id value, NSString *fallback) {
    if ([value isKindOfClass:[NSString class]] && [value length] != 0) return value;
    if ([value respondsToSelector:@selector(stringValue)]) {
        NSString *stringValue = [value stringValue];
        if (stringValue.length != 0) return stringValue;
    }
    return fallback;
}

static NSString *SearchJoinValues(id values, NSString *dictionaryKey) {
    if (![values isKindOfClass:[NSArray class]]) return @"";
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (id value in (NSArray *)values) {
        NSString *part = nil;
        if ([value isKindOfClass:[NSString class]]) {
            part = value;
        } else if ([value isKindOfClass:[NSDictionary class]] && dictionaryKey.length != 0) {
            part = SearchString(value[dictionaryKey], @"");
        }
        if (part.length != 0) [parts addObject:part];
    }
    return [parts componentsJoinedByString:@", "];
}

@class DiscogsSearchWindowController;
static NSMutableArray<DiscogsSearchWindowController *> *g_discogsSearchWindows = nil;

@interface DiscogsSearchWindowController : NSObject <NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate>
- (instancetype)initWithSelectionHandler:(void (^)(NSString *releaseID))selectionHandler;
- (void)showWindow;
- (BOOL)isWindowClosed;
- (void)closeForComponentUnload;
@end

@implementation DiscogsSearchWindowController {
    NSWindow *_window;
    NSTextField *_artistField;
    NSTextField *_releaseTitleField;
    NSTableView *_tableView;
    NSTextField *_statusLabel;
    NSTextField *_pageLabel;
    NSButton *_searchButton;
    NSButton *_previousButton;
    NSButton *_nextButton;
    NSButton *_fetchButton;
    NSArray<NSDictionary *> *_results;
    NSInteger _page;
    NSInteger _pages;
    NSInteger _totalItems;
    BOOL _loading;
    BOOL _windowClosed;
    BOOL _componentShuttingDown;
    BOOL _callbacksDetached;
    void (^_selectionHandler)(NSString *releaseID);
}

- (instancetype)initWithSelectionHandler:(void (^)(NSString *releaseID))selectionHandler {
    self = [super init];
    if (self == nil) return nil;

    _selectionHandler = [selectionHandler copy];
    _results = @[];
    _page = 1;
    _pages = 0;
    _totalItems = 0;

    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1000, 600)
                                          styleMask:(NSWindowStyleMaskTitled |
                                                     NSWindowStyleMaskClosable |
                                                     NSWindowStyleMaskMiniaturizable |
                                                     NSWindowStyleMaskResizable)
                                            backing:NSBackingStoreBuffered
                                              defer:NO];

    // NSWindow defaults to releasedWhenClosed = YES. Under ARC this can
    // over-release a window that is also retained by this controller's
    // strong _window ivar. Keep ownership with the controller instead.
    _window.releasedWhenClosed = NO;

    _window.title = @"Search Discogs Database";
    _window.minSize = NSMakeSize(820, 480);
    _window.delegate = self;

    NSView *content = _window.contentView;

    NSTextField *artistLabel = [NSTextField labelWithString:@"Artist"];
    artistLabel.frame = NSMakeRect(20, 560, 55, 22);
    artistLabel.autoresizingMask = NSViewMinYMargin;
    [content addSubview:artistLabel];

    _artistField = [[NSTextField alloc] initWithFrame:NSMakeRect(72, 556, 260, 26)];
    _artistField.placeholderString = @"Artist name";
    _artistField.autoresizingMask = NSViewMinYMargin;
    [content addSubview:_artistField];

    NSTextField *titleLabel = [NSTextField labelWithString:@"Release title"];
    titleLabel.frame = NSMakeRect(350, 560, 90, 22);
    titleLabel.autoresizingMask = NSViewMinYMargin;
    [content addSubview:titleLabel];

    _releaseTitleField = [[NSTextField alloc] initWithFrame:NSMakeRect(442, 556, 370, 26)];
    _releaseTitleField.placeholderString = @"Album or single title";
    _releaseTitleField.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    [content addSubview:_releaseTitleField];

    _searchButton = [NSButton buttonWithTitle:@"Search"
                                        target:self
                                        action:@selector(searchButtonPressed:)];
    _searchButton.frame = NSMakeRect(832, 553, 145, 32);
    _searchButton.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin;
    [content addSubview:_searchButton];

    NSScrollView *scrollView = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 82, 960, 455)];
    scrollView.hasVerticalScroller = YES;
    scrollView.hasHorizontalScroller = NO;
    scrollView.autohidesScrollers = YES;
    scrollView.borderType = NSBezelBorder;
    scrollView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    scrollView.autoresizesSubviews = YES;

    _tableView = [[NSTableView alloc] initWithFrame:scrollView.bounds];
    _tableView.usesAlternatingRowBackgroundColors = YES;
    _tableView.rowHeight = 25.0;
    _tableView.autoresizingMask = NSViewWidthSizable;
    _tableView.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
    _tableView.allowsEmptySelection = YES;
    _tableView.allowsMultipleSelection = NO;
    _tableView.dataSource = self;
    _tableView.delegate = self;

    NSArray<NSDictionary *> *columns = @[
        @{@"id": @"title", @"title": @"Release", @"width": @430},
        @{@"id": @"year", @"title": @"Year", @"width": @65},
        @{@"id": @"country", @"title": @"Country", @"width": @115},
        @{@"id": @"format", @"title": @"Format", @"width": @165},
        @{@"id": @"label", @"title": @"Label / Catalog No.", @"width": @185}
    ];
    for (NSDictionary *definition in columns) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:definition[@"id"]];
        column.title = definition[@"title"];
        column.width = [definition[@"width"] doubleValue];
        column.minWidth = 55;
        [_tableView addTableColumn:column];
    }

    scrollView.documentView = _tableView;
    [content addSubview:scrollView];

    _statusLabel = [NSTextField labelWithString:@"Enter an artist, release title, or both, then search."];
    _statusLabel.frame = NSMakeRect(20, 39, 520, 24);
    _statusLabel.autoresizingMask = NSViewMaxYMargin;
    [content addSubview:_statusLabel];

    _previousButton = [NSButton buttonWithTitle:@"Previous"
                                          target:self
                                          action:@selector(previousPagePressed:)];
    _previousButton.frame = NSMakeRect(580, 34, 90, 32);
    _previousButton.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    _previousButton.enabled = NO;
    [content addSubview:_previousButton];

    _pageLabel = [NSTextField labelWithString:@"Page —"];
    _pageLabel.alignment = NSTextAlignmentCenter;
    _pageLabel.frame = NSMakeRect(675, 39, 105, 22);
    _pageLabel.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    [content addSubview:_pageLabel];

    _nextButton = [NSButton buttonWithTitle:@"Next"
                                      target:self
                                      action:@selector(nextPagePressed:)];
    _nextButton.frame = NSMakeRect(785, 34, 75, 32);
    _nextButton.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    _nextButton.enabled = NO;
    [content addSubview:_nextButton];

    _fetchButton = [NSButton buttonWithTitle:@"Fetch selected"
                                       target:self
                                       action:@selector(fetchSelectedPressed:)];
    _fetchButton.frame = NSMakeRect(870, 34, 110, 32);
    _fetchButton.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    _fetchButton.enabled = NO;
    [content addSubview:_fetchButton];

    return self;
}

- (void)showWindow {
    [_window center];
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [_artistField becomeFirstResponder];
}

- (void)searchButtonPressed:(id)sender {
    _page = 1;
    [self loadPage:_page];
}

- (void)previousPagePressed:(id)sender {
    if (!_loading && _page > 1) [self loadPage:_page - 1];
}

- (void)nextPagePressed:(id)sender {
    if (!_loading && _page < _pages) [self loadPage:_page + 1];
}

- (void)loadPage:(NSInteger)page {
    if (_loading) return;

    NSString *artist = [_artistField.stringValue copy];
    NSString *title = [_releaseTitleField.stringValue copy];
    if (artist.length == 0 && title.length == 0) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"Enter a search term";
        alert.informativeText = @"Enter an artist, a release title, or both.";
        [alert addButtonWithTitle:@"OK"];
        [alert runModal];
        return;
    }

    _loading = YES;
    _searchButton.enabled = NO;
    _previousButton.enabled = NO;
    _nextButton.enabled = NO;
    _fetchButton.enabled = NO;
    _statusLabel.stringValue = [NSString stringWithFormat:@"Searching page %ld…", (long)page];

    [DiscogsAPIClient searchReleasesWithArtist:artist
                                  releaseTitle:title
                                          page:page
                                       perPage:25
                                    completion:^(NSDictionary *payload,
                                                 NSHTTPURLResponse *response,
                                                 NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            // A request may finish after the user closes the window. Do not
            // touch any of its AppKit controls once the window lifecycle ends.
            if (self->_windowClosed || self->_componentShuttingDown) return;

            self->_loading = NO;
            self->_searchButton.enabled = YES;

            if (error != nil) {
                self->_results = @[];
                [self->_tableView reloadData];
                self->_page = 1;
                self->_pages = 0;
                self->_totalItems = 0;
                self->_statusLabel.stringValue = error.localizedDescription;
                self->_pageLabel.stringValue = @"Page —";
                self->_previousButton.enabled = NO;
                self->_nextButton.enabled = NO;
                self->_fetchButton.enabled = NO;
                return;
            }

            NSDictionary *pagination = payload[@"pagination"];
            id rawResults = payload[@"results"];
            self->_results = [rawResults isKindOfClass:[NSArray class]] ? rawResults : @[];
            self->_page = MAX((NSInteger)1, [pagination[@"page"] integerValue]);
            self->_pages = MAX((NSInteger)0, [pagination[@"pages"] integerValue]);
            self->_totalItems = MAX((NSInteger)0, [pagination[@"items"] integerValue]);

            [self->_tableView reloadData];
            [self->_tableView deselectAll:nil];
            self->_fetchButton.enabled = NO;
            self->_previousButton.enabled = self->_page > 1;
            self->_nextButton.enabled = self->_page < self->_pages;

            if (self->_results.count == 0) {
                self->_statusLabel.stringValue = @"No matching releases found.";
                self->_pageLabel.stringValue = @"Page —";
            } else {
                self->_statusLabel.stringValue = [NSString stringWithFormat:
                    @"%ld matching releases", (long)self->_totalItems];
                self->_pageLabel.stringValue = [NSString stringWithFormat:
                    @"Page %ld of %ld", (long)self->_page, (long)self->_pages];
            }
        });
    }];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    return (NSInteger)_results.count;
}

- (NSView *)tableView:(NSTableView *)tableView
   viewForTableColumn:(NSTableColumn *)tableColumn
                  row:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)_results.count) return nil;
    NSDictionary *result = _results[(NSUInteger)row];
    NSString *identifier = tableColumn.identifier;
    NSString *value = @"";

    if ([identifier isEqualToString:@"title"]) {
        value = SearchString(result[@"title"], @"(untitled release)");
    } else if ([identifier isEqualToString:@"year"]) {
        value = SearchString(result[@"year"], @"—");
    } else if ([identifier isEqualToString:@"country"]) {
        value = SearchString(result[@"country"], @"—");
    } else if ([identifier isEqualToString:@"format"]) {
        value = SearchJoinValues(result[@"format"], nil);
        if (value.length == 0) value = @"—";
    } else if ([identifier isEqualToString:@"label"]) {
        NSString *labels = SearchJoinValues(result[@"label"], @"name");
        NSString *catalog = SearchString(result[@"catno"], @"");
        if (labels.length != 0 && catalog.length != 0) {
            value = [NSString stringWithFormat:@"%@ · %@", labels, catalog];
        } else if (labels.length != 0) {
            value = labels;
        } else {
            value = catalog.length != 0 ? catalog : @"—";
        }
    }

    NSTableCellView *cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, tableColumn.width, 25)];
    cell.identifier = identifier;
    NSTextField *textField = [NSTextField labelWithString:value];
    textField.frame = NSMakeRect(6, 2, MAX(20.0, tableColumn.width - 12.0), 21);
    textField.lineBreakMode = NSLineBreakByTruncatingTail;
    textField.toolTip = value;
    cell.textField = textField;
    [cell addSubview:textField];
    return cell;
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    NSInteger selectedRow = _tableView.selectedRow;
    _fetchButton.enabled = !_loading && selectedRow >= 0 &&
                           selectedRow < (NSInteger)_results.count;
}

- (void)fetchSelectedPressed:(id)sender {
    NSInteger row = _tableView.selectedRow;
    if (row < 0 || row >= (NSInteger)_results.count) return;

    NSDictionary *result = _results[(NSUInteger)row];
    NSString *releaseID = SearchString(result[@"id"], @"");
    if (releaseID.length == 0) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"Release ID unavailable";
        alert.informativeText = @"Discogs did not provide an ID for this search result.";
        [alert addButtonWithTitle:@"OK"];
        [alert runModal];
        return;
    }

    __attribute__((objc_precise_lifetime))
    DiscogsSearchWindowController *keepAlive = self;
    void (^handler)(NSString *) = [_selectionHandler copy];
    [_window close];
    if (handler != nil) handler(releaseID);
    (void)keepAlive;
}

- (BOOL)isWindowClosed {
    return _windowClosed;
}

- (void)detachWindowCallbacks {
    // windowWillClose: and component cleanup can both reach this method.
    // AppKit may already have torn down the window tree on the later call.
    if (_callbacksDetached) return;
    _callbacksDetached = YES;

    _window.delegate = nil;
    _tableView.delegate = nil;
    _tableView.dataSource = nil;

    _searchButton.target = nil;
    _previousButton.target = nil;
    _nextButton.target = nil;
    _fetchButton.target = nil;
}

- (void)closeForComponentUnload {
    // Do not mutate the controller registry from inside AppKit's delegate
    // callback. The shutdown loop removes registry ownership first and holds
    // this controller strongly until all window teardown is complete.
    __attribute__((objc_precise_lifetime))
    DiscogsSearchWindowController *keepAlive = self;

    _componentShuttingDown = YES;
    if (!_windowClosed) [self detachWindowCallbacks];

    NSWindow *window = _window;
    if (window != nil && !_windowClosed) {
        [window orderOut:nil];
        [window close];
    }
    _windowClosed = YES;

    // Release the window tree only after close has returned.
    _window = nil;
    _tableView = nil;
    _artistField = nil;
    _releaseTitleField = nil;
    _statusLabel = nil;
    _pageLabel = nil;
    _searchButton = nil;
    _previousButton = nil;
    _nextButton = nil;
    _fetchButton = nil;
    _results = @[];
    _selectionHandler = nil;
    (void)keepAlive;
}

- (void)windowWillClose:(NSNotification *)notification {
    // AppKit calls this while NSWindow is still processing close. Keep the
    // controller in the registry and defer destruction to a safe later point.
    __attribute__((objc_precise_lifetime))
    DiscogsSearchWindowController *keepAlive = self;

    _windowClosed = YES;
    [self detachWindowCallbacks];
    _results = @[];
    _selectionHandler = nil;
    (void)keepAlive;
}

@end

struct SelectedAudioFileMetadata {
    metadb_handle_ptr handle;
    discogger::model::AudioTrackMetadata matching;
    std::string title;
    std::string artist;
    discogger::model::ExistingTagValues existing_tags;
};

static NSString *TrackDisplayString(const std::string& value, NSString *fallback) {
    NSString *string = [NSString stringWithUTF8String:value.c_str()];
    return string.length != 0 ? string : fallback;
}

static NSString *TrackDurationString(double seconds) {
    if (!std::isfinite(seconds) || seconds < 0.0) return @"—";
    const NSInteger rounded = (NSInteger)std::llround(seconds);
    return [NSString stringWithFormat:@"%ld:%02ld",
            (long)(rounded / 60), (long)(rounded % 60)];
}

static NSString *TrackAssignmentTitle(
    const discogger::model::Disc& disc,
    const discogger::model::NormalizedTrack& track) {
    NSString *position = TrackDisplayString(
        track.canonical_position,
        [NSString stringWithFormat:@"%lu", (unsigned long)track.disc_track_number]);
    NSString *title = TrackDisplayString(track.title, @"(untitled)");
    NSString *duration = track.duration_seconds >= 0
        ? TrackDurationString(track.duration_seconds) : @"";
    NSString *suffix = duration.length != 0
        ? [NSString stringWithFormat:@" (%@)", duration] : @"";
    return [NSString stringWithFormat:@"Disc %lu · %@ — %@%@",
            (unsigned long)disc.disc_number, position, title, suffix];
}

static NSString *TrackMatchDiagnostics(
    const discogger::model::TrackMatchResult& match) {
    NSString *status = @"Automatic match not confirmed";
    switch (match.status) {
        case discogger::model::TrackMatchStatus::success:
            status = @"Automatic match confirmed";
            break;
        case discogger::model::TrackMatchStatus::assumed:
            status = @"Sequential order assumed — review required";
            break;
        case discogger::model::TrackMatchStatus::not_applicable:
            status = @"Matching not applicable";
            break;
        case discogger::model::TrackMatchStatus::failure:
            status = @"Matching failed — review required";
            break;
    }

    NSString *method = @"No matching method";
    switch (match.method) {
        case discogger::model::TrackMatchMethod::duration:
            method = @"Duration";
            break;
        case discogger::model::TrackMatchMethod::metadata_numbers:
            method = @"DISCNUMBER / TRACKNUMBER";
            break;
        case discogger::model::TrackMatchMethod::duration_and_numbers:
            method = @"Duration and file numbering";
            break;
        case discogger::model::TrackMatchMethod::sequential_assumption:
            method = @"Sequential assumption";
            break;
        case discogger::model::TrackMatchMethod::none:
            break;
    }

    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObject:
        [NSString stringWithFormat:@"Initial suggestion: %@\nMatching method: %@", status, method]];
    for (const auto& diagnostic : match.diagnostics) {
        NSString *message = [NSString stringWithUTF8String:diagnostic.c_str()];
        if (message.length != 0) [lines addObject:message];
    }
    if (match.used_sequential_fallback) {
        [lines addObject:@"The initial sequential assignment is only a suggestion. Review every row before confirming."];
    }
    return [lines componentsJoinedByString:@"\n\n"];
}

@class DiscogsTrackMatchWindowController;
static NSMutableArray<DiscogsTrackMatchWindowController *> *g_discogsTrackMatchWindows = nil;

@interface DiscogsTrackMatchWindowController :
    NSObject <NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate>
- (instancetype)initWithReleaseTitle:(NSString *)releaseTitle
                       releaseSummary:(NSString *)releaseSummary
                                files:(const std::vector<SelectedAudioFileMetadata>&)files
                           normalized:(const discogger::model::TrackNormalizationResult&)normalized
                                match:(const discogger::model::TrackMatchResult&)match
                         acceptedBlock:(void (^)(NSString *mappingSummary,
                             std::vector<discogger::model::TrackMapping> mappings))acceptedBlock;
- (void)showWindow;
- (BOOL)isWindowClosed;
- (void)closeForComponentUnload;
@end

@implementation DiscogsTrackMatchWindowController {
    NSWindow *_window;
    NSTableView *_tableView;
    NSTextView *_summaryTextView;
    NSTextField *_statusLabel;
    NSButton *_resetButton;
    NSButton *_cancelButton;
    NSButton *_confirmButton;
    std::vector<SelectedAudioFileMetadata> _files;
    discogger::model::TrackNormalizationResult _normalized;
    discogger::model::TrackMatchResult _initialMatch;
    std::vector<std::pair<std::size_t, std::size_t>> _trackReferences;
    std::vector<discogger::model::TrackMapping> _mappings;
    void (^_acceptedBlock)(NSString *mappingSummary,
        std::vector<discogger::model::TrackMapping> mappings);
    BOOL _windowClosed;
    BOOL _callbacksDetached;
    BOOL _componentShuttingDown;
}

- (instancetype)initWithReleaseTitle:(NSString *)releaseTitle
                       releaseSummary:(NSString *)releaseSummary
                                files:(const std::vector<SelectedAudioFileMetadata>&)files
                           normalized:(const discogger::model::TrackNormalizationResult&)normalized
                                match:(const discogger::model::TrackMatchResult&)match
                         acceptedBlock:(void (^)(NSString *mappingSummary,
                             std::vector<discogger::model::TrackMapping> mappings))acceptedBlock {
    self = [super init];
    if (self == nil) return nil;

    _files = files;
    _normalized = normalized;
    _initialMatch = match;
    _acceptedBlock = [acceptedBlock copy];

    for (std::size_t discIndex = 0; discIndex < _normalized.discs.size(); ++discIndex) {
        const auto& disc = _normalized.discs[discIndex];
        for (std::size_t trackIndex = 0; trackIndex < disc.tracks.size(); ++trackIndex) {
            _trackReferences.emplace_back(discIndex, trackIndex);
        }
    }

    _mappings.resize(_files.size());
    for (std::size_t fileIndex = 0; fileIndex < _files.size(); ++fileIndex) {
        _mappings[fileIndex] = {fileIndex, 0, 0, false};
    }
    for (const auto& mapping : _initialMatch.mappings) {
        if (mapping.file_index < _mappings.size() &&
            mapping.disc_index < _normalized.discs.size() &&
            mapping.track_index < _normalized.discs[mapping.disc_index].tracks.size()) {
            _mappings[mapping.file_index] = mapping;
        }
    }

    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1180, 700)
                                          styleMask:(NSWindowStyleMaskTitled |
                                                     NSWindowStyleMaskClosable |
                                                     NSWindowStyleMaskMiniaturizable |
                                                     NSWindowStyleMaskResizable)
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.releasedWhenClosed = NO;
    _window.title = [NSString stringWithFormat:@"Review track matching — %@",
                     releaseTitle.length != 0 ? releaseTitle : @"Discogs release"];
    _window.minSize = NSMakeSize(900, 540);
    _window.delegate = self;

    NSView *content = _window.contentView;

    NSTextField *heading = [NSTextField labelWithString:
        @"Review the file-to-track assignments. Choose a different Discogs track in any row to correct the suggestion."];
    heading.frame = NSMakeRect(20, 665, 1140, 22);
    heading.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    [content addSubview:heading];

    NSScrollView *summaryScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 540, 1140, 112)];
    summaryScroll.hasVerticalScroller = YES;
    summaryScroll.hasHorizontalScroller = NO;
    summaryScroll.autohidesScrollers = YES;
    summaryScroll.borderType = NSBezelBorder;
    summaryScroll.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    _summaryTextView = [[NSTextView alloc] initWithFrame:summaryScroll.bounds];
    _summaryTextView.editable = NO;
    _summaryTextView.selectable = YES;
    _summaryTextView.richText = NO;
    _summaryTextView.font = [NSFont systemFontOfSize:12.0];
    _summaryTextView.textContainerInset = NSMakeSize(8.0, 6.0);
    _summaryTextView.string = [NSString stringWithFormat:@"%@\n\n%@",
                               releaseSummary ?: @"Discogs release",
                               TrackMatchDiagnostics(_initialMatch)];
    summaryScroll.documentView = _summaryTextView;
    [content addSubview:summaryScroll];

    NSScrollView *tableScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 85, 1140, 440)];
    tableScroll.hasVerticalScroller = YES;
    tableScroll.hasHorizontalScroller = YES;
    tableScroll.autohidesScrollers = YES;
    tableScroll.borderType = NSBezelBorder;
    tableScroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    _tableView = [[NSTableView alloc] initWithFrame:tableScroll.bounds];
    _tableView.usesAlternatingRowBackgroundColors = YES;
    _tableView.rowHeight = 34.0;
    _tableView.allowsEmptySelection = YES;
    _tableView.allowsMultipleSelection = NO;
    _tableView.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
    _tableView.dataSource = self;
    _tableView.delegate = self;

    NSArray<NSDictionary *> *columns = @[
        @{@"id": @"file", @"title": @"Selected file (title · artist)", @"width": @380},
        @{@"id": @"source", @"title": @"File metadata", @"width": @260},
        @{@"id": @"target", @"title": @"Assigned Discogs track", @"width": @500}
    ];
    for (NSDictionary *definition in columns) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:definition[@"id"]];
        column.title = definition[@"title"];
        column.width = [definition[@"width"] doubleValue];
        column.minWidth = 130.0;
        [_tableView addTableColumn:column];
    }

    tableScroll.documentView = _tableView;
    [content addSubview:tableScroll];

    _statusLabel = [NSTextField labelWithString:@""];
    _statusLabel.frame = NSMakeRect(20, 34, 670, 22);
    _statusLabel.autoresizingMask = NSViewMaxYMargin | NSViewWidthSizable;
    [content addSubview:_statusLabel];

    _resetButton = [NSButton buttonWithTitle:@"Reset suggestion"
                                       target:self
                                       action:@selector(resetSuggestionPressed:)];
    _resetButton.frame = NSMakeRect(720, 29, 170, 32);
    _resetButton.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    [content addSubview:_resetButton];

    _cancelButton = [NSButton buttonWithTitle:@"Cancel"
                                        target:self
                                        action:@selector(cancelPressed:)];
    _cancelButton.frame = NSMakeRect(900, 29, 100, 32);
    _cancelButton.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    [content addSubview:_cancelButton];

    _confirmButton = [NSButton buttonWithTitle:@"Confirm mapping"
                                         target:self
                                         action:@selector(confirmPressed:)];
    _confirmButton.frame = NSMakeRect(1010, 29, 150, 32);
    _confirmButton.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    _confirmButton.keyEquivalent = @"\r";
    [content addSubview:_confirmButton];

    [self updateAssignmentStatus];
    return self;
}

- (void)showWindow {
    [_window center];
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    return (NSInteger)_files.size();
}

- (NSView *)tableView:(NSTableView *)tableView
   viewForTableColumn:(NSTableColumn *)tableColumn
                  row:(NSInteger)row {
    if (row < 0 || (std::size_t)row >= _files.size()) return nil;

    NSString *identifier = tableColumn.identifier;
    if ([identifier isEqualToString:@"target"]) {
        NSPopUpButton *popup = [[NSPopUpButton alloc]
            initWithFrame:NSMakeRect(5, 2, MAX(100.0, tableColumn.width - 10.0), 29.0)
                pullsDown:NO];
        [popup addItemWithTitle:@"— Unassigned —"];
        popup.menu.itemArray.lastObject.tag = 0;

        for (std::size_t flatIndex = 0; flatIndex < _trackReferences.size(); ++flatIndex) {
            const auto reference = _trackReferences[flatIndex];
            const auto& disc = _normalized.discs[reference.first];
            const auto& track = disc.tracks[reference.second];
            [popup addItemWithTitle:TrackAssignmentTitle(disc, track)];
            popup.menu.itemArray.lastObject.tag = (NSInteger)(flatIndex + 1);
        }

        const auto& mapping = _mappings[(std::size_t)row];
        NSInteger selectedTag = 0;
        if (mapping.enabled) {
            for (std::size_t flatIndex = 0; flatIndex < _trackReferences.size(); ++flatIndex) {
                if (_trackReferences[flatIndex].first == mapping.disc_index &&
                    _trackReferences[flatIndex].second == mapping.track_index) {
                    selectedTag = (NSInteger)(flatIndex + 1);
                    break;
                }
            }
        }
        [popup selectItemWithTag:selectedTag];
        popup.tag = row;
        popup.target = self;
        popup.action = @selector(trackChoiceChanged:);
        return popup;
    }

    NSTableCellView *cell = [[NSTableCellView alloc]
        initWithFrame:NSMakeRect(0, 0, tableColumn.width, 34)];
    cell.identifier = identifier;
    NSString *value = @"";

    const auto& file = _files[(std::size_t)row];
    if ([identifier isEqualToString:@"file"]) {
        NSString *title = TrackDisplayString(file.title,
            [NSString stringWithFormat:@"Selected file %02ld", (long)(row + 1)]);
        NSString *artist = TrackDisplayString(file.artist, @"");
        value = artist.length != 0
            ? [NSString stringWithFormat:@"%@ — %@", title, artist] : title;
    } else if ([identifier isEqualToString:@"source"]) {
        NSString *disc = file.matching.disc_number.empty()
            ? @"—" : [NSString stringWithUTF8String:file.matching.disc_number.c_str()];
        NSString *track = file.matching.track_number.empty()
            ? @"—" : [NSString stringWithUTF8String:file.matching.track_number.c_str()];
        value = [NSString stringWithFormat:@"Disc %@ · Track %@ · %@",
                 disc, track, TrackDurationString(file.matching.duration_seconds)];
    }

    NSTextField *textField = [NSTextField labelWithString:value];
    textField.frame = NSMakeRect(7, 5, MAX(40.0, tableColumn.width - 14.0), 24);
    textField.lineBreakMode = NSLineBreakByTruncatingTail;
    textField.toolTip = value;
    cell.textField = textField;
    [cell addSubview:textField];
    return cell;
}

- (void)trackChoiceChanged:(NSPopUpButton *)sender {
    NSInteger row = sender.tag;
    if (row < 0 || (std::size_t)row >= _mappings.size()) return;

    NSInteger selectedTag = sender.selectedItem.tag;
    discogger::model::TrackMapping updated = {
        (std::size_t)row, 0, 0, false
    };

    if (selectedTag > 0) {
        const std::size_t flatIndex = (std::size_t)(selectedTag - 1);
        if (flatIndex >= _trackReferences.size()) return;
        const auto reference = _trackReferences[flatIndex];

        for (std::size_t other = 0; other < _mappings.size(); ++other) {
            if (other == (std::size_t)row || !_mappings[other].enabled) continue;
            if (_mappings[other].disc_index == reference.first &&
                _mappings[other].track_index == reference.second) {
                NSAlert *alert = [[NSAlert alloc] init];
                alert.alertStyle = NSAlertStyleWarning;
                alert.messageText = @"Track already assigned";
                alert.informativeText = @"Each Discogs track can be assigned to only one selected file. Choose a different track or clear the other assignment first.";
                [alert addButtonWithTitle:@"OK"];
                [alert runModal];
                [_tableView reloadData];
                return;
            }
        }

        updated.disc_index = reference.first;
        updated.track_index = reference.second;
        updated.enabled = true;
    }

    _mappings[(std::size_t)row] = updated;
    [self updateAssignmentStatus];
    [_tableView reloadData];
}

- (void)updateAssignmentStatus {
    std::vector<bool> used(_trackReferences.size(), false);
    BOOL complete = !_files.empty();
    BOOL duplicate = NO;

    for (const auto& mapping : _mappings) {
        if (!mapping.enabled) {
            complete = NO;
            continue;
        }

        std::size_t flatIndex = _trackReferences.size();
        for (std::size_t i = 0; i < _trackReferences.size(); ++i) {
            if (_trackReferences[i].first == mapping.disc_index &&
                _trackReferences[i].second == mapping.track_index) {
                flatIndex = i;
                break;
            }
        }
        if (flatIndex == _trackReferences.size()) {
            complete = NO;
        } else if (used[flatIndex]) {
            duplicate = YES;
            complete = NO;
        } else {
            used[flatIndex] = true;
        }
    }

    _confirmButton.enabled = complete && !duplicate;
    if (complete && !duplicate) {
        _statusLabel.stringValue =
            @"All selected files have unique assignments. No tags have been written.";
    } else if (duplicate) {
        _statusLabel.stringValue = @"Resolve duplicate track assignments before confirming.";
    } else {
        _statusLabel.stringValue = @"Assign every selected file to a different Discogs track.";
    }
}

- (void)resetSuggestionPressed:(id)sender {
    for (std::size_t i = 0; i < _mappings.size(); ++i) {
        _mappings[i] = {i, 0, 0, false};
    }
    for (const auto& mapping : _initialMatch.mappings) {
        if (mapping.file_index < _mappings.size() &&
            mapping.disc_index < _normalized.discs.size() &&
            mapping.track_index < _normalized.discs[mapping.disc_index].tracks.size()) {
            _mappings[mapping.file_index] = mapping;
        }
    }
    [self updateAssignmentStatus];
    [_tableView reloadData];
}

- (void)cancelPressed:(id)sender {
    [_window close];
}

- (void)confirmPressed:(id)sender {
    if (!_confirmButton.enabled) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleWarning;
        alert.messageText = @"Track mapping is incomplete";
        alert.informativeText = @"Assign every selected file to a different Discogs track before confirming.";
        [alert addButtonWithTitle:@"OK"];
        [alert runModal];
        return;
    }

    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (std::size_t i = 0; i < _mappings.size(); ++i) {
        const auto& mapping = _mappings[i];
        const auto& file = _files[i];
        const auto& disc = _normalized.discs[mapping.disc_index];
        const auto& track = disc.tracks[mapping.track_index];
        NSString *fileTitle = TrackDisplayString(file.title,
            [NSString stringWithFormat:@"Selected file %02lu", (unsigned long)(i + 1)]);
        [lines addObject:[NSString stringWithFormat:@"%@ → %@",
                          fileTitle, TrackAssignmentTitle(disc, track)]];
    }

    NSString *summary = [lines componentsJoinedByString:@"\n"];
    void (^handler)(NSString *, std::vector<discogger::model::TrackMapping>) =
        [_acceptedBlock copy];
    std::vector<discogger::model::TrackMapping> confirmedMappings = _mappings;
    __attribute__((objc_precise_lifetime))
    DiscogsTrackMatchWindowController *keepAlive = self;
    [_window close];
    if (handler != nil) handler(summary, std::move(confirmedMappings));
    (void)keepAlive;
}

- (BOOL)isWindowClosed {
    return _windowClosed;
}

- (void)detachWindowCallbacks {
    if (_callbacksDetached) return;
    _callbacksDetached = YES;
    _window.delegate = nil;
    _tableView.delegate = nil;
    _tableView.dataSource = nil;
    _resetButton.target = nil;
    _cancelButton.target = nil;
    _confirmButton.target = nil;
}

- (void)closeForComponentUnload {
    __attribute__((objc_precise_lifetime))
    DiscogsTrackMatchWindowController *keepAlive = self;
    _componentShuttingDown = YES;
    if (!_windowClosed) [self detachWindowCallbacks];

    NSWindow *window = _window;
    if (window != nil && !_windowClosed) {
        [window orderOut:nil];
        [window close];
    }
    _windowClosed = YES;
    _window = nil;
    _tableView = nil;
    _summaryTextView = nil;
    _statusLabel = nil;
    _resetButton = nil;
    _cancelButton = nil;
    _confirmButton = nil;
    _files.clear();
    _normalized = {};
    _initialMatch = {};
    _trackReferences.clear();
    _mappings.clear();
    _acceptedBlock = nil;
    (void)keepAlive;
}

- (void)windowWillClose:(NSNotification *)notification {
    __attribute__((objc_precise_lifetime))
    DiscogsTrackMatchWindowController *keepAlive = self;
    _windowClosed = YES;
    [self detachWindowCallbacks];
    _acceptedBlock = nil;
    (void)keepAlive;
}

@end

static void PruneClosedTrackMatchWindows(void) {
    for (NSInteger i = (NSInteger)g_discogsTrackMatchWindows.count - 1; i >= 0; --i) {
        DiscogsTrackMatchWindowController *controller =
            g_discogsTrackMatchWindows[(NSUInteger)i];
        if (controller.isWindowClosed) {
            [g_discogsTrackMatchWindows removeObjectAtIndex:(NSUInteger)i];
        }
    }
}

static NSString *TagPreviewValuesText(
    const std::vector<std::string>& values) {
    if (values.empty()) return @"—";
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (const auto& value : values) {
        NSString *part = [NSString stringWithUTF8String:value.c_str()];
        if (part.length != 0) [parts addObject:part];
    }
    return parts.count != 0 ? [parts componentsJoinedByString:@" ; "] : @"—";
}

static NSString *TagPreviewActionTitle(
    const discogger::model::TagPreviewRow& row) {
    using discogger::model::TagPreviewAction;
    switch (row.action) {
        case TagPreviewAction::add: return @"Add when applied";
        case TagPreviewAction::update: return @"Update when applied";
        case TagPreviewAction::keep_existing:
            if (row.proposed_values.empty()) return @"Keep existing (no generated value)";
            if (row.existing_values.empty()) return @"Skip (update-only)";
            return @"Keep existing (updates disabled)";
        case TagPreviewAction::unchanged: return @"Unchanged";
    }
    return @"—";
}

static NSString * const kTagMappingsDefaultsKey =
    @"com.andruce.foo-discogger.tag-mappings.v1";

static NSString *TagMappingString(const std::string& value) {
    return [NSString stringWithUTF8String:value.c_str()] ?: @"";
}

static std::string TagMappingUTF8(NSString *value) {
    const char *bytes = value.UTF8String;
    return bytes != nullptr ? std::string(bytes) : std::string{};
}

static NSArray<NSString *> *SupportedTagSourceFields(void) {
    return @[
        @"ARTIST", @"TITLE", @"ALBUM", @"DATE", @"GENRE", @"ALBUM ARTIST",
        @"TRACKNUMBER", @"TOTALTRACKS", @"DISCNUMBER", @"TOTALDISCS", @"STYLE",
        @"DISCOGS_LABEL", @"DISCOGS_CATALOG", @"DISCOGS_COUNTRY",
        @"DISCOGS_RELEASE_ID", @"DISCOGS_MASTER_RELEASE_ID", @"DISCOGS_ARTIST_ID",
        @"DISCOGS_LABEL_ID", @"DISCOGS_RELEASED", @"DISCOGS_RELEASE_YEAR",
        @"DISCOGS_RELEASE_MONTH", @"DISCOGS_RATING", @"DISCOGS_VOTES"
    ];
}

static std::vector<discogger::model::TagMappingDefinition> LoadTagMappings(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    id stored = [defaults objectForKey:kTagMappingsDefaultsKey];
    if (stored == nil) return discogger::model::default_tag_mappings();
    if (![stored isKindOfClass:[NSArray class]]) {
        return discogger::model::default_tag_mappings();
    }

    std::vector<discogger::model::TagMappingDefinition> mappings;
    for (id item in (NSArray *)stored) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *entry = (NSDictionary *)item;
        NSString *name = [entry[@"tag_name"] isKindOfClass:[NSString class]]
            ? entry[@"tag_name"] : @"";
        if (name.length == 0) continue;
        NSString *source = [entry[@"source_field"] isKindOfClass:[NSString class]]
            ? entry[@"source_field"] : @"";
        NSString *expression = [entry[@"format_expression"] isKindOfClass:[NSString class]]
            ? entry[@"format_expression"] : @"";
        NSNumber *write = [entry[@"enable_write"] isKindOfClass:[NSNumber class]]
            ? entry[@"enable_write"] : @YES;
        NSNumber *update = [entry[@"enable_update"] isKindOfClass:[NSNumber class]]
            ? entry[@"enable_update"] : @NO;
        NSNumber *builtin = [entry[@"builtin"] isKindOfClass:[NSNumber class]]
            ? entry[@"builtin"] : @NO;
        mappings.push_back({
            TagMappingUTF8(name),
            TagMappingUTF8(source),
            TagMappingUTF8(expression),
            write.boolValue,
            update.boolValue,
            builtin.boolValue
        });
    }
    return mappings;
}

static void SaveTagMappings(
    const std::vector<discogger::model::TagMappingDefinition>& mappings) {
    NSMutableArray<NSDictionary *> *stored = [NSMutableArray arrayWithCapacity:mappings.size()];
    for (const auto& mapping : mappings) {
        [stored addObject:@{
            @"tag_name": TagMappingString(mapping.tag_name),
            @"source_field": TagMappingString(mapping.source_field),
            @"format_expression": TagMappingString(mapping.format_expression),
            @"enable_write": @(mapping.enable_write),
            @"enable_update": @(mapping.enable_update),
            @"builtin": @(mapping.builtin)
        }];
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:stored forKey:kTagMappingsDefaultsKey];
    [defaults synchronize];
}

@class DiscogsTagMappingWindowController;
static NSMutableArray<DiscogsTagMappingWindowController *> *g_discogsTagMappingWindows = nil;

@interface DiscogsTagMappingWindowController :
    NSObject <NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate, NSTextFieldDelegate>
- (instancetype)initWithMappings:(const std::vector<discogger::model::TagMappingDefinition>&)mappings
                  completion:(void (^)(std::vector<discogger::model::TagMappingDefinition>))completion;
- (void)showWindow;
- (BOOL)isWindowClosed;
- (void)closeForComponentUnload;
@end

@implementation DiscogsTagMappingWindowController {
    NSWindow *_window;
    NSTableView *_tableView;
    NSTextField *_statusLabel;
    NSButton *_addButton;
    NSButton *_removeButton;
    NSButton *_defaultsButton;
    NSButton *_saveButton;
    NSButton *_cancelButton;
    std::vector<discogger::model::TagMappingDefinition> _mappings;
    void (^_completion)(std::vector<discogger::model::TagMappingDefinition>);
    BOOL _windowClosed;
    BOOL _callbacksDetached;
}

- (instancetype)initWithMappings:(const std::vector<discogger::model::TagMappingDefinition>&)mappings
                  completion:(void (^)(std::vector<discogger::model::TagMappingDefinition>))completion {
    self = [super init];
    if (self == nil) return nil;

    _mappings = mappings;
    _completion = [completion copy];

    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1120, 650)
                                          styleMask:(NSWindowStyleMaskTitled |
                                                     NSWindowStyleMaskClosable |
                                                     NSWindowStyleMaskMiniaturizable |
                                                     NSWindowStyleMaskResizable)
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.releasedWhenClosed = NO;
    _window.title = @"Discogger — Tag mappings";
    _window.minSize = NSMakeSize(900, 520);
    _window.delegate = self;

    NSView *content = _window.contentView;

    NSTextField *heading = [NSTextField labelWithString:
        @"Choose the destination tag, the Discogs field to populate it from, and its write/update policy."];
    heading.frame = NSMakeRect(20, 610, 1080, 22);
    heading.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    [content addSubview:heading];

    NSTextField *warning = [NSTextField labelWithString:
        @"Expressions use foobar2000's native Title Formatting engine. Common Discogger fields and array functions are supported; advanced stateful and cross-file functions are not yet implemented."];
    warning.frame = NSMakeRect(20, 578, 1080, 26);
    warning.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    warning.textColor = [NSColor secondaryLabelColor];
    warning.lineBreakMode = NSLineBreakByWordWrapping;
    [content addSubview:warning];

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 88, 1080, 475)];
    scroll.hasVerticalScroller = YES;
    scroll.hasHorizontalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.borderType = NSBezelBorder;
    scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    _tableView = [[NSTableView alloc] initWithFrame:scroll.bounds];
    _tableView.usesAlternatingRowBackgroundColors = YES;
    _tableView.rowHeight = 34.0;
    _tableView.allowsEmptySelection = NO;
    _tableView.allowsMultipleSelection = NO;
    _tableView.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
    _tableView.dataSource = self;
    _tableView.delegate = self;

    NSArray<NSDictionary *> *columns = @[
        @{@"id": @"name", @"title": @"Destination tag", @"width": @190},
        @{@"id": @"source", @"title": @"Discogs source field", @"width": @190},
        @{@"id": @"write", @"title": @"Write if blank", @"width": @105},
        @{@"id": @"update", @"title": @"Update existing", @"width": @110},
        @{@"id": @"expression", @"title": @"Formatting expression (stored only)", @"width": @455}
    ];
    for (NSDictionary *definition in columns) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:definition[@"id"]];
        column.title = definition[@"title"];
        column.width = [definition[@"width"] doubleValue];
        column.minWidth = 80.0;
        [_tableView addTableColumn:column];
    }

    scroll.documentView = _tableView;
    [content addSubview:scroll];

    _statusLabel = [NSTextField labelWithString:
        @"Write adds a tag only when it is absent. Update replaces an existing value. Both may be enabled."];
    _statusLabel.frame = NSMakeRect(20, 57, 760, 22);
    _statusLabel.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
    [content addSubview:_statusLabel];

    _addButton = [NSButton buttonWithTitle:@"Add mapping" target:self action:@selector(addMappingPressed:)];
    _addButton.frame = NSMakeRect(20, 18, 125, 30);
    _addButton.autoresizingMask = NSViewMaxYMargin;
    [content addSubview:_addButton];

    _removeButton = [NSButton buttonWithTitle:@"Remove" target:self action:@selector(removeMappingPressed:)];
    _removeButton.frame = NSMakeRect(153, 18, 95, 30);
    _removeButton.autoresizingMask = NSViewMaxYMargin;
    [content addSubview:_removeButton];

    _defaultsButton = [NSButton buttonWithTitle:@"Restore defaults" target:self action:@selector(restoreDefaultsPressed:)];
    _defaultsButton.frame = NSMakeRect(260, 18, 135, 30);
    _defaultsButton.autoresizingMask = NSViewMaxYMargin;
    [content addSubview:_defaultsButton];

    _cancelButton = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancelPressed:)];
    _cancelButton.frame = NSMakeRect(890, 18, 90, 30);
    _cancelButton.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    [content addSubview:_cancelButton];

    _saveButton = [NSButton buttonWithTitle:@"Save and preview" target:self action:@selector(savePressed:)];
    _saveButton.frame = NSMakeRect(970, 18, 130, 30);
    _saveButton.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    _saveButton.keyEquivalent = @"\r";
    [content addSubview:_saveButton];

    return self;
}

- (void)showWindow {
    [_tableView reloadData];
    if (_mappings.empty()) {
        _statusLabel.stringValue = @"No mappings configured. Add a mapping or restore defaults.";
    }
    [_window center];
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    return (NSInteger)_mappings.size();
}

- (NSView *)tableView:(NSTableView *)tableView
   viewForTableColumn:(NSTableColumn *)tableColumn
                  row:(NSInteger)row {
    if (row < 0 || (std::size_t)row >= _mappings.size()) return nil;
    auto& mapping = _mappings[(std::size_t)row];
    NSString *identifier = tableColumn.identifier;
    NSView *cell = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, tableColumn.width, 34)];

    if ([identifier isEqualToString:@"name"] || [identifier isEqualToString:@"expression"]) {
        NSString *value = [identifier isEqualToString:@"name"]
            ? TagMappingString(mapping.tag_name) : TagMappingString(mapping.format_expression);
        NSTextField *field = [NSTextField textFieldWithString:value];
        field.frame = NSMakeRect(5, 5, MAX(40.0, tableColumn.width - 10.0), 24);
        field.tag = row;
        field.delegate = self;
        field.identifier = identifier;
        field.font = [NSFont systemFontOfSize:12.0];
        [cell addSubview:field];
    } else if ([identifier isEqualToString:@"source"]) {
        NSPopUpButton *popup = [[NSPopUpButton alloc] initWithFrame:
            NSMakeRect(5, 4, MAX(40.0, tableColumn.width - 10.0), 26) pullsDown:NO];
        [popup addItemWithTitle:@"(none — custom expression)"];
        NSArray<NSString *> *sources = SupportedTagSourceFields();
        for (NSString *source in sources) [popup addItemWithTitle:source];
        if (mapping.source_field.empty()) {
            [popup selectItemAtIndex:0];
        } else {
            NSUInteger sourceIndex = [sources indexOfObject:TagMappingString(mapping.source_field)];
            if (sourceIndex == NSNotFound) {
                [popup addItemWithTitle:TagMappingString(mapping.source_field)];
                [popup selectItemAtIndex:popup.numberOfItems - 1];
            } else {
                [popup selectItemAtIndex:(NSInteger)sourceIndex + 1];
            }
        }
        popup.tag = row;
        popup.target = self;
        popup.action = @selector(sourceFieldChanged:);
        [cell addSubview:popup];
    } else {
        BOOL isWrite = [identifier isEqualToString:@"write"];
        NSButton *checkbox = [NSButton buttonWithTitle:@"" target:self
                                                action:(isWrite ? @selector(writeFlagChanged:)
                                                                : @selector(updateFlagChanged:))];
        [checkbox setButtonType:NSButtonTypeSwitch];
        checkbox.state = (isWrite ? mapping.enable_write : mapping.enable_update)
            ? NSControlStateValueOn : NSControlStateValueOff;
        checkbox.tag = row;
        checkbox.frame = NSMakeRect(28, 4, 50, 26);
        [cell addSubview:checkbox];
    }
    return cell;
}

- (void)controlTextDidEndEditing:(NSNotification *)notification {
    NSTextField *field = notification.object;
    NSInteger row = field.tag;
    if (row < 0 || (std::size_t)row >= _mappings.size()) return;
    const std::string value = TagMappingUTF8(field.stringValue);
    if ([field.identifier isEqualToString:@"name"]) {
        _mappings[(std::size_t)row].tag_name = value;
    } else if ([field.identifier isEqualToString:@"expression"]) {
        _mappings[(std::size_t)row].format_expression = value;
    }
}

- (void)sourceFieldChanged:(NSPopUpButton *)sender {
    NSInteger row = sender.tag;
    if (row < 0 || (std::size_t)row >= _mappings.size()) return;
    NSString *title = sender.selectedItem.title;
    _mappings[(std::size_t)row].source_field =
        [title hasPrefix:@"(none"] ? std::string{} : TagMappingUTF8(title);
}

- (void)writeFlagChanged:(NSButton *)sender {
    NSInteger row = sender.tag;
    if (row >= 0 && (std::size_t)row < _mappings.size()) {
        _mappings[(std::size_t)row].enable_write = sender.state == NSControlStateValueOn;
    }
}

- (void)updateFlagChanged:(NSButton *)sender {
    NSInteger row = sender.tag;
    if (row >= 0 && (std::size_t)row < _mappings.size()) {
        _mappings[(std::size_t)row].enable_update = sender.state == NSControlStateValueOn;
    }
}

- (void)addMappingPressed:(id)sender {
    std::string name = "CUSTOM_TAG";
    unsigned suffix = 1;
    auto exists = [&](const std::string& candidate) {
        return std::any_of(_mappings.begin(), _mappings.end(), [&](const auto& item) {
            return item.tag_name == candidate;
        });
    };
    while (exists(name)) name = "CUSTOM_TAG_" + std::to_string(suffix++);
    _mappings.push_back({name, "", "", true, false, false});
    [_tableView reloadData];
    NSInteger row = (NSInteger)_mappings.size() - 1;
    [_tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row]
            byExtendingSelection:NO];
    [_tableView scrollRowToVisible:row];
    _statusLabel.stringValue =
        @"Custom mappings without a supported Discogs source have no generated value until the native expression evaluator is added.";
}

- (void)removeMappingPressed:(id)sender {
    NSInteger row = _tableView.selectedRow;
    if (row < 0 || (std::size_t)row >= _mappings.size()) return;
    _mappings.erase(_mappings.begin() + row);
    [_tableView reloadData];
}

- (void)restoreDefaultsPressed:(id)sender {
    _mappings = discogger::model::default_tag_mappings();
    [_tableView reloadData];
    _statusLabel.stringValue = @"Built-in defaults restored. Save and preview to keep this configuration.";
}

- (void)savePressed:(id)sender {
    // Ending the active field edit sends controlTextDidEndEditing before validation.
    [_window makeFirstResponder:nil];

    std::set<std::string> seen;
    for (auto& mapping : _mappings) {
        NSString *name = [TagMappingString(mapping.tag_name)
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        name = name.uppercaseString;
        mapping.tag_name = TagMappingUTF8(name);
        if (mapping.tag_name.empty()) {
            NSAlert *alert = [[NSAlert alloc] init];
            alert.alertStyle = NSAlertStyleWarning;
            alert.messageText = @"A destination tag name is required";
            alert.informativeText = @"Enter a tag name for every mapping, or remove the empty row.";
            [alert addButtonWithTitle:@"OK"];
            [alert runModal];
            return;
        }
        if (!seen.insert(mapping.tag_name).second) {
            NSAlert *alert = [[NSAlert alloc] init];
            alert.alertStyle = NSAlertStyleWarning;
            alert.messageText = @"Duplicate destination tag";
            alert.informativeText = [NSString stringWithFormat:
                @"The tag name %@ is used more than once. Each mapping must have a unique destination.",
                name];
            [alert addButtonWithTitle:@"OK"];
            [alert runModal];
            return;
        }
    }

    SaveTagMappings(_mappings);
    auto completion = _completion;
    _completion = nil;
    if (completion != nil) completion(_mappings);
    [_window close];
}

- (void)cancelPressed:(id)sender {
    [_window close];
}

- (BOOL)isWindowClosed {
    return _windowClosed;
}

- (void)detachWindowCallbacks {
    if (_callbacksDetached) return;
    _callbacksDetached = YES;
    _window.delegate = nil;
    _tableView.delegate = nil;
    _tableView.dataSource = nil;
    _addButton.target = nil;
    _removeButton.target = nil;
    _defaultsButton.target = nil;
    _saveButton.target = nil;
    _cancelButton.target = nil;
}

- (void)closeForComponentUnload {
    __attribute__((objc_precise_lifetime))
    DiscogsTagMappingWindowController *keepAlive = self;
    if (!_windowClosed) [self detachWindowCallbacks];
    _completion = nil;
    NSWindow *window = _window;
    if (window != nil && !_windowClosed) {
        [window orderOut:nil];
        [window close];
    }
    _windowClosed = YES;
    _window = nil;
    _tableView = nil;
    _statusLabel = nil;
    _addButton = nil;
    _removeButton = nil;
    _defaultsButton = nil;
    _saveButton = nil;
    _cancelButton = nil;
    _mappings.clear();
    (void)keepAlive;
}

- (void)windowWillClose:(NSNotification *)notification {
    __attribute__((objc_precise_lifetime))
    DiscogsTagMappingWindowController *keepAlive = self;
    _windowClosed = YES;
    [self detachWindowCallbacks];
    _completion = nil;
    _mappings.clear();
    (void)keepAlive;
}

@end

static void PruneClosedTagMappingWindows(void) {
    for (NSInteger i = (NSInteger)g_discogsTagMappingWindows.count - 1; i >= 0; --i) {
        DiscogsTagMappingWindowController *controller =
            g_discogsTagMappingWindows[(NSUInteger)i];
        if (controller.isWindowClosed) {
            [g_discogsTagMappingWindows removeObjectAtIndex:(NSUInteger)i];
        }
    }
}

@class DiscogsTagPreviewWindowController;
static NSMutableArray<DiscogsTagPreviewWindowController *> *g_discogsTagPreviewWindows = nil;

@interface DiscogsTagPreviewWindowController :
    NSObject <NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate>
- (instancetype)initWithReleaseTitle:(NSString *)releaseTitle
                              files:(const std::vector<SelectedAudioFileMetadata>&)files
                               rows:(const std::vector<discogger::model::TagPreviewRow>&)rows
                      mappingSummary:(NSString *)mappingSummary;
- (void)showWindow;
- (BOOL)isWindowClosed;
- (void)closeForComponentUnload;
- (void)applyPressed:(id)sender;
@end

@implementation DiscogsTagPreviewWindowController {
    NSWindow *_window;
    NSTableView *_tableView;
    NSTextView *_summaryTextView;
    NSTextField *_statusLabel;
    NSButton *_closeButton;
    NSButton *_applyButton;
    std::vector<SelectedAudioFileMetadata> _files;
    std::vector<discogger::model::TagPreviewRow> _rows;
    BOOL _windowClosed;
    BOOL _callbacksDetached;
    BOOL _componentShuttingDown;
}

- (instancetype)initWithReleaseTitle:(NSString *)releaseTitle
                              files:(const std::vector<SelectedAudioFileMetadata>&)files
                               rows:(const std::vector<discogger::model::TagPreviewRow>&)rows
                      mappingSummary:(NSString *)mappingSummary {
    self = [super init];
    if (self == nil) return nil;

    _files = files;
    _rows = rows;

    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1240, 720)
                                          styleMask:(NSWindowStyleMaskTitled |
                                                     NSWindowStyleMaskClosable |
                                                     NSWindowStyleMaskMiniaturizable |
                                                     NSWindowStyleMaskResizable)
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.releasedWhenClosed = NO;
    _window.title = [NSString stringWithFormat:@"Tag preview — %@",
                     releaseTitle.length != 0 ? releaseTitle : @"Discogs release"];
    _window.minSize = NSMakeSize(930, 540);
    _window.delegate = self;

    NSView *content = _window.contentView;

    NSTextField *heading = [NSTextField labelWithString:
        @"Review the proposed values below. Nothing is written until you choose Write tags; supported Title Formatting expressions are evaluated during preview."];
    heading.frame = NSMakeRect(20, 685, 1200, 22);
    heading.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    [content addSubview:heading];

    NSScrollView *summaryScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 565, 1200, 105)];
    summaryScroll.hasVerticalScroller = YES;
    summaryScroll.hasHorizontalScroller = NO;
    summaryScroll.autohidesScrollers = YES;
    summaryScroll.borderType = NSBezelBorder;
    summaryScroll.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    _summaryTextView = [[NSTextView alloc] initWithFrame:summaryScroll.bounds];
    _summaryTextView.editable = NO;
    _summaryTextView.selectable = YES;
    _summaryTextView.richText = NO;
    _summaryTextView.font = [NSFont systemFontOfSize:11.0];
    _summaryTextView.textContainerInset = NSMakeSize(8.0, 6.0);
    _summaryTextView.string = mappingSummary ?: @"Confirmed file-to-track mapping.";
    summaryScroll.documentView = _summaryTextView;
    [content addSubview:summaryScroll];

    NSScrollView *tableScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 80, 1200, 470)];
    tableScroll.hasVerticalScroller = YES;
    tableScroll.hasHorizontalScroller = YES;
    tableScroll.autohidesScrollers = YES;
    tableScroll.borderType = NSBezelBorder;
    tableScroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    _tableView = [[NSTableView alloc] initWithFrame:tableScroll.bounds];
    _tableView.usesAlternatingRowBackgroundColors = YES;
    _tableView.rowHeight = 27.0;
    _tableView.allowsEmptySelection = YES;
    _tableView.allowsMultipleSelection = NO;
    _tableView.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
    _tableView.dataSource = self;
    _tableView.delegate = self;

    NSArray<NSDictionary *> *columns = @[
        @{@"id": @"file", @"title": @"Selected file", @"width": @245},
        @{@"id": @"tag", @"title": @"Tag field", @"width": @155},
        @{@"id": @"existing", @"title": @"Existing value(s)", @"width": @290},
        @{@"id": @"proposed", @"title": @"Discogs value(s)", @"width": @330},
        @{@"id": @"action", @"title": @"Default action", @"width": @180}
    ];
    for (NSDictionary *definition in columns) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:definition[@"id"]];
        column.title = definition[@"title"];
        column.width = [definition[@"width"] doubleValue];
        column.minWidth = 90.0;
        [_tableView addTableColumn:column];
    }

    tableScroll.documentView = _tableView;
    [content addSubview:tableScroll];

    std::size_t addCount = 0, updateCount = 0, keepCount = 0, sameCount = 0;
    for (const auto& row : _rows) {
        switch (row.action) {
            case discogger::model::TagPreviewAction::add: ++addCount; break;
            case discogger::model::TagPreviewAction::update: ++updateCount; break;
            case discogger::model::TagPreviewAction::keep_existing: ++keepCount; break;
            case discogger::model::TagPreviewAction::unchanged: ++sameCount; break;
        }
    }
    _statusLabel = [NSTextField labelWithString:[NSString stringWithFormat:
        @"%lu preview rows · %lu additions · %lu updates · %lu existing values preserved · %lu unchanged",
        (unsigned long)_rows.size(), (unsigned long)addCount, (unsigned long)updateCount,
        (unsigned long)keepCount, (unsigned long)sameCount]];
    _statusLabel.frame = NSMakeRect(20, 35, 900, 24);
    _statusLabel.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
    [content addSubview:_statusLabel];

    _applyButton = [NSButton buttonWithTitle:@"Write tags..."
                                       target:self
                                       action:@selector(applyPressed:)];
    _applyButton.frame = NSMakeRect(950, 29, 145, 32);
    _applyButton.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    _applyButton.enabled = (addCount + updateCount) != 0;
    [content addSubview:_applyButton];

    _closeButton = [NSButton buttonWithTitle:@"Close"
                                       target:self
                                       action:@selector(closePressed:)];
    _closeButton.frame = NSMakeRect(1110, 29, 110, 32);
    _closeButton.autoresizingMask = NSViewMinXMargin | NSViewMaxYMargin;
    _closeButton.keyEquivalent = @"\r";
    [content addSubview:_closeButton];

    return self;
}

- (void)showWindow {
    [_tableView reloadData];
    [_window center];
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    return (NSInteger)_rows.size();
}

- (NSView *)tableView:(NSTableView *)tableView
   viewForTableColumn:(NSTableColumn *)tableColumn
                  row:(NSInteger)row {
    if (row < 0 || (std::size_t)row >= _rows.size()) return nil;

    const auto& preview = _rows[(std::size_t)row];
    NSString *identifier = tableColumn.identifier;
    NSString *value = @"";

    if ([identifier isEqualToString:@"file"]) {
        if (preview.file_index >= _files.size()) return nil;
        const auto& file = _files[preview.file_index];
        NSString *title = TrackDisplayString(file.title,
            [NSString stringWithFormat:@"Selected file %02ld", (long)(preview.file_index + 1)]);
        NSString *artist = TrackDisplayString(file.artist, @"");
        value = artist.length != 0
            ? [NSString stringWithFormat:@"%@ — %@", title, artist] : title;
    } else if ([identifier isEqualToString:@"tag"]) {
        value = [NSString stringWithUTF8String:preview.tag_name.c_str()] ?: @"";
    } else if ([identifier isEqualToString:@"existing"]) {
        value = TagPreviewValuesText(preview.existing_values);
    } else if ([identifier isEqualToString:@"proposed"]) {
        value = TagPreviewValuesText(preview.proposed_values);
    } else if ([identifier isEqualToString:@"action"]) {
        value = TagPreviewActionTitle(preview);
    }

    NSTableCellView *cell = [[NSTableCellView alloc]
        initWithFrame:NSMakeRect(0, 0, tableColumn.width, 27)];
    cell.identifier = identifier;
    NSTextField *textField = [NSTextField labelWithString:value];
    textField.frame = NSMakeRect(7, 3, MAX(40.0, tableColumn.width - 14.0), 21);
    textField.lineBreakMode = NSLineBreakByTruncatingTail;
    textField.toolTip = value;
    cell.textField = textField;
    [cell addSubview:textField];
    return cell;
}

- (void)applyPressed:(id)sender {
    if (_componentShuttingDown || _windowClosed || _applyButton.enabled == NO) return;

    discogger::model::TagWritePlan plan;
    std::string planError;
    if (!discogger::model::build_tag_write_plan(_rows, _files.size(), plan, planError)) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleWarning;
        alert.messageText = @"Could not prepare tag writes";
        alert.informativeText = [NSString stringWithUTF8String:planError.c_str()]
            ?: @"The preview cannot be converted into a safe write plan.";
        [alert addButtonWithTitle:@"OK"];
        [alert runModal];
        return;
    }
    if (plan.empty()) {
        _statusLabel.stringValue = @"There are no Add or Update operations to write.";
        _applyButton.enabled = NO;
        return;
    }

    std::size_t addCount = 0;
    std::size_t replaceCount = 0;
    std::set<std::size_t> affectedFiles;
    for (const auto& mutation : plan) {
        if (mutation.action == discogger::model::TagWriteAction::add) ++addCount;
        else if (mutation.action == discogger::model::TagWriteAction::replace) ++replaceCount;
        affectedFiles.insert(mutation.file_index);
    }

    NSAlert *confirmation = [[NSAlert alloc] init];
    confirmation.alertStyle = NSAlertStyleWarning;
    confirmation.messageText = @"Write Discogs tags to the selected audio files?";
    confirmation.informativeText = [NSString stringWithFormat:
        @"This will modify tag metadata stored in %lu audio file(s).\n\n"
        @"%lu tag field(s) will be added. %lu existing field(s) will be replaced, including all their current values.\n\n"
        @"Discogger re-reads each file immediately before writing. If a destination tag has appeared or an existing value has changed since this preview, none of that file's proposed changes will be applied. Unsupported or unwritable files are reported by foobar2000.\n\n"
        @"The operation changes the audio files themselves, not just foobar2000's database.",
        (unsigned long)affectedFiles.size(), (unsigned long)addCount, (unsigned long)replaceCount];
    [confirmation addButtonWithTitle:@"Cancel"];
    [confirmation addButtonWithTitle:@"Write tags"];
    if ([confirmation runModal] != NSAlertSecondButtonReturn) return;

    std::vector<metadb_handle_ptr> selectedHandles;
    selectedHandles.reserve(_files.size());
    for (const auto& file : _files) selectedHandles.push_back(file.handle);

    std::string submitError;
    if (!submit_discogs_tag_write_plan(
            plan, selectedHandles, core_api::get_main_window(), submitError)) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleWarning;
        alert.messageText = @"Could not submit tag writes";
        alert.informativeText = [NSString stringWithUTF8String:submitError.c_str()]
            ?: @"foobar2000 did not accept the tag-write operation.";
        [alert addButtonWithTitle:@"OK"];
        [alert runModal];
        return;
    }

    _applyButton.enabled = NO;
    _statusLabel.stringValue = [NSString stringWithFormat:
        @"Submitted %lu additions and %lu replacements across %lu file(s) to foobar2000. Per-file validation and write results are handled by the tag writer.",
        (unsigned long)addCount, (unsigned long)replaceCount,
        (unsigned long)affectedFiles.size()];
}

- (void)closePressed:(id)sender {
    [_window close];
}
- (void)closePressed:(id)sender {
    [_window close];
}

- (BOOL)isWindowClosed {
    return _windowClosed;
}

- (void)detachWindowCallbacks {
    if (_callbacksDetached) return;
    _callbacksDetached = YES;
    _window.delegate = nil;
    _tableView.delegate = nil;
    _tableView.dataSource = nil;
    _closeButton.target = nil;
    _applyButton.target = nil;
}

- (void)closeForComponentUnload {
    __attribute__((objc_precise_lifetime))
    DiscogsTagPreviewWindowController *keepAlive = self;
    _componentShuttingDown = YES;
    if (!_windowClosed) [self detachWindowCallbacks];

    NSWindow *window = _window;
    if (window != nil && !_windowClosed) {
        [window orderOut:nil];
        [window close];
    }
    _windowClosed = YES;
    _window = nil;
    _tableView = nil;
    _summaryTextView = nil;
    _statusLabel = nil;
    _closeButton = nil;
    _applyButton = nil;
    _files.clear();
    _rows.clear();
    (void)keepAlive;
}

- (void)windowWillClose:(NSNotification *)notification {
    __attribute__((objc_precise_lifetime))
    DiscogsTagPreviewWindowController *keepAlive = self;
    _windowClosed = YES;
    [self detachWindowCallbacks];
    _files.clear();
    _rows.clear();
    (void)keepAlive;
}

@end

static void PruneClosedTagPreviewWindows(void) {
    for (NSInteger i = (NSInteger)g_discogsTagPreviewWindows.count - 1; i >= 0; --i) {
        DiscogsTagPreviewWindowController *controller =
            g_discogsTagPreviewWindows[(NSUInteger)i];
        if (controller.isWindowClosed) {
            [g_discogsTagPreviewWindows removeObjectAtIndex:(NSUInteger)i];
        }
    }
}

static BOOL g_discogsSearchShuttingDown = NO;

static void CloseSearchWindowsOnMainThread(void) {
    g_discogsSearchShuttingDown = YES;

    // Avoid creating a copied NSCFArray during NSApplication shutdown. Remove
    // one controller at a time, retaining it locally through AppKit teardown.
    @autoreleasepool {
        while (g_discogsSearchWindows.count != 0) {
            DiscogsSearchWindowController *controller = g_discogsSearchWindows.lastObject;
            [g_discogsSearchWindows removeLastObject];
            // A user-closed window has already completed its AppKit teardown
            // in windowWillClose:. Only windows still open need explicit close.
            if (!controller.isWindowClosed) {
                [controller closeForComponentUnload];
            }
        }
    }

    // Close track editors separately, retaining each controller through AppKit teardown.
    @autoreleasepool {
        while (g_discogsTrackMatchWindows.count != 0) {
            DiscogsTrackMatchWindowController *controller = g_discogsTrackMatchWindows.lastObject;
            [g_discogsTrackMatchWindows removeLastObject];
            if (!controller.isWindowClosed) {
                [controller closeForComponentUnload];
            }
        }
    }
    @autoreleasepool {
        while (g_discogsTagMappingWindows.count != 0) {
            DiscogsTagMappingWindowController *controller = g_discogsTagMappingWindows.lastObject;
            [g_discogsTagMappingWindows removeLastObject];
            if (!controller.isWindowClosed) {
                [controller closeForComponentUnload];
            }
        }
    }
    @autoreleasepool {
        while (g_discogsTagPreviewWindows.count != 0) {
            DiscogsTagPreviewWindowController *controller = g_discogsTagPreviewWindows.lastObject;
            [g_discogsTagPreviewWindows removeLastObject];
            if (!controller.isWindowClosed) {
                [controller closeForComponentUnload];
            }
        }
    }

    // Leave the now-empty registries alive until process teardown. In particular,
    // do not release the global Foundation containers while AppKit is unwinding.
}

// Called from the foobar2000 initquit service before this component is unloaded.
void DiscoggerCloseSearchWindows(void) {
    if ([NSThread isMainThread]) {
        CloseSearchWindowsOnMainThread();
    } else {
        dispatch_sync(dispatch_get_main_queue(), ^{
            CloseSearchWindowsOnMainThread();
        });
    }
}

static std::string SelectedMetadataValue(const file_info_impl& info, const char *field) {
    const char *value = info.meta_get(field, 0);
    return value != nullptr ? std::string(value) : std::string{};
}

static std::vector<SelectedAudioFileMetadata>
ReadSelectedAudioMetadata(metadb_handle_list_cref selectedItems) {
    std::vector<SelectedAudioFileMetadata> result;
    result.reserve(selectedItems.get_count());

    for (std::size_t i = 0; i < selectedItems.get_count(); ++i) {
        metadb_handle_ptr item = selectedItems[i];
        file_info_impl info;
        item->get_info(info);

        SelectedAudioFileMetadata file;
        file.handle = item;
        file.matching.disc_number = SelectedMetadataValue(info, "DISCNUMBER");
        file.matching.track_number = SelectedMetadataValue(info, "TRACKNUMBER");
        file.title = SelectedMetadataValue(info, "TITLE");
        file.artist = SelectedMetadataValue(info, "ARTIST");
        if (file.artist.empty()) {
            file.artist = SelectedMetadataValue(info, "ALBUM ARTIST");
        }
        const double duration = item->get_length();
        file.matching.duration_seconds = std::isfinite(duration) && duration >= 0.0
            ? std::round(duration) : -1.0;

        // Snapshot every existing metadata field so user-defined destination tags
        // can also display their current values in the read-only preview.
        for (t_size metaIndex = 0; metaIndex < info.meta_get_count(); ++metaIndex) {
            const char *tagName = info.meta_enum_name(metaIndex);
            if (tagName == nullptr || tagName[0] == 0) continue;
            const t_size count = info.meta_get_count_by_name(tagName);
            auto& values = file.existing_tags[tagName];
            values.reserve(count);
            for (t_size valueIndex = 0; valueIndex < count; ++valueIndex) {
                const char *value = info.meta_get(tagName, valueIndex);
                if (value != nullptr) values.emplace_back(value);
            }
            if (values.empty()) file.existing_tags.erase(tagName);
        }
        result.emplace_back(std::move(file));
    }
    return result;
}

static NSString *TrackMatchDescription(
    const discogger::model::TrackMatchResult& match,
    const discogger::model::TrackNormalizationResult& normalized) {
    (void)normalized;
    return TrackMatchDiagnostics(match);
}

static void FetchSelectedRelease(NSString *releaseID,
                                std::vector<SelectedAudioFileMetadata> selectedFiles) {
    [DiscogsAPIClient fetchReleaseWithID:releaseID
                              completion:^(NSDictionary *release,
                                           NSHTTPURLResponse *response,
                                           NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (g_discogsSearchShuttingDown) return;

            if (error != nil) {
                NSAlert *alert = [[NSAlert alloc] init];
                alert.alertStyle = NSAlertStyleWarning;
                alert.messageText = @"Discogs release fetch failed";
                alert.informativeText = error.localizedDescription;
                [alert addButtonWithTitle:@"OK"];
                [alert runModal];
                return;
            }

            discogger::model::Release parsedRelease;
            std::string parseError;
            if (!discogger::model::parse_release(release, parsedRelease, parseError)) {
                NSAlert *parseAlert = [[NSAlert alloc] init];
                parseAlert.alertStyle = NSAlertStyleWarning;
                parseAlert.messageText = @"Could not parse Discogs release";
                parseAlert.informativeText = [NSString stringWithUTF8String:parseError.c_str()] ?: @"Invalid release response.";
                [parseAlert addButtonWithTitle:@"OK"];
                [parseAlert runModal];
                return;
            }

            NSString *releaseDetails = discogger::model::release_summary(parsedRelease, 10);
            if (!selectedFiles.empty()) {
                discogger::model::TrackNormalizationResult normalized;
                std::string normalizationError;
                if (discogger::model::normalize_tracklist(parsedRelease, normalized, normalizationError)) {
                    std::vector<discogger::model::AudioTrackMetadata> matchingFiles;
                    matchingFiles.reserve(selectedFiles.size());
                    for (const auto& file : selectedFiles) {
                        matchingFiles.push_back(file.matching);
                    }
                    const auto match = discogger::model::match_tracks(matchingFiles, normalized);

                    if (g_discogsTrackMatchWindows == nil) {
                        g_discogsTrackMatchWindows = [[NSMutableArray alloc] init];
                    }
                    PruneClosedTrackMatchWindows();

                    NSString *releaseTitle = TrackDisplayString(parsedRelease.title, @"Discogs release");
                    DiscogsTrackMatchWindowController *controller =
                        [[DiscogsTrackMatchWindowController alloc]
                            initWithReleaseTitle:releaseTitle
                                  releaseSummary:releaseDetails
                                           files:selectedFiles
                                      normalized:normalized
                                           match:match
                                    acceptedBlock:^(NSString *mappingSummary,
                                                    std::vector<discogger::model::TrackMapping> confirmedMappings) {
                            if (g_discogsTagMappingWindows == nil) {
                                g_discogsTagMappingWindows = [[NSMutableArray alloc] init];
                            }
                            PruneClosedTagMappingWindows();

                            DiscogsTagMappingWindowController *mappingController =
                                [[DiscogsTagMappingWindowController alloc]
                                    initWithMappings:LoadTagMappings()
                                         completion:^(std::vector<discogger::model::TagMappingDefinition> savedMappings) {
                                if (g_discogsSearchShuttingDown) return;

                                std::vector<discogger::model::ExistingTagValues> existingByFile;
                                existingByFile.reserve(selectedFiles.size());
                                for (const auto& file : selectedFiles) {
                                    existingByFile.push_back(file.existing_tags);
                                }

                                const discogger::model::TagExpressionEvaluator expressionEvaluator =
                                    [&](const std::string& expression, std::size_t fileIndex,
                                        discogger::model::TagExpressionState& expressionState,
                                        std::vector<std::string>& values, std::string& evaluationError) {
                                        if (fileIndex >= selectedFiles.size()) {
                                            evaluationError = "The selected file index is out of range.";
                                            return false;
                                        }

                                        const auto mapping = std::find_if(
                                            confirmedMappings.begin(), confirmedMappings.end(),
                                            [fileIndex](const discogger::model::TrackMapping& candidate) {
                                                return candidate.file_index == fileIndex && candidate.enabled;
                                            });
                                        if (mapping == confirmedMappings.end() ||
                                            mapping->disc_index >= normalized.discs.size()) {
                                            evaluationError = "No confirmed Discogs track is assigned to this file.";
                                            return false;
                                        }

                                        const auto& disc = normalized.discs[mapping->disc_index];
                                        if (mapping->track_index >= disc.tracks.size()) {
                                            evaluationError = "The confirmed track assignment is out of range.";
                                            return false;
                                        }

                                        return evaluate_discogs_title_format_expression(
                                            expression, selectedFiles[fileIndex].handle,
                                            parsedRelease, normalized, disc, disc.tracks[mapping->track_index],
                                            existingByFile, expressionState, values, evaluationError);
                                    };

                                std::vector<discogger::model::TagPreviewRow> previewRows;
                                std::string previewError;
                                if (!discogger::model::build_tag_preview(
                                        parsedRelease, normalized, confirmedMappings,
                                        existingByFile, savedMappings, previewRows, previewError,
                                        expressionEvaluator)) {
                                    NSAlert *previewAlert = [[NSAlert alloc] init];
                                    previewAlert.alertStyle = NSAlertStyleWarning;
                                    previewAlert.messageText = @"Could not build tag preview";
                                    previewAlert.informativeText =
                                        [NSString stringWithUTF8String:previewError.c_str()]
                                        ?: @"The confirmed mapping could not be used to generate a preview.";
                                    [previewAlert addButtonWithTitle:@"OK"];
                                    [previewAlert runModal];
                                    return;
                                }

                                if (g_discogsTagPreviewWindows == nil) {
                                    g_discogsTagPreviewWindows = [[NSMutableArray alloc] init];
                                }
                                PruneClosedTagPreviewWindows();

                                DiscogsTagPreviewWindowController *previewController =
                                    [[DiscogsTagPreviewWindowController alloc]
                                        initWithReleaseTitle:releaseTitle
                                                      files:selectedFiles
                                                       rows:previewRows
                                              mappingSummary:mappingSummary];
                                if (previewController != nil) {
                                    [g_discogsTagPreviewWindows addObject:previewController];
                                    [previewController showWindow];
                                }
                            }];
                            if (mappingController != nil) {
                                [g_discogsTagMappingWindows addObject:mappingController];
                                [mappingController showWindow];
                            }
                        }];
                    if (controller != nil) {
                        [g_discogsTrackMatchWindows addObject:controller];
                        [controller showWindow];
                    }
                    return;
                }

                NSString *message = [NSString stringWithUTF8String:normalizationError.c_str()]
                    ?: @"Could not normalize tracklist.";
                releaseDetails = [NSString stringWithFormat:@"%@\n\nTrack matching unavailable:\n%@",
                                  releaseDetails, message];
            }

            NSAlert *alert = [[NSAlert alloc] init];
            alert.messageText = @"Discogs release retrieved";
            alert.informativeText = releaseDetails;
            [alert addButtonWithTitle:@"Open on Discogs"];
            [alert addButtonWithTitle:@"Close"];
            if ([alert runModal] == NSAlertFirstButtonReturn) {
                NSString *webURL = discogger::model::release_web_url(parsedRelease);
                NSURL *url = webURL.length != 0 ? [NSURL URLWithString:webURL] : nil;
                if (url != nil) [[NSWorkspace sharedWorkspace] openURL:url];
            }
        });
    }];
}

class discogger_database_search_command : public contextmenu_item_simple {
public:
    GUID get_parent() override {
        return discogger_tools_group_id;
    }

    unsigned get_num_items() override {
        return 1;
    }

    void get_item_name(unsigned p_index, pfc::string_base& p_out) override {
        if (p_index == 0) p_out = "Search Discogs database...";
    }

    GUID get_item_guid(unsigned p_index) override {
        static const GUID null_guid = {};
        return p_index == 0 ? discogger_database_search_command_id : null_guid;
    }

    bool get_item_description(unsigned p_index, pfc::string_base& p_out) override {
        if (p_index != 0) return false;
        p_out = "Search Discogs releases by artist and/or title, browse pages, and fetch a selected release.";
        return true;
    }

    void context_command(unsigned p_index, metadb_handle_list_cref selectedItems, const GUID&) override {
        if (p_index != 0) return;

        if (g_discogsSearchShuttingDown) return;

        if (g_discogsSearchWindows == nil) {
            g_discogsSearchWindows = [[NSMutableArray alloc] init];
        }

        // Controllers whose windows were closed by the user are retained until
        // this safe point, rather than being destroyed inside windowWillClose:.
        for (NSInteger i = (NSInteger)g_discogsSearchWindows.count - 1; i >= 0; --i) {
            DiscogsSearchWindowController *oldController = g_discogsSearchWindows[(NSUInteger)i];
            if (oldController.isWindowClosed) {
                // windowWillClose: has already detached every AppKit callback.
                // Do not run window teardown a second time: just drop registry
                // ownership now that AppKit's close callback has returned.
                [g_discogsSearchWindows removeObjectAtIndex:(NSUInteger)i];
            }
        }

        PruneClosedTrackMatchWindows();
        PruneClosedTagPreviewWindows();
        const auto selectedFiles = ReadSelectedAudioMetadata(selectedItems);
        DiscogsSearchWindowController *controller =
            [[DiscogsSearchWindowController alloc] initWithSelectionHandler:^(NSString *releaseID) {
                FetchSelectedRelease(releaseID, selectedFiles);
            }];
        if (controller == nil) return;

        [g_discogsSearchWindows addObject:controller];
        [controller showWindow];
    }
};

static service_factory_single_t<discogger_database_search_command> g_discogger_database_search_command;

class discogger_tag_mapping_command : public contextmenu_item_simple {
public:
    GUID get_parent() override {
        return discogger_tools_group_id;
    }

    unsigned get_num_items() override {
        return 1;
    }

    void get_item_name(unsigned p_index, pfc::string_base& p_out) override {
        if (p_index == 0) p_out = "Configure tag mappings...";
    }

    GUID get_item_guid(unsigned p_index) override {
        static const GUID null_guid = {};
        return p_index == 0 ? discogger_tag_mapping_command_id : null_guid;
    }

    bool get_item_description(unsigned p_index, pfc::string_base& p_out) override {
        if (p_index != 0) return false;
        p_out = "Edit destination tags, Discogs source fields, and write/update policies.";
        return true;
    }

    void context_command(unsigned p_index, metadb_handle_list_cref, const GUID&) override {
        if (p_index != 0 || g_discogsSearchShuttingDown) return;
        if (g_discogsTagMappingWindows == nil) {
            g_discogsTagMappingWindows = [[NSMutableArray alloc] init];
        }
        PruneClosedTagMappingWindows();

        DiscogsTagMappingWindowController *controller =
            [[DiscogsTagMappingWindowController alloc]
                initWithMappings:LoadTagMappings()
                     completion:^(std::vector<discogger::model::TagMappingDefinition>) {}];
        if (controller == nil) return;
        [g_discogsTagMappingWindows addObject:controller];
        [controller showWindow];
    }
};

static service_factory_single_t<discogger_tag_mapping_command> g_discogger_tag_mapping_command;

