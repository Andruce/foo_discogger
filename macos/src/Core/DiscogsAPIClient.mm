#import "DiscogsAPIClient.h"

#import <Security/Security.h>

static NSString * const kDiscogsAPIBaseURL = @"https://api.discogs.com";
static NSString * const kDiscogsAuthorizeURL = @"https://www.discogs.com/oauth/authorize";
static NSString * const kDiscogsUserAgent =
    @"foo_discogger/1.0.22.3 (foobar2000 macOS; Apple Silicon)";
static NSString * const kKeychainService = @"com.andruce.foo-discogger.discogs";

static NSString * const kConsumerKeyAccount = @"consumer-key";
static NSString * const kConsumerSecretAccount = @"consumer-secret";
static NSString * const kRequestTokenAccount = @"request-token";
static NSString * const kRequestTokenSecretAccount = @"request-token-secret";
static NSString * const kAccessTokenAccount = @"access-token";
static NSString * const kAccessTokenSecretAccount = @"access-token-secret";

static NSError *DiscogsAPIError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"com.andruce.foo-discogger.discogs-api"
                               code:code
                           userInfo:@{ NSLocalizedDescriptionKey: message ?: @"Discogs API request failed." }];
}

static NSError *KeychainError(OSStatus status, NSString *operation) {
    NSString *detail = (__bridge_transfer NSString *)SecCopyErrorMessageString(status, NULL);
    return DiscogsAPIError((NSInteger)status,
        [NSString stringWithFormat:@"Could not %@ Discogs credentials in macOS Keychain: %@",
         operation, detail ?: [NSString stringWithFormat:@"Security error %d", (int)status]]);
}

static BOOL StoreKeychainValue(NSString *value, NSString *account, NSError **error) {
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    if (data == nil) {
        if (error) *error = DiscogsAPIError(10, @"Could not encode a Discogs credential.");
        return NO;
    }

    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kKeychainService,
        (__bridge id)kSecAttrAccount: account
    };
    NSDictionary *attributes = @{
        (__bridge id)kSecValueData: data
    };

    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query,
                                    (__bridge CFDictionaryRef)attributes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *addQuery = [query mutableCopy];
        addQuery[(__bridge id)kSecValueData] = data;
        addQuery[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleWhenUnlocked;
        status = SecItemAdd((__bridge CFDictionaryRef)addQuery, NULL);
    }

    if (status != errSecSuccess) {
        if (error) *error = KeychainError(status, @"save");
        return NO;
    }
    return YES;
}

static NSString *LoadKeychainValue(NSString *account, NSError **error) {
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kKeychainService,
        (__bridge id)kSecAttrAccount: account,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne
    };

    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status == errSecItemNotFound) return nil;
    if (status != errSecSuccess) {
        if (error) *error = KeychainError(status, @"read");
        return nil;
    }

    NSData *data = CFBridgingRelease(result);
    NSString *value = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (value == nil && error) {
        *error = DiscogsAPIError(11, @"A stored Discogs credential could not be decoded.");
    }
    return value;
}

static void DeleteKeychainValue(NSString *account) {
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kKeychainService,
        (__bridge id)kSecAttrAccount: account
    };
    SecItemDelete((__bridge CFDictionaryRef)query);
}

