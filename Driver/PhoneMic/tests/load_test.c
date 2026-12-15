// Load-only harness: dlopens the built driver binary in this test process (no install, no
// coreaudiod), then exercises it through the documented AudioServerPlugIn interface the way the
// HAL would: properties, start/stop IO, timestamps and a loopback write → read.
#include <CoreAudio/AudioServerPlugIn.h>
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>

static int failures = 0;
#define CHECK(cond) do { if (!(cond)) { printf("FAIL line %d: %s\n", __LINE__, #cond); failures++; } } while (0)

typedef void *(*Factory)(CFAllocatorRef, CFUUIDRef);
static AudioServerPlugInDriverRef d;

static AudioObjectPropertyAddress A(AudioObjectPropertySelector s, AudioObjectPropertyScope scope) {
    AudioObjectPropertyAddress a = { s, scope, kAudioObjectPropertyElementMain };
    return a;
}

static OSStatus Get(AudioObjectID obj, AudioObjectPropertySelector s, AudioObjectPropertyScope scope, void *out, UInt32 size, UInt32 *used) {
    AudioObjectPropertyAddress a = A(s, scope);
    return (*d)->GetPropertyData(d, obj, 0, &a, 0, NULL, size, used, out);
}

static UInt32 GetU32(AudioObjectID obj, AudioObjectPropertySelector s, AudioObjectPropertyScope scope) {
    UInt32 v = 0xFFFFFFFF, used = 0;
    CHECK(Get(obj, s, scope, &v, sizeof v, &used) == 0 && used == sizeof v);
    return v;
}

static OSStatus HostPropertiesChanged(AudioServerPlugInHostRef h, AudioObjectID o, UInt32 n, const AudioObjectPropertyAddress *a) {
    (void)h; (void)o; (void)n; (void)a; return 0;
}

