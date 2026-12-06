#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Completion receives the Discogs release JSON, the HTTP response (including
/// Discogs rate-limit headers), and an error when the request did not succeed.
typedef void (^DiscogsReleaseLookupCompletion)(
    NSDictionary * _Nullable release,
    NSHTTPURLResponse * _Nullable response,
    NSError * _Nullable error
);

/// Small native transport for read-only Discogs database metadata.
///
/// This client deliberately has no persistent cache: Discogs' API terms limit
/// how long API content may be cached or displayed. OAuth/search support will
/// be added in a subsequent stage.
@interface DiscogsAPIClient : NSObject

+ (void)fetchReleaseWithID:(NSString *)releaseID
                completion:(DiscogsReleaseLookupCompletion)completion;

@end

NS_ASSUME_NONNULL_END
