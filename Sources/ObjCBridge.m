#import "F5Relay-Bridging-Header.h"
#import <IOKit/hidsystem/IOHIDEventSystemClient.h>
#import <IOKit/hidsystem/IOHIDServiceClient.h>
#import <IOKit/hidsystem/IOHIDParameter.h>
#import <IOKit/hid/IOHIDProperties.h>
#import <IOKit/hid/IOHIDDeviceKeys.h>
#import <IOKit/hid/IOHIDUsageTables.h>
#import <errno.h>
#import <stdlib.h>

@interface F5RelayHIDDeviceInfo ()
@property (nonatomic, readwrite) uint64_t registryID;
@property (nonatomic, readwrite) uint32_t vendorID;
@property (nonatomic, readwrite) uint32_t productID;
@property (nonatomic, readwrite, copy) NSString *productName;
@property (nonatomic, readwrite) BOOL isValid;
@property (nonatomic, readwrite, copy, nullable) NSString *errorMessage;
@property (nonatomic, readwrite, copy) NSArray<NSDictionary<NSString *, NSNumber *> *> *mappings;
@end

@implementation F5RelayHIDDeviceInfo

- (instancetype)initWithRegistryID:(uint64_t)registryID
                          vendorID:(uint32_t)vendorID
                         productID:(uint32_t)productID
                       productName:(NSString *)productName
                           isValid:(BOOL)isValid
                      errorMessage:(nullable NSString *)errorMessage
                          mappings:(NSArray<NSDictionary<NSString *, NSNumber *> *> *)mappings {
    self = [super init];
    if (self) {
        _registryID = registryID;
        _vendorID = vendorID;
        _productID = productID;
        _productName = [productName copy];
        _isValid = isValid;
        _errorMessage = [errorMessage copy];
        _mappings = [mappings copy];
    }
    return self;
}

@end

BOOL F5RelayTryObjC(void (NS_NOESCAPE ^block)(void), NSError * _Nullable * _Nullable outError) {
    @try {
        block();
        return YES;
    } @catch (NSException *exception) {
        if (outError != NULL) {
            NSString *name = exception.name ?: @"NSException";
            NSString *reason = exception.reason ?: @"Objective-C exception";
            *outError = [NSError errorWithDomain:@"F5RelayObjCException"
                                            code:-1
                                        userInfo:@{
                                            NSLocalizedDescriptionKey: [NSString stringWithFormat:@"%@: %@", name, reason]
                                        }];
        }
        return NO;
    }
}

/// 严格无符号 64 位整数解析：排除 Boolean、浮点、负数和越界溢出
static BOOL F5RelayParseUInt64(id _Nullable value, uint64_t *outValue) {
    if (value == nil || outValue == NULL) {
        return NO;
    }

    if ([value isKindOfClass:[NSNumber class]]) {
        NSNumber *num = (NSNumber *)value;
        if (CFGetTypeID((__bridge CFTypeRef)num) == CFBooleanGetTypeID()) {
            return NO;
        }
        const char *objCType = num.objCType;
        if (objCType == NULL || objCType[0] == '\0') {
            return NO;
        }
        char t = objCType[0];
        if (t == 'f' || t == 'd') {
            return NO;
        }
        if (t == 'c' || t == 's' || t == 'i' || t == 'l' || t == 'q') {
            long long signedVal = num.longLongValue;
            if (signedVal < 0) {
                return NO;
            }
            *outValue = (uint64_t)signedVal;
            return YES;
        }
        if (t == 'C' || t == 'S' || t == 'I' || t == 'L' || t == 'Q') {
            *outValue = num.unsignedLongLongValue;
            return YES;
        }
        return NO;
    }

    if ([value isKindOfClass:[NSString class]]) {
        NSString *trimmed = [(NSString *)value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length == 0 || [trimmed hasPrefix:@"-"]) {
            return NO;
        }
        const char *cstr = trimmed.UTF8String;
        if (cstr == NULL || cstr[0] == '\0') {
            return NO;
        }
        int base = 10;
        if ([trimmed hasPrefix:@"0x"] || [trimmed hasPrefix:@"0X"]) {
            base = 16;
            cstr += 2;
            if (cstr[0] == '\0') {
                return NO;
            }
        }
        errno = 0;
        char *endPtr = NULL;
        unsigned long long parsed = strtoull(cstr, &endPtr, base);
        if (errno == ERANGE || endPtr == cstr || (endPtr != NULL && *endPtr != '\0')) {
            return NO;
        }
        *outValue = (uint64_t)parsed;
        return YES;
    }

    return NO;
}

