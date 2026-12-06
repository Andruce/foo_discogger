#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^DiscogsReleaseLookupCompletion)(
    NSDictionary * _Nullable release,
    NSHTTPURLResponse * _Nullable response,
    NSError * _Nullable error
);

typedef void (^DiscogsAuthorizationStartCompletion)(
    NSString * _Nullable authorizationURL,
    NSError * _Nullable error
);

typedef void (^DiscogsAuthorizationFinishCompletion)(
    NSDictionary * _Nullable identity,
    NSError * _Nullable error
);

/// Native Discogs API client. OAuth 1.0a credentials are stored in macOS
/// Keychain; access tokens are never written to component preferences or logs.
@interface DiscogsAPIClient : NSObject

+ (BOOL)hasStoredAuthorization;

+ (void)beginAuthorizationWithConsumerKey:(NSString *)consumerKey
                            consumerSecret:(NSString *)consumerSecret
                                completion:(DiscogsAuthorizationStartCompletion)completion;

+ (void)completeAuthorizationWithVerifier:(NSString *)verifier
                               completion:(DiscogsAuthorizationFinishCompletion)completion;

+ (void)fetchReleaseWithID:(NSString *)releaseID
                completion:(DiscogsReleaseLookupCompletion)completion;

@end

NS_ASSUME_NONNULL_END
