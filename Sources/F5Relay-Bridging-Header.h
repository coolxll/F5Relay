#ifndef F5Relay_Bridging_Header_h
#define F5Relay_Bridging_Header_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 安全执行可能抛出 Objective-C NSException 的代码块，并转换为 NSError 返回给 Swift
BOOL F5RelayTryObjC(void (NS_NOESCAPE ^block)(void), NSError * _Nullable * _Nullable outError);

/// 单个 HID 设备的 UserKeyMapping 快照
@interface F5RelayHIDDeviceInfo : NSObject
@property (nonatomic, readonly) uint64_t registryID;
@property (nonatomic, readonly) uint32_t vendorID;
@property (nonatomic, readonly) uint32_t productID;
@property (nonatomic, readonly, copy) NSString *productName;
@property (nonatomic, readonly) BOOL isValid;
@property (nonatomic, readonly, copy, nullable) NSString *errorMessage;
/// 每条元素为 @{ @"src": @(uint64), @"dst": @(uint64) }
@property (nonatomic, readonly, copy) NSArray<NSDictionary<NSString *, NSNumber *> *> *mappings;
@end

/// 枚举所有符合 Keyboard 或 ConsumerControl 的 HID 服务并读取各设备独立的 UserKeyMapping
NSArray<F5RelayHIDDeviceInfo *> * _Nullable F5RelayCopyTargetHIDDevices(NSError * _Nullable * _Nullable outError);

/// 仅对指定 RegistryID 的 HID 服务写入 UserKeyMapping
BOOL F5RelaySetHIDDeviceMappings(uint64_t registryID,
                                 NSArray<NSDictionary<NSString *, NSNumber *> *> *mappings,
                                 NSError * _Nullable * _Nullable outError);

NS_ASSUME_NONNULL_END

#endif /* F5Relay_Bridging_Header_h */
