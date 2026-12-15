// Phone Mic: a minimal loopback audio device for Core Audio, built on Apple's documented
// AudioServerPlugIn interface (CoreAudio/AudioServerPlugIn.h).
//
// One device, "Phone Mic", with one mono 48 kHz input stream and one output stream. Whatever is
// played to its output (by the Mac helper, carrying the iPhone's microphone) comes out of its
// input, which the user selects as the Mac's input so Skydive hears it.
//
// The output side can't be chosen as the default output, so normal Mac sound never goes into it.
// No volume or mute controls, no other sample rates: the smallest device that does the job.

#include <CoreAudio/AudioServerPlugIn.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <string.h>

#include "LoopbackRing.h"

// MARK: - Object IDs and constants

enum {
    kObjectID_PlugIn = kAudioObjectPlugInObject,  // 1
    kObjectID_Device = 2,
    kObjectID_Stream_Input = 3,
    kObjectID_Stream_Output = 4,
};

#define kDevice_Name CFSTR("Phone Mic")
#define kDevice_UID CFSTR("PhoneMic_UID")
#define kDevice_ModelUID CFSTR("PhoneMic_ModelUID")
#define kManufacturer CFSTR("phone-desktop-assistant")
#define kPlugIn_BundleID CFSTR("local.phone-desktop-assistant.PhoneMic")

static const Float64 kSampleRate = 48000.0;
static const UInt32 kChannels = LOOPBACK_CHANNELS;
static const UInt32 kLatencyFrames = 0;
static const UInt32 kSafetyOffsetFrames = 0;

// MARK: - State

static AudioServerPlugInHostRef gHost = NULL;
static pthread_mutex_t gStateMutex = PTHREAD_MUTEX_INITIALIZER;
static atomic_uint gRefCount = 0;

static UInt64 gIOClients = 0;               // StartIO minus StopIO, guarded by gStateMutex
static Float64 gHostTicksPerFrame = 0.0;
static UInt64 gAnchorHostTime = 0;
static UInt64 gNumberTimeStamps = 0;

static LoopbackRing gRing;

// MARK: - Helpers

static AudioStreamBasicDescription StreamFormat(void) {
    AudioStreamBasicDescription f;
    memset(&f, 0, sizeof(f));
    f.mSampleRate = kSampleRate;
    f.mFormatID = kAudioFormatLinearPCM;
    f.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked;
    f.mBytesPerPacket = 4 * kChannels;
    f.mFramesPerPacket = 1;
    f.mBytesPerFrame = 4 * kChannels;
    f.mChannelsPerFrame = kChannels;
    f.mBitsPerChannel = 32;
    return f;
}

static bool IsStream(AudioObjectID id) {
    return id == kObjectID_Stream_Input || id == kObjectID_Stream_Output;
}

// Number of streams the device reports for a scope.
static UInt32 StreamCount(AudioObjectPropertyScope scope) {
    switch (scope) {
        case kAudioObjectPropertyScopeGlobal: return 2;
        case kAudioObjectPropertyScopeInput:
        case kAudioObjectPropertyScopeOutput: return 1;
        default: return 0;
    }
}

// Writes up to `count` stream IDs for a scope into `out`; returns how many were written.
static UInt32 StreamIDs(AudioObjectPropertyScope scope, AudioObjectID *out, UInt32 capacity) {
    AudioObjectID ids[2];
    UInt32 n = 0;
    if (scope == kAudioObjectPropertyScopeGlobal || scope == kAudioObjectPropertyScopeInput) ids[n++] = kObjectID_Stream_Input;
    if (scope == kAudioObjectPropertyScopeGlobal || scope == kAudioObjectPropertyScopeOutput) ids[n++] = kObjectID_Stream_Output;
    if (n > capacity) n = capacity;
    memcpy(out, ids, n * sizeof(AudioObjectID));
    return n;
}

#define RETURN_SIZE(type) do { *outDataSize = sizeof(type); return kAudioHardwareNoError; } while (0)
#define REQUIRE_SIZE(type) do { if (inDataSize < sizeof(type)) return kAudioHardwareBadPropertySizeError; } while (0)
#define SET_VALUE(type, value) do { REQUIRE_SIZE(type); *((type *)outData) = (value); *outDataSize = sizeof(type); return kAudioHardwareNoError; } while (0)

