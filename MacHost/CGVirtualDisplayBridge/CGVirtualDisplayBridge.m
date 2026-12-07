// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

#import "CGVirtualDisplayBridge.h"
#import <objc/runtime.h>

// Informal selector protocols matching verified CoreGraphics runtime ABI on macOS (uint32_t / double).
@protocol GECGVirtualDisplayModeProtocol <NSObject>
- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height refreshRate:(double)refreshRate;
@end

@protocol GECGVirtualDisplaySettingsProtocol <NSObject>
@property (nonatomic, assign) uint32_t hiDPI;
@property (nonatomic, strong) NSArray *modes;
@end

@protocol GECGVirtualDisplayDescriptorProtocol <NSObject>
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) uint32_t maxPixelsWide;
@property (nonatomic, assign) uint32_t maxPixelsHigh;
@property (nonatomic, assign) CGSize sizeInMillimeters;
@property (nonatomic, assign) uint32_t serialNum;
@property (nonatomic, assign) uint32_t productID;
@property (nonatomic, assign) uint32_t vendorID;
@property (nonatomic, assign) CGPoint redPrimary;
@property (nonatomic, assign) CGPoint greenPrimary;
@property (nonatomic, assign) CGPoint bluePrimary;
@property (nonatomic, assign) CGPoint whitePoint;
@property (nonatomic, copy, nullable) void (^terminationHandler)(id display, id _Nullable error);
@end

@protocol GECGVirtualDisplayProtocol <NSObject>
@property (nonatomic, readonly) CGDirectDisplayID displayID;
- (nullable instancetype)initWithDescriptor:(id)descriptor;
- (BOOL)applySettings:(id)settings;
@end

@interface GEVirtualDisplayHandle ()
@property (nonatomic, strong, nullable) id<GECGVirtualDisplayProtocol> displayObject;
@property (nonatomic, assign, readwrite) CGDirectDisplayID displayID;
@property (nonatomic, assign, readwrite) uint32_t logicalWidth;
@property (nonatomic, assign, readwrite) uint32_t logicalHeight;
@property (nonatomic, assign, readwrite) BOOL hiDPI;
@end

@implementation GEVirtualDisplayHandle

+ (BOOL)isRuntimeAvailable {
    return NSClassFromString(@"CGVirtualDisplay") != Nil
        && NSClassFromString(@"CGVirtualDisplayDescriptor") != Nil
        && NSClassFromString(@"CGVirtualDisplaySettings") != Nil
        && NSClassFromString(@"CGVirtualDisplayMode") != Nil;
}

- (nullable instancetype)initWithName:(NSString *)name
                         logicalWidth:(uint32_t)logicalWidth
                        logicalHeight:(uint32_t)logicalHeight
                                hiDPI:(BOOL)hiDPI
                          refreshRate:(double)refreshRate
                    sizeInMillimeters:(CGSize)sizeInMillimeters
                   terminationHandler:(nullable void (^)(void))terminationHandler {
    self = [super init];
    if (!self) {
        return nil;
    }

    Class displayClass = NSClassFromString(@"CGVirtualDisplay");
    Class descriptorClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class settingsClass = NSClassFromString(@"CGVirtualDisplaySettings");
    Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");

    if (!displayClass || !descriptorClass || !settingsClass || !modeClass) {
        return nil;
    }

    uint32_t scale = hiDPI ? 2 : 1;
    uint32_t pixelWidth = logicalWidth * scale;
    uint32_t pixelHeight = logicalHeight * scale;

    id<GECGVirtualDisplayDescriptorProtocol> descriptor = [[descriptorClass alloc] init];
    descriptor.name = name;
    descriptor.maxPixelsWide = pixelWidth;
    descriptor.maxPixelsHigh = pixelHeight;
    descriptor.sizeInMillimeters = sizeInMillimeters;
    descriptor.vendorID = 0x4745;  // "GE"
    descriptor.productID = 0x0001;
    descriptor.serialNum = 0x0001;
    descriptor.queue = dispatch_get_main_queue();

    // Display P3 chromaticity primaries for accurate color workflows in PhotoCraft.
    descriptor.redPrimary = CGPointMake(0.680, 0.320);
    descriptor.greenPrimary = CGPointMake(0.265, 0.690);
    descriptor.bluePrimary = CGPointMake(0.150, 0.060);
    descriptor.whitePoint = CGPointMake(0.3127, 0.3290);

    if (terminationHandler) {
        descriptor.terminationHandler = ^(id _display, id _Nullable _error) {
            (void)_display;
            (void)_error;
            terminationHandler();
        };
    }

    id<GECGVirtualDisplayProtocol> display = [[displayClass alloc] initWithDescriptor:descriptor];
    if (!display) {
        return nil;
    }

    id<GECGVirtualDisplayModeProtocol> primaryMode =
        [[modeClass alloc] initWithWidth:logicalWidth height:logicalHeight refreshRate:refreshRate];

    NSMutableArray *modes = [NSMutableArray arrayWithObject:primaryMode];
    if (hiDPI) {
        // Also expose native 1x pixel dimensions so macOS WindowServer can negotiate Retina scaling cleanly.
        id<GECGVirtualDisplayModeProtocol> backingMode =
            [[modeClass alloc] initWithWidth:pixelWidth height:pixelHeight refreshRate:refreshRate];
        if (backingMode) {
            [modes addObject:backingMode];
        }
    }

    id<GECGVirtualDisplaySettingsProtocol> settings = [[settingsClass alloc] init];
    settings.hiDPI = hiDPI ? 1 : 0;
    settings.modes = modes;

    if (![display applySettings:settings]) {
        return nil;
    }

    _displayObject = display;
    _displayID = display.displayID;
    _logicalWidth = logicalWidth;
    _logicalHeight = logicalHeight;
    _hiDPI = hiDPI;

    return self;
}

- (void)invalidate {
    self.displayObject = nil;
    self.displayID = kCGNullDirectDisplay;
}

- (void)dealloc {
    _displayObject = nil;
}

@end
