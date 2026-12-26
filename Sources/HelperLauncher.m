/*
 * iOS has no public way for an app to start an extension of its own without showing something. NSExtension is what the
 * system itself uses, and other apps which are not from the App Store: LiveContainer, Leviidev's Husk and XeniOS.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#import "HelperLauncher.h"

#include <dlfcn.h>
#include <signal.h>

@interface NSExtension : NSObject
+ (nullable instancetype)extensionWithIdentifier:(NSString *)identifier error:(NSError **)error;
- (void)beginExtensionRequestWithInputItems:(NSArray *)items completion:(void (^)(NSUUID *request))completion;
- (void)setRequestCompletionBlock:(void (^)(NSUUID *request, NSArray *items))block;
- (void)setRequestCancellationBlock:(void (^)(NSUUID *request, NSError *error))block;
- (void)setRequestInterruptionBlock:(void (^)(NSUUID *request))block;
- (void)_kill:(int)signal;
@end

@implementation HelperLauncher {
    NSExtension *_extension;
    void (^_finished)(NSDictionary *, NSString *);
}

+ (NSString *)identifierOfHelper:(NSString *)name {
    NSURL *helper = [[NSBundle.mainBundle.builtInPlugInsURL URLByAppendingPathComponent:name]
        URLByAppendingPathExtension:@"appex"];
    return helper ? [NSBundle bundleWithURL:helper].bundleIdentifier : nil;
}

- (instancetype)initWithHelper:(NSString *)identifier
                       message:(NSDictionary *)message
                      finished:(void (^)(NSDictionary *, NSString *))finished {
    self = [super init];
    _finished = finished;
    if (!NSClassFromString(@"NSExtension")) {
        dlopen("/System/Library/Frameworks/ExtensionFoundation.framework/ExtensionFoundation", RTLD_NOW);
    }
    NSError *error = nil;
    _extension = [NSClassFromString(@"NSExtension") extensionWithIdentifier:identifier error:&error];
    if (!_extension) {
        [self finish:nil problem:[NSString stringWithFormat:@"iOS did not find the helper: %@",
                                                            error.localizedDescription ?: @"it has no NSExtension."]];
        return self;
    }
    /* Any of these can come first, on any thread. */
    __weak HelperLauncher *launcher = self;
    [_extension setRequestCompletionBlock:^(NSUUID *request, NSArray *items) {
        NSExtensionItem *item = items.firstObject;
        NSDictionary *answer = [item isKindOfClass:NSExtensionItem.class] ? item.userInfo : nil;
        [launcher finish:answer problem:@"The helper ended without an answer."];
    }];
    [_extension setRequestCancellationBlock:^(NSUUID *request, NSError *reason) {
        [launcher finish:nil problem:[NSString stringWithFormat:@"The helper stopped: %@",
                                                                reason.localizedDescription ?: @"iOS ended it."]];
    }];
    [_extension setRequestInterruptionBlock:^(NSUUID *request) {
        [launcher finish:nil problem:@"The helper stopped before it was done."];
    }];
    NSExtensionItem *item = [[NSExtensionItem alloc] init];
    item.userInfo = message;
    [_extension beginExtensionRequestWithInputItems:@[ item ] completion:^(NSUUID *request) {
        if (!request) {
            [launcher finish:nil problem:@"iOS did not start the helper."];
        }
    }];
    return self;
}

- (void)finish:(NSDictionary *)answer problem:(NSString *)problem {
    dispatch_async(dispatch_get_main_queue(), ^{
        void (^finished)(NSDictionary *, NSString *) = self->_finished;
        self->_finished = nil;
        if (finished) {
            finished(answer, answer ? nil : problem);
        }
    });
}

- (void)stop {
    _finished = nil;
    if ([_extension respondsToSelector:@selector(_kill:)]) {
        [_extension _kill:SIGKILL];
    }
}

+ (BOOL)registerTask:(NSString *)identifier handler:(void (^)(BGTask *))handler {
    @try {
        return [BGTaskScheduler.sharedScheduler registerForTaskWithIdentifier:identifier
                                                                   usingQueue:dispatch_get_main_queue()
                                                                launchHandler:handler];
    } @catch (NSException *exception) {
        return NO;
    }
}

@end