// MARK: - Forward declarations

static HRESULT PhoneMic_QueryInterface(void *inDriver, REFIID inUUID, LPVOID *outInterface);
static ULONG PhoneMic_AddRef(void *inDriver);
static ULONG PhoneMic_Release(void *inDriver);
static OSStatus PhoneMic_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost);
static OSStatus PhoneMic_CreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription, const AudioServerPlugInClientInfo *inClientInfo, AudioObjectID *outDeviceObjectID);
static OSStatus PhoneMic_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID);
static OSStatus PhoneMic_AddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo *inClientInfo);
static OSStatus PhoneMic_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo *inClientInfo);
static OSStatus PhoneMic_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void *inChangeInfo);
static OSStatus PhoneMic_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void *inChangeInfo);
static Boolean PhoneMic_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress);
static OSStatus PhoneMic_IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress, Boolean *outIsSettable);
static OSStatus PhoneMic_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress, UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 *outDataSize);
static OSStatus PhoneMic_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress, UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 inDataSize, UInt32 *outDataSize, void *outData);
static OSStatus PhoneMic_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress, UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 inDataSize, const void *inData);
static OSStatus PhoneMic_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID);
static OSStatus PhoneMic_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID);
static OSStatus PhoneMic_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, Float64 *outSampleTime, UInt64 *outHostTime, UInt64 *outSeed);
static OSStatus PhoneMic_WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, Boolean *outWillDo, Boolean *outWillDoInPlace);
static OSStatus PhoneMic_BeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo *inIOCycleInfo);
static OSStatus PhoneMic_DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, AudioObjectID inStreamObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo *inIOCycleInfo, void *ioMainBuffer, void *ioSecondaryBuffer);
static OSStatus PhoneMic_EndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo *inIOCycleInfo);

// MARK: - Interface

static AudioServerPlugInDriverInterface gInterface = {
    NULL,
    PhoneMic_QueryInterface,
    PhoneMic_AddRef,
    PhoneMic_Release,
    PhoneMic_Initialize,
    PhoneMic_CreateDevice,
    PhoneMic_DestroyDevice,
    PhoneMic_AddDeviceClient,
    PhoneMic_RemoveDeviceClient,
    PhoneMic_PerformDeviceConfigurationChange,
    PhoneMic_AbortDeviceConfigurationChange,
    PhoneMic_HasProperty,
    PhoneMic_IsPropertySettable,
    PhoneMic_GetPropertyDataSize,
    PhoneMic_GetPropertyData,
    PhoneMic_SetPropertyData,
    PhoneMic_StartIO,
    PhoneMic_StopIO,
    PhoneMic_GetZeroTimeStamp,
    PhoneMic_WillDoIOOperation,
    PhoneMic_BeginIOOperation,
    PhoneMic_DoIOOperation,
    PhoneMic_EndIOOperation,
};
static AudioServerPlugInDriverInterface *gInterfacePtr = &gInterface;
static AudioServerPlugInDriverRef gDriverRef = &gInterfacePtr;

// MARK: - Factory (named in Info.plist under CFPlugInFactories)

void *PhoneMic_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID);

void *PhoneMic_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID) {
    (void)inAllocator;
    if (CFEqual(inRequestedTypeUUID, kAudioServerPlugInTypeUUID)) {
        return gDriverRef;
    }
    return NULL;
}

// MARK: - IUnknown

static HRESULT PhoneMic_QueryInterface(void *inDriver, REFIID inUUID, LPVOID *outInterface) {
    if (inDriver != gDriverRef || outInterface == NULL) return kAudioHardwareBadObjectError;
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    if (requested == NULL) return kAudioHardwareIllegalOperationError;
    HRESULT result = E_NOINTERFACE;
    if (CFEqual(requested, IUnknownUUID) || CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID)) {
        atomic_fetch_add(&gRefCount, 1);
        *outInterface = gDriverRef;
        result = S_OK;
    }
    CFRelease(requested);
    return result;
}

static ULONG PhoneMic_AddRef(void *inDriver) {
    if (inDriver != gDriverRef) return 0;
    return atomic_fetch_add(&gRefCount, 1) + 1;
}

