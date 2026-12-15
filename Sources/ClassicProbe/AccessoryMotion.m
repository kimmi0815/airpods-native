#import "ClassicProbe.h"
#import <CoreMotion/CoreMotion.h>
#import <objc/runtime.h>

@protocol PSAccessoryMotion
- (double)_audioAccessoryDeviceMotionUpdateInterval;
- (void)_setAudioAccessoryDeviceMotionUpdateInterval:(double)period;
- (void)_startAudioAccessoryDeviceMotionUpdatesToQueue:(NSOperationQueue *)queue
                                      lowLatencyMode:(BOOL)lowLatency
                                         withHandler:(void (^)(id, NSError *))handler;
- (void)_stopAudioAccessoryDeviceMotionUpdates;
@end

NSDictionary *PSProbeMotionInterval(double period, double seconds) {
    if (!NSThread.isMainThread || !isfinite(period) || period < 0.001 || period > 1 ||
        !isfinite(seconds) || seconds < 0.1 || seconds > 60) return @{@"stage": @"invalidArguments"};
    Class cls = NSClassFromString(@"CMAudioAccessoryManager");
    for (NSString *name in @[@"_audioAccessoryDeviceMotionUpdateInterval", @"_setAudioAccessoryDeviceMotionUpdateInterval:",
                             @"_startAudioAccessoryDeviceMotionUpdatesToQueue:lowLatencyMode:withHandler:",
                             @"_stopAudioAccessoryDeviceMotionUpdates"])
        if (![cls instancesRespondToSelector:NSSelectorFromString(name)]) return @{@"stage": @"methodUnavailable"};
    id<PSAccessoryMotion> manager = [[cls alloc] init];
    double prior = [manager _audioAccessoryDeviceMotionUpdateInterval];
    [manager _setAudioAccessoryDeviceMotionUpdateInterval:period];
    double readback = [manager _audioAccessoryDeviceMotionUpdateInterval];
    NSMutableArray *times = [NSMutableArray array];
    NSMutableSet *types = [NSMutableSet set];
    __block NSString *failure = nil;
    [manager _startAudioAccessoryDeviceMotionUpdatesToQueue:[NSOperationQueue mainQueue] lowLatencyMode:YES
                                              withHandler:^(id item, NSError *error) {
        if (error) { failure = [NSString stringWithFormat:@"%@:%ld", error.domain,(long)error.code]; return; }
        if (!item) return;
        [types addObject:NSStringFromClass([item class])];
        if ([item isKindOfClass:[CMLogItem class]]) [times addObject:@([(CMLogItem *)item timestamp])];
    }];
    double until = NSProcessInfo.processInfo.systemUptime + seconds;
    while (!failure && NSProcessInfo.processInfo.systemUptime < until)
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    [manager _stopAudioAccessoryDeviceMotionUpdates];
    [manager _setAudioAccessoryDeviceMotionUpdateInterval:prior];
    return @{@"requestedSeconds": @(period), @"readBackSeconds": @(readback),
             @"priorSeconds": @(prior), @"types": types.allObjects, @"timestamps": [times copy],
             @"error": failure ?: NSNull.null};
}

@protocol PSIndividualMotion
- (BOOL)_isAudioAccessoryAccelerometerAvailable;
- (BOOL)_isAudioAccessoryGyroAvailable;
- (BOOL)_isAudioAccessoryPPGAvailable;
- (void)_startAudioAccessoryAccelerometerUpdatesToQueue:(NSOperationQueue *)q withHandler:(void (^)(id,NSError *))h;
- (void)_startAudioAccessoryGyroUpdatesToQueue:(NSOperationQueue *)q withHandler:(void (^)(id,NSError *))h;
- (void)_startAudioAccessoryPPGUpdatesToQueue:(NSOperationQueue *)q withHandler:(void (^)(id,NSError *))h;
- (void)_stopAudioAccessoryAccelerometerUpdates;
- (void)_stopAudioAccessoryGyroUpdates;
- (void)_stopAudioAccessoryPPGUpdates;
@end

NSDictionary *PSProbeIndividualSensors(double seconds) {
    if (!NSThread.isMainThread || !isfinite(seconds) || seconds < 0.1 || seconds > 60) return @{@"stage": @"invalidArguments"};
    Class cls = NSClassFromString(@"CMAudioAccessoryManager");
    for (NSString *sensor in @[@"Accelerometer",@"Gyro",@"PPG"]) {
        for (NSString *format in @[@"_isAudioAccessory%@Available", @"_startAudioAccessory%@UpdatesToQueue:withHandler:", @"_stopAudioAccessory%@Updates"]) {
            if (![cls instancesRespondToSelector:NSSelectorFromString([NSString stringWithFormat:format,sensor])])
                return @{@"stage": @"methodUnavailable", @"sensor": sensor};
        }
    }
    id<PSIndividualMotion> manager = [[cls alloc] init];
    NSMutableDictionary *samples = [NSMutableDictionary dictionary], *errors = [NSMutableDictionary dictionary];
    NSOperationQueue *q = NSOperationQueue.mainQueue;
    typedef void (^Callback)(id, NSError *);
    Callback (^record)(NSString *) = ^Callback(NSString *key) {
        NSMutableArray *readings = [NSMutableArray array];
        samples[key] = readings;
        return ^(id item, NSError *error) {
            if (error) { errors[key] = [NSString stringWithFormat:@"%@:%ld",error.domain,(long)error.code]; return; }
            if (!item) return;
            NSMutableDictionary *r = [@{@"type": NSStringFromClass([item class])} mutableCopy];
            if ([item isKindOfClass:CMLogItem.class]) r[@"timestamp"] = @([(CMLogItem *)item timestamp]);
            if ([item isKindOfClass:CMAccelerometerData.class]) {
                CMAcceleration v = [(CMAccelerometerData *)item acceleration]; r[@"axes"] = @[@(v.x),@(v.y),@(v.z)];
            } else if ([item isKindOfClass:CMGyroData.class]) {
                CMRotationRate v = [(CMGyroData *)item rotationRate]; r[@"axes"] = @[@(v.x),@(v.y),@(v.z)];
            } else if ([item isKindOfClass:NSData.class]) r[@"payload"] = [item base64EncodedStringWithOptions:0];
            [readings addObject:r];
        };
    };
    [manager _startAudioAccessoryAccelerometerUpdatesToQueue:q withHandler:record(@"accel")];
    [manager _startAudioAccessoryGyroUpdatesToQueue:q withHandler:record(@"gyro")];
    [manager _startAudioAccessoryPPGUpdatesToQueue:q withHandler:record(@"ppg")];
    double end = NSProcessInfo.processInfo.systemUptime + seconds;
    while (NSProcessInfo.processInfo.systemUptime < end)
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    NSDictionary *available = @{@"accel": @([manager _isAudioAccessoryAccelerometerAvailable]),
                                @"gyro": @([manager _isAudioAccessoryGyroAvailable]), @"ppg": @([manager _isAudioAccessoryPPGAvailable])};
    [manager _stopAudioAccessoryAccelerometerUpdates];
    [manager _stopAudioAccessoryGyroUpdates];
    [manager _stopAudioAccessoryPPGUpdates];
    return @{@"available": available, @"seconds": @(seconds), @"samples": samples, @"errors": errors};
}