static BOOL F5RelayExtractRegistryID(IOHIDServiceClientRef service, uint64_t *outRegistryID) {
    CFTypeRef regIDRef = IOHIDServiceClientGetRegistryID(service);
    if (regIDRef == NULL) {
        return NO;
    }
    uint64_t parsed = 0;
    if (!F5RelayParseUInt64((__bridge id)regIDRef, &parsed) || parsed == 0) {
        return NO;
    }
    *outRegistryID = parsed;
    return YES;
}

NSArray<F5RelayHIDDeviceInfo *> * _Nullable F5RelayCopyTargetHIDDevices(NSError * _Nullable * _Nullable outError) {
    IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault);
    if (client == NULL) {
        if (outError != NULL) {
            *outError = [NSError errorWithDomain:@"F5RelayIOKitHID"
                                            code:-1
                                        userInfo:@{ NSLocalizedDescriptionKey: @"创建 IOHIDEventSystemClient 失败" }];
        }
        return nil;
    }

    CFArrayRef services = IOHIDEventSystemClientCopyServices(client);
    NSMutableArray<F5RelayHIDDeviceInfo *> *result = [NSMutableArray array];
    NSMutableSet<NSNumber *> *seenRegistryIDs = [NSMutableSet set];

    if (services != NULL) {
        CFIndex count = CFArrayGetCount(services);
        for (CFIndex i = 0; i < count; i++) {
            IOHIDServiceClientRef svc = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i);
            if (svc == NULL) {
                continue;
            }

            boolean_t isKeyboard = IOHIDServiceClientConformsTo(svc, kHIDPage_GenericDesktop, kHIDUsage_GD_Keyboard);
            boolean_t isConsumer = IOHIDServiceClientConformsTo(svc, kHIDPage_Consumer, kHIDUsage_Csmr_ConsumerControl);
            if (!isKeyboard && !isConsumer) {
                continue;
            }

            uint64_t registryID = 0;
            if (!F5RelayExtractRegistryID(svc, &registryID)) {
                continue;
            }

            NSNumber *regKey = @(registryID);
            if ([seenRegistryIDs containsObject:regKey]) {
                continue;
            }
            [seenRegistryIDs addObject:regKey];

            id productObj = CFBridgingRelease(IOHIDServiceClientCopyProperty(svc, CFSTR(kIOHIDProductKey)));
            NSString *productName = ([productObj isKindOfClass:[NSString class]] && ((NSString *)productObj).length > 0)
                ? (NSString *)productObj
                : @"HID Keyboard";

            uint64_t rawVendorID = 0;
            id vendorObj = CFBridgingRelease(IOHIDServiceClientCopyProperty(svc, CFSTR(kIOHIDVendorIDKey)));
            uint32_t vendorID = F5RelayParseUInt64(vendorObj, &rawVendorID) ? (uint32_t)(rawVendorID & 0xFFFFFFFFULL) : 0;

            uint64_t rawProductID = 0;
            id productIDObj = CFBridgingRelease(IOHIDServiceClientCopyProperty(svc, CFSTR(kIOHIDProductIDKey)));
            uint32_t productID = F5RelayParseUInt64(productIDObj, &rawProductID) ? (uint32_t)(rawProductID & 0xFFFFFFFFULL) : 0;

            id mappingProp = CFBridgingRelease(IOHIDServiceClientCopyProperty(svc, CFSTR(kIOHIDUserKeyUsageMapKey)));
            if (mappingProp == nil || [mappingProp isKindOfClass:[NSNull class]]) {
                F5RelayHIDDeviceInfo *info = [[F5RelayHIDDeviceInfo alloc] initWithRegistryID:registryID
                                                                                     vendorID:vendorID
                                                                                    productID:productID
                                                                                  productName:productName
                                                                                      isValid:YES
                                                                                 errorMessage:nil
                                                                                     mappings:@[]];
                [result addObject:info];
                continue;
            }

            if (![mappingProp isKindOfClass:[NSArray class]]) {
                F5RelayHIDDeviceInfo *info = [[F5RelayHIDDeviceInfo alloc] initWithRegistryID:registryID
                                                                                     vendorID:vendorID
                                                                                    productID:productID
                                                                                  productName:productName
                                                                                      isValid:NO
                                                                                 errorMessage:@"UserKeyMapping 属性非数组类型"
                                                                                     mappings:@[]];
                [result addObject:info];
                continue;
            }

            NSArray *rawList = (NSArray *)mappingProp;
            NSMutableArray<NSDictionary<NSString *, NSNumber *> *> *parsedMappings = [NSMutableArray arrayWithCapacity:rawList.count];
            BOOL valid = YES;
            NSString *parseError = nil;

            for (id item in rawList) {
                if (![item isKindOfClass:[NSDictionary class]]) {
                    valid = NO;
                    parseError = @"UserKeyMapping 数组包含非字典条目";
                    break;
                }
                NSDictionary *dict = (NSDictionary *)item;
                uint64_t src = 0;
                uint64_t dst = 0;
                if (!F5RelayParseUInt64(dict[@(kIOHIDKeyboardModifierMappingSrcKey)], &src) ||
                    !F5RelayParseUInt64(dict[@(kIOHIDKeyboardModifierMappingDstKey)], &dst)) {
                    valid = NO;
                    parseError = @"UserKeyMapping 条目缺少或包含非法 Src/Dst 数值";
                    break;
                }
                [parsedMappings addObject:@{ @"src": @(src), @"dst": @(dst) }];
            }

            F5RelayHIDDeviceInfo *info = [[F5RelayHIDDeviceInfo alloc] initWithRegistryID:registryID
                                                                                 vendorID:vendorID
                                                                                productID:productID
                                                                              productName:productName
                                                                                  isValid:valid
                                                                             errorMessage:parseError
                                                                                 mappings:valid ? parsedMappings : @[]];
            [result addObject:info];
        }
        CFRelease(services);
    }

    CFRelease(client);
    return result;
}