static ULONG PhoneMic_Release(void *inDriver) {
    if (inDriver != gDriverRef) return 0;
    unsigned int current = atomic_load(&gRefCount);
    if (current == 0) return 0;  // the driver is static; never goes below zero
    return atomic_fetch_sub(&gRefCount, 1) - 1;
}

// MARK: - Basic operations

static OSStatus PhoneMic_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost) {
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    gHost = inHost;
    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    Float64 hostClockFrequency = ((Float64)timebase.denom / (Float64)timebase.numer) * 1000000000.0;
    gHostTicksPerFrame = hostClockFrequency / kSampleRate;
    LoopbackRing_Clear(&gRing);
    return kAudioHardwareNoError;
}

static OSStatus PhoneMic_CreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription, const AudioServerPlugInClientInfo *inClientInfo, AudioObjectID *outDeviceObjectID) {
    (void)inDriver; (void)inDescription; (void)inClientInfo; (void)outDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus PhoneMic_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID) {
    (void)inDriver; (void)inDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus PhoneMic_AddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo *inClientInfo) {
    (void)inClientInfo;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    return kAudioHardwareNoError;
}

static OSStatus PhoneMic_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo *inClientInfo) {
    (void)inClientInfo;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    return kAudioHardwareNoError;
}

static OSStatus PhoneMic_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void *inChangeInfo) {
    (void)inChangeAction; (void)inChangeInfo;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    return kAudioHardwareNoError;  // we never request configuration changes
}

static OSStatus PhoneMic_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void *inChangeInfo) {
    (void)inChangeAction; (void)inChangeInfo;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    return kAudioHardwareNoError;
}

// MARK: - Property operations

static Boolean PlugIn_HasProperty(const AudioObjectPropertyAddress *a) {
    switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass:
        case kAudioObjectPropertyClass:
        case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyManufacturer:
        case kAudioObjectPropertyOwnedObjects:
        case kAudioPlugInPropertyBundleID:
        case kAudioPlugInPropertyDeviceList:
        case kAudioPlugInPropertyTranslateUIDToDevice:
        case kAudioPlugInPropertyResourceBundle:
            return true;
        default:
            return false;
    }
}

static Boolean Device_HasProperty(const AudioObjectPropertyAddress *a) {
    switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass:
        case kAudioObjectPropertyClass:
        case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyName:
        case kAudioObjectPropertyManufacturer:
        case kAudioObjectPropertyOwnedObjects:
        case kAudioObjectPropertyControlList:
        case kAudioDevicePropertyDeviceUID:
        case kAudioDevicePropertyModelUID:
        case kAudioDevicePropertyTransportType:
        case kAudioDevicePropertyRelatedDevices:
        case kAudioDevicePropertyClockDomain:
        case kAudioDevicePropertyDeviceIsAlive:
        case kAudioDevicePropertyDeviceIsRunning:
        case kAudioDevicePropertyDeviceCanBeDefaultDevice:
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
        case kAudioDevicePropertyLatency:
        case kAudioDevicePropertyStreams:
        case kAudioDevicePropertySafetyOffset:
        case kAudioDevicePropertyNominalSampleRate:
        case kAudioDevicePropertyAvailableNominalSampleRates:
        case kAudioDevicePropertyIsHidden:
        case kAudioDevicePropertyZeroTimeStampPeriod:
        case kAudioDevicePropertyPreferredChannelsForStereo:
            return true;
        default:
            return false;
    }
}

static Boolean Stream_HasProperty(const AudioObjectPropertyAddress *a) {
    switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass:
        case kAudioObjectPropertyClass:
        case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyOwnedObjects:
        case kAudioStreamPropertyIsActive:
        case kAudioStreamPropertyDirection:
        case kAudioStreamPropertyTerminalType:
        case kAudioStreamPropertyStartingChannel:
        case kAudioStreamPropertyLatency:
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat:
        case kAudioStreamPropertyAvailableVirtualFormats:
        case kAudioStreamPropertyAvailablePhysicalFormats:
            return true;
        default:
            return false;
    }
}

static Boolean PhoneMic_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress) {
    (void)inClientProcessID;
    if (inDriver != gDriverRef || inAddress == NULL) return false;
    if (inObjectID == kObjectID_PlugIn) return PlugIn_HasProperty(inAddress);
    if (inObjectID == kObjectID_Device) return Device_HasProperty(inAddress);
    if (IsStream(inObjectID)) return Stream_HasProperty(inAddress);
    return false;
}

