// SPDX-License-Identifier: Apache-2.0
// Test-only virtual hinge for Xcode's iOS simulator. Never link into a wallet target.
// Simulator protocol references: https://github.com/artemnovichkov/hinge#how-it-works
// https://github.com/appium/WebDriverAgent/blob/master/WebDriverAgentLib/Categories/XCUIDevice%2BFBHinge.m
#import <Foundation/Foundation.h>
#import <mach/mach_time.h>
#import <TargetConditionals.h>
#if !TARGET_OS_SIMULATOR || !TARGET_OS_IOS
#error This fixture can only run in an iOS simulator.
#endif

// Xcode 27.2 simulator SPI. Linking here keeps any SDK incompatibility local
// to the test executable. Only the app's own UIHinge observation proves success.
extern CFDataRef IOCFSerialize(CFTypeRef, CFOptionFlags);
extern CFTypeRef IOHIDEventSystemClientCreate(CFAllocatorRef);
extern CFTypeRef IOHIDEventCreateVendorDefinedEvent(
    CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t, const uint8_t *, CFIndex, uint32_t);
extern void IOHIDEventSystemClientDispatchEvent(CFTypeRef, CFTypeRef);

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 3) return 64;
        NSDictionary *env = NSProcessInfo.processInfo.environment;
        if (![env[@"SIMULATOR_MODEL_IDENTIFIER"] isEqual:@"iPhone19,4"] ||
            ![env[@"SIMULATOR_UDID"] isEqual:@(argv[1])]) return 65;
        NSNumber *angle = @{@"closed": @0, @"partial": @90, @"open": @180}[@(argv[2])];
        if (!angle) return 64;

        NSDictionary *sample = @{
            @"source": @"hinge-slider-control", @"type": @"range",
            @"value": angle, @"provider": @"com.apple.Virtualization.VirtualMachines"
        };
        CFDataRef bytes = IOCFSerialize((__bridge CFDictionaryRef)sample, 1);
        if (!bytes) return 66;
        CFTypeRef reading = IOHIDEventCreateVendorDefinedEvent(
            NULL, mach_absolute_time(), 0xff61, 0x5b, 0,
            CFDataGetBytePtr(bytes), CFDataGetLength(bytes), 0);
        CFRelease(bytes);
        if (!reading) return 67;
        CFTypeRef sensor = IOHIDEventSystemClientCreate(NULL);
        if (!sensor) {
            CFRelease(reading);
            return 68;
        }
        IOHIDEventSystemClientDispatchEvent(sensor, reading);
        CFRelease(sensor);
        CFRelease(reading);
        return 0;
    }
}
