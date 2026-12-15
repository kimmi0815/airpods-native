// Snapshot or restore default routes using CoreAudio device UIDs (session-local file).
#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>

static AudioObjectPropertyAddress key(AudioObjectPropertySelector sel) {
    return (AudioObjectPropertyAddress){sel,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
}
static AudioObjectID defaultID(AudioObjectPropertySelector sel) {
    AudioObjectID value=0; UInt32 size=sizeof(value); AudioObjectPropertyAddress p=key(sel);
    return AudioObjectGetPropertyData(kAudioObjectSystemObject,&p,0,NULL,&size,&value)==0 ? value : 0;
}
static NSString *textProp(AudioObjectID device, AudioObjectPropertySelector sel) {
    CFStringRef s=NULL; UInt32 size=sizeof(s); AudioObjectPropertyAddress p=key(sel);
    if(AudioObjectGetPropertyData(device,&p,0,NULL,&size,&s) || !s) return nil;
    return CFBridgingRelease(s);
}
static AudioObjectID lookup(NSString *value, BOOL byName, AudioObjectPropertyScope scope) {
    AudioObjectPropertyAddress p=key(kAudioHardwarePropertyDevices); UInt32 size=0;
    if(AudioObjectGetPropertyDataSize(kAudioObjectSystemObject,&p,0,NULL,&size)) return 0;
    NSMutableData *data=[NSMutableData dataWithLength:size];
    if(AudioObjectGetPropertyData(kAudioObjectSystemObject,&p,0,NULL,&size,data.mutableBytes)) return 0;
    AudioObjectID result=0;
    for(unsigned i=0;i<size/sizeof(AudioObjectID);i++) {
        AudioObjectID d=((AudioObjectID*)data.mutableBytes)[i];
        if([value isEqual:textProp(d,byName?kAudioObjectPropertyName:kAudioDevicePropertyDeviceUID)]) {
            if(byName) {
                AudioObjectPropertyAddress streams = {kAudioDevicePropertyStreams, scope, kAudioObjectPropertyElementMain};
                UInt32 bytes = 0;
                if(AudioObjectGetPropertyDataSize(d,&streams,0,NULL,&bytes) || bytes == 0) continue;
            }
            if(result) return 0;
            result=d;
        }
    }
    return result;
}
int main(int argc,char **argv) { @autoreleasepool {
    NSArray *names=@[@"input",@"output",@"systemOutput"];
    AudioObjectPropertySelector sels[]={kAudioHardwarePropertyDefaultInputDevice,kAudioHardwarePropertyDefaultOutputDevice,kAudioHardwarePropertyDefaultSystemOutputDevice};
    if(argc==2 && !strcmp(argv[1],"snapshot")) {
        NSMutableDictionary *routes=[NSMutableDictionary dictionary];
        for(int i=0;i<3;i++) {
            NSString *uid=textProp(defaultID(sels[i]),kAudioDevicePropertyDeviceUID);
            if(!uid) return 2;
            routes[names[i]]=uid;
        }
        NSData *data=[NSJSONSerialization dataWithJSONObject:routes options:0 error:nil];
        fwrite(data.bytes,1,data.length,stdout);puts("");return 0;
    }
    BOOL byName=argc==5 && !strcmp(argv[1],"select-by-name");
    NSDictionary *routes=nil;
    if(!byName && argc==3 && !strcmp(argv[1],"restore")) {
        NSData *file=[NSData dataWithContentsOfFile:@(argv[2])];
        if(file) routes=[NSJSONSerialization JSONObjectWithData:file options:0 error:nil];
    }
    if(!byName && ![routes isKindOfClass:NSDictionary.class]) return 64;
    AudioObjectID ids[3];
    for(int i=0;i<3;i++) {
        AudioObjectPropertyScope scope = i == 0 ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput;
        ids[i]=lookup(byName?@(argv[i+2]):routes[names[i]],byName,scope);
        if(!ids[i]) return 2;
    }
    for(int i=0;i<3;i++) if(defaultID(sels[i])!=ids[i]) {
        AudioObjectPropertyAddress p=key(sels[i]);
        if(AudioObjectSetPropertyData(kAudioObjectSystemObject,&p,0,NULL,sizeof(ids[i]),&ids[i])) return 3;
    }
    for(int i=0;i<3;i++) if(defaultID(sels[i])!=ids[i]) return 4;
    return 0;
} }