static OSStatus PhoneMic_IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress, Boolean *outIsSettable) {
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inAddress == NULL || outIsSettable == NULL) return kAudioHardwareIllegalOperationError;
    if (!PhoneMic_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress)) return kAudioHardwareUnknownPropertyError;
    // Settable only to their single supported value, so hosts that "set" them succeed.
    switch (inAddress->mSelector) {
        case kAudioDevicePropertyNominalSampleRate:
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat:
            *outIsSettable = true;
            break;
        default:
            *outIsSettable = false;
            break;
    }
    return kAudioHardwareNoError;
}

static OSStatus PhoneMic_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress, UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 *outDataSize) {
    (void)inQualifierDataSize; (void)inQualifierData;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inAddress == NULL || outDataSize == NULL) return kAudioHardwareIllegalOperationError;
    if (!PhoneMic_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress)) return kAudioHardwareUnknownPropertyError;

    switch (inAddress->mSelector) {
        case kAudioObjectPropertyBaseClass:
        case kAudioObjectPropertyClass:
            RETURN_SIZE(AudioClassID);
        case kAudioObjectPropertyOwner:
            RETURN_SIZE(AudioObjectID);
        case kAudioObjectPropertyName:
        case kAudioObjectPropertyManufacturer:
        case kAudioPlugInPropertyBundleID:
        case kAudioPlugInPropertyResourceBundle:
        case kAudioDevicePropertyDeviceUID:
        case kAudioDevicePropertyModelUID:
            RETURN_SIZE(CFStringRef);
        case kAudioPlugInPropertyTranslateUIDToDevice:
            RETURN_SIZE(AudioObjectID);
        default:
            break;
    }

    if (inObjectID == kObjectID_PlugIn) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyOwnedObjects:
            case kAudioPlugInPropertyDeviceList:
                RETURN_SIZE(AudioObjectID);
        }
    } else if (inObjectID == kObjectID_Device) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyOwnedObjects:
            case kAudioDevicePropertyStreams:
                *outDataSize = StreamCount(inAddress->mScope) * sizeof(AudioObjectID);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyControlList:
                *outDataSize = 0;
                return kAudioHardwareNoError;
            case kAudioDevicePropertyRelatedDevices:
                RETURN_SIZE(AudioObjectID);
            case kAudioDevicePropertyTransportType:
            case kAudioDevicePropertyClockDomain:
            case kAudioDevicePropertyDeviceIsAlive:
            case kAudioDevicePropertyDeviceIsRunning:
            case kAudioDevicePropertyDeviceCanBeDefaultDevice:
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
            case kAudioDevicePropertyLatency:
            case kAudioDevicePropertySafetyOffset:
            case kAudioDevicePropertyIsHidden:
            case kAudioDevicePropertyZeroTimeStampPeriod:
                RETURN_SIZE(UInt32);
            case kAudioDevicePropertyNominalSampleRate:
                RETURN_SIZE(Float64);
            case kAudioDevicePropertyAvailableNominalSampleRates:
                RETURN_SIZE(AudioValueRange);
            case kAudioDevicePropertyPreferredChannelsForStereo:
                *outDataSize = 2 * sizeof(UInt32);
                return kAudioHardwareNoError;
        }
    } else if (IsStream(inObjectID)) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyOwnedObjects:
                *outDataSize = 0;
                return kAudioHardwareNoError;
            case kAudioStreamPropertyIsActive:
            case kAudioStreamPropertyDirection:
            case kAudioStreamPropertyTerminalType:
            case kAudioStreamPropertyStartingChannel:
            case kAudioStreamPropertyLatency:
                RETURN_SIZE(UInt32);
            case kAudioStreamPropertyVirtualFormat:
            case kAudioStreamPropertyPhysicalFormat:
                RETURN_SIZE(AudioStreamBasicDescription);
            case kAudioStreamPropertyAvailableVirtualFormats:
            case kAudioStreamPropertyAvailablePhysicalFormats:
                RETURN_SIZE(AudioStreamRangedDescription);
        }
    }
    return kAudioHardwareUnknownPropertyError;
}

