// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

#ifndef CGVirtualDisplayBridge_h
#define CGVirtualDisplayBridge_h

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// Runtime-bound handle around macOS CoreGraphics virtual display classes.
/// Resolves classes dynamically via `NSClassFromString` so there is no link-time
/// private-symbol dependency and graceful failure if unavailable.
@interface GEVirtualDisplayHandle : NSObject

@property (nonatomic, readonly) CGDirectDisplayID displayID;
@property (nonatomic, readonly) uint32_t logicalWidth;
@property (nonatomic, readonly) uint32_t logicalHeight;
@property (nonatomic, readonly) BOOL hiDPI;

/// Returns YES if CoreGraphics virtual display classes are available at runtime.
+ (BOOL)isRuntimeAvailable;

/// Creates and activates a virtual display. Returns nil if creation or mode application fails.
/// - Parameters:
///   - name: Display name shown in macOS System Settings -> Displays.
///   - logicalWidth: Logical UI width in points (e.g. 1194 for 11" iPad @ 2x).
///   - logicalHeight: Logical UI height in points (e.g. 834 for 11" iPad @ 2x).
///   - hiDPI: When YES, exposes a 2x Retina backing store (`logicalWidth * 2` x `logicalHeight * 2`).
///   - refreshRate: Target refresh rate in Hz (e.g. 60.0).
///   - sizeInMillimeters: Physical dimensions for accurate macOS DPI scaling.
///   - terminationHandler: Optional callback fired if WindowServer terminates the display.
- (nullable instancetype)initWithName:(NSString *)name
                         logicalWidth:(uint32_t)logicalWidth
                        logicalHeight:(uint32_t)logicalHeight
                                hiDPI:(BOOL)hiDPI
                          refreshRate:(double)refreshRate
                    sizeInMillimeters:(CGSize)sizeInMillimeters
                   terminationHandler:(nullable void (^)(void))terminationHandler;

/// Tears down the virtual display immediately. Also called automatically on dealloc.
- (void)invalidate;

@end

NS_ASSUME_NONNULL_END

#endif /* CGVirtualDisplayBridge_h */
