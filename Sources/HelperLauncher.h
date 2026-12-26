/*
 * Starts the app extension in this app, and some other things that Swift cannot do.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#import <BackgroundTasks/BackgroundTasks.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface HelperLauncher : NSObject

/* The ID that the extension with this file name has here, as tools like SideStore change it. NULL if it is not there. */
+ (nullable NSString *)identifierOfHelper:(NSString *)name;

/* Starts it with a message, and calls back once on the main thread: with its answer, or with why there is none. */
- (instancetype)initWithHelper:(NSString *)identifier
                       message:(NSDictionary *)message
                      finished:(void (^)(NSDictionary *_Nullable answer, NSString *_Nullable problem))finished;
/* Ends the helper, without a call back. */
- (void)stop;

/* Whether iOS allows this kind of task. It raises an exception for some that it does not. */
+ (BOOL)registerTask:(NSString *)identifier handler:(void (^)(BGTask *task))handler;

@end

NS_ASSUME_NONNULL_END
