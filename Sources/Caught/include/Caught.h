#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs the block. What Objective-C raised in it is handed back, and nothing when it ran through.
/// Swift cannot catch such a thing itself: uncaught, it ends the app.
NSException * _Nullable DSCaught(NS_NOESCAPE void (^block)(void)) NS_SWIFT_NAME(caught(_:));

NS_ASSUME_NONNULL_END