static OSStatus PhoneMic_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress, UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 inDataSize, UInt32 *outDataSize, void *outData) {
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inAddress == NULL || outDataSize == NULL || outData == NULL) return kAudioHardwareIllegalOperationError;
    if (!PhoneMic_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress)) return kAudioHardwareUnknownPropertyError;

    // MARK: Plug-in
    if (inObjectID == kObjectID_PlugIn) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass: SET_VALUE(AudioClassID, kAudioObjectClassID);
            case kAudioObjectPropertyClass: SET_VALUE(AudioClassID, kAudioPlugInClassID);
            case kAudioObjectPropertyOwner: SET_VALUE(AudioObjectID, kAudioObjectUnknown);
            case kAudioObjectPropertyManufacturer: SET_VALUE(CFStringRef, kManufacturer);
            case kAudioPlugInPropertyBundleID: SET_VALUE(CFStringRef, kPlugIn_BundleID);
            case kAudioPlugInPropertyResourceBundle: SET_VALUE(CFStringRef, CFSTR(""));
            case kAudioObjectPropertyOwnedObjects:
            case kAudioPlugInPropertyDeviceList:
                if (inDataSize < sizeof(AudioObjectID)) { *outDataSize = 0; return kAudioHardwareNoError; }
                SET_VALUE(AudioObjectID, kObjectID_Device);
            case kAudioPlugInPropertyTranslateUIDToDevice: {
                REQUIRE_SIZE(AudioObjectID);
                if (inQualifierDataSize != sizeof(CFStringRef) || inQualifierData == NULL) return kAudioHardwareBadPropertySizeError;
                CFStringRef uid = *((const CFStringRef *)inQualifierData);
                AudioObjectID result = (uid != NULL && CFStringCompare(uid, kDevice_UID, 0) == kCFCompareEqualTo)
                    ? kObjectID_Device : kAudioObjectUnknown;
                SET_VALUE(AudioObjectID, result);
            }
        }
        return kAudioHardwareUnknownPropertyError;
    }

    // MARK: Device
    if (inObjectID == kObjectID_Device) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass: SET_VALUE(AudioClassID, kAudioObjectClassID);
            case kAudioObjectPropertyClass: SET_VALUE(AudioClassID, kAudioDeviceClassID);
            case kAudioObjectPropertyOwner: SET_VALUE(AudioObjectID, kObjectID_PlugIn);
            case kAudioObjectPropertyName: SET_VALUE(CFStringRef, kDevice_Name);
            case kAudioObjectPropertyManufacturer: SET_VALUE(CFStringRef, kManufacturer);
            case kAudioDevicePropertyDeviceUID: SET_VALUE(CFStringRef, kDevice_UID);
            case kAudioDevicePropertyModelUID: SET_VALUE(CFStringRef, kDevice_ModelUID);
            case kAudioDevicePropertyTransportType: SET_VALUE(UInt32, kAudioDeviceTransportTypeVirtual);
            case kAudioDevicePropertyClockDomain: SET_VALUE(UInt32, 0);
            case kAudioDevicePropertyDeviceIsAlive: SET_VALUE(UInt32, 1);
            case kAudioDevicePropertyDeviceIsRunning: {
                pthread_mutex_lock(&gStateMutex);
                UInt32 running = gIOClients > 0 ? 1 : 0;
                pthread_mutex_unlock(&gStateMutex);
                SET_VALUE(UInt32, running);
            }
            // Only the input side may become a default device, so the Mac's own sound is never
            // routed into Phone Mic by accident.
            case kAudioDevicePropertyDeviceCanBeDefaultDevice:
                SET_VALUE(UInt32, inAddress->mScope == kAudioObjectPropertyScopeInput ? 1 : 0);
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: SET_VALUE(UInt32, 0);
            case kAudioDevicePropertyLatency: SET_VALUE(UInt32, kLatencyFrames);
            case kAudioDevicePropertySafetyOffset: SET_VALUE(UInt32, kSafetyOffsetFrames);
            case kAudioDevicePropertyIsHidden: SET_VALUE(UInt32, 0);
            case kAudioDevicePropertyZeroTimeStampPeriod: SET_VALUE(UInt32, LOOPBACK_RING_FRAMES);
            case kAudioDevicePropertyNominalSampleRate: SET_VALUE(Float64, kSampleRate);
            case kAudioDevicePropertyAvailableNominalSampleRates: {
                AudioValueRange range = { kSampleRate, kSampleRate };
                if (inDataSize < sizeof(AudioValueRange)) { *outDataSize = 0; return kAudioHardwareNoError; }
                SET_VALUE(AudioValueRange, range);
            }
            case kAudioDevicePropertyRelatedDevices:
                if (inDataSize < sizeof(AudioObjectID)) { *outDataSize = 0; return kAudioHardwareNoError; }
                SET_VALUE(AudioObjectID, kObjectID_Device);
            case kAudioObjectPropertyOwnedObjects:
            case kAudioDevicePropertyStreams: {
                UInt32 n = StreamIDs(inAddress->mScope, (AudioObjectID *)outData, inDataSize / sizeof(AudioObjectID));
                *outDataSize = n * sizeof(AudioObjectID);
                return kAudioHardwareNoError;
            }
            case kAudioObjectPropertyControlList:
                *outDataSize = 0;
                return kAudioHardwareNoError;
            case kAudioDevicePropertyPreferredChannelsForStereo: {
                if (inDataSize < 2 * sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                ((UInt32 *)outData)[0] = 1;
                ((UInt32 *)outData)[1] = 1;  // mono: both "stereo" channels are channel 1
                *outDataSize = 2 * sizeof(UInt32);
                return kAudioHardwareNoError;
            }
        }
        return kAudioHardwareUnknownPropertyError;
    }

    // MARK: Streams
    if (IsStream(inObjectID)) {
        bool isInput = inObjectID == kObjectID_Stream_Input;
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass: SET_VALUE(AudioClassID, kAudioObjectClassID);
            case kAudioObjectPropertyClass: SET_VALUE(AudioClassID, kAudioStreamClassID);
            case kAudioObjectPropertyOwner: SET_VALUE(AudioObjectID, kObjectID_Device);
            case kAudioObjectPropertyOwnedObjects:
                *outDataSize = 0;
                return kAudioHardwareNoError;
            case kAudioStreamPropertyIsActive: SET_VALUE(UInt32, 1);
            case kAudioStreamPropertyDirection: SET_VALUE(UInt32, isInput ? 1 : 0);
            case kAudioStreamPropertyTerminalType:
                SET_VALUE(UInt32, isInput ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeSpeaker);
            case kAudioStreamPropertyStartingChannel: SET_VALUE(UInt32, 1);
            case kAudioStreamPropertyLatency: SET_VALUE(UInt32, kLatencyFrames);
            case kAudioStreamPropertyVirtualFormat:
            case kAudioStreamPropertyPhysicalFormat:
                SET_VALUE(AudioStreamBasicDescription, StreamFormat());
            case kAudioStreamPropertyAvailableVirtualFormats:
            case kAudioStreamPropertyAvailablePhysicalFormats: {
                if (inDataSize < sizeof(AudioStreamRangedDescription)) { *outDataSize = 0; return kAudioHardwareNoError; }
                AudioStreamRangedDescription ranged;
                ranged.mFormat = StreamFormat();
                ranged.mSampleRateRange.mMinimum = kSampleRate;
                ranged.mSampleRateRange.mMaximum = kSampleRate;
                SET_VALUE(AudioStreamRangedDescription, ranged);
            }
        }
        return kAudioHardwareUnknownPropertyError;
    }

    return kAudioHardwareBadObjectError;
}