static NSString *OAuthEncode(NSString *value) {
    NSMutableCharacterSet *allowed = [[NSCharacterSet alphanumericCharacterSet] mutableCopy];
    [allowed addCharactersInString:@"-._~"];
    return [value stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}

static NSString *OAuthNonce(void) {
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

static NSString *OAuthAuthorizationHeader(NSString *consumerKey,
                                          NSString *consumerSecret,
                                          NSString *token,
                                          NSString *tokenSecret,
                                          NSString *verifier,
                                          NSString *callback) {
    NSString *timestamp = [NSString stringWithFormat:@"%.0f", floor(NSDate.date.timeIntervalSince1970)];
    NSString *signature = [NSString stringWithFormat:@"%@&%@",
                           OAuthEncode(consumerSecret),
                           OAuthEncode(tokenSecret ?: @"")];
    NSMutableArray<NSString *> *parameters = [NSMutableArray array];

    [parameters addObject:[NSString stringWithFormat:@"oauth_consumer_key=\"%@\"", OAuthEncode(consumerKey)]];
    [parameters addObject:[NSString stringWithFormat:@"oauth_nonce=\"%@\"", OAuthEncode(OAuthNonce())]];
    [parameters addObject:[NSString stringWithFormat:@"oauth_signature=\"%@\"", OAuthEncode(signature)]];
    [parameters addObject:@"oauth_signature_method=\"PLAINTEXT\""];
    [parameters addObject:[NSString stringWithFormat:@"oauth_timestamp=\"%@\"", timestamp]];
    [parameters addObject:@"oauth_version=\"1.0\""];

    if (token.length != 0) {
        [parameters addObject:[NSString stringWithFormat:@"oauth_token=\"%@\"", OAuthEncode(token)]];
    }
    if (verifier.length != 0) {
        [parameters addObject:[NSString stringWithFormat:@"oauth_verifier=\"%@\"", OAuthEncode(verifier)]];
    }
    if (callback.length != 0) {
        [parameters addObject:[NSString stringWithFormat:@"oauth_callback=\"%@\"", OAuthEncode(callback)]];
    }

    return [NSString stringWithFormat:@"OAuth %@", [parameters componentsJoinedByString:@", "]];
}

static NSDictionary<NSString *, NSString *> *ParseFormEncodedBody(NSData *data) {
    NSString *body = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (body.length == 0) return @{};

    NSString *urlString = [@"https://localhost/?" stringByAppendingString:body];
    NSURLComponents *components = [NSURLComponents componentsWithString:urlString];
    NSMutableDictionary<NSString *, NSString *> *values = [NSMutableDictionary dictionary];
    for (NSURLQueryItem *item in components.queryItems ?: @[]) {
        if (item.name.length != 0 && item.value != nil) {
            values[item.name] = item.value;
        }
    }
    return values;
}

static BOOL IsNumericReleaseID(NSString *releaseID) {
    if (releaseID.length == 0) return NO;
    NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
    return [releaseID rangeOfCharacterFromSet:nonDigits].location == NSNotFound;
}

static NSString *DiscogsErrorMessage(NSData *data, NSInteger statusCode) {
    NSString *detail = nil;
    if (data.length != 0) {
        NSError *jsonError = nil;
        id body = [NSJSONSerialization JSONObjectWithData:data
                                                   options:NSJSONReadingFragmentsAllowed
                                                     error:&jsonError];
        if ([body isKindOfClass:[NSDictionary class]]) {
            id message = body[@"message"];
            if ([message isKindOfClass:[NSString class]]) detail = message;
        }
        if (detail.length == 0) {
            NSString *plain = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (plain.length != 0) detail = plain;
        }
    }

    if (detail.length == 0) {
        switch (statusCode) {
            case 400: detail = @"Discogs rejected the authorization request (HTTP 400)."; break;
            case 401: detail = @"Discogs rejected the credentials or OAuth signature (HTTP 401)."; break;
            case 403: detail = @"Discogs denied access to this resource (HTTP 403)."; break;
            case 404: detail = @"The requested Discogs resource does not exist (HTTP 404)."; break;
            case 429: detail = @"Discogs rate limit reached (HTTP 429). Wait before making another request."; break;
            default: detail = [NSString stringWithFormat:@"Discogs returned HTTP %ld.", (long)statusCode]; break;
        }
    }
    return [NSString stringWithFormat:@"Discogs API request failed: %@", detail];
}

typedef void (^DiscogsRawRequestCompletion)(NSData * _Nullable data,
                                            NSHTTPURLResponse * _Nullable response,
                                            NSError * _Nullable error);

static void PerformDiscogsRequest(NSString *method,
                                  NSString *path,
                                  NSString *authorizationHeader,
                                  NSData * _Nullable body,
                                  DiscogsRawRequestCompletion completion) {
    NSURL *url = [NSURL URLWithString:[kDiscogsAPIBaseURL stringByAppendingString:path]];
    if (url == nil) {
        completion(nil, nil, DiscogsAPIError(2, @"Could not construct the Discogs API URL."));
        return;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url
                                                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                       timeoutInterval:30.0];
    request.HTTPMethod = method;
    [request setValue:kDiscogsUserAgent forHTTPHeaderField:@"User-Agent"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    if (authorizationHeader.length != 0) {
        [request setValue:authorizationHeader forHTTPHeaderField:@"Authorization"];
    }
    if (body != nil) {
        request.HTTPBody = body;
        [request setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    }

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
            completion(nil, httpResponse, DiscogsAPIError(
                transportError.code,
                [NSString stringWithFormat:@"Network error contacting Discogs: %@", transportError.localizedDescription]));
        } else if (httpResponse == nil) {
            completion(nil, nil, DiscogsAPIError(3, @"Discogs returned no HTTP response."));
        } else if (httpResponse.statusCode < 200 || httpResponse.statusCode >= 300) {
            completion(nil, httpResponse,
                       DiscogsAPIError(httpResponse.statusCode, DiscogsErrorMessage(data, httpResponse.statusCode)));
        } else {
            completion(data ?: [NSData data], httpResponse, nil);
        }
        [session finishTasksAndInvalidate];
    }];
    [task resume];
}

@implementation DiscogsAPIClient

+ (BOOL)hasStoredAuthorization {
    NSString *token = LoadKeychainValue(kAccessTokenAccount, NULL);
    NSString *secret = LoadKeychainValue(kAccessTokenSecretAccount, NULL);
    return token.length != 0 && secret.length != 0;
}

+ (void)beginAuthorizationWithConsumerKey:(NSString *)consumerKey
                            consumerSecret:(NSString *)consumerSecret
                                completion:(DiscogsAuthorizationStartCompletion)completion {
    NSString *key = [consumerKey stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *secret = [consumerSecret stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (key.length == 0 || secret.length == 0) {
        completion(nil, DiscogsAPIError(20, @"Enter both the Discogs consumer key and consumer secret."));
        return;
    }

    NSString *header = OAuthAuthorizationHeader(key, secret, nil, nil, nil, @"oob");
    PerformDiscogsRequest(@"GET", @"/oauth/request_token", header, nil,
        ^(NSData *data, NSHTTPURLResponse *response, NSError *error) {
        if (error != nil) {
            completion(nil, error);
            return;
        }

        NSDictionary<NSString *, NSString *> *values = ParseFormEncodedBody(data);
        NSString *requestToken = values[@"oauth_token"];
        NSString *requestSecret = values[@"oauth_token_secret"];
        if (requestToken.length == 0 || requestSecret.length == 0) {
            completion(nil, DiscogsAPIError(21, @"Discogs did not return a valid OAuth request token."));
            return;
        }

        NSError *keychainError = nil;
        BOOL saved =
            StoreKeychainValue(key, kConsumerKeyAccount, &keychainError) &&
            StoreKeychainValue(secret, kConsumerSecretAccount, &keychainError) &&
            StoreKeychainValue(requestToken, kRequestTokenAccount, &keychainError) &&
            StoreKeychainValue(requestSecret, kRequestTokenSecretAccount, &keychainError);
        if (!saved) {
            completion(nil, keychainError ?: DiscogsAPIError(22, @"Could not save pending Discogs authorization."));
            return;
        }

        NSString *encodedToken = OAuthEncode(requestToken);
        NSString *authorizeURL = [NSString stringWithFormat:@"%@?oauth_token=%@",
                                  kDiscogsAuthorizeURL, encodedToken];
        completion(authorizeURL, nil);
    });
}

+ (void)completeAuthorizationWithVerifier:(NSString *)verifier
                               completion:(DiscogsAuthorizationFinishCompletion)completion {
    NSString *pin = [verifier stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (pin.length == 0) {
        completion(nil, DiscogsAPIError(23, @"Enter the OAuth verifier shown by Discogs after approving the application."));
        return;
    }

    NSError *keychainError = nil;
    NSString *consumerKey = LoadKeychainValue(kConsumerKeyAccount, &keychainError);
    NSString *consumerSecret = LoadKeychainValue(kConsumerSecretAccount, &keychainError);
    NSString *requestToken = LoadKeychainValue(kRequestTokenAccount, &keychainError);
    NSString *requestSecret = LoadKeychainValue(kRequestTokenSecretAccount, &keychainError);
    if (keychainError != nil) {
        completion(nil, keychainError);
        return;
    }
    if (consumerKey.length == 0 || consumerSecret.length == 0 ||
        requestToken.length == 0 || requestSecret.length == 0) {
        completion(nil, DiscogsAPIError(24, @"No pending Discogs authorization was found. Start the Connect Discogs account flow again."));
        return;
    }

    NSString *header = OAuthAuthorizationHeader(consumerKey, consumerSecret,
                                                requestToken, requestSecret, pin, nil);
    PerformDiscogsRequest(@"POST", @"/oauth/access_token", header, nil,
        ^(NSData *data, NSHTTPURLResponse *response, NSError *error) {
        if (error != nil) {
            completion(nil, error);
            return;
        }

        NSDictionary<NSString *, NSString *> *values = ParseFormEncodedBody(data);
        NSString *accessToken = values[@"oauth_token"];
        NSString *accessSecret = values[@"oauth_token_secret"];
        if (accessToken.length == 0 || accessSecret.length == 0) {
            completion(nil, DiscogsAPIError(25, @"Discogs did not return a valid OAuth access token."));
            return;
        }

        NSError *saveError = nil;
        BOOL saved =
            StoreKeychainValue(accessToken, kAccessTokenAccount, &saveError) &&
            StoreKeychainValue(accessSecret, kAccessTokenSecretAccount, &saveError);
        if (!saved) {
            completion(nil, saveError ?: DiscogsAPIError(26, @"Could not save Discogs access credentials."));
            return;
        }

        DeleteKeychainValue(kRequestTokenAccount);
        DeleteKeychainValue(kRequestTokenSecretAccount);

        NSString *identityHeader = OAuthAuthorizationHeader(consumerKey, consumerSecret,
                                                             accessToken, accessSecret, nil, nil);
        PerformDiscogsRequest(@"GET", @"/oauth/identity", identityHeader, nil,
            ^(NSData *identityData, NSHTTPURLResponse *identityResponse, NSError *identityError) {
            if (identityError != nil) {
                completion(nil, identityError);
                return;
            }

            NSError *jsonError = nil;
            id identity = [NSJSONSerialization JSONObjectWithData:identityData ?: [NSData data]
                                                           options:0 error:&jsonError];
            if (jsonError != nil || ![identity isKindOfClass:[NSDictionary class]]) {
                completion(nil, DiscogsAPIError(27,
                    jsonError.localizedDescription ?: @"Discogs identity response was not a JSON object."));
                return;
            }
            completion((NSDictionary *)identity, nil);
        });
    });
}

+ (void)fetchReleaseWithID:(NSString *)releaseID
                completion:(DiscogsReleaseLookupCompletion)completion {
    NSString *trimmedID = [releaseID stringByTrimmingCharactersInSet:
                           NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!IsNumericReleaseID(trimmedID)) {
        completion(nil, nil, DiscogsAPIError(1, @"A Discogs release ID must contain decimal digits only."));
        return;
    }

    NSError *keychainError = nil;
    NSString *consumerKey = LoadKeychainValue(kConsumerKeyAccount, &keychainError);
    NSString *consumerSecret = LoadKeychainValue(kConsumerSecretAccount, &keychainError);
    NSString *accessToken = LoadKeychainValue(kAccessTokenAccount, &keychainError);
    NSString *accessSecret = LoadKeychainValue(kAccessTokenSecretAccount, &keychainError);
    if (keychainError != nil) {
        completion(nil, nil, keychainError);
        return;
    }
    if (consumerKey.length == 0 || consumerSecret.length == 0 ||
        accessToken.length == 0 || accessSecret.length == 0) {
        completion(nil, nil, DiscogsAPIError(28,
            @"Connect your Discogs account first: choose Tagging → Discogger → Connect Discogs account..."));
        return;
    }

    NSString *path = [NSString stringWithFormat:@"/releases/%@", trimmedID];
    NSString *header = OAuthAuthorizationHeader(consumerKey, consumerSecret,
                                                accessToken, accessSecret, nil, nil);
    PerformDiscogsRequest(@"GET", path, header, nil,
        ^(NSData *data, NSHTTPURLResponse *response, NSError *error) {
        if (error != nil) {
            completion(nil, response, error);
            return;
        }

        NSError *jsonError = nil;
        id payload = [NSJSONSerialization JSONObjectWithData:data ?: [NSData data]
                                                       options:0 error:&jsonError];
        if (jsonError != nil || ![payload isKindOfClass:[NSDictionary class]]) {
            NSString *detail = jsonError.localizedDescription ?: @"The response was not a JSON object.";
            completion(nil, response, DiscogsAPIError(4,
                [NSString stringWithFormat:@"Could not parse Discogs release JSON: %@", detail]));
            return;
        }

        completion((NSDictionary *)payload, response, nil);
    });
}

@end
