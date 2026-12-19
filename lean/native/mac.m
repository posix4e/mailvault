// What a command on a Mac needs from the system and Lean has not: one HTTPS request, a passphrase typed without being
// shown, and the Keychain. Secrets go through none of a command line, the environment or a file.
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <lean/lean.h>
#include <readpassphrase.h>

static NSString *text(b_lean_obj_arg s) { return [NSString stringWithUTF8String:lean_string_cstr(s)] ?: @""; }
static lean_obj_res bytes(NSData *d) {
  lean_object *o = lean_alloc_sarray(1, d.length, d.length);
  memcpy(lean_sarray_cptr(o), d.bytes, d.length);
  return o;
}
static lean_obj_res fail(NSString *why) { return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string(why.UTF8String))); }

/// A redirect is an answer here: it is how Cloudflare Access says that the sign-in has run out.
@interface MVNoRedirect : NSObject <NSURLSessionTaskDelegate>
@end
@implementation MVNoRedirect
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t willPerformHTTPRedirection:(NSHTTPURLResponse *)r
        newRequest:(NSURLRequest *)q completionHandler:(void (^)(NSURLRequest *))done { done(nil); }
@end

/// The status in two bytes, then the body. `headers` is name, value, name, value.
LEAN_EXPORT lean_obj_res mvault_http(b_lean_obj_arg method, b_lean_obj_arg url, b_lean_obj_arg headers, b_lean_obj_arg body) {
  @autoreleasepool {
    NSURL *u = [NSURL URLWithString:text(url)];
    if (!u) return fail(@"not an address");
    NSMutableURLRequest *q = [NSMutableURLRequest requestWithURL:u];
    q.HTTPMethod = text(method);
    q.timeoutInterval = 60;
    for (size_t i = 0; i + 1 < lean_array_size(headers); i += 2)
      [q setValue:text(lean_array_get_core(headers, i + 1)) forHTTPHeaderField:text(lean_array_get_core(headers, i))];
    if (lean_sarray_size(body)) q.HTTPBody = [NSData dataWithBytes:lean_sarray_cptr(body) length:lean_sarray_size(body)];
    NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    c.HTTPShouldSetCookies = NO;
    c.URLCache = nil;
    NSURLSession *s = [NSURLSession sessionWithConfiguration:c delegate:[MVNoRedirect new] delegateQueue:nil];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSData *got = nil;
    __block NSInteger status = 0;
    __block NSError *error = nil;
    [[s dataTaskWithRequest:q completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
      got = d; error = e;
      if ([r isKindOfClass:NSHTTPURLResponse.class]) status = ((NSHTTPURLResponse *)r).statusCode;
      dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    [s finishTasksAndInvalidate];
    if (error) return fail([NSString stringWithFormat:@"no answer (%@ %ld)", error.domain, (long)error.code]);
    uint8_t head[2] = {(uint8_t)(status >> 8), (uint8_t)status};
    NSMutableData *all = [NSMutableData dataWithBytes:head length:2];
    [all appendData:got ?: NSData.data];
    return lean_io_result_mk_ok(bytes(all));
  }
}

/// Typed at the terminal, with nothing shown. Fails when there is no terminal.
LEAN_EXPORT lean_obj_res mvault_read_secret(b_lean_obj_arg prompt) {
  char buffer[1024];
  if (!readpassphrase(lean_string_cstr(prompt), buffer, sizeof buffer, RPP_REQUIRE_TTY)) return fail(@"no terminal to type at");
  lean_object *s = lean_mk_string(buffer);
  memset_s(buffer, sizeof buffer, 0, sizeof buffer);
  return lean_io_result_mk_ok(s);
}

static NSMutableDictionary *item(b_lean_obj_arg service, b_lean_obj_arg account) {
  return [@{(id)kSecClass: (id)kSecClassGenericPassword, (id)kSecAttrService: text(service), (id)kSecAttrAccount: text(account)} mutableCopy];
}
/// Replaces what was there.
LEAN_EXPORT lean_obj_res mvault_keychain_put(b_lean_obj_arg service, b_lean_obj_arg account, b_lean_obj_arg value) {
  @autoreleasepool {
    NSMutableDictionary *q = item(service, account);
    SecItemDelete((CFDictionaryRef)q);
    q[(id)kSecValueData] = [NSData dataWithBytes:lean_sarray_cptr(value) length:lean_sarray_size(value)];
    q[(id)kSecAttrSynchronizable] = @NO;
    OSStatus s = SecItemAdd((CFDictionaryRef)q, NULL);
    return s == errSecSuccess ? lean_io_result_mk_ok(lean_box(0)) : fail([NSString stringWithFormat:@"the Keychain refused (%d)", (int)s]);
  }
}
/// Empty when there is none.
LEAN_EXPORT lean_obj_res mvault_keychain_get(b_lean_obj_arg service, b_lean_obj_arg account) {
  @autoreleasepool {
    NSMutableDictionary *q = item(service, account);
    q[(id)kSecReturnData] = @YES;
    CFTypeRef out = NULL;
    OSStatus s = SecItemCopyMatching((CFDictionaryRef)q, &out);
    if (s == errSecItemNotFound) return lean_io_result_mk_ok(bytes(NSData.data));
    if (s != errSecSuccess) return fail([NSString stringWithFormat:@"the Keychain refused (%d)", (int)s]);
    return lean_io_result_mk_ok(bytes(CFBridgingRelease(out)));
  }
}
LEAN_EXPORT lean_obj_res mvault_keychain_delete(b_lean_obj_arg service, b_lean_obj_arg account) {
  @autoreleasepool {
    SecItemDelete((CFDictionaryRef)item(service, account));
    return lean_io_result_mk_ok(lean_box(0));
  }
}