BOOL F5RelaySetHIDDeviceMappings(uint64_t registryID,
                                 NSArray<NSDictionary<NSString *, NSNumber *> *> *mappings,
                                 NSError * _Nullable * _Nullable outError) {
    IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault);
    if (client == NULL) {
        if (outError != NULL) {
            *outError = [NSError errorWithDomain:@"F5RelayIOKitHID"
                                            code:-1
                                        userInfo:@{ NSLocalizedDescriptionKey: @"创建 IOHIDEventSystemClient 失败" }];
        }
        return NO;
    }

    CFArrayRef services = IOHIDEventSystemClientCopyServices(client);
    BOOL found = NO;
    BOOL success = NO;

    if (services != NULL) {
        NSMutableArray<NSDictionary<NSString *, NSNumber *> *> *payload = [NSMutableArray arrayWithCapacity:mappings.count];
        for (NSDictionary<NSString *, NSNumber *> *entry in mappings) {
            NSNumber *srcNum = entry[@"src"];
            NSNumber *dstNum = entry[@"dst"];
            if (srcNum == nil || dstNum == nil) {
                continue;
            }
            [payload addObject:@{
                @(kIOHIDKeyboardModifierMappingSrcKey): [NSNumber numberWithUnsignedLongLong:srcNum.unsignedLongLongValue],
                @(kIOHIDKeyboardModifierMappingDstKey): [NSNumber numberWithUnsignedLongLong:dstNum.unsignedLongLongValue]
            }];
        }

        CFIndex count = CFArrayGetCount(services);
        for (CFIndex i = 0; i < count; i++) {
            IOHIDServiceClientRef svc = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i);
            if (svc == NULL) {
                continue;
            }
            uint64_t currentID = 0;
            if (!F5RelayExtractRegistryID(svc, &currentID) || currentID != registryID) {
                continue;
            }
            found = YES;
            Boolean setOK = IOHIDServiceClientSetProperty(svc, CFSTR(kIOHIDUserKeyUsageMapKey), (__bridge CFArrayRef)payload);
            success = (setOK != 0);
            break;
        }
        CFRelease(services);
    }

    CFRelease(client);

    if (!found) {
        if (outError != NULL) {
            *outError = [NSError errorWithDomain:@"F5RelayIOKitHID"
                                            code:-2
                                        userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"未找到 RegistryID 0x%llx 对应的 HID 设备", (unsigned long long)registryID] }];
        }
        return NO;
    }

    if (!success && outError != NULL) {
        *outError = [NSError errorWithDomain:@"F5RelayIOKitHID"
                                        code:-3
                                    userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"向 RegistryID 0x%llx 写入 UserKeyMapping 失败", (unsigned long long)registryID] }];
    }
    return success;
}
