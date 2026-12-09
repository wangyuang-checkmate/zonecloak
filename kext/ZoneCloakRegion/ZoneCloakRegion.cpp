// ZoneCloak's region kext (0.4.5, the fix "Mac's region follows the VPN").
//
// It attaches to IOPlatformExpertDevice and keeps copies of the values it found there:
// "region-info" (the region the Mac was made for, "CH/A") and "country-of-origin". It changes
// nothing by itself. Root (an administrator's task, checked with clientHasPrivilege) asks it
// through its own properties, with IORegistryEntrySetCFProperties on this service:
//   { "ZCRegion": "J/A", "ZCCountry": "JPN" }   set both (region-info as 32 bytes, zero-padded)
//   { "ZCRestore": true }                       write back the values it found
// Stopping it (kmutil unload) writes the found values back too, but only while the device still
// holds what this kext wrote: a value somebody else set since is theirs.
//
// Small and defensive by design: no allocation in a loop, no thread of its own, every input
// checked before anything is written, and nothing logged that names a region or a country.
//
// [unverified] Built and loaded only on a Mac (ci/package.sh, ci/z3.sh); the CI runners record
// whether it loads with SIP off. That MobileGestalt and the processes started afterwards read the
// changed values is what the established facts say; z3 reads the registry back.

#include <IOKit/IOService.h>
#include <IOKit/IOUserClient.h>
#include <IOKit/IOLib.h>
#include <IOKit/IOLocks.h>
#include <libkern/c++/OSData.h>
#include <libkern/c++/OSString.h>
#include <libkern/c++/OSBoolean.h>
#include <libkern/c++/OSDictionary.h>
#include <kern/task.h>

#define ZCKeyRegionInfo "region-info"
#define ZCKeyCountry "country-of-origin"
#define ZCKeySetRegion "ZCRegion"
#define ZCKeySetCountry "ZCCountry"
#define ZCKeyRestore "ZCRestore"

static const unsigned kRegionLength = 32;

class dev_lumen_region_ZoneCloakRegion : public IOService {
    OSDeclareDefaultStructors(dev_lumen_region_ZoneCloakRegion)

private:
    IOService *platform_ = nullptr;
    IOLock *lock_ = nullptr;
    // What the device held when this kext started; nullptr when it had no such property.
    OSData *foundRegion_ = nullptr;
    OSData *foundCountry_ = nullptr;
    // What this kext wrote last; nullptr before the first write and after a restore.
    OSData *wroteRegion_ = nullptr;
    OSData *wroteCountry_ = nullptr;

    static OSData *copyData(OSObject *object);
    static bool isRegionCode(const OSString *text);
    static bool isCountryCode(const OSString *text);
    static bool holds(IOService *device, const char *key, const OSData *value);
    void putBack(bool onlyOurs);
    void writeOne(const char *key, OSData *value, OSData **wrote);

public:
    bool start(IOService *provider) override;
    void stop(IOService *provider) override;
    void free() override;
    IOReturn setProperties(OSObject *properties) override;
};

OSDefineMetaClassAndStructors(dev_lumen_region_ZoneCloakRegion, IOService)

OSData *dev_lumen_region_ZoneCloakRegion::copyData(OSObject *object) {
    OSData *data = OSDynamicCast(OSData, object);
    if (data == nullptr || data->getLength() == 0 || data->getLength() > 64) {
        return nullptr;
    }
    return OSData::withBytes(data->getBytesNoCopy(), data->getLength());
}

// One to three capital letters, then "/A".
bool dev_lumen_region_ZoneCloakRegion::isRegionCode(const OSString *text) {
    if (text == nullptr) return false;
    const unsigned length = text->getLength();
    if (length < 3 || length > 5) return false;
    const char *bytes = text->getCStringNoCopy();
    if (bytes[length - 2] != '/' || bytes[length - 1] != 'A') return false;
    for (unsigned i = 0; i + 2 < length; i++) {
        if (bytes[i] < 'A' || bytes[i] > 'Z') return false;
    }
    return true;
}

// Three capital letters.
bool dev_lumen_region_ZoneCloakRegion::isCountryCode(const OSString *text) {
    if (text == nullptr || text->getLength() != 3) return false;
    const char *bytes = text->getCStringNoCopy();
    for (unsigned i = 0; i < 3; i++) {
        if (bytes[i] < 'A' || bytes[i] > 'Z') return false;
    }
    return true;
}

bool dev_lumen_region_ZoneCloakRegion::holds(IOService *device, const char *key, const OSData *value) {
    if (value == nullptr) return false;
    OSObject *current = device->copyProperty(key);
    OSData *data = OSDynamicCast(OSData, current);
    const bool same = data != nullptr && data->isEqualTo(value);
    if (current != nullptr) current->release();
    return same;
}

void dev_lumen_region_ZoneCloakRegion::writeOne(const char *key, OSData *value, OSData **wrote) {
    platform_->setProperty(key, value);
    if (*wrote != nullptr) (*wrote)->release();
    value->retain();
    *wrote = value;
}

