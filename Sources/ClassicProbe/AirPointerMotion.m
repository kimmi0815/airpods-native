// Adapted from Andy Gao's AirPointer, CaseSustainedRenewal.m (MIT).
// Only the owned L2CAP session and two transient motion subscriptions are used.
#import "ClassicProbe.h"
#import <IOBluetooth/IOBluetooth.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import <AVFoundation/AVFoundation.h>

@interface NSObject (APClassic)
- (id)peer;
- (id)connectL2CAPCallback;
- (void)setConnectL2CAPCallback:(void (^)(id, NSInteger))callback;
- (void)openL2CAPChannel:(uint16_t)psm;
- (void)closeL2CAPChannel:(uint16_t)psm;
@end

static double now(void) { return NSProcessInfo.processInfo.systemUptime; }
static void pump(double s) { [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }
static NSString *canonical(NSString *s) { return [[s stringByReplacingOccurrencesOfString:@"-" withString:@":"] lowercaseString]; }
static BOOL supports(id peer) {
    for (NSString *sel in @[@"connectL2CAPCallback",@"setConnectL2CAPCallback:",@"openL2CAPChannel:",@"closeL2CAPChannel:"])
        if (![peer respondsToSelector:NSSelectorFromString(sel)]) return NO;
    return YES;
}
static BOOL sendBytes(NSOutputStream *out, NSData *packet) {
    const uint8_t *b=packet.bytes;
    NSUInteger sent=0;
    double deadline=now()+1;
    while (sent<packet.length && now()<deadline) {
        if (out.streamStatus==NSStreamStatusError || out.streamStatus==NSStreamStatusClosed) break;
        if (!out.hasSpaceAvailable) { pump(.005); continue; }
        NSInteger n=[out write:b+sent maxLength:packet.length-sent];
        if (n<=0) break;
        sent+=(NSUInteger)n;
    }
    return sent==packet.length;
}

static BOOL validSubscriptions(NSArray<NSData *> *starts, NSArray<NSData *> *stops) {
    NSMutableIndexSet *ids=[NSMutableIndexSet indexSet];
    for (NSUInteger i=0;i<starts.count;i++) {
        NSData *start=starts[i], *stop=stops[i];
        if(start.length!=28 || stop.length!=28) return NO;
        const uint8_t *v=start.bytes;
        uint8_t service=v[18];
        if ((service!=11 && service!=12) || [ids containsIndex:service]) return NO;
        [ids addIndex:service];
        const uint8_t prefix[]={4,0,4,0,23,0,0,0,16,0,16,0,8};
        const uint8_t setting[]={66,11,8,service,16,2,26,5,1};
        for(NSData *packet in @[start,stop]) {
            const uint8_t *bytes=packet.bytes;
            if(memcmp(bytes,prefix,sizeof(prefix)) || !(bytes[13]&128) || (bytes[14]&128) ||
               memcmp(bytes+15,setting,sizeof(setting))) return NO;
        }
        uint32_t us=v[24]|((uint32_t)v[25]<<8)|((uint32_t)v[26]<<16)|((uint32_t)v[27]<<24);
        if (!(us==20000 || us==5000 || us==4000 || us==2500 || us==1250) ||
            memcmp((const uint8_t *)stop.bytes+24,(uint8_t[]){0,0,0,0},4))
            return NO;
    }
    return YES;
}

static NSDictionary *idleStatus(NSString *stage, BOOL streaming, id connected) {
    if (!streaming) return @{@"stage":stage};
    return @{@"stage":stage, @"reads":@0, @"startAttempts":@0, @"stopAttempts":@0, @"stopWrites":@0,
             @"connectedAfter":connected ?: NSNull.null};
}

static NSDictionary *capture(NSString *address, BOOL reconnect, double seconds, NSArray<NSData *> *starts,
                             NSArray<NSData *> *stops, BOOL (^audioReady)(void), BOOL (^shouldStop)(void), void (^chunk)(NSData *)) {
    if (shouldStop && shouldStop()) return idleStatus(@"stopped", YES, nil);
    IOBluetoothDevice *dev=nil;
    for(IOBluetoothDevice *d in IOBluetoothDevice.pairedDevices)
        if([canonical(d.addressString) isEqual:canonical(address)]) { dev=d; break; }
    BOOL initiallyConnected=dev.isConnected;
    if(![dev respondsToSelector:@selector(peer)] || (!initiallyConnected && !reconnect)) return idleStatus(@"notConnected", shouldStop != nil, @(initiallyConnected));
    id peer=initiallyConnected ? [dev peer] : nil;
    if (initiallyConnected && (!supports(peer) || [peer connectL2CAPCallback])) return idleStatus(@"peerMissingOrBusy", shouldStop != nil, @(initiallyConnected));
    NSMutableDictionary *result=[@{@"reconnectRequested":@(reconnect), @"initialClassicConnection":@(initiallyConnected)} mutableCopy];
    __block CBL2CAPChannel *channel=nil;
    __block BOOL completed=NO;
    NSInputStream *input=nil; NSOutputStream *output=nil;
    NSUInteger attempted=0, stopped=0, reads=0;
    BOOL registered=NO, opening=NO;
    @try {
        if(shouldStop && shouldStop()) { result[@"stage"]=@"stopped"; return result; }
        if(reconnect) {
            if(initiallyConnected) {
                IOReturn closeStatus=[dev closeConnection]; result[@"disconnectStatus"]=@(closeStatus);
                if(closeStatus) { result[@"stage"]=@"disconnectFailed"; return result; }
                double end=now()+3; while(dev.isConnected && now()<end) pump(.05);
            }
            IOReturn rc=[dev openConnection]; result[@"reconnectStatus"]=@(rc);
            if(rc) { result[@"stage"]=@"reconnectFailed"; return result; }
            peer=[dev peer];
            if(!supports(peer) || [peer connectL2CAPCallback]) { result[@"stage"]=@"peerMissingOrBusyAfterReconnect"; return result; }
        }
        [peer setConnectL2CAPCallback:^(CBL2CAPChannel *opened, NSInteger err){
            completed=YES; result[@"channelError"]=@(err);
            if(!err && opened.PSM==0x1001) channel=opened;
        }];
        registered=YES;
        opening=YES;
        [peer openL2CAPChannel:0x1001];
        double deadline=now()+8;
        while(!completed && now()<deadline && !(shouldStop && shouldStop())) pump(.02);
        [peer setConnectL2CAPCallback:nil]; registered=NO;
        if(shouldStop && shouldStop()) { result[@"stage"]=@"stopped"; return result; }
        if(!channel) { result[@"stage"]=@"noChannel"; return result; }
        input=channel.inputStream; output=channel.outputStream;
        [input open]; [output open];
        const uint8_t hs[]={0,0,4,0,1,0,2,0,0,0,0,0,0,0,0,0};
        const uint8_t caps[]={4,0,4,0,77,0,255,0,0,0,0,0,0,0};
        const uint8_t notifications[]={4,0,4,0,15,0,255,255,255,255};
        for(NSData *p in @[[NSData dataWithBytes:hs length:sizeof(hs)],[NSData dataWithBytes:caps length:sizeof(caps)],
                          [NSData dataWithBytes:notifications length:sizeof(notifications)]]) {
            if(shouldStop && shouldStop()) { result[@"stage"]=@"stopped"; return result; }
            if(!sendBytes(output,p)) { result[@"stage"]=@"setupWriteFailed"; return result; }
            pump(.4);
        }
        NSUInteger immediateCount=starts.count-(audioReady ? 1 : 0);
        for(NSUInteger index=0; index<immediateCount; index++) {
            if(shouldStop && shouldStop()) { result[@"stage"]=@"stopped"; return result; }
            NSData *p=starts[index];
            attempted++;
            if(!sendBytes(output,p)) { result[@"stage"]=@"sensorWriteFailed"; return result; }
            pump(.05);
        }
        double captureStart=now();
        result[@"captureBeginUptime"]=@(captureStart);
        deadline=captureStart+seconds;
        uint8_t buf[8192];
        result[@"stage"]=@"capture";
        double nextConnectionCheck=captureStart+1, lastRead=captureStart;
        while(shouldStop || now()<deadline) {
            @autoreleasepool {
                if(shouldStop && shouldStop()) { result[@"stage"]=@"stopped"; break; }
                if(shouldStop && (input.streamStatus>=NSStreamStatusAtEnd ||
                                  output.streamStatus>=NSStreamStatusAtEnd)) {
                    result[@"stage"]=@"channelEnded"; break;
                }
                if(shouldStop && now()>=nextConnectionCheck) {
                    // The Classic audio profile may report disconnected while the
                    // owned L2CAP channel is delivering valid IMU batches.
                    if(!dev.isConnected && now()-lastRead>=3) {
                        result[@"stage"]=@"channelEnded"; break;
                    }
                    nextConnectionCheck=now()+1;
                }
                if(audioReady && attempted==immediateCount) {
                    if(audioReady()) {
                        attempted++;
                        result[@"audioStartUptime"]=@(now());
                        if(!sendBytes(output,starts.lastObject)) { result[@"stage"]=@"audioWriteFailed"; break; }
                    } else if(now()-captureStart >= MIN(4.,seconds/2)) {
                        result[@"stage"]=@"motionGateTimedOut"; break;
                    }
                }
                if(input.streamStatus==NSStreamStatusAtEnd || input.streamStatus==NSStreamStatusError) { result[@"stage"]=@"inputEnded"; break; }
                if(!input.hasBytesAvailable) { pump(.002); continue; }
                NSInteger n=[input read:buf maxLength:sizeof(buf)];
                if(n<=0) { result[@"stage"]=@"inputEnded"; break; }
                lastRead=now();
                reads++; chunk([NSData dataWithBytes:buf length:(NSUInteger)n]);
            }
        }
        result[@"captureEndUptime"]=@(now());
    } @finally {
        if(registered) [peer setConnectL2CAPCallback:nil];
        NSUInteger stopCount = (shouldStop && output) ? stops.count : attempted;
        if(shouldStop) result[@"stopAttempts"]=@(stopCount);
        for(NSUInteger i=stopCount;i>0;i--) {
            if(sendBytes(output,stops[i-1])) stopped++;
            if(shouldStop) pump(.1);
        }
        if(!shouldStop && stopped) pump(.1);
        [input close]; [output close];
        if(channel || (shouldStop && opening)) [peer closeL2CAPChannel:0x1001];
        if(reconnect && !dev.isConnected) {
            for(int i=0;i<3 && !dev.isConnected;i++) { [dev openConnection]; pump(.5); }
        }
        result[@"connectedAfter"]=@(dev.isConnected); result[@"stopWrites"]=@(stopped);
        result[@"startAttempts"]=@(attempted); result[@"reads"]=@(reads);
    }
    return result;
}

NSDictionary *PSCapturePairedStreams(NSString *address, BOOL reconnect, double seconds, NSArray<NSData *> *starts,
                                 NSArray<NSData *> *stops, BOOL audio, void (^chunk)(NSData *)) {
    return PSCapturePairedStreamsWhenReady(address,reconnect,seconds,starts,stops,audio,nil,chunk);
}

NSDictionary *PSCapturePairedStreamsWhenReady(NSString *address, BOOL reconnect, double seconds, NSArray<NSData *> *starts,
                                 NSArray<NSData *> *stops, BOOL audio, BOOL (^audioReady)(void), void (^chunk)(NSData *)) {
    if (!NSThread.isMainThread || !isfinite(seconds) || seconds<1 || seconds>60 ||
        starts.count!=stops.count || starts.count>2 || (!audio && !starts.count) || (audioReady && (!audio || !starts.count)))
        return @{@"stage":@"invalidArguments"};
    if (!validSubscriptions(starts, stops)) return @{@"stage":@"invalidSubscription"};
    if (!audio) return capture(address,reconnect,seconds,starts,stops,nil,nil,chunk);
    if ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio] != AVAuthorizationStatusAuthorized)
        return @{@"stage":@"microphonePermissionRequired"};
    // Existing paired-device uplink start and matching stop. No codec or ANC setting is changed.
    const uint8_t start[]={4,0,4,0,0x58,0,0,0,9,0,0,1,0x82,0,0,0,4,0x96,0};
    const uint8_t stop[]={4,0,4,0,0x58,0,0,0,2,0,3,1};
    return capture(address,reconnect,seconds,[starts arrayByAddingObject:[NSData dataWithBytes:start length:sizeof(start)]],
                   [stops arrayByAddingObject:[NSData dataWithBytes:stop length:sizeof(stop)]],audioReady,nil,chunk);
}

NSDictionary *PSStreamPairedIMU(NSString *address, BOOL reconnect, NSArray<NSData *> *starts,
                                NSArray<NSData *> *stops, BOOL (^shouldStop)(void), void (^chunk)(NSData *)) {
    if (!NSThread.isMainThread || !shouldStop || !chunk || !starts.count ||
        starts.count>2 || starts.count!=stops.count) return idleStatus(@"invalidArguments", YES, nil);
    if (!validSubscriptions(starts, stops)) return idleStatus(@"invalidSubscription", YES, nil);
    return capture(address,reconnect,0,starts,stops,nil,shouldStop,chunk);
}

NSDictionary *PSAirPointerMotion(NSString *address, BOOL reconnect, double seconds, NSArray<NSData *> *starts,
                                 NSArray<NSData *> *stops, void (^chunk)(NSData *)) {
    return PSCapturePairedStreams(address,reconnect,seconds,starts,stops,NO,chunk);
}

NSDictionary *PSCaptureAudioUplink(NSString *address, BOOL reconnect, double seconds, void (^chunk)(NSData *)) {
    return PSCapturePairedStreams(address,reconnect,seconds,@[],@[],YES,chunk);
}