static OSStatus PhoneMic_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress, UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 inDataSize, const void *inData) {
    (void)inQualifierDataSize; (void)inQualifierData;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inAddress == NULL || inData == NULL) return kAudioHardwareIllegalOperationError;
    if (!PhoneMic_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress)) return kAudioHardwareUnknownPropertyError;

    // Only the one supported value is accepted.
    if (inObjectID == kObjectID_Device && inAddress->mSelector == kAudioDevicePropertyNominalSampleRate) {
        if (inDataSize != sizeof(Float64)) return kAudioHardwareBadPropertySizeError;
        return *((const Float64 *)inData) == kSampleRate ? kAudioHardwareNoError : kAudioDeviceUnsupportedFormatError;
    }
    if (IsStream(inObjectID) && (inAddress->mSelector == kAudioStreamPropertyVirtualFormat ||
                                 inAddress->mSelector == kAudioStreamPropertyPhysicalFormat)) {
        if (inDataSize != sizeof(AudioStreamBasicDescription)) return kAudioHardwareBadPropertySizeError;
        const AudioStreamBasicDescription *f = (const AudioStreamBasicDescription *)inData;
        AudioStreamBasicDescription ours = StreamFormat();
        bool same = f->mSampleRate == ours.mSampleRate && f->mFormatID == ours.mFormatID &&
                    f->mFormatFlags == ours.mFormatFlags && f->mChannelsPerFrame == ours.mChannelsPerFrame &&
                    f->mBitsPerChannel == ours.mBitsPerChannel;
        return same ? kAudioHardwareNoError : kAudioDeviceUnsupportedFormatError;
    }
    return kAudioHardwareUnsupportedOperationError;
}

