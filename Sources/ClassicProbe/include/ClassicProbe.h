#import <Foundation/Foundation.h>

/// Experimental macOS 27 session. Requires normal Bluetooth consent. Runs on main thread.
NSDictionary<NSString *, id> * _Nonnull PSProbeClassic(NSString * _Nonnull address,
    NSArray<NSData *> * _Nonnull startup, NSArray<NSData *> * _Nonnull subscriptions,
    NSArray<NSData *> * _Nonnull stops, double seconds, void (^ _Nonnull incoming)(NSData * _Nonnull));

/// Host-processed accessory motion. Investigates the private update-interval setting.
NSDictionary<NSString *, id> * _Nonnull PSProbeMotionInterval(double period, double seconds);
NSDictionary<NSString *, id> * _Nonnull PSProbeIndividualSensors(double seconds);

NSDictionary<NSString *, id> * _Nonnull PSAirPointerMotion(NSString * _Nonnull address, BOOL reconnect,
    double seconds, NSArray<NSData *> * _Nonnull starts, NSArray<NSData *> * _Nonnull stops,
    void (^ _Nonnull chunk)(NSData * _Nonnull));

/// Requires macOS microphone authorization before starting an explicit uplink recording.
NSDictionary<NSString *, id> * _Nonnull PSCaptureAudioUplink(NSString * _Nonnull address, BOOL reconnect,
    double seconds, void (^ _Nonnull chunk)(NSData * _Nonnull));

NSDictionary<NSString *, id> * _Nonnull PSCapturePairedStreams(NSString * _Nonnull address, BOOL reconnect,
    double seconds, NSArray<NSData *> * _Nonnull starts, NSArray<NSData *> * _Nonnull stops, BOOL audio,
    void (^ _Nonnull chunk)(NSData * _Nonnull));

/// Defers the audio subscription until the caller has decoded the requested motion samples.
NSDictionary<NSString *, id> * _Nonnull PSCapturePairedStreamsWhenReady(NSString * _Nonnull address, BOOL reconnect,
    double seconds, NSArray<NSData *> * _Nonnull starts, NSArray<NSData *> * _Nonnull stops, BOOL audio,
    BOOL (^ _Nullable audioReady)(void), void (^ _Nonnull chunk)(NSData * _Nonnull));

/// Synchronous main-thread stream. Polls shouldStop through setup and delivery.
NSDictionary<NSString *, id> * _Nonnull PSStreamPairedIMU(NSString * _Nonnull address, BOOL reconnect,
    NSArray<NSData *> * _Nonnull starts, NSArray<NSData *> * _Nonnull stops,
    BOOL (^ _Nonnull shouldStop)(void), void (^ _Nonnull chunk)(NSData * _Nonnull));