// Writes the found values back: all of them (an administrator asked), or only where the device
// still holds what this kext wrote (stopping). A property the device did not have is removed
// only while it holds this kext's value.
void dev_lumen_region_ZoneCloakRegion::putBack(bool onlyOurs) {
    if (platform_ == nullptr) return;
    struct Item { const char *key; OSData *found; OSData **wrote; };
    Item items[2] = { { ZCKeyRegionInfo, foundRegion_, &wroteRegion_ }, { ZCKeyCountry, foundCountry_, &wroteCountry_ } };
    for (Item &item : items) {
        const bool ours = holds(platform_, item.key, *item.wrote);
        if (onlyOurs && !ours) continue;
        if (item.found != nullptr) {
            platform_->setProperty(item.key, item.found);
        } else if (ours) {
            platform_->removeProperty(item.key);
        }
        if (*item.wrote != nullptr) {
            (*item.wrote)->release();
            *item.wrote = nullptr;
        }
    }
}

bool dev_lumen_region_ZoneCloakRegion::start(IOService *provider) {
    if (!IOService::start(provider)) return false;
    lock_ = IOLockAlloc();
    if (lock_ == nullptr) {
        IOService::stop(provider);
        return false;
    }
    platform_ = provider;
    platform_->retain();
    foundRegion_ = copyData(provider->getProperty(ZCKeyRegionInfo));
    foundCountry_ = copyData(provider->getProperty(ZCKeyCountry));
    // So that the helper finds this service by its class.
    registerService();
    IOLog("ZoneCloakRegion: started\n");
    return true;
}

void dev_lumen_region_ZoneCloakRegion::stop(IOService *provider) {
    if (lock_ != nullptr) IOLockLock(lock_);
    putBack(true);
    if (lock_ != nullptr) IOLockUnlock(lock_);
    IOLog("ZoneCloakRegion: stopped\n");
    IOService::stop(provider);
}

void dev_lumen_region_ZoneCloakRegion::free() {
    OSData **owned[4] = { &foundRegion_, &foundCountry_, &wroteRegion_, &wroteCountry_ };
    for (OSData **data : owned) {
        if (*data != nullptr) {
            (*data)->release();
            *data = nullptr;
        }
    }
    if (platform_ != nullptr) {
        platform_->release();
        platform_ = nullptr;
    }
    if (lock_ != nullptr) {
        IOLockFree(lock_);
        lock_ = nullptr;
    }
    IOService::free();
}

IOReturn dev_lumen_region_ZoneCloakRegion::setProperties(OSObject *properties) {
    // Only an administrator's task (the helper runs as root).
    if (IOUserClient::clientHasPrivilege(current_task(), kIOClientPrivilegeAdministrator) != kIOReturnSuccess) {
        return kIOReturnNotPrivileged;
    }
    OSDictionary *dict = OSDynamicCast(OSDictionary, properties);
    if (dict == nullptr || platform_ == nullptr || lock_ == nullptr) return kIOReturnBadArgument;

    OSBoolean *restore = OSDynamicCast(OSBoolean, dict->getObject(ZCKeyRestore));
    if (restore != nullptr) {
        if (dict->getCount() != 1 || !restore->isTrue()) return kIOReturnBadArgument;
        IOLockLock(lock_);
        putBack(false);
        IOLockUnlock(lock_);
        return kIOReturnSuccess;
    }

    OSString *region = OSDynamicCast(OSString, dict->getObject(ZCKeySetRegion));
    OSString *country = OSDynamicCast(OSString, dict->getObject(ZCKeySetCountry));
    if (dict->getCount() != 2 || !isRegionCode(region) || !isCountryCode(country)) return kIOReturnBadArgument;

    // region-info: 32 bytes, the code and zeros, as the device holds it.
    char regionBytes[kRegionLength];
    bzero(regionBytes, sizeof(regionBytes));
    bcopy(region->getCStringNoCopy(), regionBytes, region->getLength());
    // country-of-origin: three letters and zeros, as long as the value found (at least 4 bytes)
    // [unverified: the length the device uses; 4 on the Macs the established facts came from].
    unsigned countryLength = foundCountry_ != nullptr ? foundCountry_->getLength() : 4;
    if (countryLength < 4) countryLength = 4;
    if (countryLength > kRegionLength) countryLength = kRegionLength;
    char countryBytes[kRegionLength];
    bzero(countryBytes, sizeof(countryBytes));
    bcopy(country->getCStringNoCopy(), countryBytes, 3);

    OSData *regionData = OSData::withBytes(regionBytes, kRegionLength);
    OSData *countryData = OSData::withBytes(countryBytes, countryLength);
    if (regionData == nullptr || countryData == nullptr) {
        if (regionData != nullptr) regionData->release();
        if (countryData != nullptr) countryData->release();
        return kIOReturnNoMemory;
    }
    IOLockLock(lock_);
    writeOne(ZCKeyRegionInfo, regionData, &wroteRegion_);
    writeOne(ZCKeyCountry, countryData, &wroteCountry_);
    IOLockUnlock(lock_);
    regionData->release();
    countryData->release();
    return kIOReturnSuccess;
}