// MARK: - IO operations

static OSStatus PhoneMic_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gStateMutex);
    if (gIOClients == 0) {
        gNumberTimeStamps = 0;
        gAnchorHostTime = mach_absolute_time();
        LoopbackRing_Clear(&gRing);
    }
    gIOClients++;
    pthread_mutex_unlock(&gStateMutex);
    return kAudioHardwareNoError;
}

static OSStatus PhoneMic_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gStateMutex);
    if (gIOClients > 0) gIOClients--;
    pthread_mutex_unlock(&gStateMutex);
    return kAudioHardwareNoError;
}

// A steady clock derived from the host clock: one zero timestamp per ring period.
static OSStatus PhoneMic_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, Float64 *outSampleTime, UInt64 *outHostTime, UInt64 *outSeed) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gStateMutex);
    UInt64 now = mach_absolute_time();
    Float64 ticksPerPeriod = gHostTicksPerFrame * (Float64)LOOPBACK_RING_FRAMES;
    UInt64 nextZero = gAnchorHostTime + (UInt64)((Float64)(gNumberTimeStamps + 1) * ticksPerPeriod);
    if (nextZero <= now) gNumberTimeStamps++;
    *outSampleTime = (Float64)(gNumberTimeStamps * LOOPBACK_RING_FRAMES);
    *outHostTime = gAnchorHostTime + (UInt64)((Float64)gNumberTimeStamps * ticksPerPeriod);
    *outSeed = 1;
    pthread_mutex_unlock(&gStateMutex);
    return kAudioHardwareNoError;
}

static OSStatus PhoneMic_WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, Boolean *outWillDo, Boolean *outWillDoInPlace) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    bool willDo = inOperationID == kAudioServerPlugInIOOperationReadInput ||
                  inOperationID == kAudioServerPlugInIOOperationWriteMix;
    if (outWillDo) *outWillDo = willDo;
    if (outWillDoInPlace) *outWillDoInPlace = true;
    return kAudioHardwareNoError;
}

static OSStatus PhoneMic_BeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo *inIOCycleInfo) {
    (void)inClientID; (void)inOperationID; (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    return kAudioHardwareNoError;
}

static OSStatus PhoneMic_DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, AudioObjectID inStreamObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo *inIOCycleInfo, void *ioMainBuffer, void *ioSecondaryBuffer) {
    (void)inClientID; (void)ioSecondaryBuffer;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    if (ioMainBuffer == NULL || inIOCycleInfo == NULL) return kAudioHardwareNoError;
    if (inIOBufferFrameSize > LOOPBACK_RING_FRAMES) inIOBufferFrameSize = LOOPBACK_RING_FRAMES;

    if (inOperationID == kAudioServerPlugInIOOperationReadInput && inStreamObjectID == kObjectID_Stream_Input) {
        LoopbackRing_Read(&gRing, inIOCycleInfo->mInputTime.mSampleTime, (float *)ioMainBuffer, inIOBufferFrameSize);
    } else if (inOperationID == kAudioServerPlugInIOOperationWriteMix && inStreamObjectID == kObjectID_Stream_Output) {
        LoopbackRing_Write(&gRing, inIOCycleInfo->mOutputTime.mSampleTime, (const float *)ioMainBuffer, inIOBufferFrameSize);
    }
    return kAudioHardwareNoError;
}

static OSStatus PhoneMic_EndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo *inIOCycleInfo) {
    (void)inClientID; (void)inOperationID; (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    return kAudioHardwareNoError;
}
