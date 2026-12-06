#import "DiscogsAPIClient.h"

static NSString * const kDiscogsAPIBaseURL = @"https://api.discogs.com";
static NSString * const kDiscogsUserAgent =
    @"foo_discogger/1.0.22.3 (foobar2000 macOS; Apple Silicon)";

static NSError *DiscogsAPIError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"com.andruce.foo-discogger.discogs-api"
                               code:code
                           userInfo:@{ NSLocalizedDescriptionKey: message ?: @"Discogs API request failed." }];
}

static BOOL IsNumericReleaseID(NSString *releaseID) {
    if (releaseID.length == 0) return NO;

    NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
    return [releaseID rangeOfCharacterFromSet:nonDigits].location == NSNotFound;
}

static NSString *HeaderValue(NSDictionary *headers, NSString *wantedName) {
    for (id key in headers) {
        if ([[key description] caseInsensitiveCompare:wantedName] == NSOrderedSame) {
            return [headers[key] description];
        }
    }
    return @"";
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
            if ([message isKindOfClass:[NSString class]]) {
                detail = message;
            }
        }
    }

    if (detail.length == 0) {
        switch (statusCode) {
            case 401:
                detail = @"Discogs rejected the request as unauthorized. OAuth or another supported API credential may be required.";
                break;
            case 404:
                detail = @"The requested Discogs release does not exist (HTTP 404).";
                break;
            case 429:
                detail = @"Discogs rate limit reached (HTTP 429). Wait before making another request.";
                break;
            default:
                detail = [NSString stringWithFormat:@"Discogs returned HTTP %ld.", (long)statusCode];
                break;
        }
    }

    return [NSString stringWithFormat:@"Discogs API request failed: %@", detail];
}

@implementation DiscogsAPIClient

+ (void)fetchReleaseWithID:(NSString *)releaseID
                completion:(DiscogsReleaseLookupCompletion)completion {
    NSString *trimmedID = [releaseID stringByTrimmingCharactersInSet:
                           [NSCharacterSet whitespaceAndNewlineCharacterSet]];

    if (!IsNumericReleaseID(trimmedID)) {
        completion(nil, nil, DiscogsAPIError(
            1, @"A Discogs release ID must contain decimal digits only."));
        return;
    }

    NSString *path = [NSString stringWithFormat:@"/releases/%@", trimmedID];
    NSURL *url = [NSURL URLWithString:[kDiscogsAPIBaseURL stringByAppendingString:path]];
    if (url == nil) {
        completion(nil, nil, DiscogsAPIError(2, @"Could not construct the Discogs API URL."));
        return;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url
                                                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                       timeoutInterval:30.0];
    request.HTTPMethod = @"GET";
    [request setValue:kDiscogsUserAgent forHTTPHeaderField:@"User-Agent"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];

    NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    configuration.URLCache = nil;
    configuration.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;

    NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration];
    NSURLSessionDataTask *task =
        [session dataTaskWithRequest:request
                   completionHandler:^(NSData *data, NSURLResponse *response, NSError *transportError) {
        NSHTTPURLResponse *httpResponse =
            [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;

        if (transportError != nil) {
            completion(nil, httpResponse, DiscogsAPIError(
                transportError.code,
                [NSString stringWithFormat:@"Network error contacting Discogs: %@", transportError.localizedDescription]));
            [session finishTasksAndInvalidate];
            return;
        }

        if (httpResponse == nil) {
            completion(nil, nil, DiscogsAPIError(3, @"Discogs returned no HTTP response."));
            [session finishTasksAndInvalidate];
            return;
        }

        NSInteger statusCode = httpResponse.statusCode;
        if (statusCode < 200 || statusCode >= 300) {
            completion(nil, httpResponse,
                       DiscogsAPIError(statusCode, DiscogsErrorMessage(data, statusCode)));
            [session finishTasksAndInvalidate];
            return;
        }

        NSError *jsonError = nil;
        id payload = [NSJSONSerialization JSONObjectWithData:data ?: [NSData data]
                                                       options:NSJSONReadingFragmentsAllowed
                                                         error:&jsonError];
        if (jsonError != nil || ![payload isKindOfClass:[NSDictionary class]]) {
            NSString *detail = jsonError.localizedDescription ?: @"The response was not a JSON object.";
            completion(nil, httpResponse,
                       DiscogsAPIError(4, [NSString stringWithFormat:@"Could not parse Discogs release JSON: %@", detail]));
            [session finishTasksAndInvalidate];
            return;
        }

        completion((NSDictionary *)payload, httpResponse, nil);
        [session finishTasksAndInvalidate];
    }];

    [task resume];
}

@end
