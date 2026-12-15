#import "ClassicProbe.h"
#import <CoreBluetooth/CoreBluetooth.h>
#import <objc/runtime.h>

// Selectors observed in the installed CoreBluetooth framework. Check before use.
@protocol PSClassicManager
- (instancetype)initWithQueue:(dispatch_queue_t)queue options:(NSDictionary *)options;
- (NSArray *)retrievePairedPeersWithOptions:(NSDictionary *)options;
@end
@protocol PSClassicPeer
- (NSString *)addressString;
- (void)openL2CAPChannel:(uint16_t)psm;
- (CBL2CAPChannel *)channelWithPSM:(uint16_t)psm;
- (void)closeL2CAPChannel:(uint16_t)psm;
@end

static void pump(double seconds) {
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}
static NSString *canonical(NSString *address) {
    return [[address stringByReplacingOccurrencesOfString:@"-" withString:@":"] lowercaseString];
}
NSDictionary *PSProbeClassic(NSString *address, NSArray<NSData *> *startup,
                             NSArray<NSData *> *subscriptions, NSArray<NSData *> *stops,
                             double seconds, void (^incoming)(NSData *)) {
    if (!NSThread.isMainThread || !isfinite(seconds) || seconds <= 0 || seconds > 3600 ||
        !address.length || stops.count != subscriptions.count) return @{@"stage": @"invalidArguments"};
    Class cls = NSClassFromString(@"CBClassicManager");
    if (![cls instancesRespondToSelector:@selector(initWithQueue:options:)] ||
        ![cls instancesRespondToSelector:@selector(retrievePairedPeersWithOptions:)])
        return @{@"stage": @"managerUnavailable"};
    id manager = [(id<PSClassicManager>)[cls alloc] initWithQueue:dispatch_get_main_queue() options:@{}];
    pump(0.5);
    id peer = nil;
    for (id item in [(id<PSClassicManager>)manager retrievePairedPeersWithOptions:@{}]) {
        if ([item respondsToSelector:@selector(addressString)] &&
            [canonical([item addressString]) isEqualToString:canonical(address)]) { peer = item; break; }
    }
    if (!peer) return @{@"stage": @"pairedPeerUnavailable"};
    if (![peer respondsToSelector:@selector(channelWithPSM:)] || ![peer respondsToSelector:@selector(openL2CAPChannel:)] ||
        ![peer respondsToSelector:@selector(closeL2CAPChannel:)]) return @{@"stage": @"channelAPIUnavailable"};
    id<PSClassicPeer> selected = peer;
    uint16_t psm = 0x1001;
    if ([selected channelWithPSM:psm]) return @{@"stage": @"preexistingChannel"};
    [selected openL2CAPChannel:psm];
    CBL2CAPChannel *channel = nil;
    for (int i=0; !channel && i<100; i++) { pump(0.05); channel = [selected channelWithPSM:psm]; }
    if (!channel) return @{@"stage": @"channelUnavailable"};
    NSInputStream *input = channel.inputStream;
    NSOutputStream *output = channel.outputStream;
    [input open]; [output open];
    NSUInteger sent = 0, reads = 0, stopped = 0, started = 0;
    NSString *stage = @"capture";
    for (NSData *packet in [startup arrayByAddingObjectsFromArray:subscriptions]) {
        NSInteger n = [output write:packet.bytes maxLength:packet.length];
        if (n != (NSInteger)packet.length) { stage = @"writeFailed"; break; }
        sent++;
        if (sent > startup.count) started++;
        pump(0.2);
    }
    double end = NSProcessInfo.processInfo.systemUptime + seconds;
    uint8_t bytes[8192];
    while ([stage isEqual:@"capture"] && NSProcessInfo.processInfo.systemUptime < end) {
        if ([input hasBytesAvailable]) {
            NSInteger n = [input read:bytes maxLength:sizeof(bytes)];
            if (n <= 0) { stage = @"streamEnded"; break; }
            incoming([NSData dataWithBytes:bytes length:n]); reads++;
        } else {
            if (input.streamStatus == NSStreamStatusAtEnd || input.streamStatus == NSStreamStatusError) {
                stage = @"streamEnded"; break;
            }
            pump(0.005);
        }
    }
    for (NSUInteger i=0; i<started; i++) {
        NSData *packet = stops[i];
        if ([output write:packet.bytes maxLength:packet.length] == (NSInteger)packet.length) stopped++;
    }
    [input close]; [output close]; [selected closeL2CAPChannel:psm];
    // Keep the owning manager alive throughout the run, including cleanup.
    (void)[manager class];
    return @{@"stage": stage, @"sent": @(sent), @"reads": @(reads), @"stopWrites": @(stopped)};
}