int main(int argc, char **argv) {
    if (argc < 2) { printf("usage: load_test <driver binary>\n"); return 2; }
    void *lib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!lib) { printf("dlopen failed: %s\n", dlerror()); return 1; }
    Factory create = (Factory)dlsym(lib, "PhoneMic_Create");
    CHECK(create != NULL);
    if (!create) return 1;

    CHECK(create(NULL, CFUUIDGetConstantUUIDWithBytes(NULL, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16)) == NULL);
    d = (AudioServerPlugInDriverRef)create(NULL, kAudioServerPlugInTypeUUID);
    CHECK(d != NULL);
    if (!d) return 1;

    void *iface = NULL;
    CHECK((*d)->QueryInterface(d, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), &iface) == S_OK && iface == d);
    (*d)->Release(d);

    static AudioServerPlugInHostInterface host;
    memset(&host, 0, sizeof host);
    host.PropertiesChanged = HostPropertiesChanged;
    CHECK((*d)->Initialize(d, &host) == 0);

    // Plug-in → one device
    AudioObjectID ids[4] = {0};
    UInt32 used = 0;
    CHECK(Get(kAudioObjectPlugInObject, kAudioPlugInPropertyDeviceList, kAudioObjectPropertyScopeGlobal, ids, sizeof ids, &used) == 0);
    CHECK(used == sizeof(AudioObjectID) && ids[0] == 2);

    CFStringRef uid = CFSTR("PhoneMic_UID");
    AudioObjectPropertyAddress tr = A(kAudioPlugInPropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal);
    AudioObjectID found = 0;
    CHECK((*d)->GetPropertyData(d, kAudioObjectPlugInObject, 0, &tr, sizeof uid, &uid, sizeof found, &used, &found) == 0 && found == 2);

    // Device identity
    CFStringRef name = NULL;
    CHECK(Get(2, kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, &name, sizeof name, &used) == 0);
    CHECK(name && CFStringCompare(name, CFSTR("Phone Mic"), 0) == kCFCompareEqualTo);
    CHECK(GetU32(2, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal) == kAudioDeviceTransportTypeVirtual);
    CHECK(GetU32(2, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeInput) == 1);
    CHECK(GetU32(2, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeOutput) == 0);
    CHECK(GetU32(2, kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, kAudioObjectPropertyScopeGlobal) == 0);

    // Streams per scope
    UInt32 size = 0;
    AudioObjectPropertyAddress sa = A(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput);
    CHECK((*d)->GetPropertyDataSize(d, 2, 0, &sa, 0, NULL, &size) == 0 && size == sizeof(AudioObjectID));
    CHECK(Get(2, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, ids, sizeof ids, &used) == 0 && used == 4 && ids[0] == 3);
    CHECK(Get(2, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput, ids, sizeof ids, &used) == 0 && used == 4 && ids[0] == 4);
    CHECK(Get(2, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeGlobal, ids, sizeof ids, &used) == 0 && used == 8);
    CHECK(GetU32(3, kAudioStreamPropertyDirection, kAudioObjectPropertyScopeGlobal) == 1);
    CHECK(GetU32(4, kAudioStreamPropertyDirection, kAudioObjectPropertyScopeGlobal) == 0);
    CHECK(GetU32(3, kAudioStreamPropertyTerminalType, kAudioObjectPropertyScopeGlobal) == kAudioStreamTerminalTypeMicrophone);

    AudioStreamBasicDescription fmt;
    CHECK(Get(3, kAudioStreamPropertyVirtualFormat, kAudioObjectPropertyScopeGlobal, &fmt, sizeof fmt, &used) == 0);
    CHECK(fmt.mSampleRate == 48000.0 && fmt.mChannelsPerFrame == 1 && fmt.mBitsPerChannel == 32);
    Float64 rate = 0;
    CHECK(Get(2, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, &rate, sizeof rate, &used) == 0 && rate == 48000.0);
    Float64 badRate = 44100.0;
    AudioObjectPropertyAddress ra = A(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal);
    CHECK((*d)->SetPropertyData(d, 2, 0, &ra, 0, NULL, sizeof badRate, &badRate) != 0);

    // Unknown things are rejected
    AudioObjectPropertyAddress unknown = A('zzzz', kAudioObjectPropertyScopeGlobal);
    CHECK(!(*d)->HasProperty(d, 2, 0, &unknown));
    CHECK(!(*d)->HasProperty(d, 99, 0, &unknown));

    // IO: start, timestamps, loopback
    CHECK(GetU32(2, kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal) == 0);
    CHECK((*d)->StartIO(d, 2, 1) == 0);
    CHECK(GetU32(2, kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal) == 1);
    Float64 st = -1; UInt64 ht = 0, seed = 0;
    CHECK((*d)->GetZeroTimeStamp(d, 2, 1, &st, &ht, &seed) == 0 && st >= 0 && ht > 0 && seed == 1);

    Boolean willDo = false, inPlace = false;
    CHECK((*d)->WillDoIOOperation(d, 2, 1, kAudioServerPlugInIOOperationReadInput, &willDo, &inPlace) == 0 && willDo);
    CHECK((*d)->WillDoIOOperation(d, 2, 1, kAudioServerPlugInIOOperationWriteMix, &willDo, &inPlace) == 0 && willDo);
    CHECK((*d)->WillDoIOOperation(d, 2, 1, kAudioServerPlugInIOOperationConvertMix, &willDo, &inPlace) == 0 && !willDo);

    float play[512], heard[512];
    for (int i = 0; i < 512; i++) play[i] = (float)(i % 50) / 100.0f;
    AudioServerPlugInIOCycleInfo cycle;
    memset(&cycle, 0, sizeof cycle);
    cycle.mOutputTime.mSampleTime = 96000.0;
    CHECK((*d)->DoIOOperation(d, 2, 4, 1, kAudioServerPlugInIOOperationWriteMix, 512, &cycle, play, NULL) == 0);
    cycle.mInputTime.mSampleTime = 96000.0;
    CHECK((*d)->DoIOOperation(d, 2, 3, 1, kAudioServerPlugInIOOperationReadInput, 512, &cycle, heard, NULL) == 0);
    CHECK(memcmp(play, heard, sizeof play) == 0);
    CHECK((*d)->DoIOOperation(d, 2, 3, 1, kAudioServerPlugInIOOperationReadInput, 512, &cycle, heard, NULL) == 0);
    int silent = 1;
    for (int i = 0; i < 512; i++) if (heard[i] != 0.0f) silent = 0;
    CHECK(silent);

    CHECK((*d)->StopIO(d, 2, 1) == 0);
    CHECK(GetU32(2, kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal) == 0);

    if (failures) { printf("load_test: %d failure(s)\n", failures); return 1; }
    printf("load_test: all passed\n");
    return 0;
}
