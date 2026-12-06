#include "fb2k_sdk.h"

#import "../Core/DiscogsAPIClient.h"
#import <Security/Security.h>


// This is the same context-menu group GUID used by Main.mm.
static const GUID discogger_tools_group_id =
    { 0x8a1d7e62, 0x4a13, 0x4d2f, { 0xa1, 0x76, 0x41, 0x5c, 0x3b, 0x9a, 0x20, 0x71 } };

static const GUID discogger_database_search_command_id =
    { 0x74b86e13, 0x39ac, 0x4c7e, { 0x90, 0x25, 0x6d, 0xb0, 0xa4, 0x52, 0xf7, 0x1c } };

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

    // Leave the now-empty registry alive until process teardown. In particular,
    // do not release the global Foundation container while AppKit is unwinding.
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

static NSString *SelectedReleaseWebURL(NSDictionary *release) {
    NSString *uri = SearchString(release[@"uri"], @"");
    if ([uri hasPrefix:@"https://"] || [uri hasPrefix:@"http://"]) return uri;
    NSString *releaseID = SearchString(release[@"id"], @"");
    return releaseID.length != 0
        ? [NSString stringWithFormat:@"https://www.discogs.com/release/%@", releaseID]
        : @"";
}

static NSString *SelectedReleaseSummary(NSDictionary *release) {
    NSString *title = SearchString(release[@"title"], @"(untitled release)");
    NSMutableArray<NSString *> *artists = [NSMutableArray array];
    if ([release[@"artists"] isKindOfClass:[NSArray class]]) {
        for (id artist in release[@"artists"]) {
            if ([artist isKindOfClass:[NSDictionary class]]) {
                NSString *name = SearchString(artist[@"name"], @"");
                if (name.length != 0) [artists addObject:name];
            }
        }
    }

    NSString *released = SearchString(release[@"released"], SearchString(release[@"year"], @"Unknown"));
    NSString *country = SearchString(release[@"country"], @"Unknown");
    NSString *formats = SearchJoinValues(release[@"formats"], @"name");
    NSString *genres = SearchJoinValues(release[@"genres"], nil);
    NSString *styles = SearchJoinValues(release[@"styles"], nil);
    NSString *labels = SearchJoinValues(release[@"labels"], @"name");
    NSString *catalog = @"";
    if ([release[@"labels"] isKindOfClass:[NSArray class]]) {
        NSMutableArray<NSString *> *catalogs = [NSMutableArray array];
        for (id label in release[@"labels"]) {
            if ([label isKindOfClass:[NSDictionary class]]) {
                NSString *catno = SearchString(label[@"catno"], @"");
                if (catno.length != 0 && ![catalogs containsObject:catno]) [catalogs addObject:catno];
            }
        }
        catalog = [catalogs componentsJoinedByString:@", "];
    }

    id tracks = release[@"tracklist"];
    NSUInteger trackCount = [tracks isKindOfClass:[NSArray class]] ? [(NSArray *)tracks count] : 0;
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    if ([tracks isKindOfClass:[NSArray class]]) {
        for (id track in tracks) {
            if (![track isKindOfClass:[NSDictionary class]]) continue;
            NSString *position = SearchString(track[@"position"], @"");
            NSString *trackTitle = SearchString(track[@"title"], @"");
            NSString *duration = SearchString(track[@"duration"], @"");
            if (trackTitle.length == 0) continue;
            NSString *line = position.length != 0
                ? [NSString stringWithFormat:@"%@. %@", position, trackTitle]
                : trackTitle;
            if (duration.length != 0) line = [line stringByAppendingFormat:@" (%@)", duration];
            if (lines.count < 10) [lines addObject:line];
        }
    }

    NSMutableArray<NSString *> *summary = [NSMutableArray array];
    [summary addObject:[NSString stringWithFormat:@"%@\nArtist: %@",
                        title, artists.count ? [artists componentsJoinedByString:@", "] : @"Unknown"]];
    [summary addObject:[NSString stringWithFormat:@"Released: %@\nCountry: %@",
                        released, country]];
    if (formats.length != 0) [summary addObject:[NSString stringWithFormat:@"Format: %@", formats]];
    if (labels.length != 0) [summary addObject:[NSString stringWithFormat:@"Label: %@", labels]];
    if (catalog.length != 0) [summary addObject:[NSString stringWithFormat:@"Catalog No.: %@", catalog]];
    if (genres.length != 0) [summary addObject:[NSString stringWithFormat:@"Genre: %@", genres]];
    if (styles.length != 0) [summary addObject:[NSString stringWithFormat:@"Style: %@", styles]];
    [summary addObject:[NSString stringWithFormat:@"Tracks: %lu", (unsigned long)trackCount]];
    if (lines.count != 0) {
        [summary addObject:[lines componentsJoinedByString:@"\n"]];
        if (trackCount > lines.count) {
            [summary addObject:@"(Additional tracks omitted from this preview.)"];
        }
    }
    [summary addObject:@"Selected from the Discogs database."];

    return [summary componentsJoinedByString:@"\n\n"];
}

static void FetchSelectedRelease(NSString *releaseID) {
    [DiscogsAPIClient fetchReleaseWithID:releaseID
                              completion:^(NSDictionary *release,
                                           NSHTTPURLResponse *response,
                                           NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error != nil) {
                NSAlert *alert = [[NSAlert alloc] init];
                alert.alertStyle = NSAlertStyleWarning;
                alert.messageText = @"Discogs release fetch failed";
                alert.informativeText = error.localizedDescription;
                [alert addButtonWithTitle:@"OK"];
                [alert runModal];
                return;
            }

            NSAlert *alert = [[NSAlert alloc] init];
            alert.messageText = @"Discogs release retrieved";
            alert.informativeText = SelectedReleaseSummary(release);
            [alert addButtonWithTitle:@"Open on Discogs"];
            [alert addButtonWithTitle:@"Close"];
            if ([alert runModal] == NSAlertFirstButtonReturn) {
                NSString *webURL = SelectedReleaseWebURL(release);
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

    void context_command(unsigned p_index, metadb_handle_list_cref, const GUID&) override {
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

        DiscogsSearchWindowController *controller =
            [[DiscogsSearchWindowController alloc] initWithSelectionHandler:^(NSString *releaseID) {
                FetchSelectedRelease(releaseID);
            }];
        if (controller == nil) return;

        [g_discogsSearchWindows addObject:controller];
        [controller showWindow];
    }
};

static service_factory_single_t<discogger_database_search_command> g_discogger_database_search_command;

